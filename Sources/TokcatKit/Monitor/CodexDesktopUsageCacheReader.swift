import Compression
import CryptoKit
import Foundation
import zlib

/// The Codex desktop usage page caches this one first-party GET in Chromium's
/// Simple Cache. Open only its exact key. The HTTP Date is the observation time.
enum CodexDesktopUsageCacheReader {
    static let key = Data("1/0/_dk_https://chatgpt.com https://chatgpt.com https://chatgpt.com/backend-api/wham/usage".utf8)
    static let defaultFile: URL = {
        let hash = Insecure.SHA1.hash(data: key).prefix(8).reversed().map { String(format: "%02x", $0) }.joined()
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/Codex/Default/Cache/Cache_Data/\(hash)_0")
    }()

    private static let headerMagic: UInt64 = 0xfcfb6d1ba7725c30
    private static let footerMagic: UInt64 = 0xf4fa6f45970d41d8
    private static let maximumBytes = 1_048_576

    static func read(file: URL, now: Date) -> CodexUsageSnapshot? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maximumBytes + 1),
              data.count <= maximumBytes else { return nil }
        return parse(data, now: now)
    }

    static func parse(_ data: Data, now: Date) -> CodexUsageSnapshot? {
        // v5 layout: header, key, response body, stream-1 footer, response
        // metadata, optional SHA-256 of the key, stream-0 footer (24 bytes each footer).
        let bodyStart = 24 + key.count
        let end = data.count - 24
        guard end >= bodyStart + 24, data.count <= maximumBytes else { return nil }
        func integer<T: FixedWidthInteger>(_ offset: Int, _: T.Type) -> T {
            data.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: T.self)) }
        }
        guard integer(0, UInt64.self) == headerMagic, integer(8, UInt32.self) == 5,
              integer(12, UInt32.self) == key.count, data[24..<bodyStart] == key,
              integer(end, UInt64.self) == footerMagic else { return nil }
        let flags = integer(end + 8, UInt32.self)
        let metadataEnd = end - (flags & 2 == 0 ? 0 : 32)
        let metadataStart = metadataEnd - Int(integer(end + 16, UInt32.self))
        let bodyEnd = metadataStart - 24
        guard bodyEnd > bodyStart, integer(bodyEnd, UInt64.self) == footerMagic else { return nil }
        if flags & 2 != 0, !data[metadataEnd..<end].elementsEqual(SHA256.hash(data: key)) { return nil }
        let metadata = data[metadataStart..<metadataEnd]
        let body = data[bodyStart..<bodyEnd]
        func checksumMatches(_ bytes: Data.SubSequence, footer: Int) -> Bool {
            guard integer(footer + 8, UInt32.self) & 1 != 0 else { return true }
            let checksum = bytes.withUnsafeBytes { crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, UInt32(bytes.count)) }
            return checksum == integer(footer + 12, UInt32.self)
        }
        guard checksumMatches(metadata, footer: end), checksumMatches(body, footer: bodyEnd),
              let status = metadata.range(of: Data("HTTP/".utf8)),
              let terminator = metadata[status.lowerBound...].range(of: Data([0, 0])) else { return nil }
        let lines = metadata[status.lowerBound..<terminator.lowerBound].split(separator: 0)
            .map { String(decoding: $0, as: UTF8.self) }
        guard lines.first?.split(separator: " ").dropFirst().first == "200" else { return nil }
        func header(_ name: String) -> String? {
            lines.dropFirst().first { $0.lowercased().hasPrefix(name + ":") }?
                .dropFirst(name.count + 1).trimmingCharacters(in: .whitespaces)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let stamp = header("date"), let fetchedAt = formatter.date(from: stamp),
              fetchedAt <= now.addingTimeInterval(5),
              header("content-type")?.lowercased().hasPrefix("application/json") == true else { return nil }

        let json: Data
        switch header("content-encoding")?.lowercased() {
        case nil, "identity": json = Data(body)
        case "br":
            var output = [UInt8](repeating: 0, count: maximumBytes)
            let count = body.withUnsafeBytes { bytes in
                compression_decode_buffer(&output, maximumBytes,
                    bytes.bindMemory(to: UInt8.self).baseAddress!, bytes.count, nil, COMPRESSION_BROTLI)
            }
            guard count > 0, count < maximumBytes else { return nil }
            json = Data(output.prefix(count))
        default: return nil
        }
        // Decode only the ordinary account windows. The usage page also returns
        // identity, credits and model-specific buckets that tokcat does not need.
        guard let response = try? JSONDecoder().decode(Usage.self, from: json) else { return nil }
        var snapshot = CodexUsageSnapshot(planType: response.plan_type, fetchedAt: fetchedAt, source: .desktopUsagePage)
        for window in [response.rate_limit.primary_window, response.rate_limit.secondary_window].compactMap({ $0 }) {
            guard (1...31_536_000).contains(window.limit_window_seconds),
                  (0...100).contains(window.used_percent),
                  let kind = CodexUsageParser.classify(windowSeconds: window.limit_window_seconds) else { continue }
            let reset = window.reset_at ?? window.reset_after_seconds.map { fetchedAt.timeIntervalSince1970 + $0 }
            guard let reset, reset > 0, reset <= 253_402_300_799 else { continue }
            let value = CodexUsageWindow(kind: kind, usedPercent: Int(window.used_percent.rounded()),
                windowSeconds: window.limit_window_seconds, resetAfterSeconds: 0, resetAtUnixSeconds: reset)
            if kind == .weekly { snapshot.weekly = value } else { snapshot.fiveHour = value }
        }
        return snapshot.hasUsage ? snapshot : nil
    }

    private struct Usage: Decodable {
        let plan_type: String?
        let rate_limit: Limits
        struct Limits: Decodable {
            let primary_window: Window?
            let secondary_window: Window?
        }
        struct Window: Decodable {
            let used_percent: Double
            let limit_window_seconds: Int
            let reset_at: Double?
            let reset_after_seconds: Double?
        }
    }
}
