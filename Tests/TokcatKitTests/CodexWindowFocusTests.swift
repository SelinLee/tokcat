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

    private func focus(_ visible: [Window]?, all: [Window]?) -> CodexWindowFocus? {
        CodexWindowFocus.current(processID: 42) { options in
            XCTAssertTrue(options.contains(.excludeDesktopElements))
            return options.contains(.optionOnScreenOnly) ? visible : all
        }
    }

    private func selected(_ visible: [Window]?, all: [Window]?) -> CGWindowID? {
        focus(visible, all: all)?.singleID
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
            let id = CodexWindowFocus.current(processID: 42) { options in
                XCTAssertTrue(options.contains(.optionOnScreenOnly))
                return visible
            }
            XCTAssertNil(id)
        }
    }

    func testOtherConversationWindowBlocksEvenWhenOffscreen() {
        let main = window(10)
        XCTAssertNil(focus([main, window(11)], all: [main, window(11)]))
        XCTAssertNil(selected([main], all: [main, window(11, onscreen: false)]))
        XCTAssertNil(focus([main], all: [window(11), main]))
    }

    func testHiddenHelperAllowsFlashingOnlyForTheRoutedReadCompletion() throws {
        let main = window(10)
        let helper = window(11, width: 500, height: 500, onscreen: false)
        let all = [helper, main, window(12, height: 30, onscreen: false)]
        let window = try XCTUnwrap(focus([main], all: all))
        XCTAssertEqual(window.visibleID, 10)
        XCTAssertNil(window.singleID)
        let now = Date()
        let task = AgentSession(event: .init(sessionID: UUID().uuidString, source: .codexCLI,
                                             timestamp: now, kind: .completed, turnID: "current"))
        let receipt = try XCTUnwrap(AgentViewingTracker.Reminder(task))
        let read = CodexReadState(routeSessionID: task.sessionID, readReminders: [receipt])
        var tracker = AgentViewingTracker()
        func sample(_ seconds: Double, _ state: CodexReadState) -> AgentViewingTracker.Update {
            tracker.update(sessions: [task], bundleIdentifier: "com.openai.codex", now: now.addingTimeInterval(seconds),
                           protectConcurrent: true, codex: state, codexWindowID: window.singleID,
                           codexVisibleWindowID: window.visibleID)
        }
        XCTAssertNil(sample(0, .init(routeSessionID: task.sessionID)).nextDeadline)
        let other = CodexReadState(routeSessionID: UUID().uuidString, readReminders: [receipt])
        XCTAssertTrue(sample(1, other).flashingSince.isEmpty)
        let opened = sample(2, read)
        XCTAssertEqual(opened.flashingSince, [task.id: now.addingTimeInterval(2)])
        XCTAssertEqual(opened.nextDeadline, now.addingTimeInterval(5))
        XCTAssertTrue(sample(4.9, read).acknowledgements.isEmpty)
        XCTAssertEqual(sample(5, read).acknowledgements, [receipt])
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
        XCTAssertNil(CodexWindowFocus.current(processID: 0) { _ in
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
