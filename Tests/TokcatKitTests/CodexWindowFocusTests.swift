import CoreGraphics
import XCTest
@testable import TokcatKit

final class CodexWindowFocusTests: XCTestCase {
    private typealias Window = [String: Any]

    private func window(_ id: CGWindowID, pid: pid_t = 42, layer: Int = 0,
                        width: Double = 1200, height: Double = 800,
                        onscreen: Bool = true, alpha: Double = 1) -> Window {
        var entry: Window = [
            kCGWindowOwnerPID as String: NSNumber(value: pid),
            kCGWindowNumber as String: NSNumber(value: id),
            kCGWindowLayer as String: NSNumber(value: layer),
            kCGWindowAlpha as String: NSNumber(value: alpha),
            kCGWindowBounds as String: ["X": -1200.0, "Y": 0.0, "Width": width, "Height": height]
        ]
        // WindowServer may omit this key for windows on other Spaces.
        if onscreen { entry[kCGWindowIsOnscreen as String] = true }
        return entry
    }

    private func selected(_ visible: [Window]?, all: [Window]?) -> CGWindowID? {
        CodexWindowFocus.singleWindowID(processID: 42) { options in
            XCTAssertTrue(options.contains(.excludeDesktopElements))
            return options.contains(.optionOnScreenOnly) ? visible : all
        }
    }

    func testSingleWindowIgnoresHiddenElectronStripsAndUnrelatedOverlays() {
        let main = window(10)
        let behind = window(11, pid: 7)
        let strip = window(12, width: 1440, height: 30, onscreen: false)
        let overlay = window(13, pid: 7, layer: 3)
        let transparent = window(14, pid: 7, alpha: 0)
        XCTAssertEqual(selected([overlay, transparent, main, behind],
                                all: [behind, strip, main, transparent, overlay]), 10)
        XCTAssertEqual(selected([window(15, width: 320, height: 200)], all: [window(15)]), 15)
    }

    func testCoveredOrMissingCodexWindowDoesNotScanOtherSpaces() {
        let main = window(10)
        let other = window(11, pid: 7)
        for visible in [[other, main], [other], []] {
            let id = CodexWindowFocus.singleWindowID(processID: 42) { options in
                XCTAssertTrue(options.contains(.optionOnScreenOnly))
                return visible
            }
            XCTAssertNil(id)
        }
    }

    func testOtherConversationWindowBlocksEvenWhenOffscreen() {
        let main = window(10)
        XCTAssertNil(selected([main, window(11)], all: [main, window(11)]))
        XCTAssertNil(selected([main], all: [main, window(11, onscreen: false)]))
        XCTAssertNil(selected([main], all: [window(11), main]))
    }

    func testPopupsAndSmallWindowsCannotClaimFocus() {
        let main = window(10)
        let popup = window(11, layer: 3, width: 180, height: 100)
        let small = window(12, width: 319)
        XCTAssertNil(selected([popup, main], all: [popup, main]))
        XCTAssertNil(selected([main, popup], all: [main, popup]))
        XCTAssertNil(selected([small], all: [small]))
        XCTAssertNil(selected([main], all: [main, small]))
    }

    func testWindowMustStillBePresentOnScreenAtSecondCheck() {
        let main = window(10)
        XCTAssertNil(selected([main], all: []))
        XCTAssertNil(selected([main], all: [window(10, onscreen: false)]))
        XCTAssertNil(selected([main], all: [window(10, height: 30)]))
        XCTAssertNil(selected([main], all: [window(10, pid: 7)]))
    }

    func testMissingOrMalformedMetadataFailsClosed() {
        let main = window(10)
        XCTAssertNil(CodexWindowFocus.singleWindowID(processID: 0) { _ in
            XCTFail("Invalid process ID should not query WindowServer")
            return [main]
        })
        XCTAssertNil(selected(nil, all: [main]))
        XCTAssertNil(selected([main], all: nil))
        XCTAssertNil(selected([window(kCGNullWindowID)], all: [window(kCGNullWindowID)]))
        for key in [kCGWindowOwnerPID, kCGWindowLayer, kCGWindowNumber, kCGWindowAlpha, kCGWindowBounds] {
            var broken = main
            broken.removeValue(forKey: key as String)
            XCTAssertNil(selected([broken], all: [main]))
        }
        var broken = main
        broken[kCGWindowBounds as String] = ["Width": "invalid"]
        XCTAssertNil(selected([broken], all: [main]))
        XCTAssertNil(selected([main], all: [broken]))
    }
}
