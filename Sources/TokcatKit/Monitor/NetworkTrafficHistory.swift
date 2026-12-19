import Foundation

/// One valid interval. Rates match the smoothed menu bar readings, while
/// volumes come directly from counter differences, including short bursts.
public struct NetworkTrafficSample: Sendable {
    public let end: Date
    public let duration: TimeInterval
    public let received: Double
    public let sent: Double
    public let downloadRate: Double
    public let uploadRate: Double

    public init(end: Date, duration: TimeInterval, received: Double, sent: Double,
                downloadRate: Double, uploadRate: Double) {
        self.end = end
        self.duration = duration
        self.received = received
        self.sent = sent
        self.downloadRate = downloadRate
        self.uploadRate = uploadRate
    }

    public var start: Date { end.addingTimeInterval(-duration) }
}

/// In-memory history for the four rolling dashboard ranges. Never bridge a
/// baseline reset or read failure by integrating the last known rate.
public struct NetworkTrafficHistory {
    public struct Summary {
        public let samples: ArraySlice<NetworkTrafficSample>
        public let end: Date
        public let span: TimeInterval
        public fileprivate(set) var duration: TimeInterval = 0
        public fileprivate(set) var received = 0.0
        public fileprivate(set) var sent = 0.0
        public fileprivate(set) var peakDownload = 0.0
        public fileprivate(set) var peakUpload = 0.0
    }

    private var samples: [NetworkTrafficSample] = []
    public private(set) var latest: NetworkTrafficSample?
    public private(set) var lastUpdate: Date?

    public init() {}

    public mutating func record(_ sample: NetworkTrafficSample?, at now: Date) {
        // A backwards wall-clock change invalidates the chart's time axis.
        if let lastUpdate, now < lastUpdate { samples.removeAll() }
        lastUpdate = now
        latest = nil
        let cutoff = now.addingTimeInterval(-3600)
        if let first = samples.first, first.end <= cutoff {
            samples.removeFirst(samples.prefix { $0.end <= cutoff }.count)
        }
        guard let sample, sample.duration > 0, sample.duration.isFinite,
              sample.end == now else { return }
        latest = sample
        samples.append(sample)
    }

    public func summary(last span: TimeInterval) -> Summary {
        let end = lastUpdate ?? Date()
        let start = end.addingTimeInterval(-span)
        let visible = samples.drop { $0.end <= start }
        var result = Summary(samples: visible, end: end, span: span)
        for sample in visible {
            // Only the oldest interval can straddle the requested boundary.
            let seconds = min(sample.duration, sample.end.timeIntervalSince(start))
            let fraction = seconds / sample.duration
            result.duration += seconds
            result.received += sample.received * fraction
            result.sent += sample.sent * fraction
            result.peakDownload = max(result.peakDownload, sample.downloadRate)
            result.peakUpload = max(result.peakUpload, sample.uploadRate)
        }
        return result
    }
}
