import AppKit
@preconcurrency import ApplicationServices

/// Exact unread reading from LaunchServices, Dock AXStatusLabel, messaging menu-bar extra, or window title.
struct BadgeReading: Equatable, Sendable {
    let rawCount: Int?
    let symbol: String
    let isCapped: Bool

    init(rawCount: Int, symbol: String? = nil, isCapped: Bool = false) {
        self.rawCount = rawCount
        self.symbol = symbol ?? String(rawCount)
        self.isCapped = isCapped
    }

    init(symbol: String, isCapped: Bool = false) {
        self.rawCount = nil
        self.symbol = symbol
        self.isCapped = isCapped
    }
}

struct UnreadDelta: Equatable, Sendable {
    var newCount: Int = 0
    var hasNewDot: Bool = false
    var totalCount: Int? = nil
    var totalIsCapped: Bool = false

    var hasNew: Bool { newCount > 0 || hasNewDot }

    var badgeText: String? {
        if newCount > 0 { return newCount > 99 ? "+99" : "+\(newCount)" }
        if hasNewDot { return "新" }
        return nil
    }
}

/// Pure, unit-testable state machine separating existing unread (baseline) from newly arrived unread (+N).
struct UnreadTracker: Equatable, Sendable {
    private(set) var initialized = false
    private(set) var baselines: [String: BadgeReading] = [:]
    private(set) var current: [String: BadgeReading] = [:]
    private(set) var notificationIncrements: [String: Int] = [:]
    private(set) var deltas: [String: UnreadDelta] = [:]

    /// Process a fresh snapshot of all currently reported badges.
    /// - Parameters:
    ///   - incoming: Map of canonical app key -> BadgeReading.
    ///   - activeKeys: Keys belonging to the currently frontmost application (never alert while user is viewing it).
    ///   - newlyLaunchedKeys: Keys for apps launched within the last few seconds (initial badge is baseline, not new).
    mutating func update(incoming: [String: BadgeReading], activeKeys: Set<String> = [], newlyLaunchedKeys: Set<String> = []) {
        if !initialized {
            initialized = true
            baselines = incoming
            current = incoming
            notificationIncrements = [:]
            deltas = [:]
            return
        }

        let allKeys = Set(baselines.keys)
            .union(current.keys)
            .union(incoming.keys)
            .union(notificationIncrements.keys)
        var nextDeltas: [String: UnreadDelta] = [:]

        for key in allKeys {
            let reading = incoming[key]

            // While the user is actively viewing the app, or right after launch while old badges load,
            // anchor baseline silently so we never false-alert.
            if activeKeys.contains(key) {
                if let reading {
                    baselines[key] = reading
                } else {
                    baselines.removeValue(forKey: key)
                }
                notificationIncrements.removeValue(forKey: key)
                continue
            }

            if newlyLaunchedKeys.contains(key), baselines[key] == nil, current[key] == nil {
                if let reading {
                    baselines[key] = reading
                }
                notificationIncrements.removeValue(forKey: key)
                continue
            }

            guard let reading else {
                if baselines[key] != nil || current[key] != nil {
                    // App cleared all unread (e.g. read on phone or in app): reset baseline and notification count.
                    baselines.removeValue(forKey: key)
                    notificationIncrements.removeValue(forKey: key)
                } else if let notif = notificationIncrements[key], notif > 0 {
                    // App has no Dock/LS badge at all (e.g. Dock badge disabled), preserve live banner count.
                    nextDeltas[key] = UnreadDelta(newCount: notif, hasNewDot: false, totalCount: nil, totalIsCapped: false)
                }
                continue
            }

            var badgeNewCount = 0
            var badgeHasNewDot = false
            let prev = current[key]
            let base = baselines[key]

            if let count = reading.rawCount {
                if let base {
                    if let baseCount = base.rawCount {
                        if !reading.isCapped, let prevCount = prev?.rawCount, count < prevCount {
                            // Unread dropped compared to last reading (e.g. read on phone).
                            if count <= baseCount {
                                notificationIncrements.removeValue(forKey: key)
                            } else if let notif = notificationIncrements[key] {
                                let reduced = max(0, notif - (prevCount - count))
                                if reduced > 0 {
                                    notificationIncrements[key] = reduced
                                } else {
                                    notificationIncrements.removeValue(forKey: key)
                                }
                            }
                        }

                        if count < baseCount {
                            // Unread dropped below baseline: lower baseline so next +1 is caught.
                            baselines[key] = reading
                            notificationIncrements.removeValue(forKey: key)
                        } else if count > baseCount {
                            badgeNewCount = count - baseCount
                        } else if reading.isCapped && !base.isCapped {
                            // Transitioned from exact 99 to capped 99+.
                            badgeHasNewDot = true
                        }
                    } else if base.isCapped && !reading.isCapped {
                        // Dropped from capped "..." (>99) down to an exact number (e.g. read on phone to 85).
                        baselines[key] = reading
                        notificationIncrements.removeValue(forKey: key)
                    } else if !base.isCapped {
                        // Upgraded from muted red dot ("•") to an unmuted numeric count.
                        badgeNewCount = count
                    }
                } else {
                    badgeNewCount = count
                }
            } else {
                // Non-numeric badge (e.g. "•" or "..."):
                // Alert if newly appeared, or if transitioning from an uncapped reading (e.g. 99) into capped overflow ("...").
                if base == nil || (reading.isCapped && !(base?.isCapped ?? false)) {
                    badgeHasNewDot = true
                }
            }

            let notifCount = notificationIncrements[key] ?? 0
            let effectiveCount = max(badgeNewCount, notifCount)
            if effectiveCount > 0 || badgeHasNewDot {
                nextDeltas[key] = UnreadDelta(
                    newCount: effectiveCount,
                    hasNewDot: effectiveCount == 0 && badgeHasNewDot,
                    totalCount: reading.rawCount,
                    totalIsCapped: reading.isCapped
                )
            }
        }

        current = incoming
        deltas = nextDeltas
    }

    /// Record a live background notification banner arrival (crucial when Dock/LS badge is already capped at "..." or "99+").
    mutating func recordNotification(for keys: Set<String>, activeKeys: Set<String> = []) {
        guard initialized, !keys.isEmpty, keys.isDisjoint(with: activeKeys) else { return }
        for key in keys {
            let nextNotif = (notificationIncrements[key] ?? 0) + 1
            notificationIncrements[key] = nextNotif
            let existing = deltas[key]
            let reading = current[key]
            let effectiveCount = max(existing?.newCount ?? 0, nextNotif)
            deltas[key] = UnreadDelta(
                newCount: effectiveCount,
                hasNewDot: false,
                totalCount: existing?.totalCount ?? reading?.rawCount,
                totalIsCapped: existing?.totalIsCapped ?? reading?.isCapped ?? false
            )
        }
    }

    /// Re-anchor baseline for the given app keys (called when the user activates/switches to the app).
    mutating func markSeen(_ keys: Set<String>) {
        for key in keys {
            if let reading = current[key] {
                baselines[key] = reading
            } else {
                baselines.removeValue(forKey: key)
            }
            notificationIncrements.removeValue(forKey: key)
            deltas.removeValue(forKey: key)
        }
    }

    func delta(for keys: [String]) -> UnreadDelta? {
        var best: UnreadDelta?
        for key in keys {
            guard let d = deltas[key], d.hasNew else { continue }
            guard let currentBest = best else {
                best = d
                continue
            }
            if d.newCount > currentBest.newCount || (d.newCount == currentBest.newCount && d.hasNewDot && !currentBest.hasNewDot) {
                best = d
            }
        }
        return best
    }

    func total(for keys: [String]) -> Int? {
        for key in keys {
            if let c = current[key]?.rawCount { return c }
        }
        return nil
    }

    func currentReading(for keys: [String]) -> BadgeReading? {
        var fallback: BadgeReading?
        for key in keys {
            guard let reading = current[key] else { continue }
            if reading.rawCount != nil { return reading }
            if fallback == nil { fallback = reading }
        }
        return fallback
    }
}

/// Mirrors newly arrived unread counts (+1, +3, 新) from LaunchServices StatusLabel, Dock AXStatusLabel,
/// messaging menu-bar status items, window titles, and live Notification Center banners while strictly
/// separating old historical unread from newly arrived messages.
@MainActor
final class DockBadges {
    struct RawSnapshot: Equatable, Sendable {
        var byPath: [String: BadgeReading] = [:]
        var byTitle: [String: BadgeReading] = [:]
        var byBundleID: [String: BadgeReading] = [:]
    }

    struct StatusItemTarget: Sendable {
        let pid: pid_t
        let url: URL?
        let name: String?
        let bundleID: String?
    }

    struct NotificationBanner: Equatable, Sendable {
        let id: String
        let description: String
    }

    struct AppCandidate: Equatable, Sendable {
        let keys: [String]
        let names: [String]
    }

    private typealias CopyRunningAppsFn = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias CopyAppInfoFn = @convention(c) (Int32, CFTypeRef, CFArray?) -> Unmanaged<CFDictionary>?
    private nonisolated static let lsCopyRunningApps: CopyRunningAppsFn? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_LSCopyRunningApplicationArray")
        .map { unsafeBitCast($0, to: CopyRunningAppsFn.self) }
    private nonisolated static let lsCopyAppInfo: CopyAppInfoFn? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_LSCopyApplicationInformation")
        .map { unsafeBitCast($0, to: CopyAppInfoFn.self) }

    private nonisolated static let messagingBundleIDs: Set<String> = [
        "com.tencent.xinwechat",
        "com.tencent.qq",
        "com.tencent.weworkmac",
        "com.electron.lark",
        "com.bytedance.feishu",
        "com.alibaba.dingtalkmac",
        "ru.keepcoder.telegram",
        "org.telegram.desktop",
        "com.tinyspeck.slackmacgap",
        "com.hnc.discord",
        "net.whatsapp.whatsapp"
    ]

    private nonisolated static let messagingNames: Set<String> = [
        "微信", "wechat", "weixin", "qq", "飞书", "feishu", "lark",
        "钉钉", "dingtalk", "slack", "telegram", "whatsapp", "discord",
        "信息", "messages", "邮件", "mail", "企业微信", "wecom"
    ]

    private let queue = DispatchQueue(label: "local.windowbar.badges", qos: .utility)
    private var timer: Timer?
    private var enabled = false
    private var sleeping = false
    private var generation = 0
    private var busy = false
    private var hasFirstRefresh = false
    private var observedDockPID: pid_t = 0
    private var observedNotificationCenterPID: pid_t = 0
    private var seenBannerIDs: Set<String> = []
    private var seenBannerOrder: [String] = []
    nonisolated(unsafe) private var dockObserver: AXObserver?
    nonisolated(unsafe) private var notificationCenterObserver: AXObserver?
    nonisolated(unsafe) private var wakeObservers: [NSObjectProtocol] = []

    private var rawSnapshot = RawSnapshot()
    private var tracker = UnreadTracker()
    var changed: () -> Void = {}
    var knownApps: () -> [(url: URL, name: String)] = { [] }

    init() {
        let ws = NSWorkspace.shared.notificationCenter
        wakeObservers.append(ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setSleeping(true) }
        })
        wakeObservers.append(ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setSleeping(true) }
        })
        wakeObservers.append(ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setSleeping(false) }
        })
        wakeObservers.append(ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setSleeping(false) }
        })
    }

    deinit {
        timer?.invalidate()
        if let dockObserver {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(dockObserver), .commonModes)
        }
        if let notificationCenterObserver {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(notificationCenterObserver), .commonModes)
        }
        for token in wakeObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
    }

    func start(_ enabled: Bool) {
        self.enabled = enabled
        generation += 1
        timer?.invalidate()
        timer = nil
        detachDockObserver()
        detachNotificationCenterObserver()
        seenBannerIDs.removeAll()
        seenBannerOrder.removeAll()
        guard enabled else {
            let hadAny = !tracker.deltas.isEmpty
            hasFirstRefresh = false
            rawSnapshot = RawSnapshot()
            tracker = UnreadTracker()
            if hadAny { changed() }
            return
        }
        hasFirstRefresh = false
        scheduleTimerIfNeeded()
        refresh()
    }

    private func setSleeping(_ value: Bool) {
        guard sleeping != value else { return }
        sleeping = value
        if value {
            timer?.invalidate()
            timer = nil
        } else if enabled {
            if observedNotificationCenterPID > 1 {
                seedVisibleBanners(pid: observedNotificationCenterPID)
            }
            scheduleTimerIfNeeded()
            refresh()
        }
    }

    private func scheduleTimerIfNeeded() {
        guard enabled, !sleeping, timer == nil else { return }
        let t = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        t.tolerance = 0.35
        timer = t
    }

    /// Reconcile window-title unread counts alongside Dock/LaunchServices readings (called during render/window updates).
    func ingestWindowTitles(_ windows: [(url: URL?, appName: String, bundleID: String?, title: String, isActive: Bool)]) {
        guard enabled, hasFirstRefresh else { return }
        var combined = mergedKeys(from: rawSnapshot)
        var activeKeys = currentActiveAppKeys()
        for w in windows {
            let keys = Self.keys(
                for: w.url.map { [$0] } ?? [],
                names: [w.appName],
                bundleIDs: w.bundleID.map { [$0] } ?? []
            )
            if w.isActive { activeKeys.formUnion(keys) }
            if let reading = Self.unreadFromWindowTitle(w.title, appName: w.appName) {
                for key in keys where combined[key] == nil {
                    combined[key] = reading
                }
            }
        }
        let before = tracker.deltas
        tracker.update(incoming: combined, activeKeys: activeKeys, newlyLaunchedKeys: newlyLaunchedAppKeys())
        if tracker.deltas != before { changed() }
    }

    func markSeen(urls: [URL], names: [String] = [], bundleIDs: [String] = []) {
        let keys = Set(Self.keys(for: urls, names: names, bundleIDs: bundleIDs))
        let before = tracker.deltas
        tracker.markSeen(keys)
        if tracker.deltas != before { changed() }
    }

    func refresh() {
        guard enabled, !sleeping, !busy else { return }
        let trusted = AXIsProcessTrusted()
        let dockPID: pid_t?
        let statusItemTargets: [StatusItemTarget]
        if trusted {
            if let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock")
                .first(where: { $0.bundleURL?.path == "/System/Library/CoreServices/Dock.app" }),
               !dock.isTerminated, dock.processIdentifier > 1 {
                dockPID = dock.processIdentifier
                if observedDockPID != dock.processIdentifier {
                    attachDockObserver(pid: dock.processIdentifier)
                }
            } else {
                dockPID = nil
            }
            ensureNotificationCenterObserver()
            statusItemTargets = messagingStatusItemTargets()
        } else {
            dockPID = nil
            statusItemTargets = []
        }
        let token = generation
        busy = true
        queue.async { [weak self] in
            let next = Self.readCombined(dockPID: dockPID, statusItemTargets: statusItemTargets)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.busy = false
                    if token != self.generation {
                        if self.enabled && !self.sleeping { self.refresh() }
                        return
                    }
                    guard let next else { return }
                    self.hasFirstRefresh = true
                    self.rawSnapshot = next
                    let before = self.tracker.deltas
                    self.tracker.update(
                        incoming: self.mergedKeys(from: next),
                        activeKeys: self.currentActiveAppKeys(),
                        newlyLaunchedKeys: self.newlyLaunchedAppKeys()
                    )
                    if self.tracker.deltas != before {
                        self.changed()
                    }
                }
            }
        }
    }

    private func messagingStatusItemTargets() -> [StatusItemTarget] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard !app.isTerminated, app.processIdentifier > 1,
                  app.activationPolicy == .regular || app.activationPolicy == .accessory else { return nil }
            let bid = app.bundleIdentifier?.lowercased() ?? ""
            let name = Self.normalizeTitle(app.localizedName ?? "")
            guard Self.messagingBundleIDs.contains(bid) || Self.messagingNames.contains(name) else { return nil }
            return StatusItemTarget(
                pid: app.processIdentifier,
                url: app.bundleURL,
                name: app.localizedName,
                bundleID: app.bundleIdentifier
            )
        }
    }

    private func notificationAppCandidates() -> [AppCandidate] {
        var byPath: [String: (urls: [URL], names: Set<String>, bundleIDs: Set<String>)] = [:]
        var fallbackByName: [String: (names: Set<String>, bundleIDs: Set<String>)] = [:]

        func add(url: URL?, name: String?, bundleID: String?) {
            var names = Set<String>()
            if let name {
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { names.insert(trimmed) }
            }
            if let url {
                let stem = url.deletingPathExtension().lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
                if !stem.isEmpty { names.insert(stem) }
            }
            if let url {
                let path = url.standardizedFileURL.path
                var entry = byPath[path] ?? (urls: [url], names: [], bundleIDs: [])
                entry.names.formUnion(names)
                if let bundleID, !bundleID.isEmpty { entry.bundleIDs.insert(bundleID) }
                byPath[path] = entry
            } else if let primary = names.first {
                let k = Self.normalizeTitle(primary)
                var entry = fallbackByName[k] ?? (names: [], bundleIDs: [])
                entry.names.formUnion(names)
                if let bundleID, !bundleID.isEmpty { entry.bundleIDs.insert(bundleID) }
                fallbackByName[k] = entry
            }
        }

        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            guard app.activationPolicy == .regular || app.activationPolicy == .accessory else { continue }
            add(url: app.bundleURL, name: app.localizedName, bundleID: app.bundleIdentifier)
        }
        for known in knownApps() {
            add(url: known.url, name: known.name, bundleID: nil)
        }

        var result: [AppCandidate] = []
        for entry in byPath.values {
            let names = Array(entry.names)
            let keys = Self.keys(for: entry.urls, names: names, bundleIDs: Array(entry.bundleIDs))
            if !keys.isEmpty && !names.isEmpty {
                result.append(AppCandidate(keys: keys, names: names))
            }
        }
        for entry in fallbackByName.values {
            let names = Array(entry.names)
            let keys = Self.keys(for: [], names: names, bundleIDs: Array(entry.bundleIDs))
            if !keys.isEmpty && !names.isEmpty {
                result.append(AppCandidate(keys: keys, names: names))
            }
        }
        return result
    }

    private func mergedKeys(from snap: RawSnapshot) -> [String: BadgeReading] {
        var out: [String: BadgeReading] = [:]
        for (path, reading) in snap.byPath { out["p:" + path] = reading }
        for (title, reading) in snap.byTitle { out["t:" + title] = reading }
        for (bid, reading) in snap.byBundleID { out["b:" + bid] = reading }
        return out
    }

    private func currentActiveAppKeys() -> Set<String> {
        guard let front = NSWorkspace.shared.frontmostApplication,
              !front.isHidden, front.activationPolicy == .regular else { return [] }
        let urls = front.bundleURL.map { [$0] } ?? []
        let names = front.localizedName.map { [$0] } ?? []
        let bundleIDs = front.bundleIdentifier.map { [$0] } ?? []
        return Set(Self.keys(for: urls, names: names, bundleIDs: bundleIDs))
    }

    private func newlyLaunchedAppKeys() -> Set<String> {
        let now = Date()
        var result = Set<String>()
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular || app.activationPolicy == .accessory {
            guard let launch = app.launchDate, now.timeIntervalSince(launch) < 6.0 else { continue }
            let urls = app.bundleURL.map { [$0] } ?? []
            let names = app.localizedName.map { [$0] } ?? []
            let bundleIDs = app.bundleIdentifier.map { [$0] } ?? []
            result.formUnion(Self.keys(for: urls, names: names, bundleIDs: bundleIDs))
        }
        return result
    }

    private func attachDockObserver(pid: pid_t) {
        detachDockObserver()
        var observer: AXObserver?
        let cb: AXObserverCallback = { _, _, _, context in
            guard let context else { return }
            MainActor.assumeIsolated {
                let badges = Unmanaged<DockBadges>.fromOpaque(context).takeUnretainedValue()
                badges.refresh()
            }
        }
        guard AXObserverCreate(pid, cb, &observer) == .success, let observer else { return }
        let root = AXUIElementCreateApplication(pid)
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        for note in [kAXValueChangedNotification, kAXTitleChangedNotification,
                     kAXCreatedNotification, kAXUIElementDestroyedNotification] as [String] {
            _ = AXObserverAddNotification(observer, root, note as CFString, selfPtr)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        dockObserver = observer
        observedDockPID = pid
    }

    private func detachDockObserver() {
        if let dockObserver {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(dockObserver), .commonModes)
            self.dockObserver = nil
        }
        observedDockPID = 0
    }

    private func ensureNotificationCenterObserver() {
        guard let nc = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui")
            .first(where: { !$0.isTerminated && $0.processIdentifier > 1 }) else {
            detachNotificationCenterObserver()
            return
        }
        let pid = nc.processIdentifier
        guard observedNotificationCenterPID != pid else { return }
        attachNotificationCenterObserver(pid: pid)
    }

    private func attachNotificationCenterObserver(pid: pid_t) {
        detachNotificationCenterObserver()
        var observer: AXObserver?
        let cb: AXObserverCallback = { _, element, _, context in
            guard let context else { return }
            MainActor.assumeIsolated {
                let badges = Unmanaged<DockBadges>.fromOpaque(context).takeUnretainedValue()
                badges.handleNotificationCenterEvent(element: element)
            }
        }
        guard AXObserverCreate(pid, cb, &observer) == .success, let observer else { return }
        let root = AXUIElementCreateApplication(pid)
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        for note in [kAXCreatedNotification, kAXWindowCreatedNotification, kAXLayoutChangedNotification] as [String] {
            _ = AXObserverAddNotification(observer, root, note as CFString, selfPtr)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        notificationCenterObserver = observer
        observedNotificationCenterPID = pid
        seedVisibleBanners(pid: pid)
    }

    private func detachNotificationCenterObserver() {
        if let notificationCenterObserver {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(notificationCenterObserver), .commonModes)
            self.notificationCenterObserver = nil
        }
        observedNotificationCenterPID = 0
    }

    private func seedVisibleBanners(pid: pid_t) {
        let token = generation
        let root = AXUIElementCreateApplication(pid)
        queue.async { [weak self] in
            var banners: [NotificationBanner] = []
            if let wins = AX.get(root, kAXWindowsAttribute) as? [AXUIElement] {
                for win in wins {
                    Self.collectNotificationBanners(from: win, depth: 0, into: &banners)
                }
            }
            let ids = banners.map(\.id)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, token == self.generation else { return }
                    for id in ids { self.rememberBannerID(id) }
                }
            }
        }
    }

    private func handleNotificationCenterEvent(element: AXUIElement) {
        guard enabled, !sleeping else { return }
        // If Notification Center itself is active/frontmost, the user opened the Notification Center sidebar
        // (historical notifications). Never count those as newly arrived background messages.
        let ncIsActive = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui")
            .first(where: { !$0.isTerminated })?.isActive == true
        let token = generation
        queue.async { [weak self] in
            var banners: [NotificationBanner] = []
            Self.collectNotificationBanners(from: element, depth: 0, into: &banners)
            guard !banners.isEmpty else { return }
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, token == self.generation, self.enabled, !self.sleeping else { return }
                    let unseen = banners.filter { !self.seenBannerIDs.contains($0.id) }
                    guard !unseen.isEmpty else { return }
                    for b in unseen { self.rememberBannerID(b.id) }
                    // Guard against historical drawer dumps (NC active or many banners appearing in one shot).
                    guard !ncIsActive, unseen.count <= 4, self.hasFirstRefresh else { return }

                    let candidates = self.notificationAppCandidates()
                    let activeKeys = self.currentActiveAppKeys()
                    let before = self.tracker.deltas
                    var matchedAny = false
                    for banner in unseen {
                        guard let appKeys = Self.matchNotificationApp(description: banner.description, candidates: candidates) else {
                            continue
                        }
                        self.tracker.recordNotification(for: Set(appKeys), activeKeys: activeKeys)
                        matchedAny = true
                    }
                    if self.tracker.deltas != before {
                        self.changed()
                    }
                    if matchedAny {
                        self.refresh()
                    }
                }
            }
        }
    }

    private func rememberBannerID(_ id: String) {
        guard seenBannerIDs.insert(id).inserted else { return }
        seenBannerOrder.append(id)
        if seenBannerOrder.count > 500 {
            let removed = seenBannerOrder.removeFirst()
            seenBannerIDs.remove(removed)
        }
    }

    private nonisolated static func collectNotificationBanners(from element: AXUIElement, depth: Int, into banners: inout [NotificationBanner]) {
        guard depth <= 6 else { return }
        AXUIElementSetMessagingTimeout(element, 0.20)
        let subrole = AX.get(element, kAXSubroleAttribute) as? String ?? ""
        if subrole == "AXNotificationCenterBanner" || subrole == "AXNotificationCenterAlert" {
            if let banner = extractBanner(from: element) {
                banners.append(banner)
            }
            return
        }
        if subrole == "AXNotificationCenterBannerStack" || subrole == "AXNotificationCenterAlertStack" {
            let countBefore = banners.count
            if let children = AX.get(element, kAXChildrenAttribute) as? [AXUIElement] {
                for child in children {
                    collectNotificationBanners(from: child, depth: depth + 1, into: &banners)
                }
            }
            if banners.count == countBefore, let banner = extractBanner(from: element) {
                banners.append(banner)
            }
            return
        }
        guard let children = AX.get(element, kAXChildrenAttribute) as? [AXUIElement] else { return }
        for child in children {
            collectNotificationBanners(from: child, depth: depth + 1, into: &banners)
        }
    }

    private nonisolated static func extractBanner(from element: AXUIElement) -> NotificationBanner? {
        guard let id = AX.get(element, kAXIdentifierAttribute) as? String, !id.isEmpty,
              let desc = AX.get(element, kAXDescriptionAttribute) as? String, !desc.isEmpty else {
            return nil
        }
        return NotificationBanner(id: id, description: desc)
    }

    /// Matches a macOS Notification Center banner's `AXDescription` leading app name against known apps
    /// (longest name first, bounded by whitespace/punctuation) without storing or reading message bodies.
    nonisolated static func matchNotificationApp(description: String, candidates: [AppCandidate]) -> [String]? {
        let trimmed = description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lowered = trimmed.lowercased()

        var pairs: [(name: String, keys: [String])] = []
        for candidate in candidates {
            for rawName in candidate.names {
                let n = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !n.isEmpty { pairs.append((name: n, keys: candidate.keys)) }
            }
        }
        pairs.sort { $0.name.count > $1.name.count }

        let delimiters: Set<Character> = [" ", "\t", "\n", "\u{00A0}", ",", "，", ":", "：", "·", "-", "(", "（"]
        for pair in pairs {
            guard lowered.hasPrefix(pair.name) else { continue }
            if lowered.count == pair.name.count {
                return pair.keys
            }
            let nextIndex = lowered.index(lowered.startIndex, offsetBy: pair.name.count)
            if delimiters.contains(lowered[nextIndex]) {
                return pair.keys
            }
        }
        return nil
    }

    /// Reads LaunchServices `StatusLabel`, messaging menu-bar status items, and Dock AX readings, then merges them.
    nonisolated static func readCombined(dockPID: pid_t?, statusItemTargets: [StatusItemTarget] = []) -> RawSnapshot? {
        let ls = readLaunchServices()
        let dock = dockPID.flatMap { read(pid: $0) }
        let extras = statusItemTargets.isEmpty ? nil : readMessagingMenuExtras(targets: statusItemTargets)
        guard ls != nil || dock != nil || extras != nil else { return nil }
        let withExtras = mergeSnapshots(primary: extras ?? RawSnapshot(), fallback: dock ?? RawSnapshot())
        return mergeSnapshots(primary: ls ?? RawSnapshot(), fallback: withExtras)
    }

    nonisolated static func mergeSnapshots(primary: RawSnapshot, fallback: RawSnapshot) -> RawSnapshot {
        var out = fallback
        for (k, v) in primary.byPath { out.byPath[k] = preferredReading(primary: v, fallback: out.byPath[k]) }
        for (k, v) in primary.byTitle { out.byTitle[k] = preferredReading(primary: v, fallback: out.byTitle[k]) }
        for (k, v) in primary.byBundleID { out.byBundleID[k] = preferredReading(primary: v, fallback: out.byBundleID[k]) }
        return out
    }

    /// Prefers an exact uncapped count over a capped/symbol reading (e.g. "99+" or "5" over "...").
    private nonisolated static func preferredReading(primary: BadgeReading, fallback: BadgeReading?) -> BadgeReading {
        guard let fallback else { return primary }
        // If primary is non-numeric ("...") while fallback has a numeric count (e.g. "99+" or exact "5"), keep the richer fallback.
        if primary.rawCount == nil, fallback.rawCount != nil {
            return fallback
        }
        // If primary is capped (e.g. "99+") while fallback has a larger uncapped count (e.g. "446"), keep exact count.
        if primary.isCapped, !fallback.isCapped, let fbCount = fallback.rawCount, fbCount >= (primary.rawCount ?? 0) {
            return fallback
        }
        return primary
    }

    nonisolated static func readLaunchServices() -> RawSnapshot? {
        guard let copyRunning = lsCopyRunningApps, let copyInfo = lsCopyAppInfo,
              let asns = copyRunning(-1)?.takeRetainedValue() as? [AnyObject] else { return nil }
        var result = RawSnapshot()
        for asn in asns {
            guard let dict = copyInfo(-1, asn as CFTypeRef, nil)?.takeRetainedValue() as? [String: Any],
                  let reading = parseLaunchServicesStatusLabel(dict["StatusLabel"]) else { continue }
            if let path = dict["LSBundlePath"] as? String, !path.isEmpty {
                let url = URL(fileURLWithPath: path)
                for canonical in canonicalPaths(for: url) {
                    result.byPath[canonical] = preferredReading(primary: reading, fallback: result.byPath[canonical])
                }
                let stem = normalizeTitle(url.deletingPathExtension().lastPathComponent)
                if !stem.isEmpty {
                    result.byTitle[stem] = preferredReading(primary: reading, fallback: result.byTitle[stem])
                }
            }
            if let bid = dict["CFBundleIdentifier"] as? String, !bid.isEmpty {
                let key = bid.lowercased()
                result.byBundleID[key] = preferredReading(primary: reading, fallback: result.byBundleID[key])
            }
            for key in ["LSDisplayName", "CFBundleDisplayName", "CFBundleName"] {
                if let name = dict[key] as? String {
                    let normalized = normalizeTitle(name)
                    if !normalized.isEmpty {
                        result.byTitle[normalized] = preferredReading(primary: reading, fallback: result.byTitle[normalized])
                    }
                }
            }
        }
        return result
    }

    nonisolated static func readMessagingMenuExtras(targets: [StatusItemTarget]) -> RawSnapshot {
        var result = RawSnapshot()
        for target in targets {
            let axApp = AXUIElementCreateApplication(target.pid)
            AXUIElementSetMessagingTimeout(axApp, 0.20)
            guard let extraBar = AX.get(axApp, "AXExtrasMenuBar"),
                  CFGetTypeID(extraBar) == AXUIElementGetTypeID() else { continue }
            let barElement = extraBar as! AXUIElement
            AXUIElementSetMessagingTimeout(barElement, 0.20)
            guard let children = AX.get(barElement, kAXChildrenAttribute) as? [AXUIElement] else { continue }
            for item in children {
                AXUIElementSetMessagingTimeout(item, 0.20)
                let subrole = AX.get(item, kAXSubroleAttribute) as? String
                let role = AX.get(item, kAXRoleAttribute) as? String
                guard subrole == "AXMenuExtra" || role == kAXMenuBarItemRole else { continue }
                guard let title = AX.get(item, kAXTitleAttribute) as? String,
                      let reading = parseMenuExtraTitle(title) else { continue }
                if let url = target.url {
                    for canonical in canonicalPaths(for: url) {
                        result.byPath[canonical] = preferredReading(primary: reading, fallback: result.byPath[canonical])
                    }
                    let stem = normalizeTitle(url.deletingPathExtension().lastPathComponent)
                    if !stem.isEmpty {
                        result.byTitle[stem] = preferredReading(primary: reading, fallback: result.byTitle[stem])
                    }
                }
                if let bid = target.bundleID, !bid.isEmpty {
                    let key = bid.lowercased()
                    result.byBundleID[key] = preferredReading(primary: reading, fallback: result.byBundleID[key])
                }
                if let name = target.name {
                    let normalized = normalizeTitle(name)
                    if !normalized.isEmpty {
                        result.byTitle[normalized] = preferredReading(primary: reading, fallback: result.byTitle[normalized])
                    }
                }
                break
            }
        }
        return result
    }

    /// Strict parser for messaging menu-bar extra titles (e.g. WeChat `" 3"` or `" 99+"`).
    /// Rejects clocks, percentages, or non-unread text.
    nonisolated static func parseMenuExtraTitle(_ title: String) -> BadgeReading? {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty,
              clean.range(of: #"^\d[\d,]*\+?$"#, options: .regularExpression) != nil else {
            return nil
        }
        return parseString(clean)
    }

    nonisolated static func parseLaunchServicesStatusLabel(_ raw: Any?) -> BadgeReading? {
        guard let raw, !(raw is NSNull) else { return nil }
        if let dict = raw as? [String: Any] {
            guard let label = dict["label"], !(label is NSNull) else { return nil }
            return parseStatusLabel(label)
        }
        return parseStatusLabel(raw)
    }

    nonisolated static func read(pid: pid_t) -> RawSnapshot? {
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.45)
        var items: [AXUIElement] = []
        collectDockItems(from: root, depth: 0, into: &items)
        guard !items.isEmpty else { return nil }

        var result = RawSnapshot()
        let fields = [kAXSubroleAttribute, kAXURLAttribute, kAXTitleAttribute, "AXStatusLabel"] as CFArray
        for icon in items {
            AXUIElementSetMessagingTimeout(icon, 0.25)
            var response: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(icon, fields, [], &response) == .success,
                  let info = response as? [Any], info.count == 4 else { continue }
            let subrole = info[0] as? String
            guard subrole == nil || subrole == "AXApplicationDockItem" else { continue }
            guard let reading = parseStatusLabel(info[3]) else { continue }

            if let url = info[1] as? URL {
                for path in canonicalPaths(for: url) {
                    result.byPath[path] = reading
                }
            }
            if let title = info[2] as? String {
                let normalized = normalizeTitle(title)
                if !normalized.isEmpty {
                    result.byTitle[normalized] = reading
                }
            }
        }
        return result
    }

    private nonisolated static func collectDockItems(from element: AXUIElement, depth: Int, into items: inout [AXUIElement]) {
        guard depth <= 2, let children = AX.get(element, kAXChildrenAttribute) as? [AXUIElement] else { return }
        for child in children {
            AXUIElementSetMessagingTimeout(child, 0.30)
            let role = AX.get(child, kAXRoleAttribute) as? String
            if role == kAXListRole {
                if let listChildren = AX.get(child, kAXChildrenAttribute) as? [AXUIElement] {
                    items.append(contentsOf: listChildren)
                }
            } else if role == "AXDockItem" {
                items.append(child)
            } else if depth < 2 {
                collectDockItems(from: child, depth: depth + 1, into: &items)
            }
        }
    }

    nonisolated static func parseStatusLabel(_ raw: Any) -> BadgeReading? {
        if let str = raw as? String { return parseString(str) }
        if let num = raw as? NSNumber, CFGetTypeID(num) == CFNumberGetTypeID() {
            return parseString(num.stringValue)
        }
        return nil
    }

    nonisolated static func compact(_ label: String) -> String? {
        guard let reading = parseString(label) else { return nil }
        if let count = reading.rawCount {
            if reading.isCapped { return reading.symbol }
            return count > 99 ? "99+" : String(count)
        }
        return reading.symbol
    }

    nonisolated static func parseString(_ label: String) -> BadgeReading? {
        let clean = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        if clean == "..." || clean == "…" {
            return BadgeReading(symbol: "...", isCapped: true)
        }
        if let range = clean.range(of: #"\d[\d,，]*\+?"#, options: .regularExpression) {
            let token = String(clean[range])
            let capped = token.hasSuffix("+")
            let digits = token.filter(\.isNumber)
            if let count = Int(digits) {
                guard count > 0 else { return nil }
                return BadgeReading(rawCount: count, symbol: capped ? "\(count)+" : String(count), isCapped: capped)
            }
        }
        return BadgeReading(symbol: clean.count <= 3 ? clean : "•")
    }

    /// Strict window-title fallback for messaging apps when Dock status label is absent or delayed.
    nonisolated static func unreadFromWindowTitle(_ title: String, appName: String) -> BadgeReading? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let m = trimmed.range(of: #"^[\(\[（]\s*(\d[\d,，]*\+?)\s*[\)\]）]\s+"#, options: .regularExpression) {
            return parseString(String(trimmed[m]))
        }

        guard messagingNames.contains(normalizeTitle(appName)) else { return nil }
        if let m = trimmed.range(of: #"[\(\[（]\s*(\d[\d,，]*\+?)\s*[\)\]）]\s*$"#, options: .regularExpression) {
            return parseString(String(trimmed[m]))
        }
        return nil
    }

    private nonisolated static func canonicalPaths(for url: URL) -> [String] {
        let std = url.standardizedFileURL.path
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
        return std == resolved ? [std] : [std, resolved]
    }

    private nonisolated static func normalizeTitle(_ title: String) -> String {
        title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    nonisolated static func keys(for urls: [URL], names: [String] = [], bundleIDs: [String] = []) -> [String] {
        var result: [String] = []
        for url in urls {
            for p in canonicalPaths(for: url) { result.append("p:" + p) }
            let stem = normalizeTitle(url.deletingPathExtension().lastPathComponent)
            if !stem.isEmpty { result.append("t:" + stem) }
        }
        for bid in bundleIDs {
            let b = bid.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !b.isEmpty { result.append("b:" + b) }
        }
        for name in names {
            let n = normalizeTitle(name)
            if !n.isEmpty { result.append("t:" + n) }
        }
        return result
    }

    /// Returns ONLY newly arrived unread badge text (`+1`, `+3`, `+99`, or `新`), ignoring old baseline unread.
    func newBadge(for urls: [URL], names: [String] = [], bundleIDs: [String] = []) -> String? {
        guard enabled else { return nil }
        var sum = 0
        var hasDot = false
        var seenApps = Set<String>()

        for (idx, url) in urls.enumerated() {
            let stdPath = url.standardizedFileURL.path
            guard seenApps.insert(stdPath).inserted else { continue }
            let appNames = idx < names.count ? [names[idx]] : []
            let appBundleIDs = idx < bundleIDs.count ? [bundleIDs[idx]] : []
            let appKeys = Self.keys(for: [url], names: appNames, bundleIDs: appBundleIDs)
            if let d = tracker.delta(for: appKeys) {
                sum += d.newCount
                if d.hasNewDot { hasDot = true }
            }
        }

        if sum == 0 && !hasDot {
            for bid in bundleIDs {
                let b = bid.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !b.isEmpty, seenApps.insert("b:" + b).inserted else { continue }
                if let d = tracker.delta(for: ["b:" + b]) {
                    sum += d.newCount
                    if d.hasNewDot { hasDot = true }
                }
            }
        }

        if sum == 0 && !hasDot {
            for name in names {
                let n = Self.normalizeTitle(name)
                guard !n.isEmpty, seenApps.insert("t:" + n).inserted else { continue }
                if let d = tracker.delta(for: ["t:" + n]) {
                    sum += d.newCount
                    if d.hasNewDot { hasDot = true }
                }
            }
        }

        if sum > 0 { return sum > 99 ? "+99" : "+\(sum)" }
        if hasDot { return "新" }
        return nil
    }

    /// Optional tooltip summary showing newly arrived count (and existing historical unread if present).
    func tooltipSuffix(for urls: [URL], names: [String] = [], bundleIDs: [String] = []) -> String? {
        guard enabled else { return nil }
        let keys = Self.keys(for: urls, names: names, bundleIDs: bundleIDs)
        if let d = tracker.delta(for: keys), d.hasNew {
            if d.newCount > 0 {
                if d.totalIsCapped, let total = d.totalCount {
                    return "新增 \(d.newCount) 条未读（原已有 \(total)+ 条）"
                }
                if let total = d.totalCount, total > d.newCount {
                    return "新增 \(d.newCount) 条未读（共 \(total) 条）"
                }
                return "新增 \(d.newCount) 条未读"
            }
            return "有新消息"
        }
        if let reading = tracker.currentReading(for: keys) {
            if let total = reading.rawCount, total > 0 {
                return reading.isCapped ? "已有 \(total)+ 条未读" : "已有 \(total) 条未读"
            }
            return "已有未读消息"
        }
        return nil
    }
}
