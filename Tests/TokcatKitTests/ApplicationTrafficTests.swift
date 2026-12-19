import XCTest
@testable import TokcatKit

final class ApplicationTrafficTests: XCTestCase {
    private let report = """
    ,bytes_in,bytes_out,
    Example.3,3000,1000,
    Example Helper.4,1000,0,
    worker.v2,local.5,0,5000,
    idle.6,0,0,
    """

    private func sample() throws -> ApplicationTraffic {
        try XCTUnwrap(ApplicationTraffic(report: report, elapsed: 2) { pid in
            switch pid {
            case 3: return "/Applications/Example.app/Contents/MacOS/Example"
            case 4: return "/Applications/Example.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper"
            default: return nil
            }
        })
    }

    func testGroupsHelpersAndUsesIntervalRates() throws {
        let frame = try sample()
        XCTAssertEqual(frame.rows.count, 2)
        XCTAssertEqual(frame.download, 2000)
        XCTAssertEqual(frame.upload, 3000)
        let app = try XCTUnwrap(frame.rows.first { $0.name == "Example" })
        XCTAssertEqual(app.processes, 2)
        XCTAssertEqual(app.bundlePath, "/Applications/Example.app")
        XCTAssertEqual(app.download, 2000)
        XCTAssertEqual(app.upload, 500)
        XCTAssertTrue(frame.rows.contains { $0.name == "worker.v2,local" })
    }

    func testSharesAndRankingFollowDirection() throws {
        let frame = try sample()
        XCTAssertEqual(frame.ranking(.combined).map(\.share), [0.5, 0.5])
        XCTAssertEqual(frame.ranking(.download).map(\.share), [1])
        let up = frame.ranking(.upload)
        XCTAssertEqual(up.first?.row.name, "worker.v2,local")
        XCTAssertEqual(up.first?.share, 5.0 / 6)
        XCTAssertEqual(up.reduce(0) { $0 + $1.share }, 1, accuracy: 0.00001)
    }

    func testEmptyMalformedAndIdleReports() throws {
        let header = ",bytes_in,bytes_out,\r\n"
        XCTAssertNil(ApplicationTraffic(report: report, elapsed: 0) { _ in nil })
        XCTAssertNil(ApplicationTraffic(report: "access denied", elapsed: 1) { _ in nil })
        XCTAssertNil(ApplicationTraffic(report: header + "bad.1,-3,400,", elapsed: 1) { _ in nil })
        for text in [header, header + "idle.42,0,0,\r\n"] {
            let frame = try XCTUnwrap(ApplicationTraffic(report: text, elapsed: 1) { _ in nil })
            XCTAssertTrue(frame.ranking(.combined).isEmpty)
        }
    }
}
