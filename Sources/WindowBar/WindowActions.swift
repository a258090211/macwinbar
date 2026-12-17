import AppKit
import ApplicationServices

enum WindowCommand {
    case toggle, show, minimize, close, arrange(Placement, Display), transfer(Display, Display), restore
}

struct WindowTarget {
    let window: TrackedWindow
    let app: NSRunningApplication
    var groupID: UUID? = nil
    var live: Bool { !app.isTerminated && app.processIdentifier == window.pid }
}

/// The sole writer of window attributes. Only explicit user actions enter this queue.
final class WindowActions {
    private let queue = DispatchQueue(label: "local.windowbar.commands", qos: .userInteractive)
    private let lock = NSLock()
    private var latestSelection: [UUID: UUID] = [:]
    private var previous: [UUID: CGRect] = [:]

    // Access only on queue. Never claim a window that was minimized before a group switch.
    private struct Tucked {
        let scope: UUID
        let app: NSRunningApplication
        var element: AXUIElement
        var whileHidden = false
    }
    private var tucked: [UUID: Tucked] = [:]

    // Only this serial queue owns the bookkeeping. A batch may talk to several AX providers at once.
    private var pendingHide: [UUID: UUID] = [:]
    private var hiddenApps: [NSRunningApplication: UUID] = [:]
    private var lastReveal: (time: TimeInterval, windows: Set<AXUIElement>)?
    private var fast = true
    private var preciseFocus = true
    private var lastFocus: (pid: pid_t, window: AXUIElement, time: TimeInterval)?

    func setPreciseFocus(_ enabled: Bool) {
        queue.async { self.preciseFocus = enabled }
    }

    func setFastSwitching(_ enabled: Bool) {
        queue.async { self.fast = enabled }
    }

    func resumeHidden(_ apps: [NSRunningApplication], minimized: [WindowTarget], scope: UUID) {
        queue.async { [self] in
            for app in apps where !app.isTerminated && app.isHidden { hiddenApps[app] = scope }
            for target in minimized where target.live && target.window.minimized {
                tucked[target.window.id] = Tucked(scope: scope, app: target.app, element: target.window.element,
                                                   whileHidden: target.app.isHidden)
            }
        }
    }

    func didUnhide(_ app: NSRunningApplication) {
        // Once the user has brought it back, a subsequent Command-H belongs to them.
        queue.async { [self] in
            if !app.isHidden { hiddenApps[app] = nil }
        }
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

    func selectGroup(_ members: [WindowTarget], others: [WindowTarget], scope: UUID,
                     completion: @escaping (Bool) -> Void) {
        let selection = UUID()
        lock.withLock { latestSelection[scope] = selection }
        queue.async { [self] in
            pendingHide[scope] = nil
            // Skip superseded requests that have not yet touched the desktop.
            let current = lock.withLock {
                guard latestSelection[scope] == selection else { return false }
                latestSelection[scope] = nil
                return true
            }
            guard current else {
                DispatchQueue.main.async { completion(true) }
                return
            }
            let included = Set(members.map { $0.window.element })
            let peers = others.filter { !included.contains($0.window.element) }
            let swaps = stage(members, peers: peers)
            let stagedApps = Set(swaps.map(\.app))
            guard reveal(members, staged: stagedApps, departing: swaps.filter(\.wholeApp).map(\.app)) else {
                DispatchQueue.concurrentPerform(iterations: swaps.count) { rollback(swaps[$0]) }
                DispatchQueue.main.async { completion(false) }
                return
            }
            lastReveal = (ProcessInfo.processInfo.systemUptime, included)
            for swap in swaps {
                if swap.wholeApp { hiddenApps[swap.app] = scope }
                else {
                    for target in swap.lower {
                        tucked[target.window.id] = Tucked(scope: scope, app: target.app, element: target.window.element, whileHidden: true)
                    }
                }
            }
            let keepVisible = Set(members.map { $0.window.pid })
            let remaining = peers.filter { !stagedApps.contains($0.app) }
            let unresolved = collapse(remaining, automatic: scope, keepVisible: keepVisible)
            if !unresolved.isEmpty {
                let request = UUID()
                pendingHide[scope] = request
                queue.asyncAfter(deadline: .now() + 0.12) { [self] in
                    guard pendingHide[scope] == request else { return }
                    pendingHide[scope] = nil
                    _ = collapse(unresolved, automatic: scope, keepVisible: keepVisible)
                }
            }
            DispatchQueue.main.async { completion(true) }
        }
    }

    func minimizeGroup(_ members: [WindowTarget], scope: UUID, completion: @escaping (Bool) -> Void) {
        queue.async { [self] in
            pendingHide[scope] = nil
            let success = collapse(members, automatic: nil).isEmpty
            DispatchQueue.main.async { completion(success) }
        }
    }

    /// One app can supply windows to several groups. While it is hidden, the Dock
    /// can change miniaturization state without playing a flight animation per window.
    private struct Swap {
        let app: NSRunningApplication
        let wasHidden: Bool
        let incoming: [WindowTarget]
        let lower: [WindowTarget]
        let restore: [WindowTarget]
        var wholeApp: Bool { incoming.isEmpty }
    }

    private func stage(_ members: [WindowTarget], peers: [WindowTarget]) -> [Swap] {
        guard fast, !members.isEmpty, members.allSatisfy({ $0.live && !$0.window.fullScreen }) else { return [] }
        let incoming = Dictionary(grouping: members, by: { $0.window.pid })
        let outgoing = Dictionary(grouping: peers, by: { $0.window.pid })
        let shared = Set(incoming.keys.filter { pid in
            guard let first = incoming[pid]?.first, first.app.activationPolicy == .regular else { return false }
            return outgoing[pid]?.contains { $0.groupID != first.groupID } == true
        })
        guard !shared.isEmpty else { return [] }

        let related = Set(peers.filter { shared.contains($0.window.pid) }.compactMap(\.groupID))
        let candidates = outgoing.keys.filter { pid in
            if shared.contains(pid) { return true }
            // A separate app in the departing group should vanish with the shared ones.
            return incoming[pid] == nil && outgoing[pid]?.contains {
                $0.groupID.map(related.contains) == true
            } == true
        }
        let frames = Self.visibleFrames()
        let recent = lastReveal.flatMap {
            ProcessInfo.processInfo.systemUptime - $0.time < 0.35 ? $0.windows : nil
        } ?? []
        let plans = Self.batch(Array(candidates)) { pid -> Swap? in
            let leaving = outgoing[pid] ?? []
            let arriving = incoming[pid] ?? []
            guard let app = leaving.first?.app, app.activationPolicy == .regular else { return nil }
            let plan = Self.planSwap(app, incoming: arriving, outgoing: leaving, frames: frames[pid] ?? [])
            guard plan == nil, leaving.contains(where: { recent.contains($0.window.element) }) else { return plan }
            // An immediate second click can arrive before WindowServer lists the last group.
            var retry: Swap?
            _ = Self.confirm(timeout: 0.1) {
                retry = Self.planSwap(app, incoming: arriving, outgoing: leaving, frames: Self.visibleFrames()[pid] ?? [])
                return retry != nil
            }
            return retry
        }.compactMap { $0 }
        guard plans.contains(where: { !$0.wholeApp }) else { return [] }

        // Already-hidden apps can be prepared before taking anything off screen.
        // Keep the companion apps of the outgoing group visible until the handoff.
        func prepare(_ plan: Swap) -> Bool {
            if !plan.wasHidden {
                guard setHidden(true, app: plan.app), waitForHidden(plan.app) else {
                    _ = setHidden(false, app: plan.app)
                    return false
                }
            }
            for target in plan.restore { _ = setMinimized(false, target.window.element) }
            for target in plan.lower { _ = setMinimized(true, target.window.element) }
            guard Self.confirm(timeout: 0.55, {
                plan.lower.allSatisfy { AX.bool($0.window.element, kAXMinimizedAttribute) == true } &&
                plan.restore.allSatisfy { AX.bool($0.window.element, kAXMinimizedAttribute) == false }
            }) else {
                rollback(plan)
                return false
            }
            return true
        }
        var ready = [Swap]()
        for hidden in [true, false] {
            let batch = plans.filter { !$0.wholeApp && $0.wasHidden == hidden }
            ready += zip(batch, Self.batch(batch, prepare)).compactMap { $1 ? $0 : nil }
        }
        return ready.isEmpty ? [] : ready + plans.filter(\.wholeApp)
    }

    private static func planSwap(_ app: NSRunningApplication, incoming: [WindowTarget],
                                 outgoing: [WindowTarget], frames: [CGRect]) -> Swap? {
        let owner = AX.app(app.processIdentifier)
        guard let hidden = AX.bool(owner, kAXHiddenAttribute), !hidden || !incoming.isEmpty,
              let all = AX.get(owner, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        let targets = incoming + outgoing
        let controlled = Set(targets.map { $0.window.element })
        guard controlled.isSubset(of: Set(all)) else { return nil }
        for extra in all where !controlled.contains(extra) {
            guard let info = AX.info(extra) else { return nil }
            if info.role == kAXScrollAreaRole && app.bundleIdentifier == "com.apple.finder" { continue }
            guard info.role == kAXWindowRole, info.minimized == true, !info.fullScreen else { return nil }
        }
        var lower = [WindowTarget](), restore = [WindowTarget]()
        let selected = Set(incoming.map { $0.window.element })
        for target in targets {
            let element = target.window.element
            guard target.live, let info = AX.info(element), let minimized = info.minimized,
                  info.role == kAXWindowRole, !info.fullScreen else { return nil }
            if minimized {
                if selected.contains(element) { restore.append(target) }
                continue
            }
            // Veto other displays, Spaces, sheets and panels we cannot safely touch.
            guard let rect = info.frame else { return nil }
            if hidden {
                // AppKit also reports a hidden ordinary document as AXDialog.
                guard info.subrole == kAXStandardWindowSubrole ||
                      (info.subrole == kAXDialogSubrole && AX.bool(element, kAXModalAttribute) == false)
                else { return nil }
            } else {
                guard info.subrole == kAXStandardWindowSubrole else { return nil }
                if !frames.contains(where: { matches($0, rect) }) {
                    guard let id = target.window.number, WindowServer.number(element) == id,
                          WindowServer.list(pid: target.window.pid)?[id]?.onScreen == true else { return nil }
                }
            }
            if !selected.contains(element) { lower.append(target) }
        }
        guard !lower.isEmpty || !restore.isEmpty else { return nil }
        return Swap(app: app, wasHidden: hidden, incoming: incoming, lower: lower, restore: restore)
    }

    private static func confirm(timeout: TimeInterval = 0.25, _ ready: () -> Bool) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        repeat {
            if ready() { return true }
            Thread.sleep(forTimeInterval: 0.004)
        } while ProcessInfo.processInfo.systemUptime < deadline
        return false
    }

    private func waitForHidden(_ app: NSRunningApplication) -> Bool {
        let owner = AX.app(app.processIdentifier)
        return Self.confirm { AX.bool(owner, kAXHiddenAttribute) == true }
    }

    private func rollback(_ plan: Swap) {
        if !plan.wholeApp {
            for target in plan.lower where target.live { _ = setMinimized(false, target.window.element) }
            for target in plan.restore where target.live { _ = setMinimized(true, target.window.element) }
        }
        _ = setHidden(plan.wasHidden, app: plan.app)
        if !plan.wasHidden, !plan.wholeApp {
            for target in plan.lower where target.live { _ = raise(target.window.element, restoring: true) }
        }
    }

    private func reveal(_ members: [WindowTarget], staged: Set<NSRunningApplication>,
                        departing: [NSRunningApplication]) -> Bool {
        guard let lead = members.first, members.allSatisfy({ $0.live && !$0.window.fullScreen }) else { return false }
        let apps = Set(members.map(\.app))
        let hidden = Array(apps.filter { $0.isHidden || hiddenApps[$0] != nil || staged.contains($0) })
        let outgoing = Set(departing)
        let unhidden = Self.batch(hidden + departing) { setHidden(outgoing.contains($0), app: $0) }
        for (app, ok) in zip(hidden, unhidden) where ok { hiddenApps[app] = nil }
        guard unhidden.allSatisfy({ $0 }) else { return false }

        // A provider may be busy completing an earlier minimize. Recheck that member once,
        // without replaying successful restores or activating every app.
        let minimized = Set(tucked.keys)
        let restored = Self.batch(members) { member in
            let element = member.window.element
            let needsRestore = !staged.contains(member.app) && (AX.bool(element, kAXMinimizedAttribute) ??
                (minimized.contains(member.window.id) || member.window.minimized))
            if needsRestore && !setMinimized(false, element) { return false }
            if element == lead.window.element { return true }
            return raise(element, restoring: needsRestore) || set(element, kAXMainAttribute, kCFBooleanTrue)
        }
        for (member, ok) in zip(members, restored) where ok { tucked[member.window.id] = nil }
        guard restored.allSatisfy({ $0 }) else { return false }
        return focus(lead.window.element, owner: AX.app(lead.window.pid), app: lead.app, waking: hidden.contains(lead.app))
    }

    private enum Collapse {
        case application([WindowTarget])
        case window(WindowTarget)
        case retry(WindowTarget)
    }

    // Hiding skips Dock animation only when no other visible window could be affected.
    // Finder includes the desktop scroll area in AXWindows. It is not an app window.
    private static func coversApp(_ targets: [WindowTarget]) -> Bool {
        guard let first = targets.first, first.app.activationPolicy == .regular,
              let all = AX.get(AX.app(first.window.pid), kAXWindowsAttribute) as? [AXUIElement],
              !all.isEmpty else { return false }
        let selected = Set(targets.map { $0.window.element })
        let windows = Set(all)
        guard selected.isSubset(of: windows) else { return false }
        for other in windows.subtracting(selected) {
            guard let info = AX.info(other) else { return false }
            if info.role == kAXScrollAreaRole && first.app.bundleIdentifier == "com.apple.finder" { continue }
            guard first.groupID != nil, info.role == kAXWindowRole, info.minimized == true, !info.fullScreen
            else { return false }
        }
        return true
    }

    private func collapse(_ targets: [WindowTarget], automatic scope: UUID?,
                          keepVisible: Set<pid_t> = []) -> [WindowTarget] {
        let live = targets.filter { $0.live && !$0.app.isHidden && !$0.window.fullScreen }
        guard !live.isEmpty else { return [] }
        let frames = scope == nil ? [:] : Self.visibleFrames()
        let byApp = Dictionary(grouping: live, by: { $0.window.pid })
        let useFast = fast
        let operations = Self.batch(Array(byApp.values)) { group -> [Collapse] in
            var ready: [WindowTarget] = []
            var deferred: [Collapse] = []
            for target in group {
                let window = target.window
                if scope != nil, frames[window.pid] == nil { continue }
                guard let info = AX.info(window.element), let minimized = info.minimized else {
                    deferred.append(.retry(target))
                    continue
                }
                guard !minimized, !info.fullScreen, info.role == kAXWindowRole else { continue }
                if scope != nil {
                    guard info.subrole == kAXStandardWindowSubrole else { continue }
                    guard let rect = info.frame ?? window.frame,
                          frames[window.pid]?.contains(where: { Self.matches($0, rect) }) == true else {
                        deferred.append(.retry(target))
                        continue
                    }
                }
                ready.append(target)
            }
            // Unrelated single buttons must remain independently selectable after the switch.
            let together = scope == nil || ready.count == 1 ||
                (ready.first?.groupID != nil && ready.allSatisfy { $0.groupID == ready.first?.groupID })
            if useFast, together, let first = ready.first, !keepVisible.contains(first.window.pid),
               Self.coversApp(ready) {
                return [.application(ready)]
            }
            return deferred + ready.map(Collapse.window)
        }.flatMap { $0 }
        let completed = Self.batch(operations) { operation -> Bool in
            switch operation {
            case .application(let group): return setHidden(true, app: group[0].app)
            case .window(let target): return target.live && setMinimized(true, target.window.element)
            case .retry: return false
            }
        }
        var failed: [WindowTarget] = []
        var fallback: [WindowTarget] = []
        for (operation, ok) in zip(operations, completed) {
            switch operation {
            case .application(let group):
                if ok { hiddenApps[group[0].app] = scope }
                else { fallback += group }
            case .window(let target):
                if ok { tucked[target.window.id] = scope.map { Tucked(scope: $0, app: target.app, element: target.window.element) } }
                else { failed.append(target) }
            case .retry(let target): failed.append(target)
            }
        }
        let minimized = Self.batch(fallback) { $0.live && setMinimized(true, $0.window.element) }
        for (target, ok) in zip(fallback, minimized) {
            if ok { tucked[target.window.id] = scope.map { Tucked(scope: $0, app: target.app, element: target.window.element) } }
            else { failed.append(target) }
        }
        return failed
    }

    private static func matches(_ frame: CGRect, _ rect: CGRect) -> Bool {
        abs(frame.minX - rect.minX) <= 2 && abs(frame.minY - rect.minY) <= 2
            && abs(frame.width - rect.width) <= 2 && abs(frame.height - rect.height) <= 2
    }

    /// Match only ordinary windows on the current Space. No window contents or titles are captured.
    private static func visibleFrames() -> [pid_t: [CGRect]] {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                  kCGNullWindowID) as? [[String: Any]] ?? []
        var frames: [pid_t: [CGRect]] = [:]
        for window in windows {
            guard window[kCGWindowLayer as String] as? Int == 0,
                  let pid = window[kCGWindowOwnerPID as String] as? pid_t,
                  let info = window[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: info as CFDictionary) else { continue }
            frames[pid, default: []].append(rect)
        }
        return frames
    }

    func restoreGroupWindows(scope: UUID? = nil, completion: @escaping () -> Void) {
        queue.async { [self] in
            if let scope { pendingHide[scope] = nil } else { pendingHide.removeAll() }
            let hidden = hiddenApps.compactMap { scope == nil || $1 == scope ? $0 : nil }
            let restored = Self.batch(hidden) { $0.isTerminated || setHidden(false, app: $0) }
            for (app, ok) in zip(hidden, restored) where ok { hiddenApps[app] = nil }
            let items = Array(tucked.filter { scope == nil || $0.value.scope == scope })
            let results = Self.batch(items) { _, entry in
                let element = entry.element
                if entry.app.isTerminated || AX.bool(element, kAXMinimizedAttribute) == false { return true }
                guard setMinimized(false, element) else { return false }
                if !entry.whileHidden { return true }
                // Some providers clear AXMinimized without ordering the window onto the screen.
                return Self.confirm { AX.bool(element, kAXMinimizedAttribute) == false } &&
                    raise(element, restoring: true)
            }
            for (item, ok) in zip(items, results) where ok { tucked[item.key] = nil }
            DispatchQueue.main.async { completion() }
        }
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

    func hasAvoidance(_ id: UUID) -> Bool {
        lock.withLock { fitted[id] != nil }
    }

    func fitMaximized(_ candidates: [(WindowTarget, Display)]) {
        queue.async { [self] in
            let frames = Self.visibleFrames()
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
                          WindowServer.list(pid: window.pid)?[number]?.onScreen == true else { continue }
                }
                let prior = lock.withLock { fitted[window.id] }
                let ours = prior?.fitted == rect
                if !ours { lock.withLock { fitted[window.id] = nil } }
                let original = ours ? prior!.original : rect
                guard display.coversWorkArea(original), rect != display.workArea else { continue }
                let now = ProcessInfo.processInfo.systemUptime
                if !ours, let last = lastAttempt[window.id], now - last < 4 { continue }
                lastAttempt[window.id] = now
                let fit = display.workArea
                guard move(window.element, from: rect, to: fit) else { continue }
                lock.withLock {
                    fitted[window.id] = FittedWindow(target: target, original: original, fitted: fit)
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
            hiddenApps = hiddenApps.filter { !$0.key.isTerminated }
            for window in windows where window.available && tucked[window.id] != nil {
                tucked[window.id]?.element = window.element
            }
            tucked = tucked.filter { elements.contains($0.key) && !$0.value.app.isTerminated }
        }
    }

    func canRestore(_ window: TrackedWindow) -> Bool {
        lock.withLock { previous[window.id] != nil }
    }

    func perform(_ command: WindowCommand, on window: TrackedWindow, app: NSRunningApplication,
                 completion: @escaping (Bool) -> Void) {
        queue.async { [self] in
            pendingHide.removeAll()
            let success = execute(command, on: window, app: app)
            if success { tucked[window.id] = nil }
            DispatchQueue.main.async { completion(success) }
        }
    }

    private func execute(_ command: WindowCommand, on window: TrackedWindow, app: NSRunningApplication) -> Bool {
        guard !app.isTerminated, app.processIdentifier == window.pid else { return false }
        let target = window.element
        let owner = AX.app(window.pid)
        switch command {
        case .close:
            guard let button = AX.child(target, kAXCloseButtonAttribute) else { return false }
            return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
        case .minimize:
            return setMinimized(true, target)
        case .toggle:
            // A menu or another window may have received focus since the last event.
            // An earlier focus request for another document may still be in flight.
            let siblingPending = lastFocus.map { $0.pid == window.pid && $0.window != target &&
                ProcessInfo.processInfo.systemUptime - $0.time < 0.18 } ?? false
            if !siblingPending, app.isActive, !app.isHidden, AX.child(owner, kAXFocusedWindowAttribute) == target,
               AX.bool(target, kAXMinimizedAttribute) != true {
                if fast, !window.fullScreen, Self.coversApp([WindowTarget(window: window, app: app)]), setHidden(true, app: app) {
                    hiddenApps[app] = nil
                    return true
                }
                return setMinimized(true, target)
            }
            return show(target, owner: owner, app: app)
        case .show:
            return show(target, owner: owner, app: app)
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
            guard AX.bool(target, "AXFullScreen") != true, AX.bool(target, kAXMinimizedAttribute) != true,
                  let current = AX.frame(target) else { return false }
            let frame = screen.target(placement, current: current)
            guard move(target, from: current, to: frame) else { return false }
            if frame != current {
                lock.withLock { if previous[window.id] == nil { previous[window.id] = current } }
            }
            return show(target, owner: owner, app: app)
        case .restore:
            guard let frame = lock.withLock({ previous[window.id] }), AX.bool(target, "AXFullScreen") != true,
                  AX.bool(target, kAXMinimizedAttribute) != true, let current = AX.frame(target),
                  move(target, from: current, to: frame) else { return false }
            lock.withLock { previous[window.id] = nil }
            return show(target, owner: owner, app: app)
        }
    }

    private func show(_ window: AXUIElement, owner: AXUIElement, app: NSRunningApplication) -> Bool {
        let waking = app.isHidden || hiddenApps[app] != nil
        if waking { guard setHidden(false, app: app) else { return false } }
        hiddenApps[app] = nil
        let restoring = AX.bool(window, kAXMinimizedAttribute) == true
        if restoring { guard setMinimized(false, window) else { return false } }
        return focus(window, owner: owner, app: app, waking: waking || restoring)
    }

    private func setMinimized(_ minimized: Bool, _ element: AXUIElement) -> Bool {
        let value: CFBoolean = minimized ? kCFBooleanTrue : kCFBooleanFalse
        let result = AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, value)
        if result == .success { return true }
        guard result == .cannotComplete else { return false }
        return AX.bool(element, kAXMinimizedAttribute) == minimized || set(element, kAXMinimizedAttribute, value)
    }

    private func raise(_ element: AXUIElement, restoring: Bool = false) -> Bool {
        // A native deminiaturize can keep the provider busy beyond its normal 120 ms timeout.
        // Give only that window time to acknowledge the raise. No delay on a prompt reply.
        if restoring { AXUIElementSetMessagingTimeout(element, 0.6) }
        defer { if restoring { AXUIElementSetMessagingTimeout(element, AX.windowTimeout) } }
        let action = kAXRaiseAction as CFString
        let result = AXUIElementPerformAction(element, action)
        if result == .cannotComplete && !restoring {
            return AXUIElementPerformAction(element, action) == .success
        }
        return result == .success
    }

    // NSRunningApplication.hide() can report false after successfully submitting a request.
    // Use the app's AX provider for both the write and the immediate state check.
    private func setHidden(_ hidden: Bool, app: NSRunningApplication) -> Bool {
        guard !app.isTerminated else { return false }
        let owner = AX.app(app.processIdentifier)
        let ok = set(owner, kAXHiddenAttribute, hidden ? kCFBooleanTrue : kCFBooleanFalse)
        if ok || AX.bool(owner, kAXHiddenAttribute) == hidden { return true }
        if !hidden { return app.unhide() || !app.isHidden }
        return false
    }

    private func focus(_ window: AXUIElement, owner: AXUIElement, app: NSRunningApplication, waking: Bool = false) -> Bool {
        // Let the application choose its document before the foreground switch.
        // A SkyLight-only switch can leave AppKit's key window on the previous document.
        let crossing = !app.isActive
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
        if needsPosition, needsSize, let actual = AX.frame(target), actual.origin != frame.origin {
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
