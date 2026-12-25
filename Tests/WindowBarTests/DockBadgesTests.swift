import XCTest
@testable import WindowBar

final class DockBadgesTests: XCTestCase {
    func testParseStringPreservesExactCountHandlesThousandsAndCappedBadges() {
        XCTAssertNil(DockBadges.parseString(""))
        XCTAssertNil(DockBadges.parseString("0"))
        XCTAssertEqual(DockBadges.parseString("1")?.rawCount, 1)
        XCTAssertEqual(DockBadges.parseString("532")?.rawCount, 532)
        XCTAssertEqual(DockBadges.parseString("2,743")?.rawCount, 2743)
        XCTAssertEqual(DockBadges.parseString("3 条未读")?.rawCount, 3)
        XCTAssertEqual(DockBadges.parseString("(1,280)")?.rawCount, 1280)

        let capped99 = DockBadges.parseString("99+")
        XCTAssertEqual(capped99?.rawCount, 99)
        XCTAssertEqual(capped99?.symbol, "99+")
        XCTAssertEqual(capped99?.isCapped, true)

        let ellipsis = DockBadges.parseString("...")
        XCTAssertNil(ellipsis?.rawCount)
        XCTAssertEqual(ellipsis?.symbol, "...")
        XCTAssertEqual(ellipsis?.isCapped, true)

        let dot = DockBadges.parseString("•")
        XCTAssertNil(dot?.rawCount)
        XCTAssertEqual(dot?.symbol, "•")
        XCTAssertEqual(dot?.isCapped, false)
    }

    func testParseMenuExtraTitleOnlyAcceptsUnreadCounts() {
        XCTAssertEqual(DockBadges.parseMenuExtraTitle(" 3"), BadgeReading(rawCount: 3))
        XCTAssertEqual(DockBadges.parseMenuExtraTitle(" 99+"), BadgeReading(rawCount: 99, symbol: "99+", isCapped: true))
        XCTAssertEqual(DockBadges.parseMenuExtraTitle("1,200"), BadgeReading(rawCount: 1200))
        XCTAssertNil(DockBadges.parseMenuExtraTitle("0"))
        XCTAssertNil(DockBadges.parseMenuExtraTitle("14:36"))
        XCTAssertNil(DockBadges.parseMenuExtraTitle("88%"))
        XCTAssertNil(DockBadges.parseMenuExtraTitle("微信"))
    }

    func testWindowTitleUnreadFallbackMatchesMessagingAppsSafely() {
        XCTAssertEqual(DockBadges.unreadFromWindowTitle("微信 (3)", appName: "微信")?.rawCount, 3)
        XCTAssertEqual(DockBadges.unreadFromWindowTitle("WeChat（1,280）", appName: "WeChat")?.rawCount, 1280)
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

    func testUnreadTrackerHandlesSaturatedWeChatBadgesWithLiveNotificationBanners() {
        var tracker = UnreadTracker()
        let wechatKeys = Set(["p:/Applications/WeChat.app", "b:com.tencent.xinwechat", "t:微信"])
        let capped = BadgeReading(rawCount: 99, symbol: "99+", isCapped: true)

        // 1. Initial scan: WeChat ALREADY has >99 historical unread ("..." / "99+") -> baseline only, NO alert!
        let initial = Dictionary(uniqueKeysWithValues: wechatKeys.map { ($0, capped) })
        tracker.update(incoming: initial)
        XCTAssertNil(tracker.delta(for: Array(wechatKeys)))
        XCTAssertEqual(tracker.currentReading(for: Array(wechatKeys)), capped)

        // 2. New WeChat message arrives in background while badge stays saturated ("99+" / "...")
        tracker.recordNotification(for: wechatKeys)
        XCTAssertEqual(tracker.delta(for: Array(wechatKeys))?.badgeText, "+1")
        XCTAssertEqual(tracker.delta(for: Array(wechatKeys))?.totalIsCapped, true)

        // 3. Subsequent poll still sees saturated "99+" -> preserves "+1" without losing or duplicating it
        tracker.update(incoming: initial)
        XCTAssertEqual(tracker.delta(for: Array(wechatKeys))?.badgeText, "+1")

        // 4. Second new WeChat message arrives -> "+2"
        tracker.recordNotification(for: wechatKeys)
        XCTAssertEqual(tracker.delta(for: Array(wechatKeys))?.badgeText, "+2")

        // 5. User switches to WeChat -> markSeen clears "+2" while keeping historical "99+" as baseline
        tracker.markSeen(wechatKeys)
        XCTAssertNil(tracker.delta(for: Array(wechatKeys)))

        // 6. Notification arriving while WeChat is active is ignored
        tracker.recordNotification(for: wechatKeys, activeKeys: wechatKeys)
        XCTAssertNil(tracker.delta(for: Array(wechatKeys)))

        // 7. User reads messages on phone and unread drops below 99 (e.g. to 85) -> lowers baseline, no false alert
        let dropped = Dictionary(uniqueKeysWithValues: wechatKeys.map { ($0, BadgeReading(rawCount: 85)) })
        tracker.update(incoming: dropped)
        XCTAssertNil(tracker.delta(for: Array(wechatKeys)))
    }

    func testUnreadTrackerAvoidsDoubleCountingWhenNumericBadgeAndBannerBothFire() {
        var tracker = UnreadTracker()
        let key = "p:/Applications/WeChat.app"

        // Baseline: 5 historical unread
        tracker.update(incoming: [key: BadgeReading(rawCount: 5)])
        XCTAssertNil(tracker.delta(for: [key]))

        // Banner arrives (+1) and StatusLabel updates 5 -> 6 (+1) -> max(1, 1) = +1 (never +2)
        tracker.recordNotification(for: [key])
        tracker.update(incoming: [key: BadgeReading(rawCount: 6)])
        XCTAssertEqual(tracker.delta(for: [key])?.badgeText, "+1")

        // Rapid burst: 1 coalesced banner (+1 -> total 2), StatusLabel jumps 6 -> 9 (+4 from baseline) -> max(4, 2) = +4
        tracker.recordNotification(for: [key])
        tracker.update(incoming: [key: BadgeReading(rawCount: 9)])
        XCTAssertEqual(tracker.delta(for: [key])?.badgeText, "+4")

        // User reads all new messages on phone (9 -> 5) -> clears notification increment and badge
        tracker.update(incoming: [key: BadgeReading(rawCount: 5)])
        XCTAssertNil(tracker.delta(for: [key]))
    }

    func testUnreadTrackerDetectsOverflowTransitionFrom99ToEllipsisOr99Plus() {
        var tracker = UnreadTracker()
        let wechat = "p:/Applications/WeChat.app"
        let qq = "p:/Applications/QQ.app"

        tracker.update(incoming: [
            wechat: BadgeReading(rawCount: 99),
            qq: BadgeReading(rawCount: 99)
        ])
        XCTAssertNil(tracker.delta(for: [wechat]))
        XCTAssertNil(tracker.delta(for: [qq]))

        // WeChat crosses 99 -> "...", QQ crosses 99 -> "99+" (even with banners disabled)
        tracker.update(incoming: [
            wechat: BadgeReading(symbol: "...", isCapped: true),
            qq: BadgeReading(rawCount: 99, symbol: "99+", isCapped: true)
        ])
        XCTAssertEqual(tracker.delta(for: [wechat])?.badgeText, "新")
        XCTAssertEqual(tracker.delta(for: [qq])?.badgeText, "新")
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
        XCTAssertEqual(DockBadges.parseLaunchServicesStatusLabel(["label": "..."])?.isCapped, true)
        XCTAssertNil(DockBadges.parseLaunchServicesStatusLabel(["label": ""]))
        XCTAssertNil(DockBadges.parseLaunchServicesStatusLabel(["label": "0"]))
        XCTAssertNil(DockBadges.parseLaunchServicesStatusLabel(["label": NSNull()]))
        XCTAssertNil(DockBadges.parseLaunchServicesStatusLabel(nil))

        // WeChat LaunchServices has "...", Menu Bar Extra has "99+" -> merged keeps richer "99+"
        let ls = DockBadges.RawSnapshot(
            byPath: ["/Applications/WeChat.app": BadgeReading(symbol: "...", isCapped: true)],
            byTitle: ["微信": BadgeReading(symbol: "...", isCapped: true)],
            byBundleID: ["com.tencent.xinwechat": BadgeReading(symbol: "...", isCapped: true)]
        )
        let extras = DockBadges.RawSnapshot(
            byPath: ["/Applications/WeChat.app": BadgeReading(rawCount: 99, symbol: "99+", isCapped: true)],
            byTitle: ["微信": BadgeReading(rawCount: 99, symbol: "99+", isCapped: true)],
            byBundleID: ["com.tencent.xinwechat": BadgeReading(rawCount: 99, symbol: "99+", isCapped: true)]
        )
        let dock = DockBadges.RawSnapshot(
            byPath: ["/System/Applications/System Settings.app": BadgeReading(rawCount: 1)],
            byTitle: ["系统设置": BadgeReading(rawCount: 1)],
            byBundleID: [:]
        )
        let withExtras = DockBadges.mergeSnapshots(primary: extras, fallback: dock)
        let merged = DockBadges.mergeSnapshots(primary: ls, fallback: withExtras)
        XCTAssertEqual(merged.byPath["/Applications/WeChat.app"], BadgeReading(rawCount: 99, symbol: "99+", isCapped: true))
        XCTAssertEqual(merged.byPath["/System/Applications/System Settings.app"]?.rawCount, 1)
        XCTAssertEqual(merged.byBundleID["com.tencent.xinwechat"]?.symbol, "99+")
    }

    func testMatchNotificationAppMatchesLongestBoundedPrefix() {
        let wechat = DockBadges.AppCandidate(
            keys: ["p:/Applications/WeChat.app", "b:com.tencent.xinwechat", "t:微信"],
            names: ["微信", "WeChat"]
        )
        let wetype = DockBadges.AppCandidate(
            keys: ["p:/Library/Input Methods/WeType.app", "t:微信输入法"],
            names: ["微信输入法"]
        )
        let qq = DockBadges.AppCandidate(
            keys: ["p:/Applications/QQ.app", "b:com.tencent.qq", "t:qq"],
            names: ["QQ"]
        )
        let candidates = [wechat, wetype, qq]

        XCTAssertEqual(
            DockBadges.matchNotificationApp(description: "微信 张三, 你好", candidates: candidates),
            wechat.keys
        )
        XCTAssertEqual(
            DockBadges.matchNotificationApp(description: "WeChat: Alice sent a photo", candidates: candidates),
            wechat.keys
        )
        XCTAssertEqual(
            DockBadges.matchNotificationApp(description: "微信输入法 词库已更新", candidates: candidates),
            wetype.keys
        )
        XCTAssertNil(
            DockBadges.matchNotificationApp(description: "微信读书 每日推荐", candidates: [wechat])
        )
        XCTAssertEqual(
            DockBadges.matchNotificationApp(description: "QQ 群聊, 收到新消息", candidates: candidates),
            qq.keys
        )
    }
}
