import Foundation

/// Explicit local queries must never fall through to web search or translation.
public struct LauncherTaskSearch: Equatable, Sendable {
    public let pendingOnly: Bool
    public let text: String

    public init?(_ query: String) {
        let words = query.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        guard let prefix = words.first?.lowercased() else { return nil }
        switch prefix {
        case "待处理": pendingOnly = true
        case "任务", "task": pendingOnly = false
        default: return nil
        }
        text = words.count > 1 ? String(words[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""
    }

    public func matches(sessions: [AgentSession], tasks: [AgentTaskRecord],
                        enabled: Set<AgentSource>, limit: Int = 6) -> [AgentTaskRecord] {
        var records: [String: AgentTaskRecord] = [:]
        for task in tasks where !task.session.isDesktopActivity { records[task.id] = task }
        var priority = [String: Int]()
        for session in sessions where !session.isDesktopActivity {
            let id = AgentTaskRecord.key(for: session)
            priority[id] = session.needsAttention ? 0 : session.state.isTerminal ? 2 : 1
            var record = records[id] ?? AgentTaskRecord(session: session)
            record.session = session
            records[id] = record
        }
        let pool = records.values.filter { !pendingOnly || priority[$0.id] == 0 }
        let matches = AgentTaskHistory.query(pool, enabled: enabled, search: text)
        return Array(matches.sorted { (priority[$0.id] ?? 2) < (priority[$1.id] ?? 2) }.prefix(max(0, limit)))
    }
}
