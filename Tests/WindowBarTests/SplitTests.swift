import XCTest
@testable import WindowBar

final class SplitTests: XCTestCase {
    private let display = Display(frame: CGRect(x: 0, y: 0, width: 1921, height: 1080),
        visible: CGRect(x: 0, y: 62, width: 1921, height: 988), primaryTop: 1080, screenID: 1)
    private let left = Display(frame: CGRect(x: -1440, y: 200, width: 1440, height: 900),
        visible: CGRect(x: -1440, y: 230, width: 1440, height: 845), primaryTop: 1080, screenID: 2)

    func testTwoHalvesAlwaysFillUsableArea() {
        for screen in [display, left] {
            let area = screen.workArea
            let half = SplitLayout(area: area)
            XCTAssertEqual(half[.left], screen.target(.left, current: .zero))
            XCTAssertEqual(half[.right], screen.target(.right, current: .zero))
            for x in stride(from: area.minX - 70, through: area.maxX + 70, by: 9.5) {
                let s = SplitLayout(area: area, boundary: x, leftMin: 341, rightMin: 409)
                XCTAssertEqual(s[.left].union(s[.right]), area)
                XCTAssertEqual(s[.left].maxX, s[.right].minX)
                XCTAssertGreaterThanOrEqual(s[.left].width, 341)
                XCTAssertGreaterThanOrEqual(s[.right].width, 409)
            }
        }
    }

    func testOnlyRealMovementQualifies() {
        let box = CGRect(x: 130, y: 50, width: 600, height: 300)
        let drag = EdgeDrag(start: CGPoint(x: 330, y: 66), frame: box)
        let pt = CGPoint(x: 1, y: 145)
        XCTAssertFalse(drag.moved(to: box, pointer: pt))
        XCTAssertFalse(drag.moved(to: box.insetBy(dx: -10, dy: 0), pointer: pt))
        XCTAssertFalse(drag.moved(to: box.offsetBy(dx: 56, dy: 0), pointer: pt))
        XCTAssertTrue(drag.moved(to: box.offsetBy(dx: -329, dy: 79), pointer: pt))
        XCTAssertEqual(drag.grab.y, 16)
        XCTAssertEqual(drag.grab.x, 1.0 / 3, accuracy: 0.00001)
    }

    func testCornerAndSeamHysteresis() {
        var g = EdgeDrag(start: .zero, frame: display.frame)
        func edge(_ x: CGFloat, _ y: CGFloat, _ time: Double) -> EdgeDrag.Edge? {
            g.update(CGPoint(x: x, y: y), screens: [display,left], now: time)
        }
        XCTAssertNil(edge(1, 33, 0))
        XCTAssertNil(edge(1, 1050, 0))
        XCTAssertNil(edge(1, 350, 1))
        XCTAssertNil(edge(-2, 350, 1.2))
        XCTAssertNil(edge(-2, 350, 1.3))
        XCTAssertEqual(edge(-2, 350, 1.5), EdgeDrag.Edge(screen: 2, side: .right))
        XCTAssertNil(edge(-40, 350, 1.6))
        XCTAssertNil(edge(-1, 350, 2))
        XCTAssertEqual(edge(-1439, 350, 2.1), EdgeDrag.Edge(screen: 2, side: .left))
        XCTAssertEqual(edge(1920, 350, 3), EdgeDrag.Edge(screen: 1, side: .right))
    }

    func testPreviewSurvivesInwardMotionOnReleaseButCanStillCancel() {
        for side in [SplitSide.left, .right] {
            let box = display.workArea
            var drag = EdgeDrag(start: CGPoint(x: 500, y: 46), frame: box)
            func edge(_ distance: CGFloat, y: CGFloat = 46) -> EdgeDrag.Edge? {
                let x = side == .left ? box.minX + distance : box.maxX - distance
                return drag.update(CGPoint(x: x, y: y), screens: [display], now: 1)
            }
            XCTAssertNil(edge(14))
            XCTAssertEqual(edge(1)?.side, side)
            XCTAssertEqual(edge(14)?.side, side)
            XCTAssertEqual(edge(30)?.side, side)
            XCTAssertNil(edge(45))
            XCTAssertNil(edge(14))
            XCTAssertEqual(edge(1)?.side, side)
            XCTAssertNil(edge(1, y: 5))
        }
    }

    func testPassingBetweenScreensDoesNotArmWiderReleaseZone() {
        var drag = EdgeDrag(start: CGPoint(x: 500, y: 46), frame: display.workArea)
        func update(_ x: CGFloat, _ time: Double) -> EdgeDrag.Edge? {
            drag.update(CGPoint(x: x, y: 185), screens: [display, left], now: time)
        }
        XCTAssertNil(update(1, 0))
        XCTAssertNil(update(15, 0.08))
        XCTAssertNil(update(1, 0.28))
        XCTAssertEqual(update(1, 0.58)?.side, .left)
        XCTAssertEqual(update(14, 0.60)?.side, .left)
        XCTAssertNil(update(-14, 0.61))
    }

    func testNativeHalfAcceptsMarginAndRejectsQuarter() {
        let right = SplitLayout(area: display.flipped(display.visible))[.right]
        XCTAssertTrue(EdgeDrag.nativeHalf(right.insetBy(dx: 9, dy: 11), on: display, side: .right))
        XCTAssertFalse(EdgeDrag.nativeHalf(right, on: display, side: .left))
        XCTAssertFalse(EdgeDrag.nativeHalf(right.insetBy(dx: 0, dy: 200), on: display, side: .right))
    }

    func testDetachedSizeAndPointerAnchor() {
        let size = CGSize(width: 600, height: 400)
        let grab = CGPoint(x: 0.75, y: 12)
        let frame = SplitLayout.detached(size, at: CGPoint(x: 700, y: 180), grab: grab, in: display.workArea)
        XCTAssertEqual(frame, CGRect(x: 250, y: 168, width: 600, height: 400))
        let clamped = SplitLayout.detached(size, at: CGPoint(x: -5, y: 900), grab: grab, in: left.workArea)
        XCTAssertEqual(clamped.maxX, left.workArea.maxX)
        XCTAssertEqual(clamped.maxY, left.workArea.maxY)
    }

    func testExtractKeepsGroupIdentityAndSplitOrderIndependent() {
        var order = WindowOrder<UUID>()
        let a = UUID(), b = UUID(), c = UUID()
        order.reconcile([a,b,c])
        let id = order.containing(a)!.id
        order.drop(order.containing(b)!.id, on: id, action: .group)
        order.drop(order.containing(c)!.id, on: id, action: .group)
        let pair = SplitPair(screen: 1, left: b, right: a, beforeLeft: .zero, beforeRight: .zero,
                             layout: SplitLayout(area: display.workArea, boundary: 1100))
        order.extract(b, from: id)
        XCTAssertEqual(order.slot(id)?.members, [a,c])
        XCTAssertEqual(order.slots.map(\.members), [[a,c],[b]])
        order.extract(b, from: id)
        order.extract(a, from: id)
        XCTAssertEqual(order.slots.map(\.members), [[c],[a],[b]])
        XCTAssertFalse(order.slot(id)!.isGroup)
        XCTAssertEqual(pair.members, [b,a])
        XCTAssertEqual(pair.layout.boundary, 1100)
    }
}
