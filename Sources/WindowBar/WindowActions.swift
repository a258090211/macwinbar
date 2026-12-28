import AppKit
import ApplicationServices

enum WindowCommand {
    case toggle, show, minimize, close, arrange(Placement, Display), transfer(Display, Display), restore
}

struct WindowTarget {
    let window: TrackedWindow
    let app: NSRunningApplication
    var live: Bool { !app.isTerminated && app.processIdentifier == window.pid }
}

struct GroupResult {
    var failed = Set<UUID>()
    var stacking: [UUID] = []
    var cancelled = false
}

/// The sole writer of window attributes. Only explicit user actions enter this queue.
final class WindowActions {
    private let queue = DispatchQueue(label: "local.windowbar.commands", qos: .userInteractive)
    private let lock = NSLock()
    private let timeoutLock = NSLock()
    private var selection = UUID()
    private var previous: [UUID: CGRect] = [:]

    private var fast = true
    private var preciseFocus = true
    private var lastFocus: (pid: pid_t, window: AXUIElement, time: TimeInterval)?

    func setPreciseFocus(_ enabled: Bool) {
        queue.async { self.preciseFocus = enabled }
    }

    func setFastSwitching(_ enabled: Bool) {
        queue.async { self.fast = enabled }
    }

    func cancelSelection() {
        lock.withLock { selection = UUID() }
    }

    func drain(_ completion: @escaping () -> Void) {
        queue.async { DispatchQueue.main.async { completion() } }
    }

    private static func batch<Input, Output>(_ items: [Input], _ work: (Input) -> Output) -> [Output] {
        guard items.count > 1 else { return items.map(work) }
        let lock = NSLock()
        var results: [Output?] = Array(repeating: nil, count: items.count)
        DispatchQueue.concurrentPerform(iterations: items.count) { index in
            let value = work(items[index])
            lock.withLock { results[index] = value }
        }
        return results.map { $0! }
    }

    /// Commands carry no list of peers. A switch never needs to hide another
    /// document, and closing the bar has no group visibility state to replay.
    func group(_ command: GroupCommand, members: [WindowTarget], complete: Bool = true,
               completion: @escaping (GroupResult) -> Void) {
        let ticket = UUID()
        lock.withLock { selection = ticket }
        queue.async { [self] in
            let current = { self.lock.withLock { self.selection == ticket } }
            var result = changeGroup(command, members, complete: complete, current: current)
            result.cancelled = !current()
            DispatchQueue.main.async { completion(result) }
        }
    }

    private struct GroupMember {
        let target: WindowTarget
        let minimized: Bool
        let hidden: Bool
        var window: TrackedWindow { target.window }
    }

    private func changeGroup(_ command: GroupCommand, _ members: [WindowTarget], complete: Bool,
                             current: () -> Bool) -> GroupResult {
        var result = GroupResult()
        guard current(), !members.isEmpty else { return result }
        let surfaces = WindowServer.surfaces() ?? []
        let spaces = WindowServer.CurrentSpaces()
        var ready: [GroupMember] = []
        var focused: UUID?
        for target in members {
            let w = target.window
            guard current() else { return result }
            guard target.live, w.available, !w.reopenApplication, !w.fullScreen,
                  let info = AX.info(w.element), info.role == kAXWindowRole, !info.fullScreen,
                  let minimized = info.minimized, AX.bool(w.element, kAXModalAttribute) != true,
                  (AX.get(w.element, "AXSheets") as? [AXUIElement] ?? []).isEmpty,
                  spaces.contains(w.number) != false else {
                result.failed.insert(w.id)
                continue
            }
            let owner = AX.app(w.pid)
            let hidden = AX.bool(owner, kAXHiddenAttribute) ?? target.app.isHidden
            guard hidden || minimized || surfaces.contains(where: { $0.layer == 0 && $0.belongs(to: w) }) else {
                result.failed.insert(w.id)
                continue
            }
            if !minimized && !hidden && target.app.isActive && AX.child(owner, kAXFocusedWindowAttribute) == w.element {
                focused = w.id
            }
            ready.append(GroupMember(target: target, minimized: minimized, hidden: hidden))
        }
        let collapse = command == .minimize || (command == .toggle && complete && result.failed.isEmpty &&
            focused != nil && ready.allSatisfy { !$0.minimized && !$0.hidden } &&
            WindowServer.groupIsInFront(ready.map(\.window), surfaces: surfaces))
        guard current(), !ready.isEmpty else { return result }
        if collapse {
            var seen = Set<UUID>()
            result.stacking = surfaces.compactMap { surface in
                guard let id = ready.first(where: { surface.belongs(to: $0.window) })?.window.id,
                      seen.insert(id).inserted else { return nil }
                return id
            }
        }
        // One writer per provider. Never substitute AXHidden for AXMinimized,
        // even when every visible window of this process is a group member.
        let grouped = Dictionary(grouping: ready, by: { $0.window.pid })
        let providers = fast ? Array(grouped.values) : grouped.keys.sorted().compactMap { grouped[$0] }
        func apply(_ items: [GroupMember]) -> Set<UUID> {
            var failures = Set<UUID>()
            if !collapse, let first = items.first, items.contains(where: \.hidden) {
                guard current(), unhide(first.target.app) else { return Set(items.map { $0.window.id }) }
            }
            for member in items where member.minimized != collapse {
                let w = member.window
                guard current() else { break }
                guard member.target.live, setMinimized(collapse, w.element),
                      Self.confirm(timeout: 0.65, {
                          !current() || !member.target.live || AX.bool(w.element, kAXMinimizedAttribute) == collapse
                      }), member.target.live else { failures.insert(w.id); continue }
            }
            return failures
        }
        let responses = fast ? Self.batch(providers, apply) : providers.map(apply)
        for failed in responses { result.failed.formUnion(failed) }
        guard !collapse, current() else { return result }
        // Restore back-to-front in a deterministic order, then focus just one
        // document. A failed or withdrawn member must not block its siblings.
        let restored = ready.filter { !result.failed.contains($0.window.id) }
        guard let lead = restored.first(where: { $0.window.id == focused }) ?? restored.first else { return result }
        for member in restored.reversed() where member.window.id != lead.window.id {
            guard current() else { return result }
            let w = member.window
            if !member.target.live || !raise(w.element, restoring: member.minimized || member.hidden) {
                result.failed.insert(w.id)
            }
        }
        guard current() else { return result }
        if !lead.target.live || !focus(lead.window.element, owner: AX.app(lead.window.pid),
                                      app: lead.target.app, waking: lead.hidden || lead.minimized) {
            result.failed.insert(lead.window.id)
        }
        return result
    }

    private static func confirm(timeout: TimeInterval = 0.25, _ ready: () -> Bool) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        repeat {
            if ready() { return true }
            Thread.sleep(forTimeInterval: 0.004)
        } while ProcessInfo.processInfo.systemUptime < deadline
        return false
    }

    private static func matches(_ frame: CGRect, _ rect: CGRect) -> Bool {
        abs(frame.minX - rect.minX) <= 2 && abs(frame.minY - rect.minY) <= 2
            && abs(frame.width - rect.width) <= 2 && abs(frame.height - rect.height) <= 2
    }

    /// Match only ordinary windows on the current Space. No window contents or titles are captured.
    private static func visibleFrames() -> [pid_t: [CGRect]] {
        var frames: [pid_t: [CGRect]] = [:]
        for surface in WindowServer.surfaces() ?? [] where surface.layer == 0 {
            frames[surface.pid, default: []].append(surface.frame)
        }
        return frames
    }

    /// Only undo a resize if the window still occupies exactly the rectangle we set.
    /// A manual resize or a move relinquishes ownership immediately.
    private struct FittedWindow {
        var target: WindowTarget
        let original: CGRect
        let fitted: CGRect
    }
    private var fitted: [UUID: FittedWindow] = [:]
    private var lastAttempt: [UUID: TimeInterval] = [:]
    private var skipped: [UUID: (frame: CGRect, target: CGRect)] = [:]

    func hasAvoidance(_ id: UUID) -> Bool {
        lock.withLock { fitted[id] != nil }
    }

    func fitMaximized(_ candidates: [(WindowTarget, Display)]) {
        queue.async { [self] in
            let frames = Self.visibleFrames()
            var serverByPID: [pid_t: [CGWindowID: WindowServer.Window]]?
            var fetchedServer = false
            func serverWindows(for pid: pid_t) -> [CGWindowID: WindowServer.Window]? {
                if !fetchedServer {
                    fetchedServer = true
                    serverByPID = WindowServer.listByPID()
                }
                return serverByPID?[pid]
            }
            for (target, display) in candidates {
                let window = target.window
                guard target.live, !target.app.isHidden, !window.minimized, !window.fullScreen,
                      !CGEventSource.buttonState(.combinedSessionState, button: .left),
                      let live = AX.info(window.element), let rect = live.frame, rect == window.frame,
                      live.subrole == kAXStandardWindowSubrole, live.minimized == false, !live.fullScreen else { continue }
                // Immediately after zooming the compositor can still report the previous
                // rectangle. Match the exact on-screen ID when the geometry lags.
                if frames[window.pid]?.contains(where: { Self.matches($0, rect) }) != true {
                    guard let number = window.number, WindowServer.number(window.element) == number,
                          serverWindows(for: window.pid)?[number]?.onScreen == true else { continue }
                }
                let prior = lock.withLock { fitted[window.id] }
                let ours = prior?.fitted == rect
                if !ours { lock.withLock { fitted[window.id] = nil } }
                let original = ours ? prior!.original : rect
                let fit = display.workArea
                guard display.coversWorkArea(original), rect != fit else { continue }
                if let skip = skipped[window.id] {
                    if skip.frame == rect && skip.target == fit { continue }
                    skipped[window.id] = nil
                }
                let now = ProcessInfo.processInfo.systemUptime
                if !ours, let last = lastAttempt[window.id], now - last < 4 { continue }
                lastAttempt[window.id] = now
                guard move(window.element, from: rect, to: fit) else { continue }
                guard let actual = AX.frame(window.element) else { continue }
                if Self.matches(actual, rect) {
                    skipped[window.id] = (actual, fit)
                    continue
                }
                if !Self.matches(actual, fit) {
                    skipped[window.id] = (actual, fit)
                }
                lock.withLock {
                    fitted[window.id] = FittedWindow(target: target, original: original, fitted: actual)
                }
            }
        }
    }

    func restoreAvoidance() {
        queue.async { [self] in
            let previous = lock.withLock {
                defer { fitted.removeAll() }
                return Array(fitted.values)
            }
            lastAttempt.removeAll()
            skipped.removeAll()
            for record in previous {
                let target = record.target
                guard target.live, let info = AX.info(target.window.element), !info.fullScreen,
                      info.minimized == false, info.frame == record.fitted else { continue }
                _ = move(target.window.element, from: record.fitted, to: record.original)
            }
        }
    }

    func discardClosed(keeping windows: [TrackedWindow]) {
        let elements = Set(windows.map(\.id))
        lock.withLock {
            previous = previous.filter { elements.contains($0.key) }
            fitted = fitted.filter { elements.contains($0.key) }
            for window in windows where window.available {
                guard let item = fitted[window.id], item.target.window.element != window.element else { continue }
                fitted[window.id]?.target = WindowTarget(window: window, app: item.target.app)
            }
        }
        queue.async { [self] in
            lastAttempt = lastAttempt.filter { elements.contains($0.key) }
            skipped = skipped.filter { elements.contains($0.key) }
        }
    }

    func canRestore(_ window: TrackedWindow) -> Bool {
        lock.withLock { previous[window.id] != nil }
    }

    func perform(_ command: WindowCommand, on window: TrackedWindow, app: NSRunningApplication,
                 completion: @escaping (Bool) -> Void) {
        cancelSelection()
        queue.async { [self] in
            let success = execute(command, on: window, app: app)
            DispatchQueue.main.async { completion(success) }
        }
    }

    private func execute(_ command: WindowCommand, on window: TrackedWindow, app: NSRunningApplication) -> Bool {
        guard !app.isTerminated, app.processIdentifier == window.pid else { return false }
        let target = window.element
        let owner = AX.app(window.pid)
        let isFullScreen = window.fullScreen || AX.bool(target, "AXFullScreen") == true
        switch command {
        case .close:
            guard let button = AX.child(target, kAXCloseButtonAttribute) else { return false }
            AX.setTimeout(button)
            return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
        case .minimize:
            guard !isFullScreen else { return false }
            return setMinimized(true, target)
        case .toggle:
            // macOS native full-screen windows cannot be minimized; clicking always switches to them.
            if isFullScreen {
                return show(target, owner: owner, app: app, fullScreen: true, windowNumber: window.number)
            }
            // A menu or another window may have received focus since the last event.
            // An earlier focus request for another document may still be in flight.
            let siblingPending = lastFocus.map { $0.pid == window.pid && $0.window != target &&
                ProcessInfo.processInfo.systemUptime - $0.time < 0.18 } ?? false
            if !siblingPending, app.isActive, !app.isHidden, AX.child(owner, kAXFocusedWindowAttribute) == target,
               AX.bool(target, kAXMinimizedAttribute) != true {
                return setMinimized(true, target)
            }
            return show(target, owner: owner, app: app)
        case .show:
            return show(target, owner: owner, app: app, fullScreen: isFullScreen, windowNumber: window.number)
        case let .transfer(source, destination):
            guard let info = AX.info(target), info.minimized == false, !info.fullScreen, let current = info.frame,
                  let expected = window.frame, Self.matches(current, expected), !app.isHidden else { return false }
            let frame = destination.transfer(current, from: source)
            guard move(target, from: current, to: frame) else { return false }
            lock.withLock {
                if previous[window.id] == nil { previous[window.id] = current }
                fitted[window.id] = nil
            }
            return true
        case let .arrange(placement, screen):
            guard let info = AX.info(target), !info.fullScreen, info.minimized != true,
                  let current = info.frame else { return false }
            let frame = screen.target(placement, current: current)
            guard move(target, from: current, to: frame) else { return false }
            lock.withLock {
                if frame != current, previous[window.id] == nil { previous[window.id] = current }
                fitted[window.id] = nil
            }
            return show(target, owner: owner, app: app)
        case .restore:
            guard let frame = lock.withLock({ previous[window.id] }),
                  let info = AX.info(target), !info.fullScreen, info.minimized != true,
                  let current = info.frame,
                  move(target, from: current, to: frame) else { return false }
            lock.withLock {
                previous[window.id] = nil
                fitted[window.id] = nil
            }
            return show(target, owner: owner, app: app)
        }
    }

    private func show(_ window: AXUIElement, owner: AXUIElement, app: NSRunningApplication,
                      fullScreen: Bool = false, windowNumber: CGWindowID? = nil) -> Bool {
        let waking = app.isHidden || AX.bool(owner, kAXHiddenAttribute) == true
        if waking { guard unhide(app) else { return false } }
        let restoring = !fullScreen && AX.bool(window, kAXMinimizedAttribute) == true
        if restoring { guard setMinimized(false, window) else { return false } }
        return focus(window, owner: owner, app: app, waking: waking || restoring,
                     fullScreen: fullScreen, windowNumber: windowNumber)
    }

    private func setMinimized(_ minimized: Bool, _ element: AXUIElement) -> Bool {
        let value: CFBoolean = minimized ? kCFBooleanTrue : kCFBooleanFalse
        let result = AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, value)
        if result == .success { return true }
        guard result == .cannotComplete else { return false }
        return AX.bool(element, kAXMinimizedAttribute) == minimized || set(element, kAXMinimizedAttribute, value)
    }

    private func raise(_ element: AXUIElement, restoring: Bool = false) -> Bool {
        dispatchPrecondition(condition: .onQueue(queue))
        // A native deminiaturize can keep the provider busy beyond its normal 120 ms timeout.
        // Give only that window time to acknowledge the raise. No delay on a prompt reply.
        // Guard the temporary timeout bump with timeoutLock (separate from main-thread `lock`).
        let action = kAXRaiseAction as CFString
        let perform = { AXUIElementPerformAction(element, action) }
        let result: AXError
        if restoring {
            result = timeoutLock.withLock {
                AX.setTimeout(element, 0.6)
                defer { AX.setTimeout(element, AX.windowTimeout) }
                return perform()
            }
        } else {
            result = perform()
        }
        if result == .cannotComplete && !restoring {
            return perform() == .success
        }
        return result == .success
    }

    private func unhide(_ app: NSRunningApplication) -> Bool {
        guard !app.isTerminated else { return false }
        let owner = AX.app(app.processIdentifier)
        if set(owner, kAXHiddenAttribute, kCFBooleanFalse) || AX.bool(owner, kAXHiddenAttribute) == false { return true }
        return app.unhide() || !app.isHidden
    }

    private func focus(_ window: AXUIElement, owner: AXUIElement, app: NSRunningApplication,
                       waking: Bool = false, fullScreen: Bool = false, windowNumber: CGWindowID? = nil) -> Bool {
        let targetID = windowNumber ?? WindowServer.number(window)
        let crossing = !app.isActive
        if fullScreen {
            // Bring the exact full-screen window ID forward first so Dock animates to its Space
            // even when the same app also owns a window on the current desktop Space.
            let brought = targetID.map { WindowServer.bringForward(windowID: $0, pid: app.processIdentifier, app: app) } ?? false
            let main = set(window, kAXMainAttribute, kCFBooleanTrue)
            let raised = raise(window, restoring: waking)
            if crossing || !app.isActive {
                _ = app.activate(options: [])
                if !Self.confirm(timeout: 0.09, { AX.bool(owner, kAXFrontmostAttribute) == true }) {
                    _ = set(owner, kAXFrontmostAttribute, kCFBooleanTrue)
                }
            }
            if AX.child(owner, kAXFocusedWindowAttribute) != window {
                _ = set(window, kAXMainAttribute, kCFBooleanTrue)
                _ = raise(window, restoring: waking)
            }
            guard brought || raised || main || app.isActive else { return false }
            lastFocus = (app.processIdentifier, window, ProcessInfo.processInfo.systemUptime)
            return true
        }
        // If the target window lives on another desktop Space, switch to that Space explicitly and
        // wait briefly for the transition to settle before raising and focusing.
        WindowServer.ensureCurrentSpace(for: targetID)
        // Let the application choose its document before the foreground switch.
        // A SkyLight-only switch can leave AppKit's key window on the previous document.
        let main = set(window, kAXMainAttribute, kCFBooleanTrue)
        let raised = raise(window, restoring: waking)
        guard raised || main else { return false }
        if crossing {
            if !app.activate(options: []), !set(owner, kAXFrontmostAttribute, kCFBooleanTrue) { return false }
            let front = Self.confirm(timeout: 0.09) { AX.bool(owner, kAXFrontmostAttribute) == true }
            if !front { _ = set(owner, kAXFrontmostAttribute, kCFBooleanTrue) }
            // Only reinforce a confirmed foreground handoff. Never race an unhide
            // or a native restore, and never synthesize a click in a document.
            if preciseFocus && !waking && front { _ = WindowServer.bringForward(window, app: app) }
            if AX.child(owner, kAXFocusedWindowAttribute) != window {
                _ = set(window, kAXMainAttribute, kCFBooleanTrue)
                _ = raise(window, restoring: waking)
            }
        }
        lastFocus = (app.processIdentifier, window, ProcessInfo.processInfo.systemUptime)
        return true
    }

    private func move(_ target: AXUIElement, from current: CGRect, to frame: CGRect) -> Bool {
        func writable(_ attribute: String) -> Bool {
            var settable = DarwinBoolean(false)
            return AXUIElementIsAttributeSettable(target, attribute as CFString, &settable) == .success
                && settable.boolValue
        }
        let needsSize = current.size != frame.size
        let needsPosition = current.origin != frame.origin
        guard (!needsSize || writable(kAXSizeAttribute)), (!needsPosition || writable(kAXPositionAttribute))
        else { return false }

        func position(_ point: CGPoint) -> Bool {
            var value = point
            guard let location = AXValueCreate(.cgPoint, &value) else { return false }
            return set(target, kAXPositionAttribute, location)
        }
        func resize(_ size: CGSize) -> Bool {
            var value = size
            guard let dimensions = AXValueCreate(.cgSize, &value) else { return false }
            return set(target, kAXSizeAttribute, dimensions)
        }

        // Shrink first when necessary, so the previous width cannot push the origin back onscreen.
        let shrinkFirst = needsSize && frame.width <= current.width && frame.height <= current.height
        if shrinkFirst, !resize(frame.size) { return false }
        if needsPosition, !position(frame.origin) {
            if shrinkFirst { _ = resize(current.size) }
            return false
        }
        if needsSize && !shrinkFirst, !resize(frame.size) {
            if needsPosition { _ = position(current.origin) }
            return false
        }
        if needsPosition, needsSize, let actual = AX.frame(target),
           abs(actual.origin.x - frame.origin.x) > 1 || abs(actual.origin.y - frame.origin.y) > 1 {
            // A few providers clamp a growing window before the new dimensions take effect.
            if !position(frame.origin) {
                _ = resize(current.size)
                _ = position(current.origin)
                return false
            }
        }
        return true
    }

    private func set(_ element: AXUIElement, _ key: String, _ value: CFTypeRef) -> Bool {
        AXUIElementSetAttributeValue(element, key as CFString, value) == .success
    }
}

/// A split remembers the pre-gesture frames independently of each window's
/// single-window undo history. Never claim another app's newer position.
struct SplitMove {
    let target: WindowTarget
    let from: CGRect
    let to: CGRect
    var original: CGRect? = nil
}

enum SplitResult: Equatable {
    case applied
    case limited(index: Int, width: CGFloat)
    case minimumHeight(index: Int, height: CGFloat)
    case stale
    case failed
}

extension WindowActions {
    static func splitFrame(_ target: WindowTarget) -> CGRect? {
        let w = target.window
        guard target.live, !target.app.isHidden, w.available, !w.reopenApplication,
              let info = AX.info(w.element), info.role == kAXWindowRole,
              info.subrole == kAXStandardWindowSubrole, info.minimized == false, !info.fullScreen,
              let frame = info.frame else { return nil }
        for name in [kAXPositionAttribute, kAXSizeAttribute] {
            var writable = DarwinBoolean(false)
            guard AXUIElementIsAttributeSettable(w.element, name as CFString, &writable) == .success,
                  writable.boolValue else { return nil }
        }
        return frame
    }

    /// Filter slow or fixed-size providers off the UI and window command queues.
    func splitCandidates(_ targets: [WindowTarget], completion: @escaping ([UUID]) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let eligible = Self.batch(targets) { target in
                Self.splitFrame(target) != nil
            }
            let result = zip(targets, eligible).compactMap { $1 ? $0.window.id : nil }
            DispatchQueue.main.async { completion(result) }
        }
    }

    @MainActor
    func placeSplit(_ moves: [SplitMove], focus: UUID? = nil, restoring: Bool = false, raisePeers: Bool = false,
                    completion: @escaping (SplitResult) -> Void) {
        // The AppKit thread owns the divider's pending window transaction.
        // Asking the command queue for a CG window list while moving a panel
        // can block it behind that same transaction for hundreds of ms.
        guard let surfaces = WindowServer.surfaces(), moves.allSatisfy({ move in
            surfaces.contains { $0.layer == 0 && $0.belongs(to: move.target.window) }
        }) else {
            DispatchQueue.main.async { completion(.stale) }
            return
        }
        enqueueSplit(moves, focus: focus, restoring: restoring, raisePeers: raisePeers, completion: completion)
    }

    private func enqueueSplit(_ moves: [SplitMove], focus: UUID?, restoring: Bool, raisePeers: Bool,
                              completion: @escaping (SplitResult) -> Void) {
        cancelSelection()
        queue.async { [self] in
            let result = applySplit(moves, restoring: restoring)
            if result == .applied, let chosen = moves.first(where: { $0.target.window.id == focus })?.target {
                if raisePeers {
                    for move in moves where move.target.window.id != focus {
                        let peer = move.target
                        guard peer.live, !peer.app.isHidden, AX.bool(peer.window.element, kAXMinimizedAttribute) == false else { continue }
                        _ = raise(peer.window.element)
                    }
                }
                _ = show(chosen.window.element, owner: AX.app(chosen.window.pid), app: chosen.app)
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    private func applySplit(_ moves: [SplitMove], restoring: Bool) -> SplitResult {
        guard !moves.isEmpty, Set(moves.map { $0.target.window.id }).count == moves.count else { return .stale }
        for item in moves {
            guard let frame = Self.splitFrame(item.target), SplitLayout.close(frame, item.from),
                  item.to.width > 0, item.to.height > 0 else { return .stale }
        }

        var changed: [(SplitMove, CGRect)] = []
        func rollback(_ result: SplitResult) -> SplitResult {
            for (item, written) in changed.reversed() {
                let element = item.target.window.element
                guard item.target.live, let now = AX.frame(element), SplitLayout.close(now, written) else { continue }
                _ = move(element, from: now, to: item.from)
            }
            return result
        }
        // Shrink first along either axis, before the adjacent window grows.
        func areaChange(_ i: Int) -> CGFloat {
            let move = moves[i]
            return move.to.width * move.to.height - move.from.width * move.from.height
        }
        let order = moves.indices.sorted { areaChange($0) < areaChange($1) }
        for index in order {
            let item = moves[index]
            let element = item.target.window.element
            guard let before = AX.frame(element), SplitLayout.close(before, item.from) else { return rollback(.stale) }
            if before == item.to { continue }
            let ok = move(element, from: before, to: item.to)
            guard let actual = AX.frame(element) else { return rollback(.failed) }
            if !SplitLayout.close(actual, before, tolerance: 0) { changed.append((item, actual)) }
            guard ok, SplitLayout.close(actual, item.to) else {
                if ok, actual.width > item.to.width + 2 {
                    return rollback(.limited(index: index, width: actual.width))
                }
                if ok, actual.height > item.to.height + 2 {
                    return rollback(.minimumHeight(index: index, height: actual.height))
                }
                return rollback(.failed)
            }
        }
        lock.withLock {
            for item in moves {
                let key = item.target.window.id
                fitted[key] = nil
                if restoring {
                    if let old = previous[key], SplitLayout.close(item.to, old) { previous[key] = nil }
                } else if let rect = item.original, previous[key] == nil { previous[key] = rect }
            }
        }
        return .applied
    }
}
