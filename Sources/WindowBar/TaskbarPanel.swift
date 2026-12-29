import AppKit

private final class BarSurface: NSView {
    var pointerChanged: ((Bool) -> Void)?
    private var area: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let tracking = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                      owner: self, userInfo: nil)
        addTrackingArea(tracking)
        area = tracking
    }
    override func mouseEntered(with event: NSEvent) { pointerChanged?(true) }
    override func mouseExited(with event: NSEvent) { pointerChanged?(false) }
}

/// Companion floating glass island (Left: Now Playing; Right: Monitor + Control Center + Clock/Weather).
private class TrayIslandPanel: NSPanel {
    static func make(display: Display) -> TrayIslandPanel {
        Glass.useDock ? ActiveMaterialIslandPanel(display: display) : TrayIslandPanel(display: display)
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    let strip: TaskbarView
    private var glass: NSView
    private var expanded: CGRect
    private var barHeight: CGFloat
    private var bottomGap: CGFloat
    var pointerChanged: ((Bool) -> Void)?
    private(set) var hasContent = false
    private var themeObserver: NSObjectProtocol?

    init(display: Display) {
        barHeight = display.barHeight
        bottomGap = display.bottomGap
        expanded = CGRect(x: display.visible.minX + 12, y: display.visible.minY, width: 60, height: barHeight + bottomGap)
        strip = TaskbarView(frame: CGRect(origin: .zero, size: CGSize(width: 60, height: barHeight)))
        glass = Glass.wrap(strip, radius: display.barRadius)
        super.init(contentRect: expanded, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isMovable = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        let surface = BarSurface(frame: strip.bounds)
        surface.addSubview(glass)
        surface.pointerChanged = { [weak self] inside in self?.pointerChanged?(inside) }
        contentView = surface
        applyTheme()
        themeObserver = NotificationCenter.default.addObserver(
            forName: ThemeManager.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.applyTheme()
        }
    }

    deinit {
        if let obs = themeObserver { NotificationCenter.default.removeObserver(obs) }
    }

    private func applyTheme() {
        appearance = ThemeManager.shared.themeID.nsAppearance
        glass.needsDisplay = true
        strip.needsDisplay = true
        for sub in strip.subviews { sub.needsDisplay = true }
        invalidateShadow()
    }

    func update(display: Display, x: CGFloat, entries: [(item: BarItem, width: CGFloat)],
                dividerBefore: Set<Int>, collapsed: Bool, parentHidden: Bool) {
        hasContent = !entries.isEmpty
        guard hasContent else {
            if isVisible { orderOut(nil) }
            return
        }
        if barHeight != display.barHeight || bottomGap != display.bottomGap {
            barHeight = display.barHeight
            bottomGap = display.bottomGap
            Glass.radius(display.barRadius, on: glass)
        }
        let width = Self.measureWidth(entries: entries, compact: display.compact, dividerBefore: dividerBefore)
        expanded = CGRect(x: floor(x), y: display.visible.minY, width: width, height: barHeight + bottomGap)
        applyFrame(collapsed: collapsed)
        strip.renderIsland(entries: entries, compact: display.compact, dividerBefore: dividerBefore)
        if !parentHidden && !isVisible {
            orderFrontRegardless()
        }
    }

    func applyFrame(collapsed: Bool) {
        guard hasContent else { return }
        var rect = expanded
        if collapsed { rect.size.height = 3 }
        glass.isHidden = collapsed
        if rect != frame { setFrame(rect, display: false); invalidateShadow() }
        let shape = CGRect(x: 0, y: bottomGap, width: rect.width, height: barHeight)
        if glass.frame != shape { glass.frame = shape }
        if strip.frame != glass.bounds { strip.frame = glass.bounds }
    }

    static func measureWidth(entries: [(item: BarItem, width: CGFloat)], compact: Bool, dividerBefore: Set<Int>) -> CGFloat {
        guard !entries.isEmpty else { return 0 }
        let margin: CGFloat = compact ? 6 : 7
        let gap: CGFloat = 2
        let dividerSpace: CGFloat = 11
        var total = margin * 2
        for (idx, entry) in entries.enumerated() {
            if idx > 0 {
                total += dividerBefore.contains(idx) ? dividerSpace : gap
            }
            total += entry.width
        }
        return ceil(total)
    }
}

private final class ActiveMaterialIslandPanel: TrayIslandPanel {
    @objc(_hasActiveAppearance) dynamic func materialActive() -> Bool { true }
    @objc(_hasActiveAppearanceIgnoringKeyFocus) dynamic func materialVisible() -> Bool { true }
    @objc(_hasKeyAppearance) dynamic func materialKey() -> Bool { true }
    @objc(_hasMainAppearance) dynamic func materialMain() -> Bool { true }
    @objc(_hasActiveControls) dynamic func materialControls() -> Bool { true }
}

class TaskbarPanel: NSPanel {
    static func make(display: Display) -> TaskbarPanel {
        Glass.useDock ? ActiveMaterialPanel(display: display) : TaskbarPanel(display: display)
    }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    let strip: TaskbarView
    var drawerBadge: String?
    var showingMembers = false { didSet { updatePresence() } }
    private(set) var display: Display
    private var glass: NSView
    private var expanded: CGRect
    private var hideTimer: Timer?
    private var collapsed = false
    private var manuallyHidden = false
    private(set) var hiddenForFullScreen = false
    var autoHide = false { didSet { updatePresence() } }
    private var launcherOwners = Set<ObjectIdentifier>()
    var showingLauncher: Bool { !launcherOwners.isEmpty }

    private let leftIsland: TrayIslandPanel
    private let rightIsland: TrayIslandPanel
    private var themeObserver: NSObjectProtocol?

    func setLauncher(_ owner: AnyObject, visible: Bool) {
        let id = ObjectIdentifier(owner)
        let changed = visible ? launcherOwners.insert(id).inserted : (launcherOwners.remove(id) != nil)
        if changed { updatePresence() }
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(display: Display) {
        self.display = display
        expanded = display.bar(width: 240)
        strip = TaskbarView(frame: CGRect(origin: .zero, size: expanded.size))
        glass = Glass.wrap(strip, radius: display.barRadius)
        leftIsland = TrayIslandPanel.make(display: display)
        rightIsland = TrayIslandPanel.make(display: display)
        super.init(contentRect: expanded, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isMovable = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = !strip.nativeGlass
        level = .floating
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        let surface = BarSurface(frame: strip.bounds)
        surface.addSubview(glass)
        surface.pointerChanged = { [weak self] inside in self?.updatePresence(inside: inside) }
        contentView = surface

        leftIsland.pointerChanged = { [weak self] inside in self?.updatePresence(inside: inside) }
        rightIsland.pointerChanged = { [weak self] inside in self?.updatePresence(inside: inside) }
        leftIsland.strip.invoke = { [weak self] id, view, right in self?.strip.invoke?(id, view, right) }
        rightIsland.strip.invoke = { [weak self] id, view, right in self?.strip.invoke?(id, view, right) }
        applyTheme()
        themeObserver = NotificationCenter.default.addObserver(
            forName: ThemeManager.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.applyTheme()
        }
    }

    deinit {
        if let obs = themeObserver { NotificationCenter.default.removeObserver(obs) }
    }

    private func applyTheme() {
        appearance = ThemeManager.shared.themeID.nsAppearance
        glass.needsDisplay = true
        strip.needsDisplay = true
        for sub in strip.subviews { sub.needsDisplay = true }
        invalidateShadow()
    }

    override func orderFrontRegardless() {
        manuallyHidden = false
        guard !hiddenForFullScreen else { return }
        super.orderFrontRegardless()
        if leftIsland.hasContent { leftIsland.orderFrontRegardless() }
        if rightIsland.hasContent { rightIsland.orderFrontRegardless() }
    }

    override func orderOut(_ sender: Any?) {
        manuallyHidden = true
        super.orderOut(sender)
        leftIsland.orderOut(sender)
        rightIsland.orderOut(sender)
    }

    func setHiddenForFullScreen(_ hide: Bool, globallyHidden: Bool) {
        if hide {
            let changed = !hiddenForFullScreen
            hiddenForFullScreen = true
            if changed || isVisible || leftIsland.isVisible || rightIsland.isVisible {
                super.orderOut(nil)
                leftIsland.orderOut(nil)
                rightIsland.orderOut(nil)
            }
        } else if hiddenForFullScreen {
            hiddenForFullScreen = false
            if !globallyHidden && !manuallyHidden {
                super.orderFrontRegardless()
                if leftIsland.hasContent { leftIsland.orderFrontRegardless() }
                if rightIsland.hasContent { rightIsland.orderFrontRegardless() }
            }
        }
    }

    func render(pins: [BarItem], tasks: [BarItem], needsPermission: Bool, clock: BarItem? = nil,
                compact: Bool, drawer: Bool = true, trash: BarItem? = nil, showDesktop: BarItem? = nil,
                nowPlaying: BarItem? = nil, nowPlayingWidth: CGFloat = 0,
                nowPlayingControls: [(item: BarItem, width: CGFloat)] = [],
                monitor: BarItem? = nil, monitorWidth: CGFloat = 0,
                agentQuota: BarItem? = nil, agentQuotaWidth: CGFloat = 0,
                vpn: BarItem? = nil,
                inputSource: BarItem? = nil,
                controlCenter: BarItem? = nil,
                weather: BarItem? = nil, weatherWidth: CGFloat = 0,
                clockWidth: CGFloat = 0) {
        guard !strip.isDragging else { return }
        if compact != display.compact {
            display.compact = compact
            Glass.radius(display.barRadius, on: glass)
        }

        let edgeMargin: CGFloat = 12
        let islandGap: CGFloat = 10
        let screenW = display.visible.width

        // 1. Left Island: Now Playing (Track + Lyrics + Inline Playback Controls)
        var leftEntries: [(item: BarItem, width: CGFloat)] = []
        var leftDividers = Set<Int>()
        if let nowPlaying, nowPlayingWidth > 0, screenW >= 720 {
            leftEntries.append((nowPlaying, nowPlayingWidth))
            if !nowPlayingControls.isEmpty, screenW >= 820 {
                leftDividers.insert(leftEntries.count)
                leftEntries.append(contentsOf: nowPlayingControls)
            }
        }
        let leftWidth = TrayIslandPanel.measureWidth(entries: leftEntries, compact: compact, dividerBefore: leftDividers)
        let isBarHidden = manuallyHidden || hiddenForFullScreen
        leftIsland.update(
            display: display,
            x: display.visible.minX + edgeMargin,
            entries: leftEntries,
            dividerBefore: leftDividers,
            collapsed: collapsed,
            parentHidden: isBarHidden
        )

        // 2. Right Island: System Monitor + Input Source + Control Center + Clock/Calendar/Weather
        var rightEntries: [(item: BarItem, width: CGFloat)] = []
        var rightDividers = Set<Int>()
        if let monitor, monitorWidth > 0, screenW >= 760 {
            rightEntries.append((monitor, monitorWidth))
        }
        if let agentQuota, agentQuotaWidth > 0, screenW >= 700 {
            if !rightEntries.isEmpty { rightDividers.insert(rightEntries.count) }
            rightEntries.append((agentQuota, agentQuotaWidth))
        }
        if let vpn, screenW >= 620 {
            if !rightEntries.isEmpty && agentQuota == nil { rightDividers.insert(rightEntries.count) }
            rightEntries.append((vpn, compact ? 28 : 30))
        }
        if let inputSource, screenW >= 560 {
            if !rightEntries.isEmpty && vpn == nil { rightDividers.insert(rightEntries.count) }
            rightEntries.append((inputSource, compact ? 28 : 30))
        }
        if let controlCenter, screenW >= 560 {
            if !rightEntries.isEmpty && inputSource == nil && vpn == nil { rightDividers.insert(rightEntries.count) }
            rightEntries.append((controlCenter, compact ? 30 : 34))
        }
        if let weather, weatherWidth > 0, screenW >= 680 {
            if !rightEntries.isEmpty { rightDividers.insert(rightEntries.count) }
            rightEntries.append((weather, weatherWidth))
        }
        if let clock, clockWidth > 0, screenW >= 600 {
            if !rightEntries.isEmpty && weather == nil { rightDividers.insert(rightEntries.count) }
            rightEntries.append((clock, clockWidth))
        }
        let rightWidth = TrayIslandPanel.measureWidth(entries: rightEntries, compact: compact, dividerBefore: rightDividers)
        rightIsland.update(
            display: display,
            x: display.visible.maxX - edgeMargin - rightWidth,
            entries: rightEntries,
            dividerBefore: rightDividers,
            collapsed: collapsed,
            parentHidden: isBarHidden
        )

        // 3. Center Island: Window Management (stays centered & never overlaps left/right islands)
        let leftClear = leftWidth > 0 ? (edgeMargin + leftWidth + islandGap) : edgeMargin
        let rightClear = rightWidth > 0 ? (edgeMargin + rightWidth + islandGap) : edgeMargin
        let maxCenterBudget = max(200, floor(screenW - leftClear - rightClear))
        let items = BarItem.combined(pins: pins, tasks: tasks)
        let layout = StripLayout(screenWidth: min(screenW, maxCenterBudget + 24),
                                 preferredWidths: items.map(\.preferredWidth), compact: compact,
                                 permission: needsPermission, drawer: drawer,
                                 trash: trash != nil, showDesktop: showDesktop != nil)
        let barW = min(layout.width, maxCenterBudget)
        let idealX = floor(display.visible.midX - barW / 2)
        let clampedX = min(max(display.visible.minX + leftClear, idealX), display.visible.maxX - rightClear - barW)
        expanded = CGRect(x: clampedX, y: display.visible.minY, width: barW,
                          height: display.barHeight + display.bottomGap)
        applyFrame()
        strip.render(tasks: items, needsPermission: needsPermission, clock: nil, layout: layout,
                     drawerBadge: drawerBadge, trashItem: trash, showDesktopItem: showDesktop)
    }

    private func applyFrame() {
        var rect = expanded
        if collapsed { rect.size.height = 3 }
        glass.isHidden = collapsed
        if rect != frame { setFrame(rect, display: false); invalidateShadow() }
        let shape = CGRect(x: 0, y: display.bottomGap, width: rect.width, height: display.barHeight)
        if glass.frame != shape { glass.frame = shape }
        if strip.frame != glass.bounds { strip.frame = glass.bounds }
        leftIsland.applyFrame(collapsed: collapsed)
        rightIsland.applyFrame(collapsed: collapsed)
    }

    private func pointerOverAnyBar() -> Bool {
        let loc = NSEvent.mouseLocation
        return frame.contains(loc)
            || (leftIsland.isVisible && leftIsland.frame.contains(loc))
            || (rightIsland.isVisible && rightIsland.frame.contains(loc))
    }

    func updatePresence(inside: Bool? = nil) {
        hideTimer?.invalidate()
        let hovering = (inside == true) || pointerOverAnyBar()
        if !autoHide || hovering || showingLauncher || showingMembers || strip.isDragging {
            if collapsed { collapsed = false; applyFrame() }
        } else {
            hideTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.pointerOverAnyBar(), !self.strip.isDragging,
                          !self.showingLauncher, !self.showingMembers else { return }
                    self.collapsed = true
                    self.applyFrame()
                }
            }
        }
    }
}

// Appearance only. No panel is allowed to take focus from a document.
// Instantiate this subclass exclusively on the validated macOS 26 material path.
private final class ActiveMaterialPanel: TaskbarPanel {
    @objc(_hasActiveAppearance) dynamic func materialActive() -> Bool { true }
    @objc(_hasActiveAppearanceIgnoringKeyFocus) dynamic func materialVisible() -> Bool { true }
    @objc(_hasKeyAppearance) dynamic func materialKey() -> Bool { true }
    @objc(_hasMainAppearance) dynamic func materialMain() -> Bool { true }
    @objc(_hasActiveControls) dynamic func materialControls() -> Bool { true }
}
