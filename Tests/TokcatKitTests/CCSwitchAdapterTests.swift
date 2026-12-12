import XCTest
import SQLite3
@testable import TokcatKit

final class CCSwitchAdapterTests: XCTestCase {
    private var tempURL: URL!

    override func setUp() {
        super.setUp()
        tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("cc-switch-test-\(UUID().uuidString).db")
        try? FileManager.default.removeItem(at: tempURL)
        try! seedDatabase(at: tempURL)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempURL)
        super.tearDown()
    }

    func testReadsProxyRowsWithProviderAndReportedCost() throws {
        let adapter = CCSwitchAdapter(databaseURL: tempURL, initialOffsets: [:])
        let events = adapter.pollNewEvents()
        XCTAssertEqual(events.count, 2)

        let botcf = events.first { $0.providerId == "prov-botcf" }
        XCTAssertNotNil(botcf)
        XCTAssertEqual(botcf?.source, .claudeCode)
        XCTAssertEqual(botcf?.model, "claude-sonnet-5")
        XCTAssertEqual(botcf?.providerId, "prov-botcf")
        XCTAssertTrue(botcf?.provider?.contains("botcf_chatgpt") == true)
        XCTAssertEqual(botcf?.costUSD ?? -1, 1.25, accuracy: 0.0001)
        XCTAssertEqual(botcf?.costIsEstimated, false)
        XCTAssertEqual(botcf?.inputTokens, 1000)
        XCTAssertEqual(botcf?.outputTokens, 200)

        let or = events.first { $0.providerId == "prov-or" }
        XCTAssertEqual(or?.source, .codexCLI)
        XCTAssertEqual(or?.model, "gpt-5.4")
        XCTAssertTrue(or?.provider?.contains("OpenRouter") == true)
        // Reported cost 0 → estimate from model_pricing * multiplier 2.0
        // 500/1e6*2.5 + 100/1e6*15 = 0.00125 + 0.0015 = 0.00275 * 2 = 0.0055
        XCTAssertEqual(or?.costUSD ?? -1, 0.0055, accuracy: 0.00001)
        XCTAssertEqual(or?.costIsEstimated, true)
    }

    func testIgnoresSessionReimports() {
        let adapter = CCSwitchAdapter(databaseURL: tempURL, initialOffsets: [:])
        _ = adapter.pollNewEvents()
        // codex_session row must not appear
        let second = adapter.pollNewEvents()
        XCTAssertTrue(second.isEmpty)
        // Ensure watermark advanced past seeded proxy rows.
        let offsets = adapter.currentOffsets
        XCTAssertGreaterThan(offsets["cc-switch:proxy_request_logs:created_at"] ?? 0, 0)
    }

    func testAttributionRefreshesAfterWALChangesWithoutAnyNewRequest() throws {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(tempURL.path, &handle), SQLITE_OK)
        let db = try XCTUnwrap(handle)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0;", nil, nil, nil), SQLITE_OK)
        // Create the WAL and its shared-memory index before opening a read-only connection.
        XCTAssertEqual(sqlite3_exec(db, "UPDATE providers SET notes='seed';", nil, nil, nil), SQLITE_OK)
        let adapter = CCSwitchAdapter(databaseURL: tempURL)
        func relay() -> String? {
            adapter.makeAttribution(from: Date(timeIntervalSince1970: 0), to: Date(timeIntervalSince1970: 5_000))
                .proxyByRequestId["r1"]?.providerDisplayName
        }
        XCTAssertEqual(adapter.pollNewEvents().count, 2)
        XCTAssertTrue(relay()?.contains("botcf_chatgpt") == true)
        for name in ["RelayA", "RelayB"] {
            let sql = "UPDATE providers SET name='\(name)' WHERE id='prov-botcf';"
            XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
            XCTAssertTrue(adapter.pollNewEvents().isEmpty)
            XCTAssertTrue(relay()?.contains(name) == true)
        }
    }

    func testBackfillYieldsBetweenPagesAndRespectsDisabledSource() throws {
        let usageURL = tempURL.appendingPathExtension("usage")
        defer { try? FileManager.default.removeItem(at: usageURL) }
        let store = try UsageStore(fileURL: usageURL)
        let proxy = CCSwitchAdapter(databaseURL: tempURL)
        let hub = CompositeAgentAdapter(adapters: [proxy], enabled: [.ccSwitch])
        let ingestion = UsageIngestion(store: store, adapters: hub, proxy: proxy, enabled: [.ccSwitch],
                                       pricing: .catalogDefault)
        try store.commit(events: [
            .init(timestamp: Date(timeIntervalSince1970: 1_000), source: .claudeCode, model: "claude-sonnet-5",
                  requestId: "r1", inputTokens: 1_000, outputTokens: 200, costUSD: 0),
            .init(timestamp: Date(timeIntervalSince1970: 2_000), source: .codexCLI, model: "gpt-5.4",
                  requestId: "r2", inputTokens: 500, outputTokens: 100, costUSD: 0)
        ], offsets: [:])
        _ = try ingestion.snapshot()
        let first = try XCTUnwrap(ingestion.backfillProviders(after: nil, limit: 1))
        XCTAssertEqual(first.scanned, 1)
        XCTAssertEqual(first.updated, 1)
        XCTAssertEqual(try ingestion.snapshot().snapshot?.allTimeCost, 1.25)
        let cursor = try XCTUnwrap(first.nextCursor)
        ingestion.setEnabled([])
        XCTAssertNil(try ingestion.backfillProviders(after: cursor, limit: 1))
        XCTAssertEqual(try store.loadTokenEventsNeedingProviderBackfill().count, 1)
        ingestion.setEnabled([.ccSwitch])
        let incoming = TokenEvent(timestamp: Date(timeIntervalSince1970: 3_000), source: .codexCLI,
                                  model: "new", inputTokens: 1, outputTokens: 0, costUSD: 0.05)
        try store.appendTokenEvent(incoming)
        let second = try XCTUnwrap(ingestion.backfillProviders(after: cursor, through: first.lastRowID, limit: 5))
        XCTAssertNil(second.nextCursor)
        XCTAssertEqual(second.scanned, 1)
        XCTAssertEqual(second.updated, 1)
        XCTAssertEqual(try store.loadTokenEventsNeedingProviderBackfill(), [incoming])
        XCTAssertEqual(try store.loadAllTokenEvents().map(\.providerId), ["prov-botcf", "prov-or", nil])
    }

    func testBackfillCannotClaimAnAmbiguousOrAlreadyBilledRequestOnAnotherPage() throws {
        for scenario in ["unique", "ambiguous", "claimed"] {
            let usageURL = tempURL.appendingPathExtension(scenario)
            defer { try? FileManager.default.removeItem(at: usageURL) }
            let store = try UsageStore(fileURL: usageURL)
            let proxy = CCSwitchAdapter(databaseURL: tempURL)
            let hub = CompositeAgentAdapter(adapters: [proxy], enabled: [.ccSwitch])
            let ingestion = UsageIngestion(store: store, adapters: hub, proxy: proxy, enabled: [.ccSwitch],
                                           pricing: .catalogDefault)
            var native = TokenEvent(timestamp: Date(timeIntervalSince1970: 2_100), source: .codexCLI,
                                    model: "gpt-5.4", inputTokens: 500, outputTokens: 100, costUSD: 0.01)
            native.logEventID = "first"
            try store.appendTokenEvent(native)
            if scenario != "unique" {
                native.logEventID = "second"
                native.timestamp = Date(timeIntervalSince1970: 1_900)
                if scenario == "claimed" {
                    native.provider = "OpenRouter"
                    native.requestId = "session:r2"
                }
                try store.appendTokenEvent(native)
            }
            var cursor: Int64?
            repeat {
                cursor = try ingestion.backfillProviders(after: cursor, limit: 1)?.nextCursor
            } while cursor != nil
            let rows = try store.loadAllTokenEvents()
            XCTAssertEqual(rows.filter { $0.normalizedRequestId == "r2" }.count, scenario == "ambiguous" ? 0 : 1, scenario)
            let first = try XCTUnwrap(rows.first { $0.logEventID == "first" })
            XCTAssertEqual(first.providerId, scenario == "unique" ? "prov-or" : nil, scenario)
        }
    }

    func testCodexProxyJoinsOnceAcrossPollsAndRestartsInEitherOrder() throws {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(tempURL.path, &handle), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(handle, "UPDATE proxy_request_logs SET total_cost_usd='0.75' WHERE request_id='r2';",
                                    nil, nil, nil), SQLITE_OK)
        sqlite3_close(handle)
        for initial: Set<AgentSource> in [[.codexCLI], [.ccSwitch], [.codexCLI, .ccSwitch]] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let url = directory.appendingPathComponent("usage.db")
            let file = directory.appendingPathComponent("rollout.jsonl")
            let text = """
            {"type":"session_meta","payload":{"id":"session","model":"gpt-5.4","cwd":"/repo"}}
            {"type":"event_msg","timestamp":"1970-01-01T00:33:20Z","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":500,"output_tokens":100}}}}

            """
            try Data(text.utf8).write(to: file)
            let store = try UsageStore(fileURL: url)
            try store.saveAdapterOffset(filePath: JSONLOffsetReader.normalizePath(file.path), byteOffset: 0)
            func pipeline(_ enabled: Set<AgentSource>) throws -> UsageIngestion {
                let opened = try UsageStore(fileURL: url)
                let offsets = try opened.loadAdapterOffsets()
                let codex = CodexCLIAdapter(sessionsDirectory: directory, initialOffsets: offsets,
                                            configFileURL: directory.appendingPathComponent("empty"))
                let proxy = CCSwitchAdapter(databaseURL: tempURL, initialOffsets: offsets)
                let adapters = CompositeAgentAdapter(adapters: [codex, proxy], enabled: enabled)
                return UsageIngestion(store: opened, adapters: adapters, proxy: proxy, enabled: enabled,
                                      pricing: .catalogDefault)
            }
            _ = try pipeline(initial).poll(history: false)
            let live = try pipeline([.codexCLI, .ccSwitch])
            _ = try live.snapshot()
            let update = try live.poll(history: false)
            if let value = update.snapshot { XCTAssertEqual(value.allTimeCost, 2, accuracy: 0.000001) }
            let codex = try store.loadAllTokenEvents().filter { $0.source == .codexCLI }
            XCTAssertEqual(codex.count, 1, "\(initial)")
            XCTAssertEqual(codex.first?.dataOrigin, .agent)
            XCTAssertEqual(codex.first?.projectPath, "/repo")
            XCTAssertNotNil(codex.first?.logEventID)
            XCTAssertEqual(codex.first?.requestId, "r2")
            XCTAssertEqual(codex.first?.costUSD, 0.75)
            XCTAssertEqual(try store.totalCost(), 2, accuracy: 0.000001)
        }
    }

    func testWatermarkSkipsAlreadySeen() {
        let adapter = CCSwitchAdapter(
            databaseURL: tempURL,
            initialOffsets: ["cc-switch:proxy_request_logs:created_at": 2_000]
        )
        let events = adapter.pollNewEvents()
        XCTAssertTrue(events.isEmpty)
    }

    func testSameSecondLateRowsAndPaginationAcrossRestart() throws {
        let adapter = CCSwitchAdapter(databaseURL: tempURL)
        XCTAssertEqual(adapter.pollNewEvents().count, 2)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(tempURL.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = """
            WITH RECURSIVE seq(i) AS (SELECT 0 UNION ALL SELECT i+1 FROM seq WHERE i < 500)
            INSERT INTO proxy_request_logs(request_id,provider_id,app_type,model,output_tokens,created_at)
            SELECT 'a'||i,'prov-or','codex','gpt-5.4',10,2000 FROM seq
            """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        let first = adapter.pollNewEvents()
        XCTAssertEqual(first.count, 500)
        let resumed = CCSwitchAdapter(databaseURL: tempURL, initialOffsets: adapter.currentOffsets)
        let second = resumed.pollNewEvents()
        XCTAssertEqual(second.count, 1)
        XCTAssertEqual(Set((first + second).compactMap(\.requestId)).count, 501)
        XCTAssertTrue(resumed.pollNewEvents().isEmpty)
    }

    func testDelayedRequestAcrossSecondsAndMigrationFromTimestampOnly() throws {
        let key = "cc-switch:proxy_request_logs:created_at"
        let initial = CCSwitchAdapter(databaseURL: tempURL, initialOffsets: [key: 2000])
        XCTAssertTrue(initial.pollNewEvents().isEmpty)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(tempURL.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = """
            INSERT INTO proxy_request_logs(request_id,provider_id,app_type,model,output_tokens,created_at)
            VALUES ('new','prov-or','codex','gpt-5.4',10,2001),
                   ('late','prov-or','codex','gpt-5.4',20,1990)
            """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        let resumed = CCSwitchAdapter(databaseURL: tempURL, initialOffsets: initial.currentOffsets)
        XCTAssertEqual(resumed.pollNewEvents().compactMap(\.requestId), ["late","new"])
        XCTAssertEqual(resumed.currentOffsets[key], 2001)
        XCTAssertTrue(resumed.pollNewEvents().isEmpty)
    }

    // MARK: - Seed

    private func seedDatabase(at url: URL) throws {
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK, let db else {
            XCTFail("open seed db")
            return
        }
        defer { sqlite3_close(db) }

        let schema = """
            CREATE TABLE providers (
                id TEXT NOT NULL,
                app_type TEXT NOT NULL,
                name TEXT NOT NULL,
                settings_config TEXT NOT NULL DEFAULT '{}',
                website_url TEXT,
                category TEXT,
                created_at INTEGER,
                sort_index INTEGER,
                notes TEXT,
                icon TEXT,
                icon_color TEXT,
                meta TEXT NOT NULL DEFAULT '{}',
                is_current BOOLEAN NOT NULL DEFAULT 0,
                in_failover_queue BOOLEAN NOT NULL DEFAULT 0,
                cost_multiplier TEXT NOT NULL DEFAULT '1.0',
                limit_daily_usd TEXT,
                limit_monthly_usd TEXT,
                provider_type TEXT,
                PRIMARY KEY (id, app_type)
            );
            CREATE TABLE model_pricing (
                model_id TEXT PRIMARY KEY,
                display_name TEXT NOT NULL,
                input_cost_per_million TEXT NOT NULL,
                output_cost_per_million TEXT NOT NULL,
                cache_read_cost_per_million TEXT NOT NULL DEFAULT '0',
                cache_creation_cost_per_million TEXT NOT NULL DEFAULT '0'
            );
            CREATE TABLE proxy_request_logs (
                request_id TEXT PRIMARY KEY,
                provider_id TEXT NOT NULL,
                app_type TEXT NOT NULL,
                model TEXT NOT NULL,
                request_model TEXT,
                pricing_model TEXT,
                input_tokens INTEGER NOT NULL DEFAULT 0,
                output_tokens INTEGER NOT NULL DEFAULT 0,
                cache_read_tokens INTEGER NOT NULL DEFAULT 0,
                cache_creation_tokens INTEGER NOT NULL DEFAULT 0,
                input_cost_usd TEXT NOT NULL DEFAULT '0',
                output_cost_usd TEXT NOT NULL DEFAULT '0',
                cache_read_cost_usd TEXT NOT NULL DEFAULT '0',
                cache_creation_cost_usd TEXT NOT NULL DEFAULT '0',
                total_cost_usd TEXT NOT NULL DEFAULT '0',
                latency_ms INTEGER NOT NULL DEFAULT 0,
                first_token_ms INTEGER,
                duration_ms INTEGER,
                status_code INTEGER NOT NULL DEFAULT 200,
                error_message TEXT,
                session_id TEXT,
                provider_type TEXT,
                is_streaming INTEGER NOT NULL DEFAULT 0,
                cost_multiplier TEXT NOT NULL DEFAULT '1.0',
                created_at INTEGER NOT NULL,
                data_source TEXT NOT NULL DEFAULT 'proxy'
            );
            """
        guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK else {
            throw NSError(domain: "seed", code: 1)
        }

        let inserts = """
            INSERT INTO providers (id, app_type, name, cost_multiplier, provider_type, category, is_current)
            VALUES
              ('prov-botcf', 'claude-desktop', 'botcf_chatgpt', '1.0', NULL, 'custom', 1),
              ('prov-or', 'codex', 'OpenRouter', '2.0', NULL, 'aggregator', 1);

            INSERT INTO model_pricing (model_id, display_name, input_cost_per_million, output_cost_per_million, cache_read_cost_per_million, cache_creation_cost_per_million)
            VALUES ('gpt-5.4', 'GPT-5.4', '2.50', '15', '0.5', '0');

            INSERT INTO proxy_request_logs (
                request_id, provider_id, app_type, model, request_model, pricing_model,
                input_tokens, output_tokens, cache_read_tokens, cache_creation_tokens,
                total_cost_usd, latency_ms, cost_multiplier, created_at, data_source
            ) VALUES
              ('r1', 'prov-botcf', 'claude-desktop', 'claude-sonnet-5', 'claude-sonnet-5', 'claude-sonnet-5',
               1000, 200, 0, 0, '1.25', 1200, '1.0', 1000, 'proxy'),
              ('r2', 'prov-or', 'codex', 'gpt-5.4', 'gpt-5.4', 'gpt-5.4',
               500, 100, 0, 0, '0', 800, '2.0', 2000, 'proxy'),
              ('r3', '_codex_session', 'codex', 'grok-4.5', 'grok-4.5', '',
               999, 1, 0, 0, '0', 0, '1.0', 3000, 'codex_session');
            """
        guard sqlite3_exec(db, inserts, nil, nil, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw NSError(domain: "seed", code: 2, userInfo: [NSLocalizedDescriptionKey: msg])
        }
    }
}
