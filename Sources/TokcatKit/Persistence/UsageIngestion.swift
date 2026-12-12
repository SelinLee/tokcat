import Foundation

/// Called only on the app's serial adapter queue. Readers advance their in-memory
/// cursors as they parse. Keep the whole resolved batch until SQLite commits it.
public final class UsageIngestion {
    private struct Pending {
        var events: [TokenEvent]
        var offsets: [String: UInt64]
        var pricing: PricingTable
        var matchCodexProxies: Bool
    }

    public struct Snapshot: Sendable {
        public let totals: UsageStore.Totals
        public let allTimeCost: Double
        public let recent: [TokenEvent]
        public let samples: [TokenEvent]
    }

    public struct Update: Sendable {
        public let progressed: Bool
        public let changed: Bool
        public let snapshot: Snapshot?
    }

    private let store: UsageStore
    private let adapters: CompositeAgentAdapter
    private let proxy: CCSwitchAdapter
    private var enabled: Set<AgentSource>
    private var pricing: PricingTable
    private var pending: Pending?
    private var day: DateInterval?
    private var allTimeCost: Double?
    private var dirty = true

    public init(store: UsageStore, adapters: CompositeAgentAdapter, proxy: CCSwitchAdapter,
                enabled: Set<AgentSource>, pricing: PricingTable) {
        self.store = store
        self.adapters = adapters
        self.proxy = proxy
        self.enabled = enabled
        self.pricing = pricing
        adapters.setEnabled(enabled)
    }

    public var proxyEnabled: Bool { enabled.contains(.ccSwitch) }
    public var codexEnabled: Bool { enabled.contains(.codexCLI) }

    public func setEnabled(_ sources: Set<AgentSource>) {
        enabled = sources
        adapters.setEnabled(sources)
    }

    public func updatePricingTable(_ table: PricingTable) {
        pricing = table
        adapters.updatePricingTable(table)
    }

    public func invalidate() {
        allTimeCost = nil
        dirty = true
    }

    public struct BackfillPage: Sendable {
        public let scanned: Int
        public let updated: Int
        public let deleted: Int
        public let nextCursor: Int64?
        public let lastRowID: Int64
    }

    /// Run one page on the adapter queue. The caller schedules any continuation
    /// separately so live polls and settings changes can run between pages.
    public func backfillProviders(after cursor: Int64?, through lastRowID: Int64? = nil,
                                  limit: Int = 500) throws -> BackfillPage? {
        guard proxyEnabled, limit > 0 else { return nil }
        let end = try lastRowID ?? store.lastTokenEventRowID()
        let rows = try store.loadTokenEventsNeedingProviderBackfill(limit: limit, olderThan: cursor, through: end)
        guard let first = rows.map(\.timestamp).min(), let last = rows.map(\.timestamp).max() else { return nil }
        let attribution = try proxy.readAttribution(from: first.addingTimeInterval(-300),
                                                    to: last.addingTimeInterval(300), limit: 20_000)
        var matchedAt: [Int64: Date] = [:]
        let result = attribution.enrichAgentEvents(rows) { matchedAt[$0] = $1 }
        let changed = result.events.filter { event in
            guard let id = event.rowID else { return false }
            return result.changedRowIDs.contains(id)
        }
        let saved = try store.commitAttribution(changed, matchedIDs: result.matchedRequestIds,
                                                matchedAt: matchedAt, window: attribution.fuzzyWindowSeconds)
        if saved.updated > 0 || saved.deleted > 0 { invalidate() }
        let next = rows.last?.rowID.flatMap { rows.count == limit && $0 < end ? $0 : nil }
        return BackfillPage(scanned: rows.count, updated: saved.updated, deleted: saved.deleted,
                            nextCursor: next, lastRowID: end)
    }

    public func poll(history: Bool, now: Date = Date(), window: TimeInterval = 12) throws -> Update {
        if pending == nil {
            let events = history ? adapters.pollHistoricalBatch(maxFilesPerAdapter: 25) : adapters.pollNewEvents()
            let offsets = adapters.drainDirtyOffsets()
            if !events.isEmpty || !offsets.isEmpty {
                let resolved = proxyEnabled ? proxy.resolveLive(events) : events
                pending = Pending(events: resolved, offsets: offsets, pricing: pricing, matchCodexProxies: proxyEnabled)
            }
        }
        let progressed = pending != nil
        if let batch = pending {
            let saved = try store.commit(events: batch.events, offsets: batch.offsets, pricing: batch.pricing,
                                         matchCodexProxies: batch.matchCodexProxies)
            pending = nil
            dirty = dirty || saved.changed
            if let total = allTimeCost { allTimeCost = total + saved.costDelta }
        }
        return try snapshot(now: now, window: window, progressed: progressed)
    }

    public func snapshot(now: Date = Date(), window: TimeInterval = 12, progressed: Bool = false) throws -> Update {
        let interval = UsagePeriod.day.dateInterval(containing: now)
        guard dirty || day != interval else {
            return Update(progressed: progressed, changed: false, snapshot: nil)
        }

        let totals = try store.totals(in: interval)
        let cost = try allTimeCost ?? store.totalCost()
        let recent = try store.latestEvents(limit: 50)
        // Rebuild the small rate window from committed rows. A streaming update
        // or a matched proxy replaces a row, it must not add another speed sample.
        let samples = try store.loadTokenEvents(from: now.addingTimeInterval(-window), to: now.addingTimeInterval(1))
        let snapshot = Snapshot(totals: totals, allTimeCost: cost, recent: recent, samples: samples)
        allTimeCost = cost
        day = interval
        dirty = false
        return Update(progressed: progressed, changed: true, snapshot: snapshot)
    }
}
