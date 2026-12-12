import Foundation

/// Rebuilds missing attribution for older Codex rows from the original rollout.
/// Reads can take time on a large catalog. Only the final conditional updates
/// need to be serialized with live ingestion.
public enum CodexHistoryRepair {
    public struct Summary: Sendable, Equatable {
        public var scannedEvents: Int
        public var updatedEvents: Int
        public var sessionFiles: Int

        public init(scannedEvents: Int = 0, updatedEvents: Int = 0, sessionFiles: Int = 0) {
            self.scannedEvents = scannedEvents
            self.updatedEvents = updatedEvents
            self.sessionFiles = sessionFiles
        }
    }

    public struct Plan: Sendable {
        fileprivate var summary = Summary()
        fileprivate var changes: [(original: TokenEvent, updated: TokenEvent)] = []

        /// The provider backfill or a live proxy can update a row during the
        /// scan. Never overwrite those more recent values with a stale repair.
        public func apply(to store: UsageStore) throws -> Summary {
            var result = summary
            result.updatedEvents = try store.applyCodexRepairs(changes)
            return result
        }
    }

    private struct Observation {
        var timestamp: Date
        var sample: CodexRolloutUsage.Sample
    }

    public static func repair(
        store: UsageStore,
        pricingTable: PricingTable,
        sessionsDirectory: URL = CodexCLIAdapter.defaultSessionsDirectory,
        configFileURL: URL = CodexCLIAdapter.defaultConfigFileURL,
        fileManager: FileManager = .default
    ) throws -> Summary {
        try prepare(store: store, pricingTable: pricingTable, sessionsDirectory: sessionsDirectory,
                    configFileURL: configFileURL, fileManager: fileManager).apply(to: store)
    }

    public static func prepare(
        store: UsageStore,
        pricingTable: PricingTable,
        sessionsDirectory: URL = CodexCLIAdapter.defaultSessionsDirectory,
        configFileURL: URL = CodexCLIAdapter.defaultConfigFileURL,
        fileManager: FileManager = .default
    ) throws -> Plan {
        try Task.checkCancellation()
        let events = try store.loadCodexRepairCandidates()
        var plan = Plan()
        guard let earliest = events.map(\.timestamp).min(),
              let latest = events.map(\.timestamp).max() else { return plan }
        plan.summary.scannedEvents = events.count
        let lower = earliest.addingTimeInterval(-180)
        let upper = latest.addingTimeInterval(180)
        lazy var catalog = CodexConfigSnapshot.load(configFileURL: configFileURL, fileManager: fileManager)
        let files = JSONLOffsetReader(fileManager: fileManager).enumerateJSONLFileInfos(under: sessionsDirectory)
        var observations: [Observation] = []
        var byID: [String: CodexRolloutUsage.Sample] = [:]
        let neededIDs = Set(events.compactMap(\.logEventID))
        let hasLegacy = events.contains { $0.logEventID == nil }
        for info in files where info.modifiedAt == .distantPast || info.modifiedAt >= lower {
            try Task.checkCancellation()
            if !hasLegacy && byID.count == neededIDs.count { break }
            plan.summary.sessionFiles += 1
            var parser = CodexRolloutUsage()
            var matches: [Observation] = []
            do {
                try JSONLStream.scan(info.url, to: info.size) { line, _ in
                    guard let sample = parser.consume(line), let stamp = sample.timestamp,
                          stamp >= lower, stamp <= upper,
                          hasLegacy || sample.logEventID.map(neededIDs.contains) == true else { return }
                    matches.append(Observation(timestamp: stamp, sample: sample))
                }
            } catch {
                try Task.checkCancellation()
                // A rollout can move into the archive during a scan. Never
                // use a partial set of observations from a failed file read.
                continue
            }
            for item in matches {
                if let id = item.sample.logEventID, neededIDs.contains(id) { byID[id] = item.sample }
            }
            if hasLegacy { observations.append(contentsOf: matches) }
        }
        try Task.checkCancellation()
        observations.sort { $0.timestamp < $1.timestamp }

        for event in events {
            try Task.checkCancellation()
            let match: CodexRolloutUsage.Sample?
            if let id = event.logEventID { match = byID[id] }
            else { match = bestObservation(for: event, in: observations) }
            guard let match else { continue }
            var next = event
            // Today's defaults cannot establish yesterday's model or relay.
            // Config may only supply a display name for an evidenced ID.
            if let model = match.model, event.model.isEmpty || event.model == "codex" {
                next.model = model
            }
            // Preserve an already known relay and any reported charge.
            if let id = match.providerID ?? event.providerId, !id.isEmpty {
                let display = catalog.displayName(forProviderId: id)
                if (event.providerId ?? "").isEmpty,
                   (event.provider ?? "").isEmpty || event.provider == display || event.provider == id {
                    next.providerId = id
                }
                if (event.provider ?? "").isEmpty, next.providerId == id { next.provider = display }
            }
            guard next != event else { continue }
            if next.costIsEstimated { next.costUSD = pricingTable.estimatedCost(for: next) }
            plan.changes.append((event, next))
        }
        return plan
    }

    /// Older rows lack a native id. Search only the original ±180 second
    /// window and decline ambiguous matches between different projects/models.
    private static func bestObservation(for event: TokenEvent, in observations: [Observation]) -> CodexRolloutUsage.Sample? {
        let start = event.timestamp.addingTimeInterval(-180)
        let end = event.timestamp.addingTimeInterval(180)
        var low = 0, high = observations.count
        while low < high {
            let middle = (low + high) / 2
            if observations[middle].timestamp < start { low = middle + 1 }
            else { high = middle }
        }
        var best: (score: Double, sample: CodexRolloutUsage.Sample)?
        var ambiguous = false
        for item in observations[low...] {
            guard item.timestamp <= end else { break }
            let sample = item.sample
            if let project = event.projectPath, let other = sample.project, project != other { continue }
            if !event.model.isEmpty, event.model != "codex", let model = sample.model, event.model != model { continue }
            let dt = abs(event.timestamp.timeIntervalSince(item.timestamp))
            let tokenDelta = abs(Double(sample.input) + Double(sample.output) + Double(sample.cached) - Double(event.totalTokens))
            if tokenDelta > max(80, Double(event.totalTokens) / 2), dt > 5 { continue }
            let difference = abs(Double(sample.input) - Double(event.inputTokens))
                + abs(Double(sample.output) - Double(event.outputTokens))
            let score = dt + tokenDelta * 0.02 + difference * 0.01
            if let old = best, old.score == score {
                if old.sample.model != sample.model || old.sample.providerID != sample.providerID { ambiguous = true }
            } else if score < (best?.score ?? .infinity) {
                best = (score, sample)
                ambiguous = false
            }
        }
        return ambiguous ? nil : best?.sample
    }
}
