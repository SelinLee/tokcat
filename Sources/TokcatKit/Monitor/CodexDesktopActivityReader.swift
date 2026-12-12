import Foundation

/// Desktop 26.1117 reports aggregate renderer activity even when the Work catalog
/// has no per-conversation state. This observation never enters task history.
final class CodexDesktopActivityReader {
    static let sessionID = "desktop:renderer-activity"
    static let defaultURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Codex/sentry/scope_v3.json")

    private let url: URL
    private struct Revision: Equatable {
        let modified: Date
        let size: Int
        let inode: UInt64
    }
    private var lastRevision: Revision?
    private var observation: AgentSession?

    init(url: URL = defaultURL) { self.url = url }

    func read(now: Date, launchedAt: Date) -> AgentSession? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let modified = attributes[.modificationDate] as? Date,
              let size = attributes[.size] as? Int, size > 0, size <= 2_097_152,
              let inode = attributes[.systemFileNumber] as? UInt64 else { return nil }
        let revision = Revision(modified: modified, size: size, inode: inode)
        if lastRevision != revision {
            observation = nil
            guard let data = try? Data(contentsOf: url),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let scope = json["scope"] as? [String: Any],
                  let entries = scope["breadcrumbs"] as? [[String: Any]] else { return nil }
            lastRevision = revision
            // Each renderer has its own samples. An idle sample supersedes an
            // earlier busy one from that window, including at the same timestamp.
            var latest: [Int: (date: Date, busy: Bool)] = [:]
            for entry in entries where entry["category"] as? String == "app_state"
                && entry["message"] as? String == "app_state_snapshot" {
                guard let ts = entry["timestamp"] as? Double, ts.isFinite,
                      let sample = entry["data"] as? [String: Any],
                      sample["schema_version"] as? Int == 1,
                      let window = sample["electron_web_contents_id"] as? Int else { continue }
                let date = Date(timeIntervalSince1970: ts)
                guard date <= now, date >= (latest[window]?.date ?? .distantPast) else { continue }
                // A thread can retain its streaming flag after its runtime
                // disappears. Older clients only report the aggregate count.
                let streaming = sample["thread_count_streaming_with_active_runtime"] as? Int
                    ?? sample["thread_count_streaming"] as? Int ?? 0
                let inFlight = (sample["inflight_turn_count"] as? Int ?? 0) > 0
                latest[window] = (date, streaming > 0 || inFlight)
            }
            if let date = latest.values.filter(\.busy).map(\.date).max() {
                var session = AgentSession(event: .init(sessionID: Self.sessionID, source: .codexCLI,
                    timestamp: date, kind: .metadata))
                session.state = .running
                session.phase = "桌面客户端报告活动，未提供会话标识"
                observation = session
            }
        }
        // Desktop samples about every 30 seconds. Never carry activity across
        // a restart, or keep a dot alive just because the file is still there.
        guard let observation, observation.lastActivityAt >= launchedAt,
              now.timeIntervalSince(observation.lastActivityAt) < 75 else { return nil }
        return observation
    }
}
