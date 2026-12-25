import SQLite3
import XCTest
@testable import TokcatKit

final class CodexReadStateReaderTests: XCTestCase {
    private let first = "01900000-0000-7000-8000-000000000001"
    private let second = "01900000-0000-7000-8000-000000000002"
    private var root: URL!
    private var global: URL { root.appendingPathComponent("global.sqlite") }
    private var local: URL { root.appendingPathComponent("state.sqlite") }
    private var reader: CodexReadStateReader!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        reader = CodexReadStateReader(globalStateURL: global, stateURL: local)
    }

    override func tearDownWithError() throws {
        reader = nil
        try FileManager.default.removeItem(at: root)
    }

    private func session(_ id: String, turn: String? = "turn-A", source: AgentSource = .codexCLI,
                         kind: AgentSessionEvent.Kind = .completed) -> AgentSession {
        AgentSession(event: .init(sessionID: id, source: source, timestamp: Date(timeIntervalSince1970: 123),
                                  kind: kind, turnID: turn))
    }

    private func write(_ url: URL, _ sql: String, whileOpen: (OpaquePointer) throws -> Void = { _ in }) throws {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open(url.path, &db) == SQLITE_OK, let db else { throw NSError(domain: "fixture", code: 1) }
        try execute(db, sql)
        try whileOpen(db)
    }

    private func execute(_ db: OpaquePointer, _ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw NSError(domain: "fixture", code: 2, userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))])
        }
    }

    private var validRoute: String {
        """
        CREATE TABLE settings(scope TEXT, key TEXT, value TEXT, PRIMARY KEY(scope, key));
        INSERT INTO settings VALUES ('a', 'other', '{"route":"/local/\(second)"}');
        INSERT INTO settings VALUES ('a', 'desktop-last-route-v1', '{"route":"/local/\(first)","row":{"extra":true}}');
        """
    }

    private var validReceipt: String {
        """
        CREATE TABLE thread_read_receipts(thread_id TEXT PRIMARY KEY, first_unread_turn TEXT, revision TEXT,
                                          last_published_turn TEXT);
        INSERT INTO thread_read_receipts VALUES ('\(first)', NULL, 'r1', 'turn-A');
        """
    }

    func testOnlyOneStrictLocalRouteAcrossAllScopesIsAccepted() throws {
        let sessions = [session(second)]
        try write(global, validRoute)
        XCTAssertEqual(reader.read(sessions: sessions), CodexReadState(routeSessionID: first))
        XCTAssertNil(reader.read(sessions: sessions, includeRoute: false).routeSessionID)
        try write(global, "INSERT INTO settings VALUES ('b','desktop-last-route-v1','bad JSON')")
        XCTAssertNil(reader.read(sessions: sessions).routeSessionID)
        try write(global, "UPDATE settings SET value = '{\"route\":\"/local/\(first)\"}' WHERE scope = 'b'")
        XCTAssertNil(reader.read(sessions: sessions).routeSessionID)
        try write(global, "DELETE FROM settings WHERE scope = 'b'")
        for path in ["/local/\(first)?q=1", "/local/\(first)/", "/local/\(first)#a", "/local/x", "/c/\(first)",
                     "/LOCAL/\(first)", "https://example.com/local/\(first)", "/local/\(first)/\(second)"] {
            try write(global, "UPDATE settings SET value = '{\"route\":\"\(path)\"}'")
            XCTAssertNil(reader.read(sessions: sessions).routeSessionID, path)
        }
        try write(global, "UPDATE settings SET value = 'invalid'")
        XCTAssertNil(reader.read(sessions: sessions).routeSessionID)
    }

    func testJSONStringRouteIdentifiesOnlyTheViewedThreadWithoutAReceipt() throws {
        let sessions = [session(first), session(second)]
        try write(global, validRoute + """
            UPDATE settings SET value = '"/local/\(second)"' WHERE key = 'desktop-last-route-v1';
            """)
        let state = reader.read(sessions: sessions)
        XCTAssertEqual(state, CodexReadState(routeSessionID: second))
        XCTAssertEqual(reader.read(sessions: sessions, includeRoute: false), CodexReadState())
        var tracker = AgentViewingTracker()
        func sample(_ second: Double) -> [String] {
            tracker.update(sessions: sessions, bundleIdentifier: "com.openai.codex",
                now: Date(timeIntervalSince1970: second), protectConcurrent: true,
                codex: state, codexWindowID: 1).acknowledgements.map(\.id)
        }
        XCTAssertTrue(sample(0).isEmpty)
        XCTAssertEqual(sample(3), [sessions[1].id])
        for value in ["/local/\(first)", "\"/c/\(first)\"", "\"/local/\(first)?extra\"",
                      "\"/local/not-a-thread\"", "null"] {
            try write(global, "UPDATE settings SET value = '\(value)'")
            XCTAssertNil(reader.read(sessions: sessions).routeSessionID)
        }
    }

    func testOnlyUnreadNativeCompletionsWithAnExactPublishedTurnAreAcknowledged() throws {
        try write(local, validReceipt)
        let valid = session(first)
        var alreadyRead = valid
        alreadyRead.unread = false
        let work = CodexWorkTaskReader.sessionIDPrefix + "account:user:" + first
        try write(local, """
            INSERT INTO thread_read_receipts VALUES ('\(work)', NULL, 'r1', 'turn-A');
            INSERT INTO thread_read_receipts VALUES ('not-a-uuid', NULL, 'r1', 'turn-A');
            """)
        let invalid = [
            alreadyRead, session(first, source: .claudeCode), session(first, kind: .failed),
            session(first, kind: .started), session(first, kind: .interrupted),
            session(first, turn: "turn-B"), session(first, turn: "turn-a"), session(first, turn: nil),
            session(second), session(work), session("not-a-uuid")
        ]
        let expected = [try XCTUnwrap(AgentViewingTracker.Reminder(valid))]
        XCTAssertEqual(reader.read(sessions: invalid + [valid], includeRoute: false).readReminders, expected)
        XCTAssertEqual(reader.read(sessions: invalid), CodexReadState())
        for assignment in ["first_unread_turn = 'turn-A'", "first_unread_turn = 'earlier'", "first_unread_turn = ''",
                           "revision = NULL", "revision = '  '", "last_published_turn = NULL",
                           "last_published_turn = 'turn-A' || char(0) || 'tail'"] {
            try write(local, "UPDATE thread_read_receipts SET first_unread_turn = NULL, revision = 'r', last_published_turn = 'turn-A', \(assignment)")
            XCTAssertTrue(reader.read(sessions: [valid]).readReminders.isEmpty, assignment)
        }
        try write(local, "UPDATE thread_read_receipts SET last_published_turn = ' '")
        XCTAssertTrue(reader.read(sessions: [session(first, turn: " ")]).readReminders.isEmpty)
    }

    func testMissingOrOlderDatabasesDoNotCreateFilesOrReuseAStaleRead() throws {
        let sessions = [session(first)]
        XCTAssertEqual(reader.read(sessions: sessions), CodexReadState())
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        try write(global, validRoute)
        try write(local, "CREATE TABLE thread_read_receipts(thread_id TEXT, first_unread_turn TEXT, last_published_turn TEXT)")
        XCTAssertEqual(reader.read(sessions: sessions), CodexReadState(routeSessionID: first))
        try write(local, "DROP TABLE thread_read_receipts; " + validReceipt)
        XCTAssertEqual(reader.read(sessions: sessions).readReminders.count, 1)
        try FileManager.default.removeItem(at: global)
        try FileManager.default.moveItem(at: local, to: root.appendingPathComponent("retired"))
        try write(local, validReceipt + " UPDATE thread_read_receipts SET first_unread_turn = 'turn-A'")
        XCTAssertEqual(reader.read(sessions: sessions), CodexReadState())
        XCTAssertFalse(FileManager.default.fileExists(atPath: global.path))
    }

    func testUncheckpointedWALChangesAreVisibleAndUncommittedWritesAreIgnored() throws {
        let sessions = [session(first), session(second)]
        let wal = "PRAGMA journal_mode = WAL; PRAGMA wal_autocheckpoint = 0; "
        try write(global, wal + validRoute) { globalDB in
            try write(local, wal + validReceipt) { localDB in
                let initial = self.reader.read(sessions: sessions)
                XCTAssertEqual(initial.routeSessionID, self.first)
                XCTAssertEqual(initial.readReminders.map(\.id), [sessions[0].id])
                try self.execute(globalDB, "BEGIN; UPDATE settings SET value = '{\"route\":\"/local/\(self.second)\"}'")
                try self.execute(localDB, """
                    BEGIN;
                    UPDATE thread_read_receipts SET first_unread_turn = 'turn-A';
                    INSERT INTO thread_read_receipts VALUES ('\(self.second)', NULL, 'r2', 'turn-A')
                    """)
                XCTAssertEqual(self.reader.read(sessions: sessions), initial)
                try self.execute(globalDB, "COMMIT")
                try self.execute(localDB, "COMMIT")
                let changed = self.reader.read(sessions: sessions)
                XCTAssertEqual(changed.routeSessionID, self.second)
                XCTAssertEqual(changed.readReminders.map(\.id), [sessions[1].id])
            }
        }
    }

    func testProtectedReceiptClearsOnlyItsOwnDotAndPersistsBothArchives() throws {
        try write(local, validReceipt)
        let now = Date(timeIntervalSince1970: 130)
        let enabled: Set<AgentSource> = [.codexCLI]
        // Sharing a turn ID must not let one thread's receipt clear its neighbor.
        let saved = [session(first), session(second)]
        let sessionsURL = root.appendingPathComponent("agent-sessions.json")
        let tasksURL = root.appendingPathComponent("agent-task-history.json")
        try JSONEncoder().encode(saved).write(to: sessionsURL)
        try JSONEncoder().encode(saved.map { AgentTaskRecord(session: $0) }).write(to: tasksURL)
        func loadMonitor() -> AgentSessionMonitor {
            AgentSessionMonitor(codexDirectory: root.appendingPathComponent("sessions"),
                                supportDirectory: root, now: now, recentRoots: [],
                                workBuddyDatabase: nil, workBuddyAIDatabase: nil,
                                deepSeekHarnessDirectories: nil, claudeSessionsDirectory: nil)
        }
        let monitor = loadMonitor()
        var tracker = AgentViewingTracker()
        func observe(_ elapsed: TimeInterval) -> AgentViewingTracker.Update {
            let sessions = monitor.snapshot(enabled: enabled)
            return tracker.update(sessions: sessions, bundleIdentifier: "com.openai.codex",
                                  now: now.addingTimeInterval(elapsed), protectConcurrent: true,
                                  codex: reader.read(sessions: sessions, includeRoute: false))
        }
        XCTAssertEqual(observe(0).nextDeadline, now.addingTimeInterval(3))
        XCTAssertTrue(observe(2.99).acknowledgements.isEmpty)
        let ready = observe(3).acknowledgements
        XCTAssertEqual(ready.map(\.id), [saved[0].id])
        func check(_ sessions: [AgentSession]) {
            XCTAssertEqual(sessions.count, 2)
            XCTAssertEqual(sessions.filter(\.unread).map(\.sessionID), [second])
            XCTAssertEqual(sessions.filter { $0.showsMenuBarDot(at: now.addingTimeInterval(3)) }.map(\.sessionID), [second])
        }
        check(monitor.markViewedRead(ready, enabled: enabled))
        check(monitor.taskSnapshot(enabled: enabled).map(\.session))
        // A restart can also rebuild tasks from sessions, so verify the task file directly.
        check(try JSONDecoder().decode([AgentTaskRecord].self, from: Data(contentsOf: tasksURL)).map(\.session))
        let restarted = loadMonitor()
        check(restarted.snapshot(enabled: enabled))
        check(restarted.taskSnapshot(enabled: enabled).map(\.session))
    }

    func testBusyDatabaseDoesNotReplayAnEarlierReceipt() throws {
        let sessions = [session(first)]
        try write(local, "PRAGMA journal_mode = DELETE; " + validReceipt) { db in
            XCTAssertEqual(self.reader.read(sessions: sessions).readReminders.count, 1)
            try self.execute(db, "BEGIN EXCLUSIVE")
            XCTAssertTrue(self.reader.read(sessions: sessions).readReminders.isEmpty)
            try self.execute(db, "ROLLBACK")
            XCTAssertEqual(self.reader.read(sessions: sessions).readReminders.count, 1)
        }
    }
}
