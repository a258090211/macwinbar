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
    var autoHide = false { didSet { updatePresence() } }
    private var launcherOwners = Set<ObjectIdentifier>()
    var showingLauncher: Bool { !launcherOwners.isEmpty }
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
    }

    func render(pins: [BarItem], tasks: [BarItem], needsPermission: Bool, clock: BarItem,
                compact: Bool, drawer: Bool = true, statusItems: [BarItem] = []) {
        guard !strip.isDragging else { return }
        if compact != display.compact {
            display.compact = compact
            Glass.radius(display.barRadius, on: glass)
        }
        let items = BarItem.combined(pins: pins, tasks: tasks)
        let statusWidths = statusItems.map { $0.trayWidth(compact: compact) }
        let layout = StripLayout(screenWidth: display.visible.width,
                                 preferredWidths: items.map(\.preferredWidth), compact: compact,
                                 permission: needsPermission, drawer: drawer, statusCount: statusItems.count,
                                 statusWidths: statusWidths,
                                 clockPreferredWidth: clock.trayWidth(compact: compact))
        let bar = display.bar(width: layout.width)
        expanded = CGRect(x: bar.minX, y: display.visible.minY, width: bar.width,
                          height: bar.height + display.bottomGap)
        applyFrame()
        strip.render(tasks: items, needsPermission: needsPermission, clock: clock, layout: layout,
                     drawerBadge: drawerBadge, statusItems: statusItems)
    }

    private func applyFrame() {
        var rect = expanded
        if collapsed { rect.size.height = 3 }
        glass.isHidden = collapsed
        if rect != frame { setFrame(rect, display: false); invalidateShadow() }
        let shape = CGRect(x: 0, y: display.bottomGap, width: rect.width, height: display.barHeight)
        if glass.frame != shape { glass.frame = shape }
        if strip.frame != glass.bounds { strip.frame = glass.bounds }
    }

    func updatePresence(inside: Bool? = nil) {
        hideTimer?.invalidate()
        let hovering = inside ?? frame.contains(NSEvent.mouseLocation)
        if !autoHide || hovering || showingLauncher || showingMembers || strip.isDragging {
            if collapsed { collapsed = false; applyFrame() }
        } else {
            hideTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.frame.contains(NSEvent.mouseLocation), !self.strip.isDragging,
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
