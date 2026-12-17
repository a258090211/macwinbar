import AppKit

final class TaskbarView: NSView {
    var nativeGlass = false { didSet { needsDisplay = true } }
    var updateAvailable = false {
        didSet { buttons[.settings]?.item.badge = updateAvailable ? "↑" : nil }
    }
    private var compact = false
    private var buttons: [BarItem.ID: BarButton] = [:]
    private var titlePlates: [BarItem.ID: NSView] = [:]
    private var separators: [CGFloat] = []
    private(set) var overflow: [BarItem] = []
    var invoke: ((BarItem.ID, NSView, Bool) -> Void)?
    var dropped: ((BarItem.ID, BarItem.ID, DropAction) -> Void)?
    var dissolve: ((UUID) -> Void)?
    var dragEnded: (() -> Void)?
    var dropURL: ((URL, Bool) -> Bool)?
    var dropOutside: ((BarItem.ID, NSPoint) -> Void)?
    private let drawerType = NSPasteboard.PasteboardType("local.windowbar.drawer")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL, drawerType])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if sender.draggingPasteboard.availableType(from: [drawerType]) != nil && sender.draggingSource != nil { return .move }
        return sender.draggingPasteboard.availableType(from: [.fileURL]) == nil ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if sender.draggingPasteboard.availableType(from: [drawerType]) != nil { return sender.draggingSource != nil }
        guard let url = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])?.first as? URL else { return false }
        let atDrawer = buttons[.drawer]?.frame.contains(convert(sender.draggingLocation, from: nil)) == true
        return dropURL?(url, atDrawer) == true
    }

    func nearestTask(to screenPoint: NSPoint) -> (UUID, DropAction)? {
        guard let window, window.frame.contains(screenPoint) else { return nil }
        let point = convert(window.convertPoint(fromScreen: screenPoint), from: nil)
        let tasks = buttons.values.filter { if case .task = $0.item.id { return true }; return false }
        guard let target = tasks.min(by: { abs($0.frame.midX-point.x) < abs($1.frame.midX-point.x) }),
              case .task(let id) = target.item.id else { return nil }
        return (id, point.x < target.frame.midX ? .before : .after)
    }

    func showSelection(_ id: BarItem.ID) {
        for button in buttons.values {
            if case .task = button.item.id { button.item.active = button.item.id == id }
        }
    }

    private var ghost: NSImageView?
    private var marker: CGFloat?
    private var dwell = HoverDrop<BarItem.ID>()
    private var timer: Timer?
    private var drop: (BarItem.ID, BarItem.ID, DropAction)?
    private var lastPoint = CGPoint.zero
    var isDragging: Bool { ghost != nil }

    override func rightMouseDown(with event: NSEvent) { invoke?(.settings, self, true) }

    override func draw(_ dirtyRect: NSRect) {
        Glass.drawSurface(in: bounds, radius: Display.barRadius(compact: compact), titles: !compact, native: nativeGlass)
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        (dark ? NSColor.white : .black).withAlphaComponent(dark ? 0.18 : 0.12).setFill()
        for x in separators { NSRect(x: x, y: bounds.midY - 10, width: 1, height: 20).fill() }
        if let x = marker {
            NSColor.controlAccentColor.setFill()
            NSBezierPath(roundedRect: NSRect(x: x - 1, y: 9, width: 2, height: bounds.height - 18),
                         xRadius: 1, yRadius: 1).fill()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        for button in buttons.values {
            button.needsDisplay = true
            updateTitlePlate(for: button)
        }
    }

    // Dark appearance uses its own regular, black-tinted glass behind each title.
    // These plates are siblings, so they never intercept the button's drag events.
    private func updateTitlePlate(for button: BarButton) {
        let id = button.item.buttonID
        let task: Bool
        switch button.item.id { case .task, .app: task = true; default: task = false }
        guard #available(macOS 26, *), task, !compact, !button.item.iconOnly, nativeGlass,
              effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua else {
            titlePlates.removeValue(forKey: id)?.removeFromSuperview()
            button.hasGlassTitle = false
            return
        }
        let rect = button.convert(button.titleRect, to: self)
        if let plate = titlePlates[id] {
            if plate.frame != rect { plate.frame = rect }
        } else {
            let plate = NSGlassEffectView(frame: rect)
            plate.contentView = NSView(frame: plate.bounds)
            plate.style = .regular
            plate.tintColor = NSColor.black.withAlphaComponent(0.30)
            plate.cornerRadius = 10
            titlePlates[id] = plate
            addSubview(plate, positioned: .below, relativeTo: button)
        }
        button.hasGlassTitle = true
    }

    func render(tasks: [BarItem], needsPermission: Bool, clock: BarItem, layout: StripLayout, drawerBadge: String? = nil) {
        guard !isDragging else { return }
        if compact != layout.compact { compact = layout.compact; needsDisplay = true }
        var used = Set<BarItem.ID>()
        var lines: [CGFloat] = []
        func place(_ item: BarItem, x: CGFloat, width: CGFloat) {
            used.insert(item.buttonID)
            let button: BarButton
            if let existing = buttons[item.buttonID] {
                button = existing
                button.item = item
            } else {
                button = BarButton(item)
                buttons[item.buttonID] = button
                addSubview(button)
            }
            button.compact = layout.compact
            let height: CGFloat
            switch item.id {
            case .task, .app: height = bounds.height - 8
            default: height = layout.button
            }
            let frame = NSRect(x: x, y: (bounds.height - height) / 2, width: width, height: height)
            if frame != button.frame { button.frame = frame }
            updateTitlePlate(for: button)
        }
        var end = layout.margin
        place(BarItem(id: .launcher, title: "启动台"), x: end, width: layout.button)
        end += layout.button
        if needsPermission {
            end += layout.gap
            place(BarItem(id: .permission, title: "启用窗口切换", help: "允许辅助功能后，可以逐个切换和排列窗口"),
                  x: end, width: layout.permissionWidth)
            end += layout.permissionWidth
        }
        if !tasks.isEmpty { lines = [end + 6, layout.trailingStart - 7] }
        var start = layout.taskStart
        for (task, width) in zip(tasks, layout.widths) {
            place(task, x: start, width: width)
            start += width + layout.gap
        }
        overflow = Array(tasks.dropFirst(layout.visible))
        if !overflow.isEmpty {
            place(BarItem(id: .overflow, title: "+\(overflow.count)", help: "更多窗口"), x: start, width: StripLayout.more)
        }
        if layout.drawerWidth > 0 {
            place(BarItem(id: .drawer, title: "应用抽屉", help: "应用抽屉 · 拖入窗口或固定应用以收纳", badge: drawerBadge),
                  x: layout.trailingStart, width: layout.button)
        }
        let settings = layout.trailingStart + layout.drawerWidth
        place(BarItem(id: .settings, title: "WindowBar 菜单", badge: updateAvailable ? "↑" : nil), x: settings, width: layout.button)
        if layout.clockWidth > 0 { place(clock, x: settings + layout.button, width: layout.clockWidth) }
        for (id, button) in buttons where !used.contains(id) {
            titlePlates.removeValue(forKey: id)?.removeFromSuperview()
            button.removeFromSuperview()
            buttons[id] = nil
        }
        if lines != separators { separators = lines; needsDisplay = true }
    }

    func drag(_ source: BarButton, to point: CGPoint) {
        if ghost == nil {
            let view = NSImageView(frame: .zero)
            view.image = source.item.images.first
            view.imageScaling = .scaleProportionallyUpOrDown
            view.alphaValue = 0.9
            view.wantsLayer = true
            view.layer?.shadowOpacity = 0.24
            view.layer?.shadowRadius = 3
            view.layer?.shadowOffset = CGSize(width: 0, height: -1)
            addSubview(view)
            ghost = view
            source.alphaValue = 0.3
            buttons.values.forEach { $0.needsDisplay = true }
        }
        lastPoint = point
        let size: CGFloat = source.compact ? 27 : 34
        ghost?.frame = CGRect(x: point.x - size/2, y: bounds.midY - size/2 + 3, width: size, height: size)
        updateTarget(source, at: point)
    }

    private func updateTarget(_ source: BarButton, at point: CGPoint) {
        let now = ProcessInfo.processInfo.systemUptime
        let nearby = buttons.values.filter {
            source.item.canGroup(with: $0.item) || source.item.reorderIDs(with: $0.item) != nil
        }
        let hit = nearby.first { $0.frame.contains(point) } ?? nearby.min {
            max(0, abs($0.frame.midX - point.x) - $0.frame.width / 2) <
            max(0, abs($1.frame.midX - point.x) - $1.frame.width / 2)
        }
        var candidate: BarItem.ID?
        var insertion: CGFloat?
        drop = nil
        if let hit, hit !== source, bounds.contains(point), hit.frame.insetBy(dx: -9, dy: -7).contains(point) {
            let x = point.x - hit.frame.minX
            let before = x < 4 || (x < hit.frame.width - 5 && source.frame.minX > hit.frame.minX)
            if let (from, to) = source.item.reorderIDs(with: hit.item) {
                insertion = before ? hit.frame.minX - 2 : hit.frame.maxX + 2
                drop = (from, to, before ? .before : .after)
            }
            if source.item.canGroup(with: hit.item), hit.frame.contains(point), x >= 4, x < hit.frame.width - 5 {
                candidate = hit.item.buttonID
            }
        }
        if let drawer = buttons[.drawer] {
            let accepts = !source.item.isFolder && drawer.frame.contains(point)
            drawer.isHighlighted = accepts
            drawer.needsDisplay = true
            if accepts { drop = (source.item.buttonID, .drawer, .after); candidate = nil; insertion = nil }
        }
        if dwell.candidate != candidate {
            timer?.invalidate()
            if let old = dwell.candidate { buttons[old]?.preview = [] }
            dwell.update(candidate, at: now)
            if candidate != nil {
                let timer = Timer(timeInterval: HoverDrop<BarItem.ID>.delay + 0.01, repeats: false) {
                    [weak self, weak source] _ in
                    guard let self, let source, self.isDragging else { return }
                    self.updateTarget(source, at: self.lastPoint)
                }
                self.timer = timer
                RunLoop.main.add(timer, forMode: .common)
            }
        }
        let ready = dwell.ready(at: now)
        if let candidate, ready, let target = buttons[candidate] {
            drop = (source.item.id, target.item.id, .group)
            if target.preview.isEmpty { target.preview = target.item.images + source.item.images }
        }
        ghost?.isHidden = ready
        marker = ready ? nil : insertion
        needsDisplay = true
    }

    func finishDrag(_ source: BarButton, at point: CGPoint) {
        updateTarget(source, at: point)
        timer?.invalidate()
        if let old = dwell.candidate { buttons[old]?.preview = [] }
        dwell = HoverDrop()
        source.alphaValue = 1
        buttons[.drawer]?.isHighlighted = false
        ghost?.removeFromSuperview()
        ghost = nil
        marker = nil
        buttons.values.forEach { $0.needsDisplay = true }
        needsDisplay = true
        if let (from, to, action) = drop { dropped?(from, to, action) }
        else if !bounds.contains(point), let window, !source.item.isFolder {
            dropOutside?(source.item.id, window.convertPoint(toScreen: convert(point, to: nil)))
        }
        drop = nil
        dragEnded?()
    }
}
