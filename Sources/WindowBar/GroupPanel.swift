import AppKit

struct GroupEntry: Equatable {
    let id: UUID
    let title: String
    let detail: String
    let image: NSImage
    var focused = false
    var minimized = false
    var badge: String?
    var aiActivity: AIActivityInfo? = nil
    var thumbnail: ThumbnailSource?
}

private final class GroupControl: NSButton {
    private let run: () -> Void
    init(_ label: String, frame: CGRect = .zero, run: @escaping () -> Void) {
        self.run = run
        super.init(frame: frame)
        target = self
        action = #selector(trigger)
        font = .systemFont(ofSize: 12, weight: .medium)
        title = label
        bezelStyle = .accessoryBarAction
        focusRingType = .none
        setAccessibilityLabel(label)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    @objc private func trigger() { run() }
}

/// Drag hints pass clicks through. Only a completed edit offers Undo.
final class GroupNotice: NSPanel {
    private let surface = GlassSurface(radius: 22)
    private let symbol = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var undoEdit: (() -> Void)?
    private lazy var undo = GroupControl("撤销") { [weak self] in
        let action = self?.undoEdit
        self?.dismiss()
        action?()
    }
    private var timeout: DispatchWorkItem?
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: CGRect(x: 0, y: 0, width: 220, height: 44),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "窗口组操作"
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        animationBehavior = .none
        level = .init(rawValue: NSWindow.Level.floating.rawValue + 1)
        collectionBehavior = [.transient, .ignoresCycle, .moveToActiveSpace, .fullScreenNone]
        surface.frame = CGRect(origin: .zero, size: frame.size)
        contentView = Glass.wrap(surface, radius: 22)
        symbol.frame = CGRect(x: 14, y: 11, width: 22, height: 22)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        undo.bezelStyle = .push
        undo.image = NSImage(systemSymbolName: "arrow.uturn.backward", accessibilityDescription: nil)
        undo.imagePosition = .imageLeading
        undo.imageHugsTitle = true
        undo.toolTip = "撤销上一次窗口组编辑"
        for view in [symbol, label, undo] as [NSView] { surface.addSubview(view) }
    }

    func present(_ text: String, on host: TaskbarPanel, undo action: (() -> Void)? = nil, preview: Bool = false) {
        timeout?.cancel()
        undoEdit = action
        undo.isHidden = action == nil
        ignoresMouseEvents = action == nil
        let icon = preview ? "square.on.square" : action == nil ? "info.circle.fill" : "checkmark.circle.fill"
        symbol.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 17, weight: .medium))
        symbol.contentTintColor = preview ? PanelPalette.nsInk : action == nil ? .secondaryLabelColor : PanelPalette.nsSageGreen
        label.stringValue = preview ? "松手" + text : text
        label.toolTip = label.stringValue
        let trailing: CGFloat = action == nil ? 18 : 91
        let area = host.display.visible
        let textWidth = ceil(label.attributedStringValue.size().width) + 10
        let width = min(area.width - 20, 480, 44 + textWidth + trailing)
        let x = min(area.maxX - width - 10, max(area.minX + 10, floor(host.frame.midX - width / 2)))
        setFrame(CGRect(x: x, y: host.frame.maxY + 10, width: width, height: 44), display: false)
        label.frame = CGRect(x: 44, y: 12, width: max(1, width - 44 - trailing), height: 20)
        undo.frame = CGRect(x: width - 81, y: 6, width: 74, height: 32)
        invalidateShadow()
        orderFrontRegardless()
        guard !preview else { return }
        let task = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.dismiss() }
        }
        timeout = task
        DispatchQueue.main.asyncAfter(deadline: .now() + (action == nil ? 2.6 : 5), execute: task)
    }

    func dismiss() {
        timeout?.cancel()
        timeout = nil
        undoEdit = nil
        if isVisible { orderOut(nil) }
    }
}

/// Point sizes are shared by the hit tests, insertion indicators and keyboard navigation.
struct GroupGrid {
    static let gap: CGFloat = 6
    let columns: Int
    let size: CGSize
    let height: CGFloat
    let viewport: CGFloat
    let width: CGFloat

    init(count: Int, available: CGSize, previews: Bool) {
        let maximum = max(1, available.width - 20)
        let ideal: CGFloat = previews ? (count == 1 ? 248 : 216) : (count == 1 ? 236 : 172)
        let capacity = max(1, Int((maximum + Self.gap) / (min(ideal, 164) + Self.gap)))
        columns = max(1, min(capacity, count == 4 ? 2 : 3, count))
        let gaps = CGFloat(columns - 1) * Self.gap
        let cell = min(ideal, floor((maximum - gaps) / CGFloat(columns)))
        size = CGSize(width: cell, height: floor(cell * (previews ? 0.57 : 0.44)) + 36)
        width = cell * CGFloat(columns) + gaps
        let lines = max(1, (count + columns - 1) / columns)
        height = CGFloat(lines) * (size.height + Self.gap) - Self.gap
        viewport = min(height, max(1, available.height - 52), 2.35 * (size.height + Self.gap))
    }

    func frame(at index: Int) -> CGRect {
        CGRect(origin: CGPoint(x: CGFloat(index % columns) * (size.width + Self.gap),
                               y: CGFloat(index / columns) * (size.height + Self.gap)), size: size)
    }
}

final class GroupCard: NSButton {
    let entry: GroupEntry
    private weak var owner: GroupPanel?
    var preview: NSImage? { didSet { needsDisplay = true } }
    var selected = false { didSet { needsDisplay = true } }
    var insertion: Bool? { didSet { needsDisplay = true } }
    var allowDrag = true
    private var start: CGPoint?
    private var hovered = false { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }

    init(_ item: GroupEntry, owner: GroupPanel, frame: CGRect) {
        entry = item
        self.owner = owner
        super.init(frame: frame)
        isBordered = false
        title = ""
        focusRingType = .none
        let aiLine = item.aiActivity.flatMap { $0.state == .idle ? nil : $0.hoverStatusLine }
        let a11y = [item.title, item.detail, aiLine].compactMap { $0 }.joined(separator: "，")
        setAccessibilityLabel(a11y)
        toolTip = [item.title, item.detail, aiLine].compactMap { $0 }.joined(separator: "\n")
        target = self
        action = #selector(choose)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    func cancelPress() { start = nil; isHighlighted = false }
    @objc func choose() { owner?.send(.show(entry.id)) }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) {
        guard !event.modifierFlags.contains(.control) else { return }
        start = event.locationInWindow
        isHighlighted = true
    }
    override func mouseDragged(with event: NSEvent) {
        guard allowDrag, let start, let owner else { return }
        // A delayed drag event can be several samples behind the pointer.
        let pt = NSEvent.pressedMouseButtons & 1 != 0 ? owner.mouseLocationOutsideOfEventStream : event.locationInWindow
        if owner.isDragging || hypot(pt.x - start.x, pt.y - start.y) >= 5 {
            owner.drag(self, at: pt)
        }
    }
    override func mouseUp(with event: NSEvent) {
        guard start != nil, let owner else { return }
        cancelPress()
        if owner.isDragging { owner.finishDrag(self, at: event.locationInWindow) }
        else if bounds.contains(convert(event.locationInWindow, from: nil)) { choose() }
    }

    override func draw(_ dirtyRect: NSRect) {
        let accent = PanelPalette.nsInk
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 12, yRadius: 12)
        let hot = hovered && owner?.isDragging == false
        if hot || selected || isHighlighted {
            (selected ? accent : .labelColor).withAlphaComponent(isHighlighted ? 0.15 : 0.08).setFill()
            outline.fill()
        }
        if selected {
            accent.setStroke()
            outline.lineWidth = 2
            outline.stroke()
        }
        let well = CGRect(x: 5, y: 5, width: bounds.width - 10, height: bounds.height - 40)
        let shape = NSBezierPath(roundedRect: well, xRadius: 9, yRadius: 9)
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        NSColor.labelColor.withAlphaComponent(0.065).setFill()
        shape.fill()
        if let preview {
            let scale = min(well.width / preview.size.width, well.height / preview.size.height)
            let w = floor(preview.size.width * scale), h = floor(preview.size.height * scale)
            let rect = CGRect(x: floor(well.midX - w/2), y: floor(well.midY - h/2), width: w, height: h)
            preview.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        } else {
            let side = min(well.height - 12, 58)
            let icon = CGRect(x: floor(well.midX - side/2), y: floor(well.midY - side/2), width: side, height: side)
            entry.image.draw(in: icon, from: .zero, operation: .sourceOver, fraction: entry.minimized ? 0.7 : 1,
                             respectFlipped: true, hints: nil)
        }
        NSColor.labelColor.withAlphaComponent(0.11).setStroke()
        shape.stroke()
        if let ai = entry.aiActivity, ai.state != .idle, !ai.hoverStatusLine.isEmpty {
            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let pillFont = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
            let pStyle = NSMutableParagraphStyle()
            pStyle.lineBreakMode = .byTruncatingTail
            let labelAttrs: [NSAttributedString.Key: Any] = [
                .font: pillFont,
                .foregroundColor: dark ? NSColor.white.withAlphaComponent(0.95) : NSColor.labelColor,
                .paragraphStyle: pStyle
            ]
            let line = ai.hoverStatusLine as NSString
            let textSize = line.size(withAttributes: labelAttrs)
            let maxPillW = max(48, well.width - 12)
            let pillW = min(maxPillW, ceil(textSize.width) + 24)
            let pillH: CGFloat = 20
            let pillRect = CGRect(x: well.minX + 6, y: well.maxY - pillH - 6, width: pillW, height: pillH)
            let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: pillH / 2, yRadius: pillH / 2)
            (dark ? NSColor(white: 0.10, alpha: 0.82) : NSColor(white: 0.98, alpha: 0.90)).setFill()
            pillPath.fill()
            ai.state.tintColor.withAlphaComponent(dark ? 0.55 : 0.45).setStroke()
            pillPath.lineWidth = 1
            pillPath.stroke()
            ai.state.tintColor.setFill()
            NSBezierPath(ovalIn: CGRect(x: pillRect.minX + 7, y: pillRect.midY - 3, width: 6, height: 6)).fill()
            let textRect = CGRect(
                x: pillRect.minX + 17,
                y: floor(pillRect.midY - ceil(textSize.height) / 2),
                width: max(8, pillRect.width - 23),
                height: ceil(textSize.height)
            )
            line.draw(in: textRect, withAttributes: labelAttrs)
        }
        NSGraphicsContext.restoreGraphicsState()

        let baseline = well.maxY + 16
        var left = well.minX + 3
        if preview != nil {
            entry.image.draw(in: CGRect(x: left, y: baseline - 10, width: 20, height: 20), from: .zero,
                             operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            left += 25
        }
        var right = well.maxX - 4
        if let badge = entry.badge {
            let text = badge as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10.5, weight: .medium),
                                                       .foregroundColor: NSColor.secondaryLabelColor]
            let size = text.size(withAttributes: attrs)
            let pill = CGRect(x: right - ceil(size.width) - 12, y: baseline - 9, width: ceil(size.width) + 12, height: 18)
            NSColor.labelColor.withAlphaComponent(0.075).setFill()
            NSBezierPath(roundedRect: pill, xRadius: 6, yRadius: 6).fill()
            text.draw(at: CGPoint(x: pill.minX + 6, y: floor(baseline - size.height/2)), withAttributes: attrs)
            right = pill.minX - 6
        }
        if entry.focused {
            accent.setFill()
            NSBezierPath(ovalIn: CGRect(x: right - 6, y: baseline - 3, width: 6, height: 6)).fill()
            right -= 13
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        let font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        let title = entry.title as NSString
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: style,
            .foregroundColor: entry.minimized ? NSColor.secondaryLabelColor : NSColor.labelColor]
        let textHeight = ceil(title.size(withAttributes: attributes).height)
        title.draw(in: CGRect(x: left, y: floor(baseline - textHeight/2), width: max(1, right-left), height: textHeight+1),
                   withAttributes: attributes)
        if let after = insertion {
            accent.setFill()
            let line = CGRect(x: after ? bounds.maxX - 3 : 0, y: 5, width: 3, height: bounds.height - 10)
            NSBezierPath(roundedRect: line, xRadius: 1.5, yRadius: 1.5).fill()
        }
    }
}

/// A cursor image is clipped by macOS and can be replaced when crossing
/// windows. Keep the miniature in a mouse-transparent panel above the grid.
final class GroupDragPreview: NSPanel {
    let card: GroupCard
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    init(_ source: GroupCard, owner: GroupPanel) {
        let rect = CGRect(x: 0, y: 0, width: 154, height: 118)
        card = GroupCard(source.entry, owner: owner, frame: rect)
        super.init(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        isMovable = false
        isOpaque = false
        backgroundColor = .clear
        alphaValue = 0.70
        hasShadow = true
        animationBehavior = .none
        level = .init(rawValue: owner.level.rawValue + 1)
        collectionBehavior = [.transient, .ignoresCycle, .moveToActiveSpace, .fullScreenNone]
        card.preview = source.preview
        card.setAccessibilityElement(false)
        Glass.clip(card, radius: 12)
        card.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        contentView = card
    }

    func follow(_ point: CGPoint) {
        // Keep one hotspot across display boundaries, even at the screen edge.
        let origin = CGPoint(x: point.x - frame.width / 2, y: point.y - frame.height / 2)
        if frame.origin != origin { setFrameOrigin(origin) }
        if !isVisible { orderFrontRegardless() }
    }
}

/// Hover never takes focus. Explicit preview and an accepted edit keep
/// the same panel open, including when the pointer was released outside it.
final class GroupPanel: NSPanel {
    enum Command {
        case show(UUID), close(UUID), minimize(UUID), arrange(UUID, Placement)
        case extract(UUID), reorder(UUID, UUID, Bool), drop(UUID, UUID, DropAction)
    }

    private final class QuickIconButton: NSButton {
        private let run: () -> Void
        private let destructive: Bool
        private var hovered = false { didSet { if oldValue != hovered { needsDisplay = true } } }
        private var tracking: NSTrackingArea?

        init(symbol: String, tip: String, destructive: Bool = false, run: @escaping () -> Void) {
            self.run = run
            self.destructive = destructive
            super.init(frame: .zero)
            isBordered = false
            title = ""
            focusRingType = .none
            toolTip = tip
            setAccessibilityLabel(tip)
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?
                .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
            contentTintColor = .secondaryLabelColor
            target = self
            action = #selector(trigger)
        }

        required init?(coder: NSCoder) { fatalError() }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        @objc private func trigger() { run() }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                      owner: self, userInfo: nil)
            addTrackingArea(area)
            tracking = area
        }

        override func mouseEntered(with event: NSEvent) {
            hovered = true
            contentTintColor = destructive ? .systemRed : .labelColor
        }

        override func mouseExited(with event: NSEvent) {
            hovered = false
            contentTintColor = .secondaryLabelColor
        }

        override func draw(_ dirtyRect: NSRect) {
            if hovered || isHighlighted {
                let tint: NSColor = destructive ? .systemRed : .labelColor
                tint.withAlphaComponent(isHighlighted ? 0.18 : 0.10).setFill()
                NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6).fill()
            }
            super.draw(dirtyRect)
        }
    }

    private let surface = GlassSurface(radius: 19)
    private let grid = FlippedView()
    private let scroll = NSScrollView()
    private let caption = NSTextField(labelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private lazy var enable = GroupControl("启用缩略图") { [weak self] in self?.requestAccess() }
    private lazy var undo = GroupControl("撤销") { [weak self] in self?.performUndo() }
    private lazy var leftHalfButton = QuickIconButton(symbol: "rectangle.lefthalf.filled", tip: "左半屏") { [weak self] in
        guard let self, let id = self.cards.first?.entry.id else { return }
        self.dismiss()
        self.handler?(.arrange(id, .left))
    }
    private lazy var rightHalfButton = QuickIconButton(symbol: "rectangle.righthalf.filled", tip: "右半屏") { [weak self] in
        guard let self, let id = self.cards.first?.entry.id else { return }
        self.dismiss()
        self.handler?(.arrange(id, .right))
    }
    private lazy var minimizeButton = QuickIconButton(symbol: "minus", tip: "最小化 / 还原") { [weak self] in
        guard let self, let id = self.cards.first?.entry.id else { return }
        self.dismiss()
        self.handler?(.minimize(id))
    }
    private lazy var closeButton = QuickIconButton(symbol: "xmark", tip: "关闭窗口", destructive: true) { [weak self] in
        guard let self, let id = self.cards.first?.entry.id else { return }
        self.dismiss()
        self.handler?(.close(id))
    }
    private var receipt: (message: String, action: () -> Void)?
    private var expiry: Timer?
    private var cards: [GroupCard] = []
    private var columns = 1
    private var current: UUID?
    private var hoverOnly = false
    private(set) var singleWindow = false
    private var outside: Any?
    private var escapeMonitor: Timer?
    private var dismissTimer: Timer?
    private var dwell = HoverDrop<UUID>()
    private var dwellTimer: Timer?
    private var scrollTimer: Timer?
    private var destination: Command?
    private var dragPoint = CGPoint.zero
    private weak var draggingCard: GroupCard?
    private weak var insertionCard: GroupCard?
    private var dragFeedback: (target: UUID?, action: DropAction?, hint: String)?
    private var dragPreview: GroupDragPreview?
    private var cursorPushed = false
    private var canPreview = false
    private var thumbnailTask: Task<Void, Never>?
    private var visibleSources = Set<ThumbnailSource>()
    private(set) weak var host: TaskbarPanel?
    private(set) var anchor = UUID()
    private(set) var incoming = false
    var isDragging: Bool { draggingCard != nil }
    var handler: ((Command) -> Void)?
    var closed: (() -> Void)?
    override var canBecomeKey: Bool { !hoverOnly }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: CGRect(x: 0, y: 0, width: 400, height: 200),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "窗口组成员"
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isMovable = false
        isOpaque = false
        backgroundColor = .clear
        animationBehavior = .none
        level = .init(rawValue: NSWindow.Level.floating.rawValue + 2)
        collectionBehavior = [.transient, .ignoresCycle, .moveToActiveSpace]
        surface.frame = CGRect(origin: .zero, size: frame.size)
        contentView = Glass.wrap(surface, radius: 19)
        caption.font = .systemFont(ofSize: 13, weight: .semibold)
        status.font = .systemFont(ofSize: 12, weight: .medium)
        status.lineBreakMode = .byTruncatingTail
        enable.toolTip = "需要允许 WindowBar 录制屏幕。只在浮窗打开时获取窗口缩略图，不保存到磁盘。"
        for button in [enable, undo] {
            button.isBordered = false
            button.contentTintColor = PanelPalette.nsInk
        }
        undo.image = NSImage(systemSymbolName: "arrow.uturn.backward", accessibilityDescription: nil)
        undo.imagePosition = .imageLeading
        undo.imageHugsTitle = true
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = grid
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
            name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        for view in [caption, status, scroll, enable, undo, leftHalfButton, rightHalfButton, minimizeButton, closeButton] as [NSView] {
            surface.addSubview(view)
        }
        surface.addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                              owner: self, userInfo: nil))
    }

    deinit {
        if let outside { NSEvent.removeMonitor(outside) }
        escapeMonitor?.invalidate()
        scrollTimer?.invalidate()
        dwellTimer?.invalidate()
        dismissTimer?.invalidate()
        expiry?.invalidate()
        thumbnailTask?.cancel()
        if cursorPushed { NSCursor.pop() }
    }

    func present(on panel: TaskbarPanel, id: UUID, entries: [GroupEntry], hover: Bool, singleWindow: Bool = false) {
        let same = isVisible && host === panel && anchor == id && self.singleWindow == singleWindow
        if !same {
            dismiss()
            host = panel
            panel.showingMembers = true
            anchor = id
            self.singleWindow = singleWindow
            canPreview = CGPreflightScreenCaptureAccess()
        }
        hoverOnly = hover
        keepOpen()
        refresh(entries, force: !same)
        if hover { orderFrontRegardless() } else { makeKeyAndOrderFront(nil) }
        if outside == nil {
            outside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
                [weak self] _ in self?.dismiss()
            }
        }
    }

    private func requestAccess() {
        dismiss()
        Self.requestThumbnailAccess()
    }

    static func requestThumbnailAccess() {
        if CGPreflightScreenCaptureAccess() { return }
        if !UserDefaults.standard.bool(forKey: "requestedGroupPreviewAccess") {
            UserDefaults.standard.set(true, forKey: "requestedGroupPreviewAccess")
            _ = CGRequestScreenCaptureAccess()
        } else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    func refresh(_ entries: [GroupEntry], force: Bool = false) {
        guard let host, !isDragging, !incoming else { return }
        let area = host.display.visible
        let y = host.frame.maxY + 7
        let layout = GroupGrid(count: entries.count, available: CGSize(width: area.width - 16, height: area.maxY - y - 8),
                               previews: canPreview)
        let width = layout.width + 20, height = layout.viewport + 50
        let button = host.strip.button(for: anchor)
        let center = button.map { host.convertToScreen($0.convert($0.bounds, to: nil)).midX } ?? host.frame.midX
        let x = min(area.maxX - width - 8, max(area.minX + 8, floor(center - width / 2)))
        let rect = CGRect(x: x, y: y, width: width, height: height)
        guard force || frame != rect || entries != cards.map(\.entry) else { return }
        let offset = force ? 0 : scroll.contentView.bounds.minY
        if let current, !entries.contains(where: { $0.id == current }) { self.current = nil }
        columns = layout.columns
        setFrame(rect, display: false)
        surface.frame = CGRect(origin: .zero, size: rect.size)
        caption.frame = CGRect(x: 16, y: height - 32, width: singleWindow ? max(60, width - 126) : 46, height: 20)
        caption.lineBreakMode = .byTruncatingTail
        caption.stringValue = singleWindow ? (entries.first?.detail.components(separatedBy: " · ").first ?? "窗口预览") : "窗口组"
        enable.frame = CGRect(x: width - (singleWindow ? 128 : 105), y: height - 35, width: 94, height: 28)
        undo.frame = CGRect(x: width - 79, y: height - 35, width: 68, height: 28)
        let actionY = height - 33
        closeButton.frame = CGRect(x: width - 32, y: actionY, width: 22, height: 22)
        minimizeButton.frame = CGRect(x: width - 56, y: actionY, width: 22, height: 22)
        rightHalfButton.frame = CGRect(x: width - 80, y: actionY, width: 22, height: 22)
        leftHalfButton.frame = CGRect(x: width - 104, y: actionY, width: 22, height: 22)
        scroll.frame = CGRect(x: 10, y: 10, width: layout.width, height: layout.viewport)
        grid.frame = CGRect(x: 0, y: 0, width: layout.width, height: layout.height)
        var previous = Dictionary(cards.map { ($0.entry.id, $0) }, uniquingKeysWith: { first, _ in first })
        cards = entries.enumerated().map { i, entry in
            let old = previous.removeValue(forKey: entry.id)
            let frame = layout.frame(at: i)
            if let old, old.entry == entry {
                old.allowDrag = !singleWindow
                old.frame = frame
                return old
            }
            let card = GroupCard(entry, owner: self, frame: frame)
            card.allowDrag = !singleWindow
            if let old, let source = entry.thumbnail, source == old.entry.thumbnail {
                if old.entry.title == entry.title { card.preview = old.preview }
                else { visibleSources.remove(source) }
            }
            old?.removeFromSuperview()
            grid.addSubview(card)
            return card
        }
        previous.values.forEach { $0.removeFromSuperview() }
        if grid.subviews != cards { grid.subviews = cards }
        grid.scroll(CGPoint(x: 0, y: min(offset, max(0, layout.height - layout.viewport))))
        updateSelection()
        updateHeader()
        loadVisible()
    }

    @objc private func scrolled() {
        guard isVisible else { return }
        loadVisible()
    }

    private func loadVisible() {
        guard canPreview else { return }
        let visible = scroll.contentView.bounds
        let sources = cards.compactMap { card -> ThumbnailSource? in
            guard card.frame.intersects(visible) else { card.preview = nil; return nil }
            return card.entry.thumbnail
        }
        let next = Set(sources)
        guard visibleSources != next else { return }
        visibleSources = next
        thumbnailTask?.cancel()
        let pending = cards.compactMap { card -> ThumbnailSource? in
            guard card.preview == nil, let source = card.entry.thumbnail, next.contains(source) else { return nil }
            return source
        }
        guard !pending.isEmpty else { return }
        thumbnailTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 65_000_000)
            guard !Task.isCancelled, let self else { return }
            guard self.isVisible else {
                self.visibleSources.subtract(pending)
                return
            }
            var loaded = Set<ThumbnailSource>()
            await GroupThumbnails.load(pending) { [weak self] source, image in
                guard !Task.isCancelled, let self, self.isVisible, self.visibleSources.contains(source),
                      let card = self.cards.first(where: { $0.entry.thumbnail == source }) else { return }
                loaded.insert(source)
                card.preview = NSImage(cgImage: image, size: .zero)
                if self.draggingCard === card { self.dragPreview?.card.preview = card.preview }
            }
            guard !Task.isCancelled else { return }
            self.visibleSources.subtract(Set(pending).subtracting(loaded))
        }
    }

    private func updateHeader(_ dragHint: String? = nil) {
        if singleWindow {
            undo.isHidden = true
            status.isHidden = true
            let showEnable = !canPreview
            enable.isHidden = !showEnable
            closeButton.isHidden = false
            minimizeButton.isHidden = showEnable
            rightHalfButton.isHidden = showEnable
            leftHalfButton.isHidden = showEnable
            let leftLimit = showEnable ? enable.frame.minX - 6 : leftHalfButton.frame.minX - 6
            caption.frame = CGRect(x: 14, y: surface.bounds.height - 32, width: max(40, leftLimit - 14), height: 20)
            return
        }
        status.isHidden = false
        for btn in [leftHalfButton, rightHalfButton, minimizeButton, closeButton] { btn.isHidden = true }
        let showReceipt = receipt != nil && dragHint == nil
        enable.isHidden = canPreview || showReceipt || dragHint != nil
        undo.isHidden = !showReceipt
        let end = !enable.isHidden ? enable.frame.minX : !undo.isHidden ? undo.frame.minX : surface.bounds.width - 14
        status.frame = CGRect(x: 64, y: surface.bounds.height - 32, width: max(1, end - 67), height: 19)
        status.textColor = dragHint != nil ? PanelPalette.nsInk : showReceipt ? .labelColor : .secondaryLabelColor
        status.stringValue = dragHint ?? receipt?.message ?? "\(cards.count) 扇"
    }

    func edited(_ message: String, undo: @escaping () -> Void) {
        keepOpen()
        hoverOnly = false
        makeKeyAndOrderFront(nil)
        receipt = (message, undo)
        expiry?.invalidate()
        expiry = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.clearReceipt() }
        }
        updateHeader()
    }
    private func clearReceipt() {
        expiry?.invalidate()
        receipt = nil
        if !isDragging && !incoming { updateHeader() }
    }
    func performUndo() {
        let action = receipt?.action
        clearReceipt()
        action?()
    }

    func send(_ command: Command) { handler?(command) }
    override func mouseEntered(with event: NSEvent) { keepOpen() }
    override func mouseExited(with event: NSEvent) { leave() }
    func keepOpen() { dismissTimer?.invalidate() }
    func leave() {
        guard hoverOnly, !isDragging, !incoming else { return }
        keepOpen()
        dismissTimer = Timer.scheduledTimer(withTimeInterval: 0.36, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.hoverOnly, !self.isDragging, !self.incoming, self.host?.strip.isDragging == false,
                      !self.frame.contains(NSEvent.mouseLocation), self.host?.strip.button(for: self.anchor)?.hovering != true
                else { return }
                self.dismiss()
            }
        }
    }

    private func updateSelection() {
        for card in cards { card.selected = current == card.entry.id }
    }

    override func resignKey() {
        super.resignKey()
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isKeyWindow, !self.isDragging, !self.incoming else { return }
                self.dismiss()
            }
        }
    }

    override func cancelOperation(_ sender: Any?) {
        if isDragging { clearDrag() } else { dismiss() }
    }
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            if event.keyCode == 53 { cancelOperation(nil); return }
            if isDragging || incoming { return }
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "z", receipt != nil {
                performUndo()
                return
            }
            if !cards.isEmpty {
                let selected = cards.firstIndex { $0.entry.id == current } ?? 0
                let next: Int
                switch event.keyCode {
                case 36, 76, 49: cards[selected].choose(); return
                case 123: next = (selected - 1 + cards.count) % cards.count
                case 124: next = (selected + 1) % cards.count
                case 125: next = min(selected + columns, cards.count - 1)
                case 126: next = max(selected - columns, 0)
                default: super.sendEvent(event); return
                }
                let card = cards[next]
                current = card.entry.id
                updateSelection()
                card.scrollToVisible(card.bounds)
                return
            }
        }
        super.sendEvent(event)
    }

    func dismiss() {
        if let outside { NSEvent.removeMonitor(outside); self.outside = nil }
        incoming = false
        if isDragging { clearDrag() }
        keepOpen()
        clearReceipt()
        host?.showingMembers = false
        host = nil
        if isVisible { orderOut(nil); closed?() }
        current = nil
        canPreview = false
        visibleSources.removeAll()
        thumbnailTask?.cancel()
        thumbnailTask = nil
        cards.forEach { $0.removeFromSuperview() }
        cards.removeAll()
    }

    /// The drag began in the taskbar's window. Its mouse-up is still delivered
    /// there, so hit test in screen coordinates, including across the gap.
    func incomingDrag(at point: CGPoint, overButton: Bool) -> Bool {
        keepOpen()
        let inside = frame.contains(point)
        incoming = inside || overButton
        updateHeader(incoming ? "松手加入此组" : "拖入浮窗加入此组")
        return inside
    }

    func endIncomingDrag() {
        guard incoming else { return }
        incoming = false
        updateHeader()
        if isVisible && !frame.contains(NSEvent.mouseLocation) { leave() }
    }

    func drag(_ card: GroupCard, at point: CGPoint) {
        guard let host else { return }
        if draggingCard == nil {
            keepOpen()
            draggingCard = card
            escapeMonitor = TaskbarView.watchEscape { [weak self] in
                guard let self, self.isDragging else { return }
                self.cancelOperation(nil)
            }
            card.alphaValue = 0.38
            dragPreview = GroupDragPreview(card, owner: self)
            cursorPushed = true
            NSCursor.closedHand.push()
        }
        dragPoint = point
        let key = card.entry.id
        let screen = convertPoint(toScreen: point)
        dragPreview?.follow(screen)
        let bar = host.strip
        let target = bar.memberTarget(at: screen, excluding: anchor)
        let center = target.flatMap { $0.1 == nil ? $0.0 : nil }
        let now = ProcessInfo.processInfo.systemUptime
        if center != dwell.candidate {
            dwellTimer?.invalidate()
            dwell.update(center, at: now)
            if center != nil {
                let timer = Timer(timeInterval: HoverDrop<UUID>.delay + 0.01, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, let card = self.draggingCard else { return }
                        self.drag(card, at: self.dragPoint)
                    }
                }
                dwellTimer = timer
                RunLoop.main.add(timer, forMode: .common)
            }
        }
        var insertion: GroupCard?
        var action: DropAction?
        destination = nil
        var hint = "左右拖动排序，拖出浮窗移出此组"
        let local = surface.convert(point, from: nil)
        if let (id, edge) = target {
            action = edge ?? (dwell.ready(at: now) ? .group : nil)
            if let action {
                destination = .drop(key, id, action)
                if action == .group {
                    hint = bar.button(for: id)?.item.isFolder == true ? "松手移到此组" : "松手创建窗口组"
                } else { hint = "松手移出，放在插入线处" }
            } else { hint = "停留片刻以成组" }
        } else if scroll.frame.contains(local) {
            let location = grid.convert(point, from: nil)
            if let hit = cards.first(where: { $0.frame.insetBy(dx: -3, dy: -3).contains(location) }), hit !== card {
                let after = location.x > hit.frame.midX
                insertion = hit
                if hit.insertion != after { hit.insertion = after }
                destination = .reorder(key, hit.entry.id, after)
                hint = "松手调整成员顺序"
            }
        } else if host.frame.contains(screen) ? bar.blankTaskSpace(screen) :
                    !frame.insetBy(dx: -16, dy: -16).contains(screen) && NSScreen.screens.contains(where: { $0.frame.contains(screen) }) {
            destination = .extract(key)
            hint = "松手移出此组"
        } else if !frame.contains(screen) {
            hint = "松手取消"
        }
        if insertionCard !== insertion {
            insertionCard?.insertion = nil
            insertionCard = insertion
        }
        scrollDuringDrag(at: local)
        // Moving within the same drop zone only needs to move the preview.
        if dragFeedback?.hint != hint { updateHeader(hint) }
        if dragFeedback == nil || dragFeedback?.target != target?.0 || dragFeedback?.action != action {
            bar.markMemberDrop(target?.0, action: action, image: card.entry.image)
        }
        dragFeedback = (target?.0, action, hint)
    }

    private func scrollDuringDrag(at point: CGPoint) {
        let rect = scroll.frame
        let y = scroll.contentView.bounds.minY
        let maxY = grid.bounds.height - rect.height
        let delta: CGFloat = point.y > rect.midY ? -12 : 12
        guard rect.contains(point), min(point.y - rect.minY, rect.maxY - point.y) < 18,
              (delta > 0 ? y < maxY : y > 0) else {
            scrollTimer?.invalidate()
            scrollTimer = nil
            return
        }
        guard scrollTimer == nil else { return }
        let timer = Timer(timeInterval: 0.04, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let card = self.draggingCard else { return }
                let origin = self.scroll.contentView.bounds.minY
                let up = self.surface.convert(self.dragPoint, from: nil).y > rect.midY
                self.grid.scroll(CGPoint(x: 0, y: max(0, min(maxY, origin + (up ? -12 : 12)))))
                self.drag(card, at: self.dragPoint)
            }
        }
        scrollTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func finishDrag(_ card: GroupCard, at point: CGPoint) {
        guard draggingCard === card else { return }
        drag(card, at: point)
        let command = destination
        clearDrag()
        if let command { send(command) }
        if !frame.contains(convertPoint(toScreen: point)) { leave() }
    }

    private func clearDrag() {
        dwellTimer?.invalidate()
        dwell = HoverDrop()
        escapeMonitor?.invalidate(); escapeMonitor = nil
        scrollTimer?.invalidate(); scrollTimer = nil
        draggingCard?.cancelPress()
        draggingCard?.alphaValue = 1
        draggingCard = nil
        dragPreview?.orderOut(nil)
        dragPreview = nil
        if cursorPushed {
            cursorPushed = false
            NSCursor.pop()
        }
        insertionCard?.insertion = nil
        insertionCard = nil
        dragFeedback = nil
        destination = nil
        host?.strip.markMemberDrop(nil, action: nil, image: nil)
        updateHeader()
        host?.strip.dragEnded?()
    }
}
