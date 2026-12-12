import Foundation
import SQLite3
import XCTest
@testable import TokcatKit

final class TimelineTests: XCTestCase {
    private var root: URL!
    private var logs: URL { root.appendingPathComponent("sessions") }
    private var support: URL { root.appendingPathComponent("support") }
    private var log: URL { logs.appendingPathComponent("rollout.jsonl") }
    private let base = Date(timeIntervalSince1970: 1_780_000_000)
    private func time(_ seconds: Int) -> Date { base.addingTimeInterval(Double(seconds)) }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        try Data().write(to: log)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func monitor(database: URL? = nil) -> AgentSessionMonitor {
        AgentSessionMonitor(codexDirectory: logs, supportDirectory: support, now: base,
            recentRoots: [], workBuddyDatabase: database, workBuddyAIDatabase: nil,
            workBuddyProjects: root, deepSeekHarnessDirectories: [], claudeSessionsDirectory: nil)
    }

    private func append(_ type: String, at second: Int, turn: String = "a",
                        call: String? = nil, tokens: Int? = nil) throws {
        var payload: [String: Any] = ["type":type, "turn_id":turn]
        var outer = "event_msg"
        if let call {
            outer = "response_item"
            payload["call_id"] = call
            payload["name"] = "exec"
        }
        if let tokens {
            outer = "token_usage_record"
            payload["turn_token_usage"] = ["total_tokens":tokens, "output_tokens":tokens]
        }
        let row: [String: Any] = ["type":outer, "timestamp":ISO8601DateFormatter().string(from: time(second)), "payload":payload]
        let handle = try FileHandle(forWritingTo: log)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: JSONSerialization.data(withJSONObject: row) + Data([10]))
    }

    func testSameTimestampBootstrapAndReplay() throws {
        try append("task_started", at: 1)
        for id in ["one", "two", "one"] { try append("function_call", at: 1, call: id) }
        try append("task_complete", at: 1)
        let result = monitor().poll(enabled: [.codexCLI], now: time(5))
        XCTAssertEqual(result.sessions.first?.state, .completed)
        XCTAssertEqual(result.tasks.first?.session.state, .completed)
        XCTAssertEqual(result.tasks.first?.toolCalls, 2)
        XCTAssertEqual(result.tasks.first?.timeline.count, 4)
        XCTAssertTrue(result.alerts.isEmpty)
        let restart = monitor().poll(enabled: [.codexCLI], now: time(6))
        XCTAssertEqual(restart.sessions, result.sessions)
        XCTAssertEqual(restart.tasks, result.tasks)
        XCTAssertTrue(restart.alerts.isEmpty)
    }

    func testLateEndBehindOutputMetadataAndPreviousTurn() throws {
        try append("task_started", at: 1)
        let reader = monitor()
        _ = reader.poll(enabled: [.codexCLI], now: time(2))
        try append("usage", at: 12, tokens: 10)
        _ = reader.poll(enabled: [.codexCLI], now: time(12))
        try append("task_complete", at: 10)
        let result = reader.poll(enabled: [.codexCLI], now: time(14))
        XCTAssertEqual(result.sessions.first?.endedAt, time(10))
        XCTAssertEqual(result.tasks.first?.session.state, .completed)
        XCTAssertEqual(result.tasks.first?.turnTokens, 10)
        XCTAssertEqual(result.alerts.map(\.state), [.completed])
        try append("task_started", at: 15, turn: "b")
        try append("task_complete", at: 20)
        try append("function_call", at: 21, call: "late")
        let next = reader.poll(enabled: [.codexCLI], now: time(22))
        XCTAssertEqual(next.sessions.first?.turnID, "b")
        XCTAssertEqual(next.sessions.first?.state, .running)
        XCTAssertEqual(next.tasks.first { $0.session.turnID == "a" }?.session.endedAt, time(10))
        XCTAssertNil(next.tasks.first { $0.session.turnID == "a" }?.toolCalls)
        XCTAssertTrue(next.alerts.isEmpty)
    }

    func testTerminalRejectsDuplicateStartAndTrailingTools() throws {
        try append("task_started", at: 0)
        let reader = monitor()
        _ = reader.poll(enabled: [.codexCLI], now: time(1))
        try append("task_complete", at: 3)
        let finished = reader.poll(enabled: [.codexCLI], now: time(3))
        XCTAssertEqual(finished.alerts.count, 1)
        try append("function_call", at: 4, call: "trailing")
        try append("task_started", at: 5)
        try append("task_complete", at: 6)
        let replay = reader.poll(enabled: [.codexCLI], now: time(7))
        XCTAssertEqual(replay.tasks, finished.tasks)
        XCTAssertEqual(replay.sessions, finished.sessions)
        XCTAssertTrue(replay.alerts.isEmpty)
    }

    func testClaudeTiesResolveToFailureAcrossPollsAndRestart() throws {
        let reader = monitor()
        _ = reader.poll(enabled: [.claudeCode], now: base)
        func hook(_ name: String) throws {
            let input = try JSONSerialization.data(withJSONObject: ["hook_event_name":name, "session_id":"test"])
            try ClaudeSessionHooks.record(input: input, directory: support, now: time(1))
        }
        try hook("UserPromptSubmit")
        _ = reader.poll(enabled: [.claudeCode], now: time(1))
        try hook("StopFailure")
        try hook("PermissionRequest")
        try hook("Stop")
        let result = reader.poll(enabled: [.claudeCode], now: time(2))
        XCTAssertEqual(result.sessions.first?.state, .failed)
        XCTAssertEqual(result.alerts.map(\.state), [.failed])
        XCTAssertEqual(result.tasks.first?.session.state, .failed)
        let id = try XCTUnwrap(result.sessions.first?.id)
        _ = reader.markRead(id: id, enabled: [.claudeCode])
        try hook("Stop")
        try hook("StopFailure")
        try hook("UserPromptSubmit")
        let restored = monitor().poll(enabled: [.claudeCode], now: time(3))
        XCTAssertEqual(restored.sessions.first?.state, .failed)
        XCTAssertEqual(restored.sessions.first?.unread, false)
        XCTAssertTrue(restored.alerts.isEmpty)
    }

    func testExternalSnapshotCannotRewindOrRepeatAlert() throws {
        let file = root.appendingPathComponent("work.db")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        func sql(_ statement: String) {
            XCTAssertEqual(sqlite3_exec(db, statement, nil, nil, nil), SQLITE_OK)
        }
        sql("CREATE TABLE sessions(id TEXT,cwd TEXT,custom_title TEXT,title TEXT,status TEXT,updated_at INTEGER,last_activity_at INTEGER,model TEXT,deleted_at INTEGER)")
        sql("INSERT INTO sessions VALUES('\(UUID().uuidString)','/p',NULL,'T','working',1780000000000,0,'m',NULL)")
        let reader = monitor(database: file)
        _ = reader.poll(enabled: [.workBuddy], now: base)
        sql("UPDATE sessions SET status='failed',updated_at=1780000005000")
        let failed = reader.poll(enabled: [.workBuddy], now: time(6))
        XCTAssertEqual(failed.alerts.map(\.state), [.failed])
        sql("UPDATE sessions SET status='working',updated_at=1780000001000")
        let older = reader.poll(enabled: [.workBuddy], now: time(12))
        XCTAssertEqual(older.sessions.first?.state, .failed)
        XCTAssertEqual(older.tasks.first?.session.state, .failed)
        sql("UPDATE sessions SET status='failed',updated_at=1780000005000")
        XCTAssertTrue(reader.poll(enabled: [.workBuddy], now: time(18)).alerts.isEmpty)
    }
}

extension TimelineTests {
    func testTimelineSortsTiesAndKeepsIntervalAttachedInReverse() {
        let session = AgentSession(event: .init(sessionID: "s", source: .codexCLI, timestamp: base, kind: .started))
        var task = AgentTaskRecord(session: session)
        task.timeline = [
            .init(timestamp: time(3), label: "exec"),
            .init(timestamp: time(0), label: "start"),
            .init(timestamp: time(3), label: "exec"),
            .init(timestamp: time(86410), label: "done")
        ]
        let rows = task.timelineRows
        XCTAssertEqual(rows.map(\.gap), [nil, 3, 0, 86407])
        XCTAssertEqual(rows.reversed().last?.event.label, "start")
        XCTAssertEqual(Set(rows.map(\.id)).count, 4)
    }

    func testOutputSampleContributesOnlyAfterItsTimestamp() {
        var tracker = ThroughputTracker()
        let future = TokenEvent(timestamp: time(2), source: .codexCLI, model: "m",
                                inputTokens: 0, outputTokens: 100, costUSD: 0.12)
        tracker.record(events: [future], now: base)
        XCTAssertEqual(tracker.rates(now: base).tokensPerSecond, 0)
        XCTAssertEqual(tracker.rates(now: time(1)).usdPerSecond, 0)
        XCTAssertEqual(tracker.rates(now: time(2)).tokensPerSecond, 100)
        XCTAssertEqual(tracker.rates(now: time(5)).tokensPerSecond, 0)
    }

    func testChartKeepsZeroBucketsAndHidesFutureBucketsAcrossAllPeriods() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar.firstWeekday = 2
        let events: [TokenEvent] = [
            .init(timestamp: base, source: .claudeCode, model: "a", inputTokens: 60,
                  outputTokens: 80, costUSD: 2, latencyMs: 2000),
            .init(timestamp: base, source: .kimi, model: "b", inputTokens: 40,
                  outputTokens: 20, costUSD: 1, latencyMs: 3000)
        ]
        for period in UsagePeriod.allCases {
            let snapshot = UsageStats.snapshot(events: events, period: period, groupBy: .agent,
                                               now: base, calendar: calendar, maxSeries: 1)
            let bucket = try XCTUnwrap(snapshot.bucket(at: base, through: base))
            XCTAssertEqual(bucket.tokens, 200)
            XCTAssertEqual(bucket.costUSD, 3)
            XCTAssertEqual(bucket.speed.tokensPerSecond, 20)
            XCTAssertTrue(bucket.isPartial)
            XCTAssertNil(snapshot.bucket(at: bucket.interval.end, through: base))
            XCTAssertNil(snapshot.bucket(at: snapshot.interval.end, through: .distantFuture))
            let empty = try XCTUnwrap(snapshot.bucket(at: snapshot.interval.start, through: base))
            XCTAssertEqual(empty.tokens, 0)
            XCTAssertNil(empty.speed.tokensPerSecond)
            XCTAssertFalse(empty.isPartial)
            let points = try XCTUnwrap(snapshot.series.first).observedPoints(through: base)
            XCTAssertEqual(points.last?.bucketStart, bucket.interval.start)
            XCTAssertEqual(points.first?.tokens, 0)
        }
    }

    func testChartDistinguishesRepeatedHoursAndSkipsNonexistentHours() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let formatter = ISO8601DateFormatter()
        let autumn = try XCTUnwrap(formatter.date(from: "2025-11-02T05:10:00Z"))
        let spring = try XCTUnwrap(formatter.date(from: "2025-03-09T06:10:00Z"))
        for (date, count) in [(autumn,25),(spring,23)] {
            let later = date.addingTimeInterval(3600)
            let a = TokenEvent(timestamp: date, source: .kimi, model: "m", inputTokens: 0, outputTokens: 10, costUSD: 1)
            let b = TokenEvent(timestamp: later, source: .kimi, model: "m", inputTokens: 0, outputTokens: 20, costUSD: 2)
            let stats = UsageStats.snapshot(events: [b,a], period: .day, groupBy: .agent, now: date, calendar: calendar)
            XCTAssertEqual(stats.series.first?.points.count, count)
            XCTAssertEqual(stats.bucket(at: date, through: later)?.tokens, 10)
            XCTAssertEqual(stats.bucket(at: later, through: later)?.tokens, 20)
            XCTAssertEqual(stats.bucket(at: date, through: later)?.interval.end, stats.bucket(at: later, through: later)?.interval.start)
        }
    }
}

extension TimelineTests {
    func testOldTurnCanFinishWithoutHijackingParserOrNewTask() throws {
        try append("task_started", at: 1)
        let reader = monitor()
        _ = reader.poll(enabled: [.codexCLI], now: time(2))
        try append("task_started", at: 5, turn: "b")
        try append("task_complete", at: 4, turn: "a")
        try append("task_started", at: 1, turn: "a")
        // Later records without a turn ID inherit the active turn.
        let update = #"{"type":"event_msg","timestamp":"2026-05-28T20:26:49Z","payload":{"type":"task_complete"}}"#
        let handle = try FileHandle(forWritingTo: log)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((update + "\n").utf8))
        try handle.close()
        let result = reader.poll(enabled: [.codexCLI], now: time(10))
        XCTAssertEqual(result.tasks.count, 2)
        XCTAssertEqual(result.tasks.first { $0.session.turnID == "a" }?.session.endedAt, time(4))
        XCTAssertEqual(result.sessions.first?.turnID, "b")
        XCTAssertEqual(result.sessions.first?.endedAt, time(9))
        XCTAssertEqual(result.alerts.compactMap(\.turnID), ["b"])
        let restart = monitor().poll(enabled: [.codexCLI], now: time(12))
        XCTAssertEqual(restart.sessions, result.sessions)
        XCTAssertEqual(restart.tasks, result.tasks)
        XCTAssertTrue(restart.alerts.isEmpty)
    }

    func testUntimedContextStillSuppliesProjectAndModel() throws {
        var parser = CodexSessionParser(sessionID: "s")
        let context = #"{"type":"turn_context","payload":{"turn_id":"t","cwd":"/demo","model":"m"}}"#
        let message = #"{"type":"event_msg","timestamp":"2026-05-28T20:26:49Z","payload":{"type":"task_complete"}}"#
        XCTAssertNil(parser.parse(Data(context.utf8)))
        let event = try XCTUnwrap(parser.parse(Data(message.utf8)))
        XCTAssertEqual(event.turnID, "t")
        XCTAssertEqual(event.projectPath, "/demo")
        XCTAssertEqual(event.modelName, "m")
    }

    func testParallelQuestionsRequireAllAnswers() throws {
        var parser = CodexSessionParser(sessionID: "s")
        func parse(_ kind: String, id: String) throws -> AgentSessionEvent? {
            let row: [String: Any] = ["timestamp":ISO8601DateFormatter().string(from: base), "type":"response_item",
                "payload":["type":kind, "call_id":id, "name":"request_user_input"]]
            return parser.parse(try JSONSerialization.data(withJSONObject: row))
        }
        XCTAssertEqual(try parse("function_call", id: "one")?.kind, .waitingForInput)
        XCTAssertEqual(try parse("function_call", id: "two")?.kind, .waitingForInput)
        XCTAssertNil(try parse("function_call_output", id: "two"))
        XCTAssertNil(try parse("function_call_output", id: "other"))
        XCTAssertEqual(try parse("function_call_output", id: "one")?.kind, .activity)
    }

    func testStreamingUpdatesUseFirstObservationRegardlessOfArrivalDay() throws {
        let day = UsagePeriod.day.dateInterval(containing: base)
        let early = TokenEvent(timestamp: day.start.addingTimeInterval(-1), source: .claudeCode,
            model: "claude-sonnet", requestId: "m", inputTokens: 12, outputTokens: 2, costUSD: 0.25,
            costIsEstimated: false)
        var late = early
        late.timestamp = day.start.addingTimeInterval(1)
        late.outputTokens = 9
        for (i, events) in [[late,early],[early,late]].enumerated() {
            let db = root.appendingPathComponent("stream\(i).db")
            for event in events {
                try UsageStore(fileURL: db).appendTokenEvent(event)
            }
            let store = try UsageStore(fileURL: db)
            XCTAssertEqual(try store.totals(in: day).tokens, 0)
            XCTAssertEqual(try store.latestEvents(limit: 1).first?.timestamp, early.timestamp)
            XCTAssertEqual(try store.latestEvents(limit: 1).first?.totalTokens, 21)
            XCTAssertEqual(try store.totalCost(), 0.25)
        }
    }
}
