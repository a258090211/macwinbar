import AppKit
import ApplicationServices

/// Optional, typed entry points. No synthetic mouse events or captured window contents.
/// Window IDs are scoped to a live app. Never infer a click target from a title.
enum WindowServer {
    private typealias Resolve = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private typealias Serial = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
    private typealias Front = @convention(c) (UnsafePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> Int32

    private static let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
    private static func symbol<T>(_ name: String, as: T.Type) -> T? {
        guard let address = dlsym(rtldDefault, name) else { return nil }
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

    struct WindowMeta: Equatable {
        let layer: Int
        let alpha: Double
        let frame: CGRect
        let onScreen: Bool
    }

    /// Lightweight per-PID metadata lookup (all layers) used to filter auxiliary floating/IME/tooltip overlays.
    static func meta(pid: pid_t) -> [CGWindowID: WindowMeta]? {
        guard let rows = CGWindowListCopyWindowInfo(.excludeDesktopElements, 0) as? [[String: Any]] else { return nil }
        var result = [CGWindowID: WindowMeta]()
        for row in rows {
            guard row[kCGWindowOwnerPID as String] as? pid_t == pid,
                  let id = row[kCGWindowNumber as String] as? CGWindowID,
                  let layer = row[kCGWindowLayer as String] as? Int,
                  let data = row[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: data) else { continue }
            let alpha = row[kCGWindowAlpha as String] as? Double ?? 1
            let onScreen = row[kCGWindowIsOnscreen as String] as? Bool ?? false
            result[id] = WindowMeta(layer: layer, alpha: alpha, frame: frame, onScreen: onScreen)
        }
        return result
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

    static func listByPID() -> [pid_t: [CGWindowID: Window]]? {
        guard let rows = CGWindowListCopyWindowInfo(.excludeDesktopElements, 0) as? [[String: Any]] else { return nil }
        var result = [pid_t: [CGWindowID: Window]]()
        for row in rows {
            guard let pid = row[kCGWindowOwnerPID as String] as? pid_t,
                  row[kCGWindowLayer as String] as? Int == 0,
                  let id = row[kCGWindowNumber as String] as? CGWindowID,
                  let data = row[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: data) else { continue }
            result[pid, default: [:]][id] = Window(frame: frame, onScreen: row[kCGWindowIsOnscreen as String] as? Bool ?? false)
        }
        return result
    }
}

extension WindowServer {
    /// Front to back, no titles or pixel data. Include ordinary floating panels
    /// when testing occlusion, but never the WindowBar overlays themselves.
    struct Surface {
        let pid: pid_t
        let number: CGWindowID
        let frame: CGRect
        let layer: Int

        func belongs(to window: TrackedWindow) -> Bool {
            if let id = window.number { return window.pid == pid && id == number }
            guard window.pid == pid, let rect = window.frame else { return false }
            return SplitLayout.close(frame, rect)
        }
    }

    static let maxSurfaceLayer = Int(CGWindowLevelForKey(.dockWindow)) - 1

    static func surfaces() -> [Surface]? {
        guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                     kCGNullWindowID) as? [[String: Any]] else { return nil }
        let selfPID = getpid()
        let maxLayer = maxSurfaceLayer
        return rows.compactMap { row in
            guard let pid = row[kCGWindowOwnerPID as String] as? pid_t, pid != selfPID,
                  let layer = row[kCGWindowLayer as String] as? Int, (0...maxLayer).contains(layer),
                  let number = row[kCGWindowNumber as String] as? CGWindowID,
                  let raw = row[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: raw), frame.width > 1, frame.height > 1,
                  (row[kCGWindowAlpha as String] as? Double ?? 1) > 0.01 else { return nil }
            return Surface(pid: pid, number: number, frame: frame, layer: layer)
        }
    }
}

extension WindowServer {
    // Only query membership for a user-initiated group operation. Off-screen
    // minimized documents cannot be located using the visible surfaces alone.
    private typealias Connection = @convention(c) () -> Int32
    private typealias Desktops = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias Membership = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private static let allSpacesMask: Int32 = 7
    private static let connection = symbol("CGSMainConnectionID", as: Connection.self)
    private static let desktops = symbol("CGSCopyManagedDisplaySpaces", as: Desktops.self)
    private static let membership = symbol("CGSCopySpacesForWindows", as: Membership.self)

    struct CurrentSpaces {
        private let active: Set<UInt64>
        init() {
            let rows: [[String: Any]]
            if let cid = connection?(), cid != 0,
               let list = desktops?(cid)?.takeRetainedValue() as? [[String: Any]] {
                rows = list
            } else {
                rows = []
            }
            active = Set(rows.compactMap { row in
                let space = row["Current Space"] as? [String: Any]
                return (space?["ManagedSpaceID"] as? NSNumber)?.uint64Value
            })
        }

        func contains(_ number: CGWindowID?) -> Bool? {
            guard !active.isEmpty, let number, let cid = connection?(), cid != 0,
                  let spaces = membership?(cid, allSpacesMask, [number] as CFArray)?.takeRetainedValue() as? [NSNumber],
                  !spaces.isEmpty else { return nil }
            return spaces.contains { active.contains($0.uint64Value) }
        }
    }

    /// Only foreign ordinary windows above a member and actually intersecting
    /// it are blockers. An ambiguous match can never authorize a collapse.
    static func groupIsInFront(_ members: [TrackedWindow], surfaces: [Surface]) -> Bool {
        let ordinary = surfaces.filter { $0.layer == 0 }
        var positions = Set<Int>()
        for member in members {
            let matches = ordinary.indices.filter { ordinary[$0].belongs(to: member) }
            guard matches.count == 1, positions.insert(matches[0]).inserted else { return false }
        }
        return !positions.isEmpty && positions.allSatisfy { i in
            !ordinary.indices.prefix(i).contains { j in
                guard !positions.contains(j) else { return false }
                let area = ordinary[i].frame.intersection(ordinary[j].frame)
                return area.width > 0 && area.height > 0
            }
        }
    }
}
