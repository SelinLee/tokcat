import Foundation

/// Parses lifecycle records, never inferring completion from a token or message boundary.
public struct CodexSessionParser {
    public var sessionID: String
    public var projectPath: String?
    public var turnID: String?
    /// Guardian review runs are internal checks attached to another task.
    public private(set) var isGuardianReview = false
    /// Delegated agents are part of their parent conversation, not separate user tasks.
    public private(set) var isSubagent = false
    public var isInternalRun: Bool { isGuardianReview || isSubagent }
    private var modelName: String?
    private var hasNativeOutputUsage = false
    private var pendingQuestions: Set<String> = []
    private var latestStart: Date?
    private var lastStartedTurn: String?
    private var scheduledHeartbeatTurn: String?

    public init(sessionID: String) { self.sessionID = sessionID }

    /// A normal reply may quote the protocol. Require the matching scheduled
    /// start as well as an explicit decision in the completion envelope.
    func isSilentHeartbeat(_ event: AgentSessionEvent, in file: FileHandle, before offset: UInt64) -> Bool {
        guard event.hasSilentHeartbeatDecision == true, let turn = event.turnID, !turn.isEmpty else { return false }
        if lastStartedTurn == turn { return scheduledHeartbeatTurn == turn }
        // The start may precede the 512 KiB startup tail. Only look back for
        // a candidate heartbeat, leaving the live parser's state untouched.
        guard lastStartedTurn == nil else { return false }
        var probe = CodexSessionParser(sessionID: sessionID)
        _ = try? probe.recoverTurn(in: file, through: offset)
        return probe.scheduledHeartbeatTurn == turn
    }

    /// Rollout headers can contain large instruction blocks. Use a bounded full
    /// first line, rather than decoding a truncated 16 KB JSON prefix.
    public static func bootstrap(at url: URL) -> CodexSessionParser {
        let filename = url.deletingPathExtension().lastPathComponent
        if let handle = try? FileHandle(forReadingFrom: url) {
            defer { try? handle.close() }
            var prefix = Data()
            while prefix.count < 1_048_576 {
                guard let chunk = try? handle.read(upToCount: min(16_384, 1_048_576 - prefix.count)), !chunk.isEmpty else { break }
                prefix.append(chunk)
                if let end = prefix.firstIndex(of: 10) {
                    var parser = CodexSessionParser(sessionID: filename)
                    _ = parser.parse(prefix.prefix(upTo: end))
                    if parser.sessionID != filename || parser.isInternalRun { return parser }
                    break
                }
            }
        }
        // Resumed rollout names can contain a second UUID; the first identifies
        // the original conversation. Do not create a session named after a file.
        let pattern = "[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}"
        if let range = filename.range(of: pattern, options: .regularExpression) { return CodexSessionParser(sessionID: String(filename[range])) }
        return CodexSessionParser(sessionID: filename)
    }

    /// A large image can push both task_started and turn_context out of the
    /// initial tail. Restore the last explicit start and honor its own outcome,
    /// not a late completion from a previous turn.
    mutating func recoverTurn(in file: FileHandle, through end: UInt64,
                              noLaterThan cutoff: Date = .distantFuture) throws -> AgentSessionEvent? {
        let marker = Data(#""event_msg""#.utf8)
        var outcomes: [String?: AgentSessionEvent] = [:]
        return try JSONLStream.lastRecord(file, through: end) { data -> AgentSessionEvent? in
            guard data.range(of: marker) != nil else { return nil }
            var probe = self
            guard let event = probe.parse(data), event.timestamp <= cutoff else { return nil }
            if event.kind.isEnding, outcomes[event.turnID] == nil { outcomes[event.turnID] = event }
            guard event.kind == .started else { return nil }
            self = probe
            if let outcome = outcomes[event.turnID] ?? outcomes[nil], outcome.timestamp >= event.timestamp {
                return outcome
            }
            return event
        }
    }

    public mutating func parse(_ data: Data) -> AgentSessionEvent? {
        guard let record = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = record["type"] as? String,
              let payload = record["payload"] as? [String: Any] else { return nil }
        if type == "session_meta" {
            sessionID = payload["id"] as? String ?? payload["session_id"] as? String ?? sessionID
            projectPath = payload["cwd"] as? String
            isGuardianReview = payload["thread_source"] as? String == "guardian_review"
            let source = payload["source"] as? [String: Any]
            isSubagent = payload["thread_source"] as? String == "subagent"
                || (source?["subagent"] != nil && !(source?["subagent"] is NSNull))
            return nil
        }
        guard !isInternalRun else { return nil }
        if type == "turn_context" {
            let date = AgentDateParsing.parseISO8601(record["timestamp"] as? String)
            if let date, let latestStart, date < latestStart { return nil }
            // Older rollouts omit timestamps on context records. They still
            // identify the model and project for subsequent timestamped events.
            projectPath = payload["cwd"] as? String ?? projectPath
            turnID = payload["turn_id"] as? String ?? turnID
            modelName = payload["model"] as? String ?? modelName
            guard let date else { return nil }
            return AgentSessionEvent(sessionID: sessionID, source: .codexCLI, timestamp: date, kind: .metadata,
                                     turnID: turnID, projectPath: projectPath, modelName: modelName)
        }
        guard let timestamp = AgentDateParsing.parseISO8601(record["timestamp"] as? String) else { return nil }
        let payloadType = payload["type"] as? String ?? ""
        var kind: AgentSessionEvent.Kind
        var phase: String?
        var toolName: String?
        var turnTokens: Int?
        var turnOutputTokens: Int?
        var sessionOutputTokens: Int?
        var eventTurnID = payload["turn_id"] as? String ?? turnID
        if type == "token_usage_record" {
            kind = .metadata
            let usage = payload["turn_token_usage"] as? [String: Any]
            turnTokens = usage?["total_tokens"] as? Int
            turnOutputTokens = usage?["output_tokens"] as? Int
            if let output = turnOutputTokens, output >= 0,
               turnID == nil || eventTurnID == turnID {
                hasNativeOutputUsage = true
            }
        } else if type == "event_msg" {
            switch payloadType {
            case "task_started":
                // A repeated header must not reset outstanding questions or
                // redirect subsequent implicit events to an older turn.
                let incoming = payload["turn_id"] as? String
                guard latestStart.map({ timestamp >= $0 }) ?? true,
                      incoming == nil || incoming != lastStartedTurn else { return nil }
                latestStart = timestamp
                lastStartedTurn = incoming
                let attribution = payload["turn_attribution"] as? [String: Any]
                scheduledHeartbeatTurn = attribution?["turn_trigger"] as? String == "automation_heartbeat_scheduled"
                    ? incoming : nil
                turnID = incoming
                eventTurnID = turnID
                pendingQuestions.removeAll()
                hasNativeOutputUsage = false
                kind = .started
                phase = "处理请求"
            case "token_count":
                // Desktop logs also emit legacy token_count for the same response.
                // Prefer native per-turn totals so the two formats never double count.
                guard !hasNativeOutputUsage,
                      let info = payload["info"] as? [String: Any],
                      let usage = info["total_token_usage"] as? [String: Any],
                      let output = usage["output_tokens"] as? Int else { return nil }
                sessionOutputTokens = output
                kind = .metadata
            case "task_complete": kind = .completed
            case "turn_aborted": kind = .interrupted
            case "task_failed": kind = .failed
            default: return nil
            }
        } else if type == "response_item" {
            if let turnID, let eventTurnID, turnID != eventTurnID { return nil }
            switch payloadType {
            case "function_call", "custom_tool_call":
                let name = payload["name"] as? String ?? ""
                toolName = String(name.prefix(100))
                if name.hasSuffix("request_user_input") {
                    kind = .waitingForInput
                    if let callID = payload["call_id"] as? String { pendingQuestions.insert(callID) }
                } else {
                    kind = .activity
                    phase = "调用工具 · " + String(name.prefix(60))
                }
            case "function_call_output", "custom_tool_call_output":
                let callID = payload["call_id"] as? String ?? ""
                if !pendingQuestions.isEmpty && !pendingQuestions.contains(callID) { return nil }
                pendingQuestions.remove(callID)
                if !pendingQuestions.isEmpty { return nil }
                kind = .activity
                phase = "处理工具结果"
            case "reasoning": kind = .activity; phase = "思考中"
            case "message":
                guard payload["role"] as? String == "assistant" else { return nil }
                kind = .activity; phase = "生成回复"
            default: return nil
            }
        } else { return nil }
        var event = AgentSessionEvent(sessionID: sessionID, source: .codexCLI, timestamp: timestamp,
                                 kind: kind, turnID: eventTurnID, projectPath: projectPath, phase: phase,
                                 startedAt: Self.date(payload["started_at"]), modelName: modelName,
                                 toolName: toolName, turnTokens: turnTokens,
                                 turnOutputTokens: turnOutputTokens, sessionOutputTokens: sessionOutputTokens)
        if toolName != nil, let call = payload["call_id"] as? String, !call.isEmpty {
            event.toolCallID = String(call.prefix(160))
        }
        if kind == .completed, let message = payload["last_agent_message"] as? String,
           message.contains("DONT_NOTIFY"),
           message.range(of: #"\A\s*<heartbeat>\s*<automation_id>[^<]+</automation_id>\s*<decision>\s*DONT_NOTIFY\s*</decision>\s*<message>[\s\S]*</message>\s*</heartbeat>\s*\z"#,
                         options: .regularExpression) != nil {
            event.hasSilentHeartbeatDecision = true
        }
        return event
    }

    private static func date(_ value: Any?) -> Date? {
        if let text = value as? String { return AgentDateParsing.parseISO8601(text) }
        if let number = value as? NSNumber {
            let raw = number.doubleValue
            guard raw.isFinite, raw > 0 else { return nil }
            return Date(timeIntervalSince1970: raw > 100_000_000_000 ? raw / 1000 : raw)
        }
        return nil
    }
}
