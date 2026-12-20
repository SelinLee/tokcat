import XCTest
import SQLite3
@testable import TokcatKit

final class AgentSessionMonitorTests: XCTestCase {
    private func fixture() throws -> (URL, URL, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let logs = root.appendingPathComponent("logs")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return (logs, root.appendingPathComponent("support"), logs.appendingPathComponent("rollout.jsonl"))
    }

    private func append(_ file: URL, at date: Date, type: String = "event_msg", payload: [String: Any], newline: Bool = true) throws {
        let record: [String: Any] = ["type": type, "timestamp": ISO8601DateFormatter().string(from: date), "payload": payload]
        var data = try JSONSerialization.data(withJSONObject: record)
        if newline { data.append(10) }
        if !FileManager.default.fileExists(atPath: file.path) { try Data().write(to: file) }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }

    func testLegacyAndWorkBuddyAIAreIndependentSourcesWithOneDotPerSession() throws {
        let (logs, support, _) = try fixture()
        let root = logs.deletingLastPathComponent()
        let legacyDatabase = root.appendingPathComponent("legacy.db")
        let aiDatabase = root.appendingPathComponent("ai.db")
        let now = Date()
        let ms = Int64(now.timeIntervalSince1970 * 1000)
        let sharedID = UUID().uuidString
        func makeDatabase(_ url: URL, title: String) {
            var db: OpaquePointer?
            XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
            let sql = "CREATE TABLE sessions(id TEXT,cwd TEXT,custom_title TEXT,title TEXT,status TEXT,updated_at INTEGER,last_activity_at INTEGER,model TEXT,deleted_at INTEGER); INSERT INTO sessions VALUES('\(sharedID)','/demo',NULL,'\(title)','working',\(ms),\(ms),'hy3',NULL);"
            XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
            sqlite3_close(db)
        }
        makeDatabase(legacyDatabase, title: "Legacy task")
        makeDatabase(aiDatabase, title: "AI task")
        let monitor = AgentSessionMonitor(codexDirectory: logs, supportDirectory: support,
            now: now, recentRoots: [], workBuddyDatabase: legacyDatabase, workBuddyAIDatabase: aiDatabase)
        let initial = monitor.poll(enabled: [.workBuddy, .workBuddyAI], now: now)
        XCTAssertEqual(Set(initial.sessions.map(\.source)), [.workBuddy, .workBuddyAI])
        XCTAssertEqual(initial.sessions.count, 2)
        XCTAssertEqual(initial.tasks.count, 2)
        XCTAssertTrue(initial.alerts.isEmpty)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(aiDatabase.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "UPDATE sessions SET status='completed',updated_at=\(ms + 6000),last_activity_at=\(ms + 6000)", nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        let updated = monitor.poll(enabled: [.workBuddy, .workBuddyAI], now: now.addingTimeInterval(6))
        XCTAssertEqual(updated.sessions.count, 2)
        XCTAssertEqual(updated.alerts.map(\.source), [.workBuddyAI])
        XCTAssertEqual(updated.tasks.count, 2)
        XCTAssertEqual(updated.tasks.first { $0.session.source == .workBuddyAI }?.title, "AI task")
    }

    func testBootstrapNoAlertsThenLiveCompletionPersistsUnreadAcrossRestart() throws {
        let (logs, support, file) = try fixture()
        let now = Date().addingTimeInterval(-100)
        try append(file, at: now, type: "session_meta", payload: ["id": "s", "cwd": "/demo"])
        try append(file, at: now, payload: ["type": "task_started", "turn_id": "t"])
        let monitor = AgentSessionMonitor(codexDirectory: logs, supportDirectory: support, now: now, recentRoots: [], workBuddyDatabase: nil, workBuddyAIDatabase: nil, claudeSessionsDirectory: nil)
        let initial = monitor.poll(enabled: [.codexCLI])
        XCTAssertEqual(initial.sessions.first?.state, .running)
        XCTAssertTrue(initial.alerts.isEmpty)
        try append(file, at: now.addingTimeInterval(10), payload: ["type": "task_complete", "turn_id": "t"])
        let complete = monitor.poll(enabled: [.codexCLI])
        XCTAssertEqual(complete.alerts.count, 1)
        XCTAssertTrue(try XCTUnwrap(complete.sessions.first).unread)
        XCTAssertTrue(monitor.poll(enabled: [.codexCLI]).alerts.isEmpty)
        let restarted = AgentSessionMonitor(codexDirectory: logs, supportDirectory: support, recentRoots: [], workBuddyDatabase: nil, workBuddyAIDatabase: nil, claudeSessionsDirectory: nil)
        let restored = restarted.poll(enabled: [.codexCLI])
        XCTAssertTrue(try XCTUnwrap(restored.sessions.first).unread)
        XCTAssertTrue(restored.alerts.isEmpty)
        let read = restarted.markRead(id: "codexCLI:s", enabled: [.codexCLI])
        XCTAssertFalse(try XCTUnwrap(read.first).unread)
        let again = AgentSessionMonitor(codexDirectory: logs, supportDirectory: support, recentRoots: [], workBuddyDatabase: nil, workBuddyAIDatabase: nil, claudeSessionsDirectory: nil)
        XCTAssertFalse(try XCTUnwrap(again.poll(enabled: [.codexCLI]).sessions.first).unread)
    }

    private func codexMonitor(logs: URL, support: URL) -> AgentSessionMonitor {
        AgentSessionMonitor(codexDirectory: logs, supportDirectory: support, recentRoots: [],
                            workBuddyDatabase: nil, workBuddyAIDatabase: nil, deepSeekHarnessDirectories: nil,
                            claudeSessionsDirectory: nil)
    }

    private let silentResult = """
        <heartbeat>
          <automation_id>sample</automation_id>
          <decision>DONT_NOTIFY</decision>
          <message>Nothing changed.</message>
        </heartbeat>
        """

    func testHeartbeatOnlySuppressesAnExplicitSilentDecisionForTheScheduledTurn() throws {
        let (logs, support, file) = try fixture()
        let now = Date().addingTimeInterval(-60)
        try append(file, at: now, type: "session_meta", payload: ["id": "s"])
        let monitor = AgentSessionMonitor(codexDirectory: logs, supportDirectory: support, now: now, recentRoots: [])
        _ = monitor.poll(enabled: [.codexCLI])
        let scheduled = "automation_heartbeat_scheduled"
        let cases = [(scheduled, silentResult, false),
                     ("composer", silentResult, true),
                     (scheduled, silentResult.replacingOccurrences(of: "DONT_NOTIFY", with: "NOTIFY"), true),
                     (scheduled, "A quote: " + silentResult, true),
                     (scheduled, "missing decision", true)]
        for (index, item) in cases.enumerated() {
            let (trigger, message, expected) = item
            let date = now.addingTimeInterval(Double(index * 3 + 1))
            let id = "turn-\(index)"
            try append(file, at: date, payload: ["type": "task_started", "turn_id": id,
                "turn_attribution": ["turn_trigger": trigger]])
            XCTAssertEqual(monitor.poll(enabled: [.codexCLI]).sessions.first?.state, .running)
            try append(file, at: date.addingTimeInterval(1), payload: ["type": "task_complete",
                "turn_id": id, "last_agent_message": message])
            let result = monitor.poll(enabled: [.codexCLI])
            let turn = try XCTUnwrap(result.sessions.first)
            XCTAssertEqual(turn.turnID, id)
            XCTAssertEqual(turn.state, .completed)
            XCTAssertEqual(turn.showsMenuBarDot(at: Date()), expected)
            XCTAssertEqual(result.alerts.count, expected ? 1 : 0)
            XCTAssertEqual(result.tasks.first?.session.unread, expected)
        }
        let archive = try String(contentsOf: support.appendingPathComponent("agent-task-history.json"), encoding: .utf8)
        XCTAssertFalse(archive.contains("Nothing changed."))
    }

    func testRestartRepairsOnlyTheCachedSilentHeartbeatEvenWhenStartIsOutsideTail() throws {
        for large in [false, true] {
            let (logs, support, file) = try fixture()
            let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) - 10)
            try append(file, at: now, type: "session_meta", payload: ["id": "s"])
            try append(file, at: now, payload: ["type": "task_started", "turn_id": "pulse",
                "turn_attribution": ["turn_trigger": "automation_heartbeat_scheduled"]])
            if large {
                try append(file, at: now, type: "response_item", payload: ["type": "message", "role": "user",
                    "content": String(repeating: "x", count: 600_000)])
            }
            let end = now.addingTimeInterval(1)
            try append(file, at: end, payload: ["type": "task_complete", "turn_id": "pulse",
                                                "last_agent_message": silentResult])
            let event = AgentSessionEvent(sessionID: "s", source: .codexCLI, timestamp: end,
                                          kind: .completed, turnID: "pulse")
            let stale = AgentSession(event: event)
            var other = stale
            other.sessionID = "other"
            var history = AgentTaskHistory()
            history.observe(stale, event: event)
            history.observe(other, event: nil)
            try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
            try JSONEncoder().encode([stale, other]).write(to: support.appendingPathComponent("agent-sessions.json"))
            let tasks = support.appendingPathComponent("agent-task-history.json")
            try JSONEncoder().encode(Array(history.records.values)).write(to: tasks)
            let monitor = codexMonitor(logs: logs, support: support)
            let result = monitor.poll(enabled: [.codexCLI])
            XCTAssertTrue(result.alerts.isEmpty)
            XCTAssertEqual(result.sessions.filter(\.unread).map(\.id), [other.id])
            XCTAssertEqual(AgentSessionSummary(sessions: result.sessions).label, "完成 1")
            let saved = try JSONDecoder().decode([AgentTaskRecord].self, from: Data(contentsOf: tasks))
            XCTAssertEqual(saved.map(\.session).filter(\.unread).map(\.id), [other.id])
            let restarted = codexMonitor(logs: logs, support: support)
            XCTAssertEqual(restarted.snapshot(enabled: [.codexCLI]).filter(\.unread).map(\.id), [other.id])
        }
    }

    func testRepeatedSilentChecksPreserveThePreviousUnreadReply() throws {
        let (logs, support, file) = try fixture()
        let now = Date().addingTimeInterval(-30)
        try append(file, at: now, type: "session_meta", payload: ["id": "s"])
        try append(file, at: now, payload: ["type": "task_started", "turn_id": "original"])
        let monitor = AgentSessionMonitor(codexDirectory: logs, supportDirectory: support, now: now, recentRoots: [])
        _ = monitor.poll(enabled: [.codexCLI])
        try append(file, at: now.addingTimeInterval(1), payload: ["type": "task_complete", "turn_id": "original"])
        let original = try XCTUnwrap(monitor.poll(enabled: [.codexCLI]).sessions.first)
        XCTAssertTrue(original.unread)
        for i in 1...2 {
            let date = now.addingTimeInterval(Double(i * 3))
            try append(file, at: date, payload: ["type": "task_started", "turn_id": "pulse-\(i)",
                "turn_attribution": ["turn_trigger": "automation_heartbeat_scheduled"]])
            try append(file, at: date.addingTimeInterval(1), payload: ["type": "task_complete",
                "turn_id": "pulse-\(i)", "last_agent_message": silentResult])
            let result = monitor.poll(enabled: [.codexCLI])
            XCTAssertEqual(result.sessions, [original])
            XCTAssertTrue(result.alerts.isEmpty)
        }
        _ = monitor.markRead(id: original.id, enabled: [.codexCLI])
        let restarted = codexMonitor(logs: logs, support: support)
        XCTAssertTrue(restarted.poll(enabled: [.codexCLI]).sessions.filter(\.unread).isEmpty)
    }

    func testRestartShowsSessionCacheBeforeLoadingTimelinesOrReplayingLogs() throws {
        let (logs, support, file) = try fixture()
        let start = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) - 30)
        let running = AgentSession(event: .init(sessionID: "s", source: .codexCLI, timestamp: start,
                                                kind: .started, turnID: "t"))
        let disabled = AgentSession(event: .init(sessionID: "disabled", source: .claudeCode,
                                                 timestamp: start, kind: .started))
        let expired = AgentSession(event: .init(sessionID: "expired", source: .codexCLI,
                                                timestamp: start.addingTimeInterval(-7 * 86_400), kind: .started))
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try JSONEncoder().encode([running, disabled, expired]).write(to: support.appendingPathComponent("agent-sessions.json"))
        try append(file, at: start, type: "session_meta", payload: ["id": "s"])
        try append(file, at: start.addingTimeInterval(10), payload: ["type": "task_complete", "turn_id": "t"])

        let monitor = codexMonitor(logs: logs, support: support)
        let cached = monitor.snapshot(enabled: [.codexCLI])
        XCTAssertEqual(cached, [running])
        XCTAssertTrue(try XCTUnwrap(cached.first).showsMenuBarDot(at: Date()))

        // A timeline supplied after the first snapshot must still be loaded.
        let record = AgentTaskRecord(session: running, title: "Cached title")
        try JSONEncoder().encode([record]).write(to: support.appendingPathComponent("agent-task-history.json"))
        XCTAssertEqual(monitor.taskSnapshot(enabled: [.codexCLI]).first?.title, "Cached title")
        let refreshed = monitor.poll(enabled: [.codexCLI])
        let completed = try XCTUnwrap(refreshed.sessions.first)
        XCTAssertEqual(completed.state, .completed)
        XCTAssertFalse(completed.showsMenuBarDot(at: Date()))
        XCTAssertTrue(refreshed.alerts.isEmpty)
        XCTAssertEqual(refreshed.tasks.first?.title, "Cached title")
    }

    func testUnreadCacheSurvivesRestartAndReadBeforeFirstPollPreservesHistory() throws {
        let (logs, support, _) = try fixture()
        let unread = AgentSession(event: .init(sessionID: "s", source: .codexCLI, timestamp: Date(), kind: .completed))
        let record = AgentTaskRecord(session: unread, title: "Retained")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try JSONEncoder().encode([unread]).write(to: support.appendingPathComponent("agent-sessions.json"))
        try JSONEncoder().encode([record]).write(to: support.appendingPathComponent("agent-task-history.json"))
        let monitor = codexMonitor(logs: logs, support: support)
        let cached = try XCTUnwrap(monitor.snapshot(enabled: [.codexCLI]).first)
        XCTAssertTrue(cached.showsMenuBarDot(at: Date()))
        _ = monitor.markRead(id: cached.id, enabled: [.codexCLI])

        let restarted = codexMonitor(logs: logs, support: support)
        XCTAssertFalse(try XCTUnwrap(restarted.snapshot(enabled: [.codexCLI]).first).showsMenuBarDot(at: Date()))
        let refreshed = restarted.poll(enabled: [.codexCLI])
        XCTAssertTrue(refreshed.alerts.isEmpty)
        XCTAssertEqual(refreshed.tasks.first?.title, "Retained")
        XCTAssertFalse(try XCTUnwrap(refreshed.tasks.first).session.unread)
    }

    private func appendImageTurn(_ file: URL, at start: Date) throws {
        try append(file, at: start, type: "session_meta", payload: ["id": "s", "cwd": "/demo"])
        try append(file, at: start, payload: ["type": "task_started", "turn_id": "current"])
        try append(file, at: start, type: "turn_context", payload: ["turn_id": "current"])
        try append(file, at: start, type: "response_item", payload: ["type": "message", "role": "user",
            "content": [["type": "input_image", "image_url": String(repeating: "x", count: 3_800_000)]]])
    }

    func testImageOutsideBootstrapTailKeepsTurnThroughLateEndAndLiveCompletion() throws {
        let (logs, support, file) = try fixture()
        let start = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) - 300)
        try appendImageTurn(file, at: start)
        let monitor = codexMonitor(logs: logs, support: support)
        let initial = monitor.poll(enabled: [.codexCLI])
        XCTAssertEqual(initial.sessions.first?.turnID, "current")
        XCTAssertEqual(initial.sessions.first?.startedAt, start)
        XCTAssertTrue(initial.alerts.isEmpty)
        try append(file, at: start.addingTimeInterval(1), type: "response_item",
                   payload: ["type": "message", "role": "assistant"])
        try append(file, at: start.addingTimeInterval(2), payload: ["type": "task_complete", "turn_id": "old"])
        let stillRunning = monitor.poll(enabled: [.codexCLI])
        XCTAssertEqual(stillRunning.sessions.first?.displayState(at: Date()), .stalled)
        XCTAssertTrue(stillRunning.alerts.isEmpty)
        try append(file, at: Date().addingTimeInterval(1), payload: ["type": "task_complete", "turn_id": "current"])
        let done = monitor.poll(enabled: [.codexCLI])
        XCTAssertEqual(done.sessions.first?.state, .completed)
        XCTAssertEqual(done.alerts.map(\.turnID), ["current"])
        XCTAssertEqual(done.tasks.map(\.session.turnID), ["current"])
        XCTAssertTrue(monitor.poll(enabled: [.codexCLI]).alerts.isEmpty)
    }

    func testRestartRepairsPartialImageTurnWithoutLosingHistoryOrNotifying() throws {
        for alreadyArchived in [false, true] {
            let (logs, support, file) = try fixture()
            let start = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) - 300)
            try appendImageTurn(file, at: start)
            let reply = start.addingTimeInterval(5)
            try append(file, at: reply, type: "response_item", payload: ["type": "message", "role": "assistant"])
            let end = reply.addingTimeInterval(1)
            try append(file, at: end, payload: ["type": "task_complete", "turn_id": "current"])
            let partial = AgentSession(event: .init(sessionID: "s", source: .codexCLI, timestamp: reply,
                                                    kind: .activity, phase: "生成回复"))
            var record = AgentTaskRecord(session: partial, title: "图片任务", logPath: file.path)
            record.toolCalls = 4
            record.timeline = [.init(timestamp: reply, label: "生成回复", state: .running)]
            var records = [record]
            if alreadyArchived {
                let completed = AgentSession(event: .init(sessionID: "s", source: .codexCLI, timestamp: end,
                    kind: .completed, turnID: "current", startedAt: start), historical: true)
                records.append(AgentTaskRecord(session: completed))
            }
            try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
            try JSONEncoder().encode([partial]).write(to: support.appendingPathComponent("agent-sessions.json"))
            try JSONEncoder().encode(records).write(to: support.appendingPathComponent("agent-task-history.json"))
            for _ in 0..<2 {
                let restored = codexMonitor(logs: logs, support: support).poll(enabled: [.codexCLI])
                let session = try XCTUnwrap(restored.sessions.first)
                XCTAssertEqual(session.state, .completed)
                XCTAssertEqual(session.turnID, "current")
                XCTAssertEqual(session.startedAt, start)
                XCTAssertFalse(session.showsMenuBarDot(at: Date()))
                XCTAssertEqual(restored.tasks.map(\.id), ["codexCLI:s:current"])
                XCTAssertEqual(restored.tasks.first?.toolCalls, 4)
                XCTAssertEqual(restored.tasks.first?.title, "图片任务")
                XCTAssertTrue(restored.alerts.isEmpty)
            }
        }
    }

    func testLargeTrailingOutputDoesNotReviveAnAlreadyFinishedTurn() throws {
        let (logs, support, file) = try fixture()
        let start = Date().addingTimeInterval(-300)
        try append(file, at: start, type: "session_meta", payload: ["id": "s"])
        try append(file, at: start, payload: ["type": "task_started", "turn_id": "finished"])
        try append(file, at: start.addingTimeInterval(1), payload: ["type": "task_complete", "turn_id": "finished"])
        try append(file, at: start.addingTimeInterval(2), type: "response_item", payload: [
            "type": "function_call_output", "output": String(repeating: "x", count: 800_000)])
        let result = codexMonitor(logs: logs, support: support).poll(enabled: [.codexCLI])
        XCTAssertFalse(result.sessions.contains { $0.showsMenuBarDot(at: Date()) })
        XCTAssertTrue(result.alerts.isEmpty)
    }

    func testOversizedPartialToolOutputDoesNotBlockLaterCompletion() throws {
        let (logs, support, file) = try fixture()
        let now = Date().addingTimeInterval(-100)
        try append(file, at: now, type: "session_meta", payload: ["id": "large"])
        try append(file, at: now, payload: ["type": "task_started", "turn_id": "t"])
        let monitor = AgentSessionMonitor(codexDirectory: logs, supportDirectory: support, now: now,
                                          recentRoots: [], workBuddyDatabase: nil, workBuddyAIDatabase: nil, claudeSessionsDirectory: nil)
        XCTAssertEqual(monitor.poll(enabled: [.codexCLI]).sessions.first?.state, .running)
        try append(file, at: now.addingTimeInterval(1), type: "response_item",
                   payload: ["type": "custom_tool_call_output", "output": String(repeating: "x", count: 4_300_000)], newline: false)
        XCTAssertEqual(monitor.poll(enabled: [.codexCLI]).sessions.first?.state, .running)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd(); try handle.write(contentsOf: Data([10])); try handle.close()
        try append(file, at: now.addingTimeInterval(2), payload: ["type": "task_complete", "turn_id": "t"])
        let result = monitor.poll(enabled: [.codexCLI])
        XCTAssertEqual(result.sessions.first?.state, .completed)
        XCTAssertEqual(result.alerts.count, 1)
        XCTAssertTrue(monitor.poll(enabled: [.codexCLI]).alerts.isEmpty)
    }

    func testPartialLineIsRetriedAndDisablingHidesSource() throws {
        let (logs, support, file) = try fixture()
        let now = Date().addingTimeInterval(-100)
        try append(file, at: now, type: "session_meta", payload: ["id": "s"])
        let monitor = AgentSessionMonitor(codexDirectory: logs, supportDirectory: support, now: now, recentRoots: [], workBuddyDatabase: nil, workBuddyAIDatabase: nil, claudeSessionsDirectory: nil)
        _ = monitor.poll(enabled: [.codexCLI])
        try append(file, at: now.addingTimeInterval(1), payload: ["type": "task_started", "turn_id": "t"], newline: false)
        XCTAssertTrue(monitor.poll(enabled: [.codexCLI]).sessions.isEmpty)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd(); try handle.write(contentsOf: Data([10])); try handle.close()
        XCTAssertEqual(monitor.poll(enabled: [.codexCLI]).sessions.first?.state, .running)
        XCTAssertTrue(monitor.poll(enabled: []).sessions.isEmpty)
    }

    func testClaudeWaitResumesAndOnlyFinalBatchStateAlerts() throws {
        let (logs, support, _) = try fixture()
        let now = Date().addingTimeInterval(-100)
        let monitor = AgentSessionMonitor(codexDirectory: logs, supportDirectory: support, now: now, recentRoots: [], workBuddyDatabase: nil, workBuddyAIDatabase: nil, claudeSessionsDirectory: nil)
        _ = monitor.poll(enabled: [.claudeCode])
        for (index, name) in ["UserPromptSubmit", "PermissionRequest", "PostToolUse"].enumerated() {
            let payload: [String: Any] = ["session_id": "claude", "hook_event_name": name]
            try ClaudeSessionHooks.record(input: JSONSerialization.data(withJSONObject: payload), directory: support,
                                          now: now.addingTimeInterval(Double(index + 1)))
        }
        let result = monitor.poll(enabled: [.claudeCode])
        XCTAssertEqual(result.sessions.first?.state, .running)
        XCTAssertTrue(result.alerts.isEmpty)
        XCTAssertEqual(result.sessions.first?.accumulatedWait, 1)
    }

    func testHistoricalTurnsAreRecoveredAndPersistedWithoutNotifications() throws {
        let (logs, support, file) = try fixture()
        let now = Date().addingTimeInterval(-100)
        try append(file, at: now, type: "session_meta", payload: ["id": "s", "cwd": "/demo"])
        try append(file, at: now, payload: ["type": "task_started", "turn_id": "first"])
        try append(file, at: now.addingTimeInterval(1), type: "response_item", payload: ["type": "function_call", "name": "exec", "call_id": "tool-1"])
        try append(file, at: now.addingTimeInterval(2), payload: ["type": "task_complete", "turn_id": "first"])
        try append(file, at: now.addingTimeInterval(3), payload: ["type": "task_started", "turn_id": "second"])
        try append(file, at: now.addingTimeInterval(4), type: "turn_context", payload: ["turn_id": "second", "model": "test-model"])
        try append(file, at: now.addingTimeInterval(5), type: "response_item", payload: ["type": "function_call", "name": "read", "call_id": "tool-2"])
        try append(file, at: now.addingTimeInterval(6), type: "token_usage_record", payload: ["turn_id": "second", "turn_token_usage": ["total_tokens": 1234]])
        let monitor = AgentSessionMonitor(codexDirectory: logs, supportDirectory: support, recentRoots: [], workBuddyDatabase: nil, workBuddyAIDatabase: nil, claudeSessionsDirectory: nil)
        let initial = monitor.poll(enabled: [.codexCLI])
        XCTAssertEqual(initial.tasks.count, 2)
        XCTAssertEqual(initial.tasks.first?.session.turnID, "second")
        XCTAssertEqual(initial.tasks.last?.session.state, .completed)
        XCTAssertEqual(initial.tasks.map(\.toolCalls), [1, 1])
        XCTAssertEqual(initial.tasks.first?.turnTokens, 1234)
        XCTAssertEqual(initial.tasks.first?.modelName, "test-model")
        XCTAssertEqual(initial.sessions.count, 1)
        XCTAssertTrue(initial.alerts.isEmpty)
        let restart = AgentSessionMonitor(codexDirectory: logs, supportDirectory: support, recentRoots: [], workBuddyDatabase: nil, workBuddyAIDatabase: nil, claudeSessionsDirectory: nil)
        let restored = restart.poll(enabled: [.codexCLI])
        XCTAssertEqual(restored.tasks.count, 2)
        XCTAssertEqual(restored.tasks, initial.tasks)
    }

    func testViewedAgentAcknowledgesCompletedAndFailedTasksAndPersists() throws {
        let (logs, support, _) = try fixture()
        let now = Date()
        func session(_ id: String, _ source: AgentSource, _ state: AgentSessionEvent.Kind, _ age: Double) -> AgentSession {
            var session = AgentSession(event: AgentSessionEvent(sessionID: id, source: source,
                timestamp: now.addingTimeInterval(-age), kind: state))
            session.unread = true
            return session
        }
        let saved = [session("done", .workBuddy, .completed, 10), session("failed", .workBuddy, .failed, 10),
                     session("running", .workBuddy, .started, 10), session("other", .codexCLI, .completed, 10),
                     session("newer", .workBuddy, .completed, 1)]
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try JSONEncoder().encode(saved).write(to: support.appendingPathComponent("agent-sessions.json"))
        let monitor = AgentSessionMonitor(codexDirectory: logs, supportDirectory: support, recentRoots: [], workBuddyDatabase: nil, workBuddyAIDatabase: nil, claudeSessionsDirectory: nil)
        let reminders = try [saved[0], saved[1]].map { try XCTUnwrap(AgentViewingTracker.Reminder($0)) }
        let updated = monitor.markViewedRead(reminders, enabled: [.workBuddy, .codexCLI])
        for id in ["done", "failed"] {
            let read = try XCTUnwrap(updated.first { $0.sessionID == id })
            XCTAssertFalse(read.unread)
            XCTAssertFalse(read.showsMenuBarDot(at: now))
        }
        XCTAssertTrue(updated.filter { $0.sessionID != "done" && $0.sessionID != "failed" }.allSatisfy(\.unread))
        let restart = AgentSessionMonitor(codexDirectory: logs, supportDirectory: support, recentRoots: [], workBuddyDatabase: nil, workBuddyAIDatabase: nil, claudeSessionsDirectory: nil)
        for id in ["done", "failed"] {
            XCTAssertFalse(try XCTUnwrap(restart.snapshot(enabled: [.workBuddy]).first { $0.sessionID == id }).unread)
            XCTAssertFalse(try XCTUnwrap(restart.taskSnapshot(enabled: [.workBuddy]).first { $0.session.sessionID == id }).session.unread)
        }
    }

    func testInterruptedCardCanOnlyBeDismissedExplicitlyForThatTurn() throws {
        let (logs, support, _) = try fixture()
        let interrupted = AgentSession(event: .init(sessionID: "s", source: .codexCLI,
            timestamp: Date(), kind: .interrupted, turnID: "original"))
        XCTAssertNil(AgentViewingTracker.Reminder(interrupted))
        let click = try XCTUnwrap(AgentViewingTracker.Reminder(interrupted, includingInterrupted: true))
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let cache = support.appendingPathComponent("agent-sessions.json")
        try JSONEncoder().encode([interrupted]).write(to: cache)
        let monitor = codexMonitor(logs: logs, support: support)
        XCTAssertEqual(monitor.markViewedRead([click], enabled: [.codexCLI]).first?.unread, false)
        var newer = interrupted
        newer.turnID = "next"
        newer.state = .completed
        try JSONEncoder().encode([newer]).write(to: cache)
        let restarted = codexMonitor(logs: logs, support: support)
        XCTAssertEqual(restarted.markViewedRead([click], enabled: [.codexCLI]).first?.unread, true)
    }

    func testQueuedAcknowledgementCannotClearANewerCompletionInTheSameConversation() throws {
        let (logs, support, _) = try fixture()
        let now = Date()
        var old = AgentSession(event: .init(sessionID: "same", source: .codexCLI,
            timestamp: now.addingTimeInterval(-10), kind: .completed, turnID: "one"))
        old.unread = true
        let stale = try XCTUnwrap(AgentViewingTracker.Reminder(old))
        var newer = old
        newer.turnID = "two"
        newer.endedAt = now
        newer.lastActivityAt = now
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try JSONEncoder().encode([newer]).write(to: support.appendingPathComponent("agent-sessions.json"))
        let monitor = AgentSessionMonitor(codexDirectory: logs, supportDirectory: support, recentRoots: [], workBuddyDatabase: nil, workBuddyAIDatabase: nil, claudeSessionsDirectory: nil)
        XCTAssertTrue(try XCTUnwrap(monitor.markViewedRead([stale], enabled: [.codexCLI]).first).unread)
        let current = try XCTUnwrap(AgentViewingTracker.Reminder(newer))
        XCTAssertFalse(try XCTUnwrap(monitor.markViewedRead([current], enabled: [.codexCLI]).first).unread)
    }

    func testQueuedCompletionAcknowledgementCannotClearAFailureWithSameTurnAndEndTime() throws {
        let (logs, support, _) = try fixture()
        let now = Date()
        var completed = AgentSession(event: .init(sessionID: "same", source: .codexCLI,
            timestamp: now, kind: .completed, turnID: "one"))
        completed.unread = true
        let stale = try XCTUnwrap(AgentViewingTracker.Reminder(completed))
        var failed = completed
        failed.state = .failed
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try JSONEncoder().encode([failed]).write(to: support.appendingPathComponent("agent-sessions.json"))
        let monitor = AgentSessionMonitor(codexDirectory: logs, supportDirectory: support, recentRoots: [], workBuddyDatabase: nil, workBuddyAIDatabase: nil, claudeSessionsDirectory: nil)
        XCTAssertTrue(try XCTUnwrap(monitor.markViewedRead([stale], enabled: [.codexCLI]).first).unread)
        let current = try XCTUnwrap(AgentViewingTracker.Reminder(failed))
        XCTAssertTrue(monitor.markViewedRead([current], enabled: []).isEmpty)
        XCTAssertTrue(try XCTUnwrap(monitor.snapshot(enabled: [.codexCLI]).first).unread)
        XCTAssertFalse(try XCTUnwrap(monitor.markViewedRead([current], enabled: [.codexCLI]).first).unread)
    }
}
