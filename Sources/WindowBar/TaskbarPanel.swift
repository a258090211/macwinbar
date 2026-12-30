import AppKit

private final class BarSurface: NSView {
    var pointerChanged: ((Bool) -> Void)?
    private var area: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let next = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(next)
        area = next
    }
    override func mouseEntered(with event: NSEvent) { pointerChanged?(true) }
    override func mouseExited(with event: NSEvent) { pointerChanged?(false) }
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
        expanded = display.fullBar
        strip = TaskbarView(frame: CGRect(origin: .zero, size: expanded.size))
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
        hasShadow = false
        level = .floating
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        let surface = BarSurface(frame: strip.bounds)
        surface.addSubview(glass)
        surface.pointerChanged = { [weak self] inside in self?.updatePresence(inside: inside) }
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
    }

    override func orderFrontRegardless() {
        manuallyHidden = false
        guard !hiddenForFullScreen else { return }
        super.orderFrontRegardless()
    }

    override func orderOut(_ sender: Any?) {
        manuallyHidden = true
        super.orderOut(sender)
    }

    func setHiddenForFullScreen(_ hide: Bool, globallyHidden: Bool) {
        if hide {
            let changed = !hiddenForFullScreen
            hiddenForFullScreen = true
            if changed || isVisible {
                super.orderOut(nil)
            }
        } else if hiddenForFullScreen {
            hiddenForFullScreen = false
            if !globallyHidden && !manuallyHidden {
                super.orderFrontRegardless()
            }
        }
    }

    func render(pins: [BarItem], tasks: [BarItem], needsPermission: Bool,
                launcher: Bool = true, drawer: Bool = true, trash: BarItem? = nil,
                showDesktop: BarItem? = nil,
                nowPlaying: BarItem? = nil, nowPlayingWidth: CGFloat = 0,
                nowPlayingControls: [(item: BarItem, width: CGFloat)] = [],
                rightTrayEntries: [(item: BarItem, width: CGFloat)] = [],
                rightTrayDividers: Set<Int> = []) {
        guard !strip.isDragging else { return }

        let screenW = display.visible.width
        let edgePad: CGFloat = 8
        let zoneGap: CGFloat = 10
        let desktopSliverW: CGFloat = showDesktop != nil ? 10 : 0

        // 1. Left Zone: Now Playing + Inline Playback Controls
        var leftEntries: [(item: BarItem, width: CGFloat)] = []
        var leftDividers = Set<Int>()
        if let nowPlaying, nowPlayingWidth > 0, screenW >= 720 {
            leftEntries.append((nowPlaying, nowPlayingWidth))
            if !nowPlayingControls.isEmpty, screenW >= 820 {
                leftDividers.insert(leftEntries.count)
                leftEntries.append(contentsOf: nowPlayingControls)
            }
        }

        // 2. Unified full-width docked bar frame flush to screen bottom
        expanded = display.fullBar
        applyFrame()

        let leftW = TaskbarView.measureZoneWidth(entries: leftEntries, dividerBefore: leftDividers)
        let rightW = TaskbarView.measureZoneWidth(entries: rightTrayEntries, dividerBefore: rightTrayDividers)
        let leftClear = leftW > 0 ? (edgePad + leftW + zoneGap) : edgePad
        let rightTrailingPad = desktopSliverW > 0 ? (desktopSliverW + 6) : edgePad
        let rightClear = rightW > 0 ? (rightTrailingPad + rightW + zoneGap) : rightTrailingPad
        let maxCenterBudget = max(120, floor(screenW - leftClear - rightClear))

        let items = BarItem.combined(pins: pins, tasks: tasks)
        let layout = StripLayout(
            screenWidth: screenW,
            preferredWidths: items.map(\.preferredWidth),
            permission: needsPermission,
            launcher: launcher,
            drawer: drawer,
            trash: trash != nil,
            showDesktop: false,
            exactMaxWidth: maxCenterBudget
        )

        let centerW = min(layout.width, maxCenterBudget)
        let idealCenterX = floor((screenW - centerW) / 2)
        let centerOriginX = min(max(leftClear, idealCenterX), screenW - rightClear - centerW)

        strip.renderUnified(
            tasks: items,
            needsPermission: needsPermission,
            layout: layout,
            centerOriginX: centerOriginX,
            drawerBadge: drawerBadge,
            trashItem: trash,
            showDesktopItem: showDesktop,
            leftEntries: leftEntries,
            leftDividers: leftDividers,
            rightEntries: rightTrayEntries,
            rightDividers: rightTrayDividers,
            edgePad: edgePad
        )
    }

    private func applyFrame() {
        var rect = expanded
        if collapsed { rect.size.height = 3 }
        glass.isHidden = collapsed
        if rect != frame { setFrame(rect, display: false) }
        let shape = CGRect(x: 0, y: 0, width: rect.width, height: display.barHeight)
        if glass.frame != shape { glass.frame = shape }
        if strip.frame != glass.bounds { strip.frame = glass.bounds }
    }

    private func pointerOverAnyBar() -> Bool {
        frame.contains(NSEvent.mouseLocation)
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

private final class ActiveMaterialPanel: TaskbarPanel {
    @objc func _isActive() -> Bool { true }
}
