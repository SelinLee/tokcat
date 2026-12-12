import Combine
import Foundation
import TokcatKit

private struct UsageQuery: Hashable, Sendable {
    let period: UsagePeriod
    let group: UsageGroupBy
    let interval: DateInterval
    let calendar: Calendar

    init(period: UsagePeriod, group: UsageGroupBy, date: Date) {
        self.period = period
        self.group = group
        calendar = .current
        interval = period.dateInterval(containing: date, calendar: calendar)
    }
}

/// The dashboard owns a single range of raw events while visible. Regrouping
/// reads that range again in memory without querying or publishing the rows.
private actor UsageDashboardWorker {
    private var cached: (revision: UInt64, interval: DateInterval, events: [TokenEvent])?

    func snapshot(for query: UsageQuery, revision: UInt64, pricing: PricingTable,
                  load: @Sendable (DateInterval) throws -> [TokenEvent]) throws -> UsageSnapshot {
        try Task.checkCancellation()
        let events: [TokenEvent]
        if let cached, cached.revision == revision, cached.interval == query.interval {
            events = cached.events
        } else {
            events = try load(query.interval)
            try Task.checkCancellation()
            cached = (revision, query.interval, events)
        }
        return UsageStats.snapshot(events: events, period: query.period, groupBy: query.group,
                                   pricingTable: pricing, now: query.interval.start, calendar: query.calendar)
    }
}

/// Subscription lifetime follows the actual tab and window, including a
/// reusable window that stays mounted when the user closes it.
@MainActor
final class UsageDashboardStore: ObservableObject {
    @Published private(set) var snapshot: UsageSnapshot?
    @Published private(set) var isLoading = false
    @Published private(set) var error: String?

    private let load: @Sendable (DateInterval) throws -> [TokenEvent]
    private var pricing: PricingTable
    private var selection: UsageQuery?
    private var worker: UsageDashboardWorker?
    private var memo: [UsageQuery: UsageSnapshot] = [:]
    private var revision: UInt64 = 0
    private var request: Task<Void, Never>?

    init(pricing: PricingTable, load: @escaping @Sendable (DateInterval) throws -> [TokenEvent]) {
        self.pricing = pricing
        self.load = load
    }

    func show(period: UsagePeriod, groupBy: UsageGroupBy, date: Date) {
        let query = UsageQuery(period: period, group: groupBy, date: date)
        if selection == query, worker != nil, request != nil || memo[query] != nil { return }
        if worker == nil { worker = UsageDashboardWorker() }
        request?.cancel()
        request = nil
        if selection != query { snapshot = nil }
        selection = query
        error = nil
        if let value = memo[query] {
            snapshot = value
            isLoading = false
        } else {
            refresh()
        }
    }

    func hide() {
        request?.cancel()
        request = nil
        worker = nil
        isLoading = false
    }

    func invalidate(pricing: PricingTable? = nil) {
        if let pricing { self.pricing = pricing }
        revision &+= 1
        memo.removeAll(keepingCapacity: true)
        // Multiple writes during one query need only one follow-up read.
        if request == nil { refresh() }
    }

    private func refresh() {
        guard let query = selection, let worker else { return }
        let version = revision
        isLoading = true
        error = nil
        request = Task { [weak self, pricing, load] in
            let value = try? await worker.snapshot(for: query, revision: version, pricing: pricing, load: load)
            guard let self, !Task.isCancelled, self.selection == query else { return }
            self.request = nil
            guard self.revision == version else {
                self.refresh()
                return
            }
            if let value {
                self.snapshot = value
                if self.memo.count >= 60 { self.memo.removeAll(keepingCapacity: true) }
                self.memo[query] = value
            } else {
                self.error = self.snapshot == nil
                    ? "无法读取所选时段的用量，请检查本地数据库。"
                    : "用量更新失败，当前显示上次成功读取的结果。"
            }
            self.isLoading = false
        }
    }
}
