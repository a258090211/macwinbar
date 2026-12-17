import AppKit
import ApplicationServices

extension NSRunningApplication {
    var isWeChat: Bool {
        bundleIdentifier?.lowercased() == "com.tencent.xinwechat"
    }
}

/// Each process has its own serial queue. A slow AX provider must not hold up the bar,
/// a switch request, or observations from other processes.
final class WindowSource {
    let app: NSRunningApplication
    private let pid: pid_t
    private let element: AXUIElement
    private let isWeChat: Bool
    private let queue: DispatchQueue
    private var observer: AXObserver?
    private var scheduled = false
    private var identity: WindowIdentity
    private var destroyed = Set<AXUIElement>()
    private var missingRounds = 0
    private var retryGeneration = 0
    private var missedReads = 0
    private var dirty = false
    private var stopped = false
    private let publish: (WindowSnapshot) -> Void
    private(set) var snapshot = WindowSnapshot(windows: [], focused: nil)

    init(_ app: NSRunningApplication, publish: @escaping (WindowSnapshot) -> Void) {
        self.app = app
        self.publish = publish
        pid = app.processIdentifier
        isWeChat = app.isWeChat
        identity = WindowIdentity(reopenPID: isWeChat ? pid : nil)
        element = AX.app(pid)
        queue = DispatchQueue(label: "local.windowbar.watch.\(pid)", qos: .userInitiated)
        var token: AXObserver?
        AXObserverCreate(pid, { _, target, name, context in
            guard let context else { return }
            let source = Unmanaged<WindowSource>.fromOpaque(context).takeUnretainedValue()
            let moved = name as String == kAXWindowMovedNotification || name as String == kAXWindowResizedNotification
            if name as String == kAXUIElementDestroyedNotification { source.destroyed.insert(target) }
            if !moved || NSScreen.screens.count > 1 || UserDefaults.standard.bool(forKey: "avoidMaximized") {
                source.refresh(delay: moved ? 0.16 : 0.025)
            }
        }, &token)
        observer = token
        if let token {
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(token), .commonModes)
            observe(token, names: [kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification,
                                   kAXWindowCreatedNotification, kAXUIElementDestroyedNotification,
                                   kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
                                   kAXTitleChangedNotification, kAXWindowMovedNotification, kAXWindowResizedNotification])
        }
        refresh(delay: 0)
    }

    private func observe(_ token: AXObserver, names: [String], attempt: Int = 0) {
        queue.async { [self] in
            let context = Unmanaged.passUnretained(self).toOpaque()
            let pending = names.filter { name in
                let result = AXObserverAddNotification(token, element, name as CFString, context)
                return result == .cannotComplete || result == .failure || result == .invalidUIElement
            }
            guard !pending.isEmpty, attempt < 3 else { return }
            // Launch notifications can arrive before the app's AX run loop starts.
            DispatchQueue.main.asyncAfter(deadline: .now() + [0.2, 0.6, 1.5][attempt]) { [weak self] in
                guard let self, !self.stopped else { return }
                self.observe(token, names: pending, attempt: attempt + 1)
                self.refresh()
            }
        }
    }

    func stop() {
        stopped = true
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
    }

    private func retryMissedRead() {
        // Only this provider retries. An intervening AX event supersedes the timer.
        missedReads += 1
        let attempt = missedReads
        let delays = [0.2, 0.6, 1.5]
        guard attempt <= delays.count else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delays[attempt - 1]) { [weak self] in
            guard let self, self.missedReads == attempt, !self.scheduled else { return }
            self.refresh(delay: 0)
        }
    }

    func refresh(delay: TimeInterval = 0.03) {
        guard !stopped else { return }
        if scheduled { dirty = true; return }
        scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, !self.stopped else { return }
            self.dirty = false
            let prior = self.identity.handles
            let previous = self.snapshot
            self.queue.async {
                let result = AX.snapshot(self.element, pid: self.pid, readControls: self.isWeChat).map {
                    self.isWeChat ? WeChatWindows.filter($0, previous: previous) : $0
                }
                let hasMissing = result.map { !prior.isSubset(of: Set($0.windows.map(\.element))) } ?? false
                let server = hasMissing ? WindowServer.list(pid: self.pid) : nil
                DispatchQueue.main.async {
                    guard !self.stopped else { return }
                    self.scheduled = false
                    if result == nil { self.retryMissedRead() } else { self.missedReads = 0 }
                    // Some providers stop replying instead of returning an empty
                    // list. Don't replace a healthy window on a single timeout.
                    let unavailable = self.isWeChat &&
                        (self.snapshot.windows.isEmpty || self.missedReads >= 3)
                    if let result = result ?? (unavailable ? WindowSnapshot(windows: [], focused: nil) : nil) {
                        let snapshot = self.identity.update(result, hidden: self.app.isHidden,
                            destroyed: self.destroyed, server: server, now: ProcessInfo.processInfo.systemUptime)
                        self.destroyed.removeAll()
                        self.retryGeneration += 1
                        if self.identity.needsConfirmation {
                            self.missingRounds += 1
                            let retry = self.retryGeneration
                            let delays = [0.14, 0.32, 0.6, 1.4, 2.7]
                            if self.missingRounds <= delays.count {
                                DispatchQueue.main.asyncAfter(deadline: .now() + delays[self.missingRounds - 1]) { [weak self = self] in
                                    guard let self, self.retryGeneration == retry else { return }
                                    self.refresh(delay: 0)
                                }
                            }
                        } else { self.missingRounds = 0 }
                        if self.snapshot != snapshot {
                            self.snapshot = snapshot
                            self.publish(snapshot)
                        }
                    }
                    if self.dirty { self.refresh() }
                }
            }
        }
    }
}

final class WindowIndex {
    private var sources: [pid_t: WindowSource] = [:]
    private var order: [UUID] = []
    private var records: [UUID: TrackedWindow] = [:]
    private(set) var apps: [NSRunningApplication] = []
    private(set) var trusted = false
    var changed: () -> Void = {}
    var windows: [TrackedWindow] { order.compactMap { records[$0] } }

    var focused: AXUIElement? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        return sources[pid]?.snapshot.focused
    }

    func reconcile(rescan: Bool = false) {
        let workspace = NSWorkspace.shared
        let authorized = AXIsProcessTrusted()
        var current = workspace.runningApplications.filter {
            ($0.activationPolicy == .regular || ($0.activationPolicy == .accessory && $0.isWeChat))
                && !$0.isTerminated && $0 != .current
        }
        // A policy transition can temporarily omit a running app from the
        // workspace list. Retain the same process, never a reused PID.
        for app in apps where app.isWeChat && !app.isTerminated &&
            !current.contains(where: { $0.processIdentifier == app.processIdentifier }) {
            current.append(app)
        }
        let different = current != apps || authorized != trusted
        apps = current
        trusted = authorized
        for (pid, source) in sources where !authorized || !current.contains(source.app) || source.app.isTerminated {
            source.stop()
            sources[pid] = nil
            replace(pid, with: [])
        }
        if authorized {
            for app in current {
                let pid = app.processIdentifier
                if let source = sources[pid] {
                    if rescan { source.refresh() }
                } else {
                    sources[pid] = WindowSource(app) { [weak self] snapshot in
                        self?.replace(pid, with: snapshot.windows)
                        self?.changed()
                    }
                }
            }
        }
        if different { changed() }
    }

    func refresh(pid: pid_t) {
        sources[pid]?.refresh(delay: 0.01)
    }

    func stop() {
        sources.values.forEach { $0.stop() }
        sources.removeAll()
    }

    private func replace(_ pid: pid_t, with windows: [TrackedWindow]) {
        let other = order.filter { records[$0]?.pid != pid }
        let incoming = other + windows.map(\.id)
        order = stableOrder(previous: order, incoming: incoming)
        records = records.filter { $0.value.pid != pid }
        for window in windows { records[window.id] = window }
    }
}
