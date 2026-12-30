import AppKit

final class TaskbarView: NSView {
    var nativeGlass = false { didSet { needsDisplay = true } }
    var updateAvailable = false
    private var compact = false
    private var buttons: [BarItem.ID: BarButton] = [:]
    private var titlePlates: [BarItem.ID: NSView] = [:]
    private var separators: [CGFloat] = []
    private(set) var overflow: [BarItem] = []
    var invoke: ((BarItem.ID, NSView, Bool) -> Void)?
    var dropped: ((BarItem.ID, BarItem.ID, DropAction) -> Void)?
    var hoverGroup: ((BarButton, Bool) -> Void)?
    var ungroup: ((BarButton) -> Void)?
    var pressBegan: ((BarButton) -> Void)?
    var groupDrop: ((BarButton, CGPoint, BarButton?) -> UUID?)?
    var dragBegan: (() -> Void)?
    var groupPreview: ((String?) -> Void)?
    private var escapeMonitor: Any?
    private var escapeTimer: Timer?
    private var cancelled = false
    private weak var draggingButton: BarButton?
    private var memberDragging = false
    func button(for id: UUID) -> BarButton? { buttons.values.first { $0.item.id == .task(id) } }

    var dragEnded: (() -> Void)?
    var dropURL: ((URL, Bool) -> Bool)?
    var dropTrash: (([URL]) -> Bool)?
    var dropOutside: ((BarItem.ID, NSPoint) -> Void)?
    private let drawerType = NSPasteboard.PasteboardType("local.windowbar.drawer")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL, drawerType])
    }
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        escapeTimer?.invalidate()
        timer?.invalidate()
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            escapeTimer?.invalidate(); escapeTimer = nil
            timer?.invalidate(); timer = nil
            if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor); self.escapeMonitor = nil }
        }
    }

    private func updateTrashDropHighlight(_ sender: NSDraggingInfo) -> Bool {
        let loc = convert(sender.draggingLocation, from: nil)
        let overTrash = buttons[.trash]?.frame.contains(loc) == true
        if let trashBtn = buttons[.trash], trashBtn.isHighlighted != overTrash {
            trashBtn.isHighlighted = overTrash
            trashBtn.needsDisplay = true
        }
        return overTrash
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if sender.draggingPasteboard.availableType(from: [drawerType]) != nil && sender.draggingSource != nil { return .move }
        guard sender.draggingPasteboard.availableType(from: [.fileURL]) != nil else { return [] }
        return updateTrashDropHighlight(sender) ? .move : .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if sender.draggingPasteboard.availableType(from: [drawerType]) != nil && sender.draggingSource != nil { return .move }
        guard sender.draggingPasteboard.availableType(from: [.fileURL]) != nil else { return [] }
        return updateTrashDropHighlight(sender) ? .move : .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        if let trashBtn = buttons[.trash], trashBtn.isHighlighted {
            trashBtn.isHighlighted = false
            trashBtn.needsDisplay = true
        }
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer {
            if let trashBtn = buttons[.trash], trashBtn.isHighlighted {
                trashBtn.isHighlighted = false
                trashBtn.needsDisplay = true
            }
        }
        if sender.draggingPasteboard.availableType(from: [drawerType]) != nil { return sender.draggingSource != nil }
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              let first = urls.first else { return false }
        let loc = convert(sender.draggingLocation, from: nil)
        if buttons[.trash]?.frame.contains(loc) == true {
            return dropTrash?(urls) == true
        }
        let atDrawer = buttons[.drawer]?.frame.contains(loc) == true
        return dropURL?(first, atDrawer) == true
    }

    func nearestTask(to screenPoint: NSPoint) -> (UUID, DropAction)? {
        guard let window, window.frame.contains(screenPoint) else { return nil }
        let point = convert(window.convertPoint(fromScreen: screenPoint), from: nil)
        let tasks = buttons.values.filter { if case .task = $0.item.id { return true }; return false }
        guard let target = tasks.min(by: { abs($0.frame.midX-point.x) < abs($1.frame.midX-point.x) }),
              case .task(let id) = target.item.id else { return nil }
        return (id, point.x < target.frame.midX ? .before : .after)
    }

    private var ghost: NSImageView?
    private var marker: CGFloat?
    private var dwell = HoverDrop<BarItem.ID>()
    private var timer: Timer?
    private var drop: (BarItem.ID, BarItem.ID, DropAction)?
    private var lastPoint = CGPoint.zero
    var isDragging: Bool { ghost != nil || memberDragging }

    override func rightMouseDown(with event: NSEvent) { invoke?(.settings, self, true) }

    override func draw(_ dirtyRect: NSRect) {
        Glass.drawSurface(in: bounds, radius: Display.barRadiusValue, titles: true, native: nativeGlass)
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        (dark ? NSColor.white : .black).withAlphaComponent(dark ? 0.18 : 0.12).setFill()
        for x in separators { NSRect(x: x, y: bounds.midY - 10, width: 1, height: 20).fill() }
        if let x = marker {
            PanelPalette.nsInk.setFill()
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

    static func measureZoneWidth(entries: [(item: BarItem, width: CGFloat)], dividerBefore: Set<Int>) -> CGFloat {
        guard !entries.isEmpty else { return 0 }
        let gap: CGFloat = 2
        let dividerSpace: CGFloat = 11
        var width: CGFloat = 0
        for (idx, entry) in entries.enumerated() {
            if idx > 0 {
                width += dividerBefore.contains(idx) ? dividerSpace : gap
            }
            width += entry.width
        }
        return width
    }

    func renderUnified(
        tasks: [BarItem],
        needsPermission: Bool,
        layout: StripLayout,
        centerOriginX: CGFloat,
        drawerBadge: String? = nil,
        trashItem: BarItem? = nil,
        showDesktopItem: BarItem? = nil,
        leftEntries: [(item: BarItem, width: CGFloat)] = [],
        leftDividers: Set<Int> = [],
        rightEntries: [(item: BarItem, width: CGFloat)] = [],
        rightDividers: Set<Int> = [],
        edgePad: CGFloat = 8
    ) {
        guard !isDragging else { return }
        if compact != false { compact = false; needsDisplay = true }
        var used = Set<BarItem.ID>()
        var lines: [CGFloat] = []

        func place(_ item: BarItem, x: CGFloat, width: CGFloat, customHeight: CGFloat? = nil) {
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
            button.compact = false
            let height: CGFloat
            if let customHeight {
                height = customHeight
            } else {
                switch item.id {
                case .task, .app: height = bounds.height - 4
                default: height = layout.button
                }
            }
            let frame = NSRect(x: x, y: floor((bounds.height - height) / 2), width: width, height: height)
            if frame != button.frame { button.frame = frame }
            updateTitlePlate(for: button)
        }

        let gap: CGFloat = 2
        let dividerSpace: CGFloat = 11

        // 1. Left Zone (Now Playing)
        var leftCursor = edgePad
        for (idx, entry) in leftEntries.enumerated() {
            if idx > 0 {
                if leftDividers.contains(idx) {
                    lines.append(leftCursor + floor(dividerSpace / 2))
                    leftCursor += dividerSpace
                } else {
                    leftCursor += gap
                }
            }
            place(entry.item, x: leftCursor, width: entry.width, customHeight: layout.button)
            leftCursor += entry.width
        }

        // 2. Center Zone (Launcher + Permission + Tasks + Drawer + Trash)
        var end = centerOriginX + layout.margin
        if layout.launcherWidth > 0 {
            place(BarItem(id: .launcher, title: "启动台"), x: end, width: layout.launcherWidth)
            end += layout.launcherWidth
        }
        if needsPermission && layout.permissionWidth > 0 {
            if layout.launcherWidth > 0 { end += layout.gap }
            place(BarItem(id: .permission, title: "启用窗口切换", help: "允许辅助功能后，可以逐个切换和排列窗口"),
                  x: end, width: layout.permissionWidth)
            end += layout.permissionWidth
        }
        let hasLeading = layout.launcherWidth > 0 || (needsPermission && layout.permissionWidth > 0)
        let hasTrailing = layout.drawerWidth > 0 || layout.trashWidth > 0
        if !tasks.isEmpty {
            if hasLeading { lines.append(end + 5) }
            if hasTrailing { lines.append(centerOriginX + layout.trailingStart - 6) }
        }
        var start = centerOriginX + layout.taskStart
        for (task, width) in zip(tasks, layout.widths) {
            place(task, x: start, width: width)
            start += width + layout.gap
        }
        overflow = Array(tasks.dropFirst(layout.visible))
        if !overflow.isEmpty {
            place(BarItem(id: .overflow, title: "+\(overflow.count)", help: "更多窗口"), x: start, width: StripLayout.more)
        }
        var centerTrail = centerOriginX + layout.trailingStart
        if layout.drawerWidth > 0 {
            place(BarItem(id: .drawer, title: "应用抽屉", help: "应用抽屉 · 拖入窗口或固定应用以收纳", badge: drawerBadge),
                  x: centerTrail, width: layout.drawerWidth)
            centerTrail += layout.drawerWidth + layout.gap
        }
        if layout.trashWidth > 0, let trashItem {
            place(trashItem, x: centerTrail, width: layout.trashWidth)
        }

        // 3. Right Zone (Configurable System Tray Icons) + Fixed Windows-style Show Desktop Sliver
        let desktopSliverW: CGFloat = showDesktopItem != nil ? 10 : 0
        let rightTrailingPad = desktopSliverW > 0 ? (desktopSliverW + 6) : edgePad
        let rightTotalW = Self.measureZoneWidth(entries: rightEntries, dividerBefore: rightDividers)
        var rightCursor = max(edgePad, bounds.width - rightTrailingPad - rightTotalW)
        for (idx, entry) in rightEntries.enumerated() {
            if idx > 0 {
                if rightDividers.contains(idx) {
                    lines.append(rightCursor + floor(dividerSpace / 2))
                    rightCursor += dividerSpace
                } else {
                    rightCursor += gap
                }
            }
            place(entry.item, x: rightCursor, width: entry.width, customHeight: layout.button)
            rightCursor += entry.width
        }

        if let showDesktopItem {
            place(showDesktopItem, x: bounds.width - desktopSliverW, width: desktopSliverW, customHeight: bounds.height)
        }

        for (id, button) in buttons where !used.contains(id) {
            titlePlates.removeValue(forKey: id)?.removeFromSuperview()
            button.removeFromSuperview()
            buttons[id] = nil
        }
        if lines != separators { separators = lines; needsDisplay = true }
    }

    func drag(_ source: BarButton, to point: CGPoint) {
        guard !cancelled, !memberDragging else { return }
        if ghost == nil {
            dragBegan?()
            draggingButton = source
            escapeTimer = Self.watchEscape { [weak self] in self?.cancelDrag() }
            escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                if event.keyCode == 53 { self?.cancelDrag(); return nil }
                return event
            }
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
            let inset = max(6, hit.frame.width * 0.18)
            let before = x < inset || (x < hit.frame.width - inset && source.frame.minX > hit.frame.minX)
            if let (from, to) = source.item.reorderIDs(with: hit.item) {
                insertion = before ? hit.frame.minX - 2 : hit.frame.maxX + 2
                drop = (from, to, before ? .before : .after)
            }
            if source.item.canGroup(with: hit.item), hit.frame.contains(point), x >= inset, x < hit.frame.width - inset {
                candidate = hit.item.buttonID
            }
        }
        if let drawer = buttons[.drawer] {
            let accepts = !source.item.isFolder && drawer.frame.contains(point)
            if drawer.isHighlighted != accepts {
                drawer.isHighlighted = accepts
                drawer.needsDisplay = true
            }
            if accepts { drop = (source.item.buttonID, .drawer, .after); candidate = nil; insertion = nil }
        }
        if dwell.candidate != candidate {
            timer?.invalidate()
            if let old = dwell.candidate { buttons[old]?.preview = []; groupPreview?(nil) }
            dwell.update(candidate, at: now)
            if candidate != nil {
                let timer = Timer(timeInterval: HoverDrop<BarItem.ID>.delay + 0.01, repeats: false) {
                    [weak self, weak source] _ in
                    MainActor.assumeIsolated {
                        guard let self, let source, self.isDragging else { return }
                        self.updateTarget(source, at: self.lastPoint)
                    }
                }
                self.timer = timer
                RunLoop.main.add(timer, forMode: .common)
            }
        }
        let ready = dwell.ready(at: now)
        let readyButton = ready ? candidate.flatMap { buttons[$0] } : nil
        let incoming = window.flatMap { window in
            groupDrop?(source, window.convertPoint(toScreen: convert(point, to: nil)), readyButton)
        }
        if let incoming {
            drop = (source.item.id, .task(incoming), .group)
        } else if let target = readyButton {
            drop = (source.item.id, target.item.id, .group)
            if target.preview.isEmpty {
                target.preview = target.item.images + source.item.images
                let action = target.item.isFolder && source.item.isFolder ? "合并窗口组" :
                    (target.item.isFolder || source.item.isFolder ? "加入窗口组" : "创建窗口组")
                if !target.item.isFolder || groupDrop == nil {
                    groupPreview?("\(action) · \(target.preview.count) 扇")
                }
            }
        }
        ghost?.isHidden = ready || incoming != nil || !bounds.contains(point)
        let nextMarker = ready ? nil : insertion
        if marker != nextMarker {
            marker = nextMarker
            needsDisplay = true
        }
    }

    func finishDrag(_ source: BarButton, at point: CGPoint) {
        guard draggingButton === source else { return }
        if cancelled { drop = nil } else { updateTarget(source, at: point) }
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor); self.escapeMonitor = nil }
        escapeTimer?.invalidate(); escapeTimer = nil
        draggingButton = nil
        groupPreview?(nil)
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
        else if !cancelled, !bounds.contains(point), let window, !source.item.isFolder {
            dropOutside?(source.item.id, window.convertPoint(toScreen: convert(point, to: nil)))
        }
        drop = nil
        dragEnded?()
    }

    // The non-activating bar cannot become key. Check just Escape during
    // a drag without installing a global keyboard event monitor.
    static func watchEscape(_ cancel: @escaping @MainActor () -> Void) -> Timer {
        let timer = Timer(timeInterval: 0.025, repeats: true) { _ in
            if CGEventSource.keyState(.combinedSessionState, key: 53) {
                MainActor.assumeIsolated { cancel() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    func cancelDrag() {
        guard let source = draggingButton else { return }
        cancelled = true
        source.isHighlighted = false
        finishDrag(source, at: .zero)
    }

    func consumeCancelledDrag() -> Bool {
        defer { cancelled = false }
        return cancelled
    }

    /// A member drag starts in another nonactivating panel. Freeze this strip
    /// and use the same target geometry and insertion marks as a button drag.
    func blankTaskSpace(_ screenPoint: NSPoint) -> Bool {
        guard let window else { return false }
        let point = convert(window.convertPoint(fromScreen: screenPoint), from: nil)
        return bounds.contains(point) && !buttons.values.contains { $0.frame.contains(point) }
    }

    func memberTarget(at screenPoint: NSPoint, excluding source: UUID) -> (UUID, DropAction?)? {
        guard let window else { return nil }
        let point = convert(window.convertPoint(fromScreen: screenPoint), from: nil)
        guard bounds.contains(point), let target = buttons.values.first(where: { $0.frame.contains(point) }),
              case .task(let id) = target.item.id, id != source, target.item.canJoinGroup else { return nil }
        let fraction = (point.x - target.frame.minX) / target.frame.width
        if fraction > 0.18 && fraction < 0.82 { return (id, nil) }
        return (id, fraction <= 0.18 ? .before : .after)
    }

    func markMemberDrop(_ id: UUID?, action: DropAction?, image: NSImage?) {
        memberDragging = image != nil
        marker = nil
        for button in buttons.values where !button.preview.isEmpty { button.preview = [] }
        if let id, let button = button(for: id), let action {
            switch action {
            case .group: button.preview = button.item.images + [image].compactMap { $0 }
            case .before: marker = button.frame.minX - 2
            case .after: marker = button.frame.maxX + 2
            }
        }
        needsDisplay = true
    }
}
