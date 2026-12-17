import AppKit
import ApplicationServices

/// Optional, typed entry points. No synthetic mouse events or captured window contents.
/// Window IDs are scoped to a live app. Never infer a click target from a title.
enum WindowServer {
    private typealias Resolve = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private typealias Serial = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
    private typealias Front = @convention(c) (UnsafePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> Int32

    private static let process = dlopen(nil, RTLD_LAZY)
    private static func symbol<T>(_ name: String, as: T.Type) -> T? {
        guard let process, let address = dlsym(process, name) else { return nil }
        return unsafeBitCast(address, to: T.self)
    }
    private static let resolve = symbol("_AXUIElementGetWindow", as: Resolve.self)
    private static let serial = symbol("GetProcessForPID", as: Serial.self)
    private static let front = symbol("_SLPSSetFrontProcessWithOptions", as: Front.self)
    static var supportsFocus: Bool { resolve != nil && serial != nil && front != nil }

    static func number(_ window: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        guard resolve?(window, &id) == .success, id != 0 else { return nil }
        return id
    }

    static func bringForward(_ window: AXUIElement, app: NSRunningApplication) -> Bool {
        guard let serial, let front, let id = number(window), !app.isTerminated,
              app.activationPolicy == .regular, app.isFinishedLaunching,
              app.launchDate.map({ Date().timeIntervalSince($0) >= 0.5 }) ?? true else { return false }
        var pid: pid_t = 0
        var psn = ProcessSerialNumber()
        guard AXUIElementGetPid(window, &pid) == .success, app.processIdentifier == pid,
              serial(pid, &psn) == noErr, !app.isTerminated else { return false }
        return front(&psn, id, 0x200) == 0
    }

    struct Window {
        let frame: CGRect
        let onScreen: Bool
    }

    /// Called on a provider's queue only when a window goes missing.
    static func list(pid: pid_t) -> [CGWindowID: Window]? {
        guard let rows = CGWindowListCopyWindowInfo(.excludeDesktopElements, 0) as? [[String: Any]] else { return nil }
        var result = [CGWindowID: Window]()
        for row in rows {
            guard row[kCGWindowOwnerPID as String] as? pid_t == pid,
                  row[kCGWindowLayer as String] as? Int == 0,
                  let id = row[kCGWindowNumber as String] as? CGWindowID,
                  let data = row[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: data) else { continue }
            result[id] = Window(frame: frame, onScreen: row[kCGWindowIsOnscreen as String] as? Bool ?? false)
        }
        return result
    }
}
