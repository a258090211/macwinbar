import AppKit
import Sparkle

/// Preserve opaque window references for a single, immediate update relaunch.
/// The old process still performs its usual cleanup if installation fails.
struct UpdateSession: Codable, Equatable {
    var sourceBuild: Int
    var created: Date
    var slots: [[String]]
    var replacesDock: Bool

    private static let key = "pendingUpdateSession"

    func save(to defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.key)
    }

    static func consume(from defaults: UserDefaults, build: Int, now: Date = Date()) -> Self? {
        guard let data = defaults.data(forKey: key) else { return nil }
        defaults.removeObject(forKey: key)
        guard let session = try? JSONDecoder().decode(Self.self, from: data),
              build > session.sourceBuild, (0...180).contains(now.timeIntervalSince(session.created)) else { return nil }
        return session
    }
}

@MainActor
final class AppUpdates: NSObject, SPUUpdaterDelegate, @preconcurrency SPUStandardUserDriverDelegate {
    static var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "开发版" }
    static var build: Int { Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0 }

    var reminderChanged: ((String?) -> Void)?
    var prepareForRelaunch: (() -> Void)?
    private var controller: SPUStandardUpdaterController?
    private(set) var pendingVersion: String? {
        didSet { if oldValue != pendingVersion { reminderChanged?(pendingVersion) } }
    }

    func start() {
        // A bare executable launched with swift run has no installable host bundle.
        guard controller == nil, Bundle.main.bundleURL.pathExtension == "app",
              Bundle.main.infoDictionary?["SUFeedURL"] != nil else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: self)
    }

    func addCommands(to menu: NSMenu) {
        guard let controller else { return }
        let updater = controller.updater
        let title = pendingVersion.map { "查看更新 \($0)…" } ?? "检查更新…"
        let check = menu.command(title, symbol: "arrow.down.circle") { [weak controller] in
            guard let controller, controller.updater.canCheckForUpdates else { return }
            NSApp.activate()
            controller.checkForUpdates(nil)
        }
        check.isEnabled = updater.canCheckForUpdates
        let automatic = menu.command("自动检查更新") { [weak updater] in
            guard let updater else { return }
            updater.automaticallyChecksForUpdates.toggle()
        }
        automatic.state = updater.automaticallyChecksForUpdates ? .on : .off
        automatic.toolTip = "每天检查一次，安装前会征求你的同意"
        menu.addItem(.separator())
    }

    // Sparkle can fall back to restricted metadata for an invalid feed. Our
    // releases always carry both signatures, so reject that fallback too.
    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate updateItem: SUAppcastItem,
                 updateCheck: SPUUpdateCheck) throws {
        guard updateItem.signingValidationStatus == .succeeded, updateItem.fileURL?.scheme == "https" else {
            throw NSError(domain: "WindowBar.Updates", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "无法验证更新来源，已停止下载。请稍后重试。"
            ])
        }
    }

    // A scheduled check must not take focus from a document. A menu click
    // subsequently brings Sparkle's pending update into the foreground.
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem,
                                                              andInImmediateFocus immediateFocus: Bool) -> Bool {
        false
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
                                                  state: SPUUserUpdateState) {
        if !handleShowingUpdate { pendingVersion = update.displayVersionString }
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) { pendingVersion = nil }
    func standardUserDriverWillFinishUpdateSession() { pendingVersion = nil }
    func updaterWillRelaunchApplication(_ updater: SPUUpdater) { prepareForRelaunch?() }
}
