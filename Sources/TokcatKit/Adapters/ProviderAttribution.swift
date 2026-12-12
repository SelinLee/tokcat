import Foundation

/// Resolves every token event to its origin provider (CC Switch relay / official /
/// native provider field) and drops CC Switch proxy rows that already appear in
/// agent logs so the same request is never double-counted.
public struct ProviderAttribution: Sendable {
    public static let defaultFuzzyWindow: TimeInterval = 120
    public struct ProviderInfo: Equatable, Sendable {
        public var id: String
        public var name: String
        public var displayName: String
        public var appType: String
        public var costMultiplier: Double
        public var isCurrent: Bool

        public init(
            id: String,
            name: String,
            displayName: String,
            appType: String,
            costMultiplier: Double,
            isCurrent: Bool
        ) {
            self.id = id
            self.name = name
            self.displayName = displayName
            self.appType = appType
            self.costMultiplier = costMultiplier
            self.isCurrent = isCurrent
        }
    }

    public struct ProxyObservation: Equatable, Sendable {
        public var requestId: String
        public var normalizedRequestId: String
        public var providerId: String
        public var providerDisplayName: String
        public var appType: String
        public var source: AgentSource
        public var model: String
        public var timestamp: Date
        public var inputTokens: Int
        public var outputTokens: Int
        public var cacheReadTokens: Int
        public var cacheWriteTokens: Int
        public var costUSD: Double
        public var costIsEstimated: Bool
        public var costMultiplier: Double
        public var latencyMs: Double?

        public var cachedTokens: Int {
            max(0, cacheReadTokens) + max(0, cacheWriteTokens)
        }

        public init(
            requestId: String,
            normalizedRequestId: String,
            providerId: String,
            providerDisplayName: String,
            appType: String,
            source: AgentSource,
            model: String,
            timestamp: Date,
            inputTokens: Int,
            outputTokens: Int,
            cacheReadTokens: Int = 0,
            cacheWriteTokens: Int = 0,
            costUSD: Double,
            costIsEstimated: Bool,
            costMultiplier: Double = 1,
            latencyMs: Double? = nil
        ) {
            self.requestId = requestId
            self.normalizedRequestId = normalizedRequestId
            self.providerId = providerId
            self.providerDisplayName = providerDisplayName
            self.appType = appType
            self.source = source
            self.model = model
            self.timestamp = timestamp
            self.inputTokens = inputTokens
            self.outputTokens = outputTokens
            self.cacheReadTokens = max(0, cacheReadTokens)
            self.cacheWriteTokens = max(0, cacheWriteTokens)
            self.costUSD = costUSD
            self.costIsEstimated = costIsEstimated
            self.costMultiplier = costMultiplier
            self.latencyMs = latencyMs
        }

        public init(
            requestId: String,
            normalizedRequestId: String,
            providerId: String,
            providerDisplayName: String,
            appType: String,
            source: AgentSource,
            model: String,
            timestamp: Date,
            inputTokens: Int,
            outputTokens: Int,
            cachedTokens: Int,
            costUSD: Double,
            costIsEstimated: Bool,
            costMultiplier: Double = 1,
            latencyMs: Double? = nil
        ) {
            self.init(
                requestId: requestId,
                normalizedRequestId: normalizedRequestId,
                providerId: providerId,
                providerDisplayName: providerDisplayName,
                appType: appType,
                source: source,
                model: model,
                timestamp: timestamp,
                inputTokens: inputTokens,
                outputTokens: outputTokens,
                cacheReadTokens: cachedTokens,
                cacheWriteTokens: 0,
                costUSD: costUSD,
                costIsEstimated: costIsEstimated,
                costMultiplier: costMultiplier,
                latencyMs: latencyMs
            )
        }
    }

    public var providersByAppType: [String: [ProviderInfo]]
    public var proxyByRequestId: [String: ProxyObservation]
    public var proxyObservations: [ProxyObservation]
    /// Prefer matching within this window for fuzzy joins.
    public var fuzzyWindowSeconds: TimeInterval
    /// Local catalog used to reprice estimated agent events after provider is known.
    /// Agent software is only an observation channel; billing key is provider + model.
    public var pricingTable: PricingTable

    public init(
        providersByAppType: [String: [ProviderInfo]] = [:],
        proxyObservations: [ProxyObservation] = [],
        fuzzyWindowSeconds: TimeInterval = ProviderAttribution.defaultFuzzyWindow,
        pricingTable: PricingTable = .catalogDefault
    ) {
        self.providersByAppType = providersByAppType
        self.proxyObservations = proxyObservations
        self.fuzzyWindowSeconds = fuzzyWindowSeconds
        self.pricingTable = pricingTable
        var index: [String: ProxyObservation] = [:]
        for obs in proxyObservations where !obs.normalizedRequestId.isEmpty {
            index[obs.normalizedRequestId] = obs
            // Also index raw id variants.
            index[TokenEvent.normalizeRequestId(obs.requestId)] = obs
        }
        self.proxyByRequestId = index
    }

    private struct RequestKey: Hashable {
        let source: AgentSource
        let id: String
    }

    private struct UsageKey: Hashable {
        let source: AgentSource
        let input: Int
        let output: Int
        let read: Int
        let write: Int
    }

    /// Match by counts only for native records lacking a request ID. Reserve
    /// all known IDs first so an earlier lookalike cannot steal a later match.
    private struct Batch {
        var claimed = Set<RequestKey>()
        var candidates: [UsageKey: [Int]] = [:]

        init(events: [TokenEvent], observations: [ProxyObservation], deferCodexMatching: Bool = false) {
            var needsCounts = false
            for event in events where event.dataOrigin == .agent {
                if let id = event.normalizedRequestId {
                    claimed.insert(RequestKey(source: event.source, id: id))
                } else if !deferCodexMatching || event.source != .codexCLI || event.logEventID == nil {
                    needsCounts = true
                }
            }
            guard needsCounts else { return }
            for (index, obs) in observations.enumerated() where !obs.normalizedRequestId.isEmpty {
                let key = UsageKey(source: obs.source, input: obs.inputTokens, output: obs.outputTokens,
                                   read: obs.cacheReadTokens, write: obs.cacheWriteTokens)
                candidates[key, default: []].append(index)
            }
        }
    }

    // Proxy IDs need only be unique within one agent. Consult the full list on
    // collisions while keeping the usual single-source lookup constant-time.
    private func exactMatch(_ event: TokenEvent, index: [String: ProxyObservation],
                            observations: [ProxyObservation]) -> ProxyObservation? {
        guard let id = event.normalizedRequestId, let hit = index[id] else { return nil }
        if hit.source == event.source { return hit }
        return observations.last { $0.source == event.source && $0.normalizedRequestId == id }
    }

    /// Attribute + dedupe a mixed batch of agent-native and CC Switch proxy events.
    public func resolve(_ events: [TokenEvent]) -> [TokenEvent] {
        resolve(events, deferCodexMatching: false)
    }

    /// Live Codex rows with stable log identities are joined in the same
    /// transaction as the cursors, where both sides of earlier polls are visible.
    func resolve(_ events: [TokenEvent], deferCodexMatching: Bool) -> [TokenEvent] {
        var agentEvents: [TokenEvent] = []
        var proxyEvents: [TokenEvent] = []
        agentEvents.reserveCapacity(events.count)
        proxyEvents.reserveCapacity(events.count)

        for event in events {
            if event.dataOrigin == .ccSwitchProxy {
                proxyEvents.append(event)
            } else {
                agentEvents.append(event)
            }
        }

        // Fold just-arrived proxy rows into the lookup index for this batch.
        var localIndex = proxyByRequestId
        var localProxyObs = proxyObservations
        for event in proxyEvents {
            guard let rid = event.normalizedRequestId else { continue }
            let obs = ProxyObservation(
                requestId: event.requestId ?? rid,
                normalizedRequestId: rid,
                providerId: event.providerId ?? "",
                providerDisplayName: event.providerDisplayName,
                appType: appTypes(for: event.source).first ?? "",
                source: event.source,
                model: event.model,
                timestamp: event.timestamp,
                inputTokens: event.inputTokens,
                outputTokens: event.outputTokens,
                cacheReadTokens: event.cacheReadTokens,
                cacheWriteTokens: event.cacheWriteTokens,
                costUSD: event.costUSD,
                costIsEstimated: event.costIsEstimated,
                costMultiplier: 1,
                latencyMs: event.latencyMs
            )
            localIndex[rid] = obs
            localProxyObs.append(obs)
        }

        var batch = Batch(events: agentEvents, observations: localProxyObs, deferCodexMatching: deferCodexMatching)
        var resolvedAgents: [TokenEvent] = []
        resolvedAgents.reserveCapacity(agentEvents.count)

        for var event in agentEvents {
            let deferMatch = deferCodexMatching && event.source == .codexCLI && event.logEventID != nil
            if let hit = exactMatch(event, index: localIndex, observations: localProxyObs)
                ?? (deferMatch ? nil : fuzzyMatch(for: event, in: localProxyObs, batch: batch)) {
                apply(hit, to: &event)
                batch.claimed.insert(RequestKey(source: hit.source, id: hit.normalizedRequestId))
            } else if event.provider == nil || event.provider?.isEmpty == true {
                if let current = currentProvider(for: event.source) {
                    event.provider = current.displayName
                    event.providerId = current.id
                }
            }
            repriceIfEstimated(&event)
            resolvedAgents.append(event)
        }

        // Keep only proxy rows that did not match an agent log (true proxy-only traffic).
        let residualProxy = proxyEvents.filter { event in
            guard let rid = event.normalizedRequestId else { return true }
            return !batch.claimed.contains(RequestKey(source: event.source, id: rid))
        }

        return (resolvedAgents + residualProxy).sorted { $0.timestamp < $1.timestamp }
    }

    /// Backfill-only path: fill provider / requestId / reported cost on agent-origin
    /// events using CC Switch observations. Does **not** drop rows and does **not**
    /// fall back to the currently-selected provider (that would rewrite history).
    public func enrichAgentEvents(
        _ events: [TokenEvent],
        allowCurrentProviderFallback: Bool = false
    ) -> (events: [TokenEvent], changedRowIDs: Set<Int64>, matchedRequestIds: Set<String>) {
        enrichAgentEvents(events, allowCurrentProviderFallback: allowCurrentProviderFallback) { _, _ in }
    }

    /// Pass the relay time to the store for a reverse uniqueness check that
    /// includes requests outside this page and native rows already attributed.
    func enrichAgentEvents(
        _ events: [TokenEvent],
        allowCurrentProviderFallback: Bool = false,
        onCountMatch: (Int64, Date) -> Void
    ) -> (events: [TokenEvent], changedRowIDs: Set<Int64>, matchedRequestIds: Set<String>) {
        let localIndex = proxyByRequestId
        let localProxyObs = proxyObservations
        var batch = Batch(events: events, observations: localProxyObs)
        var changed: Set<Int64> = []
        var matched = Set<String>()
        var output: [TokenEvent] = []
        output.reserveCapacity(events.count)

        for original in events {
            var event = original
            // Proxy-origin rows already carry provider from CC Switch.
            if event.dataOrigin == .ccSwitchProxy {
                output.append(event)
                continue
            }

            let before = event
            if let hit = exactMatch(event, index: localIndex, observations: localProxyObs)
                ?? fuzzyMatch(for: event, in: localProxyObs, batch: batch) {
                if let row = event.rowID, event.normalizedRequestId == nil {
                    onCountMatch(row, hit.timestamp)
                }
                apply(hit, to: &event)
                batch.claimed.insert(RequestKey(source: hit.source, id: hit.normalizedRequestId))
                matched.insert(hit.normalizedRequestId)
            } else if allowCurrentProviderFallback,
                      event.provider == nil || event.provider?.isEmpty == true,
                      let current = currentProvider(for: event.source) {
                event.provider = current.displayName
                event.providerId = current.id
            } else {
                output.append(event)
                continue
            }
            repriceIfEstimated(&event)

            if event != before, let rowID = event.rowID {
                changed.insert(rowID)
            }
            output.append(event)
        }

        return (output, changed, matched)
    }

    // MARK: - Internals

    private func apply(_ hit: ProxyObservation, to event: inout TokenEvent) {
        event.provider = hit.providerDisplayName
        event.providerId = hit.providerId.isEmpty ? event.providerId : hit.providerId
        if event.normalizedRequestId == nil {
            event.requestId = hit.requestId
        }
        // Prefer non-estimated / reported proxy cost when available.
        if !hit.costIsEstimated, hit.costUSD > 0 {
            event.costUSD = hit.costUSD
            event.costIsEstimated = false
        } else if event.costIsEstimated, hit.costUSD > 0 {
            event.costUSD = hit.costUSD
            event.costIsEstimated = hit.costIsEstimated
        }
        if event.latencyMs == nil {
            event.latencyMs = hit.latencyMs
        }
    }

    /// Billing is provider-centric: once provider is known, recompute estimated
    /// costs from the local catalog (botcf rates etc.) instead of agent-global rates.
    private func repriceIfEstimated(_ event: inout TokenEvent) {
        guard event.costIsEstimated else { return }
        let providerHint = event.provider ?? event.providerId
        let next = pricingTable.estimatedCost(for: event)
        // Always re-evaluate with provider so botcf rows beat official globals.
        if providerHint != nil || next != event.costUSD {
            event.costUSD = next
            event.costIsEstimated = true
        }
    }

    private func fuzzyMatch(
        for event: TokenEvent,
        in observations: [ProxyObservation],
        batch: Batch
    ) -> ProxyObservation? {
        // Never bind two different known IDs. With no ID, require matching
        // counts and one unambiguous request before reusing its billing identity.
        guard event.normalizedRequestId == nil else { return nil }
        // Relay gateways often rewrite model names (request_model ≠ pricing_model),
        // so model equality is optional. Prefer token+time proximity on same source.
        let key = UsageKey(source: event.source, input: event.inputTokens, output: event.outputTokens,
                           read: event.cacheReadTokens, write: event.cacheWriteTokens)
        guard let candidates = batch.candidates[key] else { return nil }
        var match: ProxyObservation?
        for index in candidates {
            let obs = observations[index]
            guard !batch.claimed.contains(RequestKey(source: obs.source, id: obs.normalizedRequestId)),
                  abs(obs.timestamp.timeIntervalSince(event.timestamp)) <= fuzzyWindowSeconds else { continue }
            if let match, match.normalizedRequestId != obs.normalizedRequestId { return nil }
            match = obs
        }
        return match
    }

    private func currentProvider(for source: AgentSource) -> ProviderInfo? {
        for appType in appTypes(for: source) {
            if let list = providersByAppType[appType] {
                if let current = list.first(where: \.isCurrent) {
                    return current
                }
                if let only = list.first {
                    return only
                }
            }
        }
        return nil
    }

    public static func appTypes(for source: AgentSource) -> [String] {
        switch source {
        case .claudeCode:
            return ["claude-desktop", "claude"]
        case .codexCLI:
            return ["codex"]
        case .openClaw:
            return ["openclaw"]
        case .geminiCLI:
            return ["gemini"]
        case .ccSwitch:
            return ["claude-desktop", "claude", "codex", "gemini", "openclaw", "opencode"]
        default:
            return []
        }
    }

    private func appTypes(for source: AgentSource) -> [String] {
        Self.appTypes(for: source)
    }
}
