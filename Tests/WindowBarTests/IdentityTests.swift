import XCTest
import AppKit
@testable import WindowBar

final class IdentityTests: XCTestCase {
    private let bounds = CGRect(x: 20, y: 40, width: 600, height: 420)
    private let one = AXUIElementCreateApplication(91011)
    private let two = AXUIElementCreateApplication(91012)
    private let three = AXUIElementCreateApplication(91013)

    private func window(_ element: AXUIElement, _ number: CGWindowID, minimized: Bool = false) -> TrackedWindow {
        TrackedWindow(element: element, pid: 91010, title: "相同标题", frame: bounds,
                      minimized: minimized, fullScreen: false, number: number)
    }

    private var ledger = WindowIdentity()
    private func update(_ windows: [TrackedWindow], at time: Double = 0,
                        gone: Set<AXUIElement> = [], offScreen: [CGWindowID] = [],
                        fullScreenSpaces: [CGWindowID: UInt64] = [:],
                        displayUUIDs: [CGWindowID: String] = [:],
                        hidden: Bool = false) -> [TrackedWindow] {
        var list = [CGWindowID: WindowServer.Window]()
        for window in windows { list[window.number!] = .init(frame: bounds, onScreen: !window.minimized) }
        for number in offScreen { list[number] = .init(frame: bounds, onScreen: false) }
        return ledger.update(WindowSnapshot(windows: windows, focused: windows.first?.element), hidden: hidden,
                             destroyed: gone, server: list, fullScreenSpaces: fullScreenSpaces,
                             displayUUIDs: displayUUIDs, now: time).windows
    }

    func testMissingSnapshotPreservesGroupAndReturnsToSameSlot() {
        let start = update([window(one, 51), window(two, 52)])
        var order = WindowOrder<UUID>()
        order.reconcile(start.map(\.id))
        order.drop(order.slots[1].id, on: order.slots[0].id, action: .group)
        let folder = order.slots[0]
        let gap = update([window(two, 52)], at: 1)
        XCTAssertEqual(gap.count, 2)
        XCTAssertFalse(gap[1].available)
        order.reconcile(gap.map(\.id))
        let back = update([window(two, 52), window(three, 51)], at: 1.25)
        XCTAssertEqual(back[1].element, three)
        XCTAssertTrue(back[1].available)
        order.reconcile(back.map(\.id))
        XCTAssertEqual(order.slots, [folder])
    }

    func testConfirmedExitRemovesWindowAndNeverTransfersByTitle() {
        let start = update([window(one, 51)])
        let next = update([window(two, 52)], at: 1, gone: [one])
        XCTAssertEqual(next.count, 1)
        XCTAssertNotEqual(start[0].id, next[0].id)
        XCTAssertEqual(update([], at: 2).count, 1)
        XCTAssertTrue(update([], at: 3).isEmpty)
    }

    func testNativeTabsSwapOnlyWithUniqueEvidence() {
        let start = update([window(one, 51)])
        let tab = update([window(two, 52)], at: 1, offScreen: [51])
        XCTAssertEqual(start.map(\.id), tab.map(\.id))
        let back = update([window(one, 51)], at: 2, offScreen: [52])
        XCTAssertEqual(start.map(\.id), back.map(\.id))
        let split = update([window(one, 51), window(two, 52)], at: 3)
        XCTAssertEqual(Set(split.map(\.id)).count, 2)
        let ambiguous = update([window(three, 53)], at: 4, offScreen: [51, 52])
        XCTAssertEqual(ambiguous.count, 3)
        XCTAssertFalse(split.map(\.id).contains(ambiguous[0].id))
    }

    func testMinimizedPositionAndIdentitySurviveRepeatedAbsence() {
        let start = update([window(one, 51)])
        var displaced = window(one, 51, minimized: true)
        displaced.frame = CGRect(x: 8000, y: 20, width: 1, height: 1)
        XCTAssertEqual(update([displaced])[0].frame, bounds)
        _ = update([], at: 1, offScreen: [51])
        let held = update([], at: 20, offScreen: [51])
        XCTAssertEqual(held.first?.id, start[0].id)
        XCTAssertEqual(held.first?.frame, bounds)
        XCTAssertTrue(update([], at: 22).isEmpty)
    }

    func testNativeFullScreenWindowSurvivesOffSpaceAbsenceAndStaysClickable() {
        let start = update([window(one, 51)])
        _ = update([], at: 1, offScreen: [51], fullScreenSpaces: [51: 42], displayUUIDs: [51: "DISP-2"])
        let held = update([], at: 25, offScreen: [51], fullScreenSpaces: [51: 42], displayUUIDs: [51: "DISP-2"])
        XCTAssertEqual(held.count, 1)
        XCTAssertEqual(held[0].id, start[0].id)
        XCTAssertTrue(held[0].fullScreen)
        XCTAssertTrue(held[0].available)
        XCTAssertEqual(held[0].fullScreenSpaceID, 42)
        XCTAssertEqual(held[0].displayUUID, "DISP-2")
        // Once closed (disappears from WindowServer too), it is removed promptly.
        XCTAssertTrue(update([], at: 27).isEmpty)
    }

    func testFullScreenNativeTabsReuseSameSlotAndDoNotSpawnDuplicateWindows() {
        var tab1 = window(one, 51)
        tab1.fullScreen = true
        tab1.fullScreenSpaceID = 77
        let start = update([tab1])
        XCTAssertEqual(start.count, 1)

        var tab2 = window(two, 52)
        tab2.fullScreen = true
        tab2.fullScreenSpaceID = 77
        let switched = update([tab2], at: 2, offScreen: [51], fullScreenSpaces: [51: 77, 52: 77])
        XCTAssertEqual(switched.count, 1)
        XCTAssertEqual(switched[0].id, start[0].id)
        XCTAssertEqual(switched[0].number, 52)

        // Stacked duplicate elements in the same full-screen Space & overlapping frame collapse to 1.
        let deduped = AX.deduplicateFullScreenTabs([tab1, tab2], focused: two)
        XCTAssertEqual(deduped.count, 1)
        XCTAssertEqual(deduped[0].element, two)
    }

    func testDeduplicateAndHandleReordering() {
        let a = window(one, 51), b = window(two, 52)
        let first = update([a, a, b])
        XCTAssertEqual(first.count, 2)
        let next = update([window(two, 52), window(one, 51)])
        XCTAssertEqual(first.map(\.id), next.reversed().map(\.id))
    }

    func testResidentAppSurvivesDestroyAndReopensInSameFolder() throws {
        ledger = WindowIdentity(reopenPID: 91010)
        let original = try XCTUnwrap(update([window(one, 51)]).first)
        var order = WindowOrder<UUID>()
        let peer = UUID()
        order.reconcile([peer, original.id])
        order.drop(order.slots[1].id, on: order.slots[0].id, action: .group)
        let folder = order.slots
        for t in [0.1, 1.2, 6, 300] {
            let gap = update([], at: t, gone: [one], hidden: true)
            XCTAssertEqual(gap.map(\.id), [original.id])
            let entry = try XCTUnwrap(gap.first)
            XCTAssertTrue(entry.reopenApplication && !entry.available && entry.minimized)
            XCTAssertEqual(entry.frame, bounds)
            XCTAssertNil(entry.number)
            XCTAssertTrue(ledger.handles.isEmpty && !ledger.needsConfirmation)
            order.reconcile([peer, entry.id])
            XCTAssertEqual(order.slots, folder)
        }
        let back = update([window(two, 90)], at: 301)
        XCTAssertEqual(back.map(\.id), [original.id])
        XCTAssertEqual(back.first?.element, two)
        XCTAssertFalse(back[0].reopenApplication)
        XCTAssertTrue(back[0].available)
        order.reconcile([peer, back[0].id])
        XCTAssertEqual(order.slots, folder)
    }

    func testResidentAppCanReopenWhileMissingWindowStillHasServerNumber() throws {
        for hidden in [true, false] {
            ledger = WindowIdentity(reopenPID: 91010)
            let original = try XCTUnwrap(update([window(one, 51, minimized: !hidden)]).first)
            for time in [1.0, 8, 300] {
                let gap = update([], at: time, offScreen: [51], hidden: hidden)
                XCTAssertEqual(gap.map(\.id), [original.id])
                let entry = try XCTUnwrap(gap.first)
                XCTAssertTrue(entry.reopenApplication && !entry.available)
                XCTAssertEqual(entry.frame, original.frame)
                XCTAssertNil(entry.number)
                XCTAssertTrue(ledger.handles.isEmpty && !ledger.needsConfirmation)
            }
            let back = update([window(two, 66)], at: 301)
            XCTAssertEqual(back.map(\.id), [original.id])
            XCTAssertTrue(back[0].available && !back[0].reopenApplication)
            XCTAssertEqual(back[0].element, two)
        }
    }

    func testOnlyOneResidentEntryAndNoDuplicateAlongsideRealWindows() {
        ledger = WindowIdentity(reopenPID: 91010)
        let initial = update([])
        XCTAssertEqual(initial.count, 1)
        let real = update([window(one, 11), window(two, 12)])
        XCTAssertEqual(real.count, 2)
        XCTAssertEqual(real.first?.id, initial.first?.id)
        XCTAssertFalse(real.contains(where: \.reopenApplication))
        let remaining = update([window(two, 12, minimized: true)], gone: [one])
        XCTAssertEqual(remaining.map(\.id), [real[1].id])
        XCTAssertFalse(remaining[0].reopenApplication)
        XCTAssertEqual(update([], at: 1).first?.id, remaining[0].id)
        ledger = WindowIdentity()
        XCTAssertTrue(update([]).isEmpty)
    }
}
