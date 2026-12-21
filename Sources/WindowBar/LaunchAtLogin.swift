import Foundation
import ServiceManagement

/// Native macOS 13+ Launch at Login manager backed by `SMAppService.mainApp`.
@MainActor
final class LaunchAtLogin {
    private(set) var status: SMAppService.Status = .notRegistered
    private(set) var lastError: String?

    var needsApproval: Bool { status == .requiresApproval }
    var isEnabled: Bool { status == .enabled || status == .requiresApproval }

    init() {
        refresh()
    }

    func refresh() {
        status = SMAppService.mainApp.status
    }

    func setEnabled(_ enable: Bool) {
        lastError = nil
        refresh()
        guard enable != isEnabled else { return }
        do {
            if enable {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            lastError = error.localizedDescription
        }
        refresh()
    }

    func openLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
