import XCTest
@testable import WindowBar

final class LaunchLibraryTests: XCTestCase {
    private let suite = "local.windowbar.test." + UUID().uuidString
    private lazy var defaults = UserDefaults(suiteName: suite)!
    private lazy var library = LaunchLibrary(defaults: defaults)
    private func app(_ filename: String, _ name: String, running: Bool = false) -> Launcher.Entry {
        Launcher.Entry(url: URL(fileURLWithPath: "/Applications/\(filename).app"), name: name, running: running)
    }
    override func tearDown() { defaults.removePersistentDomain(forName: suite); super.tearDown() }

    func testSearchRanksChineseEnglishPinyinAndInitials() {
        let notes = app("Notes", "备忘录")
        let chat = app("WeChat", "微信")
        let calculator = app("Calculator", "计算器")
        let entries = [app("SideNotes", "侧边笔记"), app("WeChat Work", "企业微信"), notes, chat, calculator]
        for query in ["备忘", "NOTES", "ＢＷＬ", "bei wang lu", "bèi wàng lù"] {
            XCTAssertEqual(library.search(entries, query: query).first, notes, query)
        }
        for query in ["微信", "wx", "w'x", "wei’xin", "weixin", "WeChat"] {
            XCTAssertEqual(library.search(entries, query: query).first, chat, query)
        }
        XCTAssertTrue(app("WeChat", "WeChat").matches("微信"))
        XCTAssertEqual(library.search(entries, query: "jsq"), [calculator])
        XCTAssertTrue(library.search(entries, query: "missing").isEmpty)
        XCTAssertEqual(library.search(entries, query: "  "), entries)
    }

    func testAutomaticRowUsesLocalLaunchesAndPinsWithoutRepeats() {
        let a = app("A", "A", running: true), b = app("B", "B"), c = app("C", "C")
        let all = [a, b, c]
        library.recordLaunch(c.url)
        library.recordLaunch(c.url)
        library.recordLaunch(b.url)
        let display = library.sections(all, pins: [c.url, b.url], capacity: 2)
        XCTAssertEqual(display.favorites, [c, b])
        XCTAssertEqual(display.apps, [a])
        XCTAssertEqual(library.sections(all, pins: [], capacity: 0).apps, all)
        XCTAssertEqual(library.sections([a, b], pins: [], capacity: 3).favorites, [b, a])
        library.showFavorites = false
        let hidden = LaunchLibrary(defaults: defaults).sections(all, pins: [a.url], capacity: 6)
        XCTAssertTrue(hidden.favorites.isEmpty)
        XCTAssertEqual(hidden.apps, all)
        library.showFavorites = true
        XCTAssertEqual(library.sections(all, pins: [], capacity: 2).favorites, [c, b])
    }

    func testReorderBothSectionsPersistsAndDoesNotPinToBar() {
        let all = ["1","2","3","4","5","6"].map { app($0, $0) }
        func rows() -> LaunchLibrary.Sections { library.sections(all, pins: [all[0].url, all[1].url], capacity: 2) }
        library.move(all[2], in: rows(), toFavorites: false, at: 4, capacity: 2)
        XCTAssertEqual(rows().apps.map(\.name), ["4","5","6","3"])
        XCTAssertFalse(library.hasCustomFavorites)
        library.move(all[4], in: rows(), toFavorites: true, at: 1, capacity: 2)
        XCTAssertEqual(rows().favorites.map(\.name), ["1","5"])
        XCTAssertEqual(rows().apps.map(\.name), ["4","2","6","3"])
        library.move(all[4], in: rows(), toFavorites: true, at: 0, capacity: 2)
        library.recordLaunch(all[5].url)
        let next = LaunchLibrary(defaults: defaults).sections(all, pins: [], capacity: 2)
        XCTAssertEqual(next.favorites.map(\.name), ["5","1"])
        XCTAssertNil(defaults.object(forKey: "pinnedApplications"))
        library.move(all[4], in: rows(), toFavorites: false, at: 1, capacity: 2)
        XCTAssertEqual(rows().favorites.map(\.name), ["1"])
        XCTAssertEqual(rows().apps.map(\.name), ["4","5","2","6","3"])
        library.resetFavorites()
        library.resetOrder()
        XCTAssertEqual(rows().favorites.map(\.name), ["1","2"])
        XCTAssertEqual(rows().apps, Array(all.dropFirst(2)))
    }

    func testGestureConsumesOnlyOnePageAndSkipsMomentum() {
        var scroll = PageGesture()
        func step(_ delta: CGFloat, _ time: Double, began: Bool = false, inertia: Bool = false) -> Int {
            scroll.step(delta: delta, time: time, phased: true, began: began, momentum: inertia)
        }
        XCTAssertEqual(step(-3, 1, began: true), 0)
        XCTAssertEqual(step(-22, 1.07), 1)
        XCTAssertEqual(step(-58, 1.6), 0)
        XCTAssertEqual(step(-58, 1.9, inertia: true), 0)
        XCTAssertEqual(step(30, 2, began: true), -1)
        XCTAssertEqual(scroll.step(delta: -1, time: 3, phased: false, began: false, momentum: false), 1)
        XCTAssertEqual(scroll.step(delta: -1, time: 3.05, phased: false, began: false, momentum: false), 0)
        XCTAssertEqual(scroll.step(delta: -1, time: 3.2, phased: false, began: false, momentum: false), 1)
    }
}
