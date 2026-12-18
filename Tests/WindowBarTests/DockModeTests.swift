import AppKit
import XCTest
@testable import WindowBar

final class DockModeTests: XCTestCase {
    private let namespace = "local.windowbar.test." + UUID().uuidString
    private var defaults: UserDefaults { UserDefaults(suiteName: namespace)! }
    private var initial: DockState { DockState(edge: .bottom, hidden: false) }
    override func tearDown() {
        defaults.removePersistentDomain(forName: namespace)
        super.tearDown()
    }

    func testExplicitEnableAndRestoreAcrossRelaunch() throws {
        var live = initial
        func session() -> DockMode {
            DockMode(defaults: defaults, read: { live }, apply: { before, after in
                XCTAssertEqual(live, before)
                live = after
            })
        }
        XCTAssertFalse(session().enabled)
        XCTAssertEqual(live, initial)
        try session().enable()
        XCTAssertEqual(live, DockState(edge: .bottom, hidden: true, delays: .init(hover: 86400, push: 86400)))
        try session().enable()
        XCTAssertTrue(session().enabled)
        try session().restore()
        XCTAssertEqual(live, initial)
        XCTAssertFalse(session().enabled)
    }

    func testUserChangesWin() {
        XCTAssertEqual(initial.restoring(over: DockState(edge: .right, hidden: true)),
                       DockState(edge: .right, hidden: false))
        let side = DockState(edge: .right, hidden: true)
        XCTAssertEqual(side.replacement.edge, .bottom)
        XCTAssertEqual(side.restoring(over: side.replacement), side)
        XCTAssertEqual(side.restoring(over: initial), DockState(edge: .right, hidden: false))
    }

    func testReadDeniedDoesNotWrite() {
        let dock = DockMode(defaults: defaults, read: { throw DockError.unexpected },
                            apply: { _, _ in XCTFail("Preference write without original state") })
        XCTAssertThrowsError(try dock.enable())
        XCTAssertFalse(dock.enabled)
    }

    func testPartialFailureRollsBack() {
        var live = initial
        let dock = DockMode(defaults: defaults, read: { live }, apply: { _, after in
            live.hidden = after.hidden
            if after.hidden == true { throw DockError.unexpected }
            live.edge = after.edge
        })
        XCTAssertThrowsError(try dock.enable())
        XCTAssertEqual(live, initial)
        XCTAssertFalse(dock.enabled)
    }

    func testFailedRestoreCanBeRetried() throws {
        var live = initial
        var fail = false
        let dock = DockMode(defaults: defaults, read: { live }, apply: { _, after in
            if fail { throw DockError.unexpected }
            live = after
        })
        try dock.enable()
        fail = true
        XCTAssertThrowsError(try dock.restore())
        XCTAssertTrue(dock.enabled)
        fail = false
        try dock.restore()
        XCTAssertEqual(live, initial)
        XCTAssertFalse(dock.enabled)
    }

    func testOldBackupDoesNotOwnAnyDelays() throws {
        let old = Data(#"{"edge":"bottom","hidden":false}"#.utf8)
        defaults.set(old, forKey: "originalDockState")
        var live = DockState(edge: .left, hidden: true, delays: .init(hover: 86400, push: 0.8))
        let mode = DockMode(defaults: defaults, read: { live }, apply: { _, after in live = after })
        try mode.restore()
        XCTAssertEqual(live, DockState(edge: .bottom, hidden: false, delays: .init(hover: 86400, push: 0.8)))
    }

    func testUnreadableBackupSurvivesRestoreAndCannotBeOverwritten() throws {
        let mode = DockMode(defaults: defaults, read: {
            XCTFail("Should validate the backup before accessing Dock preferences")
            throw DockError.unexpected
        }, apply: { _, _ in XCTFail("Unexpected Dock change") })
        for value: Any in [Data("broken".utf8), "wrong type"] {
            defaults.set(value, forKey: "originalDockState")
            XCTAssertThrowsError(try mode.restore()) { error in
                guard case DockError.corruptBackup = error else { return XCTFail("Wrong error") }
            }
            XCTAssertTrue(mode.enabled)
            try mode.enable()
            XCTAssertEqual(defaults.object(forKey: "originalDockState") as? NSObject, value as? NSObject)
        }
    }

    func testEmergencyResetOnlyClearsSuppressedDelaysAndArchivesBadData() throws {
        let damaged = Data("bad backup".utf8)
        defaults.set(damaged, forKey: "originalDockState")
        var live = DockState(edge: .right, hidden: true, delays: .init(hover: 86_400, push: 0.7))
        let mode = DockMode(defaults: defaults, read: { live }, apply: { _, after in live = after })
        try mode.resetSuppressedDelays()
        XCTAssertEqual(live, DockState(edge: .right, hidden: true, delays: .init(push: 0.7)))
        XCTAssertFalse(mode.enabled)
        let saved = defaults.persistentDomain(forName: namespace) ?? [:]
        XCTAssertTrue(saved.contains { $0.key.hasPrefix("originalDockState.unreadable.") && $0.value as? Data == damaged })
        live = DockState(edge: .left, hidden: false, delays: .init(hover: 95_000, push: 86_400))
        try mode.resetSuppressedDelays()
        XCTAssertEqual(live, DockState(edge: .left, hidden: false, delays: .init(hover: 95_000)))
    }

    func testValidBackupTakesPrecedenceOverEmergencyReset() throws {
        let original = DockState(edge: .left, hidden: true, delays: .init(hover: 0.15, push: 0.7))
        var live = original
        let mode = DockMode(defaults: defaults, read: { live }, apply: { _, after in live = after })
        try mode.enable()
        XCTAssertThrowsError(try mode.resetSuppressedDelays())
        XCTAssertEqual(live, original.replacement)
        XCTAssertTrue(mode.enabled)
        live.delays?.push = 0.3
        try mode.restore()
        XCTAssertEqual(live, DockState(edge: .left, hidden: true, delays: .init(hover: 0.15, push: 0.3)))
    }

    func testCustomDelaysAndLaterEdits() {
        let state = DockState(edge: .right, hidden: true, delays: .init(hover: 0, push: 0.85))
        var active = state.replacement
        XCTAssertEqual(state.restoring(over: active), state)
        active.delays?.push = 0.25
        XCTAssertEqual(state.restoring(over: active).delays, .init(hover: 0, push: 0.25))
        XCTAssertEqual(DockState.Delays(hover: 99999).replacement.hover, 99999)
    }

    func testPreferencesRoundTripMissingKeysAndReloadOnlyOnChange() throws {
        let domain = namespace + ".fakeDock"
        let prefs = UserDefaults(suiteName: domain)!
        defer { prefs.removePersistentDomain(forName: domain) }
        prefs.set(0.125, forKey: "autohide-delay")
        prefs.set(52, forKey: "tilesize")
        prefs.synchronize()
        var reloads = 0
        let store = DockPreferences(domain: domain) { reloads += 1 }
        let mode = DockMode(defaults: defaults, read: store.read, apply: store.apply)
        let original = try store.read()
        XCTAssertEqual(original, DockState(edge: nil, hidden: nil, delays: .init(hover: 0.125)))
        try mode.enable()
        try mode.enable()
        XCTAssertEqual(try store.read(), original.replacement)
        XCTAssertEqual(reloads, 1)
        try mode.restore()
        try mode.restore()
        XCTAssertEqual(reloads, 2)
        XCTAssertEqual(try store.read(), original)
        XCTAssertEqual(prefs.integer(forKey: "tilesize"), 52)
        XCTAssertNil(prefs.object(forKey: "digduration-duration"))
    }
}
