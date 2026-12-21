import AppKit
import ApplicationServices

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let index = WindowIndex()
    private let actions = WindowActions()
    private let launcher = Launcher()
    private lazy var split = SplitController(index: index, actions: actions, launcher: launcher)
    private var topSplit = !UserDefaults.standard.bool(forKey: "disableEdgeSplit")
    private let dock = DockMode()
    private let updates = AppUpdates()
    private let badges = DockBadges()
    private let systemStatus = SystemStatus()
    private let systemMonitor = SystemMonitor()
    private let calendarEngine = CalendarEngine()
    private var showStatus = !UserDefaults.standard.bool(forKey: "hideSystemStatus")
    private var showMonitor = !UserDefaults.standard.bool(forKey: "hideSystemMonitor")
    private var volumeScrollAccum: CGFloat = 0
    private var _statusPanel: StatusPanel?
    private var statusPanel: StatusPanel {
        if let _statusPanel { return _statusPanel }
        let panel = StatusPanel(status: systemStatus, monitor: systemMonitor)
        _statusPanel = panel
        return panel
    }
    private var _calendarPanel: CalendarPanel?
    private var calendarPanel: CalendarPanel {
        if let _calendarPanel { return _calendarPanel }
        let panel = CalendarPanel(engine: calendarEngine)
        _calendarPanel = panel
        return panel
    }
    private var _drawer: Drawer?
    private var drawer: Drawer {
        if let _drawer { return _drawer }
        let panel = Drawer()
        _drawer = panel
        return panel
    }
    private var _folders: FolderPanel?
    private var folders: FolderPanel {
        if let _folders { return _folders }
        let panel = FolderPanel(launcher: launcher)
        _folders = panel
        return panel
    }
    private var preciseFocus = !UserDefaults.standard.bool(forKey: "standardFocus")
    private var titleMode = TitleMode.load(.standard)
    private var labels = WindowLabels()
    private var labelTimer: Timer?
    private var mirrorBadges = !UserDefaults.standard.bool(forKey: "hideBadges")
    private var avoidMaximized = UserDefaults.standard.bool(forKey: "avoidMaximized")
    private var avoidanceCheck: DispatchWorkItem?
    private var appearanceObserver: NSObjectProtocol?
    private var pending: (ticket: UUID, slot: UUID, command: GroupCommand)?
    private var rememberedOrder: [UUID: [UUID]] = [:]
    private let members = GroupPanel()
    private let notice = GroupNotice()
    private var hoverTimer: Timer?
    private var undoEdit: (order: WindowOrder<UUID>, deadline: TimeInterval)?
    private var updateEnvironment = ProcessInfo.processInfo.environment.filter { $0.key.hasPrefix("WINDOWBAR_") }
    private var resumedPairs: [[UUID]] = []
    private var legacy = Set<UUID>()
    private var legacyHidden = Set<UUID>()
    private var dragSnapshot: [UUID: [UUID]]?
    private var _launchpad: Launchpad?
    private var launchpad: Launchpad {
        if let _launchpad { return _launchpad }
        let panel = Launchpad(launcher: launcher)
        _launchpad = panel
        return panel
    }
    private var order = WindowOrder<UUID>()
    // The updater can pass the order of still-live AX windows without persisting document titles.
    private var handoff = ProcessInfo.processInfo.environment["WINDOWBAR_LIVE_ORDER"].map {
        $0.split(separator: ";").map { $0.split(separator: ",").map(String.init) }
    }
    private var launchTime = ProcessInfo.processInfo.systemUptime
    private var lastTrustedKeys: [UUID: String] = [:]
    private var compact = UserDefaults.standard.bool(forKey: "compactBar")
    private var fastSwitching = !UserDefaults.standard.bool(forKey: "useNativeMinimize")
    private var panels: [TaskbarPanel] = []
    private var status: NSStatusItem!
    private var settings: SettingsWindow?
    private var refreshTimer: Timer?
    private var minuteTimer: Timer?
    private var tokens: [NSObjectProtocol] = []
    private var groupChanges = 0
    private var renderScheduled = false
    private var permissionRequested = false
    private var hidden = false
    private var autoHide = UserDefaults.standard.bool(forKey: "autoHide")
    private var clock = BarItem(id: .clock)
    private var wasTrusted = false
    private var confirmingReveal = false
    private let clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()
    private static var fallbackIcon: NSImage { NSImage(named: NSImage.applicationIconName) ?? NSImage() }

    private static func handoffKey(for window: TrackedWindow) -> String {
        "\(window.pid)-\(CFHash(window.element))"
    }

    private func presentModal(_ alert: NSAlert) -> NSApplication.ModalResponse {
        NSApp.activate()
        return alert.runModal()
    }

    static func main() {
        let args = CommandLine.arguments
        if args.count >= 2, args[1] == "--smc-fan" {
            exit(SMCBridge.runCLI(Array(args.dropFirst(2))))
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()
        launcher.preload()
        members.handler = { [weak self] command in self?.handleMember(command) }
        members.closed = { [weak self] in self?.scheduleRender() }
        split.targets = { [weak self] ids in self?.targets(ids) ?? [] }
        split.group = { [weak self] key in
            guard let slot = self?.order.containing(key), slot.isGroup else { return nil }
            return slot.id
        }
        split.grouping = { [weak self] keys in self?.order.splitGroupPlan(keys) }
        split.join = { [weak self] keys in
            guard let self, let plan = self.order.splitGroupPlan(keys), let slot = self.order.slot(plan.target),
                  self.canGroup(Set(slot.members + plan.additions)), let key = keys.first else { return }
            self.edit(plan.extending ? "已加入窗口组" : "已创建窗口组", on: self.host(for: key)) {
                $0.groupSplitWindows(keys)
            }
        }
        actions.setFastSwitching(fastSwitching)
        actions.setPreciseFocus(preciseFocus)
        badges.changed = { [weak self] in self?.scheduleRender() }
        badges.start(mirrorBadges)
        systemStatus.onChange = { [weak self] in
            guard let self else { return }
            self._statusPanel?.refreshStatus()
            self.scheduleRender()
        }
        systemMonitor.onChange = { [weak self] in
            guard let self else { return }
            self._statusPanel?.refreshMetrics()
            if self.showMonitor { self.scheduleRender() }
        }
        calendarEngine.onHolidaysChanged = { [weak self] in
            self?.tick()
        }
        if showStatus { systemStatus.start() }
        if showMonitor { systemMonitor.setAmbientSampling(true) }
        appearanceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.rebuildPanels() }
            }
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = NSImage(systemSymbolName: "rectangle.bottomthird.inset.filled",
                                      accessibilityDescription: "WindowBar")
        status.button?.toolTip = "WindowBar"
        status.menu = NSMenu()
        status.menu?.delegate = self
        configureUpdates()
        index.changed = { [weak self] in self?.scheduleRender() }
        launcher.changed = { [weak self] in
            guard let self else { return }
            if let root = self._folders?.root, !self.launcher.isPinned(root) { self._folders?.dismiss() }
            if self.settings?.isVisible == true { self.refreshSettings() }
            self.scheduleRender()
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didActivateApplicationNotification, NSWorkspace.didHideApplicationNotification,
                     NSWorkspace.didUnhideApplicationNotification] {
            tokens.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.index.reconcile()
                    if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                        self.index.refresh(pid: app.processIdentifier)
                    }
                    self.scheduleRender()
                }
            })
        }
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didWakeNotification] {
            tokens.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.dismissAllPopovers()
                    self.split.cancelGesture()
                    if note.name == NSWorkspace.didWakeNotification { self.tick() }
                    self.rescan()
                }
            })
        }
        for name in [NSNotification.Name.NSSystemClockDidChange, NSNotification.Name.NSSystemTimeZoneDidChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(clockChanged), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(screenParametersChanged(_:)),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        wasTrusted = index.trusted
        tick()
        rescan()
        if handoff != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                MainActor.assumeIsolated { self?.scheduleRender() }
            }
        }
    }

    private func installMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "WindowBar")
        appMenu.command("设置…") { [weak self] in self?.showSettings() }.keyEquivalent = ","
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenu.addItem(.separator())
        appMenu.command("退出 WindowBar") { NSApp.terminate(nil) }.keyEquivalent = "q"
        appItem.submenu = appMenu
        main.addItem(appItem)
        NSApp.mainMenu = main
    }

    private func configureUpdates() {
        if handoff == nil, let session = UpdateSession.consume(from: .standard, build: AppUpdates.build) {
            handoff = session.slots
            if session.replacesDock && !dock.enabled {
                do { try dock.enable() } catch {
                    let alert = NSAlert(error: error)
                    alert.messageText = "更新后无法重新启用程序坞替代模式"
                    _ = presentModal(alert)
                }
            }
        }
        updates.prepareForRelaunch = { [weak self] in
            guard let self else { return }
            let keys = Dictionary(uniqueKeysWithValues: self.index.windows.map { ($0.id, Self.handoffKey(for: $0)) })
            let slots = self.order.slots.map { $0.members.compactMap { keys[$0] } }.filter { !$0.isEmpty }
            UpdateSession(sourceBuild: AppUpdates.build, created: Date(), slots: slots, replacesDock: self.dock.enabled)
                .save(to: .standard)
        }
        updates.reminderChanged = { [weak self] version in
            guard let self else { return }
            self.status.button?.image = NSImage(systemSymbolName: version == nil ? "rectangle.bottomthird.inset.filled" : "arrow.down.circle.fill",
                                               accessibilityDescription: "WindowBar")
            self.status.button?.toolTip = version.map { "WindowBar \($0) 可更新" } ?? "WindowBar"
            self.panels.forEach { $0.strip.updateAvailable = version != nil }
            if self.settings?.isVisible == true { self.refreshSettings() }
        }
        updates.canCheckChanged = { [weak self] in
            guard let self, self.settings?.isVisible == true else { return }
            self.refreshSettings()
        }
        updates.start()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        setHidden(false)
        if let button = status.button { button.performClick(nil) }
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        do { try dock.restore() } catch {
            let alert = NSAlert()
            alert.messageText = "未能恢复系统程序坞"
            alert.informativeText = error.localizedDescription + "\n原设置已保留。重新打开 WindowBar 后可再次选择「恢复系统程序坞」。"
            alert.addButton(withTitle: "取消退出")
            alert.addButton(withTitle: "仍然退出")
            if presentModal(alert) == .alertFirstButtonReturn { return .terminateCancel }
        }
        avoidanceCheck?.cancel()
        actions.cancelSelection()
        if avoidMaximized { actions.restoreAvoidance() }
        actions.drain { sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        cancelPresentations()
        split.stop()
        refreshTimer?.invalidate()
        minuteTimer?.invalidate()
        labelTimer?.invalidate()
        badges.start(false)
        systemStatus.stop()
        systemMonitor.stop()
        if let appearanceObserver { NSWorkspace.shared.notificationCenter.removeObserver(appearanceObserver) }
        index.stop()
        for token in tokens { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func clockChanged() { tick() }

    private static let taskbarDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M/d EEE"
        return f
    }()

    private func tick() {
        minuteTimer?.invalidate()
        let now = Date()
        clockFormatter.timeZone = .autoupdatingCurrent
        Self.taskbarDateFormatter.timeZone = .autoupdatingCurrent
        let timeStr = clockFormatter.string(from: now)
        let dateStr = Self.taskbarDateFormatter.string(from: now)
            .replacingOccurrences(of: "星期", with: "周")
        let day = Calendar.current.component(.day, from: now)
        let lunar = ChineseCalendarHelper.lunarInfo(for: now)
        let holidayBadge = calendarEngine.todayHolidayBadge
        let badge = holidayBadge.map { " · \($0)" } ?? ""
        let glyph = ClockGlyph(day: day, timeText: timeStr, dateText: dateStr,
                               holidayBadge: holidayBadge, isOffDay: calendarEngine.todayIsOffDay)
        clock = BarItem(id: .clock, title: timeStr,
                        help: now.formatted(date: .complete, time: .omitted) + " · \(lunar.full)\(badge) · 点击查看日历",
                        clockGlyph: glyph)
        scheduleRender()
        let delay = 60 - now.timeIntervalSince1970.truncatingRemainder(dividingBy: 60)
        minuteTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func reconcileIndex(rescan: Bool = false) {
        let previouslyTrusted = wasTrusted
        index.reconcile(rescan: rescan)
        wasTrusted = index.trusted
        if index.trusted && !previouslyTrusted, handoff != nil {
            launchTime = ProcessInfo.processInfo.systemUptime
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                MainActor.assumeIsolated { self?.scheduleRender() }
            }
        }
        if index.trusted != previouslyTrusted, settings?.isVisible == true {
            refreshSettings()
        }
    }

    private func rescan() {
        refreshTimer?.invalidate()
        reconcileIndex(rescan: true)
        updateDisplays()
        scheduleRender()
        // Catch providers that omit AX notifications. Avoid rebuilding views while waiting for trust.
        if index.trusted {
            refreshTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.rescan() }
            }
            refreshTimer?.tolerance = 3
        } else {
            refreshTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                if AXIsProcessTrusted() { MainActor.assumeIsolated { self?.rescan() } }
            }
            refreshTimer?.tolerance = 0.25
        }
    }

    @objc private func screenParametersChanged(_ notification: Notification) {
        // Recompute move tracking and reread frames that macOS may have moved
        // before the screen notification arrived.
        rescan()
    }

    private func updateDisplays() { rebuildPanels(force: false) }

    private func rebuildPanels(force: Bool = true) {
        let screens = NSScreen.screens
        guard let top = screens.first?.frame.maxY else { return }
        let displays = screens.map { screen in
            Display(compact: compact, frame: screen.frame, visible: screen.visibleFrame, primaryTop: top,
                    screenID: (screen.deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0,
                    name: screen.localizedName)
        }
        guard force || displays != panels.map(\.display) else { return }
        let old = panels
        if !old.isEmpty { dismissAllPopovers() }
        panels = displays.map { display in
            let panel = TaskbarPanel.make(display: display)
            panel.strip.updateAvailable = updates.pendingVersion != nil
            panel.strip.dropURL = { [weak self] url, inDrawer in
                self?.launcher.accept(url, inDrawer: inDrawer) == true
            }
            panel.strip.dropOutside = { [weak self, weak panel] id, point in
                guard let self, let panel, case .task(let id) = id,
                      let destination = self.panels.first(where: { $0 !== panel && $0.frame.contains(point) }),
                      let slot = self.order.slot(id), slot.members.count == 1,
                      let target = self.targets(slot.members).first else { return }
                self.perform(.transfer(panel.display, destination.display), target.window)
            }
            panel.strip.invoke = { [weak self, weak panel] id, sender, right in
                guard let panel else { return }
                self?.invoke(id, at: sender, panel: panel, right: right)
            }
            panel.strip.scrollStatus = { [weak self, weak panel] event in
                guard let self, let panel, self.showStatus else { return }
                let raw = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.004 : event.scrollingDeltaY * 0.03
                let delta = event.isDirectionInvertedFromDevice ? -raw : raw
                self.volumeScrollAccum += delta
                let step: CGFloat = 0.04
                guard abs(self.volumeScrollAccum) >= step else { return }
                let change = Double(self.volumeScrollAccum)
                self.volumeScrollAccum = 0
                self.systemStatus.stepVolume(delta: change)
                if self._statusPanel?.isVisible != true {
                    let preview = self.systemStatus.snapshot.audio
                    if preview.canControl {
                        let base = preview.muted && change > 0 ? 0 : preview.volume
                        let pct = Int((max(0, min(1, base + change)) * 100).rounded())
                        self.notice.present(pct == 0 ? "已静音" : "音量 \(pct)%", on: panel)
                    }
                }
            }
            panel.strip.dropped = { [weak self] from, to, action in
                guard let self else { return }
                self.handoff = nil
                switch (from, to) {
                case let (.task(source), .task(target)):
                    self.drop(source, on: target, action: action)
                case let (.task(id), .drawer):
                    if let slot = self.order.slot(id), !slot.isGroup,
                       let window = self.index.windows.first(where: { slot.members.contains($0.id) }),
                       let url = self.index.apps.first(where: { $0.processIdentifier == window.pid })?.bundleURL {
                        self.launcher.store(url, inDrawer: true)
                    }
                case let (.pin(url), .drawer): self.launcher.store(url, inDrawer: true)
                case let (.pin(source), .pin(target)):
                    self.launcher.move(source, to: target, after: action == .after)
                default: break
                }
            }
            panel.strip.hoverGroup = { [weak self, weak panel] button, entered in
                guard let panel else { return }
                self?.hover(button, entered: entered, on: panel)
            }
            panel.strip.ungroup = { [weak self, weak panel] button in
                guard let self, let panel, case .task(let id) = button.item.id,
                      let slot = self.order.slot(id), slot.isGroup else { return }
                self.extract(Set(slot.members), from: id, on: panel)
            }
            panel.strip.pressBegan = { [weak self, weak panel] source in
                guard let self else { return }
                self.hoverTimer?.invalidate()
                if self.members.host === panel, case .task = source.item.id {
                    self.members.keepOpen()
                } else { self.members.dismiss() }
            }
            panel.strip.groupDrop = { [weak self, weak panel] source, point, target in
                guard let self, let panel else { return nil }
                if let target, target.item.isFolder, case .task(let id) = target.item.id {
                    if self.members.host !== panel || self.members.anchor != id {
                        self.openMembers(id, on: panel, hover: true)
                    }
                } else if target != nil || source.item.id == .task(self.members.anchor) {
                    self.members.dismiss()
                    return nil
                }
                guard self.members.host === panel, let group = panel.strip.button(for: self.members.anchor),
                      source.item.canGroup(with: group.item), group !== source else { return nil }
                return self.members.incomingDrag(at: point, overButton: target === group) ? self.members.anchor : nil
            }
            panel.strip.dragBegan = { [weak self] in
                guard let self else { return }
                self.dragSnapshot = Dictionary(uniqueKeysWithValues: self.order.slots.map { ($0.id, $0.members) })
            }
            panel.strip.groupPreview = { [weak self, weak panel] text in
                guard let panel else { return }
                if let text { self?.notice.present(text, on: panel, preview: true) }
                else { self?.notice.dismiss() }
            }
            panel.strip.dragEnded = { [weak self, weak panel] in
                self?.dragSnapshot = nil
                if self?.members.host === panel { self?.members.endIncomingDrag() }
                panel?.updatePresence()
                self?.scheduleRender()
            }
            panel.autoHide = autoHide
            return panel
        }
        render()
        if !hidden { panels.forEach { $0.orderFrontRegardless() } }
        old.forEach { $0.close() }
    }

    private func scheduleRender() {
        guard !renderScheduled else { return }
        renderScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.012) { [weak self] in
            self?.renderScheduled = false
            self?.render()
        }
    }

    private func render() {
        let displays = panels.map(\.display)
        let pins = launcher.visiblePins.map {
            BarItem(id: .pin($0), title: launcher.name($0), icon: launcher.icon($0), badge: badges.badge(for: [$0]))
        }
        let windows = index.windows
        if index.trusted {
            order.reconcile(windows.map(\.id))
            lastTrustedKeys = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, Self.handoffKey(for: $0)) })
        } else {
            if !lastTrustedKeys.isEmpty {
                handoff = order.slots.map { $0.members.compactMap { lastTrustedKeys[$0] } }.filter { !$0.isEmpty }
                lastTrustedKeys.removeAll()
                undoEdit = nil
            }
            members.dismiss()
            actions.cancelSelection()
        }
        rememberedOrder = rememberedOrder.filter { order.slot($0.key)?.isGroup == true }
        if index.trusted, let handoff, !panels.contains(where: { $0.strip.isDragging }) {
            let keys = lastTrustedKeys
            let timedOut = ProcessInfo.processInfo.systemUptime - launchTime >= 5
            if order.resume(handoff, tokens: keys, allowMissing: timedOut) {
                self.handoff = nil
                self.undoEdit = nil
                let env = self.updateEnvironment
                self.updateEnvironment = [:]
                if let raw = env["WINDOWBAR_LIVE_PAIRS"] {
                    let lookup = Dictionary(grouping: keys.keys, by: { keys[$0]! })
                    resumedPairs = raw.split(separator: ";").compactMap { token in
                        let pair = token.split(separator: ",").map(String.init)
                        guard pair.count == 2, pair.allSatisfy({ lookup[$0]?.count == 1 }) else { return nil }
                        return pair.compactMap { lookup[$0]?.first }
                    }
                }
                let hidden = Set((env["WINDOWBAR_AUTO_HIDDEN"] ?? "").split(separator: ",").map(String.init))
                let mini = Set((env["WINDOWBAR_AUTO_MINIMIZED"] ?? "").split(separator: ",").map(String.init))
                legacyHidden = Set(keys.compactMap { hidden.contains($0.value) ? $0.key : nil })
                legacy = legacyHidden.union(keys.compactMap { mini.contains($0.value) ? $0.key : nil })
            }
        }
        let apps = Dictionary(uniqueKeysWithValues: index.apps.map { ($0.processIdentifier, $0) })
        legacy = legacy.filter { id in
            guard let w = windows.first(where: { $0.id == id }) else { return false }
            return legacyHidden.contains(id) ? apps[w.pid]?.isHidden == true : w.minimized
        }
        legacyHidden.formIntersection(legacy)
        let titles = TaskTitle.distinct(windows.map { window in
            let title = window.title.isEmpty ? apps[window.pid]?.localizedName ?? "应用" : window.title
            return TaskTitle(pid: window.pid, title: title)
        })
        let focus = index.focused
        let owners = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, Display.owner(of: $0.frame, among: displays)) })
        let grouped = Set(order.slots.filter(\.isGroup).flatMap(\.members))
        let singles = windows.compactMap { window -> WindowLabels.Input? in
            let app = apps[window.pid]
            guard !grouped.contains(window.id), app?.bundleURL.map(launcher.inDrawer) != true else { return nil }
            return WindowLabels.Input(id: window.id, application: app?.bundleIdentifier ?? "pid-\(window.pid)",
                                      name: app?.localizedName ?? "应用", title: window.title,
                                      display: owners[window.id] ?? 0)
        }
        let now = ProcessInfo.processInfo.systemUptime
        let captions = labels.resolve(singles, mode: titleMode, now: now)
        labelTimer?.invalidate()
        if let release = labels.nextRefresh {
            labelTimer = Timer.scheduledTimer(withTimeInterval: max(0.01, release - now), repeats: false) {
                [weak self] _ in MainActor.assumeIsolated { self?.scheduleRender() }
            }
        }
        scheduleAvoidance(windows, apps: apps)
        actions.discardClosed(keeping: windows)
        let entries = Dictionary(uniqueKeysWithValues: zip(windows, titles).map { ($0.id, ($0, $1)) })
        for (i, panel) in panels.enumerated() {
            panel.drawerBadge = badges.badge(for: launcher.drawer)
            let tasks: [BarItem]
            if index.trusted {
                tasks = order.slots.compactMap { slot in
                    let members = slot.members.compactMap { entries[$0] }.filter {
                        owners[$0.0.id] == i
                    }
                    guard let (first, title) = members.first else { return nil }
                    let urls = members.compactMap { apps[$0.0.pid]?.bundleURL }
                    if !slot.isGroup, let url = urls.first, launcher.inDrawer(url) { return nil }
                    let badge = badges.badge(for: urls)
                    let icons = members.map { window, _ in
                        apps[window.pid]?.bundleURL.map(launcher.icon) ?? Self.fallbackIcon
                    }
                    let identifier = members.map { Self.handoffKey(for: $0.0) }.joined(separator: ",")
                    let active = members.contains { $0.0.element == focus && !$0.0.minimized && apps[$0.0.pid]?.isHidden == false }
                    let minimized = members.allSatisfy { $0.0.minimized || apps[$0.0.pid]?.isHidden == true }
                    let name = apps[first.pid]?.localizedName ?? "应用"
                    if slot.isGroup {
                        let all = slot.members.compactMap { entries[$0] }
                        let labels = all.map { $0.1 }
                        let images = all.map { entry in
                            apps[entry.0.pid]?.bundleURL.map(launcher.icon) ?? Self.fallbackIcon
                        }
                        let count = members.filter { $0.0.minimized || apps[$0.0.pid]?.isHidden == true }.count
                        let linked = slot.members.contains(where: split.isLinked) ? " · 分屏联动" : ""
                        let hint = ["窗口组 · 共 \(labels.count) 扇，本屏 \(members.count) 扇，已收起 \(count) 扇" + linked] + labels + ["悬停预览，拖动调整成员，点右上角拆分窗口组"]
                        let names = members.map { apps[$0.0.pid]?.localizedName ?? $0.1 }
                        let shortName = Set(names).count == 1 ? "\(names[0]) × \(members.count)" :
                            names.prefix(2).joined(separator: " + ") + (members.count > 2 ? " 等" : "")
                        return BarItem(id: .task(slot.id), title: shortName, icon: icons.first,
                                       help: hint.joined(separator: "\n"), active: active && !minimized, minimized: minimized,
                                       members: images, partiallyMinimized: count > 0 && !minimized,
                                       canJoinGroup: all.count == slot.members.count, windowKeys: identifier,
                                       badge: badge, applications: urls)
                    }
                    return BarItem(id: .task(slot.id), title: title, icon: icons.first,
                                   help: name == title ? title : "\(name)\n\(title)", active: active && !minimized,
                                   minimized: minimized, canJoinGroup: first.available && !first.fullScreen,
                                   windowKeys: identifier, caption: captions[first.id] ?? .icon, badge: badge, applications: urls)
                }
            } else {
                tasks = index.apps.filter { app in
                    app.bundleURL.map(launcher.inDrawer) != true
                }.map { app in
                    BarItem(id: .app(app.processIdentifier), title: app.localizedName ?? "应用",
                            icon: app.bundleURL.map(launcher.icon), active: app.isActive, minimized: app.isHidden,
                            caption: titleMode == .always ? .original : .icon,
                            applications: [app.bundleURL].compactMap { $0 })
                }
            }
            var trayItems: [BarItem] = []
            if showMonitor {
                trayItems.append(BarItem(id: .monitorStatus, title: "系统监控",
                                         help: systemMonitor.barTooltip,
                                         monitorGlyph: systemMonitor.barGlyph))
            }
            if showStatus {
                trayItems.append(contentsOf: systemStatus.barItems)
            }
            panel.render(pins: pins, tasks: tasks, needsPermission: !index.trusted, clock: clock,
                         compact: compact, statusItems: trayItems)
        }
        refreshMembers()
        split.update(panels: panels, enabled: index.trusted && !hidden, topEnabled: topSplit)
        for pair in resumedPairs where split.resumePair(pair) { scheduleRender() }
        resumedPairs.removeAll()
    }

    private func targets(_ elements: [UUID]) -> [WindowTarget] {
        let windows = Dictionary(uniqueKeysWithValues: index.windows.map { ($0.id, $0) })
        return elements.compactMap { element in
            guard let window = windows[element], window.available, let app = index.apps.first(where: { $0.processIdentifier == window.pid })
            else { return nil }
            return WindowTarget(window: window, app: app)
        }
    }

    // A group can straddle screens after a manual move. Project its local members
    // without changing their saved membership or touching a different display.
    private func localSlot(_ id: UUID, on panel: TaskbarPanel) -> WindowOrder<UUID>.Slot? {
        guard var slot = order.slot(id) else { return nil }
        if panels.count > 1 {
            let displays = panels.map(\.display)
            let screen = panels.firstIndex(of: panel)
            let local = Set(index.windows.filter { Display.owner(of: $0.frame, among: displays) == screen }.map(\.id))
            slot.members.removeAll { !local.contains($0) }
        }
        return slot.members.isEmpty ? nil : slot
    }

    private func invoke(_ id: BarItem.ID, at button: NSView, panel: TaskbarPanel, right: Bool) {
        split.cancelGesture()
        hoverTimer?.invalidate()
        members.dismiss()
        if let root = _folders?.root, right || id != .pin(root) { _folders?.dismiss() }
        if id != .launcher, _launchpad?.isVisible == true { _launchpad?.dismiss() }
        if id != .drawer, _drawer?.isVisible == true { _drawer?.dismiss() }
        let isStatusItem = id == .monitorStatus || id == .netStatus || id == .audioStatus || id == .powerStatus
        if !isStatusItem, _statusPanel?.isVisible == true { _statusPanel?.dismiss() }
        if id != .clock, _calendarPanel?.isVisible == true { _calendarPanel?.dismiss() }
        switch id {
        case .launcher:
            launchpad.toggle(from: panel, button: button, entries: launcher.applications(running: index.apps))
        case .permission:
            requestPermission()
        case .clock:
            if right {
                _calendarPanel?.dismiss()
                clockMenu().above(button)
            } else {
                notice.dismiss()
                calendarPanel.toggle(on: panel, at: button)
            }
        case .settings:
            let menu = NSMenu()
            populate(menu)
            menu.above(button)
        case .monitorStatus:
            if right {
                _statusPanel?.dismiss()
                monitorMenu().above(button)
            } else {
                notice.dismiss()
                statusPanel.toggle(.monitor, on: panel, at: button)
            }
        case .netStatus:
            if right {
                _statusPanel?.dismiss()
                networkMenu().above(button)
            } else {
                notice.dismiss()
                statusPanel.toggle(.network, on: panel, at: button)
            }
        case .audioStatus:
            if right {
                _statusPanel?.dismiss()
                audioMenu().above(button)
            } else {
                notice.dismiss()
                statusPanel.toggle(.audio, on: panel, at: button)
            }
        case .powerStatus:
            if right {
                _statusPanel?.dismiss()
                powerMenu().above(button)
            } else {
                notice.dismiss()
                statusPanel.toggle(.power, on: panel, at: button)
            }
        case .drawer:
            if right { launcher.choosePin(inDrawer: true) }
            else { showDrawer(at: button, on: panel) }
        case .pin(let url):
            if right { appMenu(url).above(button) }
            else if Launcher.isApplication(url) { launcher.open(url) }
            else {
                notice.dismiss()
                folders.toggle(url, on: panel, at: button)
            }
        case .app(let pid):
            guard let app = index.apps.first(where: { $0.processIdentifier == pid }), let url = app.bundleURL else { return }
            if right { appMenu(url).above(button) }
            else if app.isActive && !app.isHidden { app.hide() }
            else { launcher.open(url) }
        case .task(let id):
            guard let slot = localSlot(id, on: panel) else { return }
            if order.slot(id)?.isGroup == true {
                if right { groupMenu(slot, on: panel).above(button) }
                else { runGroup(id, on: panel, command: .toggle) }
            } else if let target = targets(slot.members).first {
                if right { windowMenu(target.window, on: panel.display).above(button) }
                else { perform(.toggle, target.window) }
            } else if let window = index.windows.first(where: { slot.members.contains($0.id) }) {
                if right, let url = index.apps.first(where: { $0.processIdentifier == window.pid })?.bundleURL {
                    appMenu(url).above(button)
                } else { showMember(window.id) }
            }
        case .overflow:
            let menu = NSMenu()
            for item in panel.strip.overflow {
                let option = menu.command(item.title, icon: item.icon) { [weak self, weak panel] in
                    guard let panel else { return }
                    self?.invoke(item.id, at: button, panel: panel, right: false)
                }
                option.state = item.active ? .on : .off
                option.toolTip = item.label
                if case .task(let id) = item.id, let slot = localSlot(id, on: panel) {
                    if item.isFolder { option.submenu = groupMenu(slot, on: panel) }
                    else if right, let window = targets(slot.members).first?.window {
                        option.submenu = windowMenu(window, on: panel.display)
                    }
                }
            }
            menu.above(button)
        }
    }

    private func openCalendarApp() {
        if let calendar = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") {
            launcher.open(calendar)
        }
    }

    private func clockMenu() -> NSMenu {
        let menu = NSMenu()
        menu.command("打开系统日历", symbol: "calendar") { [weak self] in self?.openCalendarApp() }
        menu.command("刷新节假日与日程", symbol: "arrow.clockwise") { [weak self] in
            self?.calendarEngine.refreshAll()
        }
        menu.addItem(.separator())
        menu.command("复制当前日期时间", symbol: "doc.on.doc") {
            let text = Date().formatted(date: .complete, time: .shortened)
            let board = NSPasteboard.general
            board.clearContents()
            board.setString(text, forType: .string)
        }
        return menu
    }

    private func monitorMenu() -> NSMenu {
        let menu = NSMenu()
        let fans = systemMonitor.snapshot.fans
        if let first = fans.first {
            let rpmText = fans.map { "\($0.actualRPM)" }.joined(separator: " / ")
            let active = FanControlPreset.matching(isManual: first.manual, targetRPM: first.targetRPM, maxRPM: first.maxRPM)
            menu.header("风扇 \(rpmText) RPM · \(active.shortTitle)")
            for preset in FanControlPreset.allCases {
                let item = menu.command(preset.menuTitle, symbol: preset == .auto ? "fanblades" : nil) { [weak self] in
                    self?.systemMonitor.applyFanPreset(preset)
                }
                item.state = preset == active ? .on : .off
            }
            menu.addItem(.separator())
        } else {
            menu.command("恢复风扇自动温控", symbol: "fanblades") { [weak self] in
                self?.systemMonitor.setFanAutoAll()
            }
            menu.addItem(.separator())
        }
        let metricsMenu = NSMenu()
        for kind in TaskbarMetricKind.allCases {
            let item = metricsMenu.command(kind.title) { [weak self] in
                self?.systemMonitor.toggleTaskbarMetric(kind)
            }
            item.state = systemMonitor.taskbarMetrics.contains(kind) ? .on : .off
        }
        menu.command("任务栏显示项", symbol: "dock.rectangle") { }.submenu = metricsMenu
        menu.addItem(.separator())
        menu.command("打开活动监视器…", symbol: "waveform.path.ecg") {
            SystemStatus.openActivityMonitor()
        }
        return menu
    }

    private func networkMenu() -> NSMenu {
        let menu = NSMenu()
        let snap = systemStatus.snapshot
        if snap.network.hasWiFi {
            menu.command(snap.network.wifiOn ? "关闭 Wi-Fi" : "打开 Wi-Fi",
                         symbol: snap.network.wifiOn ? "wifi.slash" : "wifi") { [weak self] in
                self?.systemStatus.setWiFiPower(!snap.network.wifiOn)
            }
            menu.addItem(.separator())
        }
        menu.command("网络设置…", symbol: "network") {
            SystemStatus.openSettings("x-apple.systempreferences:com.apple.Network-Settings.extension")
        }
        return menu
    }

    private func audioMenu() -> NSMenu {
        let menu = NSMenu()
        let snap = systemStatus.snapshot
        if snap.audio.canControl {
            menu.command(snap.audio.muted ? "取消静音" : "静音",
                         symbol: snap.audio.muted ? "speaker.wave.2" : "speaker.slash") { [weak self] in
                self?.systemStatus.toggleMute()
            }
        }
        if snap.audio.canMuteInput {
            menu.command(snap.audio.inputMuted ? "取消麦克风静音" : "静音麦克风",
                         symbol: snap.audio.inputMuted ? "mic.fill" : "mic.slash.fill") { [weak self] in
                self?.systemStatus.toggleMicMute()
            }
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        menu.command("声音设置…", symbol: "speaker.wave.2") {
            SystemStatus.openSettings("x-apple.systempreferences:com.apple.Sound-Settings.extension")
        }
        return menu
    }

    private func powerMenu() -> NSMenu {
        let menu = NSMenu()
        let snap = systemStatus.snapshot
        let awake = menu.command(snap.keepAwake ? "关闭防休眠" : "开启防休眠",
                                 symbol: snap.keepAwake ? "cup.and.saucer.fill" : "cup.and.saucer") { [weak self] in
            self?.systemStatus.toggleKeepAwake()
        }
        awake.state = snap.keepAwake ? .on : .off
        menu.command("清洁模式", symbol: "sparkles") { [weak self] in
            self?.systemStatus.startCleaning()
        }
        menu.command("立即熄屏", symbol: "moon.fill") {
            SystemStatus.sleepDisplay()
        }
        menu.addItem(.separator())
        if snap.battery.present {
            menu.command("电池设置…", symbol: "battery.100percent") {
                SystemStatus.openSettings("x-apple.systempreferences:com.apple.Battery-Settings.extension")
            }
        }
        menu.command("活动监视器…", symbol: "waveform.path.ecg") {
            SystemStatus.openActivityMonitor()
        }
        return menu
    }

    private func showDrawer(at button: NSView, on panel: TaskbarPanel) {
        _launchpad?.dismiss()
        cancelPresentations()
        let entries: [DrawerEntry] = launcher.drawer.flatMap { url -> [DrawerEntry] in
            let pids = Set(index.apps.filter { $0.bundleURL?.path == url.path }.map(\.processIdentifier))
            let icon = launcher.icon(url)
            let name = launcher.name(url)
            let badge = badges.badge(for: [url])
            let tasks = order.slots.compactMap { slot -> (UUID, TrackedWindow)? in
                guard !slot.isGroup, let id = slot.members.first,
                      let window = index.windows.first(where: { $0.id == id && pids.contains($0.pid) }) else { return nil }
                return (slot.id, window)
            }
            if tasks.isEmpty {
                return [DrawerEntry(url: url, task: nil, title: name, detail: pids.isEmpty ? "打开应用" : "正在运行",
                                    image: icon, badge: badge)]
            }
            let labels = TaskTitle.distinct(tasks.map { _, window in
                TaskTitle(pid: window.pid, title: window.title.isEmpty ? name : window.title)
            })
            return zip(tasks, labels).map { pair, label in
                let state = pair.1.minimized ? " · 已最小化" : ""
                return DrawerEntry(url: url, task: .task(pair.0), title: label, detail: name + state, image: icon, badge: badge)
            }
        }
        drawer.choose = { [weak self] in self?.launcher.choosePin(inDrawer: true) }
        drawer.options = { [weak self] entry in
            guard let self, case .task(let source) = entry.task,
                  let slot = self.order.slot(source), !slot.isGroup, let id = slot.members.first else { return nil }
            return self.drawerWindowMenu(id)
        }
        drawer.open = { [weak self] entry in
            guard let self else { return }
            if case .task(let id) = entry.task {
                if let slot = self.order.slot(id), let target = self.targets(slot.members).first {
                    self.perform(.show, target.window)
                } else { self.launcher.open(entry.url) }
            } else { self.launcher.open(entry.url) }
        }
        drawer.putBack = { [weak self] entry, point in
            guard let self else { return }
            self.launcher.store(entry.url, inDrawer: false)
            if let point, case .task(let source) = entry.task,
               let (target, action) = self.panels.compactMap({ $0.strip.nearestTask(to: point) }).first {
                self.drop(source, on: target, action: action)
            } else if point != nil, entry.task == nil, !self.launcher.isPinned(entry.url) {
                self.launcher.toggle(entry.url)
            }
        }
        drawer.toggle(from: panel, at: button, entries: entries)
    }

    private func scheduleAvoidance(_ windows: [TrackedWindow], apps: [pid_t: NSRunningApplication]) {
        guard avoidMaximized, !hidden, !autoHide, !panels.isEmpty else { return }
        let displays = panels.map(\.display)
        let candidates = windows.compactMap { window -> (WindowTarget, Display)? in
            guard window.available, !window.minimized, !window.fullScreen,
                  let app = apps[window.pid], !app.isHidden, let frame = window.frame else { return nil }
            let display = displays[Display.owner(of: frame, among: displays)]
            guard display.coversWorkArea(frame) || actions.hasAvoidance(window.id) else { return nil }
            return (WindowTarget(window: window, app: app), display)
        }
        avoidanceCheck?.cancel()
        guard !candidates.isEmpty else { return }
        let check = DispatchWorkItem { [weak self] in
            guard let self, self.avoidMaximized, !self.hidden, !self.autoHide else { return }
            if NSEvent.pressedMouseButtons != 0 || self.groupChanges > 0 {
                self.scheduleRender()
                return
            }
            self.actions.fitMaximized(candidates)
        }
        avoidanceCheck = check
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32, execute: check)
    }

    private func refreshAvoidance() {
        avoidanceCheck?.cancel()
        if hidden || autoHide || !avoidMaximized { actions.restoreAvoidance() }
        reconcileIndex(rescan: true)
        scheduleRender()
    }

    private func showSettings(_ page: SettingsPage? = nil) {
        dismissAllPopovers()
        if settings == nil {
            let window = SettingsWindow()
            window.model.send = { [weak self] in self?.applySetting($0) }
            window.refresh = { [weak self] in self?.refreshSettings() }
            settings = window
        }
        settings?.show(page: page)
    }

    private func refreshSettings() {
        guard let settings else { return }
        func item(_ url: URL) -> SettingsState.Item {
            SettingsState.Item(id: url, name: launcher.name(url), icon: launcher.icon(url))
        }
        let next = SettingsState(
            compact: compact, titles: titleMode, badges: mirrorBadges, showStatus: showStatus, showMonitor: showMonitor,
            glass: !UserDefaults.standard.bool(forKey: "standardGlass"), supportsGlass: Glass.supportsDock,
            autoHide: autoHide, avoid: avoidMaximized, topSplit: topSplit, fast: fastSwitching,
            precise: preciseFocus, supportsFocus: WindowServer.supportsFocus,
            favorites: launcher.library.showFavorites, customFavorites: launcher.library.hasCustomFavorites,
            customOrder: launcher.library.hasCustomOrder, pins: launcher.pinned.map(item), drawer: launcher.drawer.map(item),
            dock: dock.enabled, trusted: AXIsProcessTrusted(), thumbnails: CGPreflightScreenCaptureAccess(),
            automaticUpdates: updates.automatic, canCheck: updates.canCheck,
            pending: updates.pendingVersion, version: AppUpdates.version)
        if settings.model.state != next { settings.model.state = next }
    }

    private func applySetting(_ action: SettingsAction) {
        let prefs = UserDefaults.standard
        defer { refreshSettings() }
        switch action {
        case .compact(let value):
            dismissAllPopovers()
            compact = value
            prefs.set(value, forKey: "compactBar")
            render()
            refreshAvoidance()
        case .titles(let mode):
            titleMode = mode
            prefs.set(mode.rawValue, forKey: "titleMode")
            render()
        case .autoHide(let value):
            autoHide = value
            prefs.set(value, forKey: "autoHide")
            panels.forEach { $0.autoHide = value }
            refreshAvoidance()
        case .badges(let value):
            mirrorBadges = value
            prefs.set(!value, forKey: "hideBadges")
            badges.start(value)
        case .showStatus(let value):
            showStatus = value
            prefs.set(!value, forKey: "hideSystemStatus")
            if value {
                systemStatus.start()
            } else {
                _statusPanel?.dismiss()
                systemStatus.stop()
            }
            scheduleRender()
        case .showMonitor(let value):
            showMonitor = value
            prefs.set(!value, forKey: "hideSystemMonitor")
            systemMonitor.setAmbientSampling(value)
            if !value { _statusPanel?.dismiss() }
            scheduleRender()
        case .glass(let value):
            prefs.set(!value, forKey: "standardGlass")
            rebuildPanels()
        case .avoid(let value):
            avoidMaximized = value
            prefs.set(value, forKey: "avoidMaximized")
            refreshAvoidance()
        case .topSplit(let value):
            topSplit = value
            prefs.set(!value, forKey: "disableEdgeSplit")
            scheduleRender()
        case .fast(let value):
            fastSwitching = value
            prefs.set(!value, forKey: "useNativeMinimize")
            actions.setFastSwitching(value)
        case .precise(let value):
            preciseFocus = value
            prefs.set(!value, forKey: "standardFocus")
            actions.setPreciseFocus(value)
        case .favorites(let value):
            _launchpad?.dismiss()
            launcher.library.showFavorites = value
        case .resetFavorites: _launchpad?.dismiss(); launcher.library.resetFavorites()
        case .resetOrder: _launchpad?.dismiss(); launcher.library.resetOrder()
        case .pinApp: launcher.choosePin()
        case .pinFolder: launcher.choosePin(folder: true)
        case .addToDrawer: launcher.choosePin(inDrawer: true)
        case .open(let url):
            if Launcher.isApplication(url) { launcher.open(url) }
            else { browse(url) }
        case .unpin(let url):
            if launcher.isPinned(url) { launcher.toggle(url) }
        case .store(let url, let value):
            _drawer?.dismiss()
            launcher.store(url, inDrawer: value)
        case .dock: toggleDock()
        case .accessibility: requestPermission()
        case .thumbnails: GroupPanel.requestThumbnailAccess()
        case .automaticUpdates(let value): updates.setAutomatic(value)
        case .checkUpdates: updates.check()
        }
    }

    private var currentPanel: TaskbarPanel? {
        panels.first { $0.display.frame.contains(NSEvent.mouseLocation) } ?? panels.first
    }

    private func browse(_ url: URL) {
        guard let panel = currentPanel else { return }
        setHidden(false)
        split.cancelGesture()
        hoverTimer?.invalidate()
        members.dismiss()
        notice.dismiss()
        _launchpad?.dismiss()
        _drawer?.dismiss()
        folders.show(url, on: panel, at: panel.strip)
    }

    private func perform(_ command: WindowCommand, _ window: TrackedWindow) {
        guard let app = index.apps.first(where: { $0.processIdentifier == window.pid }) else { return }
        members.dismiss()
        drawer.dismiss()
        pending = nil
        if app.isHidden {
            switch command {
            case .show, .toggle:
                guard mayReveal([window.id]) else { return }
            default: break
            }
        }
        actions.perform(command, on: window, app: app) { [weak self] success in
            if !success { NSSound.beep() }
            if success {
                switch command {
                case .arrange, .transfer, .restore: self?.split.detach(window.id)
                default: break
                }
            }
            self?.index.refresh(pid: window.pid)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.42) { [weak self] in
                self?.index.refresh(pid: window.pid)
            }
        }
    }

    private func appMenu(_ url: URL) -> NSMenu {
        let menu = NSMenu()
        if Launcher.isApplication(url) {
            menu.command("打开" + launcher.name(url), symbol: "arrow.up.forward.app") { [weak self] in self?.launcher.open(url) }
        } else {
            menu.command("在访达中打开「" + launcher.name(url) + "」", symbol: "folder") { [weak self] in self?.launcher.open(url) }
            menu.command("浏览文件夹", symbol: "list.bullet") { [weak self] in self?.browse(url) }
        }
        addPinOption(url, to: menu)
        return menu
    }

    private func addPinOption(_ url: URL, to menu: NSMenu) {
        let pinned = launcher.isPinned(url)
        let application = Launcher.isApplication(url)
        menu.command(pinned ? (application ? "取消固定应用" : "取消固定文件夹") : "固定应用到任务栏",
                     symbol: pinned ? "pin.slash" : "pin") { [weak self] in self?.launcher.toggle(url) }
        if application {
            let stored = launcher.inDrawer(url)
            menu.command(stored ? "移出应用抽屉" : "收纳到应用抽屉", symbol: "tray.full") {
                [weak self] in self?.launcher.store(url, inDrawer: !stored)
            }
        }
    }

    private func windowMenu(_ window: TrackedWindow, on display: Display) -> NSMenu {
        let menu = NSMenu()
        let app = index.apps.first { $0.processIdentifier == window.pid }
        if !window.title.isEmpty { menu.header(window.title) }
        func add(_ title: String, _ symbol: String, _ command: WindowCommand) {
            menu.command(title, symbol: symbol) { [weak self] in self?.perform(command, window) }
        }
        add(window.minimized ? "还原窗口" : "切换到窗口", "macwindow", .show)
        if !window.minimized && !window.fullScreen && app?.isHidden != true {
            add("最小化", "minus", .minimize)
            menu.addItem(.separator())
            split.addCommands(to: menu, for: [window.id], on: display)
            let symbols = ["rectangle.lefthalf.filled", "rectangle.righthalf.filled", "arrow.up.left.and.arrow.down.right", "scope"]
            for (action, symbol) in zip(Placement.allCases, symbols) {
                add(action.rawValue, symbol, .arrange(action, display))
            }
            for destination in panels.map(\.display) where destination.screenID != display.screenID {
                add("移至「" + destination.name + "」", "display", .transfer(display, destination))
            }
            if actions.canRestore(window) { add("恢复原位置和大小", "arrow.uturn.backward", .restore) }
        }
        menu.addItem(.separator())
        if let url = app?.bundleURL { addPinOption(url, to: menu) }
        add("关闭窗口", "xmark", .close)
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) { populate(menu) }

    private func populate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        if !index.trusted {
            menu.command("启用窗口切换…", symbol: "lock.open") { [weak self] in self?.requestPermission() }
        }
        if let undoEdit, undoEdit.deadline >= ProcessInfo.processInfo.systemUptime {
            menu.command("撤销窗口组编辑", symbol: "arrow.uturn.backward") { [weak self] in self?.undoGrouping() }
        }
        if !legacy.isEmpty {
            menu.command("显示旧版自动收起的窗口（\(legacy.count) 扇）", symbol: "arrow.uturn.backward") { [weak self] in
                guard let self, !self.confirmingReveal, self.mayReveal(self.legacy) else { return }
                let targets = self.targets(Array(self.legacy))
                self.groupChanges += 1
                self.actions.group(.show, members: targets) { [weak self] result in
                    guard let self else { return }
                    self.groupChanges -= 1
                    self.legacy.formIntersection(result.failed)
                    self.legacyHidden.formIntersection(self.legacy)
                    self.index.reconcile(rescan: true)
                }
            }
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        menu.command("固定应用…", symbol: "pin") { [weak self] in self?.launcher.choosePin() }
        menu.command("固定文件夹…", symbol: "folder.badge.plus") { [weak self] in self?.launcher.choosePin(folder: true) }
        menu.command("应用抽屉", symbol: "tray.full") { [weak self] in
            guard let self, let panel = self.currentPanel else { return }
            self.setHidden(false)
            self.showDrawer(at: panel.strip, on: panel)
        }
        menu.command("管理固定项目…", symbol: "list.bullet") { [weak self] in self?.showSettings(.items) }
        menu.addItem(.separator())
        menu.command(hidden ? "显示任务栏" : "暂时隐藏任务栏", symbol: hidden ? "eye" : "eye.slash") { [weak self] in
            guard let self else { return }
            self.setHidden(!self.hidden)
        }
        menu.command("刷新窗口列表", symbol: "arrow.clockwise") { [weak self] in self?.rescan() }
        if dock.enabled {
            menu.command("恢复系统程序坞", symbol: "dock.rectangle") { [weak self] in
                self?.toggleDock()
                self?.refreshSettings()
            }
        }
        menu.addItem(.separator())
        menu.command("设置…", symbol: "gearshape") { [weak self] in self?.showSettings() }.keyEquivalent = ","
        updates.addCheck(to: menu)
        menu.addItem(.separator())
        menu.command("退出 WindowBar", symbol: "power") { NSApp.terminate(nil) }.keyEquivalent = "q"
    }

    private func setHidden(_ value: Bool) {
        hidden = value
        split.update(panels: panels, enabled: index.trusted && !value, topEnabled: topSplit)
        if value { dismissAllPopovers() }
        refreshAvoidance()
        for panel in panels {
            if value { panel.orderOut(nil) } else { panel.orderFrontRegardless() }
        }
    }

    private func requestPermission() {
        if !permissionRequested {
            permissionRequested = true
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
            _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
        } else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        rescan()
    }

    private func toggleDock() {
        do {
            if dock.enabled {
                try dock.restore()
            } else {
                let alert = NSAlert()
                alert.messageText = "在本次运行期间使用 WindowBar？"
                alert.informativeText = "系统程序坞会放在底部并自动隐藏。鼠标在边缘停留或持续推向边缘的唤醒延迟将设为 24 小时。\n\n选择「恢复系统程序坞」或正常退出即可还原。启用和还原时会重新载入程序坞，桌面可能短暂闪动。"
                alert.addButton(withTitle: "替代程序坞")
                alert.addButton(withTitle: "取消")
                guard presentModal(alert) == .alertFirstButtonReturn else { return }
                try dock.enable()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "无法完成程序坞设置"
            alert.informativeText = error.localizedDescription
            _ = presentModal(alert)
        }
        updateDisplays()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in self?.updateDisplays() }
    }
}

// MARK: - Window groups
private extension AppDelegate {
    typealias Slot = WindowOrder<UUID>.Slot

    func dismissAllPopovers() {
        _launchpad?.dismiss()
        _drawer?.dismiss()
        cancelPresentations()
    }

    func cancelPresentations() {
        _folders?.dismiss()
        _statusPanel?.dismiss()
        _calendarPanel?.dismiss()
        hoverTimer?.invalidate()
        members.dismiss()
        notice.dismiss()
        panels.forEach { $0.strip.cancelDrag() }
        actions.cancelSelection()
        pending = nil
    }

    func host(for key: UUID) -> TaskbarPanel? {
        guard let window = index.windows.first(where: { $0.id == key }), !panels.isEmpty else { return nil }
        return panels[Display.owner(of: window.frame, among: panels.map(\.display))]
    }

    /// A user may have hidden an entire app with Command-H. AppKit cannot
    /// reveal an individual non-minimized document of a hidden app in isolation.
    func mayReveal(_ ids: Set<UUID>) -> Bool {
        let affected = Set(targets(Array(ids)).filter { $0.app.isHidden }.map { $0.window.pid })
        guard !affected.isEmpty else { return true }
        let siblings = index.windows.filter { !ids.contains($0.id) && affected.contains($0.pid) && !$0.minimized }
        guard !siblings.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText = "同时显示已隐藏应用的其他窗口？"
        alert.informativeText = "macOS 会一同显示该应用的另外 \(siblings.count) 扇窗口。已经最小化的窗口保持最小化。"
        alert.addButton(withTitle: "显示")
        alert.addButton(withTitle: "取消")
        confirmingReveal = true
        defer { confirmingReveal = false }
        return presentModal(alert) == .alertFirstButtonReturn
    }

    func runGroup(_ id: UUID, on panel: TaskbarPanel, command: GroupCommand) {
        members.dismiss()
        guard index.trusted, order.slot(id)?.isGroup == true,
              let slot = localSlot(id, on: panel) else { return }
        if let pending, pending.slot == id && pending.command == command { return }
        let spaces = WindowServer.CurrentSpaces()
        let local = slot.members.filter { key in
            guard let w = index.windows.first(where: { $0.id == key }) else { return false }
            return !w.fullScreen && spaces.contains(w.number) != false
        }
        let last = split.preferredMember(in: local)
        var keys = (rememberedOrder[id] ?? []).filter(local.contains)
        keys += local.filter { !keys.contains($0) }
        if let last { keys.removeAll { $0 == last }; keys.insert(last, at: 0) }
        let batch = targets(keys)
        guard !batch.isEmpty else {
            notice.present("本屏没有可操作的成员，请从列表中选择窗口", on: panel)
            return
        }
        guard !confirmingReveal else { return }
        guard command == .minimize || mayReveal(Set(keys)) else { return }
        let refreshedBatch = targets(keys)
        guard !refreshedBatch.isEmpty else { return }
        let ticket = UUID()
        pending = (ticket, id, command)
        groupChanges += 1
        actions.group(command, members: refreshedBatch, complete: refreshedBatch.count == keys.count) { [weak self, weak panel] result in
            guard let self else { return }
            self.groupChanges -= 1
            self.scheduleRender()
            let pids = Set(refreshedBatch.map { $0.window.pid })
            pids.forEach { self.index.refresh(pid: $0) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.42) { [weak self] in
                MainActor.assumeIsolated { pids.forEach { self?.index.refresh(pid: $0) } }
            }
            guard self.pending?.ticket == ticket else { return }
            self.pending = nil
            guard !result.cancelled, let panel, self.panels.contains(panel) else { return }
            if !result.stacking.isEmpty { self.rememberedOrder[id] = result.stacking }
            let missing = keys.count - refreshedBatch.count + result.failed.count
            if missing > 0 {
                self.notice.present("\(missing) 扇窗口暂不可操作，请在成员列表中查看", on: panel)
            }
        }
    }

    func showMember(_ id: UUID) {
        members.dismiss()
        guard let window = index.windows.first(where: { $0.id == id }) else { return }
        if window.available { perform(.show, window); return }
        index.refresh(pid: window.pid)
        if window.reopenApplication, let url = index.apps.first(where: { $0.processIdentifier == window.pid })?.bundleURL {
            actions.cancelSelection()
            launcher.open(url)
        } else if let panel = host(for: id) {
            notice.present("窗口暂不可用，已重新检查", on: panel)
        }
    }

    func hover(_ button: BarButton, entered: Bool, on panel: TaskbarPanel) {
        hoverTimer?.invalidate()
        guard entered else {
            if case .task(let id) = button.item.id, members.anchor == id { members.leave() }
            return
        }
        guard case .task(let id) = button.item.id else { return }
        if members.isVisible && members.anchor == id { members.keepOpen(); return }
        guard !members.isKeyWindow else { return }
        hoverTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: false) {
            [weak self, weak button, weak panel] _ in
            MainActor.assumeIsolated {
                guard let self, let button, let panel, panel.isVisible, button.window === panel,
                      button.hovering, button.item.id == .task(id), button.item.isFolder,
                      NSEvent.pressedMouseButtons == 0, !panel.strip.isDragging, !self.members.isDragging,
                      !self.members.isKeyWindow,
                      self._drawer?.isVisible != true, self._launchpad?.isVisible != true,
                      self._folders?.isVisible != true, self._statusPanel?.isVisible != true,
                      self._calendarPanel?.isVisible != true else { return }
                self.openMembers(id, on: panel, hover: true)
            }
        }
    }

    func openMembers(_ id: UUID, on panel: TaskbarPanel, hover: Bool = false) {
        hoverTimer?.invalidate()
        guard let slot = order.slot(id), slot.isGroup,
              panels.contains(panel), !hidden else { return }
        if !hover { _drawer?.dismiss(); _launchpad?.dismiss(); _folders?.dismiss(); _statusPanel?.dismiss(); _calendarPanel?.dismiss(); split.cancelGesture() }
        notice.dismiss()
        members.present(on: panel, id: id, entries: entries(for: slot, panel: panel), hover: hover)
    }

    func refreshMembers() {
        guard members.isVisible, let panel = members.host else { return }
        guard let slot = order.slot(members.anchor), slot.isGroup,
              panels.contains(panel) else { members.dismiss(); return }
        if !members.isDragging { members.refresh(entries(for: slot, panel: panel)) }
    }

    func groupTitle(_ slot: Slot) -> String {
        let number = order.slots.filter(\.isGroup).firstIndex(where: { $0.id == slot.id }).map { $0 + 1 } ?? 1
        let names = targets(slot.members).compactMap { $0.app.localizedName }
        return "窗口组 \(number) · " + names.prefix(2).joined(separator: " + ") + "（\(slot.members.count) 扇）"
    }

    func entries(for slot: Slot, panel: TaskbarPanel) -> [GroupEntry] {
        let windows = index.windows
        let apps = Dictionary(uniqueKeysWithValues: index.apps.map { ($0.processIdentifier, $0) })
        let displays = panels.map(\.display)
        let titles = TaskTitle.distinct(windows.map { w in
            TaskTitle(pid: w.pid, title: w.title.isEmpty ? apps[w.pid]?.localizedName ?? "应用" : w.title)
        })
        let byID = Dictionary(uniqueKeysWithValues: zip(windows, titles).map { ($0.id, ($0, $1)) })
        let spaces = WindowServer.CurrentSpaces()
        let focus = index.focused
        return slot.members.compactMap { id -> GroupEntry? in
            guard let (w, title) = byID[id], let app = apps[w.pid] else { return nil }
            let minimized = w.minimized || app.isHidden || !w.available
            let focused = focus == w.element && !minimized
            let elsewhere = spaces.contains(w.number) == false
            var detail = [app.localizedName ?? "应用"]
            var badge: String?
            let ownerIndex = Display.owner(of: w.frame, among: displays)
            let other = panels.indices.contains(ownerIndex) ? panels[ownerIndex] : nil
            if let other, other !== panel { detail.append(other.display.name); badge = "其他屏幕" }
            if split.isLinked(id) { detail.append("分屏联动"); badge = badge ?? "分屏" }
            if !w.available {
                detail.append(w.reopenApplication ? "点击重新打开" : "暂不可用")
                badge = w.reopenApplication ? "重新打开" : "暂不可用"
            } else if w.fullScreen { detail.append("全屏"); badge = "全屏" }
            else if w.minimized { detail.append("已最小化"); badge = "已收起" }
            else if app.isHidden { detail.append("应用已隐藏"); badge = "已隐藏" }
            else if elsewhere { detail.append("其他桌面"); badge = "其他桌面" }
            else if focused { detail.append("前台") }
            let icon = app.bundleURL.map(launcher.icon) ?? app.icon ?? Self.fallbackIcon
            let source = !w.available || app.isHidden || elsewhere ? nil : w.number.map { ThumbnailSource(id: id, pid: w.pid, number: $0) }
            return GroupEntry(id: id, title: title, detail: detail.joined(separator: " · "), image: icon,
                              focused: focused, minimized: minimized, badge: badge, thumbnail: source)
        }
    }

    func edit(_ message: String, on panel: TaskbarPanel?, change: (inout WindowOrder<UUID>) -> Void) {
        let prior = order
        change(&order)
        guard prior != order else { return }
        handoff = nil
        _drawer?.dismiss()
        pending = nil
        actions.cancelSelection()
        undoEdit = (prior, ProcessInfo.processInfo.systemUptime + 5)
        scheduleRender()
        let undo: () -> Void = { [weak self] in self?.undoGrouping() }
        if members.isVisible, let after = order.slot(members.anchor), after.isGroup,
           prior.slot(members.anchor) != after {
            notice.dismiss()
            members.edited(message, undo: undo)
        } else {
            members.dismiss()
            if let panel, panels.contains(panel) { notice.present(message, on: panel, undo: undo) }
        }
    }

    func undoGrouping() {
        guard let undoEdit else { return }
        self.undoEdit = nil
        guard undoEdit.deadline >= ProcessInfo.processInfo.systemUptime else { return }
        actions.cancelSelection()
        pending = nil
        notice.dismiss()
        order.reconcile(index.windows.map(\.id))
        order.undo(undoEdit.order)
        refreshMembers()
        scheduleRender()
    }

    func drop(_ source: UUID, on target: UUID, action: DropAction) {
        guard let from = order.slot(source), let to = order.slot(target), let key = to.members.first else { return }
        if let dragSnapshot, dragSnapshot[source] != from.members || dragSnapshot[target] != to.members { return }
        if action == .group {
            guard canGroup(Set(from.members + to.members)) else { return }
        }
        let text = action != .group ? "已调整顺序" : (from.isGroup && to.isGroup ? "已合并窗口组" :
            (from.isGroup || to.isGroup ? "已加入窗口组" : "已创建窗口组"))
        edit(text, on: host(for: key)) { $0.drop(source, on: target, action: action) }
    }

    func canGroup(_ keys: Set<UUID>) -> Bool {
        let all = targets(Array(keys))
        return all.count == keys.count && all.allSatisfy { $0.live && !$0.window.fullScreen }
    }

    func extract(_ ids: Set<UUID>, from source: UUID, on panel: TaskbarPanel) {
        let drawer = targets(Array(ids)).filter { $0.app.bundleURL.map(launcher.inDrawer) == true }.count
        let whole = (order.slot(source)?.members.count ?? 0) - ids.count < 2
        let text = drawer > 0 ? "已移出，\(drawer) 扇窗口回到应用抽屉" : (whole ? "已拆分窗口组" : "已移出窗口组")
        edit(text, on: panel) { $0.separate(ids, from: source) }
    }

    func handleMember(_ command: GroupPanel.Command) {
        guard let panel = members.host, let slot = order.slot(members.anchor), slot.isGroup else { members.dismiss(); return }
        let id = slot.id
        switch command {
        case .show(let key): if slot.members.contains(key) { showMember(key) }
        case .extract(let key): extract([key], from: id, on: panel)
        case let .reorder(key, target, after):
            edit("已调整成员顺序", on: panel) { $0.reorder(key, in: id, relativeTo: target, after: after) }
        case let .drop(key, dest, action):
            guard let target = order.slot(dest), slot.members.contains(key),
                  action != .group || canGroup(Set([key] + target.members)) else { return }
            let message = action != .group ? "已移出窗口组" : target.isGroup ? "已移到另一个组" : "已创建窗口组"
            edit(message, on: panel) { $0.moveMember(key, from: id, onto: dest, action: action) }
        }
    }

    func drawerWindowMenu(_ key: UUID) -> NSMenu? {
        guard let panel = host(for: key) else { return nil }
        if let window = targets([key]).first?.window { return windowMenu(window, on: panel.display) }
        let menu = NSMenu()
        menu.command("重新检查窗口") { [weak self] in self?.showMember(key) }
        return menu
    }

    func groupMenu(_ local: Slot, on panel: TaskbarPanel) -> NSMenu {
        let menu = NSMenu()
        let id = local.id
        guard let slot = order.slot(id) else { return menu }
        menu.header(groupTitle(slot))
        split.addCommands(to: menu, for: local.members, on: panel.display)
        menu.command("预览窗口", symbol: "rectangle.grid.2x2") { [weak self, weak panel] in
            guard let self, let panel, self.panels.contains(panel) else { return }
            self.openMembers(id, on: panel)
        }
        let paths = Set(targets(local.members).compactMap { $0.app.bundleURL?.path })
        for url in launcher.visiblePins where paths.contains(url.path) {
            menu.command("取消固定「" + launcher.name(url) + "」", symbol: "pin.slash") { [weak self] in
                self?.launcher.toggle(url)
            }
        }
        menu.addItem(.separator())
        menu.command("拆分窗口组", symbol: "rectangle.split.2x1") { [weak self, weak panel] in
            guard let self, let panel, self.panels.contains(panel) else { return }
            self.extract(Set(slot.members), from: id, on: panel)
        }
        return menu
    }
}
