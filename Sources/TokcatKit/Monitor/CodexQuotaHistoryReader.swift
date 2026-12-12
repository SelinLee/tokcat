import CryptoKit
import Foundation

/// On-demand, file-only history. Retains compact counters, never conversation bodies.
/// Reads are serialized by a lock, including access to the compact file cache.
public final class CodexQuotaHistoryReader: @unchecked Sendable {
    private let lock = NSLock()
    private struct FileVersion: Equatable {
        let identifier: NSObject?
        let size: Int
        let modified: Date
    }
    private struct FileCache {
        let version: FileVersion
        let cursor: UInt64
        let fingerprint: SHA256.Digest
        let parser: Parser
        let samples: [QuotaObservation]
    }
    private static let fileKeys: Set<URLResourceKey> = [
        .isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .fileResourceIdentifierKey
    ]
    private let directories: [URL]
    private var cache: [String: FileCache] = [:]
    public init(directories: [URL] = CodexLocalUsageReader.defaultDirectories()) { self.directories = directories }

    public func read(in interval: DateInterval) throws -> [QuotaEfficiencyDay] {
        lock.lock()
        defer { lock.unlock() }
        var observations: [QuotaObservation] = []
        var seen = Set<String>()
        for directory in directories {
            try Task.checkCancellation()
            guard FileManager.default.fileExists(atPath: directory.path) else { continue }
            var enumerationError: Error?
            guard let files = FileManager.default.enumerator(at: directory,
                includingPropertiesForKeys: Array(Self.fileKeys),
                options: [.skipsHiddenFiles], errorHandler: { _, error in enumerationError = error; return false }) else { continue }
            for case let url as URL in files where url.pathExtension == "jsonl" {
                try Task.checkCancellation()
                let values = try url.resourceValues(forKeys: Self.fileKeys)
                guard values.isRegularFile == true, let size = values.fileSize, size >= 0,
                      let modified = values.contentModificationDate else { continue }
                let path = url.path
                seen.insert(path)
                // A file older than the range cannot contain newer local observations.
                guard modified >= interval.start else { continue }
                let version = FileVersion(identifier: values.fileResourceIdentifier as? NSObject,
                                          size: size, modified: modified)
                let entry: FileCache
                if let saved = cache[path], saved.version == version {
                    entry = saved
                } else {
                    entry = try readFile(url, version: version, saved: cache[path])
                    cache[path] = entry
                }
                for sample in entry.samples where sample.date >= interval.start && sample.date < interval.end {
                    observations.append(sample)
                }
            }
            if let enumerationError { throw enumerationError }
        }
        cache = cache.filter { seen.contains($0.key) }
        return QuotaEfficiency.daily(observations)
    }

    /// Rollouts normally grow by appending complete lines. A replacement,
    /// truncation, or changed boundary invalidates both counters and samples.
    /// Only fingerprints are retained, never the tool output near a cursor.
    private func readFile(_ url: URL, version: FileVersion, saved: FileCache?) throws -> FileCache {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var start: UInt64 = 0
        var parser = Parser(session: url.deletingPathExtension().lastPathComponent)
        var samples: [QuotaObservation] = []
        if let saved, saved.cursor > 0, let identifier = version.identifier,
           saved.version.identifier == identifier, version.size > saved.version.size,
           version.modified >= saved.version.modified,
           try fingerprint(file, through: saved.cursor) == saved.fingerprint {
            start = saved.cursor
            parser = saved.parser
            samples = saved.samples
        }
        let cursor = try JSONLStream.scan(file, from: start, to: UInt64(version.size),
                                          maxLineBytes: 1_048_576) { data, _ in
            parser.process(data, into: &samples)
        }
        try Task.checkCancellation()
        return FileCache(version: version, cursor: cursor, fingerprint: try fingerprint(file, through: cursor),
                         parser: parser, samples: samples)
    }

    private func fingerprint(_ file: FileHandle, through end: UInt64) throws -> SHA256.Digest {
        var digest = SHA256()
        let length = min(end, 2_048)
        for offset in end > length ? [0, end - length] : [0] where length > 0 {
            try file.seek(toOffset: offset)
            guard let data = try file.read(upToCount: Int(length)), data.count == Int(length) else {
                throw CocoaError(.fileReadUnknown)
            }
            digest.update(data: data)
        }
        return digest.finalize()
    }

    private struct Parser {
        private static let markers = ["\"token_count\"", "\"session_meta\"", "\"turn_context\""].map { Data($0.utf8) }
        var session: String
        var previous: CodexRolloutUsage.Counts?
        var provider: String?
        var model = "未知模型"
        var lastDate: Date?
        var ordinal = 0

        mutating func process(_ data: Data, into result: inout [QuotaObservation]) {
            guard Self.markers.contains(where: { data.range(of: $0) != nil }) else { return }
            guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let payload = root["payload"] as? [String: Any] else { return }
            if root["type"] as? String == "session_meta" {
                if let id = payload["id"] as? String, id != session { self = Parser(session: id) }
                provider = payload["model_provider"] as? String
                if let name = payload["model"] as? String, !name.isEmpty {
                    model = ModelNameFormatting.shortDisplayName(name)
                }
                return
            }
            if root["type"] as? String == "turn_context" {
                if let name = payload["model"] as? String, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    model = ModelNameFormatting.shortDisplayName(name)
                } else { model = "未知模型" }
                return
            }
            guard root["type"] as? String == "event_msg", payload["type"] as? String == "token_count",
                  provider == nil || provider == "openai",
                  let timestamp = root["timestamp"] as? String,
                  let date = AgentDateParsing.parseISO8601(timestamp) else { return }
            var delta = UsageTokenCounts()
            if let info = payload["info"] as? [String: Any],
               let total = CodexRolloutUsage.Counts(info["total_token_usage"]) {
                var change: CodexRolloutUsage.Counts?
                if let previous {
                    change = total.delta(from: previous)
                } else if let last = CodexRolloutUsage.Counts(info["last_token_usage"]),
                          last.input == total.input, last.output == total.output {
                    // A resumed log's lifetime total must never be imported as a delta.
                    change = total
                }
                if let change {
                    let cached = min(change.input, change.cached)
                    delta = UsageTokenCounts(input: change.input - cached, cacheRead: cached, output: change.output)
                }
                previous = total
            }
            var windows: [CodexUsageWindowKind: QuotaObservation.Window] = [:]
            let limits = payload["rate_limits"] as? [String: Any]
            if limits?["limit_id"] == nil || limits?["limit_id"] is NSNull || limits?["limit_id"] as? String == "codex" {
                for key in ["primary", "secondary"] {
                    guard let raw = limits?[key] as? [String: Any],
                          let percent = (raw["used_percent"] as? NSNumber)?.doubleValue,
                          let reset = (raw["resets_at"] as? NSNumber)?.doubleValue,
                          let minutes = (raw["window_minutes"] as? NSNumber)?.doubleValue,
                          minutes.isFinite, minutes > 0, minutes <= 525_600, reset.isFinite,
                          let kind = CodexUsageParser.classify(windowSeconds: Int(minutes * 60)) else { continue }
                    windows[kind] = .init(percent: percent, reset: reset, seconds: Int(minutes * 60))
                }
            }
            // Several counter updates and a quota-only update can share
            // a timestamp. Keep their order and deduplicate copied rollouts.
            ordinal = date == lastDate ? ordinal + 1 : 0
            lastDate = date
            let suffix = ordinal == 0 ? "" : String(format: "|%010ld", ordinal)
            let id = "\(session)|\(date.timeIntervalSince1970.bitPattern)\(suffix)"
            result.append(.init(date: date, id: id, tokens: delta, windows: windows,
                                plan: limits?["plan_type"] as? String, model: model))
        }
    }
}
