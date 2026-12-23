import AppKit
import Carbon
import XCTest
@testable import WindowBar

final class HotKeyComboTests: XCTestCase {

    func testDisplayStringFormatting() {
        XCTAssertEqual(HotKeyCombo.defaultSwitcher.displayString, "⌘⇥")
        XCTAssertEqual(HotKeyCombo.defaultSwitcher.primaryHoldCGFlags, .maskCommand)
        XCTAssertFalse(HotKeyCombo.defaultSwitcher.includesShift)

        let allMods = HotKeyCombo(
            keyCode: UInt32(kVK_ANSI_K),
            modifiers: UInt32(controlKey | optionKey | shiftKey | cmdKey)
        )
        XCTAssertEqual(allMods.displayString, "⌃⌥⇧⌘K")
        XCTAssertTrue(allMods.includesShift)
        XCTAssertEqual(allMods.primaryHoldCGFlags, [.maskControl, .maskAlternate, .maskCommand])

        let cmdTab = HotKeyCombo(keyCode: UInt32(kVK_Tab), modifiers: UInt32(cmdKey))
        XCTAssertEqual(cmdTab.displayString, "⌘⇥")
    }

    func testSaveAndLoadRoundtripAndFallback() {
        let suite = "WindowBarTests.HotKeyCombo.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            XCTFail("Failed to create UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(HotKeyCombo.load(from: defaults), .defaultSwitcher)

        let custom = HotKeyCombo(keyCode: UInt32(kVK_ANSI_P), modifiers: UInt32(cmdKey | shiftKey))
        custom.save(to: defaults)
        XCTAssertEqual(HotKeyCombo.load(from: defaults), custom)
    }

    func testCarbonModifierConversion() {
        let mods = HotKeyCombo.carbonModifiers(from: [.command, .option, .shift])
        XCTAssertEqual(mods, UInt32(cmdKey | optionKey | shiftKey))
    }
}
