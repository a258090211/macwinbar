import ApplicationServices
import CoreGraphics
import XCTest
@testable import WindowBar

final class WindowFilterTests: XCTestCase {

    func testFiltersMacOSInputMethodAndTooltipAuxiliaryWindows() {
        // Antigravity CursorUIViewService IME bubble host: layer 3, 84x77, untitled, no buttons
        let imeBubble = AX.WindowInfo(
            role: kAXWindowRole,
            subrole: kAXStandardWindowSubrole,
            title: "",
            frame: CGRect(x: 244, y: 923, width: 84, height: 77),
            minimized: false,
            fullScreen: false,
            controls: WindowControls(),
            controlsRead: true,
            layer: 3,
            alpha: 1.0
        )
        XCTAssertFalse(imeBubble.isTask)

        // macOS 64x64 IME cursor host at layer 0 (seen in ChatGPT, Chrome, Finder)
        let imeHostLayer0 = AX.WindowInfo(
            role: kAXWindowRole,
            subrole: kAXStandardWindowSubrole,
            title: "",
            frame: CGRect(x: 0, y: 580, width: 64, height: 64),
            minimized: false,
            fullScreen: false,
            controls: WindowControls(),
            controlsRead: true,
            layer: 0,
            alpha: 1.0
        )
        XCTAssertFalse(imeHostLayer0.isTask)

        // Elevated tooltip / IME candidate popup at layer 103
        let tooltip = AX.WindowInfo(
            role: kAXWindowRole,
            subrole: kAXDialogSubrole,
            title: "",
            frame: CGRect(x: 993, y: 851, width: 200, height: 32),
            minimized: false,
            fullScreen: false,
            controls: WindowControls(),
            controlsRead: true,
            layer: 103,
            alpha: 0.1
        )
        XCTAssertFalse(tooltip.isTask)

        // Invisible floating helper panel (e.g. Finder layer=3 alpha=0.00)
        let invisibleHelper = AX.WindowInfo(
            role: kAXWindowRole,
            subrole: kAXStandardWindowSubrole,
            title: "",
            frame: CGRect(x: 100, y: 100, width: 644, height: 231),
            minimized: false,
            fullScreen: false,
            controls: WindowControls(),
            controlsRead: true,
            layer: 3,
            alpha: 0.0
        )
        XCTAssertFalse(invisibleHelper.isTask)

        // Narrow horizontal untitled IME candidate bar even at layer 0
        let candidateStrip = AX.WindowInfo(
            role: kAXWindowRole,
            subrole: kAXDialogSubrole,
            title: "",
            frame: CGRect(x: 300, y: 700, width: 320, height: 44),
            minimized: false,
            fullScreen: false,
            controls: WindowControls(),
            controlsRead: true,
            layer: 0,
            alpha: 1.0
        )
        XCTAssertFalse(candidateStrip.isTask)
    }

    func testKeepsLegitimateStandardDialogFloatingAndMinimizedWindows() {
        let standard = WindowControls(main: true, close: true, minimize: true, zoom: true)

        // Normal titled app window
        let mainWindow = AX.WindowInfo(
            role: kAXWindowRole,
            subrole: kAXStandardWindowSubrole,
            title: "Antigravity",
            frame: CGRect(x: 0, y: 30, width: 960, height: 988),
            minimized: false,
            fullScreen: false,
            controls: standard,
            controlsRead: true,
            layer: 0,
            alpha: 1.0
        )
        XCTAssertTrue(mainWindow.isTask)

        // Newly created untitled normal window
        let blankWindow = AX.WindowInfo(
            role: kAXWindowRole,
            subrole: kAXStandardWindowSubrole,
            title: "",
            frame: CGRect(x: 100, y: 100, width: 800, height: 600),
            minimized: false,
            fullScreen: false,
            controls: standard,
            controlsRead: true,
            layer: 0,
            alpha: 1.0
        )
        XCTAssertTrue(blankWindow.isTask)

        // Small titled settings dialog
        let settingsDialog = AX.WindowInfo(
            role: kAXWindowRole,
            subrole: kAXDialogSubrole,
            title: "设置",
            frame: CGRect(x: 400, y: 300, width: 320, height: 140),
            minimized: false,
            fullScreen: false,
            controls: WindowControls(close: true),
            controlsRead: true,
            layer: 0,
            alpha: 1.0
        )
        XCTAssertTrue(settingsDialog.isTask)

        // Real Always-on-Top floating window (e.g. PiP / Stickies)
        let floatingWindow = AX.WindowInfo(
            role: kAXWindowRole,
            subrole: kAXStandardWindowSubrole,
            title: "画中画",
            frame: CGRect(x: 500, y: 500, width: 320, height: 200),
            minimized: false,
            fullScreen: false,
            controls: WindowControls(close: true),
            controlsRead: true,
            layer: 3,
            alpha: 1.0
        )
        XCTAssertTrue(floatingWindow.isTask)

        // Minimized window remains tracked even if metadata reports alpha/small bounds
        let minimized = AX.WindowInfo(
            role: kAXWindowRole,
            subrole: kAXStandardWindowSubrole,
            title: "",
            frame: CGRect(x: 0, y: 0, width: 64, height: 64),
            minimized: true,
            fullScreen: false,
            controls: standard,
            controlsRead: true,
            layer: 0,
            alpha: 0.0
        )
        XCTAssertTrue(minimized.isTask)

        // Native full-screen standard window remains tracked
        let nativeFullScreen = AX.WindowInfo(
            role: kAXWindowRole,
            subrole: kAXStandardWindowSubrole,
            title: "Google Chrome",
            frame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
            minimized: false,
            fullScreen: true,
            controls: standard,
            controlsRead: true,
            layer: 0,
            alpha: 1.0
        )
        XCTAssertTrue(nativeFullScreen.isTask)

        // Untitled unknown-subrole full-screen toolbar/overlay window must NOT be tracked as a separate task
        let fullScreenOverlay = AX.WindowInfo(
            role: kAXWindowRole,
            subrole: nil,
            title: "",
            frame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
            minimized: false,
            fullScreen: true,
            controls: WindowControls(),
            controlsRead: true,
            layer: 0,
            alpha: 1.0
        )
        XCTAssertFalse(fullScreenOverlay.isTask)
    }
}
