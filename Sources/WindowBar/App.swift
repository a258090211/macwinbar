import AppKit
import ApplicationServices

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let index = WindowIndex()
    private let actions = WindowActions()
    private let launcher = Launcher()
    private let dock = DockMode()
    private let updates = AppUpdates()
    private let badges = DockBadges()
    private lazy var drawer = Drawer()
    private var preciseFocus = !UserDefaults.standard.bool(forKey: "standardFocus")
    private var titleMode = TitleMode.load(.standard)
    private var labels = WindowLabels()
    private var labelTimer: Timer?
    private var mirrorBadges = !UserDefaults.standard.bool(forKey: "hideBadges")
    private var avoidMaximized = UserDefaults.standard.bool(forKey: "avoidMaximized")
    private var avoidanceCheck: DispatchWorkItem?
    private var appearanceObserver: NSObjectProtocol?
    private var pending = [UUID: UUID]()
    private var reopening = [UUID: UUID]()
    private lazy var launchpad = Launchpad(launcher: launcher)
    private var order = WindowOrder<UUID>()
    // The updater can pass the order of still-live AX windows without persisting document titles.
    private var handoff = ProcessInfo.processInfo.environment["WINDOWBAR_LIVE_ORDER"].map {
        $0.split(separator: ";").map { $0.split(separator: ",").map(String.init) }
    }
    private let launchTime = ProcessInfo.processInfo.systemUptime
    private var compact = UserDefaults.standard.bool(forKey: "compactBar")
    private var fastSwitching = !UserDefaults.standard.bool(forKey: "useNativeMinimize")
    private var usedGroups = false
    private var panels: [TaskbarPanel] = []
    private var status: NSStatusItem!
    private var refreshTimer: Timer?
    private var minuteTimer: Timer?
    private var tokens: [NSObjectProtocol] = []
    private var groupChanges = 0
    private var renderScheduled = false
    private var permissionRequested = false
    private var hidden = false
    private var autoHide = UserDefaults.standard.bool(forKey: "autoHide")
    private var clock = BarItem(id: .clock)

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        launcher.preload()
        actions.setFastSwitching(fastSwitching)
        actions.setPreciseFocus(preciseFocus)
        badges.changed = { [weak self] in self?.scheduleRender() }
        badges.start(mirrorBadges)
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
        launcher.changed = { [weak self] in self?.scheduleRender() }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didActivateApplicationNotification, NSWorkspace.didHideApplicationNotification,
                     NSWorkspace.didUnhideApplicationNotification] {
            tokens.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.index.reconcile()
                    if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                        if note.name == NSWorkspace.didUnhideApplicationNotification { self.actions.didUnhide(app) }
                        self.index.refresh(pid: app.processIdentifier)
                    }
                    self.scheduleRender()
                }
            })
        }
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didWakeNotification] {
            tokens.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.rescan() }
            })
        }
        NotificationCenter.default.addObserver(self, selector: #selector(updateDisplays),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        tick()
        rescan()
        if handoff != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.scheduleRender() }
        }
    }

    private func configureUpdates() {
        if let session = UpdateSession.consume(from: .standard, build: AppUpdates.build), handoff == nil {
            handoff = session.slots
            if session.replacesDock && !dock.enabled {
                do { try dock.enable() } catch {
                    let alert = NSAlert(error: error)
                    alert.messageText = "更新后无法重新启用程序坞替代模式"
                    alert.runModal()
                }
            }
        }
        updates.prepareForRelaunch = { [weak self] in
            guard let self else { return }
            let keys = Dictionary(uniqueKeysWithValues: self.index.windows.map { ($0.id, "\($0.pid)-\(CFHash($0.element))") })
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
            if alert.runModal() == .alertFirstButtonReturn { return .terminateCancel }
        }
        avoidanceCheck?.cancel()
        if usedGroups || avoidMaximized {
            actions.restoreAvoidance()
            actions.restoreGroupWindows { sender.reply(toApplicationShouldTerminate: true) }
            return .terminateLater
        }
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        refreshTimer?.invalidate()
        minuteTimer?.invalidate()
        labelTimer?.invalidate()
        badges.start(false)
        if let appearanceObserver { NSWorkspace.shared.notificationCenter.removeObserver(appearanceObserver) }
        index.stop()
        for token in tokens { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        NotificationCenter.default.removeObserver(self)
    }

    private func tick() {
        let now = Date()
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        clock = BarItem(id: .clock, title: formatter.string(from: now),
                        help: now.formatted(date: .complete, time: .omitted) + " · 打开日历")
        scheduleRender()
        let delay = 60 - now.timeIntervalSince1970.truncatingRemainder(dividingBy: 60)
        minuteTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func rescan() {
        refreshTimer?.invalidate()
        index.reconcile(rescan: true)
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

    @objc private func updateDisplays() { rebuildPanels(force: false) }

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
        if !old.isEmpty { launchpad.dismiss(); drawer.dismiss() }
        for panel in old {
            if panel.activeGroup != nil && !displays.contains(where: { $0.screenID == panel.display.screenID }) {
                endGroup(on: panel)
            }
        }
        panels = displays.map { display in
            let panel = TaskbarPanel.make(display: display)
            panel.strip.updateAvailable = updates.pendingVersion != nil
            if let same = old.first(where: { $0.display.screenID == display.screenID }) {
                panel.scope = same.scope
                panel.activeGroup = same.activeGroup
            }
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
            panel.strip.dropped = { [weak self, weak panel] from, to, action in
                guard let self, let panel else { return }
                self.handoff = nil
                switch (from, to) {
                case let (.task(source), .task(target)):
                    if action == .group, panel.activeGroup == source { panel.activeGroup = target }
                    self.order.drop(source, on: target, action: action)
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
            panel.strip.dissolve = { [weak self] id in self?.dissolve(id) }
            panel.strip.dragEnded = { [weak self, weak panel] in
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
        // The temporary AXHidden state during a swap must not dim both task buttons.
        guard groupChanges == 0 else { return }
        let displays = panels.map(\.display)
        let pins = launcher.visiblePins.map {
            BarItem(id: .pin($0), title: launcher.name($0), icon: launcher.icon($0), badge: badges.badge(for: [$0]))
        }
        let windows = index.windows
        order.reconcile(windows.map(\.id))
        if let handoff, !panels.contains(where: { $0.strip.isDragging }) {
            let keys = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, "\($0.pid)-\(CFHash($0.element))") })
            let timedOut = ProcessInfo.processInfo.systemUptime - launchTime >= 5
            if order.resume(handoff, tokens: keys, allowMissing: timedOut) {
                self.handoff = nil
                resumeWorkspace(keys)
            }
        }
        let apps = Dictionary(uniqueKeysWithValues: index.apps.map { ($0.processIdentifier, $0) })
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
            if let id = panel.activeGroup, localSlot(id, on: panel)?.isGroup != true { endGroup(on: panel) }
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
                        apps[window.pid]?.bundleURL.map(launcher.icon) ?? NSImage(named: NSImage.applicationIconName)!
                    }
                    let identifier = members.map { "\($0.0.pid)-\(CFHash($0.0.element))" }.joined(separator: ",")
                    let active = members.contains { $0.0.element == focus && !$0.0.minimized }
                    let minimized = members.allSatisfy { $0.0.minimized || apps[$0.0.pid]?.isHidden == true }
                    let name = apps[first.pid]?.localizedName ?? "应用"
                    if members.count > 1 {
                        let labels = members.map { $0.1 }
                        let hint = ["窗口组 · \(labels.count) 个窗口"] + labels + ["右上角 × 拆散窗口组"]
                        let names = members.map { apps[$0.0.pid]?.localizedName ?? $0.1 }
                        let shortName = Set(names).count == 1 ? "\(names[0]) × \(members.count)" :
                            names.prefix(2).joined(separator: " + ") + (members.count > 2 ? " 等" : "")
                        return BarItem(id: .task(slot.id), title: shortName, icon: icons.first,
                                       help: hint.joined(separator: "\n"), active: active && !minimized, minimized: minimized,
                                       members: icons, windowKeys: identifier, badge: badge, applications: urls)
                    }
                    return BarItem(id: .task(slot.id), title: title, icon: icons.first,
                                   help: name == title ? title : "\(name)\n\(title)", active: active && !minimized,
                                   minimized: minimized, windowKeys: identifier,
                                   caption: captions[first.id] ?? .icon, badge: badge, applications: urls)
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
            panel.render(pins: pins, tasks: tasks, needsPermission: !index.trusted, clock: clock, compact: compact)
        }
    }

    private func resumeWorkspace(_ keys: [UUID: String]) {
        // A live update identifies only the windows that the old instance restored
        // on quit. A normal launch never adopts a user's hidden or minimized windows.
        let env = ProcessInfo.processInfo.environment
        guard let anchor = env["WINDOWBAR_ACTIVE_GROUP"], let saved = env["WINDOWBAR_AUTO_HIDDEN"],
              let slot = order.slots.first(where: { $0.isGroup && $0.members.first.flatMap { keys[$0] } == anchor }),
              let lead = targets(slot.members).first else { return }
        let ids = Set(saved.split(separator: ",").map(String.init))
        let owners = targets(keys.compactMap { ids.contains($0.value) ? $0.key : nil }).map(\.app)
        let minimizedIDs = Set((env["WINDOWBAR_AUTO_MINIMIZED"] ?? "").split(separator: ",").map(String.init))
        let minimized = targets(keys.compactMap { minimizedIDs.contains($0.value) ? $0.key : nil })
        guard !owners.isEmpty || !minimized.isEmpty else { return }
        let screen = Display.owner(of: lead.window.frame, among: panels.map(\.display))
        guard panels.indices.contains(screen) else { return }
        let panel = panels[screen]
        panel.activeGroup = slot.id
        usedGroups = true
        actions.resumeHidden(owners, minimized: minimized, scope: panel.scope)
    }

    private func targets(_ elements: [UUID]) -> [WindowTarget] {
        let windows = Dictionary(uniqueKeysWithValues: index.windows.map { ($0.id, $0) })
        return elements.compactMap { element in
            guard let window = windows[element], window.available, let app = index.apps.first(where: { $0.processIdentifier == window.pid })
            else { return nil }
            let group = order.slots.first { $0.isGroup && $0.members.contains(element) }
            return WindowTarget(window: window, app: app, groupID: group?.id)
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

    private func activate(_ slot: WindowOrder<UUID>.Slot, on panel: TaskbarPanel) {
        if reopenWithdrawn(in: slot, on: panel) { return }
        let members = targets(slot.members)
        guard members.count == slot.members.count else { return }
        let displays = panels.map(\.display)
        let screen = panels.firstIndex(of: panel) ?? 0
        let others = targets(index.windows.filter {
            Display.owner(of: $0.frame, among: displays) == screen && !slot.members.contains($0.id)
        }.map(\.id))
        usedGroups = true
        let previous = panel.activeGroup
        panel.activeGroup = slot.id
        panel.strip.showSelection(.task(slot.id))
        let request = UUID()
        pending[panel.scope] = request
        groupChanges += 1
        actions.selectGroup(members, others: others, scope: panel.scope) { [weak self, weak panel] success in
            if let panel, self?.pending[panel.scope] == request { self?.pending[panel.scope] = nil }
            if !success {
                if panel?.activeGroup == slot.id { panel?.activeGroup = previous }
                NSSound.beep()
            }
            self?.finishGroupChange()
        }
    }

    // Opening a resident app through Launch Services sends it a reopen event.
    // If it belongs to a workspace, wait for a real AX window before switching
    // the rest of the group. A newer click cancels this deferred selection.
    private func reopenWithdrawn(in slot: WindowOrder<UUID>.Slot, on panel: TaskbarPanel) -> Bool {
        guard let window = index.windows.first(where: { slot.members.contains($0.id) && $0.reopenApplication }),
              let app = index.apps.first(where: { $0.processIdentifier == window.pid }),
              !app.isTerminated, let url = app.bundleURL else { return false }
        launcher.open(url)
        let request = UUID()
        reopening[panel.scope] = request
        func check(_ attempt: Int) {
            guard reopening[panel.scope] == request else { return }
            guard !app.isTerminated, let current = localSlot(slot.id, on: panel), current.members == slot.members else {
                reopening[panel.scope] = nil
                return
            }
            let members = targets(current.members)
            if members.count == current.members.count, let target = members.first {
                reopening[panel.scope] = nil
                if current.isGroup { activate(current, on: panel) }
                else { showSingle(target, on: panel, toggle: false) }
                return
            }
            guard attempt < 10 else { reopening[panel.scope] = nil; return }
            index.refresh(pid: window.pid)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { check(attempt + 1) }
        }
        check(0)
        return true
    }

    private func showSingle(_ target: WindowTarget, on panel: TaskbarPanel, toggle: Bool) {
        if let active = panel.activeGroup, let group = localSlot(active, on: panel),
           !toggle || index.focused != target.window.element {
            groupChanges += 1
            actions.selectGroup([target], others: targets(group.members), scope: panel.scope) {
                [weak self] _ in self?.finishGroupChange()
            }
        } else { perform(toggle ? .toggle : .show, target.window) }
    }

    private func finishGroupChange() {
        groupChanges -= 1
        scheduleRender()
        refreshAfterGroupChange()
    }

    private func refreshAfterGroupChange() {
        index.reconcile(rescan: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in self?.index.reconcile(rescan: true) }
    }

    private func endGroup(on panel: TaskbarPanel) {
        panel.activeGroup = nil
        actions.restoreGroupWindows(scope: panel.scope) { [weak self] in self?.refreshAfterGroupChange() }
    }

    private func dissolve(_ id: UUID) {
        order.dissolve(id)
        scheduleRender()
    }

    private func minimizeGroup(_ members: [WindowTarget], on panel: TaskbarPanel) {
        actions.minimizeGroup(members, scope: panel.scope) { [weak self] success in
            if !success { NSSound.beep() }
            self?.refreshAfterGroupChange()
        }
    }

    private func groupMenu(_ slot: WindowOrder<UUID>.Slot, on panel: TaskbarPanel) -> NSMenu {
        let menu = NSMenu()
        let members = targets(slot.members)
        menu.command("显示整组", symbol: "square.stack.3d.up") { [weak self] in self?.activate(slot, on: panel) }
        menu.command(fastSwitching ? "收起整组" : "最小化整组", symbol: "minus") { [weak self] in
            self?.minimizeGroup(members, on: panel)
        }
        menu.addItem(.separator())
        for member in members {
            let title = member.window.title.isEmpty ? member.app.localizedName ?? "窗口" : member.window.title
            menu.command(title, icon: member.app.icon) { [weak self] in
                self?.perform(.show, member.window)
            }
        }
        let paths = Set(index.windows.filter { slot.members.contains($0.id) }.compactMap { window in
            index.apps.first { $0.processIdentifier == window.pid }?.bundleURL?.path
        })
        for url in launcher.visiblePins where paths.contains(url.path) {
            menu.command("取消固定「" + launcher.name(url) + "」", symbol: "pin.slash") { [weak self] in
                self?.launcher.toggle(url)
            }
        }
        menu.addItem(.separator())
        menu.command("拆散窗口组", symbol: "rectangle.split.2x1") { [weak self] in self?.dissolve(slot.id) }
        return menu
    }

    private func invoke(_ id: BarItem.ID, at button: NSView, panel: TaskbarPanel, right: Bool) {
        reopening[panel.scope] = nil
        if id != .launcher, launchpad.isVisible { launchpad.dismiss() }
        if id != .drawer, drawer.isVisible { drawer.dismiss() }
        switch id {
        case .launcher:
            if launchpad.isVisible { launchpad.dismiss() }
            else { launchpad.toggle(from: panel, button: button, entries: launcher.applications(running: index.apps)) }
        case .permission:
            requestPermission()
        case .clock:
            if let calendar = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") {
                launcher.open(calendar)
            }
        case .settings:
            let menu = NSMenu()
            populate(menu)
            menu.above(button)
        case .drawer:
            if right { launcher.choosePin(inDrawer: true) }
            else { showDrawer(at: button, on: panel) }
        case .pin(let url):
            if right { appMenu(url).above(button) }
            else if Launcher.isApplication(url) { launcher.open(url) }
            else { launcher.folderMenu(url).above(button) }
        case .app(let pid):
            guard let app = index.apps.first(where: { $0.processIdentifier == pid }), let url = app.bundleURL else { return }
            if right { appMenu(url).above(button) }
            else if app.isActive && !app.isHidden { app.hide() }
            else { launcher.open(url) }
        case .task(let id):
            guard let slot = localSlot(id, on: panel) else { return }
            if slot.isGroup {
                let members = targets(slot.members)
                if right { groupMenu(slot, on: panel).above(button) }
                else if members.count == slot.members.count, pending[panel.scope] == nil, panel.activeGroup == id, let focused = index.focused, members.contains(where: { $0.window.element == focused }),
                        members.allSatisfy({ !$0.window.minimized && !$0.app.isHidden }) {
                    minimizeGroup(members, on: panel)
                } else { activate(slot, on: panel) }
            } else if let target = targets(slot.members).first {
                if right { windowMenu(target.window, on: panel.display).above(button) }
                else { showSingle(target, on: panel, toggle: true) }
            } else if let window = index.windows.first(where: { slot.members.contains($0.id) }) {
                if right, let url = index.apps.first(where: { $0.processIdentifier == window.pid })?.bundleURL {
                    appMenu(url).above(button)
                } else if !reopenWithdrawn(in: slot, on: panel) { index.refresh(pid: window.pid) }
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
            }
            menu.above(button)
        }
    }

    private func showDrawer(at button: NSView, on panel: TaskbarPanel) {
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
                self.order.drop(source, on: target, action: action)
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
        index.reconcile(rescan: true)
        scheduleRender()
    }

    private func addPreferences(to menu: NSMenu) {
        func toggle(_ label: String, _ value: Bool, _ change: @escaping () -> Void) {
            menu.command(label, change).state = value ? .on : .off
        }
        let modes = NSMenu()
        for mode in TitleMode.allCases {
            modes.command(mode.name) { [weak self] in
                guard let self else { return }
                self.titleMode = mode
                UserDefaults.standard.set(mode.rawValue, forKey: "titleMode")
                if self.compact {
                    self.compact = false
                    UserDefaults.standard.set(false, forKey: "compactBar")
                    self.refreshAvoidance()
                }
                self.render()
            }.state = mode == titleMode ? .on : .off
        }
        menu.command("窗口标题", symbol: "textformat") { }.submenu = modes
        toggle("显示程序坞角标", mirrorBadges) { [weak self] in
            guard let self else { return }
            self.mirrorBadges.toggle()
            UserDefaults.standard.set(!self.mirrorBadges, forKey: "hideBadges")
            self.badges.start(self.mirrorBadges)
        }
        toggle("最大化窗口自动避让", avoidMaximized) { [weak self] in
            guard let self else { return }
            self.avoidMaximized.toggle()
            UserDefaults.standard.set(self.avoidMaximized, forKey: "avoidMaximized")
            self.refreshAvoidance()
        }
        if Glass.supportsDock {
            let enabled = !UserDefaults.standard.bool(forKey: "standardGlass")
            toggle("程序坞玻璃", enabled) { [weak self] in
                UserDefaults.standard.set(enabled, forKey: "standardGlass")
                self?.rebuildPanels()
            }
        }
        if WindowServer.supportsFocus {
            toggle("精准窗口激活", preciseFocus) { [weak self] in
                guard let self else { return }
                self.preciseFocus.toggle()
                UserDefaults.standard.set(!self.preciseFocus, forKey: "standardFocus")
                self.actions.setPreciseFocus(self.preciseFocus)
            }
        }
    }

    private func perform(_ command: WindowCommand, _ window: TrackedWindow) {
        guard let app = index.apps.first(where: { $0.processIdentifier == window.pid }) else { return }
        actions.perform(command, on: window, app: app) { [weak self] success in
            if !success { NSSound.beep() }
            self?.index.refresh(pid: window.pid)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.42) { [weak self] in
                self?.index.refresh(pid: window.pid)
            }
        }
    }

    private func appMenu(_ url: URL) -> NSMenu {
        let menu = NSMenu()
        menu.command("打开" + launcher.name(url), symbol: "arrow.up.forward.app") { [weak self] in self?.launcher.open(url) }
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
        menu.header("WindowBar " + AppUpdates.version)
        if !index.trusted {
            menu.command("启用窗口切换…", symbol: "lock.open") { [weak self] in self?.requestPermission() }
        }
        menu.command("固定应用…", symbol: "pin") { [weak self] in self?.launcher.choosePin() }
        menu.command("固定文件夹…", symbol: "folder.badge.plus") { [weak self] in self?.launcher.choosePin(folder: true) }
        menu.command("应用抽屉", symbol: "tray.full") { [weak self] in
            guard let self, let panel = self.panels.first(where: { $0.display.frame.contains(NSEvent.mouseLocation) }) ?? self.panels.first else { return }
            self.setHidden(false)
            self.showDrawer(at: panel.strip, on: panel)
        }
        if !launcher.pinned.isEmpty {
            let pins = NSMenu()
            for url in launcher.pinned {
                let item = pins.command(launcher.name(url), icon: launcher.icon(url)) { }
                item.submenu = appMenu(url)
            }
            menu.command("管理固定项目", symbol: "pin.fill") { }.submenu = pins
        }
        menu.command(dock.enabled ? "恢复系统程序坞" : "替代系统程序坞…", symbol: "dock.rectangle") {
            [weak self] in self?.toggleDock()
        }
        menu.addItem(.separator())
        menu.command("小任务栏（仅图标）") { [weak self] in
            guard let self else { return }
            self.launchpad.dismiss()
            self.drawer.dismiss()
            self.compact.toggle()
            UserDefaults.standard.set(self.compact, forKey: "compactBar")
            self.render()
            self.refreshAvoidance()
        }.state = compact ? .on : .off
        addPreferences(to: menu)
        menu.command("快速收起（减少动画）") { [weak self] in
            guard let self else { return }
            self.fastSwitching.toggle()
            UserDefaults.standard.set(!self.fastSwitching, forKey: "useNativeMinimize")
            self.actions.setFastSwitching(self.fastSwitching)
        }.state = fastSwitching ? .on : .off
        if panels.contains(where: { $0.activeGroup != nil }) {
            menu.command("恢复自动收起的窗口", symbol: "arrow.uturn.backward") { [weak self] in
                guard let self else { return }
                for panel in self.panels where panel.activeGroup != nil { self.endGroup(on: panel) }
            }
        }
        menu.command("自动隐藏任务栏") { [weak self] in
            guard let self else { return }
            self.autoHide.toggle()
            UserDefaults.standard.set(self.autoHide, forKey: "autoHide")
            self.panels.forEach { $0.autoHide = self.autoHide }
            self.refreshAvoidance()
        }.state = autoHide ? .on : .off
        menu.command(hidden ? "显示任务栏" : "暂时隐藏任务栏") { [weak self] in
            guard let self else { return }
            self.setHidden(!self.hidden)
        }
        menu.command("刷新窗口列表", symbol: "arrow.clockwise") { [weak self] in self?.rescan() }
        menu.addItem(.separator())
        updates.addCommands(to: menu)
        menu.command("退出 WindowBar", symbol: "power") { NSApp.terminate(nil) }
    }

    private func setHidden(_ value: Bool) {
        hidden = value
        if value { launchpad.dismiss(); drawer.dismiss() }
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
                NSApp.activate()
                guard alert.runModal() == .alertFirstButtonReturn else { return }
                try dock.enable()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "无法完成程序坞设置"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
        updateDisplays()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in self?.updateDisplays() }
    }
}
