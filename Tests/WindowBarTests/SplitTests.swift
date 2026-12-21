import XCTest
@testable import WindowBar

final class SplitTests: XCTestCase {
    private let display = Display(frame: CGRect(x: 0, y: 0, width: 1921, height: 1080),
        visible: CGRect(x: 0, y: 62, width: 1921, height: 988), primaryTop: 1080, screenID: 1)
    private let left = Display(frame: CGRect(x: -1440, y: 200, width: 1440, height: 900),
        visible: CGRect(x: -1440, y: 230, width: 1440, height: 845), primaryTop: 1080, screenID: 2)

    func testMissingOriginalOnOneSideKeepsTheOtherWindowsSize() {
        let left = UUID(), right = UUID()
        let original = CGRect(x: 353, y: 277, width: 717, height: 440)
        let pair = SplitPair(screen: 1, left: left, right: right, beforeLeft: nil, beforeRight: original,
                             layout: SplitLayout(area: display.workArea))
        XCTAssertNil(pair.before(left))
        XCTAssertEqual(pair.before(right), original)
    }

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
        let drag = SnapDrag(start: CGPoint(x: 330, y: 66), frame: box)
        let pt = CGPoint(x: 1, y: 145)
        XCTAssertFalse(drag.moved(to: box, pointer: pt))
        XCTAssertFalse(drag.moved(to: box.insetBy(dx: -10, dy: 0), pointer: pt))
        XCTAssertFalse(drag.moved(to: box.offsetBy(dx: 56, dy: 0), pointer: pt))
        XCTAssertTrue(drag.moved(to: box.offsetBy(dx: -329, dy: 79), pointer: pt))
        XCTAssertEqual(drag.grab.y, 16)
        XCTAssertEqual(drag.grab.x, 1.0 / 3, accuracy: 0.00001)
    }

    func testPinnedTitleBarMayRevealTheBarWithoutAuthorizingMovement() {
        let rect = display.workArea
        let press = CGPoint(x: rect.midX, y: rect.minY + 16)
        let drag = SnapDrag(start: press, frame: rect)
        XCTAssertTrue(drag.canBePinned(to: display))
        XCTAssertFalse(drag.canBePinned(to: left))
        XCTAssertFalse(drag.moved(to: rect, pointer: CGPoint(x: press.x, y: 0)))
        XCTAssertFalse(SnapDrag(start: CGPoint(x: press.x, y: press.y + 50), frame: rect).canBePinned(to: display))
        XCTAssertFalse(SnapDrag(start: press, frame: rect.offsetBy(dx: 0, dy: 10)).canBePinned(to: display))
    }

    func testHiddenMenuBarStillAllowsTopActivation() {
        let screen = Display(frame: display.frame, visible: display.frame, primaryTop: display.primaryTop)
        var drag = SnapDrag(start: CGPoint(x: 100, y: 240), frame: display.workArea)
        XCTAssertNil(drag.update(CGPoint(x: 100, y: 22), screens: [screen]))
        let layout = drag.update(CGPoint(x: 100, y: 5), screens: [screen])
        XCTAssertEqual(layout?.display, screen)
        XCTAssertNil(layout?.selection(at: CGPoint(x: 100, y: 5)))
    }

    func testTopOnlyActivationAndExit() {
        var drag = SnapDrag(start: CGPoint(x: 300, y: 400), frame: display.workArea)
        func sample(_ x: CGFloat, _ y: CGFloat) -> SnapBarLayout? {
            drag.update(CGPoint(x: x, y: y), screens: [display, left])
        }
        XCTAssertNil(sample(1, 380))
        XCTAssertNil(sample(1920, 380))
        XCTAssertNil(sample(1130, 45))
        let bar = SnapBarLayout(on: display)
        XCTAssertEqual(sample(1700, 2), bar)
        XCTAssertEqual(sample(1400, 35), bar)
        XCTAssertEqual(sample(bar.frame.midX, bar.frame.maxY + 8), bar)
        XCTAssertNil(sample(bar.frame.midX, bar.frame.maxY + 16))
        XCTAssertNil(sample(bar.frame.midX, bar.frame.midY))
        XCTAssertEqual(sample(20, 0), bar)
        XCTAssertNil(sample(-1, 50))
        XCTAssertEqual(sample(-1, -19)?.display, left)
        XCTAssertNil(sample(110, 62))
        XCTAssertNil(sample(0, -21))
    }

    func testBarMatchesEveryPreviewOnOddAndNarrowDisplays() {
        let narrow = Display(frame: CGRect(x: 2020, y: -140, width: 521, height: 990),
                             visible: CGRect(x: 2020, y: -138, width: 521, height: 961),
                             primaryTop: 1080, screenID: 3)
        for screen in [display, left, narrow] {
            let bar = SnapBarLayout(on: screen)
            XCTAssertTrue(screen.workArea.contains(bar.frame))
            XCTAssertNil(bar.selection(at: bar.frame.origin))
            XCTAssertNil(bar.selection(at: CGPoint(x: bar.frame.midX, y: bar.frame.minY - 1)))
            for template in SnapTemplate.allCases {
                let frames = template.frames(in: screen.workArea)
                let tiles = bar.tiles.filter { $0.zone.template == template }
                XCTAssertEqual(frames.count, tiles.count)
                var total: CGFloat = 0
                for (i, frame) in frames.enumerated() {
                    XCTAssertTrue(screen.workArea.contains(frame))
                    XCTAssertEqual(frame.integral, frame)
                    XCTAssertFalse(frames.prefix(i).contains { $0.intersects(frame) && !$0.intersection(frame).isEmpty })
                    let rect = tiles[i].rect
                    XCTAssertTrue(bar.frame.contains(rect))
                    XCTAssertGreaterThan(rect.width, 16)
                    let zone = bar.selection(at: CGPoint(x: rect.midX, y: rect.midY))
                    XCTAssertEqual(zone, SnapZone(template: template, index: i))
                    XCTAssertEqual(zone?.frame(in: screen.workArea), frame)
                    total += frame.width * frame.height
                }
                XCTAssertEqual(total, screen.workArea.width * screen.workArea.height)
                if template.isPair {
                    let split = SplitLayout(area: screen.workArea, boundary: frames[0].maxX)
                    XCTAssertEqual(frames, [split[.left], split[.right]])
                }
            }
        }
    }

    func testVacanciesKeepExistingSlotsAndMoveOnlyDisplacedPeers() {
        let area = display.workArea
        let rects = SnapTemplate.quarters.frames(in: area)
        let zone = SnapZone(template: .quarters, index: 2)
        XCTAssertTrue(zone.vacancies(in: area, occupiedBy: []).isEmpty)
        let filled = zone.vacancies(in: area, occupiedBy: [rects[2], rects[1], rects[3]])
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: filled.map { ($0.peer, $0.cell) }), [0: 0, 1: 1, 2: 3])
        let full = zone.vacancies(in: area, occupiedBy: rects)
        XCTAssertEqual(full.map(\.peer), [0, 1, 3])
        XCTAssertEqual(full.map(\.cell), [0, 1, 3])
    }

    func testChangingTemplateKeepsPeersNearTheirPreviousSlots() {
        let area = left.workArea
        let old = SnapTemplate.halves.frames(in: area)
        let middle = SnapZone(template: .thirds, index: 1)
        let peers = middle.vacancies(in: area, occupiedBy: old.reversed())
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: peers.map { ($0.peer, $0.cell) }), [0: 2, 1: 0])
        for template in SnapTemplate.allCases {
            let frames = template.frames(in: area)
            for i in frames.indices {
                let slots = SnapZone(template: template, index: i).vacancies(in: area, occupiedBy: frames)
                XCTAssertEqual(Set(slots.map(\.cell)), Set(frames.indices).subtracting([i]))
                XCTAssertTrue(slots.allSatisfy { $0.peer == $0.cell })
            }
        }
    }

    func testSharedCutsCoverEntireWorkAreaEvenOnOffsetDisplays() {
        for screen in [display, left] {
            let area = screen.workArea
            for template in SnapTemplate.allCases {
                var grid = SplitGrid(template, in: area)
                let occupied = Set(grid.frames.indices)
                let limits = Dictionary(uniqueKeysWithValues: occupied.map {
                    ($0, CGSize(width: 180 + 14 * $0, height: 133 + 11 * $0))
                })
                let seams = grid.handles(occupied: occupied).keys
                for seam in seams {
                    for factor in stride(from: -0.2, through: 1.2, by: 0.07) {
                        let pointer = CGPoint(x: area.minX + area.width * factor, y: area.maxY - area.height * factor)
                        let next = grid.resized(seam, to: pointer, minimums: limits)
                        var total: CGFloat = 0
                        for (index, rect) in next.frames.enumerated() {
                            XCTAssertTrue(area.contains(rect))
                            XCTAssertGreaterThanOrEqual(rect.width, limits[index]!.width)
                            XCTAssertGreaterThanOrEqual(rect.height, limits[index]!.height)
                            XCTAssertFalse(next.frames.prefix(index).contains { !$0.intersection(rect).isEmpty })
                            if !grid.affected(by: seam).contains(index) { XCTAssertEqual(grid.frames[index], rect) }
                            total += rect.width * rect.height
                        }
                        XCTAssertEqual(total, area.width * area.height)
                        XCTAssertEqual(Set(next.handles(occupied: occupied).keys), Set(seams))
                        grid = next
                    }
                }
                let reset = grid.resized(.center, to: nil, minimums: limits)
                XCTAssertEqual(reset.frames, (template.isPair ? SnapTemplate.halves : template).frames(in: area))
            }
        }
    }

    func testRowsAndStackedColumnsResizeOnlyNeighbors() {
        let area = left.workArea
        let point = CGPoint(x: area.minX + 420, y: area.minY + 325)
        for template in [SnapTemplate.rows, .mainLeft, .mainRight] {
            let grid = SplitGrid(template, in: area)
            let next = grid.resized(.row, to: point)
            let top = template == .mainLeft ? 1 : 0
            XCTAssertEqual(next.frames[top].maxY, point.y)
            XCTAssertEqual(next.frames[top + 1].minY, point.y)
            if template != .rows {
                let main = template == .mainLeft ? 0 : 2
                XCTAssertEqual(next.frames[main], grid.frames[main])
                let adjusted = next.resized(.column, to: point)
                XCTAssertEqual(adjusted.frames[0].maxX, point.x)
                XCTAssertEqual(adjusted.frames[2].minX, point.x)
                XCTAssertEqual(adjusted.frames[top].maxY, point.y)
            }
        }
    }

    func testThreeColumnsKeepOuterNeighborAndRespectMiddleMinimum() {
        let grid = SplitGrid(.thirds, in: left.workArea)
        let limits = [1: CGSize(width: 360, height: 150)]
        let first = grid.resized(.column, to: CGPoint(x: 900, y: 100), minimums: limits)
        XCTAssertEqual(first.frames[2], grid.frames[2])
        XCTAssertEqual(first.frames[1].width, 360)
        let last = first.resized(.secondColumn, to: CGPoint(x: -9000, y: 110), minimums: limits)
        XCTAssertEqual(last.frames, first.frames)
        let reset = first.resized(.column, to: nil, minimums: limits)
        XCTAssertEqual(reset, grid)
    }

    func testQuartersShareBothCutsAndUseLargestMinimumOnEachSide() {
        let area = left.workArea
        let grid = SplitGrid(.quarters, in: area)
        let sizes = [0: CGSize(width: 320, height: 170), 1: CGSize(width: 290, height: 204),
                     2: CGSize(width: 440, height: 240), 3: CGSize(width: 576, height: 220)]
        let next = grid.resized(.center, to: CGPoint(x: area.minX, y: area.maxY), minimums: sizes)
        XCTAssertEqual(next.frames[0].width, 440)
        XCTAssertEqual(next.frames[2].width, 440)
        XCTAssertEqual(next.frames[2].height, 240)
        XCTAssertEqual(next.frames[3].height, 240)
        let corner = next.resized(.center, to: CGPoint(x: area.maxX, y: area.minY), minimums: sizes)
        XCTAssertEqual(corner.frames[0].height, 204)
        XCTAssertEqual(corner.frames[1].width, 576)
        let handles = corner.handles(occupied: [0, 1, 2, 3])
        XCTAssertEqual(handles[.center]?.midX, handles[.column]?.midX)
        XCTAssertEqual(handles[.center]?.midY, handles[.row]?.midY)
        XCTAssertEqual(corner.resized(.center, to: nil, minimums: sizes), grid)
    }

    func testOnlyExposeEdgesBorderedByRealWindows() {
        let grid = SplitGrid(.quarters, in: display.workArea)
        XCTAssertTrue(grid.handles(occupied: [0, 3]).isEmpty)
        XCTAssertTrue(grid.handles(occupied: [1, 2]).isEmpty)
        let partial = grid.handles(occupied: [0, 1, 3])
        XCTAssertEqual(Set(partial.keys), [.column, .row])
        XCTAssertLessThan(partial[.column]!.maxY, grid.frames[3].minY)
        XCTAssertGreaterThan(partial[.row]!.minX, grid.frames[0].maxX)
        let three = SplitGrid(.thirds, in: display.workArea)
        XCTAssertEqual(Set(three.handles(occupied: [1, 2]).keys), [.secondColumn])
        XCTAssertTrue(three.handles(occupied: [0, 2]).isEmpty)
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

    func testSurfaceLayerExcludesDockAndMenuBarChrome() {
        let range = 0...WindowServer.maxSurfaceLayer
        XCTAssertTrue(range.contains(Int(CGWindowLevelForKey(.normalWindow))))
        XCTAssertTrue(range.contains(Int(CGWindowLevelForKey(.floatingWindow))))
        XCTAssertTrue(range.contains(Int(CGWindowLevelForKey(.modalPanelWindow))))
        XCTAssertTrue(range.contains(Int(CGWindowLevelForKey(.utilityWindow))))
        XCTAssertFalse(range.contains(Int(CGWindowLevelForKey(.dockWindow))))
        XCTAssertFalse(range.contains(Int(CGWindowLevelForKey(.mainMenuWindow))))
        XCTAssertFalse(range.contains(Int(CGWindowLevelForKey(.statusWindow))))
    }
}
