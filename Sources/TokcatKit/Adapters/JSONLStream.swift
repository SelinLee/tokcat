import Foundation

/// Streams complete JSONL records without retaining an entire rollout or large
/// tool result. The returned cursor stops before an unfinished trailing record.
/// The caller publishes its parser state and cursor together on success.
enum JSONLStream {
    @discardableResult
    static func scan(_ url: URL, from start: UInt64 = 0, to end: UInt64? = nil,
                     maxLineBytes: Int = 4 * 1024 * 1024,
                     visit: (Data, UInt64) throws -> Void) throws -> UInt64 {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        return try scan(file, from: start, to: end, maxLineBytes: maxLineBytes, visit: visit)
    }

    static func scan(_ file: FileHandle, from start: UInt64, to end: UInt64?,
                     maxLineBytes: Int, visit: (Data, UInt64) throws -> Void) throws -> UInt64 {
        try file.seek(toOffset: start)
        var position = start
        var complete = start
        var pending = Data()
        var skipping = false
        while position < (end ?? .max) {
            try Task.checkCancellation()
            let count = Int(min(65_536, (end ?? .max) - position))
            guard let data = try file.read(upToCount: count), !data.isEmpty else {
                // The file shrank between stat and read. Do not advance stale state.
                if let end, position < end { throw CocoaError(.fileReadUnknown) }
                break
            }
            var lower = data.startIndex
            while lower < data.endIndex {
                let upper = data[lower...].firstIndex(of: 10) ?? data.endIndex
                if pending.count + (upper - lower) > maxLineBytes {
                    skipping = true
                    pending.removeAll(keepingCapacity: false)
                }
                let terminated = upper < data.endIndex
                if !skipping && (!terminated || !pending.isEmpty) {
                    pending.append(data[lower..<upper])
                }
                guard terminated else { break }
                complete = position + UInt64(upper - data.startIndex + 1)
                if !skipping {
                    if !pending.isEmpty {
                        try visit(pending, complete)
                        pending.removeAll(keepingCapacity: true)
                    } else if upper > lower {
                        try visit(data[lower..<upper], complete)
                    }
                }
                skipping = false
                lower = upper + 1
            }
            position += UInt64(data.count)
        }
        return complete
    }
}
