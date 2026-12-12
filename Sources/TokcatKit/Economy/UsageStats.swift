import Foundation

/// Time range used by the usage dashboard (day / week / month).
public enum UsagePeriod: String, CaseIterable, Sendable, Identifiable {
    case day
    case week
    case month

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .day: return "日"
        case .week: return "周"
        case .month: return "月"
        }
    }

    /// Inclusive-start, exclusive-end range ending at `now` (or covering the calendar unit containing `now`).
    public func dateInterval(containing now: Date = Date(), calendar: Calendar = .current) -> DateInterval {
        switch self {
        case .day:
            let start = calendar.startOfDay(for: now)
            let end = calendar.date(byAdding: .day, value: 1, to: start) ?? now.addingTimeInterval(86_400)
            return DateInterval(start: start, end: end)
        case .week:
            let startOfDay = calendar.startOfDay(for: now)
            let weekday = calendar.component(.weekday, from: startOfDay)
            // Calendar weekday: 1 = Sunday … 7 = Saturday. Prefer Monday-start weeks when possible.
            let firstWeekday = calendar.firstWeekday
            let daysFromStart = (weekday - firstWeekday + 7) % 7
            let start = calendar.date(byAdding: .day, value: -daysFromStart, to: startOfDay) ?? startOfDay
            let end = calendar.date(byAdding: .day, value: 7, to: start) ?? now.addingTimeInterval(7 * 86_400)
            return DateInterval(start: start, end: end)
        case .month:
            let comps = calendar.dateComponents([.year, .month], from: now)
            let start = calendar.date(from: comps) ?? calendar.startOfDay(for: now)
            let end = calendar.date(byAdding: .month, value: 1, to: start) ?? now.addingTimeInterval(30 * 86_400)
            return DateInterval(start: start, end: end)
        }
    }

    public var bucketComponent: Calendar.Component {
        switch self {
        case .day: return .hour
        case .week, .month: return .day
        }
    }
}

/// How chart series are split.
public enum UsageGroupBy: String, CaseIterable, Sendable, Identifiable {
    /// Billing axis: which provider sold the tokens.
    case provider
    case model
    /// Observation channel only (Claude Code / Codex / ...). Secondary to provider.
    case agent
    case project

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .provider: return "中转站"
        case .model: return "模型"
        case .agent: return "Agent"
        case .project: return "项目"
        }
    }
}

/// One aggregated series (e.g. one agent or one model).
public struct UsageSeries: Identifiable, Equatable, Sendable {
    public var id: String { key }
    public var key: String
    public var displayName: String
    public var points: [UsageSeriesPoint]
    public var totalTokens: Int
    public var totalCostUSD: Double

    /// A full calendar grid is retained for aggregation. Only elapsed buckets
    /// should be rendered, so an unfinished day never trends to zero at midnight.
    public func observedPoints(through now: Date) -> ArraySlice<UsageSeriesPoint> {
        points.prefix { $0.bucketStart <= now }
    }

    public init(
        key: String,
        displayName: String,
        points: [UsageSeriesPoint],
        totalTokens: Int,
        totalCostUSD: Double
    ) {
        self.key = key
        self.displayName = displayName
        self.points = points
        self.totalTokens = totalTokens
        self.totalCostUSD = totalCostUSD
    }
}

/// A single time-bucket sample on a usage series.
public struct UsageSeriesPoint: Identifiable, Equatable, Sendable {
    public var id: Date { bucketStart }
    public var bucketStart: Date
    public var tokens: Int
    public var costUSD: Double
    public var speed: UsageSpeed = .init()

    public init(bucketStart: Date, tokens: Int, costUSD: Double) {
        self.bucketStart = bucketStart
        self.tokens = tokens
        self.costUSD = costUSD
    }
}

/// Named total for a breakdown row (agent/model list under the chart).
public struct UsageBreakdownItem: Identifiable, Equatable, Sendable {
    public var id: String { key }
    public var key: String
    public var displayName: String
    public var tokens: Int
    public var costUSD: Double
    public var inputTokens: Int
    public var outputTokens: Int
    /// Rate(s) used for this row's cost, e.g. `$0.40/$3.16 · botcf` or `上报实价`.
    public var rateLabel: String?
    /// Distinct models contributing to this row (for multi-model provider groups).
    public var modelCount: Int
    public var speed: UsageSpeed = .init()

    public init(
        key: String,
        displayName: String,
        tokens: Int,
        costUSD: Double,
        inputTokens: Int,
        outputTokens: Int,
        rateLabel: String? = nil,
        modelCount: Int = 0
    ) {
        self.key = key
        self.displayName = displayName
        self.tokens = tokens
        self.costUSD = costUSD
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.rateLabel = rateLabel
        self.modelCount = modelCount
    }
}

public struct UsageTrendBucket: Equatable, Sendable {
    public let interval: DateInterval
    public let isPartial: Bool
    public let tokens: Int
    public let costUSD: Double
    public let speed: UsageSpeed
}

/// Full dashboard snapshot for a selected period + grouping.
public struct UsageSnapshot: Equatable, Sendable {
    public var period: UsagePeriod
    public var groupBy: UsageGroupBy
    public var interval: DateInterval
    public var totalTokens: Int
    public var totalCostUSD: Double
    public var inputTokens: Int
    public var outputTokens: Int
    public var series: [UsageSeries]
    public var breakdown: [UsageBreakdownItem]
    /// Event rows in range (for subtitle / empty states without re-scanning raw events).
    public var eventCount: Int
    public var estimatedEventCount: Int
    public var tokenCounts: UsageTokenCounts = .init()
    public var speed: UsageSpeed = .init()

    public init(
        period: UsagePeriod,
        groupBy: UsageGroupBy,
        interval: DateInterval,
        totalTokens: Int,
        totalCostUSD: Double,
        inputTokens: Int,
        outputTokens: Int,
        series: [UsageSeries],
        breakdown: [UsageBreakdownItem],
        eventCount: Int = 0,
        estimatedEventCount: Int = 0
    ) {
        self.period = period
        self.groupBy = groupBy
        self.interval = interval
        self.totalTokens = totalTokens
        self.totalCostUSD = totalCostUSD
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.series = series
        self.breakdown = breakdown
        self.eventCount = eventCount
        self.estimatedEventCount = estimatedEventCount
    }

    /// Look up a chart interval using its actual boundaries, including repeated
    /// local hours. Combine timing samples before computing the output rate.
    public func bucket(at date: Date, through now: Date) -> UsageTrendBucket? {
        guard date >= interval.start, date < interval.end,
              let grid = series.first?.points,
              let index = grid.lastIndex(where: { $0.bucketStart <= date }),
              grid[index].bucketStart <= now else { return nil }
        let start = grid[index].bucketStart
        let end = index + 1 < grid.count ? grid[index + 1].bucketStart : interval.end
        var tokens = 0, cost = 0.0, speed = UsageSpeed()
        for item in series {
            guard item.points.indices.contains(index), item.points[index].bucketStart == start else { continue }
            let point = item.points[index]
            tokens += point.tokens
            cost += point.costUSD
            speed.outputTokens += point.speed.outputTokens
            speed.seconds += point.speed.seconds
            speed.sampleCount += point.speed.sampleCount
        }
        return UsageTrendBucket(interval: .init(start: start, end: end), isPartial: now < end,
                                tokens: tokens, costUSD: cost, speed: speed)
    }

    public static func empty(
        period: UsagePeriod,
        groupBy: UsageGroupBy,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> UsageSnapshot {
        let interval = period.dateInterval(containing: now, calendar: calendar)
        return UsageSnapshot(
            period: period,
            groupBy: groupBy,
            interval: interval,
            totalTokens: 0,
            totalCostUSD: 0,
            inputTokens: 0,
            outputTokens: 0,
            series: [],
            breakdown: [],
            eventCount: 0,
            estimatedEventCount: 0
        )
    }
}

/// Aggregates `TokenEvent`s into chart-ready series for the main dashboard.
public enum UsageStats {
    /// Soft cap so the chart stays readable when many models appear.
    public static let maxSeriesCount = 8

    /// Sum only recorded, completed turn spans, clipped to this period.
    /// Parallel turns contribute independently. Missing timing is never guessed.
    public static func projectDurations(_ tasks: [AgentTaskRecord], in interval: DateInterval) -> [String: TimeInterval] {
        var durations: [String: TimeInterval] = [:]
        var seen = Set<String>()
        for task in tasks where !task.activityOnly {
            let session = task.session
            guard session.state.isTerminal, let path = session.projectPath, !path.isEmpty,
                  let start = session.startedAt, let end = session.endedAt, end > start,
                  seen.insert(task.id).inserted else { continue }
            let duration = min(interval.end, end).timeIntervalSince(max(interval.start, start))
            if duration > 0 { durations[path, default: 0] += duration }
        }
        return durations
    }

    public static func snapshot(
        events: [TokenEvent],
        period: UsagePeriod,
        groupBy: UsageGroupBy,
        pricingTable: PricingTable = .catalogDefault,
        now: Date = Date(),
        calendar: Calendar = .current,
        maxSeries: Int = maxSeriesCount
    ) -> UsageSnapshot {
        let interval = period.dateInterval(containing: now, calendar: calendar)
        var snapshot = UsageSnapshot(
            period: period, groupBy: groupBy, interval: interval,
            totalTokens: 0, totalCostUSD: 0, inputTokens: 0, outputTokens: 0,
            series: [], breakdown: []
        )
        guard !events.isEmpty else { return snapshot }
        let buckets = makeBuckets(period: period, interval: interval, calendar: calendar)
        var groupTotals: [String: GroupTotal] = [:]

        // Cache each label by its own inputs for this snapshot only. Moving
        // between projects does not require re-matching the same billing rate.
        enum GroupInput: Hashable {
            case project(String?)
            case agent(AgentSource)
            case model(String)
            case provider(String?, String?)
        }
        struct RateInput: Hashable {
            let model: String
            let provider: String?
            let estimated: Bool
        }
        var groups: [GroupInput: (key: String, display: String)] = [:]
        var rates: [RateInput: String] = [:]
        var models: [String: String] = [:]
        func group(for event: TokenEvent) -> (key: String, display: String) {
            let input: GroupInput
            switch groupBy {
            case .project: input = .project(event.projectPath)
            case .agent: input = .agent(event.source)
            case .model: input = .model(event.model)
            case .provider: input = .provider(event.provider, event.providerId)
            }
            if let cached = groups[input] { return cached }
            let value = groupKey(for: event, groupBy: groupBy, pricingTable: pricingTable)
            groups[input] = value
            return value
        }

        for event in events where event.timestamp >= interval.start && event.timestamp < interval.end {
            let (key, display) = group(for: event)
            let model: String
            if let cached = models[event.model] {
                model = cached
            } else {
                model = shortModelName(event.model).lowercased()
                models[event.model] = model
            }
            let input = RateInput(model: event.model, provider: event.provider ?? event.providerId,
                                  estimated: event.costIsEstimated)
            let rate: String
            if let cached = rates[input] {
                rate = cached
            } else {
                rate = rateLabel(for: event, pricingTable: pricingTable)
                rates[input] = rate
            }

            // Mutate the dictionaries in place so recording one event doesn't
            // copy every existing bucket, model and rate in its group.
            let index = bucketIndex(for: event.timestamp, in: buckets)
            groupTotals[key, default: GroupTotal(display: display)]
                .record(event, model: model, rate: rate, index: index, buckets: buckets)
            snapshot.eventCount += 1
            if event.costIsEstimated { snapshot.estimatedEventCount += 1 }
            snapshot.totalCostUSD += event.costUSD
            snapshot.tokenCounts = snapshot.tokenCounts + UsageTokenCounts(event)
            snapshot.speed.record(event)
        }
        snapshot.totalTokens = snapshot.tokenCounts.total
        snapshot.inputTokens = snapshot.tokenCounts.input
        snapshot.outputTokens = snapshot.tokenCounts.output

        let sortedKeys = groupTotals.keys.sorted { lhs, rhs in
            let lt = groupTotals[lhs]?.tokens ?? 0
            let rt = groupTotals[rhs]?.tokens ?? 0
            if lt != rt { return lt > rt }
            return lhs < rhs
        }

        let limit = max(0, maxSeries)
        let overflowKeys = sortedKeys.dropFirst(limit)
        snapshot.series = sortedKeys.prefix(limit).map { key in
            let meta = groupTotals[key]!
            let points = buckets.enumerated().map { index, start in
                meta.cells[index] ?? UsageSeriesPoint(bucketStart: start, tokens: 0, costUSD: 0)
            }
            return UsageSeries(
                key: key,
                displayName: meta.display,
                points: points,
                totalTokens: meta.tokens,
                totalCostUSD: meta.cost
            )
        }

        if !overflowKeys.isEmpty {
            var otherPoints = buckets.map { UsageSeriesPoint(bucketStart: $0, tokens: 0, costUSD: 0) }
            var otherTokens = 0
            var otherCost = 0.0
            for key in overflowKeys {
                let meta = groupTotals[key]!
                otherTokens += meta.tokens
                otherCost += meta.cost
                for (index, cell) in meta.cells {
                    otherPoints[index].tokens += cell.tokens
                    otherPoints[index].costUSD += cell.costUSD
                }
            }
            // Keep the original addition order for floating-point latencies
            // across groups. Only overflow series with timing need this pass.
            if snapshot.speed.sampleCount > 0 {
                let overflow = Set(overflowKeys)
                for event in events where event.latencyMs != nil && event.outputTokens > 0
                    && event.timestamp >= interval.start && event.timestamp < interval.end {
                    if overflow.contains(group(for: event).key),
                       let index = bucketIndex(for: event.timestamp, in: buckets) {
                        otherPoints[index].speed.record(event)
                    }
                }
            }
            snapshot.series.append(
                UsageSeries(
                    key: "__other__",
                    displayName: "其他",
                    points: otherPoints,
                    totalTokens: otherTokens,
                    totalCostUSD: otherCost
                )
            )
        }

        snapshot.breakdown = sortedKeys.map { key in
            let meta = groupTotals[key]!
            var item = UsageBreakdownItem(
                key: key,
                displayName: meta.display,
                tokens: meta.tokens,
                costUSD: meta.cost,
                inputTokens: meta.input,
                outputTokens: meta.output,
                rateLabel: summarizeRateLabels(meta.rateLabels),
                modelCount: meta.models.count
            )
            item.speed = meta.speed
            return item
        }
        return snapshot
    }

    // MARK: - Internals

    private struct GroupTotal {
        let display: String
        var tokens = 0
        var cost = 0.0
        var input = 0
        var output = 0
        var models = Set<String>()
        var rateLabels: [String: Int] = [:]
        var speed = UsageSpeed()
        var cells: [Int: UsageSeriesPoint] = [:]

        mutating func record(_ event: TokenEvent, model: String, rate: String, index: Int?, buckets: [Date]) {
            let count = event.totalTokens
            tokens += count
            cost += event.costUSD
            input += event.inputTokens
            output += event.outputTokens
            models.insert(model)
            rateLabels[rate, default: 0] += max(1, count)
            speed.record(event)
            guard let index else { return }
            var cell = cells[index] ?? UsageSeriesPoint(bucketStart: buckets[index], tokens: 0, costUSD: 0)
            cell.tokens += count
            cell.costUSD += event.costUSD
            cell.speed.record(event)
            cells[index] = cell
        }
    }

    private static func groupKey(
        for event: TokenEvent,
        groupBy: UsageGroupBy,
        pricingTable: PricingTable
    ) -> (key: String, display: String) {
        switch groupBy {
        case .project:
            guard let path = event.projectPath, !path.isEmpty else { return ("__unknown_project__", "未记录项目") }
            return (path, (path as NSString).abbreviatingWithTildeInPath)
        case .agent:
            return (event.source.rawValue, event.source.displayName)
        case .model:
            let short = shortModelName(event.model)
            return (short.lowercased(), short)
        case .provider:
            // Collapse botcf_chatgpt / botcf-claude into the same family when the
            // catalog knows a matching providerKey (e.g. `botcf`).
            let rawName = event.providerDisplayName
            let family = pricingTable.resolvedProviderFamily(
                for: event.provider ?? event.providerId
            )
            if let family, !family.isEmpty {
                // Display the family for known relays; keep raw name when unknown.
                let display: String
                if rawName.lowercased() == family || rawName.lowercased().hasPrefix(family) {
                    display = family
                } else if PricingTable.providersMatch(providerKey: family, candidate: rawName) {
                    display = family
                } else {
                    display = rawName
                }
                return (family, display)
            }
            return (rawName.lowercased(), rawName)
        }
    }

    private static func rateLabel(for event: TokenEvent, pricingTable: PricingTable) -> String {
        pricingTable.rateLabel(
            model: event.model,
            provider: event.provider ?? event.providerId,
            costIsEstimated: event.costIsEstimated
        )
    }

    private static func summarizeRateLabels(_ labels: [String: Int]) -> String? {
        guard !labels.isEmpty else { return nil }
        // Prefer the rate covering the most tokens.
        let ordered = labels.sorted { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value > rhs.value }
            return lhs.key < rhs.key
        }
        if ordered.count == 1 {
            return ordered[0].key
        }
        let top = ordered.prefix(2).map { $0.key }
        let extra = ordered.count - 2
        if extra > 0 {
            return top.joined(separator: " · ") + " +" + String(extra)
        }
        return top.joined(separator: " · ")
    }

    private static func shortModelName(_ model: String) -> String {
        ModelNameFormatting.shortDisplayName(model)
    }

    private static func makeBuckets(
        period: UsagePeriod,
        interval: DateInterval,
        calendar: Calendar
    ) -> [Date] {
        var buckets: [Date] = []
        var cursor = interval.start
        let component = period.bucketComponent
        while cursor < interval.end {
            buckets.append(cursor)
            guard let next = calendar.date(byAdding: component, value: 1, to: cursor), next > cursor else {
                break
            }
            cursor = next
        }
        return buckets
    }

    private static func bucketIndex(for date: Date, in buckets: [Date]) -> Int? {
        guard !buckets.isEmpty else { return nil }
        // Binary search for the rightmost bucket start <= date.
        var low = 0
        var high = buckets.count - 1
        var answer: Int?
        while low <= high {
            let mid = (low + high) / 2
            if buckets[mid] <= date {
                answer = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return answer
    }
}
