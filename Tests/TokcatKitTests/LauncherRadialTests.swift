import XCTest
@testable import TokcatKit

final class LauncherRadialTests: XCTestCase {
    func testHighestWeightCompletesTheInputCircle() {
        let layout = LauncherRadialLayout(weights: [1, 4, 2, 0.25])
        XCTAssertEqual(layout.slots.map(\.index), [1, 2, 0, 3])
        let first = layout.slots[0]
        XCTAssertEqual(first.ring, 0)
        XCTAssertEqual(first.startAngle, 0)
        XCTAssertEqual(first.endAngle, .pi)
        XCTAssertEqual(first.radius, LauncherRadialLayout.inputRadius)
        XCTAssertEqual(layout.topExtent, layout.bottomExtent)
        XCTAssertEqual(layout.size.width, layout.size.height)
        XCTAssertEqual(LauncherRadialLayout(count: 1).diameter, LauncherRadialLayout(count: 0).diameter)
    }

    func testAdditionalChoicesFormBalancedFullCircleRings() {
        let layout = LauncherRadialLayout(count: 9)
        XCTAssertEqual(layout.slots.map(\.ring), [0, 1, 1, 1, 2, 2, 2, 2, 2])
        XCTAssertEqual(layout.ringCount, 3)
        XCTAssertTrue(layout.slots[1].isUpperHalf)
        XCTAssertFalse(layout.slots[4].isUpperHalf)
        for ring in 1..<layout.ringCount {
            let row = layout.slots.filter { $0.ring == ring }
            XCTAssertEqual(row.reduce(0) { $0 + cos($1.angle) }, 0, accuracy: 0.001)
            XCTAssertEqual(row.reduce(0) { $0 + sin($1.angle) }, 0, accuracy: 0.001)
            XCTAssertEqual(layout.occupiedAngles(in: ring)?.upperBound, .pi * 2)
        }
        let pair = LauncherRadialLayout(count: 3).slots.filter { $0.ring == 1 }
        XCTAssertEqual(abs(pair[0].angle - pair[1].angle), .pi, accuracy: 0.001)
    }

    func testWeightedArcsShrinkOutwardWithoutOverlapping() {
        let layout = LauncherRadialLayout(weights: [4, 3, 2, 1.8, 1.5, 1, 0.8, 0.5, 0.25])
        for (first, next) in zip(layout.slots, layout.slots.dropFirst()) {
            XCTAssertGreaterThanOrEqual(first.span + 0.001, next.span)
            XCTAssertLessThanOrEqual(first.radius, next.radius)
        }
        XCTAssertLessThan(layout.slots.last!.span, layout.slots[1].span)
        for slot in layout.slots {
            XCTAssertEqual(layout.hitTest(slot.center), slot.index)
            XCTAssertEqual(layout.hitTest(slot.center, aiming: true), slot.index)
        }
    }

    func testHitTestingReachesUpperOuterChoicesAndRespectsInputAndGaps() {
        let layout = LauncherRadialLayout(count: 9)
        for slot in layout.slots { XCTAssertEqual(layout.hitTest(slot.center), slot.index) }
        XCTAssertNil(layout.hitTest(.zero))
        XCTAssertNil(layout.hitTest(LauncherRadialLayout.inputCenter, aiming: true))
        let outer = LauncherRadialLayout.resultRadius + LauncherRadialLayout.ringSpacing
        XCTAssertEqual(layout.hitTest(CGPoint(x: 0, y: -outer)), 1)
        XCTAssertNil(layout.hitTest(CGPoint(x: 0, y: outer)))
        let gap = LauncherRadialLayout.resultRadius + LauncherRadialLayout.ringSpacing / 2
        XCTAssertNil(layout.hitTest(CGPoint(x: 0, y: gap)))
        XCTAssertNil(layout.hitTest(CGPoint(x: 900, y: 900)))
        XCTAssertNil(LauncherRadialLayout(count: 0).hitTest(CGPoint(x: 0, y: 76), aiming: true))
    }

    func testDirectionalNavigationFollowsVisiblePositionsAcrossRings() {
        let layout = LauncherRadialLayout(count: 9)
        XCTAssertEqual(layout.neighbor(of: 0, direction: .down), 3, "The lower outer pair is the next visible row, starting at its left arc")
        XCTAssertEqual(layout.neighbor(of: 4, direction: .up), 0)
        let input = LauncherRadialLayout.inputIndex
        XCTAssertEqual(layout.neighbor(of: 0, direction: .up), input)
        XCTAssertEqual(layout.neighbor(of: 1, direction: .down), input)
        XCTAssertEqual(layout.neighbor(of: input, direction: .up), 1)
        XCTAssertEqual(layout.neighbor(of: input, direction: .down), 0)
        XCTAssertEqual(LauncherRadialLayout(count: 0).neighbor(of: input, direction: .down), input)
        let sides = [0: CGPoint(x: -90, y: -74), 1: CGPoint(x: 90, y: -74)]
        XCTAssertEqual(LauncherRadialLayout(count: 2).neighbor(of: 0, direction: .right, positions: sides), input)
        XCTAssertEqual(LauncherRadialLayout(count: 2).neighbor(of: 1, direction: .left, positions: sides), input)
        XCTAssertEqual(layout.neighbor(of: 0, direction: .right), 2)
        XCTAssertEqual(layout.neighbor(of: 0, direction: .left), 3)
        XCTAssertEqual(layout.neighbor(of: 2, direction: .right), 8)
        XCTAssertEqual(layout.neighbor(of: 8, direction: .left), 2)
        XCTAssertEqual(layout.neighbor(of: 4, direction: .down), 4, "Bottom edge must not wrap upward")
        XCTAssertEqual(layout.neighbor(of: 8, direction: .right), 8)
        XCTAssertEqual(layout.neighbor(of: 999, direction: .down), 0)
        XCTAssertNil(LauncherRadialLayout(count: 0).neighbor(of: 0, direction: .down))
        XCTAssertEqual(LauncherRadialLayout(count: 1).neighbor(of: 0, direction: .down), 0)
    }

    func testEveryArrowFollowsItsScreenDirectionOrScansTheLowerRow() throws {
        for count in 2...18 {
            let layout = LauncherRadialLayout(count: count)
            for slot in layout.slots {
                for direction in [LauncherRadialLayout.Direction.up, .down, .left, .right] {
                    let target = layout.neighbor(of: slot.index, direction: direction)
                    if target == LauncherRadialLayout.inputIndex {
                        let input = LauncherRadialLayout.inputCenter
                        switch direction {
                        case .up: XCTAssertLessThan(input.y, slot.center.y)
                        case .down: XCTAssertGreaterThan(input.y, slot.center.y)
                        case .left: XCTAssertLessThan(input.x, slot.center.x)
                        case .right: XCTAssertGreaterThan(input.x, slot.center.x)
                        }
                        continue
                    }
                    let next = try XCTUnwrap(layout.slots.first { $0.index == target })
                    if next.index == slot.index { continue }
                    switch direction {
                    case .up: XCTAssertLessThan(next.center.y, slot.center.y - 0.5)
                    case .down:
                        let lowerPair = slot.ring == 0 && next.ring == 1 && next.center.y > 0
                        let rowScan = slot.ring == next.ring && abs(next.center.y - slot.center.y) < LauncherRadialLayout.resultThickness / 4 && next.center.x > slot.center.x
                        XCTAssertTrue(next.center.y > slot.center.y + 0.5 || lowerPair || rowScan)
                    case .left: XCTAssertLessThan(next.center.x, slot.center.x - 0.5)
                    case .right: XCTAssertGreaterThan(next.center.x, slot.center.x + 0.5)
                    }
                }
            }
        }
    }

    func testDownScansTheLowerPairLeftThenRightWhenThereIsNoDeeperRow() {
        let layout = LauncherRadialLayout(count: 4)
        XCTAssertLessThan(layout.slots[3].center.x, layout.slots[2].center.x)
        XCTAssertEqual(layout.neighbor(of: 0, direction: .down), 3)
        XCTAssertEqual(layout.neighbor(of: 3, direction: .down), 2)
        XCTAssertEqual(layout.neighbor(of: 2, direction: .down), 2)
        XCTAssertEqual(layout.neighbor(of: 0, direction: .down, positions: [
            0: CGPoint(x: 0, y: -40), 1: CGPoint(x: 0, y: -160),
            2: CGPoint(x: 90, y: 80), 3: CGPoint(x: -90, y: 80)
        ]), 3, "Equal candidates below must choose the left one rather than the earlier result index")
    }

    func testDownPrefersADeeperLayerBeforeTheRightSibling() {
        for count in [5, 9] {
            let layout = LauncherRadialLayout(count: count)
            XCTAssertEqual(layout.neighbor(of: 0, direction: .down), 3)
            XCTAssertEqual(layout.neighbor(of: 3, direction: .down), 4)
            XCTAssertGreaterThan(layout.slots[4].ring, layout.slots[3].ring)
        }
    }

    func testNavigationUsesPresentationPositionsDuringAReflow() {
        let layout = LauncherRadialLayout(count: 3)
        let positions = [0: CGPoint(x: 0, y: 76), 1: CGPoint(x: 0, y: 170), 2: CGPoint(x: 0, y: -45)]
        XCTAssertEqual(layout.neighbor(of: 0, direction: .down, positions: positions), 1)
        XCTAssertEqual(layout.neighbor(of: 0, direction: .up, positions: positions), 2)
    }

    func testCommandTapDeadzoneAndInputNeverCommitButUpperArcsCan() {
        let layout = LauncherRadialLayout(count: 7)
        var aim = LauncherRadialAim()
        aim.begin()
        XCTAssertNil(aim.end(in: layout))
        aim.begin(); aim.move(dx: 4, dy: 8, limit: 250)
        XCTAssertNil(aim.end(in: layout))
        aim.begin(); aim.move(dx: 0, dy: 76, limit: 400)
        XCTAssertEqual(aim.end(in: layout), 0)
        XCTAssertNil(aim.end(in: layout), "A release cannot commit twice")
        aim.begin(); aim.move(dx: 0, dy: -132, limit: 400)
        XCTAssertEqual(aim.target(in: layout), 1)
        aim.cancel()
        XCTAssertNil(aim.end(in: layout))
        aim.begin(); aim.move(dx: 0, dy: -74, limit: 400)
        XCTAssertNil(aim.end(in: layout))
        aim.begin(); aim.move(dx: 800, dy: 600, limit: 400)
        XCTAssertEqual(hypot(aim.vector.x, aim.vector.y), 400, accuracy: 0.01)
    }

    func testAbsoluteAimTracksHotspotAcrossRingsAndOutsideTheWheel() {
        let frame = CGRect(x: -800, y: 84, width: 280, height: 280)
        let layout = LauncherRadialLayout(count: 7)
        var aim = LauncherRadialAim()
        aim.begin()
        for scale: CGFloat in [1, 0.625] {
            for offset in [CGPoint(x: 0, y: 39), CGPoint(x: 20.5, y: -136.25),
                           CGPoint(x: 515, y: -350), CGPoint(x: 0, y: 76), .zero] {
                let pointer = CGPoint(x: frame.midX + offset.x * scale, y: frame.midY - offset.y * scale)
                aim.point(at: LauncherRadialAim.vector(to: pointer, in: frame, scale: scale))
                XCTAssertEqual(aim.vector, offset)
                XCTAssertEqual(aim.target(in: layout), layout.hitTest(offset, aiming: true))
            }
        }
        XCTAssertNil(aim.end(in: layout))
    }

    func testCommandTapWhenClampedOverAResultDoesNotExecute() {
        let layout = LauncherRadialLayout(count: 4)
        var aim = LauncherRadialAim()
        aim.begin(at: layout.slots[0].center)
        aim.point(at: CGPoint(x: 1, y: 77))
        XCTAssertNil(aim.target(in: layout))
        XCTAssertNil(aim.end(in: layout))
        aim.begin(at: layout.slots[0].center)
        aim.point(at: layout.slots[1].center)
        XCTAssertEqual(aim.end(in: layout), 1)
        XCTAssertNil(aim.end(in: layout))
    }

    func testInvalidWeightsStillProduceFiniteReadableArcs() {
        let layout = LauncherRadialLayout(weights: [.nan, .infinity, -5, 0, 1e12, 0.001])
        for slot in layout.slots {
            XCTAssertTrue(slot.startAngle.isFinite && slot.endAngle.isFinite)
            XCTAssertGreaterThanOrEqual(slot.span, 0.419)
            XCTAssertEqual(layout.hitTest(slot.center), slot.index)
        }
        XCTAssertTrue(LauncherRadialLayout(weights: []).slots.isEmpty)
    }

    func testRadialSkinPersistsWithoutChangingExistingSkins() throws {
        let settings = AppSettings(applicationLauncherSkin: .radial)
        let loaded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(loaded.applicationLauncherSkin, .radial)
        XCTAssertTrue(loaded.applicationLauncherSkin.usesCyberAppearance)
        XCTAssertFalse(LauncherSkin.classic.usesCyberAppearance)
        XCTAssertEqual(LauncherSkin.cyber.displayName, "赛博悬浮")
    }
}
