import Foundation
import SQLite3

public extension AgentSession {
    /// Work conversations do not use native thread IDs.
    var isNativeCodexThread: Bool {
        source == .codexCLI && sessionID.utf8.count == 36 && UUID(uuidString: sessionID) != nil
    }
}

public struct CodexReadState: Sendable, Equatable {
    /// A navigation hint, not proof of focus. The caller must check the foreground window.
    public var routeSessionID: String?
    public var readReminders: [AgentViewingTracker.Reminder]

    public init(routeSessionID: String? = nil, readReminders: [AgentViewingTracker.Reminder] = []) {
        self.routeSessionID = routeSessionID
        self.readReminders = readReminders
    }
}

/// Used on the serial session queue. Read only the navigation setting and the
/// receipts for pending completions. Work conversations have a separate identity.
public final class CodexReadStateReader {
    private let route: ReadQuery
    private let receipts: ReadQuery

    public init(
        globalStateURL: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/.codex-global-state.sqlite"),
        stateURL: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/state_5.sqlite")
    ) {
        route = ReadQuery(globalStateURL, """
            SELECT value FROM settings WHERE key = 'desktop-last-route-v1' LIMIT 2
            """)
        receipts = ReadQuery(stateURL, """
            SELECT first_unread_turn IS NULL, last_published_turn, revision
            FROM thread_read_receipts WHERE thread_id = ? COLLATE BINARY LIMIT 2
            """)
    }

    public func close() {
        route.close()
        receipts.close()
    }

    public func read(sessions: [AgentSession], includeRoute: Bool = true) -> CodexReadState {
        let native = sessions.filter(\.isNativeCodexThread)
        var state = CodexReadState()
        if includeRoute && !native.isEmpty {
            state.routeSessionID = route.withStatement(Self.readRoute)
        } else {
            route.close()
        }

        let candidates = native.filter { $0.unread && $0.state == .completed && $0.turnID != nil }
        guard !candidates.isEmpty else {
            receipts.close()
            return state
        }
        state.readReminders = receipts.withStatement { statement in
            var matches: [AgentViewingTracker.Reminder] = []
            for session in candidates {
                guard let turn = session.turnID, !turn.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      let reminder = AgentViewingTracker.Reminder(session) else { continue }
                sqlite3_reset(statement)
                guard sqlite3_bind_text(statement, 1, session.sessionID, -1,
                                        unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK else { return nil }
                let step = sqlite3_step(statement)
                if step == SQLITE_DONE { continue }
                guard step == SQLITE_ROW else { return nil }
                guard sqlite3_column_int(statement, 0) == 1,
                      let published = Self.text(statement, 1), published.utf8.elementsEqual(turn.utf8),
                      let revision = Self.text(statement, 2),
                      !revision.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                // A missing or ambiguous receipt cannot prove that the turn was read.
                guard sqlite3_step(statement) == SQLITE_DONE else { return nil }
                matches.append(reminder)
            }
            return matches
        } ?? []
        return state
    }

    private struct Navigation: Decodable { let route: String }

    private static func readRoute(_ statement: OpaquePointer) -> String? {
        // The setting is scoped by profile. Never choose one of several rows,
        // even if the others are unreadable or point at non-conversation pages.
        guard sqlite3_step(statement) == SQLITE_ROW,
              let raw = text(statement, 0),
              sqlite3_step(statement) == SQLITE_DONE else { return nil }
        // Desktop stores either a navigation object or just the JSON string.
        let data = Data(raw.utf8)
        let decoder = JSONDecoder()
        guard let path = (try? decoder.decode(String.self, from: data))
                ?? (try? decoder.decode(Navigation.self, from: data).route),
              path.hasPrefix("/local/") else { return nil }
        let id = String(path.dropFirst("/local/".count))
        guard id.utf8.count == 36, UUID(uuidString: id) != nil else { return nil }
        return id
    }

    private static func text(_ statement: OpaquePointer, _ index: Int32) -> String? {
        guard sqlite3_column_type(statement, index) == SQLITE_TEXT,
              let bytes = sqlite3_column_text(statement, index) else { return nil }
        let count = Int(sqlite3_column_bytes(statement, index))
        guard (1...4096).contains(count) else { return nil }
        return String(bytes: UnsafeBufferPointer(start: bytes, count: count), encoding: .utf8)
    }

    /// Reuse the prepared statement, never the result. Resetting after every poll
    /// releases SQLite's snapshot so committed WAL changes are visible immediately.
    private final class ReadQuery {
        private let url: URL
        private let sql: String
        private var db: OpaquePointer?
        private var statement: OpaquePointer?

        init(_ url: URL, _ sql: String) {
            self.url = url
            self.sql = sql
        }

        deinit { close() }

        func close() {
            if let statement { sqlite3_finalize(statement) }
            if let db { sqlite3_close(db) }
            statement = nil
            db = nil
        }

        func withStatement<T>(_ body: (OpaquePointer) -> T?) -> T? {
            if let db {
                var moved: Int32 = 0
                if sqlite3_file_control(db, "main", SQLITE_FCNTL_HAS_MOVED, &moved) != SQLITE_OK || moved != 0 {
                    close()
                }
            }
            if db == nil {
                let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
                guard sqlite3_open_v2(url.path, &db, flags, nil) == SQLITE_OK,
                      sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
                    close()
                    return nil
                }
            }
            guard let statement else { return nil }
            let result = body(statement)
            guard sqlite3_reset(statement) == SQLITE_OK else {
                close()
                return nil
            }
            sqlite3_clear_bindings(statement)
            return result
        }
    }
}
