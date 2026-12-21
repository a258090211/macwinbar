import AppKit
@preconcurrency import ApplicationServices
import CoreGraphics
import Foundation

/// Right-click any window thumbnail inside Mission Control or App Exposé to close it immediately.
///
/// Hot-path safety:
/// - Stage 1 performs a ~20µs top-window hit check via SkyLight (`SLSFindWindowAndOwner` + `CGSGetWindowLevel`).
///   99.9% of ordinary desktop right-clicks are passed through immediately with zero AX IPC.
/// - Stage 2 runs only when the pointer is over a `WindowManager` or `Dock` overlay at `layer >= 14`,
///   inspecting the hovered preview under a tight 35ms AX timeout, verifying active Space ownership,
///   and pressing the target window's `AXCloseButton` asynchronously on a utility queue.
@MainActor
final class ExposeCloseController {
    struct Target: Equatable, Sendable {
        let windowID: CGWindowID
        let ownerPID: pid_t
    }

    private typealias MainConnectionFn = @convention(c) () -> Int32
    private typealias FindWindowFn = @convention(c) (
        Int32, Int32, Int32, Int32,
        UnsafePointer<CGPoint>,
        UnsafeMutablePointer<CGPoint>,
        UnsafeMutablePointer<CGWindowID>,
        UnsafeMutablePointer<Int32>
    ) -> Int32
    private typealias WindowLevelFn = @convention(c) (Int32, CGWindowID, UnsafeMutablePointer<Int32>) -> Int32
    private typealias ConnectionPIDFn = @convention(c) (Int32, UnsafeMutablePointer<pid_t>) -> Int32

    private nonisolated static func symbol<T>(_ name: String, as: T.Type) -> T? {
        guard let addr = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }
        return unsafeBitCast(addr, to: T.self)
    }

    private nonisolated static let mainConnection = symbol("CGSMainConnectionID", as: MainConnectionFn.self)
    private nonisolated static let findWindow = symbol("SLSFindWindowAndOwner", as: FindWindowFn.self)
        ?? symbol("CGSFindWindowAndOwner", as: FindWindowFn.self)
    private nonisolated static let windowLevel = symbol("CGSGetWindowLevel", as: WindowLevelFn.self)
        ?? symbol("SLSGetWindowLevel", as: WindowLevelFn.self)
    private nonisolated static let connectionPID = symbol("CGSConnectionGetPID", as: ConnectionPIDFn.self)
        ?? symbol("SLSConnectionGetPID", as: ConnectionPIDFn.self)

    private nonisolated static let overlayMinLayer: Int32 = 14
    private nonisolated static let axTimeout: Float = 0.035

    private let closeQueue = DispatchQueue(label: "local.windowbar.expose-close", qos: .userInitiated)
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var enabled = false

    /// Called on main actor after a window close action is dispatched so WindowIndex can refresh.
    var didCloseWindow: ((pid_t) -> Void)?

    deinit {
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
        }
    }

    func start(_ enable: Bool) {
        enabled = enable
        guard enable, AXIsProcessTrusted() else {
            stop()
            return
        }
        guard eventTap == nil else { return }

        let mask = CGEventMask(1 << CGEventType.rightMouseDown.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let controller = Unmanaged<ExposeCloseController>.fromOpaque(userInfo).takeUnretainedValue()
                return controller.handleTapEvent(type: type, event: event)
            },
            userInfo: refcon
        ) else {
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        eventTap = tap
        runLoopSource = source
    }

    func stop() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            eventTap = nil
        }
    }

    private nonisolated func handleTapEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.enabled, let tap = self.eventTap else { return }
                    CGEvent.tapEnable(tap: tap, enable: true)
                }
            }
            return Unmanaged.passUnretained(event)
        }

        guard type == .rightMouseDown else {
            return Unmanaged.passUnretained(event)
        }

        // Ignore modifier-clicks (Ctrl/Cmd/Opt/Shift + right click)
        let mods = event.flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift])
        guard mods.isEmpty else {
            return Unmanaged.passUnretained(event)
        }

        let point = event.location
        guard let target = Self.inspectExposeTarget(at: point) else {
            return Unmanaged.passUnretained(event)
        }

        // Perform the AX close asynchronously so the event tap never blocks.
        closeQueue.async { [weak self] in
            if Self.closeWindow(target) {
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        self?.didCloseWindow?(target.ownerPID)
                    }
                }
            }
        }
        // Swallow the right-click so macOS does not open a menu or exit Mission Control prematurely.
        return nil
    }

    // MARK: - Stage 1 Fast Pruning & Stage 2 AX Inspection

    private nonisolated static func inspectExposeTarget(at point: CGPoint) -> Target? {
        let wmPID = runningPID(bundleID: "com.apple.WindowManager")
        let dockPID = runningPID(bundleID: "com.apple.dock")
        guard wmPID > 0 || dockPID > 0 else { return nil }

        // Stage 1: ~20µs SkyLight top-window hit test — 99.9% of desktop right-clicks exit immediately here.
        let hostPID: pid_t
        if let hit = topWindowHit(at: point) {
            guard hit.level >= overlayMinLayer else { return nil }
            if wmPID > 0 && hit.ownerPID == wmPID {
                hostPID = wmPID
            } else if dockPID > 0 && hit.ownerPID == dockPID {
                hostPID = dockPID
            } else {
                return nil
            }
        } else {
            return nil
        }

        let deadline = DispatchTime.now() + Double(axTimeout)
        let hostAX = AXUIElementCreateApplication(hostPID)
        AXUIElementSetMessagingTimeout(hostAX, axTimeout)

        var hitElement: AXUIElement?
        guard AXUIElementCopyElementAtPosition(hostAX, Float(point.x), Float(point.y), &hitElement) == .success,
              var current = hitElement else {
            return nil
        }

        var directWID: CGWindowID?
        var directFrame: CGRect?
        let isWM = hostPID == wmPID
        let maxDepth = isWM ? 2 : 4

        for depth in 0...maxDepth {
            guard DispatchTime.now() < deadline else { return nil }
            AXUIElementSetMessagingTimeout(current, axTimeout)

            let snap = elementSnapshot(current)
            if snap.role == "AXDockItem" { return nil }
            if snap.identifier?.hasPrefix("mc.spaces") == true { return nil }
            if let wid = snap.windowID {
                directWID = wid
                directFrame = snap.frame
            }

            if let id = snap.identifier,
               id == "mc.display" || id == "appexpose.display" ||
               (!isWM && (id == "mc.windows" || id.hasPrefix("appexpose."))) {
                let verifyActiveSpace = id.hasPrefix("mc.")
                if let wid = directWID, directFrame?.contains(point) != false,
                   let target = validateTarget(wid: wid, verifyActiveSpace: verifyActiveSpace, wmPID: wmPID, dockPID: dockPID) {
                    return target
                }
                return matchChildPreview(
                    in: current,
                    at: point,
                    verifyActiveSpace: verifyActiveSpace,
                    deadline: deadline,
                    wmPID: wmPID,
                    dockPID: dockPID
                )
            }

            guard depth < maxDepth, DispatchTime.now() < deadline else { break }
            var parentRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parentRef) == .success,
                  let parent = parentRef,
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else {
                break
            }
            current = (parent as! AXUIElement)
        }

        return nil
    }

    private nonisolated static func matchChildPreview(
        in container: AXUIElement,
        at point: CGPoint,
        verifyActiveSpace: Bool,
        deadline: DispatchTime,
        wmPID: pid_t,
        dockPID: pid_t
    ) -> Target? {
        guard DispatchTime.now() < deadline else { return nil }
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(container, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else {
            return nil
        }
        var found: Target?
        for child in children {
            guard DispatchTime.now() < deadline else { return nil }
            AXUIElementSetMessagingTimeout(child, axTimeout)
            let snap = elementSnapshot(child)
            guard let wid = snap.windowID,
                  snap.identifier?.hasPrefix("mc.spaces") != true,
                  snap.frame?.contains(point) == true,
                  let target = validateTarget(wid: wid, verifyActiveSpace: verifyActiveSpace, wmPID: wmPID, dockPID: dockPID) else {
                continue
            }
            if let existing = found, existing.windowID != target.windowID { return nil }
            found = target
        }
        return found
    }

    private nonisolated static func validateTarget(
        wid: CGWindowID,
        verifyActiveSpace: Bool,
        wmPID: pid_t,
        dockPID: pid_t
    ) -> Target? {
        guard wid != 0 else { return nil }
        if verifyActiveSpace {
            let spaces = WindowServer.CurrentSpaces()
            if spaces.contains(wid) == false { return nil }
        }
        guard let pid = ownerPID(for: wid), pid > 0, pid != wmPID, pid != dockPID, pid != getpid() else {
            return nil
        }
        return Target(windowID: wid, ownerPID: pid)
    }

    private nonisolated static func closeWindow(_ target: Target) -> Bool {
        let appAX = AXUIElementCreateApplication(target.ownerPID)
        AXUIElementSetMessagingTimeout(appAX, 0.25)
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appAX, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let windows = windowsRef as? [AXUIElement] else {
            return false
        }
        for win in windows {
            if WindowServer.number(win) == target.windowID {
                AXUIElementSetMessagingTimeout(win, 0.25)
                var closeRef: CFTypeRef?
                guard AXUIElementCopyAttributeValue(win, kAXCloseButtonAttribute as CFString, &closeRef) == .success,
                      let closeObj = closeRef,
                      CFGetTypeID(closeObj) == AXUIElementGetTypeID() else {
                    return false
                }
                let closeButton = closeObj as! AXUIElement
                return AXUIElementPerformAction(closeButton, kAXPressAction as CFString) == .success
            }
        }
        return false
    }

    // MARK: - Low-level SkyLight & AX Helpers

    private nonisolated static func topWindowHit(at point: CGPoint) -> (windowID: CGWindowID, ownerPID: pid_t, level: Int32)? {
        guard let mainConnection, let findWindow, let windowLevel, let connectionPID else { return nil }
        let cid = mainConnection()
        guard cid != 0 else { return nil }
        var screenPoint = point
        var windowPoint = CGPoint.zero
        var wid: CGWindowID = 0
        var ownerCID: Int32 = 0
        guard findWindow(cid, 0, 1, 0, &screenPoint, &windowPoint, &wid, &ownerCID) == 0,
              wid != 0, ownerCID != 0 else { return nil }
        var level: Int32 = 0
        guard windowLevel(cid, wid, &level) == 0 else { return nil }
        var pid: pid_t = 0
        guard connectionPID(ownerCID, &pid) == 0, pid > 0 else { return nil }
        return (wid, pid, level)
    }

    private nonisolated static func ownerPID(for windowID: CGWindowID) -> pid_t? {
        guard let rows = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]],
              let first = rows.first,
              let pid = first[kCGWindowOwnerPID as String] as? pid_t else {
            return nil
        }
        return pid
    }

    private nonisolated static func runningPID(bundleID: String) -> pid_t {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .first(where: { !$0.isTerminated })?.processIdentifier ?? 0
    }

    private struct ElementSnap {
        let role: String?
        let identifier: String?
        let windowID: CGWindowID?
        let frame: CGRect?
    }

    private nonisolated static func elementSnapshot(_ element: AXUIElement) -> ElementSnap {
        let attrs: CFArray = [
            kAXRoleAttribute as CFString,
            kAXIdentifierAttribute as CFString,
            "wid" as CFString,
            kAXPositionAttribute as CFString,
            kAXSizeAttribute as CFString
        ] as CFArray
        var valuesRef: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, attrs, [], &valuesRef) == .success,
              let values = valuesRef as? [Any], values.count == 5 else {
            return ElementSnap(role: nil, identifier: nil, windowID: nil, frame: nil)
        }
        let role = values[0] as? String
        let identifier = values[1] as? String
        let wid: CGWindowID? = (values[2] as? NSNumber).map { CGWindowID($0.uint32Value) }.flatMap { $0 == 0 ? nil : $0 }
        var pos = CGPoint.zero
        var size = CGSize.zero
        let hasPos = CFGetTypeID(values[3] as CFTypeRef) == AXValueGetTypeID()
            && AXValueGetValue(values[3] as! AXValue, .cgPoint, &pos)
        let hasSize = CFGetTypeID(values[4] as CFTypeRef) == AXValueGetTypeID()
            && AXValueGetValue(values[4] as! AXValue, .cgSize, &size)
        let frame: CGRect? = (hasPos && hasSize && size.width > 0 && size.height > 0) ? CGRect(origin: pos, size: size) : nil
        return ElementSnap(role: role, identifier: identifier, windowID: wid, frame: frame)
    }
}
