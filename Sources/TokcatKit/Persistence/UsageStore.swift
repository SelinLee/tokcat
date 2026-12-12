import Foundation
import SQLite3

/// Errors surfaced by `UsageStore`.
public enum UsageStoreError: Error {
    case openFailed(String)
    case executionFailed(String)
}

/// Local-only SQLite persistence for usage events and adapter read offsets.
/// No network I/O ever happens here — this is the whole point of the
/// "local-first" design.
// All database access after initialization is serialized by `queue`.
public final class UsageStore: @unchecked Sendable {
    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "com.tokcat.usage-store")

    public init(fileURL: URL) throws {
        var handle: OpaquePointer?
        let result = sqlite3_open(fileURL.path, &handle)
        guard result == SQLITE_OK, let handle else {
            defer { sqlite3_close(handle) }
            let message = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            throw UsageStoreError.openFailed(message)
        }
        db = handle
        sqlite3_busy_timeout(handle, 1_000)
        try transaction { try migrate() }
    }

    deinit {
        sqlite3_close(db)
    }

    public static func defaultFileURL(fileManager: FileManager = .default) -> URL {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Tokcat", isDirectory: true)
        try? fileManager.createDirectory(at: appSupport, withIntermediateDirectories: true)
        return appSupport.appendingPathComponent("tokcat.sqlite3")
    }

    private func migrate() throws {
        try exec("""
            CREATE TABLE IF NOT EXISTS adapter_offset (
                file_path TEXT PRIMARY KEY,
                byte_offset INTEGER NOT NULL
            );
            """)
        try exec("""
            CREATE TABLE IF NOT EXISTS token_event (
                timestamp REAL NOT NULL,
                source TEXT NOT NULL,
                model TEXT NOT NULL,
                input_tokens INTEGER NOT NULL,
                output_tokens INTEGER NOT NULL,
                cached_tokens INTEGER NOT NULL,
                cost_usd REAL NOT NULL,
                latency_ms REAL
            );
            """)
        try addColumnIfNeeded(table: "token_event", column: "provider", ddl: "TEXT")
        try addColumnIfNeeded(table: "token_event", column: "provider_id", ddl: "TEXT")
        try addColumnIfNeeded(table: "token_event", column: "cost_is_estimated", ddl: "INTEGER NOT NULL DEFAULT 1")
        try addColumnIfNeeded(table: "token_event", column: "request_id", ddl: "TEXT")
        try addColumnIfNeeded(table: "token_event", column: "data_origin", ddl: "TEXT")
        try addColumnIfNeeded(table: "token_event", column: "cache_read_tokens", ddl: "INTEGER")
        try addColumnIfNeeded(table: "token_event", column: "cache_write_tokens", ddl: "INTEGER")
        try addColumnIfNeeded(table: "token_event", column: "project_path", ddl: "TEXT")
        try addColumnIfNeeded(table: "token_event", column: "log_event_id", ddl: "TEXT")
        try exec("""
            CREATE UNIQUE INDEX IF NOT EXISTS idx_token_event_log
            ON token_event(source, log_event_id) WHERE log_event_id IS NOT NULL;
            """)
        try exec("""
            CREATE INDEX IF NOT EXISTS idx_token_event_request
            ON token_event(source, \(Self.requestKey)) WHERE request_id IS NOT NULL;
            """)
        // Legacy rows are interpreted on read. Do not rewrite old records or
        // scan the entire usage table on every launch.
        try exec("""
            CREATE INDEX IF NOT EXISTS idx_token_event_ts ON token_event(timestamp);
            """)
        // Existing databases can retain retired pet tables. Only usage tables
        // are read or written; upgrading never deletes a user's local history.
    }

    private static let requestKey = """
        CASE WHEN lower(substr(trim(request_id), 1, 8)) = 'session:'
             THEN trim(substr(trim(request_id), 9)) ELSE trim(request_id) END
        """
    private static let columns = """
        timestamp, source, model, input_tokens, output_tokens, cached_tokens,
        cost_usd, latency_ms, provider, provider_id, cost_is_estimated,
        request_id, data_origin, cache_read_tokens, cache_write_tokens, project_path, log_event_id
        """

    private func transaction<T>(_ body: () throws -> T) throws -> T {
        try queue.sync {
            try exec("BEGIN IMMEDIATE")
            do {
                let result = try body()
                try exec("COMMIT")
                return result
            } catch {
                try? exec("ROLLBACK")
                throw error
            }
        }
    }

    private func hasRow(_ statement: OpaquePointer?) throws -> Bool {
        switch sqlite3_step(statement) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw UsageStoreError.executionFailed(lastErrorMessage())
        }
    }

    // MARK: - Adapter offsets

    public func saveAdapterOffset(filePath: String, byteOffset: UInt64) throws {
        try commit(events: [], offsets: [filePath: byteOffset])
    }

    private func saveOffsets(_ offsets: [String: UInt64]) throws {
        guard !offsets.isEmpty else { return }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        try prepare("""
            INSERT INTO adapter_offset (file_path, byte_offset) VALUES (?, ?)
            ON CONFLICT(file_path) DO UPDATE SET byte_offset = excluded.byte_offset
            """, into: &statement)
        for (filePath, offset) in offsets {
            sqlite3_reset(statement)
            sqlite3_bind_text(statement, 1, filePath, -1, Self.transient)
            sqlite3_bind_int64(statement, 2, Int64(bitPattern: offset))
            try stepSingleRow(statement)
        }
    }

    public func loadAdapterOffsets() throws -> [String: UInt64] {
        try queue.sync {
            let sql = "SELECT file_path, byte_offset FROM adapter_offset;"
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            try prepare(sql, into: &statement)

            var result: [String: UInt64] = [:]
            while try hasRow(statement) {
                let path = String(cString: sqlite3_column_text(statement, 0))
                let offset = UInt64(bitPattern: sqlite3_column_int64(statement, 1))
                result[path] = offset
            }
            return result
        }
    }

    // MARK: - Token events (history)

    public func appendTokenEvent(_ event: TokenEvent) throws {
        try commit(events: [event], offsets: [:])
    }

    public struct CommitResult: Sendable {
        public var changed = false
        public var costDelta = 0.0
    }

    /// A failed batch must be retried unchanged before polling another batch.
    /// Reuse prepared statements throughout large imports. Never rewrite unrelated history.
    @discardableResult
    public func commit(events: [TokenEvent], offsets: [String: UInt64],
                       pricing: PricingTable = .catalogDefault) throws -> CommitResult {
        try commit(events: events, offsets: offsets, pricing: pricing, matchCodexProxies: false)
    }

    @discardableResult
    func commit(events: [TokenEvent], offsets: [String: UInt64], pricing: PricingTable,
                matchCodexProxies: Bool) throws -> CommitResult {
        guard !events.isEmpty || !offsets.isEmpty else { return CommitResult() }
        return try transaction {
            var insert: OpaquePointer?, lookup: OpaquePointer?, update: OpaquePointer?, logLookup: OpaquePointer?
            defer {
                sqlite3_finalize(insert)
                sqlite3_finalize(lookup)
                sqlite3_finalize(update)
                sqlite3_finalize(logLookup)
            }
            var result = CommitResult()
            var candidates: [TokenEvent] = []
            for event in events {
                var existing: TokenEvent?
                if let logID = event.logEventID {
                    if logLookup == nil {
                        try prepare("""
                            SELECT rowid, \(Self.columns) FROM token_event
                            WHERE source = ? AND log_event_id = ?
                            """, into: &logLookup)
                    }
                    sqlite3_reset(logLookup)
                    sqlite3_bind_text(logLookup, 1, event.source.rawValue, -1, Self.transient)
                    sqlite3_bind_text(logLookup, 2, logID, -1, Self.transient)
                    existing = try readTokenEventRows(logLookup).first
                }
                if existing == nil, let id = event.normalizedRequestId {
                    if lookup == nil {
                        try prepare("""
                            SELECT rowid, \(Self.columns) FROM token_event
                            WHERE source = ? AND request_id IS NOT NULL AND \(Self.requestKey) = ?
                            ORDER BY rowid
                            """, into: &lookup)
                    }
                    sqlite3_reset(lookup)
                    sqlite3_bind_text(lookup, 1, event.source.rawValue, -1, Self.transient)
                    sqlite3_bind_text(lookup, 2, id, -1, Self.transient)
                    let matches = try readTokenEventRows(lookup)
                    existing = matches.first {
                        $0.dataOrigin == .agent && ($0.model == event.model || event.dataOrigin == .ccSwitchProxy)
                    } ?? matches.first { $0.dataOrigin == .ccSwitchProxy }
                }
                if let old = existing, let row = old.rowID {
                    let merged = Self.merge(old, event, pricing: pricing)
                    guard merged != old else { continue }
                    if update == nil {
                        try prepare("""
                            UPDATE token_event SET (\(Self.columns)) = (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                            WHERE rowid = ?
                            """, into: &update)
                    }
                    sqlite3_reset(update)
                    bind(merged, to: update)
                    sqlite3_bind_int64(update, 18, row)
                    try stepSingleRow(update)
                    result.costDelta += merged.costUSD - old.costUSD
                } else {
                    if insert == nil {
                        try prepare("INSERT INTO token_event (\(Self.columns)) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                                    into: &insert)
                    }
                    sqlite3_reset(insert)
                    bind(event, to: insert)
                    try stepSingleRow(insert)
                    result.costDelta += event.costUSD
                    if matchCodexProxies, event.source == .codexCLI,
                       (event.dataOrigin == .ccSwitchProxy && event.normalizedRequestId != nil)
                        || (event.logEventID != nil && event.requestId == nil && event.costIsEstimated) {
                        var inserted = event
                        inserted.rowID = sqlite3_last_insert_rowid(db)
                        candidates.append(inserted)
                    }
                }
                result.changed = true
            }
            if !candidates.isEmpty {
                result.costDelta += try reconcileCodexProxies(candidates, pricing: pricing)
            }
            try saveOffsets(offsets)
            return result
        }
    }

    /// A relay can finish before or after the rollout is committed. Consider
    /// only newly inserted rows and insist on a unique match in both directions
    /// after the whole batch is visible. Keep the native row and its project.
    private func reconcileCodexProxies(_ candidates: [TokenEvent], pricing: PricingTable) throws -> Double {
        var lookup: OpaquePointer?, delete: OpaquePointer?
        defer { sqlite3_finalize(lookup); sqlite3_finalize(delete) }
        try prepare("""
            SELECT rowid, \(Self.columns) FROM token_event
            WHERE source = ? AND timestamp BETWEEN ? AND ? AND data_origin = ?
              AND input_tokens = ? AND output_tokens = ?
              AND COALESCE(cache_read_tokens, cached_tokens) = ? AND COALESCE(cache_write_tokens, 0) = ?
              AND ((data_origin = 'agent' AND log_event_id IS NOT NULL AND request_id IS NULL AND cost_is_estimated = 1)
                OR (data_origin = 'ccSwitchProxy' AND request_id IS NOT NULL AND \(Self.requestKey) <> ''))
            LIMIT 2
            """, into: &lookup)
        try prepare("DELETE FROM token_event WHERE rowid = ? AND data_origin = 'ccSwitchProxy'", into: &delete)
        func counterpart(_ event: TokenEvent) throws -> TokenEvent? {
            let origin: TokenDataOrigin = event.dataOrigin == .agent ? .ccSwitchProxy : .agent
            let time = event.timestamp.timeIntervalSince1970
            let window = ProviderAttribution.defaultFuzzyWindow
            sqlite3_reset(lookup)
            sqlite3_bind_text(lookup, 1, AgentSource.codexCLI.rawValue, -1, Self.transient)
            sqlite3_bind_double(lookup, 2, time - window)
            sqlite3_bind_double(lookup, 3, time + window)
            sqlite3_bind_text(lookup, 4, origin.rawValue, -1, Self.transient)
            sqlite3_bind_int64(lookup, 5, Int64(event.inputTokens))
            sqlite3_bind_int64(lookup, 6, Int64(event.outputTokens))
            sqlite3_bind_int64(lookup, 7, Int64(event.cacheReadTokens))
            sqlite3_bind_int64(lookup, 8, Int64(event.cacheWriteTokens))
            let rows = try readTokenEventRows(lookup)
            return rows.count == 1 ? rows[0] : nil
        }
        var adjustment = 0.0
        for event in candidates {
            guard let other = try counterpart(event), let original = try counterpart(other),
                  original.rowID == event.rowID else { continue }
            let native = original.dataOrigin == .agent ? original : other
            let proxy = original.dataOrigin == .ccSwitchProxy ? original : other
            guard let proxyID = proxy.rowID, proxy.normalizedRequestId != nil else { continue }
            var merged = Self.merge(native, proxy, pricing: pricing)
            merged.requestId = proxy.requestId
            try updateTokenEventAttributionLocked(merged)
            sqlite3_reset(delete)
            sqlite3_bind_int64(delete, 1, proxyID)
            try stepSingleRow(delete)
            adjustment += merged.costUSD - native.costUSD - proxy.costUSD
        }
        return adjustment
    }

    private static func merge(_ old: TokenEvent, _ next: TokenEvent, pricing: PricingTable) -> TokenEvent {
        if old.dataOrigin != next.dataOrigin {
            var native = old.dataOrigin == .agent ? old : next
            let proxy = old.dataOrigin == .ccSwitchProxy ? old : next
            native.provider = proxy.provider ?? native.provider
            native.providerId = proxy.providerId ?? native.providerId
            native.latencyMs = native.latencyMs ?? proxy.latencyMs
            if !proxy.costIsEstimated {
                native.costUSD = proxy.costUSD
                native.costIsEstimated = false
            } else if native.costIsEstimated {
                native.costUSD = pricing.estimatedCost(for: native)
            }
            return native
        }
        if old.source == .claudeCode && old.dataOrigin == .agent {
            return old.mergingClaudeUsage(next, pricing: pricing)
        }
        if old.costIsEstimated && !next.costIsEstimated { return next }
        return old
    }

    private func bind(_ event: TokenEvent, to statement: OpaquePointer?) {
        sqlite3_clear_bindings(statement)
        sqlite3_bind_double(statement, 1, event.timestamp.timeIntervalSince1970)
        sqlite3_bind_text(statement, 2, event.source.rawValue, -1, Self.transient)
        sqlite3_bind_text(statement, 3, event.model, -1, Self.transient)
        sqlite3_bind_int64(statement, 4, Int64(event.inputTokens))
        sqlite3_bind_int64(statement, 5, Int64(event.outputTokens))
        sqlite3_bind_int64(statement, 6, Int64(event.cachedTokens))
        sqlite3_bind_double(statement, 7, event.costUSD)
        if let value = event.latencyMs { sqlite3_bind_double(statement, 8, value) }
        if let value = event.provider { sqlite3_bind_text(statement, 9, value, -1, Self.transient) }
        if let value = event.providerId { sqlite3_bind_text(statement, 10, value, -1, Self.transient) }
        sqlite3_bind_int(statement, 11, event.costIsEstimated ? 1 : 0)
        if let value = event.requestId { sqlite3_bind_text(statement, 12, value, -1, Self.transient) }
        sqlite3_bind_text(statement, 13, event.dataOrigin.rawValue, -1, Self.transient)
        sqlite3_bind_int64(statement, 14, Int64(event.cacheReadTokens))
        sqlite3_bind_int64(statement, 15, Int64(event.cacheWriteTokens))
        if let value = event.projectPath { sqlite3_bind_text(statement, 16, value, -1, Self.transient) }
        if let value = event.logEventID { sqlite3_bind_text(statement, 17, value, -1, Self.transient) }
    }

    public struct Totals: Sendable, Equatable {
        public let input: Int
        public let output: Int
        public let cacheRead: Int
        public let cacheWrite: Int
        public let cost: Double
        public var tokens: Int { input + output + cacheRead + cacheWrite }
    }

    public func totals(in interval: DateInterval) throws -> Totals {
        try queue.sync {
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            try prepare("""
                SELECT SUM(input_tokens), SUM(output_tokens), SUM(COALESCE(cache_read_tokens, cached_tokens)),
                       SUM(cache_write_tokens), SUM(cost_usd) FROM token_event
                WHERE timestamp >= ? AND timestamp < ?
                """, into: &stmt)
            sqlite3_bind_double(stmt, 1, interval.start.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 2, interval.end.timeIntervalSince1970)
            guard try hasRow(stmt) else { throw UsageStoreError.executionFailed("Missing totals") }
            return Totals(input: Int(sqlite3_column_int64(stmt, 0)), output: Int(sqlite3_column_int64(stmt, 1)),
                          cacheRead: Int(sqlite3_column_int64(stmt, 2)), cacheWrite: Int(sqlite3_column_int64(stmt, 3)),
                          cost: sqlite3_column_double(stmt, 4))
        }
    }

    public func totalCost() throws -> Double {
        try queue.sync {
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            try prepare("SELECT SUM(cost_usd) FROM token_event", into: &stmt)
            guard try hasRow(stmt) else { throw UsageStoreError.executionFailed("Missing cost") }
            return sqlite3_column_double(stmt, 0)
        }
    }

    public func latestEvents(limit: Int) throws -> [TokenEvent] {
        try queue.sync {
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            try prepare("SELECT rowid, \(Self.columns) FROM token_event ORDER BY timestamp DESC, rowid DESC LIMIT ?", into: &stmt)
            sqlite3_bind_int64(stmt, 1, Int64(max(0, limit)))
            return try readTokenEventRows(stmt).reversed()
        }
    }

    public func loadAllTokenEvents() throws -> [TokenEvent] {
        try loadTokenEvents(from: nil, to: nil)
    }

    /// Loads token events with optional half-open range `[from, to)`.
    /// Pass `nil` bounds to leave that side unbounded.
    public func loadTokenEvents(from: Date?, to: Date?) throws -> [TokenEvent] {
        try queue.sync {
            var clauses: [String] = []
            if from != nil { clauses.append("timestamp >= ?") }
            if to != nil { clauses.append("timestamp < ?") }
            let whereSQL = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
            let sql = """
                SELECT rowid, \(Self.columns)
                FROM token_event
                \(whereSQL)
                ORDER BY timestamp ASC;
                """
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            try prepare(sql, into: &statement)

            var bindIndex: Int32 = 1
            if let from {
                sqlite3_bind_double(statement, bindIndex, from.timeIntervalSince1970)
                bindIndex += 1
            }
            if let to {
                sqlite3_bind_double(statement, bindIndex, to.timeIntervalSince1970)
                bindIndex += 1
            }

            return try readTokenEventRows(statement)
        }
    }

    /// Filter in SQLite before opening any rollout logs.
    func loadCodexRepairCandidates() throws -> [TokenEvent] {
        try queue.sync {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            try prepare("""
                SELECT rowid, \(Self.columns) FROM token_event
                WHERE source = ? AND (data_origin IS NULL OR data_origin = 'agent') AND (
                    model IN ('', 'codex') OR provider IS NULL OR provider = ''
                    OR provider_id IS NULL OR provider_id = ''
                )
                """, into: &statement)
            sqlite3_bind_text(statement, 1, AgentSource.codexCLI.rawValue, -1, Self.transient)
            return try readTokenEventRows(statement)
        }
    }

    /// Bound a multi-page backfill to the rows present at its start. Live
    /// inserts between pages must neither prolong it nor starve older history.
    func lastTokenEventRowID() throws -> Int64 {
        try queue.sync {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            try prepare("SELECT COALESCE(MAX(rowid), 0) FROM token_event", into: &statement)
            return try hasRow(statement) ? sqlite3_column_int64(statement, 0) : 0
        }
    }

    /// Agent-origin events that still need provider attribution.
    public func loadTokenEventsNeedingProviderBackfill(
        limit: Int = 2_000,
        olderThan rowIDCursor: Int64? = nil,
        through lastRowID: Int64 = .max
    ) throws -> [TokenEvent] {
        try queue.sync {
            var clauses = [
                "(provider IS NULL OR provider = '')",
                "(data_origin IS NULL OR data_origin = 'agent')",
                "rowid <= ?"
            ]
            if rowIDCursor != nil {
                clauses.append("rowid > ?")
            }
            let whereSQL = "WHERE " + clauses.joined(separator: " AND ")
            let sql = """
                SELECT rowid, \(Self.columns)
                FROM token_event
                \(whereSQL)
                ORDER BY rowid ASC
                LIMIT ?;
                """
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            try prepare(sql, into: &statement)
            sqlite3_bind_int64(statement, 1, lastRowID)
            var bind: Int32 = 2
            if let rowIDCursor {
                sqlite3_bind_int64(statement, bind, rowIDCursor)
                bind += 1
            }
            sqlite3_bind_int(statement, bind, Int32(clamping: max(1, limit)))
            return try readTokenEventRows(statement)
        }
    }

    /// Updates provider attribution fields for an existing event row.
    public func updateTokenEventAttribution(_ event: TokenEvent) throws {
        try queue.sync { try updateTokenEventAttributionLocked(event) }
    }

    private func updateTokenEventAttributionLocked(_ event: TokenEvent) throws {
        guard let rowID = event.rowID else {
            throw UsageStoreError.executionFailed("token event missing rowID")
        }
        let sql = """
            UPDATE token_event SET
                provider = ?,
                provider_id = ?,
                request_id = ?,
                cost_usd = ?,
                cost_is_estimated = ?,
                latency_ms = ?
            WHERE rowid = ?;
            """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        try prepare(sql, into: &statement)
        if let provider = event.provider {
            sqlite3_bind_text(statement, 1, provider, -1, Self.transient)
        } else {
            sqlite3_bind_null(statement, 1)
        }
        if let providerId = event.providerId {
            sqlite3_bind_text(statement, 2, providerId, -1, Self.transient)
        } else {
            sqlite3_bind_null(statement, 2)
        }
        if let requestId = event.requestId {
            sqlite3_bind_text(statement, 3, requestId, -1, Self.transient)
        } else {
            sqlite3_bind_null(statement, 3)
        }
        sqlite3_bind_double(statement, 4, event.costUSD)
        sqlite3_bind_int(statement, 5, event.costIsEstimated ? 1 : 0)
        if let latencyMs = event.latencyMs {
            sqlite3_bind_double(statement, 6, latencyMs)
        } else {
            sqlite3_bind_null(statement, 6)
        }
        sqlite3_bind_int64(statement, 7, rowID)
        try stepSingleRow(statement)
    }

    public func updateTokenEventAttributions(_ events: [TokenEvent]) throws {
        try transaction {
            for event in events { try updateTokenEventAttributionLocked(event) }
        }
    }

    /// Only remove a proxy if its matching native row was enriched successfully
    /// in this transaction. Never delete an unrelated source with the same ID.
    public func commitAttribution(_ events: [TokenEvent], matchedIDs: Set<String>) throws -> Int {
        try commitAttribution(events, matchedIDs: matchedIDs, matchedAt: [:],
                              window: ProviderAttribution.defaultFuzzyWindow).deleted
    }

    func commitAttribution(_ events: [TokenEvent], matchedIDs: Set<String>, matchedAt: [Int64: Date],
                           window: TimeInterval) throws -> (updated: Int, deleted: Int) {
        guard !events.isEmpty else { return (0, 0) }
        return try transaction {
            var statement: OpaquePointer?, conflict: OpaquePointer?
            defer { sqlite3_finalize(statement); sqlite3_finalize(conflict) }
            if !matchedAt.isEmpty {
                // Check the request index and the timestamp index independently.
                // Another page may own this ID or have an equally good candidate.
                try prepare("""
                    SELECT 1 FROM token_event
                    WHERE source = ?1 AND request_id IS NOT NULL AND \(Self.requestKey) = ?2
                      AND rowid <> ?3 AND COALESCE(data_origin, 'agent') = 'agent'
                    UNION ALL
                    SELECT 1 FROM token_event
                    WHERE source = ?1 AND timestamp BETWEEN ?4 AND ?5 AND rowid <> ?3
                      AND input_tokens = ?6 AND output_tokens = ?7
                      AND COALESCE(cache_read_tokens, cached_tokens) = ?8 AND COALESCE(cache_write_tokens, 0) = ?9
                      AND COALESCE(data_origin, 'agent') = 'agent'
                      AND (request_id IS NULL OR \(Self.requestKey) = '')
                    LIMIT 1
                    """, into: &conflict)
            }
            try prepare("""
                DELETE FROM token_event WHERE data_origin = 'ccSwitchProxy'
                AND source = ? AND request_id IS NOT NULL AND \(Self.requestKey) = ?
                """, into: &statement)
            var updated = 0, deleted = 0
            for event in events {
                if let row = event.rowID, let date = matchedAt[row], let id = event.normalizedRequestId {
                    sqlite3_reset(conflict)
                    sqlite3_bind_text(conflict, 1, event.source.rawValue, -1, Self.transient)
                    sqlite3_bind_text(conflict, 2, id, -1, Self.transient)
                    sqlite3_bind_int64(conflict, 3, row)
                    sqlite3_bind_double(conflict, 4, date.timeIntervalSince1970 - window)
                    sqlite3_bind_double(conflict, 5, date.timeIntervalSince1970 + window)
                    sqlite3_bind_int64(conflict, 6, Int64(event.inputTokens))
                    sqlite3_bind_int64(conflict, 7, Int64(event.outputTokens))
                    sqlite3_bind_int64(conflict, 8, Int64(event.cacheReadTokens))
                    sqlite3_bind_int64(conflict, 9, Int64(event.cacheWriteTokens))
                    if try hasRow(conflict) { continue }
                }
                try updateTokenEventAttributionLocked(event)
                updated += 1
                guard event.dataOrigin == .agent,
                      let id = event.normalizedRequestId, matchedIDs.contains(id) else { continue }
                sqlite3_reset(statement)
                sqlite3_bind_text(statement, 1, event.source.rawValue, -1, Self.transient)
                sqlite3_bind_text(statement, 2, id, -1, Self.transient)
                try step(statement)
                deleted += Int(sqlite3_changes(db))
            }
            return (updated, deleted)
        }
    }

    /// Updates model / provider / cost fields for repaired historical rows.
    func applyCodexRepairs(_ changes: [(original: TokenEvent, updated: TokenEvent)]) throws -> Int {
        guard !changes.isEmpty else { return 0 }
        return try transaction {
            var lookup: OpaquePointer?
            defer { sqlite3_finalize(lookup) }
            try prepare("SELECT rowid, \(Self.columns) FROM token_event WHERE rowid = ?", into: &lookup)
            var updated = 0
            for change in changes {
                guard let id = change.original.rowID, id == change.updated.rowID else { continue }
                sqlite3_reset(lookup)
                sqlite3_bind_int64(lookup, 1, id)
                guard try readTokenEventRows(lookup).first == change.original else { continue }
                try updateTokenEventDetailLocked(change.updated)
                updated += 1
            }
            return updated
        }
    }

    public func updateTokenEventDetails(_ events: [TokenEvent]) throws {
        try transaction {
            for event in events { try updateTokenEventDetailLocked(event) }
        }
    }

    public func updateTokenEventDetail(_ event: TokenEvent) throws {
        try queue.sync { try updateTokenEventDetailLocked(event) }
    }

    private func updateTokenEventDetailLocked(_ event: TokenEvent) throws {
        guard let rowID = event.rowID else {
            throw UsageStoreError.executionFailed("token event missing rowID")
        }
        let sql = """
            UPDATE token_event SET
                model = ?,
                provider = ?,
                provider_id = ?,
                cost_usd = ?,
                cost_is_estimated = ?
            WHERE rowid = ?;
            """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        try prepare(sql, into: &statement)
        sqlite3_bind_text(statement, 1, event.model, -1, Self.transient)
        if let provider = event.provider {
            sqlite3_bind_text(statement, 2, provider, -1, Self.transient)
        } else {
            sqlite3_bind_null(statement, 2)
        }
        if let providerId = event.providerId {
            sqlite3_bind_text(statement, 3, providerId, -1, Self.transient)
        } else {
            sqlite3_bind_null(statement, 3)
        }
        sqlite3_bind_double(statement, 4, event.costUSD)
        sqlite3_bind_int(statement, 5, event.costIsEstimated ? 1 : 0)
        sqlite3_bind_int64(statement, 6, rowID)
        try stepSingleRow(statement)
    }

    /// Deletes CC Switch proxy rows whose normalized request id was matched onto
    /// an agent-origin event during backfill (removes historical double counts).
    public func deleteProxyEvents(matchingNormalizedRequestIds requestIds: Set<String>) throws -> Int {
        guard !requestIds.isEmpty else { return 0 }
        return try queue.sync {
            // Load candidate proxy rows and filter in Swift so normalization matches TokenEvent rules.
            let sql = """
                SELECT rowid, request_id
                FROM token_event
                WHERE data_origin = 'ccSwitchProxy'
                  AND request_id IS NOT NULL;
                """
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            try prepare(sql, into: &statement)
            var rowIDs: [Int64] = []
            while try hasRow(statement) {
                let rowID = sqlite3_column_int64(statement, 0)
                guard let raw = sqlite3_column_text(statement, 1).map({ String(cString: $0) }) else {
                    continue
                }
                if requestIds.contains(TokenEvent.normalizeRequestId(raw)) {
                    rowIDs.append(rowID)
                }
            }
            guard !rowIDs.isEmpty else { return 0 }

            var deleted = 0
            for rowID in rowIDs {
                var del: OpaquePointer?
                defer { sqlite3_finalize(del) }
                try prepare("DELETE FROM token_event WHERE rowid = ?;", into: &del)
                sqlite3_bind_int64(del, 1, rowID)
                try step(del)
                deleted += 1
            }
            return deleted
        }
    }

    private func readTokenEventRows(_ statement: OpaquePointer?) throws -> [TokenEvent] {
        var events: [TokenEvent] = []
        while try hasRow(statement) {
            if events.count.isMultiple(of: 256) { try Task.checkCancellation() }
            let rowID = sqlite3_column_int64(statement, 0)
            guard let sourceRaw = sqlite3_column_text(statement, 2).map({ String(cString: $0) }),
                  let source = AgentSource(rawValue: sourceRaw),
                  let model = sqlite3_column_text(statement, 3).map({ String(cString: $0) })
            else {
                continue
            }
            let hasLatency = sqlite3_column_type(statement, 8) != SQLITE_NULL
            let provider: String? = sqlite3_column_type(statement, 9) == SQLITE_NULL
                ? nil
                : sqlite3_column_text(statement, 9).map { String(cString: $0) }
            let providerId: String? = sqlite3_column_type(statement, 10) == SQLITE_NULL
                ? nil
                : sqlite3_column_text(statement, 10).map { String(cString: $0) }
            let costIsEstimated: Bool
            if sqlite3_column_type(statement, 11) == SQLITE_NULL {
                costIsEstimated = true
            } else {
                costIsEstimated = sqlite3_column_int(statement, 11) != 0
            }
            let requestId: String? = sqlite3_column_type(statement, 12) == SQLITE_NULL
                ? nil
                : sqlite3_column_text(statement, 12).map { String(cString: $0) }
            let dataOrigin: TokenDataOrigin
            if sqlite3_column_type(statement, 13) != SQLITE_NULL,
               let raw = sqlite3_column_text(statement, 13).map({ String(cString: $0) }),
               let parsed = TokenDataOrigin(rawValue: raw) {
                dataOrigin = parsed
            } else {
                dataOrigin = .agent
            }
            let legacyCached = Int(sqlite3_column_int64(statement, 6))
            let cacheRead: Int
            if sqlite3_column_type(statement, 14) == SQLITE_NULL {
                cacheRead = legacyCached
            } else {
                cacheRead = Int(sqlite3_column_int64(statement, 14))
            }
            let cacheWrite: Int
            if sqlite3_column_type(statement, 15) == SQLITE_NULL {
                cacheWrite = 0
            } else {
                cacheWrite = Int(sqlite3_column_int64(statement, 15))
            }
            var event = TokenEvent(
                rowID: rowID,
                timestamp: Date(timeIntervalSince1970: sqlite3_column_double(statement, 1)),
                source: source,
                model: model,
                projectPath: sqlite3_column_text(statement, 16).map { String(cString: $0) },
                provider: provider,
                providerId: providerId,
                requestId: requestId,
                inputTokens: Int(sqlite3_column_int64(statement, 4)),
                outputTokens: Int(sqlite3_column_int64(statement, 5)),
                cacheReadTokens: cacheRead,
                cacheWriteTokens: cacheWrite,
                costUSD: sqlite3_column_double(statement, 7),
                costIsEstimated: costIsEstimated,
                latencyMs: hasLatency ? sqlite3_column_double(statement, 8) : nil,
                dataOrigin: dataOrigin
            )
            event.logEventID = sqlite3_column_text(statement, 17).map { String(cString: $0) }
            events.append(event)
        }
        return events
    }



    // MARK: - Low-level helpers

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func exec(_ sql: String) throws {
        if sqlite3_exec(db, sql, nil, nil, nil) != SQLITE_OK {
            throw UsageStoreError.executionFailed(lastErrorMessage())
        }
    }

    private func prepare(_ sql: String, into statement: inout OpaquePointer?) throws {
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw UsageStoreError.executionFailed(lastErrorMessage())
        }
    }

    private func step(_ statement: OpaquePointer?) throws {
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw UsageStoreError.executionFailed(lastErrorMessage())
        }
    }

    // SQLITE_DONE also covers ignored writes. Advancing a cursor or removing a
    // matched proxy is only safe if its corresponding row was actually written.
    private func stepSingleRow(_ statement: OpaquePointer?) throws {
        try step(statement)
        guard sqlite3_changes(db) == 1 else {
            throw UsageStoreError.executionFailed("Expected exactly one usage row to change")
        }
    }

    private func lastErrorMessage() -> String {
        String(cString: sqlite3_errmsg(db))
    }

    private func tableColumns(_ table: String) throws -> Set<String> {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        try prepare("PRAGMA table_info(\(table));", into: &statement)
        var columns: Set<String> = []
        while try hasRow(statement) {
            if let name = sqlite3_column_text(statement, 1) {
                columns.insert(String(cString: name))
            }
        }
        return columns
    }

    private func addColumnIfNeeded(table: String, column: String, ddl: String) throws {
        let columns = try tableColumns(table)
        guard !columns.contains(column) else { return }
        try exec("ALTER TABLE \(table) ADD COLUMN \(column) \(ddl);")
    }



}
