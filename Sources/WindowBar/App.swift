import AppKit
import ApplicationServices
import Combine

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
    private let aiActivity = AIActivityMonitor()
    private let trash = TrashMonitor()
    private let switcher = WindowSwitcher()
    private let switcherTap = SwitcherEventTap()
    private var focusHistory = WindowFocusHistory()
    private var switcherDisplayIndex: Int?
    private let launchAtLogin = LaunchAtLogin()
    private let exposeClose = ExposeCloseController()
    private var monitorAIActivity = !UserDefaults.standard.bool(forKey: "disableAIActivity")
    private var aiHookCopied = false
    private var hoverPreview = !UserDefaults.standard.bool(forKey: "disableHoverPreview")
    private var showLauncher = !UserDefaults.standard.bool(forKey: "hideLauncher")
    private var showDrawer = !UserDefaults.standard.bool(forKey: "hideDrawer")
    private var showTrash = !UserDefaults.standard.bool(forKey: "hideTrash")
    private var showClockCalendar = !UserDefaults.standard.bool(forKey: "hideClockCalendar")
    private var showWeather = !UserDefaults.standard.bool(forKey: "hideWeather")
    private var showControlCenter = !UserDefaults.standard.bool(forKey: "hideControlCenter")
    private var showSystemMonitor = !UserDefaults.standard.bool(forKey: "hideSystemMonitor")
    private var showBattery = !UserDefaults.standard.bool(forKey: "hideBattery")
    private var showNowPlaying = !UserDefaults.standard.bool(forKey: "hideNowPlaying")
    private var showInputSource = !UserDefaults.standard.bool(forKey: "hideInputSource")
    private var showVPN = !UserDefaults.standard.bool(forKey: "hideVPN")
    private var showAgentQuota = !UserDefaults.standard.bool(forKey: "hideAgentQuota")
    private var showWorkerDashboard = !UserDefaults.standard.bool(forKey: "hideWorkerDashboard")
    private var trayOrder: [TrayWidgetID] = TrayWidgetID.normalized(UserDefaults.standard.stringArray(forKey: "trayIconOrder"))
    private lazy var calendarTray: CalendarTrayController = {
        let c = CalendarTrayController()
        c.onWillOpen = { [weak self] in self?.dismissAllPopovers() }
        c.onSummaryChanged = { [weak self] in self?.scheduleRender() }
        return c
    }()
    private lazy var weatherTray: WeatherTrayController = {
        let c = WeatherTrayController()
        c.onWillOpen = { [weak self] in self?.dismissAllPopovers() }
        c.onSummaryChanged = { [weak self] in self?.scheduleRender() }
        return c
    }()
    private lazy var controlCenterTray: ControlCenterTrayController = {
        let c = ControlCenterTrayController()
        c.onWillOpen = { [weak self] in self?.dismissAllPopovers() }
        return c
    }()
    private lazy var vpnTray: VPNTrayController = {
        let c = VPNTrayController()
        c.onWillOpen = { [weak self] in self?.dismissAllPopovers() }
        return c
    }()
    private lazy var batteryTray: BatteryTrayController = {
        let c = BatteryTrayController()
        c.onWillOpen = { [weak self] in self?.dismissAllPopovers() }
        return c
    }()
    private lazy var systemMonitorTray: SystemMonitorTrayController = {
        let c = SystemMonitorTrayController()
        c.onWillOpen = { [weak self] in self?.dismissAllPopovers() }
        return c
    }()
    private lazy var agentQuotaTray: AgentQuotaTrayController = {
        let c = AgentQuotaTrayController()
        c.onWillOpen = { [weak self] in self?.dismissAllPopovers() }
        return c
    }()
    private lazy var workerDashboardTray: WorkerDashboardTrayController = {
        let c = WorkerDashboardTrayController()
        c.onWillOpen = { [weak self] in self?.dismissAllPopovers() }
        return c
    }()
    private lazy var nowPlayingTray: NowPlayingTrayController = {
        let c = NowPlayingTrayController()
        c.onWillOpen = { [weak self] in self?.dismissAllPopovers() }
        return c
    }()
    private var trayCancellables = Set<AnyCancellable>()
    private var switcherHotKeyEnabled = !UserDefaults.standard.bool(forKey: "disableSwitcherHotKey")
    private var switcherCombo = HotKeyCombo.load()
    private var exposeRightClickClose = !UserDefaults.standard.bool(forKey: "disableExposeRightClickClose")
    private var desktopHidden: [UInt32: [UUID]] = [:]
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
    private var relaunchingForUpdate = false
    private var launchTime = ProcessInfo.processInfo.systemUptime
    private var lastTrustedKeys: [UUID: String] = [:]
    private var fastSwitching = !UserDefaults.standard.bool(forKey: "useNativeMinimize")
    private var panels: [TaskbarPanel] = []
    private var status: NSStatusItem!
    private var settings: SettingsWindow?
    private var refreshTimer: Timer?
    private var tokens: [NSObjectProtocol] = []
    private var groupChanges = 0
    private var renderScheduled = false
    private var permissionRequested = false
    private var hidden = false
    private var autoHide = UserDefaults.standard.bool(forKey: "autoHide")
    private var wasTrusted = false
    private var confirmingReveal = false
    private static var fallbackIcon: NSImage { NSImage(named: NSImage.applicationIconName) ?? NSImage() }

    private static func handoffKey(for window: TrackedWindow) -> String {
        "\(window.pid)-\(CFHash(window.element))"
    }

    private func presentModal(_ alert: NSAlert) -> NSApplication.ModalResponse {
        NSApp.activate()
        return alert.runModal()
    }

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()
        HardwareControl.shared.restoreCaffeinateIfNeeded()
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
        badges.knownApps = { [weak self] in
            guard let self else { return [] }
            let urls = self.launcher.visiblePins + self.launcher.drawer
            return urls.map { (url: $0, name: self.launcher.name($0)) }
        }
        badges.start(mirrorBadges)
        aiActivity.changed = { [weak self] in self?.scheduleRender() }
        aiActivity.start(monitorAIActivity)
        trash.onChange = { [weak self] in self?.scheduleRender() }
        if showTrash { trash.start() }
        setupSystemTrayObservers()
        switcher.reloadEntries = { [weak self] in
            guard let self else { return [] }
            return self.switcherEntries(forDisplay: self.switcherDisplayIndex)
        }
        switcher.onAction = { [weak self] action in self?.handleSwitcherAction(action) }
        switcher.onDismiss = { [weak self] in
            self?.switcherDisplayIndex = nil
            self?.switcherTap.setSwitcherOpen(false)
        }
        switcherTap.onTrigger = { [weak self] reverse in self?.openWindowSwitcher(reverse: reverse, holdMode: true) }
        switcherTap.onStep = { [weak self] delta in self?.switcher.step(delta) }
        switcherTap.onStepRow = { [weak self] delta in self?.switcher.stepRow(delta) }
        switcherTap.onCommit = { [weak self] in self?.switcher.commitSelection() }
        switcherTap.onCancel = { [weak self] in self?.switcher.dismiss() }
        switcherTap.onCloseSelected = { [weak self] in self?.switcher.closeSelected() }
        switcherTap.onMinimizeSelected = { [weak self] in self?.switcher.minimizeSelected() }
        updateSwitcherHotKey()
        exposeClose.didCloseWindow = { [weak self] pid in
            self?.index.refresh(pid: pid)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                MainActor.assumeIsolated { self?.index.refresh(pid: pid) }
            }
        }
        exposeClose.start(exposeRightClickClose)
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
                        if note.name == NSWorkspace.didActivateApplicationNotification {
                            let bundleIDs = app.bundleIdentifier.map { [$0] } ?? []
                            let urls = app.bundleURL.map { [$0] } ?? []
                            let names = app.localizedName.map { [$0] } ?? []
                            self.badges.markSeen(urls: urls, names: names, bundleIDs: bundleIDs)
                            self.aiActivity.markSeen(bundleIDs: bundleIDs, urls: urls, names: names)
                        }
                    }
                    self.badges.refresh()
                    self.aiActivity.refresh()
                    self.scheduleFullScreenSync()
                    self.scheduleRender()
                }
            })
        }
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didWakeNotification] {
            tokens.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.dismissAllPopovers()
                    self.split.cancelGesture()
                    self.scheduleFullScreenSync()
                    self.rescan()
                }
            })
        }
        NotificationCenter.default.addObserver(self, selector: #selector(screenParametersChanged(_:)),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        startFullScreenMonitor()
        wasTrusted = index.trusted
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
            self.relaunchingForUpdate = true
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
        if dock.enabled {
            let shouldRestore: Bool
            if relaunchingForUpdate {
                shouldRestore = true
            } else {
                let alert = NSAlert()
                alert.messageText = "退出 WindowBar 前是否恢复系统程序坞？"
                alert.informativeText = "当前处于替代系统程序坞模式。\n\n选择「恢复并退出」将还原原本的程序坞位置与自动隐藏设置；选择「保留当前设置退出」会保持程序坞隐藏，下次打开 WindowBar 后仍可随时恢复。"
                alert.addButton(withTitle: "恢复并退出")
                alert.addButton(withTitle: "保留当前设置退出")
                alert.addButton(withTitle: "取消")
                switch presentModal(alert) {
                case .alertFirstButtonReturn:
                    shouldRestore = true
                case .alertSecondButtonReturn:
                    shouldRestore = false
                default:
                    return .terminateCancel
                }
            }
            if shouldRestore {
                do { try dock.restore() } catch {
                    let alert = NSAlert()
                    alert.messageText = "未能恢复系统程序坞"
                    alert.informativeText = error.localizedDescription + "\n原设置已保留。重新打开 WindowBar 后可再次选择「恢复系统程序坞」。"
                    alert.addButton(withTitle: "取消退出")
                    alert.addButton(withTitle: "仍然退出")
                    if presentModal(alert) == .alertFirstButtonReturn { return .terminateCancel }
                }
            }
        }
        avoidanceCheck?.cancel()
        actions.cancelSelection()
        if avoidMaximized { actions.restoreAvoidance() }
        actions.drain { sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        HardwareControl.shared.stopCaffeinate(clearPersistence: false)
        AppVolumeController.shared.shutdownAllTaps()
        cancelPresentations()
        split.stop()
        refreshTimer?.invalidate()
        labelTimer?.invalidate()
        fullScreenPollTimer?.invalidate()
        fullScreenSyncWorkItems.forEach { $0.cancel() }
        fullScreenSyncWorkItems.removeAll()
        badges.start(false)
        aiActivity.start(false)
        trash.stop()
        exposeClose.stop()
        switcherTap.stop()
        switcher.dismiss()
        if let appearanceObserver { NSWorkspace.shared.notificationCenter.removeObserver(appearanceObserver) }
        index.stop()
        for token in tokens { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        NotificationCenter.default.removeObserver(self)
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
        if index.trusted != previouslyTrusted {
            exposeClose.start(exposeRightClickClose)
            updateSwitcherHotKey()
            badges.refresh()
            if settings?.isVisible == true { refreshSettings() }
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
        scheduleFullScreenSync()
    }

    private func updateDisplays() { rebuildPanels(force: false) }

    private func rebuildPanels(force: Bool = true) {
        let screens = NSScreen.screens
        guard let top = screens.first?.frame.maxY else { return }
        let displays = screens.map { screen -> Display in
            let screenID = (screen.deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
            let uuid: String
            if screenID != 0, let cfUUID = CGDisplayCreateUUIDFromDisplayID(screenID)?.takeRetainedValue() {
                uuid = CFUUIDCreateString(nil, cfUUID) as String
            } else {
                uuid = ""
            }
            return Display(frame: screen.frame, visible: screen.visibleFrame, primaryTop: top,
                           screenID: screenID, uuid: uuid, name: screen.localizedName)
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
            panel.strip.dropTrash = { [weak self] urls in
                guard let self, self.showTrash else { return false }
                self.trash.recycle(urls)
                return true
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
        let pins = launcher.visiblePins.map { url in
            let name = launcher.name(url)
            let newBadge = badges.newBadge(for: [url], names: [name])
            let suffix = badges.tooltipSuffix(for: [url], names: [name])
            let ai = aiActivity.activity(urls: [url], names: [name])
            return BarItem(id: .pin(url), title: name, icon: launcher.icon(url),
                           help: suffix.map { "\(name) · \($0)" } ?? "",
                           badge: newBadge, badgeAttention: newBadge != nil, aiActivity: ai)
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
        let apps = Dictionary(index.apps.map { ($0.processIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        badges.ingestWindowTitles(windows.map { w in
            let app = apps[w.pid]
            return (url: app?.bundleURL, appName: app?.localizedName ?? "", bundleID: app?.bundleIdentifier, title: w.title, isActive: app?.isActive == true)
        })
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
        if let focus, let focusedWindow = windows.first(where: { $0.element == focus && !$0.minimized }) {
            focusHistory.recordFocus(focusedWindow.id)
        }
        focusHistory.prune(keeping: Set(windows.map(\.id)))
        let owners = Dictionary(uniqueKeysWithValues: windows.map {
            ($0.id, Display.owner(of: $0.frame, displayUUID: $0.displayUUID, among: displays))
        })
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
        syncFullScreenVisibility()
        scheduleAvoidance(windows, apps: apps)
        actions.discardClosed(keeping: windows)
        let entries = Dictionary(uniqueKeysWithValues: zip(windows, titles).map { ($0.id, ($0, $1)) })
        for (i, panel) in panels.enumerated() {
            panel.drawerBadge = badges.newBadge(for: launcher.drawer, names: launcher.drawer.map(launcher.name))
            let tasks: [BarItem]
            if index.trusted {
                tasks = order.slots.compactMap { slot in
                    let members = slot.members.compactMap { entries[$0] }.filter {
                        owners[$0.0.id] == i
                    }
                    guard let (first, title) = members.first else { return nil }
                    let urls = members.compactMap { apps[$0.0.pid]?.bundleURL }
                    let memberNames = members.compactMap { apps[$0.0.pid]?.localizedName }
                    let memberBundleIDs = members.compactMap { apps[$0.0.pid]?.bundleIdentifier }
                    if !slot.isGroup, let url = urls.first, launcher.inDrawer(url) { return nil }
                    let badge = badges.newBadge(for: urls, names: memberNames, bundleIDs: memberBundleIDs)
                    let badgeAttention = badge != nil
                    let ai = aiActivity.activity(bundleIDs: memberBundleIDs, urls: urls, names: memberNames)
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
                                       badge: badge, badgeAttention: badgeAttention, aiActivity: ai, applications: urls)
                    }
                    let baseHelp = name == title ? title : "\(name)\n\(title)"
                    let suffix = badges.tooltipSuffix(for: urls, names: memberNames, bundleIDs: memberBundleIDs)
                    let screenHelp = first.fullScreen ? "\(baseHelp)\n原生全屏（点击切换，无法最小化）" : baseHelp
                    let fullHelp = suffix.map { "\(screenHelp)\n\($0)" } ?? screenHelp
                    return BarItem(id: .task(slot.id), title: title, icon: icons.first,
                                   help: fullHelp, active: active && !minimized,
                                   minimized: minimized, fullScreen: first.fullScreen,
                                   canJoinGroup: first.available && !first.fullScreen,
                                   windowKeys: identifier, caption: captions[first.id] ?? .icon,
                                   badge: badge, badgeAttention: badgeAttention, aiActivity: ai, applications: urls)
                }
            } else {
                tasks = index.apps.filter { app in
                    app.bundleURL.map(launcher.inDrawer) != true
                }.map { app in
                    let urls = [app.bundleURL].compactMap { $0 }
                    let names = [app.localizedName].compactMap { $0 }
                    let bundleIDs = [app.bundleIdentifier].compactMap { $0 }
                    let badge = badges.newBadge(for: urls, names: names, bundleIDs: bundleIDs)
                    let ai = aiActivity.activity(bundleIDs: bundleIDs, urls: urls, names: names)
                    return BarItem(id: .app(app.processIdentifier), title: app.localizedName ?? "应用",
                                   icon: app.bundleURL.map(launcher.icon), active: app.isActive, minimized: app.isHidden,
                                   caption: titleMode == .always ? .original : .icon,
                                   badge: badge, badgeAttention: badge != nil, aiActivity: ai, applications: urls)
                }
            }
            let trashItem: BarItem? = showTrash ? BarItem(
                id: .trash,
                title: "废纸篓",
                icon: trash.icon,
                help: trash.isFull ? "废纸篓（有项目）· 拖入文件以移到废纸篓，右键清倒" : "废纸篓（空）· 拖入文件以移到废纸篓"
            ) : nil
            let screenID = panel.display.screenID
            let desktopActive = hasRestorableDesktopWindows(on: screenID)
            let desktopItem = BarItem(
                id: .showDesktop,
                title: desktopActive ? "恢复窗口" : "显示桌面",
                help: desktopActive ? "再次点击恢复已收起的窗口" : "一键显示桌面（收起当前屏幕窗口）",
                active: desktopActive
            )
            let (nowPlayingItem, nowPlayingW, nowPlayingControls) = makeNowPlayingIsland()
            let (rightTrayEntries, rightTrayDividers) = makeRightTrayEntries(screenW: panel.display.visible.width)
            panel.render(pins: pins, tasks: tasks, needsPermission: !index.trusted,
                         launcher: showLauncher, drawer: showDrawer, trash: trashItem,
                         showDesktop: desktopItem,
                         nowPlaying: nowPlayingItem, nowPlayingWidth: nowPlayingW,
                         nowPlayingControls: nowPlayingControls,
                         rightTrayEntries: rightTrayEntries, rightTrayDividers: rightTrayDividers)
        }
        refreshMembers()
        if switcher.isVisible { switcher.refreshEntries(switcherEntries(forDisplay: switcherDisplayIndex)) }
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
            let local = Set(index.windows.filter {
                Display.owner(of: $0.frame, displayUUID: $0.displayUUID, among: displays) == screen
            }.map(\.id))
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
        switch id {
        case .launcher:
            launchpad.toggle(from: panel, button: button, entries: launcher.applications(running: index.apps))
        case .permission:
            requestPermission()
        case .clock:
            if right {
                calendarTray.contextMenu(for: panel, anchor: button).above(button)
            } else {
                calendarTray.toggle(above: panel, anchor: button)
            }
        case .weather:
            if right {
                weatherTray.refreshNow()
            } else {
                weatherTray.toggle(above: panel, anchor: button)
            }
        case .controlCenter:
            controlCenterTray.toggle(above: panel, anchor: button, tab: right ? .connectivity : .controlCenter)
        case .vpn:
            if right {
                let p = ProxyVPNController.shared
                if p.apiConnected {
                    p.setMode(p.mode == .direct ? .rule : .direct)
                } else {
                    p.toggleSystemProxy()
                }
            } else {
                vpnTray.toggle(above: panel, anchor: button)
            }
        case .battery:
            if right {
                batteryTray.contextMenu().above(button)
            } else {
                batteryTray.toggle(above: panel, anchor: button)
            }
        case .inputSource:
            if right {
                InputSourceController.shared.cycleNext()
            } else {
                InputSourceController.shared.buildMenu().above(button)
            }
        case .systemMonitor:
            systemMonitorTray.toggle(above: panel, anchor: button)
        case .agentQuota:
            if right {
                AgentQuotaStore.shared.refreshNow()
            } else {
                agentQuotaTray.toggle(above: panel, anchor: button)
            }
        case .workerDashboard:
            if right {
                workerDashboardTray.contextMenu(for: panel, anchor: button).above(button)
            } else {
                workerDashboardTray.toggle(above: panel, anchor: button)
            }
        case .nowPlaying:
            if right {
                NowPlayingEngine.shared.togglePlayPause()
            } else {
                nowPlayingTray.toggle(above: panel, anchor: button)
            }
        case .nowPlayingPrev:
            NowPlayingEngine.shared.previousTrack()
        case .nowPlayingPlayPause:
            NowPlayingEngine.shared.togglePlayPause()
        case .nowPlayingNext:
            NowPlayingEngine.shared.nextTrack()
        case .settings:
            let menu = NSMenu()
            populate(menu)
            menu.above(button)
        case .drawer:
            if right { launcher.choosePin(inDrawer: true) }
            else { showDrawer(at: button, on: panel) }
        case .trash:
            if right { trashMenu().above(button) }
            else { trash.openInFinder() }
        case .showDesktop:
            toggleShowDesktop(on: panel)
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

    private func showDrawer(at button: NSView, on panel: TaskbarPanel) {
        _launchpad?.dismiss()
        cancelPresentations()
        let entries: [DrawerEntry] = launcher.drawer.flatMap { url -> [DrawerEntry] in
            let pids = Set(index.apps.filter { $0.bundleURL?.path == url.path }.map(\.processIdentifier))
            let icon = launcher.icon(url)
            let name = launcher.name(url)
            let badge = badges.newBadge(for: [url], names: [launcher.name(url)])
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
            let ownerIndex = Display.owner(of: frame, among: displays)
            guard !panels[ownerIndex].hiddenForFullScreen else { return nil }
            let display = displays[ownerIndex]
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
        launchAtLogin.refresh()
        let next = SettingsState(
            titles: titleMode, badges: mirrorBadges,
            aiActivity: monitorAIActivity, aiHookCopied: aiHookCopied,
            hoverPreview: hoverPreview, showLauncher: showLauncher, showDrawer: showDrawer,
            showTrash: showTrash,
            showClockCalendar: showClockCalendar, showWeather: showWeather,
            showControlCenter: showControlCenter,
            showSystemMonitor: showSystemMonitor, showBattery: showBattery, showNowPlaying: showNowPlaying,
            showInputSource: showInputSource, showVPN: showVPN, showAgentQuota: showAgentQuota,
            showWorkerDashboard: showWorkerDashboard, trayOrder: trayOrder,
            glass: !UserDefaults.standard.bool(forKey: "standardGlass"), supportsGlass: Glass.supportsDock,
            autoHide: autoHide, avoid: avoidMaximized, topSplit: topSplit,
            switcherHotKey: switcherHotKeyEnabled, switcherCombo: switcherCombo,
            exposeRightClickClose: exposeRightClickClose, fast: fastSwitching,
            precise: preciseFocus, supportsFocus: WindowServer.supportsFocus,
            favorites: launcher.library.showFavorites, customFavorites: launcher.library.hasCustomFavorites,
            customOrder: launcher.library.hasCustomOrder, pins: launcher.pinned.map(item), drawer: launcher.drawer.map(item),
            dock: dock.enabled, launchAtLogin: launchAtLogin.isEnabled,
            launchAtLoginNeedsApproval: launchAtLogin.needsApproval,
            trusted: AXIsProcessTrusted(), thumbnails: CGPreflightScreenCaptureAccess(),
            automaticUpdates: updates.automatic, canCheck: updates.canCheck,
            pending: updates.pendingVersion, version: AppUpdates.version)
        if settings.model.state != next { settings.model.state = next }
    }

    private func applySetting(_ action: SettingsAction) {
        let prefs = UserDefaults.standard
        defer { refreshSettings() }
        switch action {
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
        case .aiActivity(let value):
            monitorAIActivity = value
            prefs.set(!value, forKey: "disableAIActivity")
            aiActivity.start(value)
        case .openAIStatusDir:
            aiActivity.openStatusDirectory()
        case .copyAIHookScript:
            aiActivity.copyHookSnippet()
            aiHookCopied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak self] in
                MainActor.assumeIsolated {
                    self?.aiHookCopied = false
                    if self?.settings?.isVisible == true { self?.refreshSettings() }
                }
            }
        case .hoverPreview(let value):
            hoverPreview = value
            prefs.set(!value, forKey: "disableHoverPreview")
            if !value && members.singleWindow { members.dismiss() }
        case .showLauncher(let value):
            showLauncher = value
            prefs.set(!value, forKey: "hideLauncher")
            if !value { _launchpad?.dismiss() }
            scheduleRender()
        case .showDrawer(let value):
            showDrawer = value
            prefs.set(!value, forKey: "hideDrawer")
            if !value { _drawer?.dismiss() }
            scheduleRender()
        case .showTrash(let value):
            showTrash = value
            prefs.set(!value, forKey: "hideTrash")
            if value { trash.start() } else { trash.stop() }
            scheduleRender()
        case .showClockCalendar(let value):
            showClockCalendar = value
            prefs.set(!value, forKey: "hideClockCalendar")
            if !value { calendarTray.closePopover() }
            scheduleRender()
        case .showWeather(let value):
            showWeather = value
            prefs.set(!value, forKey: "hideWeather")
            if !value { weatherTray.closePopover() }
            scheduleRender()
        case .showControlCenter(let value):
            showControlCenter = value
            prefs.set(!value, forKey: "hideControlCenter")
            if !value { controlCenterTray.closePopover() }
            scheduleRender()
        case .showSystemMonitor(let value):
            showSystemMonitor = value
            prefs.set(!value, forKey: "hideSystemMonitor")
            if !value { systemMonitorTray.closePopover() }
            scheduleRender()
        case .showBattery(let value):
            showBattery = value
            prefs.set(!value, forKey: "hideBattery")
            if !value { batteryTray.closePopover() }
            scheduleRender()
        case .showNowPlaying(let value):
            showNowPlaying = value
            prefs.set(!value, forKey: "hideNowPlaying")
            if !value { nowPlayingTray.closePopover() }
            scheduleRender()
        case .showInputSource(let value):
            showInputSource = value
            prefs.set(!value, forKey: "hideInputSource")
            scheduleRender()
        case .showVPN(let value):
            showVPN = value
            prefs.set(!value, forKey: "hideVPN")
            if !value { vpnTray.closePopover() }
            scheduleRender()
        case .showAgentQuota(let value):
            showAgentQuota = value
            prefs.set(!value, forKey: "hideAgentQuota")
            if !value { agentQuotaTray.closePopover() }
            scheduleRender()
        case .showWorkerDashboard(let value):
            showWorkerDashboard = value
            prefs.set(!value, forKey: "hideWorkerDashboard")
            WorkerDashboardStore.shared.setEnabled(value)
            if !value { workerDashboardTray.closePopover() }
            scheduleRender()
        case .moveTrayWidget(let widget, let delta):
            guard let idx = trayOrder.firstIndex(of: widget) else { break }
            let target = idx + delta
            guard target >= 0 && target < trayOrder.count else { break }
            trayOrder.swapAt(idx, target)
            prefs.set(trayOrder.map(\.rawValue), forKey: "trayIconOrder")
            scheduleRender()
        case .resetTrayOrder:
            trayOrder = TrayWidgetID.defaultOrder
            prefs.removeObject(forKey: "trayIconOrder")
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
        case .switcherHotKey(let value):
            switcherHotKeyEnabled = value
            prefs.set(!value, forKey: "disableSwitcherHotKey")
            updateSwitcherHotKey()
        case .switcherCombo(let combo):
            switcherCombo = combo
            combo.save(to: prefs)
            updateSwitcherHotKey()
        case .resetSwitcherCombo:
            switcherCombo = .defaultSwitcher
            switcherCombo.save(to: prefs)
            updateSwitcherHotKey()
        case .exposeRightClickClose(let value):
            exposeRightClickClose = value
            prefs.set(!value, forKey: "disableExposeRightClickClose")
            exposeClose.start(value)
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
        case .launchAtLogin(let value): launchAtLogin.setEnabled(value)
        case .openLoginItems: launchAtLogin.openLoginItems()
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

    private func canQuit(_ app: NSRunningApplication) -> Bool {
        !app.isTerminated
            && app.processIdentifier != ProcessInfo.processInfo.processIdentifier
            && app.bundleIdentifier != "com.apple.finder"
    }

    private func runningApplications(for url: URL) -> [NSRunningApplication] {
        let std = url.standardizedFileURL.path
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
        return NSWorkspace.shared.runningApplications.filter { app in
            guard canQuit(app),
                  app.activationPolicy == .regular || app.activationPolicy == .accessory,
                  let appURL = app.bundleURL else { return false }
            let appStd = appURL.standardizedFileURL.path
            return appStd == std || appStd == resolved || appURL.resolvingSymlinksInPath().standardizedFileURL.path == resolved
        }
    }

    private func quitApplications(_ apps: [NSRunningApplication]) {
        var pids: [pid_t] = []
        var seen = Set<pid_t>()
        for app in apps where canQuit(app) && seen.insert(app.processIdentifier).inserted {
            app.terminate()
            pids.append(app.processIdentifier)
        }
        guard !pids.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.index.reconcile()
                for pid in pids { self.index.refresh(pid: pid) }
            }
        }
    }

    private func appMenu(_ url: URL) -> NSMenu {
        let menu = NSMenu()
        if Launcher.isApplication(url) {
            menu.command("打开" + launcher.name(url), symbol: "arrow.up.forward.app") { [weak self] in self?.launcher.open(url) }
            menu.command("打开应用设置…", symbol: "gearshape") { [weak self] in self?.openApplicationSettings(for: url) }
        } else {
            menu.command("在访达中打开「" + launcher.name(url) + "」", symbol: "folder") { [weak self] in self?.launcher.open(url) }
            menu.command("浏览文件夹", symbol: "list.bullet") { [weak self] in self?.browse(url) }
        }
        addPinOption(url, to: menu)
        if Launcher.isApplication(url) {
            let running = runningApplications(for: url)
            if !running.isEmpty {
                menu.addItem(.separator())
                menu.command("完全退出应用", symbol: "power") { [weak self] in self?.quitApplications(running) }
            }
        }
        return menu
    }

    private func openApplicationSettings(for url: URL) {
        if let app = runningApplications(for: url).first {
            openApplicationSettings(app: app)
            return
        }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: cfg) { [weak self] launched, _ in
            guard let launched else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) {
                MainActor.assumeIsolated {
                    self?.triggerSettingsMenu(forPID: launched.processIdentifier)
                }
            }
        }
    }

    private func openApplicationSettings(app: NSRunningApplication) {
        if app.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            showSettings()
            return
        }
        app.unhide()
        app.activate(options: [.activateAllWindows])
        let pid = app.processIdentifier
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { [weak self] in
            MainActor.assumeIsolated {
                self?.triggerSettingsMenu(forPID: pid)
            }
        }
    }

    private func triggerSettingsMenu(forPID pid: pid_t) {
        if Self.pressSettingsMenuItem(pid: pid) { return }
        // Fallback: send standard macOS Cmd+, shortcut directly to the target app
        guard let src = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: src, virtualKey: 43, keyDown: true),
              let up = CGEvent(keyboardEventSource: src, virtualKey: 43, keyDown: false) else { return }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(pid)
        up.postToPid(pid)
    }

    private static func pressSettingsMenuItem(pid: pid_t) -> Bool {
        let appEl = AXUIElementCreateApplication(pid)
        var barRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXMenuBarAttribute as CFString, &barRef) == .success,
              let bar = barRef else { return false }
        let barEl = bar as! AXUIElement
        var topRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(barEl, kAXChildrenAttribute as CFString, &topRef) == .success,
              let topItems = topRef as? [AXUIElement], topItems.count > 1 else { return false }

        // Check the application menu (index 1) first, then fallback to other menus if needed
        let orderedMenus = [topItems[1]] + Array(topItems.dropFirst(2))
        var titleFallbackMatch: AXUIElement? = nil

        for topItem in orderedMenus {
            var subRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(topItem, kAXChildrenAttribute as CFString, &subRef) == .success,
                  let menus = subRef as? [AXUIElement], let menu = menus.first else { continue }
            var itemsRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(menu, kAXChildrenAttribute as CFString, &itemsRef) == .success,
                  let entries = itemsRef as? [AXUIElement] else { continue }

            for entry in entries {
                var cmdRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(entry, kAXMenuItemCmdCharAttribute as CFString, &cmdRef) == .success,
                   let ch = cmdRef as? String, ch == "," {
                    var modRef: CFTypeRef?
                    let mods = (AXUIElementCopyAttributeValue(entry, kAXMenuItemCmdModifiersAttribute as CFString, &modRef) == .success)
                        ? (modRef as? Int ?? 0) : 0
                    // 0 == Cmd only in AXMenuItemModifiers
                    if mods == 0 {
                        if AXUIElementPerformAction(entry, kAXPressAction as CFString) == .success {
                            return true
                        }
                    }
                }
                if titleFallbackMatch == nil {
                    var titleRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(entry, kAXTitleAttribute as CFString, &titleRef) == .success,
                       let rawTitle = titleRef as? String {
                        let clean = rawTitle.replacingOccurrences(of: "…", with: "")
                            .replacingOccurrences(of: "...", with: "")
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        let lower = clean.lowercased()
                        if clean == "设置" || clean == "偏好设置" || lower == "settings" || lower == "preferences" {
                            titleFallbackMatch = entry
                        }
                    }
                }
            }
        }

        if let fallback = titleFallbackMatch {
            return AXUIElementPerformAction(fallback, kAXPressAction as CFString) == .success
        }
        return false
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
        if let app {
            menu.command("打开应用设置…", symbol: "gearshape") { [weak self] in self?.openApplicationSettings(app: app) }
        }
        if let url = app?.bundleURL { addPinOption(url, to: menu) }
        add("关闭窗口", "xmark", .close)
        if let app, canQuit(app) {
            menu.command("完全退出应用", symbol: "power") { [weak self] in self?.quitApplications([app]) }
        }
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
        menu.command("切换窗口… (\(switcherCombo.displayString))", symbol: "rectangle.on.rectangle") { [weak self] in
            self?.toggleWindowSwitcher()
        }
        let desktopActive = currentPanel.map { hasRestorableDesktopWindows(on: $0.display.screenID) } ?? false
        menu.command(desktopActive ? "恢复桌面窗口" : "显示桌面", symbol: "macwindow.on.rectangle") { [weak self] in
            guard let self, let panel = self.currentPanel else { return }
            self.toggleShowDesktop(on: panel)
        }
        menu.addItem(.separator())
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

    private var fullScreenSyncWorkItems: [DispatchWorkItem] = []
    private var fullScreenPollTimer: Timer?

    private func startFullScreenMonitor() {
        fullScreenPollTimer?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncFullScreenVisibility() }
        }
        timer.tolerance = 0.35
        fullScreenPollTimer = timer
    }

    private func scheduleFullScreenSync() {
        fullScreenSyncWorkItems.forEach { $0.cancel() }
        fullScreenSyncWorkItems.removeAll()
        syncFullScreenVisibility()
        for delay in [0.25, 0.65] {
            let item = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated { self?.syncFullScreenVisibility() }
            }
            fullScreenSyncWorkItems.append(item)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        }
    }

    private func syncFullScreenVisibility() {
        guard !panels.isEmpty else { return }
        let catalog = WindowServer.SpaceCatalog()
        let candidates = WindowServer.fullScreenCandidates(trackedWindows: index.windows)
        for (i, panel) in panels.enumerated() {
            let isFS = catalog.isDisplayInFullScreen(uuid: panel.display.uuid, isPrimary: i == 0)
                || WindowServer.isDisplayCaptured(panel.display.screenID)
                || WindowServer.isDisplayCoveredByFullScreenWindow(
                    display: panel.display,
                    candidates: candidates,
                    axTrusted: index.trusted
                )
            if isFS && !panel.hiddenForFullScreen {
                dismissAllPopovers()
            }
            panel.setHiddenForFullScreen(isFS, globallyHidden: hidden)
        }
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
                alert.messageText = "启用替代系统程序坞模式？"
                alert.informativeText = "系统程序坞会放在底部并自动隐藏。鼠标在边缘停留或持续推向边缘的唤醒延迟将设为 24 小时。\n\n可随时选择「恢复系统程序坞」，退出 WindowBar 时也会提示是否恢复。启用和还原时会重新载入程序坞，桌面可能短暂闪动。"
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
        calendarTray.closePopover()
        weatherTray.closePopover()
        controlCenterTray.closePopover()
        vpnTray.closePopover()
        batteryTray.closePopover()
        systemMonitorTray.closePopover()
        agentQuotaTray.closePopover()
        workerDashboardTray.closePopover()
        nowPlayingTray.closePopover()
        switcher.dismiss()
        cancelPresentations()
    }

    func cancelPresentations() {
        _folders?.dismiss()
        hoverTimer?.invalidate()
        members.dismiss()
        notice.dismiss()
        panels.forEach { $0.strip.cancelDrag() }
        actions.cancelSelection()
        pending = nil
    }

    func host(for key: UUID) -> TaskbarPanel? {
        guard let window = index.windows.first(where: { $0.id == key }), !panels.isEmpty else { return nil }
        return panels[Display.owner(of: window.frame, displayUUID: window.displayUUID, among: panels.map(\.display))]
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
        if window.available || (window.fullScreen && window.number != nil) { perform(.show, window); return }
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
        let isGroup = button.item.isFolder
        guard isGroup || hoverPreview else { return }
        if members.isVisible && members.anchor == id { members.keepOpen(); return }
        guard !members.isKeyWindow else { return }
        hoverTimer = Timer.scheduledTimer(withTimeInterval: isGroup ? 0.25 : 0.28, repeats: false) {
            [weak self, weak button, weak panel] _ in
            MainActor.assumeIsolated {
                guard let self, let button, let panel, panel.isVisible, button.window === panel,
                      button.hovering, button.item.id == .task(id),
                      (button.item.isFolder || self.hoverPreview),
                      NSEvent.pressedMouseButtons == 0, !panel.strip.isDragging, !self.members.isDragging,
                      !self.members.isKeyWindow, !self.switcher.isVisible,
                      self._drawer?.isVisible != true, self._launchpad?.isVisible != true, self._folders?.isVisible != true else { return }
                self.openMembers(id, on: panel, hover: true, singleWindow: !button.item.isFolder)
            }
        }
    }

    func openMembers(_ id: UUID, on panel: TaskbarPanel, hover: Bool = false, singleWindow: Bool = false) {
        hoverTimer?.invalidate()
        guard let slot = order.slot(id), (slot.isGroup || singleWindow),
              panels.contains(panel), !hidden else { return }
        if !hover { _drawer?.dismiss(); _launchpad?.dismiss(); _folders?.dismiss(); switcher.dismiss(); split.cancelGesture() }
        notice.dismiss()
        let items = entries(for: slot, panel: panel)
        guard !items.isEmpty else { return }
        members.present(on: panel, id: id, entries: items, hover: hover, singleWindow: singleWindow && !slot.isGroup)
    }

    func refreshMembers() {
        guard members.isVisible, let panel = members.host else { return }
        guard let slot = order.slot(members.anchor), (slot.isGroup || members.singleWindow),
              panels.contains(panel) else { members.dismiss(); return }
        if !members.isDragging {
            let items = entries(for: slot, panel: panel)
            if items.isEmpty { members.dismiss() }
            else { members.refresh(items) }
        }
    }

    func groupTitle(_ slot: Slot) -> String {
        let number = order.slots.filter(\.isGroup).firstIndex(where: { $0.id == slot.id }).map { $0 + 1 } ?? 1
        let names = targets(slot.members).compactMap { $0.app.localizedName }
        return "窗口组 \(number) · " + names.prefix(2).joined(separator: " + ") + "（\(slot.members.count) 扇）"
    }

    func entries(for slot: Slot, panel: TaskbarPanel) -> [GroupEntry] {
        let windows = index.windows
        let apps = Dictionary(index.apps.map { ($0.processIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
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
            let ownerIndex = Display.owner(of: w.frame, displayUUID: w.displayUUID, among: displays)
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
            let ai = aiActivity.activity(
                bundleIDs: app.bundleIdentifier.map { [$0] } ?? [],
                urls: app.bundleURL.map { [$0] } ?? [],
                names: app.localizedName.map { [$0] } ?? []
            )
            return GroupEntry(id: id, title: title, detail: detail.joined(separator: " · "), image: icon,
                              focused: focused, minimized: minimized, badge: badge, aiActivity: ai, thumbnail: source)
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
        guard let panel = members.host, let slot = order.slot(members.anchor),
              (slot.isGroup || members.singleWindow) else { members.dismiss(); return }
        let id = slot.id
        switch command {
        case .show(let key):
            if slot.members.contains(key) {
                members.dismiss()
                showMember(key)
            }
        case .close(let key):
            if let window = targets([key]).first?.window { perform(.close, window) }
        case .minimize(let key):
            if let window = targets([key]).first?.window { perform(.toggle, window) }
        case let .arrange(key, placement):
            if let window = targets([key]).first?.window { perform(.arrange(placement, panel.display), window) }
        case .extract(let key):
            guard slot.isGroup else { return }
            extract([key], from: id, on: panel)
        case let .reorder(key, target, after):
            guard slot.isGroup else { return }
            edit("已调整成员顺序", on: panel) { $0.reorder(key, in: id, relativeTo: target, after: after) }
        case let .drop(key, dest, action):
            guard slot.isGroup, let target = order.slot(dest), slot.members.contains(key),
                  action != .group || canGroup(Set([key] + target.members)) else { return }
            let message = action != .group ? "已移出窗口组" : target.isGroup ? "已移到另一个组" : "已创建窗口组"
            edit(message, on: panel) { $0.moveMember(key, from: id, onto: dest, action: action) }
        }
    }

    // MARK: - Trash, Show Desktop & Cross-Screen Window Switcher

    func trashMenu() -> NSMenu {
        let menu = NSMenu()
        menu.command("打开废纸篓", symbol: "trash") { [weak self] in self?.trash.openInFinder() }
        menu.addItem(.separator())
        let empty = menu.command("清倒废纸篓…", symbol: "trash.slash") { [weak self] in
            guard let self else { return }
            self.trash.emptyTrash { self.presentModal($0) }
        }
        empty.isEnabled = trash.isFull
        return menu
    }

    func hasRestorableDesktopWindows(on screenID: UInt32) -> Bool {
        guard let saved = desktopHidden[screenID], !saved.isEmpty else { return false }
        let windows = Dictionary(uniqueKeysWithValues: index.windows.map { ($0.id, $0) })
        let apps = Dictionary(index.apps.map { ($0.processIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        return saved.contains { id in
            guard let w = windows[id], let app = apps[w.pid] else { return false }
            return w.minimized || app.isHidden
        }
    }

    func toggleShowDesktop(on panel: TaskbarPanel) {
        dismissAllPopovers()
        split.cancelGesture()
        let screenID = panel.display.screenID
        if hasRestorableDesktopWindows(on: screenID), let saved = desktopHidden[screenID] {
            desktopHidden[screenID] = nil
            let restoreTargets = targets(saved).filter { $0.window.minimized || $0.app.isHidden }
            guard !restoreTargets.isEmpty else { scheduleRender(); return }
            groupChanges += 1
            actions.group(.show, members: restoreTargets, complete: false) { [weak self] _ in
                guard let self else { return }
                self.groupChanges -= 1
                self.index.reconcile(rescan: true)
                self.scheduleRender()
            }
            return
        }

        guard let screenIdx = panels.firstIndex(of: panel) else { return }
        let displays = panels.map(\.display)
        let apps = Dictionary(index.apps.map { ($0.processIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        let spaces = WindowServer.CurrentSpaces()
        let visibleIDs = index.windows.compactMap { w -> UUID? in
            guard w.available, !w.minimized, !w.fullScreen, !w.reopenApplication,
                  let app = apps[w.pid], !app.isHidden,
                  spaces.contains(w.number) != false,
                  Display.owner(of: w.frame, displayUUID: w.displayUUID, among: displays) == screenIdx else { return nil }
            return w.id
        }
        let hideTargets = targets(visibleIDs)
        guard !hideTargets.isEmpty else { return }
        desktopHidden[screenID] = visibleIDs
        groupChanges += 1
        actions.group(.minimize, members: hideTargets, complete: false) { [weak self] result in
            guard let self else { return }
            self.groupChanges -= 1
            let hiddenIDs = visibleIDs.filter { !result.failed.contains($0) }
            if hiddenIDs.isEmpty { self.desktopHidden[screenID] = nil }
            else { self.desktopHidden[screenID] = hiddenIDs }
            self.index.reconcile(rescan: true)
            self.scheduleRender()
        }
    }

    func updateSwitcherHotKey() {
        switcherTap.start(enabled: switcherHotKeyEnabled, combo: switcherCombo)
    }

    func toggleWindowSwitcher() {
        if switcher.isVisible {
            switcher.dismiss()
            return
        }
        openWindowSwitcher(reverse: false, holdMode: false)
    }

    func openWindowSwitcher(reverse: Bool, holdMode: Bool) {
        dismissAllPopovers()
        split.cancelGesture()
        index.reconcile()
        let mouseScreen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let mouseScreenID = (mouseScreen?.deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value
        let targetDisplayIndex = mouseScreenID.flatMap { id in panels.firstIndex { $0.display.screenID == id } }
        switcherDisplayIndex = targetDisplayIndex
        let entries = switcherEntries(forDisplay: targetDisplayIndex)
        guard !entries.isEmpty else {
            switcherDisplayIndex = nil
            switcherTap.setSwitcherOpen(false)
            return
        }
        switcherTap.setSwitcherOpen(true, holdMode: holdMode)
        switcher.present(entries: entries, reverse: reverse, holdMode: holdMode, on: mouseScreen)
    }

    func switcherEntries(forDisplay displayIndex: Int? = nil) -> [SwitcherEntry] {
        let windows = index.windows
        let apps = Dictionary(index.apps.map { ($0.processIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        let displays = panels.map(\.display)
        let titles = TaskTitle.distinct(windows.map { w in
            TaskTitle(pid: w.pid, title: w.title.isEmpty ? apps[w.pid]?.localizedName ?? "应用" : w.title)
        })
        let spaces = WindowServer.CurrentSpaces()
        let focus = index.focused
        let multiDisplay = displays.count > 1

        var allList: [(owner: Int, entry: SwitcherEntry)] = []
        for (idx, (w, title)) in zip(windows, titles).enumerated() {
            guard let app = apps[w.pid] else { continue }
            let appName = app.localizedName ?? "应用"
            let engName = app.bundleURL?.deletingPathExtension().lastPathComponent ?? appName
            let minimized = w.minimized || app.isHidden || !w.available
            let focused = focus == w.element && !minimized
            let elsewhere = spaces.contains(w.number) == false
            let ownerIdx = Display.owner(of: w.frame, displayUUID: w.displayUUID, among: displays)
            let displayName = displays.indices.contains(ownerIdx) ? displays[ownerIdx].name : ""
            var parts = [appName]
            if multiDisplay && !displayName.isEmpty { parts.append(displayName) }
            var badge: String?
            if split.isLinked(w.id) { parts.append("分屏"); badge = "分屏" }
            if order.containing(w.id)?.isGroup == true { parts.append("窗口组"); badge = badge ?? "窗口组" }
            if w.fullScreen { badge = "全屏" }
            else if w.minimized { badge = "已收起" }
            else if app.isHidden { badge = "已隐藏" }
            else if elsewhere { badge = "其他桌面" }
            else if focused { badge = "前台" }
            let icon = app.bundleURL.map(launcher.icon) ?? app.icon ?? Self.fallbackIcon
            let thumb = !w.available || app.isHidden || elsewhere ? nil : w.number.map { ThumbnailSource(id: w.id, pid: w.pid, number: $0) }
            let ai = aiActivity.activity(
                bundleIDs: app.bundleIdentifier.map { [$0] } ?? [],
                urls: app.bundleURL.map { [$0] } ?? [],
                names: [appName, engName]
            )
            let rank = focused ? -1 : focusHistory.rank(of: w.id, fallback: idx)
            allList.append((ownerIdx, SwitcherEntry(
                id: w.id,
                title: title,
                appName: appName,
                englishAppName: engName,
                displayName: displayName,
                detail: parts.joined(separator: " · "),
                badge: badge,
                fullScreen: w.fullScreen,
                aiActivity: ai,
                icon: icon,
                focused: focused,
                minimized: minimized,
                thumbnail: thumb,
                recencyRank: rank
            )))
        }
        let filtered: [SwitcherEntry]
        if multiDisplay, let displayIndex {
            let local = allList.filter { $0.owner == displayIndex }.map(\.entry)
            filtered = local.isEmpty ? allList.map(\.entry) : local
        } else {
            filtered = allList.map(\.entry)
        }
        return filtered.sorted { $0.recencyRank < $1.recencyRank }
    }

    func handleSwitcherAction(_ action: WindowSwitcher.Action) {
        switch action {
        case .activate(let id):
            focusHistory.recordFocus(id)
            showMember(id)
        case .close(let id):
            if let window = targets([id]).first?.window { perform(.close, window) }
        case .minimize(let id):
            if let window = targets([id]).first?.window, !window.fullScreen { perform(.minimize, window) }
        case let .arrange(id, placement):
            guard let target = targets([id]).first else { return }
            let displays = panels.map(\.display)
            let ownerIdx = Display.owner(of: target.window.frame, displayUUID: target.window.displayUUID, among: displays)
            let display = displays.indices.contains(ownerIdx) ? displays[ownerIdx] : (currentPanel?.display ?? displays.first)
            if let display { perform(.arrange(placement, display), target.window) }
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
        var seenPIDs = Set<pid_t>()
        let quittable = targets(slot.members).map(\.app).filter { canQuit($0) && seenPIDs.insert($0.processIdentifier).inserted }
        if !quittable.isEmpty {
            let title = quittable.count == 1 ? "完全退出应用" : "完全退出组内应用"
            menu.command(title, symbol: "power") { [weak self] in self?.quitApplications(quittable) }
        }
        return menu
    }
}


// MARK: - Bottom Taskbar System Tray (Control Center, System Monitor, Calendar & Weather, Now Playing)
private extension AppDelegate {
    func setupSystemTrayObservers() {
        _ = calendarTray
        _ = weatherTray
        _ = controlCenterTray
        _ = vpnTray
        _ = batteryTray
        _ = systemMonitorTray
        _ = agentQuotaTray
        _ = workerDashboardTray
        _ = nowPlayingTray
        WorkerDashboardStore.shared.setEnabled(showWorkerDashboard)

        WorkerDashboardStore.shared.$traySnapshot
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.showWorkerDashboard else { return }
                self.scheduleRender()
            }
            .store(in: &trayCancellables)

        SystemMonitorStore.shared.$snapshot
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, (self.showSystemMonitor || self.showBattery) else { return }
                self.scheduleRender()
            }
            .store(in: &trayCancellables)

        SystemMonitorStore.shared.$config
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.showSystemMonitor else { return }
                self.scheduleRender()
            }
            .store(in: &trayCancellables)

        NowPlayingEngine.shared.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.showNowPlaying else { return }
                self.scheduleRender()
            }
            .store(in: &trayCancellables)

        NowPlayingEngine.shared.$currentLyricLine
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.showNowPlaying else { return }
                self.scheduleRender()
            }
            .store(in: &trayCancellables)

        NowPlayingEngine.shared.$showLyricsInBar
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.showNowPlaying else { return }
                self.scheduleRender()
            }
            .store(in: &trayCancellables)

        NowPlayingEngine.shared.$isLoadingLyrics
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.showNowPlaying else { return }
                self.scheduleRender()
            }
            .store(in: &trayCancellables)

        WiFiController.shared.$isPoweredOn
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.showControlCenter else { return }
                self.scheduleRender()
            }
            .store(in: &trayCancellables)

        InputSourceController.shared.$current
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.showInputSource else { return }
                self.scheduleRender()
            }
            .store(in: &trayCancellables)

        ProxyVPNController.shared.$mode
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.showVPN else { return }
                self.scheduleRender()
            }
            .store(in: &trayCancellables)

        ProxyVPNController.shared.$tunEnabled
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.showVPN else { return }
                self.scheduleRender()
            }
            .store(in: &trayCancellables)

        ProxyVPNController.shared.$apiConnected
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.showVPN else { return }
                self.scheduleRender()
            }
            .store(in: &trayCancellables)

        AgentQuotaStore.shared.$cards
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.showAgentQuota else { return }
                self.scheduleRender()
            }
            .store(in: &trayCancellables)
    }

    func makeNowPlayingIsland() -> (BarItem?, CGFloat, [(item: BarItem, width: CGFloat)]) {
        guard showNowPlaying else { return (nil, 0, []) }
        let engine = NowPlayingEngine.shared
        let st = engine.state

        if !st.isActive {
            let idle = BarItem(
                id: .nowPlaying,
                title: "正在播放",
                help: "正在播放 · 点击打开媒体控制",
                active: false,
                traySymbol: "music.note"
            )
            return (idle, 32, [])
        }

        let hasLyric = engine.showLyricsInBar && !engine.currentLyricLine.isEmpty
        let topTitle: String
        let subtitle: String
        let accentSubtitle: Bool

        if hasLyric {
            topTitle = st.artist.isEmpty ? st.displayTitle : "\(st.displayTitle) · \(st.artist)"
            subtitle = "♪ \(engine.currentLyricLine)"
            accentSubtitle = true
        } else if engine.showLyricsInBar && engine.isLoadingLyrics {
            topTitle = st.artist.isEmpty ? st.displayTitle : "\(st.displayTitle) · \(st.artist)"
            subtitle = "正在匹配歌词…"
            accentSubtitle = false
        } else if !st.artist.isEmpty {
            topTitle = st.displayTitle
            subtitle = st.artist
            accentSubtitle = false
        } else {
            topTitle = st.displayTitle
            subtitle = st.isPlaying ? "正在播放" : "已暂停"
            accentSubtitle = false
        }

        var icon: NSImage? = engine.artworkImage
        if icon == nil, let data = st.artworkData {
            icon = NSImage(data: data)
        }
        if icon == nil, let bundle = st.bundleIdentifier,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
            icon = launcher.icon(url)
        }

        let item = BarItem(
            id: .nowPlaying,
            title: topTitle,
            icon: icon,
            help: st.tooltip + (hasLyric ? "\n♪ \(engine.currentLyricLine)" : "") + "\n左键展开歌词与音量控制 · 右键播放/暂停",
            active: st.isPlaying,
            traySubtitle: subtitle,
            traySymbol: st.isPlaying ? "waveform" : "music.note",
            trayAccentPositive: accentSubtitle
        )

        // Fixed capsule width keeps playback controls stationary across lyric lines
        // and ensures overflowing lyrics reliably trigger smooth marquee scrolling.
        let infoWidth: CGFloat = 172

        let ctrlW: CGFloat = 23
        let playW: CGFloat = 25
        let controls: [(item: BarItem, width: CGFloat)] = [
            (BarItem(id: .nowPlayingPrev, title: "上一首", help: "上一首"), ctrlW),
            (BarItem(id: .nowPlayingPlayPause, title: st.isPlaying ? "暂停" : "播放",
                     help: st.isPlaying ? "暂停" : "播放", active: st.isPlaying), playW),
            (BarItem(id: .nowPlayingNext, title: "下一首", help: "下一首"), ctrlW)
        ]

        return (item, infoWidth, controls)
    }

    func makeSystemMonitorBarItem() -> (BarItem?, CGFloat) {
        guard showSystemMonitor else { return (nil, 0) }
        let store = SystemMonitorStore.shared
        let snap = store.snapshot
        let config = store.config
        let cells = SystemMonitorTrayFormatter.cells(
            snapshot: snap,
            config: config,
            isLowPower: store.isLowPowerMode
        )
        let memText = String(format: "%.1f/%.0fG", snap.memoryUsedGB, snap.memoryTotalGB)
        let batHelp: String = {
            guard let bat = snap.batteryPercent else { return "" }
            let state: String
            if snap.batteryIsCharging {
                state = "正在充电"
            } else if snap.batteryExternalConnected {
                state = snap.batteryFullyCharged ? "已充满 · 使用电源" : "使用电源"
            } else {
                state = store.isLowPowerMode ? "使用电池 · 低电量模式" : "使用电池"
            }
            return " · 电池 \(bat)%（\(state)）"
        }()
        let help = "系统监控 · CPU \(snap.cpuPercent)% · 内存 \(memText)" +
            (snap.temperatureCelsius.map { " · 温度 \(Int($0.rounded()))°C" } ?? "") +
            batHelp +
            "\n点击打开独立监控浮窗（可在浮窗内自定义显示项与双行/单行）"
        let item = BarItem(
            id: .systemMonitor,
            title: "CPU \(snap.cpuPercent)%",
            help: help,
            active: systemMonitorTray.isShown,
            trayMetricCells: cells,
            trayStackedMetrics: config.stackedMenuBar,
            trayGraphicalMetrics: config.graphicalBar
        )
        let width = SystemMonitorTrayFormatter.preferredWidth(
            cells: cells,
            stacked: config.stackedMenuBar,
            compact: false,
            graphical: config.graphicalBar
        )
        return (item, width)
    }

    func makeBatteryBarItem() -> (BarItem?, CGFloat) {
        guard showBattery else { return (nil, 0) }
        let store = SystemMonitorStore.shared
        let snap = store.snapshot
        if let bat = snap.batteryPercent {
            let alert: TrayMetricCell.AlertLevel
            if bat <= 20 && !snap.batteryIsCharging && !snap.batteryExternalConnected {
                alert = .critical
            } else if store.isLowPowerMode {
                alert = .warning
            } else {
                alert = .normal
            }
            let stateText: String = {
                if snap.batteryIsCharging { return "正在充电" }
                if snap.batteryExternalConnected { return snap.batteryFullyCharged ? "已充满 · 已连接电源" : "已连接电源" }
                if store.isLowPowerMode { return "使用电池 · 低电量模式" }
                return "使用电池"
            }()
            let cell = TrayMetricCell(
                label: "BAT",
                value: "\(bat)%",
                alert: alert,
                graphic: .battery(
                    percent: bat,
                    charging: snap.batteryIsCharging,
                    external: snap.batteryExternalConnected,
                    lowPower: store.isLowPowerMode
                )
            )
            let item = BarItem(
                id: .battery,
                title: "\(bat)%",
                help: "电池 \(bat)%（\(stateText)）\n左键展开独立电源与功耗面板 · 右键切换低电量模式",
                active: batteryTray.isShown,
                trayMetricCells: [cell]
            )
            let valFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
            let tw = ceil(("\(bat)%" as NSString).size(withAttributes: [.font: valFont]).width)
            return (item, max(54, 34 + tw))
        } else {
            let item = BarItem(
                id: .battery,
                title: "电源",
                help: "交流电源供电\n左键展开电源模式面板 · 右键切换低电量模式",
                active: batteryTray.isShown
            )
            return (item, 30)
        }
    }

    func makeRightTrayEntries(screenW: CGFloat) -> ([(item: BarItem, width: CGFloat)], Set<Int>) {
        var entries: [(item: BarItem, width: CGFloat)] = []
        var dividers = Set<Int>()
        var lastKind: TrayWidgetID? = nil

        func isCompactIcon(_ id: TrayWidgetID) -> Bool {
            switch id {
            case .vpn, .battery, .inputSource, .controlCenter: return true
            default: return false
            }
        }

        for widget in trayOrder {
            let entry: (BarItem, CGFloat)?
            switch widget {
            case .systemMonitor:
                let (item, w) = makeSystemMonitorBarItem()
                entry = (item != nil && w > 0 && screenW >= 760) ? (item!, w) : nil
            case .workerDashboard:
                let (item, w) = makeWorkerDashboardBarItem()
                entry = (item != nil && w > 0 && screenW >= 720) ? (item!, w) : nil
            case .agentQuota:
                let (item, w) = makeAgentQuotaBarItem()
                entry = (item != nil && w > 0 && screenW >= 700) ? (item!, w) : nil
            case .vpn:
                entry = (screenW >= 620 ? makeVPNBarItem() : nil).map { ($0, 30) }
            case .battery:
                let (item, w) = makeBatteryBarItem()
                entry = (item != nil && w > 0 && screenW >= 580) ? (item!, w) : nil
            case .inputSource:
                entry = (screenW >= 560 ? makeInputSourceBarItem() : nil).map { ($0, 30) }
            case .controlCenter:
                entry = (screenW >= 560 ? makeControlCenterBarItem() : nil).map { ($0, 32) }
            case .weather:
                let (item, w) = makeWeatherBarItem()
                entry = (item != nil && w > 0 && screenW >= 680) ? (item!, w) : nil
            case .clockCalendar:
                let (item, w) = makeClockBarItem()
                entry = (item != nil && w > 0 && screenW >= 600) ? (item!, w) : nil
            }

            guard let entry else { continue }
            if let prev = lastKind {
                let bothCompact = isCompactIcon(prev) && isCompactIcon(widget)
                let weatherClockPair = (prev == .weather && widget == .clockCalendar) || (prev == .clockCalendar && widget == .weather)
                if !bothCompact && !weatherClockPair {
                    dividers.insert(entries.count)
                }
            }
            entries.append(entry)
            lastKind = widget
        }
        return (entries, dividers)
    }

    func makeWorkerDashboardBarItem() -> (BarItem?, CGFloat) {
        guard showWorkerDashboard else { return (nil, 0) }
        let snap = WorkerDashboardStore.shared.traySnapshot
        let item = BarItem(
            id: .workerDashboard,
            title: snap.primaryText,
            help: snap.tooltip,
            active: workerDashboardTray.isShown,
            trayWorkerSnapshot: snap
        )
        let topFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        let botFont = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium)
        let tw1 = ceil((snap.primaryText as NSString).size(withAttributes: [.font: topFont]).width)
        let tw2 = snap.secondaryText.map { ceil(($0 as NSString).size(withAttributes: [.font: botFont]).width) } ?? 0
        return (item, max(74, 34 + max(tw1, tw2)))
    }

    func makeAgentQuotaBarItem() -> (BarItem?, CGFloat) {
        guard showAgentQuota else { return (nil, 0) }
        let store = AgentQuotaStore.shared
        let cells = AgentQuotaTrayFormatter.cells(from: store.cards)
        let item = BarItem(
            id: .agentQuota,
            title: "Agent 余量",
            help: store.tooltipSummary + "\n左键打开余量监控 · 右键刷新",
            active: agentQuotaTray.isShown,
            trayAgentQuotaCells: cells
        )
        let width = AgentQuotaTrayFormatter.preferredWidth(cells: cells, compact: false)
        return (item, width)
    }

    func makeVPNBarItem() -> BarItem? {
        guard showVPN else { return nil }
        let p = ProxyVPNController.shared
        let title = p.detectedClientName ?? "代理 / VPN"
        return BarItem(
            id: .vpn,
            title: title,
            help: "\(title) · \(p.quickSummary)\n左键打开独立代理与节点控制面板 · 右键切换规则/直连",
            active: vpnTray.isShown || p.isProxyActive
        )
    }

    func makeInputSourceBarItem() -> BarItem? {
        guard showInputSource else { return nil }
        let cur = InputSourceController.shared.current
        let badge = cur?.shortBadge ?? "A"
        let name = cur?.name ?? "输入法"
        return BarItem(
            id: .inputSource,
            title: badge,
            help: "当前输入法：\(name)\n左键选择输入法 · 右键切换到下一个"
        )
    }

    func makeControlCenterBarItem() -> BarItem? {
        guard showControlCenter else { return nil }
        let wifi = WiFiController.shared
        let bt = BluetoothController.shared
        let audio = AudioController.shared
        let wifiDesc = wifi.isPoweredOn ? (wifi.currentSSID ?? "Wi-Fi 已开") : "Wi-Fi 已关"
        let btDesc = bt.isPoweredOn ? "蓝牙已开(\(bt.connectedCount))" : "蓝牙已关"
        let volDesc = audio.isMuted ? "静音" : "音量 \(Int((audio.volume * 100).rounded()))%"
        return BarItem(
            id: .controlCenter,
            title: "控制中心",
            help: "控制中心 · \(wifiDesc) · \(btDesc) · \(volDesc)\n左键打开控制中心 · 右键直达 Wi-Fi/蓝牙",
            active: controlCenterTray.isShown,
            traySymbol: "switch.2"
        )
    }

    func makeWeatherBarItem() -> (BarItem?, CGFloat) {
        guard showWeather else { return (nil, 0) }
        let snap = weatherTray.currentSnapshot()
        let item = BarItem(
            id: .weather,
            title: snap.tempText,
            help: snap.tooltip,
            active: weatherTray.isShown,
            traySymbol: snap.symbolName
        )
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        let tw = ceil((snap.tempText as NSString).size(withAttributes: [.font: font]).width)
        return (item, max(48, 28 + tw))
    }

    func makeClockBarItem() -> (BarItem?, CGFloat) {
        guard showClockCalendar else { return (nil, 0) }
        let snap = calendarTray.currentSnapshot()
        var sub = snap.dateText
        if let tag = snap.holidayTag {
            sub += " \(tag)"
        }
        let item = BarItem(
            id: .clock,
            title: snap.timeText,
            help: "\(snap.dateText) \(snap.timeText)\n点击打开独立节假日月历 · 右键更多操作",
            active: calendarTray.isShown,
            traySubtitle: sub,
            trayAccentPositive: snap.holidayTag == nil || snap.isHolidayOff
        )
        return (item, 72)
    }
}
