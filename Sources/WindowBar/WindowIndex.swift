import AppKit
@preconcurrency import ApplicationServices

extension NSRunningApplication {
    var isWeChat: Bool {
        bundleIdentifier?.lowercased() == "com.tencent.xinwechat"
    }
}

/// Each process has its own serial queue. A slow AX provider must not hold up the bar,
/// a switch request, or observations from other processes.
@MainActor
final class WindowSource {
    private final class Lifecycle: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        private var observer: AXObserver?
        private var notifications: Set<String> = []

        var isStopped: Bool { lock.withLock { stopped } }

        func setObserver(_ token: AXObserver) {
            lock.withLock { observer = token }
        }

        func record(_ name: String) -> Bool {
            lock.withLock {
                guard !stopped else { return false }
                notifications.insert(name)
                return true
            }
        }

        func stop() -> (AXObserver?, Set<String>) {
            lock.withLock {
                guard !stopped else { return (nil, []) }
                stopped = true
                let token = observer
                let names = notifications
                observer = nil
                notifications.removeAll()
                return (token, names)
            }
        }
    }

    static var shouldTrackGeometry: Bool {
        NSScreen.screens.count > 1 || UserDefaults.standard.bool(forKey: "avoidMaximized")
    }

    let app: NSRunningApplication
    private let pid: pid_t
    private let element: AXUIElement
    private let isWeChat: Bool
    private let queue: DispatchQueue
    private let lifecycle = Lifecycle()
    private var running = false
    private var pendingWork: DispatchWorkItem?
    private var pendingDeadline: TimeInterval?
    private var trackGeometry: Bool
    private var identity: WindowIdentity
    private var destroyed = Set<AXUIElement>()
    private var lastMissing = Set<UUID>()
    private var missingRounds = 0
    private var retryGeneration = 0
    private var missedReads = 0
    private var dirty = false
    private let publish: (WindowSnapshot) -> Void
    private(set) var snapshot = WindowSnapshot(windows: [], focused: nil)

    init(_ app: NSRunningApplication, publish: @escaping (WindowSnapshot) -> Void) {
        self.app = app
        self.publish = publish
        pid = app.processIdentifier
        isWeChat = app.isWeChat
        trackGeometry = Self.shouldTrackGeometry
        identity = WindowIdentity(reopenPID: isWeChat ? pid : nil)
        element = AX.app(pid)
        queue = DispatchQueue(label: "local.windowbar.watch.\(pid)", qos: .userInitiated)
        var token: AXObserver?
        AXObserverCreate(pid, { _, target, name, context in
            guard let context else { return }
            MainActor.assumeIsolated {
                let source = Unmanaged<WindowSource>.fromOpaque(context).takeUnretainedValue()
                guard !source.lifecycle.isStopped else { return }
                let event = name as String
                let moved = event == kAXWindowMovedNotification || event == kAXWindowResizedNotification
                if event == kAXUIElementDestroyedNotification { source.destroyed.insert(target) }
                if !moved || source.trackGeometry {
                    source.refresh(delay: moved ? 0.16 : 0.025)
                }
            }
        }, &token)
        if let token {
            lifecycle.setObserver(token)
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(token), .commonModes)
            observe(token, names: [kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification,
                                   kAXWindowCreatedNotification, kAXUIElementDestroyedNotification,
                                   kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
                                   kAXTitleChangedNotification, kAXWindowMovedNotification, kAXWindowResizedNotification])
        }
        refresh(delay: 0)
    }

    deinit {
        let (token, _) = lifecycle.stop()
        if let token {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(token), .commonModes)
        }
    }

    func updateGeometryTracking(_ enabled: Bool) {
        trackGeometry = enabled
    }

    private func observe(_ token: AXObserver, names: [String], attempt: Int = 0) {
        guard !lifecycle.isStopped else { return }
        let lifecycle = self.lifecycle
        let element = self.element
        queue.async { [weak self] in
            guard !lifecycle.isStopped, let self else { return }
            let context = Unmanaged.passUnretained(self).toOpaque()
            var pending: [String] = []
            for name in names {
                guard !lifecycle.isStopped else { return }
                let result = AXObserverAddNotification(token, element, name as CFString, context)
                if result == .success {
                    if !lifecycle.record(name) {
                        AXObserverRemoveNotification(token, element, name as CFString)
                    }
                } else if result == .cannotComplete || result == .failure || result == .invalidUIElement {
                    pending.append(name)
                }
            }
            guard !pending.isEmpty, attempt < 3, !lifecycle.isStopped else { return }
            // Launch notifications can arrive before the app's AX run loop starts.
            DispatchQueue.main.asyncAfter(deadline: .now() + [0.2, 0.6, 1.5][attempt]) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.lifecycle.isStopped else { return }
                    self.observe(token, names: pending, attempt: attempt + 1)
                    self.refresh()
                }
            }
        }
    }

    func stop() {
        let (token, names) = lifecycle.stop()
        pendingWork?.cancel()
        pendingWork = nil
        pendingDeadline = nil
        if let token {
            for name in names {
                AXObserverRemoveNotification(token, element, name as CFString)
            }
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(token), .commonModes)
        }
    }

    private func retryMissedRead() {
        // Only this provider retries. An intervening AX event supersedes the timer.
        missedReads += 1
        let attempt = missedReads
        let delays = [0.2, 0.6, 1.5]
        guard attempt <= delays.count else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delays[attempt - 1]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.missedReads == attempt, !self.running, self.pendingWork == nil else { return }
                self.refresh(delay: 0)
            }
        }
    }

    func refresh(delay: TimeInterval = 0.03) {
        guard !lifecycle.isStopped else { return }
        if running { dirty = true; return }
        let target = ProcessInfo.processInfo.systemUptime + delay
        if let deadline = pendingDeadline, deadline <= target { return }
        pendingWork?.cancel()
        pendingDeadline = target
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.lifecycle.isStopped else { return }
                self.pendingWork = nil
                self.pendingDeadline = nil
                self.running = true
                self.dirty = false
                let prior = self.identity.handles
                let previous = self.snapshot
                let lifecycle = self.lifecycle
                let element = self.element
                let pid = self.pid
                let isWeChat = self.isWeChat
                self.queue.async { [weak self] in
                    guard !lifecycle.isStopped else { return }
                    let result = AX.snapshot(element, pid: pid, priorHandles: Array(prior)).map {
                        isWeChat ? WeChatWindows.filter($0, previous: previous) : $0
                    }
                    let hasMissing = result.map { !prior.isSubset(of: Set($0.windows.map(\.element))) } ?? false
                    let server = hasMissing ? WindowServer.list(pid: pid) : nil
                    var fullScreenSpaces: [CGWindowID: UInt64] = [:]
                    var displayUUIDs: [CGWindowID: String] = [:]
                    if let server, !server.isEmpty {
                        let catalog = WindowServer.SpaceCatalog()
                        for number in server.keys {
                            if let space = catalog.fullScreenSpace(for: number) {
                                fullScreenSpaces[number] = space
                                if let uuid = catalog.displayUUID(forSpace: space) {
                                    displayUUIDs[number] = uuid
                                }
                            } else if let uuid = catalog.displayUUID(for: number) {
                                displayUUIDs[number] = uuid
                            }
                        }
                    }
                    DispatchQueue.main.async { [weak self] in
                        MainActor.assumeIsolated {
                            guard let self, !self.lifecycle.isStopped else { return }
                            self.running = false
                            if result == nil { self.retryMissedRead() } else { self.missedReads = 0 }
                            // Some providers stop replying instead of returning an empty
                            // list. Don't replace a healthy window on a single timeout.
                            let unavailable = self.isWeChat &&
                                (self.snapshot.windows.isEmpty || self.missedReads >= 3)
                            if let result = result ?? (unavailable ? WindowSnapshot(windows: [], focused: nil) : nil) {
                                let snapshot = self.identity.update(result, hidden: self.app.isHidden,
                                    destroyed: self.destroyed, server: server,
                                    fullScreenSpaces: fullScreenSpaces, displayUUIDs: displayUUIDs,
                                    now: ProcessInfo.processInfo.systemUptime)
                                self.destroyed.removeAll()
                                self.retryGeneration += 1
                                let missing = self.identity.missingIDs
                                if !missing.isEmpty {
                                    if missing != self.lastMissing {
                                        self.lastMissing = missing
                                        self.missingRounds = 0
                                    }
                                    self.missingRounds += 1
                                    let retry = self.retryGeneration
                                    let delays = [0.14, 0.32, 0.6, 1.4, 2.7]
                                    if self.missingRounds <= delays.count {
                                        DispatchQueue.main.asyncAfter(deadline: .now() + delays[self.missingRounds - 1]) { [weak self] in
                                            MainActor.assumeIsolated {
                                                guard let self, self.retryGeneration == retry else { return }
                                                self.refresh(delay: 0)
                                            }
                                        }
                                    }
                                } else {
                                    self.lastMissing.removeAll()
                                    self.missingRounds = 0
                                }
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
        pendingWork = work
        if delay <= 0 {
            DispatchQueue.main.async(execute: work)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }
}

@MainActor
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
        let trackGeometry = WindowSource.shouldTrackGeometry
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
        var removed = false
        for (pid, source) in sources where !authorized || !current.contains(source.app) || source.app.isTerminated {
            source.stop()
            sources[pid] = nil
            replace(pid, with: [])
            removed = true
        }
        if authorized {
            for app in current {
                let pid = app.processIdentifier
                if let source = sources[pid] {
                    source.updateGeometryTracking(trackGeometry)
                    if rescan { source.refresh() }
                } else {
                    sources[pid] = WindowSource(app) { [weak self] snapshot in
                        self?.replace(pid, with: snapshot.windows)
                        self?.changed()
                    }
                }
            }
        }
        if different || removed { changed() }
    }

    func refresh(pid: pid_t) {
        sources[pid]?.refresh(delay: 0.01)
    }

    func stop() {
        sources.values.forEach { $0.stop() }
        sources.removeAll()
        order.removeAll()
        records.removeAll()
        apps.removeAll()
    }

    private func replace(_ pid: pid_t, with windows: [TrackedWindow]) {
        var other: [UUID] = []
        other.reserveCapacity(order.count)
        let incomingIDs = Set(windows.map(\.id))
        for id in order {
            if records[id]?.pid == pid {
                if !incomingIDs.contains(id) { records.removeValue(forKey: id) }
            } else {
                other.append(id)
            }
        }
        order = stableOrder(previous: order, incoming: other + windows.map(\.id))
        for window in windows { records[window.id] = window }
    }
}
