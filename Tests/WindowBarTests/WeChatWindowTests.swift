import AppKit
import XCTest
@testable import WindowBar

final class WeChatWindowTests: XCTestCase {
    private let mainFrame = CGRect(x: 100, y: 80, width: 860, height: 680)
    private let pickerFrame = CGRect(x: 260, y: 250, width: 405, height: 360)
    private let viewerFrame = CGRect(x: 40, y: 60, width: 1140, height: 800)
    private let normal = WindowControls(close: true, minimize: true, zoom: true)

    private func window(_ key: Int32, _ title: String, _ frame: CGRect,
                        _ controls: WindowControls = .init(), number: CGWindowID? = nil) -> TrackedWindow {
        TrackedWindow(element: AXUIElementCreateApplication(80100 + key), pid: 80100, title: title, frame: frame,
                      minimized: false, fullScreen: false, number: number ?? CGWindowID(key), controls: controls)
    }

    private func scan(_ windows: [TrackedWindow], previous: [TrackedWindow] = []) -> WindowSnapshot {
        let old = WindowSnapshot(windows: previous, focused: previous.first?.element)
        let raw = WindowSnapshot(windows: windows, focused: windows.first?.element)
        return WeChatWindows.filter(raw, previous: old)
    }

    func testPickerDoesNotStealButtonOrFocus() {
        let main = window(1, "微信 (12)", mainFrame, normal)
        for label in ["", "微信", "WeChat", "表情", "选择表情", "Emoji Picker"] {
            let picker = window(2, label, pickerFrame, WindowControls(main: true))
            for prior in [[], [main]] {
                let filtered = scan([picker, main], previous: prior)
                XCTAssertEqual(filtered.windows, [main], label)
                XCTAssertEqual(filtered.focused, main.element)
            }
        }
    }

    func testOnlyOneAdditionalViewerEvenWhenHelperIsLargerOrArrivesFirst() {
        let main = window(1, "微信", mainFrame)
        let helper = window(2, "", viewerFrame, normal)
        let media = window(3, "图片和视频", viewerFrame, normal)
        XCTAssertEqual(scan([helper, main], previous: [main]).windows, [main])
        let open = scan([media, helper, main], previous: [main])
        XCTAssertEqual(open.windows, [media, main])
        XCTAssertEqual(open.focused, media.element)
        XCTAssertEqual(scan([media, helper, main]).windows, [media, main], "cold start with preview already open")
        let closing = scan([helper, main], previous: open.windows)
        XCTAssertEqual(closing.windows, [main])
    }

    func testWrapperAndContentSharingWindowServerNumberBindToRealViewer() {
        let main = window(1, "WeChat", mainFrame, normal)
        let wrapper = window(2, "微信", viewerFrame)
        let viewer = window(3, "图片视频", viewerFrame, normal, number: 2)
        let open = scan([wrapper, viewer, main], previous: [main])
        XCTAssertEqual(open.windows, [viewer, main])
        XCTAssertEqual(open.focused, viewer.element)
        XCTAssertEqual(scan([viewer, wrapper, main]).windows, [viewer, main])
    }

    func testNamedChatsSurviveEvenWithIdenticalTitlesAndSmallFrames() {
        let main = window(1, "微信", mainFrame, normal)
        let one = window(2, "群聊", pickerFrame)
        let two = window(3, "群聊", pickerFrame)
        let dialog = window(4, "设置", pickerFrame, WindowControls(close: true))
        let picker = window(5, "微信", pickerFrame)
        let result = scan([picker, one, two, main, dialog], previous: [one, main, two])
        XCTAssertEqual(result.windows, [one, two, main, dialog])
        XCTAssertEqual(result.focused, one.element)
    }

    func testMissingMainDoesNotAdoptPickerOrViewerBackingWindow() {
        let main = window(1, "微信", mainFrame, normal)
        let picker = window(2, "", pickerFrame)
        let helper = window(3, "WeChat", viewerFrame)
        let viewer = window(4, "图片与视频", viewerFrame)
        XCTAssertTrue(scan([picker], previous: [main]).windows.isEmpty)
        XCTAssertEqual(scan([helper, viewer], previous: [main]).windows, [viewer])
        let login = window(5, "微信", CGRect(x: 10, y: 10, width: 280, height: 380))
        XCTAssertEqual(scan([login]).windows, [login])
    }

    func testMinimizedMainAndPinnedGroupIdentitySurviveOverlayCycle() {
        var ledger = WindowIdentity(reopenPID: 80100)
        let main = window(1, "微信", mainFrame, normal)
        let picker = window(2, "微信", pickerFrame, normal)
        let helper = window(3, "微信", viewerFrame, WindowControls(main: true))
        let media = window(4, "图片和视频", viewerFrame, normal)
        var prior = WindowSnapshot(windows: [], focused: nil)
        func update(_ windows: [TrackedWindow], destroyed: Set<AXUIElement> = []) -> [TrackedWindow] {
            let raw = WindowSnapshot(windows: windows, focused: windows.first?.element)
            prior = ledger.update(WeChatWindows.filter(raw, previous: prior), hidden: false, destroyed: destroyed,
                                  server: nil, now: 0)
            return prior.windows
        }
        let id = update([main])[0].id
        let peer = UUID()
        var order = WindowOrder<UUID>()
        order.reconcile([peer, id])
        order.drop(order.slots[1].id, on: order.slots[0].id, action: .group)
        let group = order.slots[0]
        XCTAssertEqual(update([picker, main]).map(\.id), [id])
        let opened = update([helper, main, media])
        order.reconcile([peer] + opened.map(\.id))
        XCTAssertEqual(order.slots.count, 2)
        XCTAssertEqual(order.slots.first, group)
        XCTAssertEqual(update([main], destroyed: [media.element, helper.element]).map(\.id), [id])
        let mini = TrackedWindow(element: main.element, pid: main.pid, title: "", frame: .zero,
                                 minimized: true, fullScreen: false, number: 1)
        XCTAssertEqual(update([picker, mini]).map(\.id), [id])
        XCTAssertEqual(update([main]).map(\.id), [id])
    }
}
