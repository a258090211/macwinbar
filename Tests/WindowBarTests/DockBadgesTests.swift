import XCTest
@testable import WindowBar

final class DockBadgesTests: XCTestCase {
    func testParseStringPreservesExactCountWithoutPreTruncating() {
        XCTAssertNil(DockBadges.parseString(""))
        XCTAssertNil(DockBadges.parseString("0"))
        XCTAssertEqual(DockBadges.parseString("1")?.rawCount, 1)
        XCTAssertEqual(DockBadges.parseString("532")?.rawCount, 532)
        XCTAssertEqual(DockBadges.parseString("3 条未读")?.rawCount, 3)
        XCTAssertEqual(DockBadges.parseString("(128)")?.rawCount, 128)
        XCTAssertNil(DockBadges.parseString("•")?.rawCount)
        XCTAssertEqual(DockBadges.parseString("•")?.symbol, "•")
    }

    func testWindowTitleUnreadFallbackMatchesMessagingAppsSafely() {
        XCTAssertEqual(DockBadges.unreadFromWindowTitle("微信 (3)", appName: "微信")?.rawCount, 3)
        XCTAssertEqual(DockBadges.unreadFromWindowTitle("WeChat（128）", appName: "WeChat")?.rawCount, 128)
        XCTAssertEqual(DockBadges.unreadFromWindowTitle("(5) Slack - #general", appName: "Slack")?.rawCount, 5)
        XCTAssertNil(DockBadges.unreadFromWindowTitle("report (2).pdf", appName: "Preview"))
        XCTAssertNil(DockBadges.unreadFromWindowTitle("invoice (4)", appName: "访达"))
        XCTAssertNil(DockBadges.unreadFromWindowTitle("微信", appName: "微信"))
    }

    func testUnreadTrackerDistinguishesExistingUnreadFromNewlyArrivedUnread() {
        var tracker = UnreadTracker()
        let wechat = "p:/Applications/WeChat.app"

        // 1. Initial scan: WeChat already has 532 old unread -> baseline only, NO new-unread alert!
        tracker.update(incoming: [wechat: BadgeReading(rawCount: 532)])
        XCTAssertNil(tracker.delta(for: [wechat]))
        XCTAssertEqual(tracker.total(for: [wechat]), 532)

        // 2. Two new messages arrive in background -> 534 - 532 = +2!
        tracker.update(incoming: [wechat: BadgeReading(rawCount: 534)])
        XCTAssertEqual(tracker.delta(for: [wechat])?.badgeText, "+2")
        XCTAssertEqual(tracker.delta(for: [wechat])?.totalCount, 534)

        // 3. User focuses WeChat -> markSeen re-anchors baseline to 534, clears "+2"
        tracker.markSeen([wechat])
        XCTAssertNil(tracker.delta(for: [wechat]))

        // 4. User reads messages on phone (drops 534 -> 520) -> baseline lowers to 520, no alert
        tracker.update(incoming: [wechat: BadgeReading(rawCount: 520)])
        XCTAssertNil(tracker.delta(for: [wechat]))

        // 5. Next new message arrives (520 -> 521) -> accurately shows "+1"!
        tracker.update(incoming: [wechat: BadgeReading(rawCount: 521)])
        XCTAssertEqual(tracker.delta(for: [wechat])?.badgeText, "+1")

        // 6. While WeChat is frontmost (activeKeys), incoming increments do not trigger background alerts
        tracker.update(incoming: [wechat: BadgeReading(rawCount: 525)], activeKeys: [wechat])
        XCTAssertNil(tracker.delta(for: [wechat]))
    }

    func testUnreadTrackerHandlesZeroToNewAndNonNumericDotsAndFreshLaunch() {
        var tracker = UnreadTracker()
        let slack = "p:/Applications/Slack.app"
        let tg = "p:/Applications/Telegram.app"
        let mail = "p:/Applications/Mail.app"

        // Initial scan with zero unread
        tracker.update(incoming: [:])

        // Freshly launched app restores 40 old unread -> baseline only, no false +40 alert
        tracker.update(incoming: [mail: BadgeReading(rawCount: 40)], newlyLaunchedKeys: [mail])
        XCTAssertNil(tracker.delta(for: [mail]))

        // Subsequent message on Mail -> +1
        tracker.update(incoming: [mail: BadgeReading(rawCount: 41)])
        XCTAssertEqual(tracker.delta(for: [mail])?.badgeText, "+1")

        // App previously at 0 receives 1 new message -> +1
        tracker.update(incoming: [tg: BadgeReading(rawCount: 1)])
        XCTAssertEqual(tracker.delta(for: [tg])?.badgeText, "+1")

        // Non-numeric dot newly appears -> "新"
        tracker.update(incoming: [slack: BadgeReading(symbol: "•")])
        XCTAssertEqual(tracker.delta(for: [slack])?.badgeText, "新")
        tracker.markSeen([slack])
        XCTAssertNil(tracker.delta(for: [slack]))
    }

    func testLaunchServicesStatusLabelParsingAndSnapshotMerging() {
        XCTAssertEqual(DockBadges.parseLaunchServicesStatusLabel(["label": "3"])?.rawCount, 3)
        XCTAssertEqual(DockBadges.parseLaunchServicesStatusLabel(["label": NSNumber(value: 12)])?.rawCount, 12)
        XCTAssertEqual(DockBadges.parseLaunchServicesStatusLabel(["label": "•"])?.symbol, "•")
        XCTAssertNil(DockBadges.parseLaunchServicesStatusLabel(["label": ""]))
        XCTAssertNil(DockBadges.parseLaunchServicesStatusLabel(["label": "0"]))
        XCTAssertNil(DockBadges.parseLaunchServicesStatusLabel(["label": NSNull()]))
        XCTAssertNil(DockBadges.parseLaunchServicesStatusLabel(nil))

        let ls = DockBadges.RawSnapshot(
            byPath: ["/Applications/WeChat.app": BadgeReading(rawCount: 5)],
            byTitle: ["微信": BadgeReading(rawCount: 5)],
            byBundleID: ["com.tencent.xinwechat": BadgeReading(rawCount: 5)]
        )
        let dock = DockBadges.RawSnapshot(
            byPath: ["/System/Applications/System Settings.app": BadgeReading(rawCount: 1)],
            byTitle: ["系统设置": BadgeReading(rawCount: 1)],
            byBundleID: [:]
        )
        let merged = DockBadges.mergeSnapshots(primary: ls, fallback: dock)
        XCTAssertEqual(merged.byPath["/Applications/WeChat.app"]?.rawCount, 5)
        XCTAssertEqual(merged.byPath["/System/Applications/System Settings.app"]?.rawCount, 1)
        XCTAssertEqual(merged.byBundleID["com.tencent.xinwechat"]?.rawCount, 5)
    }
}
