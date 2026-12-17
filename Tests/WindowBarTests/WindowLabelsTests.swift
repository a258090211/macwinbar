import AppKit
import XCTest
@testable import WindowBar

final class WindowLabelsTests: XCTestCase {
    private func row(_ title: String, app: String = "Safari", display: Int = 0,
                     id: UUID = UUID()) -> WindowLabels.Input {
        .init(id: id, application: app.lowercased(), name: app, title: title, display: display)
    }

    private func captions(_ rows: [WindowLabels.Input], mode: TitleMode = .automatic) -> [WindowCaption] {
        var labels = WindowLabels()
        let results = labels.resolve(rows, mode: mode, now: 0)
        return rows.compactMap { results[$0.id] }
    }

    func testSingleToMultipleAndBackAcrossDisplays() {
        var labels = WindowLabels()
        let a = row("个人 — 通知 — Safari")
        let b = row("个人 — 博客 — Safari", display: 1)
        let c = row("账户", app: "Mail")
        XCTAssertEqual(labels.resolve([a, c], mode: .automatic, now: 0), [a.id: .icon, c.id: .icon])
        let separate = labels.resolve([a, b, c], mode: .automatic, now: 1)
        XCTAssertEqual(separate[a.id], .label("个人 — 通知", fixed: false))
        XCTAssertEqual(separate[b.id], .label("个人 — 博客", fixed: false))
        XCTAssertEqual(separate[c.id], .icon)
        let local = row(b.title, id: b.id)
        let together = labels.resolve([a, local], mode: .automatic, now: 2)
        XCTAssertEqual(together[a.id], .label("通知", fixed: false))
        XCTAssertEqual(together[b.id], .label("博客", fixed: false))
        XCTAssertEqual(labels.resolve([a], mode: .automatic, now: 3), [a.id: .icon])
    }

    func testCommonTextStopsAtSeparatorsAndDoesNotEatWords() {
        let examples = [("mio: Notifications | 个人 - Safari", "mio: New Tab | 个人 - Safari", "Notifications", "New Tab"),
                        ("工作区 - 设计素材", "工作区 - 图片", "设计素材", "图片"),
                        ("笔记：今天 » 项目", "笔记：明天 » 项目", "今天", "明天"),
                        ("Project A", "Project B", "Project A", "Project B"),
                        ("A - ", "A - B", "A -", "A - B"),
                        ("GitSafari", "Safari", "GitSafari", "Safari"),
                        (" ", "Safari", "Safari", "Safari"),
                        ("🏡 - 计划 · Safari", "🏡 - 👨‍👩‍👧 · Safari", "计划", "👨‍👩‍👧")]
        for (a, b, first, second) in examples {
            XCTAssertEqual(captions([row(a), row(b)]), [.label(first, fixed: false), .label(second, fixed: false)])
        }
    }

    func testRapidChangesPauseAndReleaseTheCaptionOnly() {
        var labels = WindowLabels()
        let id = UUID()
        let other = row("Other")
        func observe(_ title: String, _ time: Double) -> WindowCaption? {
            labels.resolve([row(title, id: id), other], mode: .automatic, now: time)[id]
        }
        for i in 0...3 {
            XCTAssertEqual(observe("Page \(i)", Double(i)), .label("Page \(i)", fixed: false))
        }
        XCTAssertNil(labels.nextRefresh)
        XCTAssertEqual(observe("Page 4", 4), .label("Page 3", fixed: false))
        XCTAssertEqual(labels.nextRefresh, 6)
        XCTAssertEqual(observe("Page 5", 5.2), .label("Page 3", fixed: false))
        XCTAssertEqual(observe("Page 5", 7.1), .label("Page 3", fixed: false))
        XCTAssertEqual(observe("Page 5", 7.2), .label("Page 5", fixed: false))
        XCTAssertNil(labels.nextRefresh)
        XCTAssertEqual(observe("Quiet", 15), .label("Quiet", fixed: false))
        _ = labels.resolve([], mode: .automatic, now: 15)
        XCTAssertEqual(observe("Reopened", 15.1), .label("Reopened", fixed: false))
    }

    func testOptionsApplyOnlyToMultiWindowAppsAndKeepRawTitles() {
        let a = row("Work - Final Cut — Safari")
        let b = row("Work - 音乐 — Safari")
        let c = row("草稿", app: "Notes")
        XCTAssertEqual(captions([a, b, c], mode: .fixedWidth),
                       [.label("Final Cut", fixed: true), .label("音乐", fixed: true), .icon])
        XCTAssertEqual(captions([a, b, c], mode: .iconOnly), [.initial("FC"), .initial("音"), .icon])
        XCTAssertEqual(captions([a, b, c], mode: .always), [.original, .original, .original])
        XCTAssertEqual(WindowLabels.initials("🥑 Salad"), "🥑")
        var item = BarItem(id: .task(a.id), title: a.title, caption: .label("Final Cut", fixed: false))
        XCTAssertEqual(item.label, a.title)
        XCTAssertEqual(item.captionText, "Final Cut")
        XCTAssertLessThan(item.preferredWidth, 196)
        item.caption = .label("Final Cut", fixed: true)
        XCTAssertEqual(item.preferredWidth, 196)
        item.caption = .label(String(repeating: "字", count: 100), fixed: false)
        XCTAssertEqual(item.preferredWidth, 196)
        item.caption = .icon
        XCTAssertEqual(item.preferredWidth, 40)
    }

    func testFitCapsOnlyLongLabelsAndKeepsIconsAndFolders() {
        let desired: [CGFloat] = [40, 72, 48, 104, 196, 196]
        let wide = StripLayout(screenWidth: 1920, pins: 0, preferredWidths: desired,
                               compact: false, permission: false, drawer: true)
        XCTAssertEqual(wide.widths, desired)
        let narrow = StripLayout(screenWidth: 900, pins: 0, preferredWidths: desired,
                                 compact: false, permission: false, drawer: true)
        XCTAssertEqual(narrow.overflow, 0)
        XCTAssertEqual(Array(narrow.widths.prefix(4)), [40, 72, 48, 104])
        XCTAssertEqual(narrow.widths[4], narrow.widths[5])
        XCTAssertLessThan(narrow.widths[4], 196)
        XCTAssertLessThanOrEqual(narrow.width, 801)
    }

    func testDefaultsAndExplicitOldPreference() {
        let suite = "local.windowbar.labels." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(TitleMode.load(defaults), .automatic)
        defaults.set(false, forKey: "smartTitles")
        XCTAssertEqual(TitleMode.load(defaults), .always)
        defaults.set(TitleMode.fixedWidth.rawValue, forKey: "titleMode")
        XCTAssertEqual(TitleMode.load(defaults), .fixedWidth)
    }
}
