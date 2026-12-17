import AppKit
import XCTest
@testable import WindowBar

final class FeatureTests: XCTestCase {
    func testDrawerAndFolderPreferencesAreIndependentOfGroups() throws {
        let suite = "local.windowbar.test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set([String](), forKey: "pinnedApplications")
        let app = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let launcher = Launcher(defaults: defaults)
        XCTAssertTrue(launcher.accept(app, inDrawer: false))
        XCTAssertTrue(launcher.accept(folder, inDrawer: false))
        XCTAssertFalse(launcher.accept(folder, inDrawer: true))
        XCTAssertFalse(launcher.accept(URL(string: "https://example.com")!, inDrawer: false))
        launcher.store(app, inDrawer: true)
        launcher.store(app, inDrawer: true)
        XCTAssertEqual(launcher.visiblePins.map(\.path), [folder.path])
        let restored = Launcher(defaults: defaults)
        XCTAssertEqual(restored.drawer.map(\.path), [app.path])
        restored.store(app, inDrawer: false)
        XCTAssertEqual(restored.visiblePins.map(\.path), [app.path, folder.path])
        XCTAssertFalse(restored.isPinned(URL(fileURLWithPath: "/System/Applications/Mail.app")))
    }

    func testCompactLabels() {
        XCTAssertNil(DockBadges.compact("  "))
        XCTAssertNil(DockBadges.compact("0"))
        XCTAssertEqual(DockBadges.compact(" 24 "), "24")
        XCTAssertEqual(DockBadges.compact("222"), "99+")
        XCTAssertEqual(DockBadges.compact("!"), "!")
        XCTAssertEqual(DockBadges.compact("very long label"), "•")
    }

    func testDrawerMixedLayoutAndNarrowScreens() {
        for width in stride(from: 320, through: 2000, by: 11) {
            for compact in [false, true] {
                for count in [0, 1, 3, 15] {
                    let icons = Set((0..<count).filter { $0.isMultiple(of: 2) })
                    for restricted in [false, true] {
                        let layout = StripLayout(screenWidth: CGFloat(width),
                                                 preferredWidths: Array(repeating: 40, count: 15) + (0..<count).map { icons.contains($0) ? 48 : 196 },
                                                 compact: compact, permission: restricted, drawer: true)
                        XCTAssertLessThanOrEqual(layout.width, CGFloat(width)-24)
                        XCTAssertEqual(layout.widths.count+layout.overflow, 15 + count)
                        if width > 460 { XCTAssertGreaterThan(layout.drawerWidth, 0) }
                        for (i, w) in layout.widths.enumerated() {
                            XCTAssertTrue(compact ? w == 34 : i < 15 ? w == 40 : icons.contains(i - 15) ? w == 48 : w >= 100)
                        }
                    }
                }
            }
        }
    }

    func testRelativeScreenTransferAndMaximizeDetection() {
        let frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let main = Display(frame: frame, visible: CGRect(x: 0, y: 0, width: 1920, height: 1050), primaryTop: 1080)
        let upper = CGRect(x: -1024, y: 300, width: 1024, height: 768)
        let other = Display(frame: upper, visible: upper, primaryTop: 1080)
        XCTAssertTrue(main.coversWorkArea(main.flipped(main.visible)))
        XCTAssertFalse(main.coversWorkArea(main.workArea))
        XCTAssertFalse(main.coversWorkArea(main.flipped(main.frame)))
        XCTAssertEqual(other.transfer(main.workArea, from: main), other.workArea)
        let lowerRight = CGRect(x: 1420, y: main.workArea.maxY-300, width: 500, height: 300)
        let target = other.transfer(lowerRight, from: main)
        XCTAssertEqual(target.maxX, other.workArea.maxX)
        XCTAssertEqual(target.maxY, other.workArea.maxY)
        XCTAssertEqual(target.size, lowerRight.size)
        XCTAssertEqual(main.transfer(target, from: other), lowerRight)
    }
}
