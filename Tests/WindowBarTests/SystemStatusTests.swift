import XCTest
@testable import WindowBar

final class SystemStatusTests: XCTestCase {
    func testStripLayoutReservesStatusWidthOnlyWhenEnabledAndWideEnough() {
        let off = StripLayout(screenWidth: 1280, preferredWidths: [], compact: false, permission: false, drawer: true, statusCount: 0)
        let on3 = StripLayout(screenWidth: 1280, preferredWidths: [], compact: false, permission: false, drawer: true, statusCount: 3)
        let on4 = StripLayout(screenWidth: 1280, preferredWidths: [], compact: false, permission: false, drawer: true, statusCount: 4)
        XCTAssertEqual(off.statusWidth, 0)
        XCTAssertEqual(on3.statusCount, 3)
        XCTAssertEqual(on3.statusWidth, 3 * (on3.statusButton + on3.gap))
        XCTAssertEqual(on3.width - off.width, on3.statusWidth)
        XCTAssertEqual(on4.statusCount, 4)
        XCTAssertEqual(on4.statusWidth, 4 * (on4.statusButton + on4.gap))

        let compact = StripLayout(screenWidth: 1280, preferredWidths: [], compact: true, permission: false, drawer: true, statusCount: 4)
        XCTAssertEqual(compact.statusCount, 4)
        XCTAssertEqual(compact.statusWidth, 4 * (compact.statusButton + compact.gap))
        XCTAssertEqual(compact.clockWidth, 0)

        let narrow = StripLayout(screenWidth: 520, preferredWidths: [], compact: false, permission: false, drawer: true, statusCount: 4)
        XCTAssertEqual(narrow.statusCount, 0)
        XCTAssertEqual(narrow.statusWidth, 0)
    }

    func testMetricsFormatting() {
        XCTAssertEqual(SystemMetricsSnapshot.formatSpeed(512), "512 B/s")
        XCTAssertEqual(SystemMetricsSnapshot.formatSpeed(1536), "1.5 KB/s")
        XCTAssertEqual(SystemMetricsSnapshot.formatSpeed(2.5 * 1024 * 1024), "2.50 MB/s")
        XCTAssertEqual(SystemMetricsSnapshot.formatGB(16.4), "16.4 GB")
        XCTAssertEqual(SystemMetricsSnapshot.formatGB(256.2), "256 GB")
    }

    func testBatterySnapshotFormatting() {
        var desktop = BatterySnapshot()
        XCTAssertEqual(desktop.summaryText, "交流电源")
        XCTAssertNil(desktop.detailLine)

        desktop.present = true
        desktop.level = 0.64
        desktop.charging = true
        desktop.pluggedIn = true
        desktop.timeRemainingMinutes = 75
        desktop.cycleCount = 42
        desktop.healthPercent = 98
        desktop.adapterWatts = 67
        XCTAssertEqual(desktop.percent, 64)
        XCTAssertTrue(desktop.summaryText.contains("64%"))
        XCTAssertTrue(desktop.statusLine.contains("1 小时 15 分钟"))
        XCTAssertEqual(desktop.detailLine, "最大容量 98% · 循环 42 次 · 适配器 67 W")
    }

    func testSnapshotGlyphAndTooltip() {
        var snap = SystemStatusSnapshot()
        snap.network = NetworkSnapshot(kind: .wifi(bars: 3), hasWiFi: true, wifiOn: true)
        snap.audio = AudioSnapshot(volume: 0.5, muted: false, canControl: true, deviceName: "MacBook", deviceID: 1)
        snap.battery = BatterySnapshot(present: true, level: 0.8)
        XCTAssertEqual(snap.glyph.network, .wifi(3))
        XCTAssertTrue(snap.glyph.hasBattery)
        XCTAssertEqual(snap.glyph.volume, 0.5)
        XCTAssertTrue(snap.tooltip.contains("Wi-Fi 已连接"))
        XCTAssertTrue(snap.tooltip.contains("音量 50%"))
        XCTAssertTrue(snap.tooltip.contains("电池 80%"))

        snap.audio.muted = true
        XCTAssertEqual(snap.audio.symbol, "speaker.slash.fill")
        XCTAssertEqual(snap.audio.summaryText, "已静音")
    }

    func testInputSourceBadgeAndBrightnessFormatting() {
        XCTAssertEqual(InputSourceSnapshot.badge(for: "com.apple.inputmethod.SCIM.ITABC", name: "简体拼音"), "拼")
        XCTAssertEqual(InputSourceSnapshot.badge(for: "com.apple.keylayout.ABC", name: "ABC"), "A")
        XCTAssertEqual(InputSourceSnapshot.badge(for: "com.apple.inputmethod.Kotoeri", name: "Japanese"), "あ")
        XCTAssertEqual(BrightnessSnapshot(available: true, level: 0.726).percent, 73)
    }

    func testFanPresetsAndCompactRateFormatting() {
        XCTAssertEqual(FanControlPreset.matching(isManual: false, targetRPM: 2000, maxRPM: 6000), .auto)
        XCTAssertEqual(FanControlPreset.matching(isManual: true, targetRPM: 2000, maxRPM: 6000), .quiet)
        XCTAssertEqual(FanControlPreset.matching(isManual: true, targetRPM: 3500, maxRPM: 6000), .balanced)
        XCTAssertEqual(FanControlPreset.matching(isManual: true, targetRPM: 5200, maxRPM: 6000), .cooling)
        XCTAssertEqual(FanControlPreset.matching(isManual: true, targetRPM: 6000, maxRPM: 6000), .max)

        XCTAssertEqual(SystemMetricsSnapshot.formatCompactRate(0), "0K")
        XCTAssertEqual(SystemMetricsSnapshot.formatCompactRate(512), "0K")
        XCTAssertEqual(SystemMetricsSnapshot.formatCompactRate(1536), "2K")
        XCTAssertEqual(SystemMetricsSnapshot.formatCompactRate(2.5 * 1024 * 1024), "2.5M")
    }

    @MainActor
    func testChineseLunarAndSolarTerms() {
        XCTAssertEqual(ChineseCalendarHelper.solarTerm(year: 2026, month: 4, day: 5), "清明")
        XCTAssertEqual(ChineseCalendarHelper.solarTerm(year: 2026, month: 2, day: 4), "立春")
        XCTAssertEqual(ChineseCalendarHelper.solarTerm(year: 2026, month: 12, day: 22), "冬至")

        let springEve = ChineseCalendarHelper.date(fromIso: "2026-02-16")!
        let springDay = ChineseCalendarHelper.date(fromIso: "2026-02-17")!
        XCTAssertEqual(ChineseCalendarHelper.lunarInfo(for: springEve).label, "除夕")
        XCTAssertTrue(ChineseCalendarHelper.lunarInfo(for: springEve).isFestival)
        XCTAssertEqual(ChineseCalendarHelper.lunarInfo(for: springDay).label, "春节")
        XCTAssertTrue(ChineseCalendarHelper.lunarInfo(for: springDay).isFestival)
        XCTAssertEqual(ChineseCalendarHelper.lunarInfo(for: springDay).shortLunar, "正月")
        XCTAssertEqual(ChineseCalendarHelper.diffDays(from: "2026-02-16", to: "2026-02-17"), 1)
    }

    func testMeetingLinkDetector() {
        let zoom = MeetingLinkDetector.detect(url: nil, location: "Join https://us02web.zoom.us/j/123456", notes: nil)
        XCTAssertEqual(zoom?.provider, "Zoom")
        XCTAssertEqual(zoom?.url.host, "us02web.zoom.us")

        let tencent = MeetingLinkDetector.detect(url: nil, location: nil, notes: "腾讯会议：https://meeting.tencent.com/dm/abc123")
        XCTAssertEqual(tencent?.provider, "腾讯会议")

        let feishu = MeetingLinkDetector.detect(url: URL(string: "https://vc.feishu.cn/j/987654"), location: nil, notes: nil)
        XCTAssertEqual(feishu?.provider, "飞书会议")

        XCTAssertNil(MeetingLinkDetector.detect(url: nil, location: "会议室 B2", notes: "无链接"))
    }

    @MainActor
    func testNaturalLanguageEventParser() {
        let ref = ChineseCalendarHelper.date(fromIso: "2026-05-10")!
        let tomorrowIso = ChineseCalendarHelper.isoString(from: Calendar.current.date(byAdding: .day, value: 1, to: Date())!)
        let draft = NaturalLanguageEventParser.parse("明天 14:30-16:00 产品评审 /工作", referenceDate: ref, availableCalendars: ["家庭", "工作"])
        XCTAssertNotNil(draft)
        XCTAssertEqual(draft?.title, "产品评审")
        XCTAssertFalse(draft?.isAllDay ?? true)
        XCTAssertEqual(draft?.calendarTitle, "工作")
        if let start = draft?.startDate, let end = draft?.endDate {
            XCTAssertEqual(ChineseCalendarHelper.isoString(from: start), tomorrowIso)
            XCTAssertEqual(end.timeIntervalSince(start), 90 * 60, accuracy: 1)
        }

        // Bare time without date keyword inherits referenceDate (selected day in calendar)
        let onRef = NaturalLanguageEventParser.parse("全天 体检", referenceDate: ref, availableCalendars: [])
        XCTAssertNotNil(onRef)
        XCTAssertTrue(onRef?.isAllDay ?? false)
        XCTAssertEqual(onRef?.title, "体检")
        if let start = onRef?.startDate {
            XCTAssertEqual(ChineseCalendarHelper.isoString(from: start), "2026-05-10")
        }
    }

    func testTaskbarMonitorAndClockGlyphLayout() {
        let monitor = MonitorBarGlyph(cells: [
            .init(top: "CPU", bottom: "12%", minWidth: 29),
            .init(top: "MEM", bottom: "68%", minWidth: 29),
            .init(top: "TMP", bottom: "32°", minWidth: 27),
            .init(top: "↑12K", bottom: "↓1.2M", isDualMetric: true, minWidth: 40)
        ])
        let monW = monitor.preferredWidth(compact: false)
        XCTAssertGreaterThan(monW, 130)
        XCTAssertEqual(MonitorBarGlyph().preferredWidth(compact: false), 32)

        let clock = ClockGlyph(day: 21, timeText: "09:40", dateText: "12/21 周一", holidayBadge: "休", isOffDay: true)
        XCTAssertGreaterThan(clock.preferredWidth, 95)

        let wide = StripLayout(screenWidth: 1920, preferredWidths: [], compact: false, permission: false,
                               drawer: true, statusCount: 4, statusWidths: [monW, 32, 32, 32],
                               clockPreferredWidth: clock.preferredWidth)
        XCTAssertEqual(wide.statusWidths.first, ceil(monW))
        XCTAssertGreaterThan(wide.clockWidth, 90)

        // Tight screen gracefully collapses expanded monitor strip back to icon button width
        let tight = StripLayout(screenWidth: 640, preferredWidths: [], compact: false, permission: false,
                                drawer: true, statusCount: 4, statusWidths: [monW, 32, 32, 32],
                                clockPreferredWidth: clock.preferredWidth)
        XCTAssertEqual(tight.statusWidths, [32, 32, 32, 32])
    }
}
