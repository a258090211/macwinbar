import AppKit
import XCTest
@testable import WindowBar

final class WindowEnhancementsTests: XCTestCase {
    func testStripLayoutReservesTrashAndShowDesktopCleanly() {
        let base = StripLayout(screenWidth: 1440, preferredWidths: [], compact: false, permission: false,
                               drawer: true, trash: false, showDesktop: false)
        let full = StripLayout(screenWidth: 1440, preferredWidths: [], compact: false, permission: false,
                               drawer: true, trash: true, showDesktop: true)
        XCTAssertEqual(base.trashWidth, 0)
        XCTAssertEqual(base.desktopWidth, 0)
        XCTAssertEqual(full.trashWidth, 40)
        XCTAssertEqual(full.desktopWidth, 26)
        XCTAssertEqual(full.width - base.width, 40 + 2 + 26 + 2)

        let compact = StripLayout(screenWidth: 1440, preferredWidths: [], compact: true, permission: false,
                                  drawer: true, trash: true, showDesktop: true)
        XCTAssertEqual(compact.trashWidth, 34)
        XCTAssertEqual(compact.desktopWidth, 22)

        let narrow = StripLayout(screenWidth: 500, preferredWidths: [], compact: false, permission: false,
                                 drawer: true, trash: true, showDesktop: true)
        XCTAssertEqual(narrow.trashWidth, 0)
        XCTAssertEqual(narrow.desktopWidth, 0)
    }

    func testSingleWindowPreviewGridSizing() {
        let grid = GroupGrid(count: 1, available: CGSize(width: 1200, height: 600), previews: true)
        XCTAssertEqual(grid.columns, 1)
        XCTAssertEqual(grid.size.width, 248)
        XCTAssertGreaterThan(grid.size.height, 150)
    }

    func testCommandTabSwitcherLayoutAndFocusHistory() {
        var history = WindowFocusHistory()
        let a = UUID()
        let b = UUID()
        let c = UUID()
        history.recordFocus(a)
        history.recordFocus(b)
        history.recordFocus(c)
        history.recordFocus(a)
        XCTAssertEqual(history.order, [a, c, b])
        XCTAssertLessThan(history.rank(of: a, fallback: 5), history.rank(of: c, fallback: 0))
        XCTAssertLessThan(history.rank(of: c, fallback: 5), history.rank(of: b, fallback: 0))
        history.prune(keeping: [a, b])
        XCTAssertEqual(history.order, [a, b])

        XCTAssertEqual(WindowSwitcherLayout.initialSelection(count: 0, reverse: false), -1)
        XCTAssertEqual(WindowSwitcherLayout.initialSelection(count: 1, reverse: false), 0)
        XCTAssertEqual(WindowSwitcherLayout.initialSelection(count: 4, reverse: false), 1)
        XCTAssertEqual(WindowSwitcherLayout.initialSelection(count: 4, reverse: true), 3)
        XCTAssertEqual(WindowSwitcherLayout.steppedIndex(current: 3, delta: 1, count: 4), 0)
        XCTAssertEqual(WindowSwitcherLayout.steppedIndex(current: 0, delta: -1, count: 4), 3)

        let layout = WindowSwitcherLayout(count: 8, available: CGSize(width: 1440, height: 900))
        XCTAssertEqual(layout.columns, 6)
        XCTAssertEqual(layout.rows, 2)
        XCTAssertEqual(layout.visibleRows, 2)
        XCTAssertEqual(layout.cardFrame(at: 0).origin, .zero)
        XCTAssertGreaterThan(layout.cardFrame(at: 6).minY, layout.cardFrame(at: 0).maxY)
    }

    func testTrashMonitorDirectoryDetection() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("wb-trash-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        XCTAssertFalse(TrashMonitor.detectFull(at: dir.path))

        let dsStore = dir.appendingPathComponent(".DS_Store")
        try Data("x".utf8).write(to: dsStore)
        XCTAssertFalse(TrashMonitor.detectFull(at: dir.path))

        let sample = dir.appendingPathComponent("note.txt")
        try Data("hello".utf8).write(to: sample)
        XCTAssertTrue(TrashMonitor.detectFull(at: dir.path))
    }
}
