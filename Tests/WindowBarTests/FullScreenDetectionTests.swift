import XCTest
@testable import WindowBar

final class FullScreenDetectionTests: XCTestCase {
    private let primaryDisplay = Display(
        frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
        visible: CGRect(x: 0, y: 0, width: 1512, height: 944), // 38pt menu bar/notch at top
        primaryTop: 982,
        screenID: 1,
        uuid: "PRIMARY"
    )

    private let autoHideMenuDisplay = Display(
        frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
        visible: CGRect(x: 0, y: 0, width: 1920, height: 1080),
        primaryTop: 1080,
        screenID: 1,
        uuid: "AUTOHIDE"
    )

    private let secondaryDisplay = Display(
        frame: CGRect(x: 1512, y: 0, width: 1920, height: 1080),
        visible: CGRect(x: 1512, y: 0, width: 1920, height: 1055), // 25pt menu bar at top
        primaryTop: 982,
        screenID: 2,
        uuid: "SECONDARY"
    )

    func testBorderlessFullscreenGameCoveringMenuBarHidesTaskbarWithoutAX() {
        let game = WindowServer.FullScreenCandidate(
            pid: 500,
            number: 10,
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            layer: 0,
            isTrackedFullScreen: false,
            hasStandardChrome: nil
        )
        XCTAssertTrue(
            WindowServer.isDisplayCoveredByFullScreenWindow(
                display: primaryDisplay,
                candidates: [game],
                axTrusted: false
            )
        )
    }

    func testElevatedLayerFullscreenGameHidesTaskbar() {
        let game = WindowServer.FullScreenCandidate(
            pid: 501,
            number: 11,
            frame: CGRect(x: 0, y: 38, width: 1512, height: 944),
            layer: 24,
            isTrackedFullScreen: false,
            hasStandardChrome: nil
        )
        XCTAssertTrue(
            WindowServer.isDisplayCoveredByFullScreenWindow(
                display: primaryDisplay,
                candidates: [game],
                axTrusted: false
            )
        )
    }

    func testNormalMaximizedWindowDoesNotHideTaskbar() {
        let browser = WindowServer.FullScreenCandidate(
            pid: 600,
            number: 20,
            frame: CGRect(x: 0, y: 38, width: 1512, height: 944),
            layer: 0,
            isTrackedFullScreen: false,
            hasStandardChrome: true
        )
        XCTAssertFalse(
            WindowServer.isDisplayCoveredByFullScreenWindow(
                display: primaryDisplay,
                candidates: [browser],
                axTrusted: true
            )
        )
    }

    func testAutoHideMenuBarDistinguishesNormalMaximizedFromBorderlessGame() {
        let normalApp = WindowServer.FullScreenCandidate(
            pid: 601,
            number: 21,
            frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            layer: 0,
            isTrackedFullScreen: false,
            hasStandardChrome: true
        )
        XCTAssertFalse(
            WindowServer.isDisplayCoveredByFullScreenWindow(
                display: autoHideMenuDisplay,
                candidates: [normalApp],
                axTrusted: true
            )
        )

        let borderlessGame = WindowServer.FullScreenCandidate(
            pid: 602,
            number: 22,
            frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            layer: 0,
            isTrackedFullScreen: false,
            hasStandardChrome: false
        )
        XCTAssertTrue(
            WindowServer.isDisplayCoveredByFullScreenWindow(
                display: autoHideMenuDisplay,
                candidates: [borderlessGame],
                axTrusted: true
            )
        )
    }

    func testBorderlessBelowNotchRequiresExplicitNoChrome() {
        let borderlessGame = WindowServer.FullScreenCandidate(
            pid: 700,
            number: 30,
            frame: CGRect(x: 0, y: 38, width: 1512, height: 944),
            layer: 0,
            isTrackedFullScreen: false,
            hasStandardChrome: false
        )
        XCTAssertTrue(
            WindowServer.isDisplayCoveredByFullScreenWindow(
                display: primaryDisplay,
                candidates: [borderlessGame],
                axTrusted: true
            )
        )

        let unknownApp = WindowServer.FullScreenCandidate(
            pid: 701,
            number: 31,
            frame: CGRect(x: 0, y: 38, width: 1512, height: 944),
            layer: 0,
            isTrackedFullScreen: false,
            hasStandardChrome: nil
        )
        XCTAssertFalse(
            WindowServer.isDisplayCoveredByFullScreenWindow(
                display: primaryDisplay,
                candidates: [unknownApp],
                axTrusted: true
            )
        )
    }

    func testCmdTabToAnotherAppInFrontRevealsTaskbar() {
        let finder = WindowServer.FullScreenCandidate(
            pid: 800,
            number: 40,
            frame: CGRect(x: 200, y: 150, width: 900, height: 600),
            layer: 0,
            isTrackedFullScreen: false,
            hasStandardChrome: true
        )
        let game = WindowServer.FullScreenCandidate(
            pid: 801,
            number: 41,
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            layer: 0,
            isTrackedFullScreen: false,
            hasStandardChrome: nil
        )
        XCTAssertFalse(
            WindowServer.isDisplayCoveredByFullScreenWindow(
                display: primaryDisplay,
                candidates: [finder, game],
                axTrusted: true
            )
        )
    }

    func testOwnDialogOrFloatingOverlayAboveGameKeepsTaskbarHidden() {
        let pipOverlay = WindowServer.FullScreenCandidate(
            pid: 900,
            number: 50,
            frame: CGRect(x: 1100, y: 600, width: 320, height: 180),
            layer: 3,
            isTrackedFullScreen: false,
            hasStandardChrome: false
        )
        let gameDialog = WindowServer.FullScreenCandidate(
            pid: 901,
            number: 51,
            frame: CGRect(x: 500, y: 300, width: 500, height: 300),
            layer: 0,
            isTrackedFullScreen: false,
            hasStandardChrome: false
        )
        let game = WindowServer.FullScreenCandidate(
            pid: 901,
            number: 52,
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            layer: 0,
            isTrackedFullScreen: false,
            hasStandardChrome: nil
        )
        XCTAssertTrue(
            WindowServer.isDisplayCoveredByFullScreenWindow(
                display: primaryDisplay,
                candidates: [pipOverlay, gameDialog, game],
                axTrusted: true
            )
        )
    }

    func testMultiMonitorOnlyHidesDisplayWithFullscreenGame() {
        let discordOnSecondary = WindowServer.FullScreenCandidate(
            pid: 950,
            number: 60,
            frame: CGRect(x: 1600, y: 40, width: 1200, height: 800),
            layer: 0,
            isTrackedFullScreen: false,
            hasStandardChrome: true
        )
        let gameOnPrimary = WindowServer.FullScreenCandidate(
            pid: 951,
            number: 61,
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            layer: 0,
            isTrackedFullScreen: false,
            hasStandardChrome: nil
        )
        XCTAssertTrue(
            WindowServer.isDisplayCoveredByFullScreenWindow(
                display: primaryDisplay,
                candidates: [discordOnSecondary, gameOnPrimary],
                axTrusted: true
            )
        )
        XCTAssertFalse(
            WindowServer.isDisplayCoveredByFullScreenWindow(
                display: secondaryDisplay,
                candidates: [discordOnSecondary, gameOnPrimary],
                axTrusted: true
            )
        )
    }
}
