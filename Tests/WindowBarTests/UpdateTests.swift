import AppKit
import Sparkle
import XCTest
@testable import WindowBar

final class UpdateTests: XCTestCase {
    func testOnlyImmediateUpgradeConsumesSessionOnce() {
        let suite = "windowbar.update.tests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date(timeIntervalSince1970: 10_000)
        let sample = UpdateSession(sourceBuild: 8, created: now, slots: [["1-a", "2-b"], ["3-c"]], replacesDock: true)
        sample.save(to: defaults)
        XCTAssertEqual(UpdateSession.consume(from: defaults, build: 9, now: now.addingTimeInterval(10)), sample)
        XCTAssertNil(UpdateSession.consume(from: defaults, build: 9, now: now))
        for (build, interval) in [(8, 1), (7, 1), (9, 181), (9, -20)] {
            sample.save(to: defaults)
            XCTAssertNil(UpdateSession.consume(from: defaults, build: build, now: now.addingTimeInterval(Double(interval))))
            XCTAssertNil(UpdateSession.consume(from: defaults, build: 9, now: now))
        }
    }

    @MainActor
    func testSparkleDelegateCallbacksAreConnected() {
        let updates = AppUpdates()
        for name in ["updater:shouldProceedWithUpdate:updateCheck:error:", "updaterWillRelaunchApplication:",
                     "standardUserDriverShouldHandleShowingScheduledUpdate:andInImmediateFocus:",
                     "standardUserDriverWillHandleShowingUpdate:forUpdate:state:",
                     "standardUserDriverDidReceiveUserAttentionForUpdate:", "standardUserDriverWillFinishUpdateSession"] {
            XCTAssertTrue(updates.responds(to: NSSelectorFromString(name)), name)
        }
        XCTAssertTrue(updates.supportsGentleScheduledUpdateReminders)
    }

    func testSignedUpdatesAndConsent() throws {
        let info = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Support/Info.plist")
        let settings = try XCTUnwrap(try PropertyListSerialization.propertyList(from: Data(contentsOf: info),
                                                                               format: nil) as? [String: Any])
        XCTAssertEqual(settings["SUFeedURL"] as? String, "https://github.com/a258090211/macwinbar/releases/latest/download/appcast.xml")
        let publicKey = try XCTUnwrap(settings["SUPublicEDKey"] as? String)
        XCTAssertEqual(Data(base64Encoded: publicKey)?.count, 32)
        for key in ["SURequireSignedFeed", "SURequireFeedBundleIdentifier", "SUVerifyUpdateBeforeExtraction", "SUEnableAutomaticChecks"] {
            XCTAssertEqual(settings[key] as? Bool, true, key)
        }
        XCTAssertEqual(settings["SUAllowsAutomaticUpdates"] as? Bool, false)
        XCTAssertEqual(settings["SUScheduledCheckInterval"] as? Int, 86_400)
    }
}
