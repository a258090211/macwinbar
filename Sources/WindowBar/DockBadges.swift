import AppKit
@preconcurrency import ApplicationServices

/// Exact unread reading from Dock AXStatusLabel or window title (never pre-truncated to "99+").
struct BadgeReading: Equatable, Sendable {
    let rawCount: Int?
    let symbol: String

    init(rawCount: Int) {
        self.rawCount = rawCount
        self.symbol = String(rawCount)
    }

    init(symbol: String) {
        self.rawCount = nil
        self.symbol = symbol
    }
}

struct UnreadDelta: Equatable, Sendable {
    var newCount: Int = 0
    var hasNewDot: Bool = false
    var totalCount: Int? = nil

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
    private(set) var deltas: [String: UnreadDelta] = [:]

    /// Process a fresh snapshot of all currently reported badges.
    /// - Parameters:
    ///   - incoming: Map of canonical app key -> exact BadgeReading.
    ///   - activeKeys: Keys belonging to the currently frontmost application (never alert while user is viewing it).
    ///   - newlyLaunchedKeys: Keys for apps launched within the last few seconds (initial badge is baseline, not new).
    mutating func update(incoming: [String: BadgeReading], activeKeys: Set<String> = [], newlyLaunchedKeys: Set<String> = []) {
        if !initialized {
            initialized = true
            baselines = incoming
            current = incoming
            deltas = [:]
            return
        }

        let allKeys = Set(baselines.keys).union(current.keys).union(incoming.keys)
        var nextDeltas: [String: UnreadDelta] = [:]

        for key in allKeys {
            guard let reading = incoming[key] else {
                // App cleared all unread (e.g. read on phone or in app): reset baseline to 0.
                baselines.removeValue(forKey: key)
                continue
            }

            // While the user is actively viewing the app, or right after launch while old badges load,
            // anchor baseline silently so we never false-alert.
            if activeKeys.contains(key) || (newlyLaunchedKeys.contains(key) && baselines[key] == nil && current[key] == nil) {
                baselines[key] = reading
                continue
            }

            if let count = reading.rawCount {
                let baseCount = baselines[key]?.rawCount ?? 0
                if count < baseCount {
                    // Unread dropped (e.g. read on another device): lower baseline so next +1 is caught.
                    baselines[key] = reading
                } else if count > baseCount {
                    nextDeltas[key] = UnreadDelta(newCount: count - baseCount, hasNewDot: false, totalCount: count)
                }
            } else {
                // Non-numeric badge (e.g. "•"): alert only if it wasn't already present at baseline.
                if baselines[key] == nil {
                    nextDeltas[key] = UnreadDelta(newCount: 0, hasNewDot: true, totalCount: nil)
                }
            }
        }

        current = incoming
        deltas = nextDeltas
    }

    /// Re-anchor baseline for the given app keys (called when the user activates/switches to the app).
    mutating func markSeen(_ keys: Set<String>) {
        for key in keys {
            if let reading = current[key] {
                baselines[key] = reading
            } else {
                baselines.removeValue(forKey: key)
            }
            deltas.removeValue(forKey: key)
        }
    }

    func delta(for keys: [String]) -> UnreadDelta? {
        for key in keys {
            if let d = deltas[key], d.hasNew { return d }
        }
        return nil
    }

    func total(for keys: [String]) -> Int? {
        for key in keys {
            if let c = current[key]?.rawCount { return c }
        }
        return nil
    }
}

/// Mirrors newly arrived unread counts (+1, +3, 新) from Dock AXStatusLabel and messaging window titles,
/// cleanly separating old existing unread from newly arrived messages.
@MainActor
final class DockBadges {
    struct RawSnapshot: Equatable, Sendable {
        var byPath: [String: BadgeReading] = [:]
        var byTitle: [String: BadgeReading] = [:]
        var byBundleID: [String: BadgeReading] = [:]
    }

    private typealias CopyRunningAppsFn = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias CopyAppInfoFn = @convention(c) (Int32, CFTypeRef, CFArray?) -> Unmanaged<CFDictionary>?
    private nonisolated static let lsCopyRunningApps: CopyRunningAppsFn? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_LSCopyRunningApplicationArray")
        .map { unsafeBitCast($0, to: CopyRunningAppsFn.self) }
    private nonisolated static let lsCopyAppInfo: CopyAppInfoFn? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_LSCopyApplicationInformation")
        .map { unsafeBitCast($0, to: CopyAppInfoFn.self) }

    private let queue = DispatchQueue(label: "local.windowbar.badges", qos: .utility)
    private var timer: Timer?
    private var enabled = false
    private var sleeping = false
    private var generation = 0
    private var busy = false
    private var hasFirstRefresh = false
    private var observedDockPID: pid_t = 0
    nonisolated(unsafe) private var dockObserver: AXObserver?
    nonisolated(unsafe) private var wakeObservers: [NSObjectProtocol] = []

    private var rawSnapshot = RawSnapshot()
    private var tracker = UnreadTracker()
    var changed: () -> Void = {}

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
    func ingestWindowTitles(_ windows: [(url: URL?, appName: String, title: String, isActive: Bool)]) {
        guard enabled, hasFirstRefresh else { return }
        var combined = mergedKeys(from: rawSnapshot)
        var activeKeys = currentActiveAppKeys()
        for w in windows {
            let keys = Self.keys(for: w.url.map { [$0] } ?? [], names: [w.appName])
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

    func markSeen(urls: [URL], names: [String] = []) {
        let keys = Set(Self.keys(for: urls, names: names))
        let before = tracker.deltas
        tracker.markSeen(keys)
        if tracker.deltas != before { changed() }
    }

    func refresh() {
        guard enabled, !sleeping, !busy else { return }
        let trusted = AXIsProcessTrusted()
        let dockPID: pid_t?
        if trusted,
           let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock")
               .first(where: { $0.bundleURL?.path == "/System/Library/CoreServices/Dock.app" }),
           !dock.isTerminated, dock.processIdentifier > 1 {
            dockPID = dock.processIdentifier
            if observedDockPID != dock.processIdentifier {
                attachDockObserver(pid: dock.processIdentifier)
            }
        } else {
            dockPID = nil
        }
        let token = generation
        busy = true
        queue.async { [weak self] in
            let next = Self.readCombined(dockPID: dockPID)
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
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard let launch = app.launchDate, now.timeIntervalSince(launch) < 6.0 else { continue }
            let urls = app.bundleURL.map { [$0] } ?? []
            let names = app.localizedName.map { [$0] } ?? []
            result.formUnion(Self.keys(for: urls, names: names))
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

    /// Reads LaunchServices `StatusLabel` for all running apps (including `.accessory` apps like WeChat
    /// when its main window is closed or not pinned in Dock) and merges with Dock AX readings.
    nonisolated static func readCombined(dockPID: pid_t?) -> RawSnapshot? {
        let ls = readLaunchServices()
        let dock = dockPID.flatMap { read(pid: $0) }
        guard ls != nil || dock != nil else { return nil }
        return mergeSnapshots(primary: ls ?? RawSnapshot(), fallback: dock ?? RawSnapshot())
    }

    nonisolated static func mergeSnapshots(primary: RawSnapshot, fallback: RawSnapshot) -> RawSnapshot {
        var out = fallback
        for (k, v) in primary.byPath { out.byPath[k] = v }
        for (k, v) in primary.byTitle { out.byTitle[k] = v }
        for (k, v) in primary.byBundleID { out.byBundleID[k] = v }
        return out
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
                    result.byPath[canonical] = reading
                }
                let stem = normalizeTitle(url.deletingPathExtension().lastPathComponent)
                if !stem.isEmpty { result.byTitle[stem] = reading }
            }
            if let bid = dict["CFBundleIdentifier"] as? String, !bid.isEmpty {
                result.byBundleID[bid.lowercased()] = reading
            }
            for key in ["LSDisplayName", "CFBundleDisplayName", "CFBundleName"] {
                if let name = dict[key] as? String {
                    let normalized = normalizeTitle(name)
                    if !normalized.isEmpty { result.byTitle[normalized] = reading }
                }
            }
        }
        return result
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
            return count > 99 ? "99+" : String(count)
        }
        return reading.symbol
    }

    nonisolated static func parseString(_ label: String) -> BadgeReading? {
        let clean = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        if let count = Int(clean) {
            return count > 0 ? BadgeReading(rawCount: count) : nil
        }
        if let range = clean.range(of: #"\d+"#, options: .regularExpression),
           let count = Int(clean[range]), count > 0 {
            return BadgeReading(rawCount: count)
        }
        return BadgeReading(symbol: clean.count <= 3 ? clean : "•")
    }

    /// Strict window-title fallback for messaging apps when Dock status label is absent or delayed.
    nonisolated static func unreadFromWindowTitle(_ title: String, appName: String) -> BadgeReading? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let m = trimmed.range(of: #"^[\(\[（]\s*(\d+\+?)\s*[\)\]）]\s+"#, options: .regularExpression) {
            return parseString(String(trimmed[m]))
        }

        let messagingNames: Set<String> = [
            "微信", "wechat", "weixin", "qq", "飞书", "feishu", "lark",
            "钉钉", "dingtalk", "slack", "telegram", "whatsapp", "discord",
            "信息", "messages", "邮件", "mail", "企业微信", "wecom"
        ]
        guard messagingNames.contains(normalizeTitle(appName)) else { return nil }
        if let m = trimmed.range(of: #"[\(\[（]\s*(\d+\+?)\s*[\)\]）]\s*$"#, options: .regularExpression) {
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
    func newBadge(for urls: [URL], names: [String] = []) -> String? {
        guard enabled else { return nil }
        var sum = 0
        var hasDot = false
        var seenApps = Set<String>()

        for (idx, url) in urls.enumerated() {
            let stdPath = url.standardizedFileURL.path
            guard seenApps.insert(stdPath).inserted else { continue }
            let appNames = idx < names.count ? [names[idx]] : []
            let appKeys = Self.keys(for: [url], names: appNames)
            if let d = tracker.delta(for: appKeys) {
                sum += d.newCount
                if d.hasNewDot { hasDot = true }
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

    /// Optional tooltip summary showing newly arrived count (and total unread if present).
    func tooltipSuffix(for urls: [URL], names: [String] = []) -> String? {
        guard enabled else { return nil }
        let keys = Self.keys(for: urls, names: names)
        if let d = tracker.delta(for: keys), d.hasNew {
            if d.newCount > 0 {
                if let total = d.totalCount, total > d.newCount {
                    return "新增 \(d.newCount) 条未读（共 \(total) 条）"
                }
                return "新增 \(d.newCount) 条未读"
            }
            return "有新消息"
        }
        if let total = tracker.total(for: keys), total > 0 {
            return "已有 \(total) 条未读"
        }
        return nil
    }
}
