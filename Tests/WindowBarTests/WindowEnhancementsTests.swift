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

    func testWindowSwitcherFuzzyFiltering() {
        let icon = NSImage()
        let entries = [
            SwitcherEntry(id: UUID(), title: "App.swift — WindowBar", appName: "Xcode", englishAppName: "Xcode",
                          displayName: "内建视网膜显示器", detail: "Xcode · 内建视网膜显示器", badge: "前台",
                          icon: icon, focused: true, minimized: false, thumbnail: nil, recencyRank: 0),
            SwitcherEntry(id: UUID(), title: "项目需求文档", appName: "谷歌浏览器", englishAppName: "Google Chrome",
                          displayName: "DELL U2723QE", detail: "谷歌浏览器 · DELL U2723QE · 分屏", badge: "分屏",
                          icon: icon, focused: false, minimized: false, thumbnail: nil, recencyRank: 1),
            SwitcherEntry(id: UUID(), title: "下载", appName: "访达", englishAppName: "Finder",
                          displayName: "DELL U2723QE", detail: "访达 · DELL U2723QE", badge: "已收起",
                          icon: icon, focused: false, minimized: true, thumbnail: nil, recencyRank: 2)
        ]

        XCTAssertEqual(WindowSwitcherFilter.filter(entries, query: "").count, 3)
        XCTAssertEqual(WindowSwitcherFilter.filter(entries, query: "chrome 需求").first?.appName, "谷歌浏览器")
        XCTAssertEqual(WindowSwitcherFilter.filter(entries, query: "dell").count, 2)
        XCTAssertEqual(WindowSwitcherFilter.filter(entries, query: "wbar").first?.appName, "Xcode")
        XCTAssertEqual(WindowSwitcherFilter.filter(entries, query: "分屏").first?.appName, "谷歌浏览器")
        XCTAssertTrue(WindowSwitcherFilter.filter(entries, query: "不存在的窗口名xyz").isEmpty)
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
