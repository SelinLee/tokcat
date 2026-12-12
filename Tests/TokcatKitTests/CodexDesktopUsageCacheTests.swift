import CryptoKit
import Foundation
import XCTest
import zlib
@testable import TokcatKit

final class CodexDesktopUsageCacheTests: XCTestCase {
    private let stamp = Date(timeIntervalSince1970: 1_795_265_051) // 2026-11-21 12:44:11 UTC
    private func entry() throws -> Data {
        // A synthetic Brotli response with a 23%-used ordinary weekly window
        // and a separate 80%-used code-review window.
        let body = try XCTUnwrap(Data(base64Encoded: "GwoBAICqqqrq/3Tnsx7U3dzN1fR2EVAwlYMCqKkqiIq5goGCDsDBWBCJSWKAO21Sy4QEZcrpSgo/0SRdQR4aqcQ64CfuzpEay8lF4d+bgQ5CtUpy1PmsJXb43X6ctQbCnZWCwr9+x9ftuz3sMtDWIMM3Oyx3zsug5VBIn8bwaFJzUobBWSOT8D/xIKuk9s5KWgs="))
        let metadata = Data("HTTP/1.1 200\0date:Sat, 21 Nov 2026 12:44:11 GMT\0content-type:application/json\0content-encoding:br\0\0".utf8)
        let key = CodexDesktopUsageCacheReader.key
        var output = Data()
        func append<T: FixedWidthInteger>(_ word: T) {
            withUnsafeBytes(of: word.littleEndian) { output.append(contentsOf: $0) }
        }
        func footer(_ payload: Data, last: Bool) {
            append(UInt64(0xf4fa6f45970d41d8))
            append(UInt32(last ? 3 : 1))
            let crc = payload.withUnsafeBytes { crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, UInt32(payload.count)) }
            append(UInt32(crc))
            append(UInt32(last ? payload.count : 0))
            append(UInt32(0))
        }
        append(UInt64(0xfcfb6d1ba7725c30))
        append(UInt32(5))
        append(UInt32(key.count))
        append(UInt64(0))
        output.append(key)
        output.append(body)
        footer(body, last: false)
        output.append(metadata)
        output.append(contentsOf: SHA256.hash(data: key))
        footer(metadata, last: true)
        return output
    }

    func testOfficialDesktopEntryUsesServerTimeAndOrdinaryWeeklyWindow() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("cached-response")
        try entry().write(to: file)
        let reader = CodexLocalUsageReader(directories: [], desktopUsageFile: file)
        let snapshot = await reader.read(now: stamp.addingTimeInterval(60))
        XCTAssertEqual(snapshot.weekly?.remainingPercent, 77)
        XCTAssertEqual(snapshot.fetchedAt, stamp)
        XCTAssertEqual(snapshot.source, .desktopUsagePage)
        XCTAssertNil(snapshot.fiveHour)
        let expired = await reader.read(now: Date(timeIntervalSince1970: 1_795_866_090))
        XCTAssertNil(expired.weekly)
    }

    func testMalformedBodyWrongKeyAndPartialFilesAreIgnored() throws {
        var data = try entry()
        let now = stamp.addingTimeInterval(60)
        XCTAssertNil(CodexDesktopUsageCacheReader.parse(Data(data.dropLast()), now: now))
        data[24] ^= 1
        XCTAssertNil(CodexDesktopUsageCacheReader.parse(data, now: now))
        data[24] ^= 1
        data[24 + CodexDesktopUsageCacheReader.key.count] ^= 1
        XCTAssertNil(CodexDesktopUsageCacheReader.parse(data, now: now))
    }
}
