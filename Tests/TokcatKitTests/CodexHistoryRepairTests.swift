import XCTest
@testable import TokcatKit

final class CodexHistoryRepairTests: XCTestCase {
    private var tempDir: URL!
    private var storeURL: URL!

    override func setUp() {
        super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tokcat-codex-repair-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        storeURL = tempDir.appendingPathComponent("store.sqlite3")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    private let stamp = "2026-07-13T10:00:03.000Z"
    private var sampleEvent: TokenEvent {
        TokenEvent(timestamp: AgentDateParsing.parseISO8601(stamp)!, source: .codexCLI, model: "codex",
                   inputTokens: 10, outputTokens: 20, costUSD: 0.001)
    }

    private func writeRollout(_ id: String, model: String = "gpt-5") throws -> String {
        let meta = #"{"type":"session_meta","payload":{"id":"\#(id)","model":"\#(model)","model_provider":"relay","cwd":"/project"}}"#
        let usage = #"{"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":10,"output_tokens":20}}}}"#
        try Data((meta + "\n" + usage + "\n").utf8).write(to: tempDir.appendingPathComponent(id + ".jsonl"))
        var parser = CodexRolloutUsage()
        _ = parser.consume(Data(meta.utf8))
        return try XCTUnwrap(parser.consume(Data(usage.utf8))?.logEventID)
    }

    private func prepare(_ store: UsageStore) throws -> CodexHistoryRepair.Plan {
        try CodexHistoryRepair.prepare(store: store, pricingTable: .catalogDefault, sessionsDirectory: tempDir,
                                       configFileURL: tempDir.appendingPathComponent("missing.toml"))
    }

    func testStaleRepairCannotOverwriteNewerProxyAttribution() throws {
        let store = try UsageStore(fileURL: storeURL)
        _ = try writeRollout("session")
        try store.appendTokenEvent(sampleEvent)
        let plan = try prepare(store)
        var updated = try XCTUnwrap(store.loadAllTokenEvents().first)
        updated.provider = "New provider"
        updated.providerId = "new-relay"
        updated.requestId = "request"
        updated.costUSD = 0.5
        updated.costIsEstimated = false
        try store.updateTokenEventAttribution(updated)
        XCTAssertEqual(try plan.apply(to: store).updatedEvents, 0)
        XCTAssertEqual(try store.loadAllTokenEvents(), [updated])
        XCTAssertEqual(try prepare(store).apply(to: store).updatedEvents, 1)
        updated.model = "gpt-5"
        XCTAssertEqual(try store.loadAllTokenEvents(), [updated])
    }

    func testNativeIdentityDisambiguatesSameSecondAndCounts() throws {
        let store = try UsageStore(fileURL: storeURL)
        let id = try writeRollout("one")
        _ = try writeRollout("two", model: "gpt-5.4")
        var native = sampleEvent
        native.logEventID = id
        var mismatch = sampleEvent
        mismatch.projectPath = "/other"
        try store.commit(events: [native, sampleEvent, mismatch], offsets: [:])
        let plan = try prepare(store)
        XCTAssertEqual(try plan.apply(to: store).updatedEvents, 1)
        let events = try store.loadAllTokenEvents()
        XCTAssertEqual(events.filter { $0.logEventID == nil }.map(\.model), ["codex", "codex"])
        XCTAssertEqual(events.first { $0.logEventID == id }?.model, "gpt-5")
    }

    func testRepairWindowAndUnrelatedConfigDoNotChangeOtherRows() throws {
        let store = try UsageStore(fileURL: storeURL)
        _ = try writeRollout("one")
        let config = tempDir.appendingPathComponent("config.toml")
        try Data("model = \"unrelated\"\nmodel_provider = \"unrelated\"\n".utf8).write(to: config)
        var boundary = sampleEvent, outOfRange = sampleEvent
        boundary.timestamp.addTimeInterval(180)
        outOfRange.timestamp.addTimeInterval(-181)
        var proxy = sampleEvent
        proxy.dataOrigin = .ccSwitchProxy
        try store.commit(events: [boundary, outOfRange, proxy], offsets: [:])
        let result = try CodexHistoryRepair.repair(store: store, pricingTable: .catalogDefault,
                                                   sessionsDirectory: tempDir, configFileURL: config)
        XCTAssertEqual(result.scannedEvents, 2)
        XCTAssertEqual(result.updatedEvents, 1)
        let events = try store.loadAllTokenEvents()
        XCTAssertEqual(events.first { $0.timestamp == boundary.timestamp }?.model, "gpt-5")
        XCTAssertEqual(events.first { $0.timestamp == outOfRange.timestamp }?.model, "codex")
        XCTAssertEqual(events.first { $0.dataOrigin == .ccSwitchProxy }?.model, "codex")
    }

    func testRepairDoesNotApplyTodaysDefaultsToUnknownHistoricalModelOrProvider() throws {
        let store = try UsageStore(fileURL: storeURL)
        let row = #"{"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":10,"output_tokens":20}}}}"#
        try Data((row + "\n").utf8).write(to: tempDir.appendingPathComponent("unknown.jsonl"))
        let config = tempDir.appendingPathComponent("config.toml")
        try Data("model = \"future\"\nmodel_provider = \"today\"\n".utf8).write(to: config)
        try store.appendTokenEvent(sampleEvent)
        let result = try CodexHistoryRepair.repair(store: store, pricingTable: .catalogDefault,
                                                   sessionsDirectory: tempDir, configFileURL: config)
        XCTAssertEqual(result.updatedEvents, 0)
        XCTAssertEqual(try store.loadAllTokenEvents(), [sampleEvent])
    }

    func testNoIncompleteCodexRowsSkipsRollouts() throws {
        let file = tempDir.appendingPathComponent("rollout.jsonl")
        try Data("{}\n".utf8).write(to: file)
        let store = try UsageStore(fileURL: storeURL)
        func checkSkipped() throws {
            let result = try CodexHistoryRepair.repair(
                store: store, pricingTable: .catalogDefault, sessionsDirectory: tempDir,
                configFileURL: tempDir.appendingPathComponent("missing.toml"))
            XCTAssertEqual(result, .init())
        }
        try checkSkipped()
        let event = TokenEvent(timestamp: Date(), source: .codexCLI, model: "gpt-5",
                               provider: "OpenAI", providerId: "openai",
                               inputTokens: 120, outputTokens: 40, costUSD: 0.001)
        var other = event
        other.source = .claudeCode
        other.provider = nil
        try store.commit(events: [event, other], offsets: [:])
        try checkSkipped()

        var noModel = event, noProvider = event, noID = event
        noModel.model = "codex"
        noProvider.provider = nil
        noID.providerId = ""
        try store.commit(events: [noModel, noProvider, noID], offsets: [:])
        XCTAssertEqual(try store.loadCodexRepairCandidates().count, 3)
    }

    func testRepairsCodexPlaceholderModelAndProvider() throws {
        let sessions = tempDir.appendingPathComponent("sessions/2026/07/13", isDirectory: true)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let file = sessions.appendingPathComponent("rollout.jsonl")
        let lines = [
            #"{"timestamp":"2026-07-13T10:00:00.000Z","type":"session_meta","payload":{"model_provider":"custom"}}"#,
            #"{"timestamp":"2026-07-13T10:00:01.000Z","type":"turn_context","payload":{"model":"grok-4.5"}}"#,
            #"{"timestamp":"2026-07-13T10:00:03.000Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":120,"cached_input_tokens":20,"output_tokens":40,"reasoning_output_tokens":0,"total_tokens":160},"total_token_usage":{"input_tokens":120,"cached_input_tokens":20,"output_tokens":40,"reasoning_output_tokens":0,"total_tokens":160}}}}"#
        ]
        try (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)

        let config = tempDir.appendingPathComponent("config.toml")
        try """
        model_provider = "custom"
        model = "grok-4.5"
        [model_providers.custom]
        name = "custom"
        base_url = "https://botcf.com/v1"
        """.write(to: config, atomically: true, encoding: .utf8)

        let store = try UsageStore(fileURL: storeURL)
        let ts = AgentDateParsing.parseISO8601("2026-07-13T10:00:03.000Z")!
        try store.appendTokenEvent(
            TokenEvent(
                timestamp: ts,
                source: .codexCLI,
                model: "codex",
                inputTokens: 100,
                outputTokens: 40,
                cachedTokens: 20,
                costUSD: 0.001,
                costIsEstimated: true
            )
        )

        let summary = try CodexHistoryRepair.repair(
            store: store,
            pricingTable: .catalogDefault,
            sessionsDirectory: tempDir.appendingPathComponent("sessions"),
            configFileURL: config
        )
        XCTAssertEqual(summary.updatedEvents, 1)

        let events = try store.loadAllTokenEvents()
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].model, "grok-4.5")
        XCTAssertEqual(events[0].providerId, "custom")
        XCTAssertEqual(events[0].provider, "botcf")
    }
}
