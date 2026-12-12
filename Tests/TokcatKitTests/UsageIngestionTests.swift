import Foundation
import SQLite3
import XCTest
@testable import TokcatKit

final class UsageIngestionTests: XCTestCase {
    private var root: URL!
    private var file: URL { root.appendingPathComponent("usage.db") }
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func sql(_ command: String) throws {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, command, nil, nil, nil), SQLITE_OK)
    }

    private func event(_ id: String? = "msg") -> TokenEvent {
        .init(timestamp: now, source: .claudeCode, model: "claude-sonnet-5", projectPath: "/tmp/project",
              requestId: id, inputTokens: 100, outputTokens: 50, cacheReadTokens: 800,
              cacheWriteTokens: 50, costUSD: 0.25)
    }

    func testCommittedBatchIsAtomicAndRetriesBeforePollingAgain() throws {
        let store = try UsageStore(fileURL: file)
        let adapter = ClaudeCodeAdapter(projectsDirectory: root)
        let hub = CompositeAgentAdapter(adapters: [adapter], enabled: [.claudeCode])
        let ingestion = UsageIngestion(store: store, adapters: hub, proxy: CCSwitchAdapter(databaseURL: file),
                                       enabled: [.claudeCode], pricing: .catalogDefault)
        let log = root.appendingPathComponent("test.jsonl")
        let line = #"{"type":"assistant","timestamp":"2026-09-21T14:13:20Z","message":{"model":"test","usage":{"output_tokens":20}}}"# + "\n"
        try Data(line.utf8).write(to: log)
        try sql("CREATE TRIGGER fail BEFORE INSERT ON adapter_offset BEGIN SELECT RAISE(ABORT,'test'); END")
        XCTAssertThrowsError(try ingestion.poll(history: false, now: now))
        let afterFailure = try UsageStore(fileURL: file)
        XCTAssertTrue(try afterFailure.loadAllTokenEvents().isEmpty)
        XCTAssertTrue(try afterFailure.loadAdapterOffsets().isEmpty)
        try sql("DROP TRIGGER fail")
        try Data((line + line).utf8).write(to: log)
        let retry = try ingestion.poll(history: true, now: now)
        XCTAssertEqual(retry.snapshot?.totals.output, 20)
        XCTAssertEqual(try store.loadAdapterOffsets().values.first, UInt64(line.utf8.count))
        XCTAssertEqual(try ingestion.poll(history: false, now: now).snapshot?.totals.output, 40)
        XCTAssertNil(try ingestion.poll(history: false, now: now).snapshot)
        let next = Calendar.current.date(byAdding: .day, value: 1, to: now)!
        XCTAssertEqual(try ingestion.poll(history: false, now: next).snapshot?.totals.tokens, 0)
        XCTAssertEqual(try store.loadAllTokenEvents().count, 2)
    }

    func testEventFailureDoesNotCheckpointOrLeavePartialBatch() throws {
        let store = try UsageStore(fileURL: file)
        try store.saveAdapterOffset(filePath: "a", byteOffset: 4)
        try sql("CREATE TRIGGER fail BEFORE INSERT ON token_event WHEN NEW.request_id='b' BEGIN SELECT RAISE(ABORT,'test'); END")
        XCTAssertThrowsError(try store.commit(events: [event("a"),event("b")], offsets: ["a": 98]))
        XCTAssertEqual(try store.loadAdapterOffsets(), ["a": 4])
        XCTAssertTrue(try store.loadAllTokenEvents().isEmpty)
    }

    func testProxyAndNativeOrderAndReplayAcrossRestart() throws {
        let native = event()
        var proxy = native
        proxy.requestId = "session:msg"
        proxy.provider = "relay"
        proxy.costIsEstimated = false
        proxy.costUSD = 0.125
        proxy.outputTokens = 10
        proxy.projectPath = nil
        proxy.dataOrigin = .ccSwitchProxy
        for (i, events) in [[native,proxy], [proxy,native]].enumerated() {
            let path = root.appendingPathComponent("order\(i).db")
            for sample in events + events { try UsageStore(fileURL: path).appendTokenEvent(sample) }
            let store = try UsageStore(fileURL: path)
            let rows = try store.loadAllTokenEvents()
            XCTAssertEqual(rows.count, 1)
            XCTAssertEqual(rows.first?.dataOrigin, .agent)
            XCTAssertEqual(rows.first?.costUSD, 0.125)
            XCTAssertEqual(rows.first?.outputTokens, 50)
            XCTAssertEqual(rows.first?.projectPath, "/tmp/project")
            XCTAssertEqual(rows.first?.costIsEstimated, false)
            XCTAssertEqual(try store.totalCost(), 0.125)
        }
    }

    func testClaudeStreamingMergeAcrossFilesAndRestarts() throws {
        let line = #"{"type":"assistant","cwd":"/p","timestamp":"2026-09-21T14:13:20Z","message":{"id":"msg","model":"test","usage":{"input_tokens":100,"output_tokens":50}}}"# + "\n"
        let more = #"{"type":"assistant","timestamp":"2026-09-21T14:13:21Z","message":{"id":"msg","model":"test","usage":{"output_tokens":55}}}"# + "\n"
        try Data((line + more).utf8).write(to: root.appendingPathComponent("test.jsonl"))
        try Data(line.utf8).write(to: root.appendingPathComponent("copy.jsonl"))
        let events = ClaudeCodeAdapter(projectsDirectory: root).pollNewEvents()
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.inputTokens, 100)
        XCTAssertEqual(events.first?.outputTokens, 55)
        XCTAssertEqual(events.first?.projectPath, "/p")
        try UsageStore(fileURL: file).commit(events: events, offsets: [:])
        var next = try XCTUnwrap(events.first)
        next.inputTokens = 0
        next.outputTokens = 77
        let store = try UsageStore(fileURL: file)
        try store.commit(events: [next] + events, offsets: [:])
        let rows = try store.loadAllTokenEvents()
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.totalTokens, 177)
        XCTAssertEqual(try store.latestEvents(limit: 1), rows)
    }

    func testMissingIDsAndDifferentSourcesCannotConsumeEachOther() throws {
        let store = try UsageStore(fileURL: file)
        var other = event()
        other.source = .codexCLI
        other.dataOrigin = .ccSwitchProxy
        let samples = [event(), other, event(nil), event(" "), event("session:")]
        let resolved = ProviderAttribution().resolve(samples)
        XCTAssertEqual(resolved.count, samples.count)
        try store.commit(events: resolved, offsets: [:])
        XCTAssertEqual(try store.loadAllTokenEvents().count, samples.count)
    }

    func testDelayedCodexMatchingRequiresUniqueRowsInBothDirections() throws {
        var native = event(nil)
        native.source = .codexCLI
        native.logEventID = "native-one"
        var other = native
        other.logEventID = "native-two"
        var proxy = native
        proxy.dataOrigin = .ccSwitchProxy
        proxy.logEventID = nil
        proxy.requestId = "one"
        var otherProxy = proxy
        otherProxy.requestId = "two"
        var wrongCache = proxy
        wrongCache.cacheReadTokens -= 1
        wrongCache.cacheWriteTokens += 1
        var late = proxy
        late.timestamp.addTimeInterval(121)
        var unrelated = proxy
        unrelated.source = .claudeCode
        for (index, events) in [[native, other, proxy], [proxy, otherProxy, native], [native, wrongCache],
                                [late, native], [native, unrelated]].enumerated() {
            let store = try UsageStore(fileURL: root.appendingPathComponent("ambiguous-\(index).db"))
            try store.commit(events: events, offsets: [:], pricing: .catalogDefault, matchCodexProxies: true)
            let stored = try store.loadAllTokenEvents()
            XCTAssertEqual(stored.count, events.count)
            XCTAssertTrue(stored.filter { $0.logEventID != nil }.allSatisfy { $0.requestId == nil })
        }
    }

    func testDelayedCodexMatchAndCursorRollBackAsOneTransaction() throws {
        var native = event(nil)
        native.source = .codexCLI
        native.logEventID = "stable"
        var proxy = native
        proxy.dataOrigin = .ccSwitchProxy
        proxy.logEventID = nil
        proxy.requestId = "relay"
        proxy.costIsEstimated = false
        proxy.costUSD = 0.75
        let store = try UsageStore(fileURL: file)
        try store.appendTokenEvent(native)
        func commitProxy() throws -> UsageStore.CommitResult {
            try store.commit(events: [proxy], offsets: ["proxy": 2], pricing: .catalogDefault, matchCodexProxies: true)
        }
        for (action, failure) in [("DELETE", "ABORT,'test'"), ("UPDATE", "IGNORE"), ("DELETE", "IGNORE")] {
            try sql("CREATE TRIGGER fail BEFORE \(action) ON token_event BEGIN SELECT RAISE(\(failure)); END")
            XCTAssertThrowsError(try commitProxy(), action)
            XCTAssertEqual(try store.loadAllTokenEvents(), [native], action)
            XCTAssertTrue(try store.loadAdapterOffsets().isEmpty, action)
            try sql("DROP TRIGGER fail")
        }
        XCTAssertEqual(try commitProxy().costDelta, proxy.costUSD - native.costUSD, accuracy: 0.000001)
        XCTAssertEqual(try store.loadAdapterOffsets()["proxy"], 2)
        XCTAssertFalse(try commitProxy().changed)
        XCTAssertFalse(try store.commit(events: [native], offsets: [:]).changed)
        let rows = try store.loadAllTokenEvents()
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.logEventID, "stable")
        XCTAssertEqual(rows.first?.requestId, "relay")
        XCTAssertEqual(rows.first?.costUSD, 0.75)
    }

    func testClaudeStreamAcrossLocalMidnightKeepsInitialDayInEitherOrder() throws {
        let midnight = Calendar.current.startOfDay(for: now)
        var first = event("message")
        first.timestamp = midnight.addingTimeInterval(-1)
        var last = event("session:message")
        last.timestamp = midnight.addingTimeInterval(1)
        last.inputTokens = 0
        last.outputTokens = 75
        for (index, order) in [[first, last], [last, first]].enumerated() {
            let url = root.appendingPathComponent("midnight-\(index).db")
            for item in order { try UsageStore(fileURL: url).appendTokenEvent(item) }
            let store = try UsageStore(fileURL: url)
            let previous = try store.totals(in: UsagePeriod.day.dateInterval(containing: first.timestamp))
            XCTAssertEqual(previous.input, first.inputTokens)
            XCTAssertEqual(previous.output, last.outputTokens)
            XCTAssertEqual(try store.totals(in: UsagePeriod.day.dateInterval(containing: last.timestamp)).tokens, 0)
        }
    }

    func testExactAndCountMatchesAreScopedToAgent() throws {
        var claude = event()
        var codex = event()
        codex.source = .codexCLI
        var first = claude
        first.provider = "relay-a"
        first.dataOrigin = .ccSwitchProxy
        var second = codex
        second.provider = "relay-b"
        second.dataOrigin = .ccSwitchProxy
        let attribution = ProviderAttribution()
        for round in 0..<2 {
            if round == 1 {
                claude.requestId = " "
                codex.requestId = nil
            }
            let resolved = attribution.resolve([claude, codex, first, second])
            XCTAssertEqual(resolved.count, 2)
            XCTAssertEqual(resolved.first { $0.source == .claudeCode }?.provider, "relay-a")
            XCTAssertEqual(resolved.first { $0.source == .codexCLI }?.provider, "relay-b")
            XCTAssertTrue(resolved.allSatisfy { $0.dataOrigin == .agent && $0.normalizedRequestId == "msg" })
        }
    }

    func testCodexQuotaOnlyRestartResetAndTruncation() throws {
        let log = root.appendingPathComponent("rollout.jsonl")
        let head = #"{"type":"session_meta","payload":{"cwd":"/p","model":"m"}}"# + "\n"
        func row(_ value: Int, _ last: Int? = nil) throws -> String {
            var info = ["total_token_usage":["output_tokens":value,"total_tokens":value]]
            if let last { info["last_token_usage"] = ["output_tokens":last,"total_tokens":last] }
            let payload: [String:Any] = ["type":"token_count","info":info]
            let data = try JSONSerialization.data(withJSONObject:["type":"event_msg","payload":payload] as [String:Any])
            return String(decoding:data,as:UTF8.self) + "\n"
        }
        let prefix = try head + row(100,100) + row(100,100)
        try Data(prefix.utf8).write(to: log)
        func reader(_ offsets: [String:UInt64]) -> CodexCLIAdapter {
            CodexCLIAdapter(sessionsDirectory:root, initialOffsets:offsets, configFileURL:root.appendingPathComponent("empty"))
        }
        let initial = reader([log.path:0])
        XCTAssertEqual(initial.pollNewEvents().map(\.outputTokens), [100])
        let resumed = reader(initial.currentOffsets)
        try Data((prefix + row(115) + row(3,3) + row(10)).utf8).write(to: log)
        let events = resumed.pollNewEvents()
        XCTAssertEqual(events.map(\.outputTokens), [15,3,7])
        XCTAssertEqual(events.first?.projectPath, "/p")
        try Data((head + row(8,8)).utf8).write(to: log)
        XCTAssertEqual(resumed.pollNewEvents().map(\.outputTokens), [8])
    }

    func testProjectTimingClipsTurnSpansAndIgnoresMissingEndOrDuplicates() {
        let interval = DateInterval(start: now, duration: 60)
        var s = AgentSession(event: .init(sessionID: "one", source: .codexCLI,
            timestamp: now.addingTimeInterval(-15), kind: .started, projectPath: "/p"))
        let incomplete = AgentTaskRecord(session: s)
        s.apply(.init(sessionID: "one", source: .codexCLI, timestamp: now.addingTimeInterval(40), kind: .completed))
        let done = AgentTaskRecord(session: s)
        XCTAssertEqual(UsageStats.projectDurations([incomplete,done,done], in: interval), ["/p":40])
    }

    func testMenuAndProjectTotalsUseSameHalfOpenInterval() throws {
        let store = try UsageStore(fileURL: file)
        let interval = UsagePeriod.day.dateInterval(containing: now)
        var second = event("two")
        second.projectPath = nil
        var nextDay = event("tomorrow")
        nextDay.timestamp = interval.end
        try store.commit(events: [event(),second,nextDay], offsets: [:])
        let menu = try store.totals(in: interval)
        let stats = UsageStats.snapshot(events: try store.loadAllTokenEvents(),period:.day,groupBy:.project,now:now)
        XCTAssertEqual(menu.tokens, 2000)
        XCTAssertEqual(menu.tokens, stats.totalTokens)
        XCTAssertEqual(menu.cost, stats.totalCostUSD)
        XCTAssertEqual(Set(stats.breakdown.map(\.key)), ["/tmp/project","__unknown_project__"])
        XCTAssertEqual(try store.latestEvents(limit: 1).first?.timestamp, interval.end)
    }
}
