import XCTest
@testable import WindowBar

final class WindowOrderTests: XCTestCase {
    func testReorderingSurvivesFocusAndEnumeration() {
        var order = WindowOrder<Int>()
        order.reconcile([1, 2, 3])
        let keys = order.slots.map(\.id)
        order.drop(keys[0], on: keys[2], action: .after)
        order.reconcile([1, 2, 4, 3, 1])
        XCTAssertEqual(order.slots.map(\.members), [[2], [3], [1], [4]])
        order.drop(keys[0], on: keys[1], action: .before)
        XCTAssertEqual(order.slots.map(\.members), [[1], [2], [3], [4]])
    }

    func testMergeIntoFolderAndDissolveInPlace() {
        var order = WindowOrder<Int>()
        order.reconcile([1, 2, 3, 4, 5])
        let ids = order.slots.map(\.id)
        order.drop(ids[0], on: ids[1], action: .group)
        order.drop(ids[3], on: ids[2], action: .group)
        order.drop(ids[1], on: ids[2], action: .group)
        XCTAssertEqual(order.slots.map(\.members), [[3, 4, 2, 1], [5]])
        order.drop(ids[2], on: ids[2], action: .group)
        order.drop(ids[2], on: ids[0], action: .after)
        order.dissolve(ids[2])
        XCTAssertEqual(order.slots.map(\.members), [[3], [4], [2], [1], [5]])
    }

    func testClosingMembersKeepsOnlyLiveWindows() {
        var order = WindowOrder<String>()
        order.reconcile(["a","b","c"])
        let ids = order.slots.map(\.id)
        order.drop(ids[2], on: ids[1], action: .group)
        order.reconcile(["c","a","new"])
        XCTAssertEqual(order.slots.map(\.members), [["a"],["c"],["new"]])
        XCTAssertEqual(order.slot(ids[1])?.isGroup, false)
        order.reconcile([])
        XCTAssertEqual(order.slots, [])
    }

    func testLiveHandoffWaitsForAllWindowsAndIgnoresAmbiguousKeys() {
        var order = WindowOrder<Int>()
        order.reconcile([1, 2])
        let saved = [["c", "b"], ["a"]]
        XCTAssertFalse(order.resume(saved, tokens: [1: "a", 2: "b"], allowMissing: false))
        XCTAssertEqual(order.slots.map(\.members), [[1], [2]])
        order.reconcile([1, 2, 3, 4])
        XCTAssertTrue(order.resume(saved, tokens: [1: "a", 2: "b", 3: "c", 4: "d"], allowMissing: false))
        XCTAssertEqual(order.slots.map(\.members), [[3, 2], [1], [4]])
        XCTAssertTrue(order.resume([["a", "c", "missing"], ["a", "b"]],
            tokens: [1: "a", 2: "b", 3: "c", 4: "c"], allowMissing: true))
        XCTAssertEqual(order.slots.map(\.members), [[1], [2], [3], [4]])
    }

    func testHoverRequiresContinuousTimeOnSameIcon() {
        var dwell = HoverDrop<Int>()
        dwell.update(1, at: 1)
        XCTAssertFalse(dwell.ready(at: 1.46))
        dwell.update(2, at: 1.47)
        XCTAssertFalse(dwell.ready(at: 1.5))
        dwell.update(2, at: 1.9)
        XCTAssertTrue(dwell.ready(at: 1.97))
        dwell.update(nil, at: 2)
        XCTAssertFalse(dwell.ready(at: 20))
    }

    func testLauncherSearchLocalAndEnglishNames() {
        let entry = Launcher.Entry(url: URL(fileURLWithPath: "/Applications/Notes.app"), name: "备忘录", running: true)
        XCTAssertTrue(entry.matches("NOTe"))
        XCTAssertTrue(entry.matches("备忘"))
        XCTAssertFalse(entry.matches("Safari"))
    }
}
