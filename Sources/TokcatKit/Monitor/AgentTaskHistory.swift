import Foundation

public struct AgentTaskActivity: Codable, Equatable, Sendable, Identifiable {
    public var id: String { "\(timestamp.timeIntervalSince1970):\(label)" }
    public var timestamp: Date
    public var label: String
    public var state: AgentSessionState?
    public init(timestamp: Date, label: String, state: AgentSessionState? = nil) {
        self.timestamp = timestamp
        self.label = label
        self.state = state
    }
}

/// Interval between successive observations. It does not measure tool runtime.
public struct TaskTimelineRow: Identifiable, Equatable, Sendable {
    public let id: String
    public let event: AgentTaskActivity
    public let gap: TimeInterval?
}

/// A turn is archived independently of the latest state of its parent conversation.
public struct AgentTaskRecord: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var session: AgentSession
    public var title: String?
    public var modelName: String?
    public var toolCalls: Int?
    public var turnTokens: Int?
    /// Optional lifetime output counter published by an external reader. Used
    /// only for throughput deltas; input/cache tokens are never included.
    public var sessionOutputTokens: Int?
    public var timeline: [AgentTaskActivity]
    public var activityOnly: Bool
    public var logPath: String?
    public var lastEventFingerprint: String?
    public var lastEventAt: Date?
    var lastMetadataAt: Date?
    // Only keep fingerprints for the most recent timestamp in this turn.
    var concurrentEvents: Set<String>?

    static func fingerprint(_ event: AgentSessionEvent) -> String {
        let base = "\(event.timestamp.timeIntervalSince1970):\(event.kind.rawValue):\(event.toolName ?? ""):\(event.phase ?? ""):\(event.modelName ?? ""):\(event.turnTokens ?? -1)"
        return event.toolCallID.map { base + ":" + $0 } ?? base
    }

    func alreadyObserved(_ event: AgentSessionEvent) -> Bool {
        guard event.kind != .metadata, event.timestamp == lastEventAt else { return false }
        let fingerprint = Self.fingerprint(event)
        return lastEventFingerprint == fingerprint || concurrentEvents?.contains(fingerprint) == true
    }

    public var lastActivityAt: Date { session.lastActivityAt }

    public var timelineRows: [TaskTimelineRow] {
        var occurrences: [String: Int] = [:]
        var previous: Date?
        return timeline.sorted { $0.timestamp < $1.timestamp }.map { event in
            let count = occurrences[event.id, default: 0]
            occurrences[event.id] = count + 1
            let gap = previous.map { event.timestamp.timeIntervalSince($0) }
            previous = event.timestamp
            return TaskTimelineRow(id: event.id + "#\(count)", event: event, gap: gap)
        }
    }
    public var displayTitle: String { title.flatMap { $0.isEmpty ? nil : $0 } ?? session.projectName }
    public var statusTitle: String { activityOnly ? "活动记录" : session.state.title }

    public static func key(for session: AgentSession) -> String {
        let turn = session.turnID ?? session.startedAt.map { String(Int64($0.timeIntervalSince1970 * 1000)) } ?? "partial"
        return session.id + ":" + turn
    }

    public init(session: AgentSession, title: String? = nil, modelName: String? = nil,
                activityOnly: Bool = false, logPath: String? = nil) {
        self.id = activityOnly ? session.id + ":observed" : Self.key(for: session)
        self.session = session
        self.title = title
        self.modelName = modelName
        self.timeline = []
        self.activityOnly = activityOnly
        self.logPath = logPath
    }
}

public struct AgentTaskHistory {
    public private(set) var records: [String: AgentTaskRecord]
    public init(records: [AgentTaskRecord] = []) {
        self.records = [:]
        for record in records { self.records[record.id] = record }
    }

    /// Older monitors could file a turn's activity under :partial and its
    /// eventual outcome under the real turn ID on a subsequent restart.
    mutating func restoreCodexTurn(_ partial: AgentSession, start: AgentSessionEvent) -> AgentSession {
        var session = partial
        session.turnID = start.turnID
        session.startedAt = start.startedAt ?? start.timestamp
        session.projectPath = session.projectPath ?? start.projectPath
        let key = AgentTaskRecord.key(for: session)
        var record = records.removeValue(forKey: AgentTaskRecord.key(for: partial)) ?? AgentTaskRecord(session: partial)
        if let existing = records[key], existing.session.lifecycleTime >= partial.lifecycleTime {
            session = existing.session
            session.startedAt = session.startedAt ?? start.startedAt ?? start.timestamp
            session.projectPath = session.projectPath ?? partial.projectPath ?? start.projectPath
            record.title = record.title ?? existing.title
            record.logPath = record.logPath ?? existing.logPath
            record.modelName = record.modelName ?? existing.modelName
            record.turnTokens = existing.turnTokens ?? record.turnTokens
            record.timeline = Array((record.timeline + existing.timeline.filter {
                $0.timestamp > partial.lifecycleTime || $0.state?.isTerminal == true
            }).suffix(60))
            record.lastEventAt = existing.lastEventAt
            record.lastEventFingerprint = existing.lastEventFingerprint
            record.concurrentEvents = existing.concurrentEvents
        }
        record.id = key
        record.session = session
        records[key] = record
        return session
    }

    public mutating func observe(_ session: AgentSession, event: AgentSessionEvent?, logPath: String? = nil) {
        if let incoming = event?.turnID, let current = session.turnID, incoming != current { return }
        let key = AgentTaskRecord.key(for: session)
        let partialKey = session.id + ":partial"
        if session.source == .claudeCode, event?.kind == .started, key != partialKey,
           var partial = records[partialKey], partial.session.claudeRegistryStatusAt != nil,
           partial.session.startedAt == nil, !partial.session.state.isTerminal {
            records.removeValue(forKey: partialKey)
            partial.id = key
            partial.session = session
            if records[key] == nil { records[key] = partial }
        }
        var record = records[key] ?? AgentTaskRecord(session: session, logPath: logPath)
        guard session.lifecycleTime >= record.session.lifecycleTime || (session.source == .claudeCode && event != nil)
        else { return }
        record.session = session
        if let logPath { record.logPath = logPath }
        if let event {
            if event.kind == .metadata {
                if let previous = record.lastMetadataAt, event.timestamp < previous { return }
                record.lastMetadataAt = event.timestamp
            } else {
                // A token report with a later timestamp must not mask a delayed
                // state transition. Only lifecycle rows advance this watermark.
                if let previous = record.timeline.last?.timestamp, event.timestamp < previous { return }
                if record.alreadyObserved(event) { return }
                let fingerprint = AgentTaskRecord.fingerprint(event)
                if record.lastEventAt == event.timestamp, let previous = record.lastEventFingerprint {
                    var seen = record.concurrentEvents ?? []
                    seen.insert(previous)
                    record.concurrentEvents = seen
                } else { record.concurrentEvents = nil }
                record.lastEventFingerprint = fingerprint
                record.lastEventAt = event.timestamp
            }
            if let model = event.modelName { record.modelName = model }
            if let tokens = event.turnTokens { record.turnTokens = max(record.turnTokens ?? 0, tokens) }
            if event.toolName != nil { record.toolCalls = (record.toolCalls ?? 0) + 1 }
            if event.kind != .metadata {
                let label = event.phase ?? session.state.title
                // Each actual tool invocation is a live observation, even when
                // consecutive calls use the same tool/phase label.
                if record.timeline.last?.label != label || event.toolName != nil {
                    record.timeline.append(AgentTaskActivity(timestamp: event.timestamp, label: label, state: session.state))
                    record.timeline = Array(record.timeline.suffix(60))
                }
            }
        }
        records[key] = record
        if event?.kind == .started {
            for (id, previous) in records where id != key && previous.session.id == session.id
                && !previous.activityOnly && !previous.session.state.isTerminal
                && previous.session.lifecycleTime <= session.lifecycleTime {
                records[id]?.session.state = .unknown
                records[id]?.session.phase = "本轮未记录结束，会话已进入下一轮"
            }
        }
        // Prefer a lifecycle record when the same conversation is also discovered by a passive reader.
        records.removeValue(forKey: session.id + ":observed")
    }

    public mutating func observeActivity(_ record: AgentTaskRecord) {
        // Passive discovery also supplies the transcript location for hooked Claude turns.
        var superseded = false
        for (id, task) in records where !task.activityOnly && task.session.source == record.session.source
            && task.session.sessionID == record.session.sessionID {
            if let path = record.logPath, path != task.logPath { records[id]?.logPath = path }
            if task.title == nil, let title = record.title { records[id]?.title = title }
            if Self.externallyPublished.contains(record.session.source) || task.lastActivityAt >= record.lastActivityAt {
                superseded = true
            }
        }
        guard !superseded else { return }
        if let old = records[record.id], old.lastActivityAt > record.lastActivityAt { return }
        records[record.id] = record
    }

    /// Sources that publish their own state. A passive log scan must never replace
    /// their record with an activity-only one, even when the file it read is newer.
    private static let externallyPublished: Set<AgentSource> = [.claudeCode, .workBuddy, .workBuddyAI, .deepseekHarness]

    public mutating func observeExternal(_ incoming: AgentTaskRecord) {
        var record = incoming
        if let old = records[record.id] {
            guard record.lastActivityAt >= old.lastActivityAt else { return }
            record.logPath = record.logPath ?? old.logPath
            record.timeline = old.timeline
            if old.session.state != record.session.state {
                record.timeline.append(AgentTaskActivity(timestamp: record.lastActivityAt,
                    label: record.session.phase ?? record.session.state.title, state: record.session.state))
                record.timeline = Array(record.timeline.suffix(60))
            }
        }
        records[record.id] = record
        records.removeValue(forKey: record.session.id + ":observed")
    }

    public mutating func updateClaudeMetadata(session: AgentSession, title: String?, modelName: String?) {
        let key = AgentTaskRecord.key(for: session)
        if let title, records[key]?.title != title { records[key]?.title = title }
        if let modelName, records[key]?.modelName != modelName { records[key]?.modelName = modelName }
    }

    public mutating func updateTitles(_ titles: [String: String], source: AgentSource) {
        guard !titles.isEmpty else { return }
        for (id, task) in records where task.session.source == source {
            if let title = titles[task.session.sessionID], title != task.title { records[id]?.title = title }
        }
    }

    public mutating func removeSession(source: AgentSource, sessionID: String) {
        for (id, task) in records where task.session.source == source && task.session.sessionID == sessionID {
            records.removeValue(forKey: id)
        }
    }

    /// Drops passive-only records for a source that has since gained a live reader.
    /// Such a record can never be superseded by `observeExternal`, so it would
    /// otherwise linger as a duplicate task until the retention window expires.
    public mutating func removeActivityOnly(source: AgentSource) {
        records = records.filter { !($0.value.activityOnly && $0.value.session.source == source) }
    }

    /// Drops records for sessions a reader now declares internal, so runs that were
    /// briefly surfaced as tasks stop showing up as tasks.
    public mutating func removeSessions(source: AgentSource, ids: Set<String>) {
        guard !ids.isEmpty else { return }
        records = records.filter { !($0.value.session.source == source && ids.contains($0.value.session.sessionID)) }
    }

    /// Migrate filename-based identities written by older monitors without dropping
    /// turn history or replacing a newer canonical record with an older duplicate.
    public mutating func reidentifySession(source: AgentSource, from oldID: String, to newID: String) {
        for (id, task) in records where task.session.source == source && task.session.sessionID == oldID {
            records.removeValue(forKey: id)
            var migrated = task
            migrated.session.sessionID = newID
            migrated.id = migrated.activityOnly ? migrated.session.id + ":observed" : AgentTaskRecord.key(for: migrated.session)
            if let existing = records[migrated.id], existing.lastActivityAt >= migrated.lastActivityAt { continue }
            records[migrated.id] = migrated
        }
    }

    public mutating func prune(now: Date) {
        for (id, record) in records where now.timeIntervalSince(record.lastActivityAt) >= 30 * 86_400 {
            records.removeValue(forKey: id)
        }
        guard records.count > 500 else { return }
        for entry in orderedKeys().dropFirst(500) { records.removeValue(forKey: entry.id) }
    }

    /// Sort small keys instead of repeatedly copying records with timelines.
    private func orderedKeys() -> [(id: String, date: Date)] {
        records.map { (id: $0.key, date: $0.value.lastActivityAt) }
            .sorted { $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date }
    }

    public func snapshot(enabled: Set<AgentSource>) -> [AgentTaskRecord] {
        guard !enabled.isEmpty else { return [] }
        return orderedKeys().compactMap {
            guard let record = records[$0.id], enabled.contains(record.session.source) else { return nil }
            return record
        }
    }

    public static func query(_ records: [AgentTaskRecord], enabled: Set<AgentSource>,
                             source: AgentSource? = nil, search: String = "", since: Date? = nil) -> [AgentTaskRecord] {
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return records.filter { record in
            enabled.contains(record.session.source) && (source == nil || record.session.source == source)
                && (since == nil || record.lastActivityAt >= since!)
                && (needle.isEmpty || [record.displayTitle, record.session.projectPath ?? "",
                                      record.session.source.displayName, record.session.sessionID, record.modelName ?? ""]
                    .joined(separator: " ").localizedCaseInsensitiveContains(needle))
        }.sorted { $0.lastActivityAt == $1.lastActivityAt ? $0.id < $1.id : $0.lastActivityAt > $1.lastActivityAt }
    }
}
