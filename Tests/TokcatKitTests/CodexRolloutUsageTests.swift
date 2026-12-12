import Foundation
import XCTest
@testable import TokcatKit

final class CodexRolloutUsageTests: XCTestCase {
    private var root: URL!
    private var logs: URL { root.appendingPathComponent("sessions") }
    private var db: URL { root.appendingPathComponent("usage.sqlite3") }
    private var config: URL { root.appendingPathComponent("config.toml") }
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func adapter(_ offsets: [String: UInt64] = [:]) -> CodexCLIAdapter {
        CodexCLIAdapter(sessionsDirectory: logs, initialOffsets: offsets, configFileURL: config)
    }

    private func put(_ name: String, _ text: String) throws -> URL {
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let file = logs.appendingPathComponent(name + ".jsonl")
        try Data(text.utf8).write(to: file)
        return file
    }

    private func meta(_ id: String = "nativeID") -> String {
        #"{"type":"session_meta","payload":{"id":"\#(id)","cwd":"/repo","model_provider":"test","model":"gpt-5"}}"# + "\n"
    }

    private func usage(_ total: Int, _ last: Int, time: TimeInterval = 0) -> String {
        let stamp = ISO8601DateFormatter().string(from: now.addingTimeInterval(time))
        return #"{"type":"event_msg","timestamp":"\#(stamp)","payload":{"type":"token_count","info":{"total_token_usage":{"output_tokens":\#(total)},"last_token_usage":{"output_tokens":\#(last)}}}}"# + "\n"
    }

    func testStreamSkipsLargeRecordsAndKeepsCompleteBoundary() throws {
        let long = String(repeating: "x", count: 2 * 65_536 + 7)
        let utf8 = String(repeating: "a", count: 65_535) + "测试"
        let finished = utf8 + "\n" + long + "\nlast\n\n"
        let file = try put("rollout", finished + "partial")
        var lines: [String] = []
        let cursor = try JSONLStream.scan(file, maxLineBytes: 66_000) { data, _ in
            lines.append(String(decoding: data, as: UTF8.self))
        }
        XCTAssertEqual(lines, [utf8, "last"])
        XCTAssertEqual(cursor, UInt64(finished.utf8.count))
        _ = try put("rollout", finished + "partial line\n")
        let next = try JSONLStream.scan(file, from: cursor) { data, _ in
            XCTAssertEqual(String(decoding: data, as: UTF8.self), "partial line")
        }
        XCTAssertEqual(next, cursor + 13)
        XCTAssertThrowsError(try JSONLStream.scan(file, to: next + 1) { _, _ in })
    }

    func testUnselectedProfileDoesNotReplaceGlobalPricingDefaults() throws {
        try """
        model = 'gpt-5' # visible when the rollout lacks metadata
        model_provider = "relay"
        [model_providers."relay"]
        name = 'Gateway #1'
        [profiles.other]
        model = 'other-model'
        model_provider = "other-provider"
        """.write(to: config, atomically: true, encoding: .utf8)
        let file = try put("missing-context", usage(10, 10))
        let event = try XCTUnwrap(adapter([file.path: 0]).pollNewEvents().first)
        XCTAssertEqual(event.model, "gpt-5")
        XCTAssertEqual(event.provider, "Gateway #1")
        XCTAssertEqual(event.providerId, "relay")
    }

    func testLastOnlyPrefixDoesNotGetBilledAgainByFirstCumulativeRow() {
        var parser = CodexRolloutUsage()
        let last = #"{"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"output_tokens":5}}}}"#
        let total = #"{"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"output_tokens":12}}}}"#
        XCTAssertEqual(parser.consume(Data(last.utf8))?.output, 5)
        XCTAssertEqual(parser.consume(Data(last.utf8))?.output, 5)
        XCTAssertEqual(parser.consume(Data(total.utf8))?.output, 2)
        XCTAssertNil(parser.consume(Data(total.utf8)))
        var resumed = CodexRolloutUsage()
        _ = resumed.consume(Data(last.utf8), emit: false)
        XCTAssertEqual(resumed.consume(Data(usage(1_005, 10).utf8))?.output, 10)
        XCTAssertEqual(resumed.consume(Data(usage(1_015, 10).utf8))?.output, 10)
    }

    func testMalformedCountersCannotPoisonNextDelta() {
        var parser = CodexRolloutUsage()
        _ = parser.consume(Data(usage(15, 15).utf8))
        for value in ["true", "1.5", "-12", "\"n/a\"", "\(Int.max)"] {
            let line = #"{"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1,"output_tokens":\#(value)}}}}"#
            XCTAssertNil(parser.consume(Data(line.utf8)))
        }
        XCTAssertEqual(parser.consume(Data(usage(20, 20).utf8))?.output, 5)
    }

    func testUnfinishedBootstrapRecordIsCountedWhenNewlineArrives() throws {
        let record = meta() + usage(11, 11) + usage(16, 5, time: 1)
        let file = try put("partial", String(record.dropLast(17)))
        let live = adapter()
        XCTAssertTrue(live.pollNewEvents().isEmpty)
        _ = try put("partial", String(record.dropLast()))
        XCTAssertTrue(live.pollNewEvents().isEmpty)
        _ = try put("partial", record)
        XCTAssertEqual(live.pollNewEvents().map(\.outputTokens), [5])
        XCTAssertEqual(live.currentOffsets[JSONLOffsetReader.normalizePath(file.path)], UInt64(record.utf8.count))
        XCTAssertTrue(live.pollNewEvents().isEmpty)
    }

    func testDuplicatePathsDedupedInBatchAcrossRestartsAndAfterProxyMatch() throws {
        let store = try UsageStore(fileURL: db)
        let live = adapter()
        XCTAssertTrue(live.pollNewEvents(now: now).isEmpty)
        let text = meta() + usage(15, 15)
        _ = try put("one", text)
        _ = try put("copy", text)
        _ = try put("different", meta("other") + usage(15, 15))
        let events = live.pollNewEvents()
        XCTAssertEqual(events.count, 2)
        XCTAssertTrue(events.allSatisfy { $0.requestId == nil && $0.logEventID != nil })
        var event = try XCTUnwrap(events.first)
        var proxy = event
        proxy.dataOrigin = .ccSwitchProxy
        proxy.logEventID = nil
        proxy.requestId = "relay-1"
        proxy.provider = "gateway"
        proxy.costUSD = 0.75
        proxy.costIsEstimated = false
        let matched = ProviderAttribution().resolve([event, proxy])
        XCTAssertEqual(matched.count, 1)
        event = try XCTUnwrap(matched.first)
        XCTAssertEqual(event.requestId, "relay-1")
        XCTAssertEqual(event.logEventID, events.first?.logEventID)
        try store.commit(events: [event] + events.dropFirst(), offsets: live.drainDirtyOffsets())
        let reopened = try UsageStore(fileURL: db)
        let copy = try put("copy-after-restart", text)
        let replay = adapter([copy.path: 0])
        let again = replay.pollNewEvents()
        XCTAssertEqual(again.count, 1)
        let commit = try reopened.commit(events: again, offsets: replay.drainDirtyOffsets())
        XCTAssertFalse(commit.changed)
        let rows = try reopened.loadAllTokenEvents()
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.first { $0.requestId == "relay-1" }?.costUSD, 0.75)
        XCTAssertEqual(Set(rows.compactMap(\.logEventID)).count, 2)
    }

    func testCopiedHistoryAndUndatedRowsOnlyAdvanceBaselineOnDiscovery() throws {
        let live = adapter()
        XCTAssertTrue(live.pollNewEvents(now: now.addingTimeInterval(0.75)).isEmpty)
        let noDate = #"{"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"output_tokens":110}}}}"# + "\n"
        let text = meta() + usage(100, 100, time: -3_600) + noDate + usage(115, 5)
        _ = try put("moved", text)
        XCTAssertEqual(live.pollNewEvents().map(\.outputTokens), [5])
        _ = try put("moved", text + usage(115, 5, time: 1) + usage(122, 7, time: 2))
        XCTAssertEqual(live.pollNewEvents().map(\.outputTokens), [7])
    }

    func testFirstReadAfterEnableSkipsDisabledIntervalThenResumes() throws {
        let live = adapter()
        let hub = CompositeAgentAdapter(adapters: [live], enabled: [.codexCLI])
        let first = meta() + usage(100, 100)
        _ = try put("existing", first)
        XCTAssertTrue(hub.pollNewEvents().isEmpty)
        _ = try put("existing", first + usage(102, 2))
        XCTAssertEqual(hub.pollNewEvents().map(\.outputTokens), [2])
        hub.setEnabled([])
        _ = try put("existing", first + usage(102, 2) + usage(120, 18))
        _ = try put("disabled", meta("disabled") + usage(50, 50))
        XCTAssertTrue(hub.pollNewEvents().isEmpty)
        hub.setEnabled([.codexCLI])
        XCTAssertTrue(hub.pollNewEvents().isEmpty)
        _ = try put("existing", first + usage(102, 2) + usage(120, 18) + usage(125, 5))
        XCTAssertEqual(hub.pollNewEvents().map(\.outputTokens), [5])
    }

    func testForkDoesNotChargeInheritedUsageAndEqualTimestampsKeepDistinctCounters() throws {
        let stamp = ISO8601DateFormatter().string(from: now)
        let fork = #"{"type":"session_meta","timestamp":"\#(stamp)","payload":{"id":"fork","forked_from_id":"previous","model":"custom"}}"# + "\n"
        let text = fork + usage(100, 100, time: -60) + usage(105, 5) + usage(108, 3)
        let file = try put("fork", text)
        let rows = adapter([file.path: 0]).pollNewEvents()
        XCTAssertEqual(rows.map(\.outputTokens), [5, 3])
        XCTAssertEqual(Set(rows.compactMap(\.logEventID)).count, 2)
    }
}
