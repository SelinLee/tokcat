import Foundation

/// Owned by a serial queue. Lifecycle tracking has its own offsets and never replays billing.
public final class AgentSessionMonitor {
    public static var supportDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/TokenCat", isDirectory: true)
    }
    private let codexDirectory: URL
    private let supportDirectory: URL
    private let reader = JSONLOffsetReader()
    private var parsers: [String: CodexSessionParser] = [:]
    private var offsets: [String: UInt64] = [:]
    private var sessions: [String: AgentSession] = [:]
    private var firstPoll = true
    private var previousEnabled: Set<AgentSource> = []
    private let launchedAt: Date
    private var sessionArchive: SessionArchive<AgentSession>
    private var taskArchive: SessionArchive<AgentTaskRecord>
    // Menu bar startup needs only the small session archive. Decode timelines
    // on first use by the serial monitor queue, before applying live events.
    private lazy var history: AgentTaskHistory = {
        var history = AgentTaskHistory(records: taskArchive.load())
        for session in sessions.values { history.observe(session, event: nil) }
        // DSH publishes its own state now. Retire old passive-only records.
        history.removeActivityOnly(source: .deepseekHarness)
        return history
    }()
    private let codexTitles: CodexSessionTitleReader
    private let recentReader: RecentAgentTaskReader
    private let claudeOutputReader = ClaudeOutputReader()
    /// Sources that publish their own state instead of being inferred from logs.
    private let externalReaders: [(source: AgentSource, reader: ExternalTaskReader)]
    private var codexWorkLastAvailableAt: Date?
    var claudeRegistryReader: ClaudeSessionRegistryReader?
    private var claudeRegistryLastAvailableAt: Date?
    private static let cloudStatusReadGrace: TimeInterval = 120

    public init(codexDirectory: URL = CodexCLIAdapter.defaultSessionsDirectory,
                supportDirectory: URL = AgentSessionMonitor.supportDirectory, now: Date = Date(),
                recentRoots: [RecentAgentTaskReader.Root] = RecentAgentTaskReader.defaultRoots,
                workBuddyDatabase: URL? = WorkBuddyTaskReader.defaultDatabaseURL,
                workBuddyAIDatabase: URL? = WorkBuddyTaskReader.aiDatabaseURL,
                workBuddyProjects: URL = WorkBuddyTaskReader.defaultProjectsDirectory,
                workBuddyAIProjects: URL = WorkBuddyTaskReader.aiProjectsDirectory,
                deepSeekHarnessDirectories: [URL]? = DeepSeekHarnessTaskReader.defaultDirectories,
                codexWorkDatabase: URL? = nil,
                claudeSessionsDirectory: URL? = ClaudeCodeAdapter.defaultProjectsDirectory.deletingLastPathComponent()
                    .appendingPathComponent("sessions", isDirectory: true),
                claudeProjectsDirectory: URL = ClaudeCodeAdapter.defaultProjectsDirectory) {
        self.codexDirectory = codexDirectory
        self.codexTitles = CodexSessionTitleReader(url: codexDirectory.deletingLastPathComponent().appendingPathComponent("session_index.jsonl"))
        self.supportDirectory = supportDirectory
        sessionArchive = SessionArchive(url: supportDirectory.appendingPathComponent("agent-sessions.json"), session: \.self)
        taskArchive = SessionArchive(url: supportDirectory.appendingPathComponent("agent-task-history.json"), session: \.session)
        self.launchedAt = now
        self.claudeRegistryReader = claudeSessionsDirectory.map {
            ClaudeSessionRegistryReader(directory: $0, projectsDirectory: claudeProjectsDirectory)
        }
        self.recentReader = RecentAgentTaskReader(roots: recentRoots)
        var externalReaders: [(source: AgentSource, reader: ExternalTaskReader)] = []
        // Derive from the same Codex root so custom directories and test fixtures
        // never accidentally import the user's real Work catalog.
        externalReaders.append((.codexCLI, CodexWorkTaskReader(databaseURL: codexWorkDatabase,
            codexRoot: codexDirectory.deletingLastPathComponent())))
        if let workBuddyDatabase {
            externalReaders.append((.workBuddy, WorkBuddyTaskReader(databaseURL: workBuddyDatabase,
                projectsDirectory: workBuddyProjects, source: .workBuddy)))
        }
        if let workBuddyAIDatabase {
            externalReaders.append((.workBuddyAI, WorkBuddyTaskReader(databaseURL: workBuddyAIDatabase,
                projectsDirectory: workBuddyAIProjects, source: .workBuddyAI)))
        }
        if let deepSeekHarnessDirectories, !deepSeekHarnessDirectories.isEmpty {
            externalReaders.append((.deepseekHarness,
                DeepSeekHarnessTaskReader(directories: deepSeekHarnessDirectories)))
        }
        self.externalReaders = externalReaders
        reader.fileListCacheTTL = 5
        for session in sessionArchive.load() where now.timeIntervalSince(session.lastActivityAt) < 7 * 86_400 {
            sessions[session.id] = session
        }
    }

    public struct PollResult: Sendable {
        public var sessions: [AgentSession]
        public var alerts: [AgentSession]
        public var tasks: [AgentTaskRecord]
    }

    public func poll(enabled: Set<AgentSource>, now: Date = Date(), codexDesktopLaunchedAt: Date? = nil) -> PollResult {
        // Callers may poll directly without requesting a cached task snapshot.
        if firstPoll { _ = history }
        var alerts: [String: AgentSession] = [:]
        if enabled.contains(.codexCLI) {
            let candidates = reader.candidateFileInfos(under: codexDirectory, recursive: true)
                .filter { now.timeIntervalSince($0.modifiedAt) < 7 * 86_400 }
                .sorted { $0.modifiedAt > $1.modifiedAt }
            for info in candidates {
                let path = info.path
                guard let size = reader.fileSize(at: path),
                      offsets[path] != size else { continue }
                let bootstrap = offsets[path] == nil || size < (offsets[path] ?? 0)
                guard let handle = try? FileHandle(forReadingFrom: info.url) else { continue }
                defer { try? handle.close() }
                var parser = bootstrap ? CodexSessionParser.bootstrap(at: info.url)
                    : (parsers[path] ?? CodexSessionParser.bootstrap(at: info.url))
                if parser.isInternalRun {
                    // Older versions could persist this internal run under the
                    // rollout filename instead of its session_meta ID.
                    let legacyID = info.url.deletingPathExtension().lastPathComponent
                    for id in Set([parser.sessionID, legacyID]) {
                        sessions.removeValue(forKey: AgentSource.codexCLI.rawValue + ":" + id)
                        history.removeSession(source: .codexCLI, sessionID: id)
                    }
                    offsets[path] = size
                    parsers[path] = parser
                    continue
                }
                if bootstrap {
                    let legacyID = info.url.deletingPathExtension().lastPathComponent
                    if legacyID != parser.sessionID {
                        repairCodexIdentity(from: legacyID, to: parser.sessionID)
                    }
                }
                let start = bootstrap ? (size > 524_288 ? size - 524_288 : 0) : offsets[path]!
                try? handle.seek(toOffset: start)
                let batchSize = 2_097_152
                guard var data = try? handle.read(upToCount: batchSize) else { continue }
                // Tool outputs can be several MB on a single line. Stream past
                // oversized records so later lifecycle events remain reachable.
                var skipped: UInt64 = 0
                while data.lastIndex(of: 10) == nil && data.count == batchSize {
                    skipped += UInt64(data.count)
                    data = (try? handle.read(upToCount: batchSize)) ?? Data()
                }
                guard let newline = data.lastIndex(of: 10) else { continue }
                var lines = data.prefix(through: newline).split(separator: 10)
                if bootstrap, start > 0, let firstNewline = data.firstIndex(of: 10) {
                    let id = AgentSource.codexCLI.rawValue + ":" + parser.sessionID
                    if let partial = sessions[id] {
                        // Repair the turn that owned the cached activity, even
                        // if newer turns have since been appended to this log.
                        if partial.turnID == nil, partial.startedAt == nil, !partial.state.isTerminal,
                           let anchor = try? parser.recoverTurn(in: handle, through: size,
                                                               noLaterThan: partial.lifecycleTime),
                           anchor.kind == .started, anchor.turnID != nil {
                            sessions[id] = history.restoreCodexTurn(partial, start: anchor)
                        }
                    } else {
                        // Include the line straddling the cutoff, even when it
                        // is the start itself. Never decode a multi-MB image.
                        let boundary = start + skipped + UInt64(firstNewline + 1)
                        if let anchor = try? parser.recoverTurn(in: handle, through: boundary) {
                            ingest(anchor, historical: true, replay: true, alerts: &alerts, logPath: path)
                        }
                    }
                }
                if (skipped > 0 || (bootstrap && start > 0)) && !lines.isEmpty { lines.removeFirst() }
                for line in lines {
                    guard let event = parser.parse(Data(line)) else { continue }
                    let historical = firstPoll || !previousEnabled.contains(.codexCLI)
                        || event.timestamp < launchedAt
                    let silent = parser.isSilentHeartbeat(event, in: handle, before: start + skipped + UInt64(line.startIndex))
                    ingest(event, historical: historical, replay: bootstrap, alerts: &alerts, logPath: path,
                           silentHeartbeat: silent)
                }
                offsets[path] = start + skipped + UInt64(newline + 1)
                parsers[path] = parser
            }
        }

        // Each hook writes one atomic file: concurrent agents cannot interleave JSON.
        let inbox = supportDirectory.appendingPathComponent("session-inbox", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)) ?? []
        let events = files.filter { $0.pathExtension == "json" }.compactMap { url -> (URL, AgentSessionEvent)? in
            guard let data = try? Data(contentsOf: url),
                  let event = try? JSONDecoder().decode(AgentSessionEvent.self, from: data) else { return nil }
            return (url, event)
        }.sorted { lhs, rhs in
            let a = lhs.1, b = rhs.1
            if a.timestamp != b.timestamp { return a.timestamp < b.timestamp }
            if a.kind != b.kind { return a.kind.hookOrder < b.kind.hookOrder }
            return lhs.0.lastPathComponent < rhs.0.lastPathComponent
        }
        for (url, event) in events {
            if enabled.contains(event.source) {
                ingest(event, historical: firstPoll || !previousEnabled.contains(event.source)
                       || event.timestamp < launchedAt, replay: true, alerts: &alerts)
            }
            try? FileManager.default.removeItem(at: url)
        }
        for (source, externalReader) in externalReaders where enabled.contains(source) {
            (externalReader as? CodexWorkTaskReader)?.desktopLaunchDate = codexDesktopLaunchedAt
            let records = externalReader.poll(now: now)
            if externalReader is CodexWorkTaskReader {
                if externalReader.isAvailable { codexWorkLastAvailableAt = now }
                else if now.timeIntervalSince(codexWorkLastAvailableAt ?? launchedAt) >= Self.cloudStatusReadGrace {
                    // A stale cloud cache cannot confirm ongoing work when its
                    // source has been unreadable for two minutes. Keep history
                    // and expire the menu entry without inventing a turn end.
                    for (id, var session) in sessions where session.isCodexWork
                        && !session.state.isTerminal && session.state != .unknown {
                        session.state = .unknown
                        session.stateObservedAt = now
                        session.phase = "Work · 云端状态暂未同步，请打开原会话查看"
                        sessions[id] = session
                        history.observe(session, event: nil)
                    }
                }
            }
            // Runs the reader calls internal must not survive as tasks, even when an
            // earlier build already archived them.
            history.removeSessions(source: source, ids: externalReader.ignoredSessionIDs)
            if externalReader.isAvailable {
                let visibleIDs = Set(records.map { $0.session.id })
                sessions = sessions.filter {
                    $0.value.source != source || !externalReader.managesSession($0.value.sessionID)
                        || visibleIDs.contains($0.key)
                }
            }
            for var record in records where externalReader.isAvailable {
                let old = sessions[record.session.id]
                // Cached external snapshots may arrive out of order. Keep equal
                // timestamps eligible: Work changes status without changing time.
                if let old, record.lastActivityAt < old.lastActivityAt { continue }
                // Work has no turn IDs. Keep a stable observation revision until
                // its explicit state changes, so an older read acknowledgement
                // cannot clear a newer result with the same catalog timestamp.
                if record.session.isCodexWork, old?.state == record.session.state {
                    record.session.stateObservedAt = old?.stateObservedAt ?? record.session.stateObservedAt
                } else if record.session.isCodexWork, record.session.state == .unknown, old != nil {
                    record.session.stateObservedAt = now
                }
                // External snapshots replace the session, but output counters
                // need their previous baseline (including after app restart).
                let newTurn = old?.state.isTerminal == true
                    && (record.session.state == .running || record.session.state.isWaiting)
                var rate = newTurn ? nil : old?.outputRate
                if let total = record.sessionOutputTokens {
                    var next = rate ?? SessionOutputRate()
                    next.observe(total: total, scope: "session", at: record.lastActivityAt, turnStart: nil)
                    rate = next
                }
                // Transcript readers can reconstruct the full recent window,
                // including new user-turn boundaries, on attach and restart.
                record.session.outputRate = record.session.outputRate ?? rate
                record.session.unread = old?.unread ?? false
                if let old, !firstPoll, previousEnabled.contains(source),
                   record.lastActivityAt >= old.lastActivityAt, old.state != record.session.state {
                    if record.session.state == .completed || record.session.state == .failed {
                        record.session.unread = true
                        alerts[record.session.id] = record.session
                    } else if record.session.state == .running { record.session.unread = false }
                }
                sessions[record.session.id] = record.session
                history.observeExternal(record)
            }
        }
        if enabled.contains(.claudeCode) {
            pollClaudeRegistry(now: now)
        }
        for (id, session) in sessions where now.timeIntervalSince(session.lastActivityAt) >= 7 * 86_400 {
            sessions.removeValue(forKey: id)
        }
        for record in recentReader.poll(enabled: enabled, now: now) { history.observeActivity(record) }
        if enabled.contains(.claudeCode) { updateClaudeOutput() }
        if enabled.contains(.codexCLI) { history.updateTitles(codexTitles.read(), source: .codexCLI) }
        history.prune(now: now)
        firstPoll = false
        previousEnabled = enabled
        save()
        let visible = snapshot(enabled: enabled)
        return PollResult(sessions: visible, alerts: alerts.values.filter {
            // Suppress transient waits resolved later in the same batch.
            sessions[$0.id]?.state == $0.state && sessions[$0.id]?.lastActivityAt == $0.lastActivityAt
        }, tasks: history.snapshot(enabled: enabled))
    }

    private func updateClaudeOutput() {
        var paths: Set<String> = []
        for (id, var session) in sessions where session.source == .claudeCode {
            guard let path = history.records[AgentTaskRecord.key(for: session)]?.logPath else { continue }
            paths.insert(path)
            if let rate = claudeOutputReader.read(url: URL(fileURLWithPath: path), sessionID: session.sessionID,
                since: session.startedAt, through: session.endedAt), rate != session.outputRate {
                session.outputRate = rate
                sessions[id] = session
                history.observe(session, event: nil)
            }
        }
        claudeOutputReader.retain(paths: paths)
    }

    private func pollClaudeRegistry(now: Date) {
        guard let registry = claudeRegistryReader else { return }
        let registrations = registry.poll(now: now)
        if registry.isAvailable { claudeRegistryLastAvailableAt = now }
        else if now.timeIntervalSince(claudeRegistryLastAvailableAt ?? launchedAt) < Self.cloudStatusReadGrace { return }
        let liveIDs = Set(registrations.map(\.sessionID))
        history.removeSessions(source: .claudeCode, ids: registry.ignoredSessionIDs)
        for (id, var session) in sessions where session.source == .claudeCode {
            if registry.ignoredSessionIDs.contains(session.sessionID) {
                sessions.removeValue(forKey: id)
            } else if session.claudeRegistryStatusAt != nil && !liveIDs.contains(session.sessionID)
                        && !session.state.isTerminal {
                session.state = .unknown
                session.phase = "Claude Code · 本机会话已离线，未记录本轮结束"
                session.waitingSince = nil
                history.observe(session, event: nil)
                sessions.removeValue(forKey: id)
            }
        }
        for registration in registrations {
            let id = AgentSource.claudeCode.rawValue + ":" + registration.sessionID
            let old = sessions[id]
            var session = old ?? AgentSession(event: AgentSessionEvent(sessionID: registration.sessionID,
                source: .claudeCode, timestamp: registration.statusAt, kind: .metadata,
                projectPath: registration.projectPath), historical: true)
            let revision = session.claudeRegistryStatusAt
            let isNewer = revision == nil || registration.statusAt > revision!
            if old == nil || (isNewer && registration.statusAt > session.lastActivityAt) {
                if registration.status == "busy" {
                    if session.state.isWaiting, let since = session.waitingSince {
                        session.accumulatedWait += max(0, registration.statusAt.timeIntervalSince(since))
                    }
                    if session.state.isTerminal || session.state == .unknown {
                        session.startedAt = nil
                        session.endedAt = nil
                        session.turnID = nil
                        session.outputRate = nil
                        session.accumulatedWait = 0
                    }
                    session.state = .running
                    session.unread = false
                    session.waitingSince = nil
                    session.phase = "Claude Code · 本机会话正在运行"
                } else if !session.state.isTerminal && !session.state.isWaiting {
                    session.state = .unknown
                    session.waitingSince = nil
                    session.phase = registration.status == "idle"
                        ? "Claude Code · 会话空闲，未记录本轮结束"
                        : "Claude Code · 本机会话状态待确认"
                }
                if !session.state.isTerminal && !session.state.isWaiting {
                    session.lastActivityAt = max(session.lastActivityAt, registration.statusAt)
                }
            }
            session.projectPath = registration.projectPath ?? session.projectPath
            session.claudeRegistryStatusAt = max(revision ?? registration.statusAt, registration.statusAt)
            session.stateObservedAt = now
            session.claudeRegistryBusyObservedAt = registration.status == "busy" ? now : nil
            sessions[id] = session
            history.observe(session, event: nil, logPath: registration.logPath)
            history.updateClaudeMetadata(session: session, title: registration.title, modelName: registration.modelName)
        }
    }

    private func ingest(_ event: AgentSessionEvent, historical: Bool, replay: Bool,
                        alerts: inout [String: AgentSession], logPath: String? = nil, silentHeartbeat: Bool = false) {
        let id = event.source.rawValue + ":" + event.sessionID
        let old = sessions[id]
        if old == nil && event.kind == .metadata { return }
        let hookEvent = event.source == .claudeCode && event.kind != .metadata
        if hookEvent, let old,
           let watermark = old.claudeHookActivityAt ?? (old.claudeRegistryStatusAt == nil ? old.lastActivityAt : nil) {
            guard event.timestamp >= watermark else { return }
            if event.timestamp == watermark, event.kind.hookOrder < (old.lastHookKind?.hookOrder ?? 0) { return }
        }
        if let old, event.source == .codexCLI, let turn = event.turnID, turn != old.turnID {
            let key = id + ":" + turn
            // A replay can walk several older turns. Restore those records in
            // isolation; a delayed end must never terminate the current turn.
            if let archived = history.records[key] {
                guard !archived.alreadyObserved(event) else { return }
                // Superseded turns can acquire a late end or usage, but an old
                // tool callback cannot turn them back into active tasks.
                if !replay && !event.kind.isEnding && event.kind != .metadata { return }
                var past = archived.session
                if past.apply(event, historical: true) {
                    history.observe(past, event: event, logPath: logPath)
                }
                return
            }
            if event.timestamp < old.lifecycleTime || event.kind != .started {
                if replay, event.kind != .metadata {
                    let past = AgentSession(event: event, historical: true)
                    history.observe(past, event: event, logPath: logPath)
                }
                return
            }
        }
        var next: AgentSession
        if silentHeartbeat, let old, old.turnID == event.turnID, old.state == .completed,
           old.endedAt == event.timestamp, old.unread {
            // Repair an exact cached completion before duplicate-event filtering.
            next = old
        } else if var previous = old {
            if (event.kind != .started || event.turnID == previous.turnID),
               history.records[AgentTaskRecord.key(for: previous)]?.alreadyObserved(event) == true { return }
            // Registry revisions must not consume hooks written after inbox enumeration.
            if hookEvent { previous.lastActivityAt = min(previous.lastActivityAt, event.timestamp) }
            guard previous.apply(event, historical: historical) else { return }
            next = previous
        } else {
            next = AgentSession(event: event, historical: historical)
        }
        if hookEvent {
            next.claudeHookActivityAt = event.timestamp
            next.lastHookKind = event.kind
        }
        if silentHeartbeat {
            next.silentHeartbeat = true
            next.unread = false
            history.observe(next, event: old?.state == .completed ? nil : event, logPath: logPath)
            // A background check must not consume the preceding user's unread reply.
            let previous = history.records.values.lazy.map(\.session).filter {
                $0.id == id && $0.silentHeartbeat != true && $0.lastActivityAt < next.lastActivityAt
            }.max { $0.lastActivityAt < $1.lastActivityAt }
            sessions[id] = previous.flatMap { $0.unread && $0.state.isTerminal ? $0 : nil } ?? next
            return
        }
        sessions[id] = next
        history.observe(next, event: event, logPath: logPath ?? event.transcriptPath)
        if !historical, old?.state != next.state,
           next.state.isWaiting || next.state == .completed || next.state == .failed {
            alerts[id] = next
        }
    }

    private func repairCodexIdentity(from legacyID: String, to sessionID: String) {
        let oldKey = AgentSource.codexCLI.rawValue + ":" + legacyID
        if var legacy = sessions.removeValue(forKey: oldKey) {
            legacy.sessionID = sessionID
            if sessions[legacy.id].map({ $0.lastActivityAt < legacy.lastActivityAt }) ?? true {
                sessions[legacy.id] = legacy
            }
        }
        history.reidentifySession(source: .codexCLI, from: legacyID, to: sessionID)
    }

    public func markRead(id: String, enabled: Set<AgentSource>) -> [AgentSession] {
        sessions[id]?.unread = false
        if let session = sessions[id] { history.observe(session, event: nil) }
        save()
        return snapshot(enabled: enabled)
    }

    public func markViewedRead(_ reminders: [AgentViewingTracker.Reminder], enabled: Set<AgentSource>) -> [AgentSession] {
        for reminder in reminders {
            guard let session = sessions[reminder.id], enabled.contains(session.source),
                  AgentViewingTracker.Reminder(session, includingInterrupted: true) == reminder else { continue }
            sessions[reminder.id]?.unread = false
            if let updated = sessions[reminder.id] { history.observe(updated, event: nil) }
        }
        save()
        return snapshot(enabled: enabled)
    }

    public func snapshot(enabled: Set<AgentSource>) -> [AgentSession] {
        sessions.values.filter { enabled.contains($0.source) }.sorted {
            if $0.lastActivityAt != $1.lastActivityAt { return $0.lastActivityAt > $1.lastActivityAt }
            return $0.id < $1.id
        }
    }

    public func taskSnapshot(enabled: Set<AgentSource>) -> [AgentTaskRecord] { history.snapshot(enabled: enabled) }

    private func save() {
        // Keep monitoring if either archive is temporarily unavailable.
        try? taskArchive.save(history.records)
        try? sessionArchive.save(sessions)
    }
}
