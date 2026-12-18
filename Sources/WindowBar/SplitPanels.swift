import AppKit

/// Split affordances never activate WindowBar. Only the chooser takes key
/// events, and only while it is onscreen.
class SplitOverlay: NSPanel {
    override var canBecomeMain: Bool { false }
    override var canBecomeKey: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    init(title: String) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        self.title = title
        backgroundColor = .clear
        isOpaque = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isMovable = false
        animationBehavior = .none
        level = .floating
        collectionBehavior = [.transient, .ignoresCycle, .moveToActiveSpace, .fullScreenNone]
        hasShadow = false
    }

    func show(_ rect: CGRect) {
        if frame != rect { setFrame(rect, display: true) }
        if !isVisible { orderFrontRegardless() }
    }
}

private final class SnapBarView: NSView {
    override var isFlipped: Bool { true }
    var layoutInfo: SnapBarLayout?
    var selected: SnapZone?

    override func draw(_ dirtyRect: NSRect) {
        guard let bar = layoutInfo else { return }
        let accent = NSColor.controlAccentColor
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        for tile in bar.tiles {
            let active = tile.zone == selected
            let related = tile.zone.template == selected?.template
            let frame = tile.rect.offsetBy(dx: -bar.frame.minX, dy: -bar.frame.minY).insetBy(dx: 2, dy: 2)
            let path = NSBezierPath(roundedRect: frame, xRadius: 5, yRadius: 5)
            let tint = related ? accent : NSColor.labelColor
            let fill = active ? accent : tint.withAlphaComponent(related ? 0.17 : 0.12)
            fill.setFill()
            path.fill()
            (active ? accent : tint.withAlphaComponent(contrast ? 0.85 : (related ? 0.62 : 0.36))).setStroke()
            path.lineWidth = contrast || active ? 2 : 1
            path.stroke()
            if active {
                NSColor.white.withAlphaComponent(0.96).setFill()
                NSBezierPath(ovalIn: CGRect(x: frame.midX - 3, y: frame.midY - 3, width: 6, height: 6)).fill()
            }
        }
    }
}

/// The dragged app retains the mouse. Hit testing is performed by SnapBarLayout.
final class SnapBar: SplitOverlay {
    private let surface = SnapBarView()

    init() {
        super.init(title: "分屏布局")
        ignoresMouseEvents = true
        level = .init(rawValue: NSWindow.Level.floating.rawValue + 3)
        contentView = Glass.wrap(surface, radius: 20)
        hasShadow = true
    }

    func present(_ bar: SnapBarLayout, selected: SnapZone?) {
        if surface.layoutInfo != bar || surface.selected != selected {
            surface.layoutInfo = bar
            surface.selected = selected
            surface.needsDisplay = true
        }
        show(bar.display.flipped(bar.frame))
    }
}

private final class PreviewPlate: NSView {
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor
        layer?.borderWidth = 2
        layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.85).cgColor
    }
}

final class SnapPreview: SplitOverlay {
    init() {
        super.init(title: "分屏预览")
        ignoresMouseEvents = true
        level = .init(rawValue: NSWindow.Level.floating.rawValue + 2)
        let plate = PreviewPlate()
        Glass.clip(plate, radius: 14)
        contentView = plate
    }

    override func show(_ rect: CGRect) {
        contentView?.needsDisplay = true
        super.show(rect)
    }
}

final class SplitNotice: SplitOverlay {
    private var hide: DispatchWorkItem?

    init() {
        super.init(title: "分屏提示")
        ignoresMouseEvents = true
        let label = NSTextField(labelWithString: "未能调整窗口大小，无法分屏")
        label.font = .systemFont(ofSize: 14, weight: .medium)
        label.sizeToFit()
        label.frame.origin = CGPoint(x: 16, y: 10)
        let plate = NSView(frame: CGRect(x: 0, y: 0, width: label.frame.maxX + 16, height: label.frame.maxY + 10))
        plate.addSubview(label)
        setContentSize(plate.frame.size)
        contentView = Glass.wrap(plate, radius: 14)
        hasShadow = true
    }

    func present(in area: CGRect) {
        show(CGRect(x: floor(area.midX - frame.width / 2), y: area.maxY - frame.height - 32,
                    width: frame.width, height: frame.height))
        hide?.cancel()
        let later = DispatchWorkItem { [weak self] in self?.orderOut(nil) }
        hide = later
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: later)
    }

    func dismiss() {
        hide?.cancel()
        if isVisible { orderOut(nil) }
    }
}

struct SplitChoice {
    let id: UUID
    let title: String
    let app: String
    let icon: NSImage?
}

private final class SplitChoiceButton: NSButton {
    var choose: (() -> Void)?
    var hover: (() -> Void)?
    var selected = false { didSet { needsDisplay = true } }
    let choice: SplitChoice

    init(_ choice: SplitChoice, frame: CGRect) {
        self.choice = choice
        super.init(frame: frame)
        isBordered = false
        title = ""
        setAccessibilityLabel(choice.title + "，" + choice.app)
        setAccessibilityIdentifier("split-choice-" + choice.id.uuidString)
        toolTip = choice.title
        target = self
        action = #selector(accept)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                       owner: self, userInfo: nil))
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func accept() { choose?() }
    override func mouseEntered(with event: NSEvent) { hover?() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 3), xRadius: 11, yRadius: 11)
        let tint = NSColor.controlAccentColor
        NSColor.windowBackgroundColor.withAlphaComponent(0.86).setFill()
        shape.fill()
        if selected || isHighlighted {
            tint.withAlphaComponent(isHighlighted ? 0.23 : 0.10).setFill()
            shape.fill()
            tint.withAlphaComponent(0.7).setStroke()
            shape.lineWidth = 1.5
            shape.stroke()
        }
        choice.icon?.draw(in: CGRect(x: 13, y: 13, width: 38, height: 38), from: .zero, operation: .sourceOver,
                          fraction: 1, respectFlipped: true, hints: nil)
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingMiddle
        let width = max(1, bounds.width - 92)
        let y: CGFloat = isFlipped ? 13 : 32
        (choice.title as NSString).draw(in: CGRect(x: 60, y: y, width: width, height: 19),
            withAttributes: [.font: NSFont.systemFont(ofSize: 14, weight: .medium),
                             .foregroundColor: NSColor.labelColor, .paragraphStyle: p])
        (choice.app as NSString).draw(in: CGRect(x: 60, y: isFlipped ? 34 : 13, width: width, height: 17),
            withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor,
                             .paragraphStyle: p])
        ("›" as NSString).draw(at: CGPoint(x: bounds.width - 23, y: 20),
            withAttributes: [.font: NSFont.systemFont(ofSize: 18), .foregroundColor: NSColor.secondaryLabelColor])
    }
}

private final class ChoiceList: NSView {
    override var isFlipped: Bool { true }
}

final class SplitPicker: SplitOverlay {
    override var canBecomeKey: Bool { true }
    private let surface = NSView()
    private let scroll = NSScrollView()
    private let list = ChoiceList()
    private let heading = NSTextField(labelWithString: "")
    private let cancel = NSButton()
    private var rows: [SplitChoiceButton] = []
    private var current = 0
    var choose: ((UUID) -> Void)?
    var dismissed: (() -> Void)?

    init() {
        super.init(title: "选择分屏搭档")
        level = .init(rawValue: NSWindow.Level.floating.rawValue + 1)
        contentView = Glass.wrap(surface, radius: 16)
        heading.font = .systemFont(ofSize: 16, weight: .semibold)
        heading.alignment = .center
        surface.addSubview(heading)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = list
        surface.addSubview(scroll)
        cancel.isBordered = false
        cancel.target = self
        cancel.action = #selector(skip)
        cancel.contentTintColor = .secondaryLabelColor
        surface.addSubview(cancel)
    }

    func present(_ choices: [SplitChoice], first side: SplitSide, at rect: CGRect) {
        let frame = rect.insetBy(dx: 9, dy: 8)
        setFrame(frame, display: false)
        surface.frame = CGRect(origin: .zero, size: frame.size)
        let width = max(1, min(402, frame.width - 24))
        let x = floor((frame.width - width) / 2)
        let count = max(1, Int((frame.height - 104) / 64))
        let height = CGFloat(min(choices.count, count)) * 64
        let y = floor((frame.height - height) / 2)
        heading.stringValue = "选择" + side.opposite.name + "侧窗口"
        heading.frame = CGRect(x: x, y: y + height + 12, width: width, height: 24)
        cancel.title = "仅保留" + side.name + "半屏   esc"
        cancel.frame = CGRect(x: x, y: y - 39, width: width, height: 32)
        scroll.frame = CGRect(x: x, y: y, width: width, height: height)
        list.subviews.forEach { $0.removeFromSuperview() }
        list.frame = CGRect(x: 0, y: 0, width: scroll.contentSize.width, height: CGFloat(choices.count) * 64)
        rows = choices.enumerated().map { index, choice in
            let row = SplitChoiceButton(choice, frame: CGRect(x: 0, y: CGFloat(index) * 64,
                                                            width: list.bounds.width - 4, height: 64))
            row.choose = { [weak self] in self?.choose?(choice.id) }
            row.hover = { [weak self] in self?.select(index) }
            list.addSubview(row)
            return row
        }
        list.scroll(.zero)
        select(0)
        makeKeyAndOrderFront(nil)
    }

    private func select(_ index: Int) {
        guard rows.indices.contains(index) else { return }
        if rows.indices.contains(current) { rows[current].selected = false }
        current = index
        rows[index].selected = true
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, !rows.isEmpty {
            switch event.keyCode {
            case 53: dismiss(); return
            case 36, 76: rows[current].choose?(); return
            case 123...126:
                let increment = (event.keyCode == 125 || event.keyCode == 124) ? 1 : -1
                select((current + increment + rows.count) % rows.count)
                rows[current].scrollToVisible(rows[current].bounds)
                return
            default: break
            }
        }
        if event.type == .leftMouseDown, let view = contentView?.hitTest(event.locationInWindow),
           !view.isDescendant(of: scroll), view !== scroll, view !== cancel {
            dismiss()
            return
        }
        super.sendEvent(event)
    }

    @objc private func skip() { dismiss() }
    override func cancelOperation(_ sender: Any?) { dismiss() }
    override func resignKey() {
        super.resignKey()
        DispatchQueue.main.async { [weak self] in if self?.isKeyWindow == false { self?.dismiss() } }
    }

    func dismiss() {
        guard isVisible else { return }
        orderOut(nil)
        dismissed?()
    }
}

/// Draw the symbol and title as a single centered run. A borderless
/// NSButton otherwise puts the image flush against the capsule's edge.
private final class JoinControl: NSButton {
    var hovered = false { didSet { needsDisplay = true } }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func viewDidHide() { hovered = false }

    override func draw(_ dirtyRect: NSRect) {
        let radius = bounds.height / 2
        let path = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        let blue = NSColor(srgbRed: 0.07, green: 0.36, blue: 0.81, alpha: 1)
        let fill = isHighlighted || Glass.accessible ? blue.shadow(withLevel: 0.21) :
            (hovered ? blue.highlight(withLevel: 0.09) : blue)
        (fill ?? blue).setFill()
        path.fill()
        let rim = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        NSColor.white.withAlphaComponent(hovered ? 0.48 : 0.24).setStroke()
        rim.stroke()

        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                                                         .foregroundColor: NSColor.white]
        let label = title as NSString
        let size = label.size(withAttributes: attributes)
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
            .applying(.init(paletteColors: [.white]))
        let icon = image?.withSymbolConfiguration(config)
        let leading = icon.map { $0.size.width + 6 } ?? 0
        let x = floor(bounds.midX - (leading + size.width) / 2)
        let y = bounds.midY + (isHighlighted ? 1 : 0)
        if let icon {
            let origin = CGPoint(x: x, y: floor(y - icon.size.height / 2))
            icon.draw(in: CGRect(origin: origin, size: icon.size), from: .zero,
                      operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        label.draw(at: CGPoint(x: x + leading, y: floor(y - size.height / 2)), withAttributes: attributes)
    }
}

final class SplitJoinButton: SplitOverlay {
    var join: (() -> Void)?
    private let button = JoinControl()
    init() {
        super.init(title: "分屏窗口成组")
        button.image = NSImage(systemSymbolName: "square.on.square", accessibilityDescription: nil)
        button.isBordered = false
        button.target = self
        button.action = #selector(accept)
        button.setAccessibilityIdentifier("split-join")
        button.addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                              owner: button))
        contentView = button
        hasShadow = true
    }
    @objc private func accept() { join?() }

    static func label(count: Int, extending: Bool) -> String {
        extending ? "加入分屏窗口组" : "将 \(count) 扇分屏窗口成组"
    }

    func present(on display: Display, bar: CGRect, count: Int, extending: Bool) {
        let label = Self.label(count: count, extending: extending)
        button.title = extending ? "加入组" : "成组"
        button.toolTip = label + "，保留当前布局"
        button.setAccessibilityLabel(label)
        let slot = display.bar(width: bar.width)
        let width: CGFloat = extending ? 96 : 82
        let fits = slot.maxX + width + 18 <= display.visible.maxX
        button.hovered = false
        show(CGRect(x: fits ? slot.maxX + 10 : floor(slot.midX - width / 2),
                    y: fits ? floor(slot.midY - 17) : slot.maxY + 8, width: width, height: 34))
    }

    override func orderOut(_ sender: Any?) {
        button.hovered = false
        super.orderOut(sender)
    }
}

/// The affected area has a continuous backing. Rounded tiles composite against
/// that backing, including when a divider moves across the original windows.
final class SplitResizePreview: SplitOverlay {
    private let area: CGRect
    private let seam: SplitSeam
    private let surface = FlippedView()
    private var tiles = [Int: NSView]()
    private let grip = NSView()

    init(grid: SplitGrid, seam: SplitSeam, members: [Int: SplitChoice], focused: UUID?, on display: Display) {
        self.seam = seam
        area = members.keys.reduce(CGRect.null) { $0.union(grid.frames[$1]) }
        super.init(title: "调整分屏")
        ignoresMouseEvents = true
        backgroundColor = NSColor(srgbRed: 0.105, green: 0.11, blue: 0.125, alpha: 1)
        isOpaque = true
        level = .init(rawValue: NSWindow.Level.floating.rawValue + 2)
        setFrame(display.flipped(area), display: false)
        surface.frame = CGRect(origin: .zero, size: area.size)
        surface.appearance = NSAppearance(named: .darkAqua)
        surface.wantsLayer = true
        surface.layer?.backgroundColor = backgroundColor.cgColor
        contentView = surface
        for (cell, member) in members {
            let tile = Self.tile(for: member, active: member.id == focused)
            surface.addSubview(tile)
            tiles[cell] = tile
        }
        Glass.clip(grip, radius: seam == .center ? 9 : 3)
        grip.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        grip.layer?.borderColor = NSColor.white.withAlphaComponent(0.85).cgColor
        grip.layer?.borderWidth = 1
        surface.addSubview(grip)
    }

    private static func tile(for member: SplitChoice, active: Bool) -> NSView {
        let tile = NSVisualEffectView()
        tile.material = .hudWindow
        tile.blendingMode = .withinWindow
        tile.state = .active
        Glass.clip(tile, radius: 10)
        tile.layer?.cornerCurve = .continuous
        tile.layer?.backgroundColor = NSColor.white.withAlphaComponent(active ? 0.20 : 0.14).cgColor
        tile.layer?.borderWidth = 1
        tile.layer?.borderColor = NSColor.white.withAlphaComponent(active ? 0.65 : 0.32).cgColor
        let name = member.app
        let title = member.title.isEmpty ? name : member.title
        tile.setAccessibilityElement(true)
        tile.setAccessibilityRole(.group)
        tile.setAccessibilityLabel(title)
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 4
        if let icon = member.icon {
            let image = NSImageView(image: icon)
            image.imageScaling = .scaleProportionallyUpOrDown
            let width = image.widthAnchor.constraint(equalToConstant: 32)
            width.priority = .defaultHigh
            width.isActive = true
            image.heightAnchor.constraint(equalToConstant: 32).isActive = true
            stack.addArrangedSubview(image)
        }
        for (text, primary) in [(title, true), (name, false)] where !text.isEmpty && (primary || text != title) {
            let label = NSTextField(labelWithString: text)
            label.font = .systemFont(ofSize: primary ? 14 : 12, weight: primary ? .semibold : .regular)
            label.textColor = .white.withAlphaComponent(primary ? 1 : 0.75)
            label.alignment = .center
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            stack.addArrangedSubview(label)
        }
        tile.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: tile.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: tile.widthAnchor, multiplier: 0.92)
        ])
        return tile
    }

    func present(_ grid: SplitGrid, at point: CGPoint) {
        for (cell, tile) in tiles {
            let rect = grid.frames[cell].offsetBy(dx: -area.minX, dy: -area.minY)
            let inset = min(2, (rect.width - 1) / 2, (rect.height - 1) / 2)
            let frame = rect.insetBy(dx: inset, dy: inset)
            if tile.frame != frame { tile.frame = frame }
        }
        if let hit = grid.handles(occupied: Set(tiles.keys))[seam] {
            let center = seam == .center
            let w: CGFloat = center ? 18 : (seam.vertical ? 6 : 36)
            let h: CGFloat = center ? 18 : (seam.vertical ? 36 : 6)
            let x = center || seam.vertical ? hit.midX : min(hit.maxX - w/2, max(hit.minX + w/2, point.x))
            let y = center || !seam.vertical ? hit.midY : min(hit.maxY - h/2, max(hit.minY + h/2, point.y))
            grip.frame = CGRect(x: x - area.minX - w/2, y: y - area.minY - h/2, width: w, height: h)
        }
        if !isVisible { orderFrontRegardless() }
    }
}

final class SplitHandle: NSView {
    let seam: SplitSeam
    var primaryTop: CGFloat = 0
    var gripCenter: CGFloat? { didSet { if oldValue != gripCenter { needsDisplay = true } } }
    var preview: ((CGPoint?) -> Void)?
    var adjust: ((CGPoint?) -> Void)?
    var hover: (() -> Void)?
    var contextMenu: (() -> NSMenu?)?
    var active = false { didSet { needsDisplay = true } }
    private var offset: CGPoint?
    private var escapeTimer: Timer?
    var dragging: Bool { offset != nil }
    private var tracking: NSTrackingArea?

    init(_ seam: SplitSeam) {
        self.seam = seam
        super.init(frame: .zero)
        let axis = seam == .center ? "宽度和高度" : (seam.vertical ? "宽度" : "高度")
        toolTip = "拖动预览\(axis)，松手应用，Esc 取消，双击等分"
        setAccessibilityLabel("分屏分隔线，调整" + axis)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    func checkRelease() {
        // Let a queued mouse-up commit its exact position. A later press
        // must never be cancelled by this drag's fallback.
        let timer = escapeTimer
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self, self.dragging, self.escapeTimer === timer, NSEvent.pressedMouseButtons & 1 == 0 else { return }
            self.cancelDrag()
        }
    }
    private func stopTracking() {
        offset = nil
        escapeTimer?.invalidate()
        escapeTimer = nil
    }
    func cancelDrag() {
        guard offset != nil || active else { return }
        let dragged = escapeTimer != nil
        stopTracking()
        if dragged { preview?(nil) }
        active = false
    }
    override func viewDidHide() {
        super.viewDidHide()
        cancelDrag()
    }
    override func resetCursorRects() {
        let cursor: NSCursor = seam == .center ? .crosshair : (seam.vertical ? .resizeLeftRight : .resizeUpDown)
        addCursorRect(bounds, cursor: cursor)
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let next = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                  owner: self)
        addTrackingArea(next)
        tracking = next
    }
    override func mouseEntered(with event: NSEvent) { active = true; if !dragging { hover?() } }
    override func mouseExited(with event: NSEvent) { if !dragging { active = false } }
    override func mouseDown(with event: NSEvent) {
        cancelDrag()
        if event.clickCount >= 2 { adjust?(nil); return }
        if event.modifierFlags.contains(.control) { rightMouseDown(with: event); return }
        offset = CGPoint(x: seam == .row ? 0 : event.locationInWindow.x - bounds.midX,
                         y: seam.vertical ? 0 : event.locationInWindow.y - bounds.midY)
        active = true
    }

    // Use the freshest sample during motion and the exact release event on
    // mouse-up. The real handle stays fixed until the resize is accepted.
    private func dragPoint(_ event: NSEvent, offset: CGPoint) -> CGPoint {
        let live = event.type == .leftMouseDragged && NSEvent.pressedMouseButtons & 1 != 0
        let pt = live ? NSEvent.mouseLocation : (window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation)
        return CGPoint(x: pt.x - offset.x, y: primaryTop - pt.y + offset.y)
    }
    override func mouseDragged(with event: NSEvent) {
        guard let offset else { return }
        if escapeTimer == nil {
            escapeTimer = TaskbarView.watchEscape { [weak self] in self?.cancelDrag() }
        }
        preview?(dragPoint(event, offset: offset))
    }
    override func mouseUp(with event: NSEvent) {
        guard let offset else { return }
        let point = dragPoint(event, offset: offset)
        let dragged = escapeTimer != nil
        stopTracking()
        active = bounds.contains(event.locationInWindow)
        if dragged { adjust?(point) }
    }
    override func cancelOperation(_ sender: Any?) { cancelDrag() }
    override func rightMouseDown(with event: NSEvent) {
        if let menu = contextMenu?() { NSMenu.popUpContextMenu(menu, with: event, for: self) }
    }
    override func draw(_ dirtyRect: NSRect) {
        let accent = NSColor.controlAccentColor
        let grip: NSBezierPath
        let mark: NSBezierPath
        if seam == .center {
            grip = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5))
            mark = NSBezierPath()
            for x in [-3, 3] {
                for y in [-3, 3] {
                    mark.appendOval(in: CGRect(x: bounds.midX + CGFloat(x) - 1.5,
                                               y: bounds.midY + CGFloat(y) - 1.5, width: 3, height: 3))
                }
            }
        } else {
            let vertical = seam.vertical
            let center = gripCenter ?? (vertical ? bounds.midY : bounds.midX)
            func strip(_ length: CGFloat, _ width: CGFloat, _ radius: CGFloat) -> NSBezierPath {
                let box = vertical
                    ? CGRect(x: bounds.midX - width/2, y: center - length/2, width: width, height: length)
                    : CGRect(x: center - length/2, y: bounds.midY - width/2, width: length, height: width)
                return NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius)
            }
            if active {
                accent.withAlphaComponent(0.9).setFill()
                let line = vertical ? bounds.insetBy(dx: bounds.width/2 - 1.5, dy: 1)
                                    : bounds.insetBy(dx: 1, dy: bounds.height/2 - 1.5)
                NSBezierPath(roundedRect: line, xRadius: 1.5, yRadius: 1.5).fill()
            }
            grip = strip(48, 11, 5)
            mark = strip(20, 3, 1.5)
        }
        NSColor.windowBackgroundColor.setFill()
        grip.fill()
        NSColor.labelColor.withAlphaComponent(0.28).setStroke()
        grip.stroke()
        (active ? accent : NSColor.secondaryLabelColor).setFill()
        mark.fill()
    }
}

final class SplitDivider: SplitOverlay {
    let handle: SplitHandle
    private let value = SplitOverlay(title: "分屏比例")
    private let label = NSTextField(labelWithString: "")
    private var hide: DispatchWorkItem?

    init(_ seam: SplitSeam) {
        handle = SplitHandle(seam)
        super.init(title: "分屏中线")
        contentView = handle
        if seam == .center { level = .init(rawValue: NSWindow.Level.floating.rawValue + 1) }
        value.ignoresMouseEvents = true
        value.level = .init(rawValue: NSWindow.Level.floating.rawValue + 3)
        let surface = NSView(frame: CGRect(x: 0, y: 0, width: 142, height: 30))
        value.setContentSize(surface.frame.size)
        label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        label.alignment = .center
        label.frame = CGRect(x: 0, y: 7, width: surface.frame.width, height: 17)
        surface.addSubview(label)
        value.contentView = Glass.wrap(surface, radius: 15)
    }

    func position(_ hit: CGRect, on display: Display, crossing: CGRect?) {
        let rect = display.flipped(hit)
        handle.primaryTop = display.primaryTop
        if frame.size != rect.size { setFrame(rect, display: false) }
        else if frame.origin != rect.origin { setFrameOrigin(rect.origin) }
        // Put the axis grips away from the two-axis grip and from each other.
        if let crossing, handle.seam != .center {
            let cut = display.flipped(crossing)
            let vertical = handle.seam.vertical
            let length = vertical ? rect.height : rect.width
            let offset = vertical ? cut.midY - rect.minY : cut.midX - rect.minX
            handle.gripCenter = floor(offset >= length / 2 ? offset / 2 : (length + offset) / 2)
        } else { handle.gripCenter = nil }
    }

    func feedback(_ grid: SplitGrid, on display: Display, tracking: Bool = false) {
        let text = grid.feedback(for: handle.seam)
        if label.stringValue != text { label.stringValue = text }
        let area = display.flipped(grid.area)
        let pt = NSEvent.mouseLocation
        let x = min(area.maxX - 146, max(area.minX + 4, pt.x - 71))
        let y = max(area.minY + 4, pt.y + 58 > area.maxY ? pt.y - 56 : pt.y + 26)
        let origin = CGPoint(x: x, y: y)
        if value.frame.origin != origin { value.setFrameOrigin(origin) }
        if !value.isVisible { value.orderFrontRegardless() }
        hide?.cancel()
        guard !tracking else { return }
        let later = DispatchWorkItem { [weak self] in self?.value.orderOut(nil) }
        hide = later
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.65, execute: later)
    }
    func hideFeedback() {
        hide?.cancel()
        if value.isVisible { value.orderOut(nil) }
    }
    func dismiss() {
        hideFeedback()
        handle.cancelDrag()
        if isVisible { orderOut(nil) }
    }
}
