import AppKit
import XCTest
@testable import WindowBar

final class PinnedTaskTests: XCTestCase {
    private let a = URL(fileURLWithPath: "/Applications/One.app")
    private let b = URL(fileURLWithPath: "/Applications/Two.app")
    private let folder = URL(fileURLWithPath: "/Users/Shared")
    private func pin(_ url: URL) -> BarItem { BarItem(id: .pin(url), title: url.lastPathComponent) }
    private func task(_ url: URL, _ key: String) -> BarItem {
        BarItem(id: .task(UUID()), title: "文稿", windowKeys: key, caption: .icon, applications: [url])
    }

    func testOneButtonKeepsWindowStateAndRevertsOnExit() {
        let pins = [pin(a), pin(folder)]
        let idle = BarItem.combined(pins: pins, tasks: [])
        XCTAssertEqual(idle.map(\.id), [.pin(a), .pin(folder)])
        var item = task(a, "1-1")
        item.active = true
        item.badge = "7"
        let opened = BarItem.combined(pins: pins, tasks: [item])
        XCTAssertEqual(opened.map(\.buttonID), idle.map(\.buttonID))
        XCTAssertEqual(opened.map(\.id), [item.id, .pin(folder)])
        XCTAssertEqual(opened.map(\.preferredWidth), idle.map(\.preferredWidth))
        XCTAssertTrue(opened[0].active)
        XCTAssertEqual(opened[0].windowKeys, "1-1")
        XCTAssertEqual(opened[0].badge, "7")
        item.active = false
        item.minimized = true
        let hidden = BarItem.combined(pins: pins, tasks: [item])
        XCTAssertTrue(hidden[0].minimized)
        XCTAssertEqual(hidden.map(\.id), opened.map(\.id))
        let closed = BarItem.combined(pins: pins, tasks: [])
        XCTAssertEqual(closed, idle)
        XCTAssertNil(closed[0].windowKeys)
    }

    func testSeparateDocumentsKeepStableTargetsAcrossFocusAndClose() {
        var one = task(a, "1-1"), two = task(a, "1-2")
        let other = task(b, "2-1")
        one.caption = .label("设计", fixed: true)
        two.active = true
        let pins = [pin(a)]
        let start = BarItem.combined(pins: pins, tasks: [other, one, two])
        XCTAssertEqual(start.map(\.id), [one.id, other.id, two.id])
        XCTAssertEqual(start[0].preferredWidth, 196)
        one.active = true
        two.active = false
        XCTAssertEqual(BarItem.combined(pins: pins, tasks: [other, one, two]).map(\.id), start.map(\.id))
        let remaining = BarItem.combined(pins: pins, tasks: [other, two])
        XCTAssertEqual(remaining.map(\.id), [two.id, other.id])
        XCTAssertEqual(remaining[0].buttonID, .pin(a))
        XCTAssertEqual(BarItem.combined(pins: [], tasks: [other, two]), [other, two])
    }

    func testPinnedGroupAppearsOnceAndSingleWindowTakesPrecedence() {
        var group = task(a, "1-1,2-1")
        group.applications = [a, b]
        group.members = [NSImage(size: .zero), NSImage(size: .zero)]
        let one = task(a, "1-2")
        let both = [pin(a), pin(b)]
        let single = BarItem.combined(pins: both, tasks: [group])
        XCTAssertEqual(single.map(\.id), [group.id])
        XCTAssertTrue(single[0].isFolder)
        XCTAssertEqual(single[0].windowKeys, "1-1,2-1")
        let mixed = BarItem.combined(pins: both, tasks: [group, one])
        XCTAssertEqual(mixed.map(\.buttonID), [.pin(a), .pin(b)])
        XCTAssertEqual(mixed.map(\.id), [one.id, group.id])
        XCTAssertEqual(BarItem.combined(pins: [pin(a)], tasks: [group, one]).map(\.id), [one.id, group.id])
    }

    func testFallbackAndUnrelatedApplications() {
        let fallback = BarItem(id: .app(101), title: "One", active: true, applications: [a])
        let items = BarItem.combined(pins: [pin(a), pin(a), pin(b)], tasks: [fallback])
        XCTAssertEqual(items.map(\.id), [fallback.id, .pin(b)])
        XCTAssertTrue(items[0].active)
        let another = task(URL(fileURLWithPath: "/Other/One.app"), "3-1")
        XCTAssertEqual(BarItem.combined(pins: [pin(a)], tasks: [another]).map(\.id), [.pin(a), another.id])
    }

    func testPinReorderingAndGroupDwellHaveDifferentTargets() {
        let first = task(a, "1-1"), second = task(b, "2-1")
        let pair = BarItem.combined(pins: [pin(b), pin(a)], tasks: [first, second])
        XCTAssertEqual(pair[0].reorderIDs(with: pair[1])?.0, .pin(b))
        XCTAssertEqual(pair[0].reorderIDs(with: pair[1])?.1, .pin(a))
        XCTAssertTrue(pair[0].canGroup(with: pair[1]))
        XCTAssertFalse(pair[0].canGroup(with: pin(folder)))
        XCTAssertEqual(pair[0].reorderIDs(with: pin(folder))?.1, .pin(folder))
        XCTAssertNil(pair[0].reorderIDs(with: first))
    }
}
