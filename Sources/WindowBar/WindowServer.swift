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
        guard let id = number(window) else { return false }
        var pid: pid_t = 0
        guard AXUIElementGetPid(window, &pid) == .success, app.processIdentifier == pid else { return false }
        return bringForward(windowID: id, pid: pid, app: app)
    }

    static func bringForward(windowID id: CGWindowID, pid: pid_t, app: NSRunningApplication) -> Bool {
        guard let serial, let front, id != 0, !app.isTerminated,
              app.processIdentifier == pid,
              app.activationPolicy == .regular, app.isFinishedLaunching,
              app.launchDate.map({ Date().timeIntervalSince($0) >= 0.5 }) ?? true else { return false }
        var psn = ProcessSerialNumber()
        guard serial(pid, &psn) == noErr, !app.isTerminated else { return false }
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

    struct FullScreenCandidate: Equatable {
        let pid: pid_t
        let number: CGWindowID
        let frame: CGRect
        let layer: Int
        let isTrackedFullScreen: Bool
        let hasStandardChrome: Bool?
    }

    private typealias DisplayCaptured = @convention(c) (CGDirectDisplayID) -> UInt32
    private static let displayCaptured = symbol("CGDisplayIsCaptured", as: DisplayCaptured.self)

    static func isDisplayCaptured(_ screenID: UInt32) -> Bool {
        guard screenID != 0, let displayCaptured else { return false }
        return displayCaptured(screenID) != 0
    }

    static func fullScreenCandidates(trackedWindows: [TrackedWindow]) -> [FullScreenCandidate] {
        guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                     kCGNullWindowID) as? [[String: Any]] else { return [] }
        let selfPID = getpid()
        var trackedByNumber = [CGWindowID: TrackedWindow]()
        var trackedByPID = [pid_t: [TrackedWindow]]()
        for window in trackedWindows {
            if let number = window.number { trackedByNumber[number] = window }
            trackedByPID[window.pid, default: []].append(window)
        }
        var regularByPID = [pid_t: Bool]()
        return rows.compactMap { row in
            guard let pid = row[kCGWindowOwnerPID as String] as? pid_t, pid != selfPID,
                  let layer = row[kCGWindowLayer as String] as? Int, layer >= 0,
                  let number = row[kCGWindowNumber as String] as? CGWindowID,
                  let raw = row[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: raw),
                  frame.width >= 100, frame.height >= 100,
                  (row[kCGWindowAlpha as String] as? Double ?? 1) >= 0.05 else { return nil }
            let isRegular: Bool
            if let cached = regularByPID[pid] {
                isRegular = cached
            } else {
                isRegular = NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular
                regularByPID[pid] = isRegular
            }
            guard isRegular else { return nil }
            let matched = trackedByNumber[number] ?? trackedByPID[pid]?.first {
                guard let rect = $0.frame else { return false }
                return SplitLayout.close(frame, rect)
            }
            return FullScreenCandidate(
                pid: pid,
                number: number,
                frame: frame,
                layer: layer,
                isTrackedFullScreen: matched?.fullScreen == true,
                hasStandardChrome: matched.map(\.controls.hasAnyButton)
            )
        }
    }

    static func isDisplayCoveredByFullScreenWindow(
        display: Display,
        candidates: [FullScreenCandidate],
        axTrusted: Bool
    ) -> Bool {
        let displayRect = display.flipped(display.frame)
        let visibleRect = display.flipped(display.visible)
        let menuBarVisible = visibleRect.minY > displayRect.minY + 4
        let tol: CGFloat = 2
        var blockingPIDs = Set<pid_t>()

        for candidate in candidates {
            let intersection = candidate.frame.intersection(displayRect)
            guard !intersection.isNull, intersection.width >= 100, intersection.height >= 100 else { continue }

            let coversFullDisplay =
                candidate.frame.minX <= displayRect.minX + tol &&
                candidate.frame.minY <= displayRect.minY + tol &&
                candidate.frame.maxX >= displayRect.maxX - tol &&
                candidate.frame.maxY >= displayRect.maxY - tol

            let coversVisibleDisplay =
                candidate.frame.minX <= visibleRect.minX + tol &&
                candidate.frame.minY <= visibleRect.minY + tol &&
                candidate.frame.maxX >= visibleRect.maxX - tol &&
                candidate.frame.maxY >= visibleRect.maxY - tol

            let isFullScreenWindow: Bool
            if candidate.isTrackedFullScreen && coversVisibleDisplay {
                isFullScreenWindow = true
            } else if coversFullDisplay && menuBarVisible {
                // Covers the visible menu bar and the entire display; ordinary titled windows cannot do this.
                isFullScreenWindow = true
            } else if candidate.layer > 0 && (coversFullDisplay || coversVisibleDisplay) {
                // Elevated-layer fullscreen game/presentation window (e.g. mainMenu/status/screenSaver/shielding).
                isFullScreenWindow = true
            } else if coversFullDisplay && !menuBarVisible {
                // Menu bar is auto-hidden: exclude normal maximized apps that expose standard window buttons.
                if candidate.hasStandardChrome == true {
                    isFullScreenWindow = false
                } else if candidate.hasStandardChrome == false || axTrusted {
                    isFullScreenWindow = true
                } else {
                    isFullScreenWindow = false
                }
            } else if coversVisibleDisplay && candidate.layer == 0 {
                // Borderless fullscreen below a notch/menu bar when AX explicitly confirms no standard buttons.
                isFullScreenWindow = (candidate.hasStandardChrome == false)
            } else {
                isFullScreenWindow = false
            }

            if isFullScreenWindow {
                return !blockingPIDs.contains { $0 != candidate.pid }
            }
            if candidate.layer == 0 {
                blockingPIDs.insert(candidate.pid)
            }
        }
        return false
    }
}

extension WindowServer {
    // Only query membership for a user-initiated group operation. Off-screen
    // minimized documents cannot be located using the visible surfaces alone.
    private typealias Connection = @convention(c) () -> Int32
    private typealias Desktops = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias Membership = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias SetCurrentSpace = @convention(c) (Int32, CFString, UInt64) -> Void
    private typealias RemoteToken = @convention(c) (AXUIElement) -> Unmanaged<CFData>?
    private typealias RemoteElement = @convention(c) (CFData) -> Unmanaged<AXUIElement>?
    private static let allSpacesMask: Int32 = 7
    private static let connection = symbol("SLSMainConnectionID", as: Connection.self)
        ?? symbol("CGSMainConnectionID", as: Connection.self)
    private static let desktops = symbol("SLSCopyManagedDisplaySpaces", as: Desktops.self)
        ?? symbol("CGSCopyManagedDisplaySpaces", as: Desktops.self)
    private static let membership = symbol("SLSCopySpacesForWindows", as: Membership.self)
        ?? symbol("CGSCopySpacesForWindows", as: Membership.self)
    private static let setCurrentSpace = symbol("SLSManagedDisplaySetCurrentSpace", as: SetCurrentSpace.self)
        ?? symbol("CGSManagedDisplaySetCurrentSpace", as: SetCurrentSpace.self)
    private static let remoteToken = symbol("_AXUIElementRemoteTokenCreate", as: RemoteToken.self)
    private static let remoteElement = symbol("_AXUIElementCreateWithRemoteToken", as: RemoteElement.self)

    private static let fullScreenSpaceType = 4

    struct SpaceCatalog {
        struct DisplayInfo {
            let identifier: String
            let currentSpace: UInt64
            let spaces: Set<UInt64>
        }

        let activeSpaces: Set<UInt64>
        let fullScreenSpaces: Set<UInt64>
        let spaceToDisplay: [UInt64: String]
        let displays: [DisplayInfo]

        init() {
            guard let cid = WindowServer.connection?(), cid != 0,
                  let rows = WindowServer.desktops?(cid)?.takeRetainedValue() as? [[String: Any]] else {
                activeSpaces = []
                fullScreenSpaces = []
                spaceToDisplay = [:]
                displays = []
                return
            }
            var active = Set<UInt64>()
            var fs = Set<UInt64>()
            var mapping = [UInt64: String]()
            var displayList: [DisplayInfo] = []
            for row in rows {
                let displayID = row["Display Identifier"] as? String
                var currentID: UInt64? = nil
                if let current = row["Current Space"] as? [String: Any],
                   let id = (current["ManagedSpaceID"] as? NSNumber)?.uint64Value {
                    active.insert(id)
                    currentID = id
                    if (current["type"] as? NSNumber)?.intValue == WindowServer.fullScreenSpaceType {
                        fs.insert(id)
                    }
                }
                guard let spaces = row["Spaces"] as? [[String: Any]] else { continue }
                var ids = Set<UInt64>()
                for space in spaces {
                    guard let id = (space["ManagedSpaceID"] as? NSNumber)?.uint64Value else { continue }
                    ids.insert(id)
                    if let displayID, !displayID.isEmpty { mapping[id] = displayID }
                    if (space["type"] as? NSNumber)?.intValue == WindowServer.fullScreenSpaceType {
                        fs.insert(id)
                    }
                }
                if let displayID, !displayID.isEmpty, let currentID, ids.contains(currentID) {
                    displayList.append(DisplayInfo(identifier: displayID, currentSpace: currentID, spaces: ids))
                }
            }
            activeSpaces = active
            fullScreenSpaces = fs
            spaceToDisplay = mapping
            displays = displayList
        }

        func spaceIDs(for number: CGWindowID) -> [UInt64] {
            guard let cid = WindowServer.connection?(), cid != 0,
                  let spaces = WindowServer.membership?(cid, WindowServer.allSpacesMask, [number] as CFArray)?
                    .takeRetainedValue() as? [NSNumber] else { return [] }
            return spaces.map(\.uint64Value)
        }

        func isOnOtherSpace(_ number: CGWindowID) -> Bool {
            guard !activeSpaces.isEmpty, !displays.isEmpty else { return false }
            let memberships = Set(spaceIDs(for: number))
            guard !memberships.isEmpty, memberships.isDisjoint(with: activeSpaces) else { return false }
            let known = displays.reduce(into: Set<UInt64>()) { $0.formUnion($1.spaces) }
            return memberships.isSubset(of: known)
        }

        func isDisplayInFullScreen(uuid: String, isPrimary: Bool) -> Bool {
            guard !fullScreenSpaces.isEmpty, !displays.isEmpty else { return false }
            if !uuid.isEmpty,
               let info = displays.first(where: { $0.identifier.caseInsensitiveCompare(uuid) == .orderedSame }) {
                return fullScreenSpaces.contains(info.currentSpace)
            }
            if isPrimary, let main = displays.first(where: { $0.identifier == "Main" }) {
                return fullScreenSpaces.contains(main.currentSpace)
            }
            if displays.count == 1, let only = displays.first {
                return fullScreenSpaces.contains(only.currentSpace)
            }
            return false
        }

        func otherSpaceDestination(for number: CGWindowID) -> (display: String, space: UInt64)? {
            guard !activeSpaces.isEmpty, !displays.isEmpty else { return nil }
            let memberships = Set(spaceIDs(for: number))
            guard !memberships.isEmpty, memberships.isDisjoint(with: activeSpaces) else { return nil }
            for display in displays {
                if let space = display.spaces.intersection(memberships).min() {
                    return (display.identifier, space)
                }
            }
            return nil
        }

        func fullScreenSpace(for number: CGWindowID) -> UInt64? {
            guard !fullScreenSpaces.isEmpty else { return nil }
            return spaceIDs(for: number).first { fullScreenSpaces.contains($0) }
        }

        func displayUUID(for number: CGWindowID) -> String? {
            guard !spaceToDisplay.isEmpty else { return nil }
            for space in spaceIDs(for: number) {
                if let uuid = spaceToDisplay[space] { return uuid }
            }
            return nil
        }

        func displayUUID(forSpace space: UInt64) -> String? {
            spaceToDisplay[space]
        }
    }

    /// ManagedSpaceIDs of all macOS native full-screen spaces across all displays.
    static func fullScreenSpaceIDs() -> Set<UInt64> {
        SpaceCatalog().fullScreenSpaces
    }

    static func isInSpaces(_ number: CGWindowID, spaces target: Set<UInt64>) -> Bool {
        guard !target.isEmpty, let cid = connection?(), cid != 0,
              let spaces = membership?(cid, allSpacesMask, [number] as CFArray)?.takeRetainedValue() as? [NSNumber]
        else { return false }
        return spaces.contains { target.contains($0.uint64Value) }
    }

    struct CurrentSpaces {
        private let catalog: SpaceCatalog
        init() { catalog = SpaceCatalog() }

        func contains(_ number: CGWindowID?) -> Bool? {
            guard !catalog.activeSpaces.isEmpty, let number else { return nil }
            let spaces = catalog.spaceIDs(for: number)
            guard !spaces.isEmpty else { return nil }
            return spaces.contains { catalog.activeSpaces.contains($0) }
        }

        func isFullScreen(_ number: CGWindowID?) -> Bool {
            guard let number else { return false }
            return catalog.fullScreenSpace(for: number) != nil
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

    /// Explicitly switches the target display to the window's Space if it resides on another Space,
    /// waiting briefly for the asynchronous Space transition to settle before raising/focusing.
    /// Must only be called on a background queue (never the main thread).
    static func ensureCurrentSpace(for windowID: CGWindowID?) {
        guard let windowID, windowID != 0,
              let cid = connection?(), cid != 0,
              let setCurrentSpace else { return }
        let catalog = SpaceCatalog()
        guard let dest = catalog.otherSpaceDestination(for: windowID) else { return }
        // Never use SLSManagedDisplaySetCurrentSpace to enter or leave a native full-screen Space:
        // it bypasses Dock's transition state machine and can leave full-screen Space switches stuck.
        // Native `_SLPSSetFrontProcessWithOptions` + `app.activate` + `AXRaise` handles full-screen transitions.
        if catalog.fullScreenSpaces.contains(dest.space) { return }
        if let displayInfo = catalog.displays.first(where: { $0.identifier == dest.display }),
           catalog.fullScreenSpaces.contains(displayInfo.currentSpace) {
            return
        }
        setCurrentSpace(cid, dest.display as CFString, dest.space)
        let deadline = ProcessInfo.processInfo.systemUptime + 0.45
        while ProcessInfo.processInfo.systemUptime < deadline {
            if SpaceCatalog().activeSpaces.contains(dest.space) { return }
            Thread.sleep(forTimeInterval: 0.03)
        }
    }

    /// Bounded, thread-safe discovery of windows residing on other Spaces that `kAXWindowsAttribute`
    /// omitted (common for Chromium/Electron apps). Only accepts live AX windows matching exact PID and CGWindowID.
    final class OtherSpaceDiscovery: @unchecked Sendable {
        static let shared = OtherSpaceDiscovery()

        private struct State {
            var targets: Set<CGWindowID>
            var nextElement: UInt64 = 0
            var limit: UInt64
            var retryAfter: TimeInterval = 0
        }

        private let lock = NSLock()
        private var states: [pid_t: State] = [:]

        func discoverMissing(pid: pid_t, known: [AXUIElement], catalog: SpaceCatalog) -> [AXUIElement] {
            guard let remoteToken = WindowServer.remoteToken,
                  let remoteElement = WindowServer.remoteElement,
                  !catalog.activeSpaces.isEmpty,
                  let server = WindowServer.list(pid: pid), !server.isEmpty else { return [] }

            let candidates = Set(server.keys.filter { catalog.isOnOtherSpace($0) })
            guard !candidates.isEmpty else {
                lock.withLock { states.removeValue(forKey: pid) }
                return []
            }
            let knownIDs = Set(known.compactMap(WindowServer.number))
            let missing = candidates.subtracting(knownIDs)
            guard !missing.isEmpty else { return [] }

            let seed = known.first ?? AXUIElementCreateApplication(pid)
            guard let original = remoteToken(seed)?.takeRetainedValue(),
                  let roundTrip = remoteElement(original)?.takeRetainedValue(),
                  CFEqual(seed, roundTrip) else { return [] }
            var token = original as Data
            if token.count == 12 {
                // Cocoa window tokens share the app's 8-byte process header followed by "ococ" + 8-byte element ID.
                token = Data(token.prefix(8)) + Data([0x6f, 0x63, 0x6f, 0x63]) + Data(repeating: 0, count: 8)
            }
            guard token.count == 20 else { return [] }

            let seedID = token.suffix(8).enumerated().reduce(UInt64(0)) { $0 | UInt64($1.element) << ($1.offset * 8) }
            let limit = min(max(seedID, 65_536) + 65_536, 1_048_576)
            let now = ProcessInfo.processInfo.systemUptime

            var state = lock.withLock { () -> State in
                if let existing = states[pid], existing.targets == candidates {
                    return existing
                }
                return State(targets: candidates, limit: limit)
            }
            guard now >= state.retryAfter else { return [] }
            if state.nextElement >= state.limit {
                state.nextElement = 0
                state.limit = limit
            }

            let deadline = now + 0.06
            let end = min(state.nextElement + 6_144, state.limit)
            var found: [AXUIElement] = []
            var remaining = missing

            while state.nextElement < end, ProcessInfo.processInfo.systemUptime < deadline, !remaining.isEmpty {
                var elementID = state.nextElement.littleEndian
                state.nextElement += 1
                withUnsafeBytes(of: &elementID) { token.replaceSubrange(12..<20, with: $0) }
                guard let element = remoteElement(token as CFData)?.takeRetainedValue() else { continue }
                AXUIElementSetMessagingTimeout(element, 0.02)
                var owner: pid_t = 0
                var role: CFTypeRef?
                guard AXUIElementGetPid(element, &owner) == .success, owner == pid,
                      AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) == .success,
                      role as? String == kAXWindowRole,
                      let id = WindowServer.number(element), remaining.remove(id) != nil else { continue }
                found.append(element)
            }

            if state.nextElement >= state.limit || remaining.isEmpty {
                state.nextElement = state.limit
                state.retryAfter = ProcessInfo.processInfo.systemUptime + 30
            }
            lock.withLock { states[pid] = state }
            return found
        }
    }
}
