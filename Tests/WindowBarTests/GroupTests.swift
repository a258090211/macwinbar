import AppKit
import XCTest
@testable import WindowBar

final class GroupTests: XCTestCase {
    private func order(_ count: Int = 6) -> WindowOrder<Int> {
        var model = WindowOrder<Int>()
        model.reconcile(Array(1...count))
        return model
    }

    func testThumbnailBudgetAndAspectRatio() throws {
        let wide = try XCTUnwrap(GroupThumbnails.size(for: CGRect(x: 0, y: 0, width: 3000, height: 1500)))
        let narrow = try XCTUnwrap(GroupThumbnails.size(for: CGRect(x: 0, y: 0, width: 550, height: 1100)))
        XCTAssertEqual(wide, CGSize(width: 448, height: 224))
        XCTAssertEqual(narrow, CGSize(width: 140, height: 280))
        XCTAssertNil(GroupThumbnails.size(for: .zero))
    }

    func testGroupGridFitsAndScrollsWithoutOverlappingCards() {
        for previews in [true, false] {
            for width: CGFloat in [320, 480, 818, 1920] {
                for count in 2...23 {
                    let layout = GroupGrid(count: count, available: CGSize(width: width, height: 514), previews: previews)
                    XCTAssertLessThanOrEqual(layout.width + 20, width)
                    XCTAssertLessThanOrEqual(layout.viewport + 50, 514)
                    XCTAssertEqual(layout.frame(at: count - 1).maxY, layout.height)
                    if count > 9 { XCTAssertLessThan(layout.viewport, layout.height) }
                    for i in 1..<count {
                        XCTAssertFalse(layout.frame(at: i).intersects(layout.frame(at: i-1)))
                        XCTAssertLessThanOrEqual(layout.frame(at: i).maxX, layout.width)
                    }
                }
            }
        }
    }

    func testGroupOntoSingleKeepsIdentityAndNewLocation() {
        var m = order()
        m.form([2, 1])
        let anchor = m.slots[0].id
        m.drop(anchor, on: m.slots.last!.id, action: .group)
        XCTAssertEqual(m.slots.map(\.members), [[3],[4],[5],[1,2,6]])
        XCTAssertEqual(m.slots.last!.id, anchor)
    }

    func testSplitTransferMergeUndoAndNewWindows() {
        var m = order(5)
        m.form([1,2,3,4,5])
        let a = m.slots[0].id
        m.separate([2,4], from: a, asGroup: true)
        let b = m.slots[1].id
        XCTAssertEqual(m.slots.map(\.members), [[1,3,5],[2,4]])
        m.moveMember(3, from: a, onto: b, action: .group)
        XCTAssertEqual(m.slots.map(\.members), [[1,5],[2,4,3]])
        let prior = m
        m.drop(a, on: b, action: .group)
        XCTAssertEqual(m.slot(b)?.members, [2,4,3,1,5])
        m.reconcile([1,2,3,5,6])
        m.undo(prior)
        XCTAssertEqual(m.slots.map(\.members), [[1,5],[2,3],[6]])
        XCTAssertEqual(m.slots[1].id, b)
    }

    func testMoveSelectionFromDifferentSourcesAndUndo() {
        var m = order()
        m.form([1,3,4])
        m.form([2,5])
        let initial = m
        let a = m.slots[0].id
        let b = m.slots[1].id
        m.move([6,5], to: a)
        XCTAssertEqual(m.slot(a)?.members, [1,3,4,5,6])
        XCTAssertEqual(m.slot(b)?.members, [2])
        m.undo(initial)
        XCTAssertEqual(m, initial)
        m.moveMember(5, from: b, onto: m.slots[2].id, action: .group)
        XCTAssertEqual(m.slots.map(\.members), [[1,3,4],[2],[6,5]])
    }

    func testOrderWithinGroupDragOutAndBulkExit() {
        var m = order()
        m.form([1,2,3,4,5])
        let a = m.slots[0].id, b = m.slots[1].id
        m.reorder(1, in: a, relativeTo: 3, after: true)
        m.reorder(5, in: a, relativeTo: 2, after: false)
        XCTAssertEqual(m.slot(a)?.members, [5,2,3,1,4])
        m.moveMember(3, from: a, onto: b, action: .after)
        XCTAssertEqual(m.slots.map(\.members), [[5,2,1,4],[6],[3]])
        m.separate([4,5], from: a)
        XCTAssertEqual(m.slots.map(\.members), [[2,1],[5],[4],[6],[3]])
        m.separate([1,2], from: a)
        XCTAssertEqual(m.slots.map(\.members), [[2],[1],[5],[4],[6],[3]])
    }

    func testExpiredOrInvalidEditsAreAtomic() {
        var m = order(5)
        m.form([1,2,3])
        let a = m.slots[0].id, b = m.slots[1].id, initial = m
        m.form([1,4])
        m.move([1,9], to: b)
        m.move([2,4], to: a)
        m.moveMember(1, from: b, onto: a, action: .group)
        m.moveMember(1, from: a, onto: UUID(), action: .before)
        m.moveMember(1, from: a, onto: a, action: .after)
        m.separate([2,7], from: a)
        m.separate([1,2,3], from: a, asGroup: true)
        m.separate([3], from: a, asGroup: true)
        m.reorder(1, in: a, relativeTo: 4, after: false)
        XCTAssertEqual(initial, m)
    }

    func testOrderAlwaysPartitionsLiveIDs() {
        var m = order(12)
        for i in 0..<300 {
            let a = m.slots[(i*7) % m.slots.count], b = m.slots[(i*13+1) % m.slots.count]
            switch i % 7 {
            case 0,1,2: m.drop(a.id, on: b.id, action: .group)
            case 3: m.separate(Set(a.members.prefix(2)), from: a.id, asGroup: true)
            case 4: m.extract(a.members[0], from: a.id)
            case 5: m.moveMember(a.members.last!, from: a.id, onto: b.id, action: .after)
            default: m.dissolve(b.id)
            }
            XCTAssertEqual(m.slots.flatMap(\.members).sorted(), Array(1...12))
            XCTAssertEqual(Set(m.slots.map(\.id)).count, m.slots.count)
            XCTAssertFalse(m.slots.contains { $0.members.isEmpty })
        }
    }

    func testOcclusionIgnoresOverlappingMembersAndOverlays() {
        let box = CGRect(x: 10, y: 10, width: 200, height: 120)
        let a = TrackedWindow(element: AX.app(2), pid: 2, title: "", frame: box, minimized: false, fullScreen: false, number: 2)
        let b = TrackedWindow(element: AX.app(3), pid: 3, title: "", frame: box, minimized: false, fullScreen: false, number: 3)
        let one = WindowServer.Surface(pid: 2, number: 2, frame: box, layer: 0)
        let two = WindowServer.Surface(pid: 3, number: 3, frame: box, layer: 0)
        let other = WindowServer.Surface(pid: 2, number: 8, frame: box, layer: 0)
        let overlay = WindowServer.Surface(pid: 4, number: 4, frame: box, layer: 3)
        let beside = WindowServer.Surface(pid: 5, number: 5, frame: box.offsetBy(dx: 200, dy: 0), layer: 0)
        func front(_ list: [WindowServer.Surface]) -> Bool {
            WindowServer.groupIsInFront([a, b], surfaces: list)
        }
        XCTAssertTrue(front([overlay,one,beside,two,other]))
        XCTAssertFalse(front([one,other,two]))
        XCTAssertFalse(front([one]))
        XCTAssertFalse(front([two,one,one]))
        XCTAssertFalse(front([]))
    }
}
