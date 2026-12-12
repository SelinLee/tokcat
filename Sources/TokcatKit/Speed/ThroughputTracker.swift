import Foundation

/// Rolling window token / cost throughput derived from recent `TokenEvent`s.
/// Distinct from `SpeedTracker`, which maps latency → mood.
///
/// Tuned for a "live" feel:
/// - short window so recent bursts dominate
/// - hard zero after a brief idle gap so the rate does not glide down for a minute after work stops
public struct ThroughputTracker: Sendable {
    /// How far back samples contribute to the rate.
    public var windowSeconds: TimeInterval
    /// After this much silence since the newest sample, reported rate is zero.
    public var idleZeroSeconds: TimeInterval
    private var samples: [(timestamp: Date, source: AgentSource, adapter: AgentSource, outputTokens: Int, costUSD: Double)]

    public init(
        windowSeconds: TimeInterval = 12,
        idleZeroSeconds: TimeInterval = 3
    ) {
        self.windowSeconds = max(1, windowSeconds)
        self.idleZeroSeconds = max(0.25, idleZeroSeconds)
        self.samples = []
    }

    public mutating func record(events: [TokenEvent], now: Date = Date()) {
        for event in events {
            let outputTokens = max(0, event.outputTokens)
            let cost = max(0, event.costUSD)
            guard outputTokens > 0 || event.inputTokens > 0 || event.cachedTokens > 0 || cost > 0 else { continue }
            let adapter = event.dataOrigin == .ccSwitchProxy ? AgentSource.ccSwitch : event.source
            samples.append((event.timestamp, event.source, adapter, outputTokens, cost))
        }
        prune(now: now)
    }

    public mutating func tokensPerSecond(now: Date = Date()) -> Double {
        rates(now: now).tokensPerSecond
    }

    public mutating func usdPerSecond(now: Date = Date()) -> Double {
        rates(now: now).usdPerSecond
    }

    public mutating func rates(now: Date = Date(), sessions: [AgentSession] = [],
                               enabledSources: Set<AgentSource>? = nil) -> (tokensPerSecond: Double, usdPerSecond: Double) {
        prune(now: now)
        var measuredSources = Set<AgentSource>()
        var sessionTotal = 0.0
        for session in sessions where session.outputRate != nil {
            guard enabledSources?.contains(session.source) != false else { continue }
            if session.state.isTerminal {
                if let endedAt = session.endedAt, endedAt <= now, now.timeIntervalSince(endedAt) <= windowSeconds {
                    measuredSources.insert(session.source)
                }
            } else if session.showsMenuBarDot(at: now), let rate = session.outputTokensPerSecond(at: now) {
                measuredSources.insert(session.source)
                sessionTotal += rate
            }
        }

        var fallbackOutput = RateWindow()
        var spend = RateWindow()
        for sample in samples where sample.timestamp <= now {
            guard enabledSources?.contains(sample.adapter) != false else { continue }
            if sample.outputTokens > 0, !measuredSources.contains(sample.source) {
                fallbackOutput.add(Double(sample.outputTokens), at: sample.timestamp)
            }
            spend.add(sample.costUSD, at: sample.timestamp)
        }
        return (
            sessionTotal + fallbackOutput.rate(at: now, windowSeconds: windowSeconds, idleZeroSeconds: idleZeroSeconds),
            spend.rate(at: now, windowSeconds: windowSeconds, idleZeroSeconds: idleZeroSeconds)
        )
    }

    private struct RateWindow {
        var earliest = Date.distantFuture
        var latest = Date.distantPast
        var total = 0.0

        mutating func add(_ value: Double, at timestamp: Date) {
            earliest = min(earliest, timestamp)
            latest = max(latest, timestamp)
            total += value
        }

        func rate(at now: Date, windowSeconds: TimeInterval, idleZeroSeconds: TimeInterval) -> Double {
            guard total > 0, now.timeIntervalSince(latest) < idleZeroSeconds else { return 0 }
            return total / max(1, min(now.timeIntervalSince(earliest), windowSeconds))
        }
    }

    public mutating func outputTokensPerSecond(now: Date = Date()) -> Double {
        tokensPerSecond(now: now)
    }

    private mutating func prune(now: Date) {
        let cutoff = now.addingTimeInterval(-windowSeconds)
        samples.removeAll { $0.timestamp < cutoff }
    }
}
