import XCTest
@testable import WindowBar

final class SystemStatusTests: XCTestCase {
    func testStripLayoutReservesStatusWidthOnlyWhenEnabledAndWideEnough() {
        let off = StripLayout(screenWidth: 1280, preferredWidths: [], compact: false, permission: false, drawer: true, status: false)
        let on = StripLayout(screenWidth: 1280, preferredWidths: [], compact: false, permission: false, drawer: true, status: true)
        XCTAssertEqual(off.statusWidth, 0)
        XCTAssertEqual(on.statusWidth, on.button + on.gap)
        XCTAssertEqual(on.width - off.width, on.statusWidth)

        let compact = StripLayout(screenWidth: 1280, preferredWidths: [], compact: true, permission: false, drawer: true, status: true)
        XCTAssertEqual(compact.statusWidth, compact.button + compact.gap)
        XCTAssertEqual(compact.clockWidth, 0)

        let narrow = StripLayout(screenWidth: 480, preferredWidths: [], compact: false, permission: false, drawer: true, status: true)
        XCTAssertEqual(narrow.statusWidth, 0)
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
}
