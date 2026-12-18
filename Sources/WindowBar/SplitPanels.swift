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

final class EdgePreview: SplitOverlay {
    init() {
        super.init(title: "分屏预览")
        ignoresMouseEvents = true
        let plate = NSView()
        plate.wantsLayer = true
        plate.layer?.cornerRadius = 14
        plate.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor
        plate.layer?.borderWidth = 2
        plate.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.85).cgColor
        contentView = plate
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

    func present(on display: Display, side: SplitSide) {
        let area = display.flipped(SplitLayout(area: display.workArea)[side])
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
        let width = min(402, frame.width - 24)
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

final class SplitJoinButton: SplitOverlay {
    var join: (() -> Void)?
    private let button = NSButton()
    init() {
        super.init(title: "与分屏搭档成组")
        let size = CGSize(width: 90, height: 36)
        button.frame = CGRect(origin: .zero, size: size)
        button.image = NSImage(systemSymbolName: "square.on.square", accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.title = " 成组"
        button.isBordered = false
        button.font = .systemFont(ofSize: 14, weight: .medium)
        button.contentTintColor = .controlAccentColor
        button.target = self
        button.action = #selector(accept)
        button.toolTip = "将两个分屏窗口合为一组，保留当前布局"
        button.setAccessibilityLabel("与分屏搭档成组")
        setContentSize(size)
        contentView = Glass.wrap(button, radius: 18)
        hasShadow = true
    }
    @objc private func accept() { join?() }

    func present(on display: Display, bar: CGRect) {
        let slot = display.bar(width: bar.width)
        let fits = slot.maxX + 108 <= display.visible.maxX
        show(CGRect(x: fits ? slot.maxX + 10 : floor(slot.midX - 45),
                    y: fits ? floor(slot.midY - 18) : slot.maxY + 8, width: 90, height: 36))
    }
}

final class SplitHandle: NSView {
    var adjust: ((CGFloat?) -> Void)?
    var hover: (() -> Void)?
    var menuForPair: (() -> NSMenu?)?
    var active = false { didSet { needsDisplay = true } }
    private var offset: CGFloat?
    var dragging: Bool { offset != nil }
    private var tracking: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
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
        if event.clickCount >= 2 { adjust?(nil); return }
        if event.modifierFlags.contains(.control) { rightMouseDown(with: event); return }
        offset = event.locationInWindow.x - bounds.midX
        active = true
    }
    override func mouseDragged(with event: NSEvent) {
        guard let offset else { return }
        adjust?(NSEvent.mouseLocation.x - offset)
    }
    override func mouseUp(with event: NSEvent) {
        if let offset, abs(event.locationInWindow.x - bounds.midX - offset) > 0.5 {
            adjust?(NSEvent.mouseLocation.x - offset)
        }
        offset = nil
        active = bounds.contains(event.locationInWindow)
    }
    override func rightMouseDown(with event: NSEvent) {
        if let menu = menuForPair?() { NSMenu.popUpContextMenu(menu, with: event, for: self) }
    }
    override func draw(_ dirtyRect: NSRect) {
        let accent = NSColor.controlAccentColor
        if active {
            accent.withAlphaComponent(0.9).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: bounds.width/2 - 1.5, dy: 1),
                         xRadius: 1.5, yRadius: 1.5).fill()
        }
        let shape = NSBezierPath(roundedRect: CGRect(x: 0.5, y: bounds.midY - 24, width: bounds.width - 1, height: 48),
                                 xRadius: 5, yRadius: 5)
        NSColor.windowBackgroundColor.setFill()
        shape.fill()
        NSColor.labelColor.withAlphaComponent(0.28).setStroke()
        shape.stroke()
        (active ? accent : NSColor.secondaryLabelColor).setFill()
        NSBezierPath(roundedRect: CGRect(x: bounds.midX - 1.5, y: bounds.midY - 10, width: 3, height: 20),
                     xRadius: 1.5, yRadius: 1.5).fill()
    }
}

final class SplitDivider: SplitOverlay {
    let handle = SplitHandle()
    private let value = SplitOverlay(title: "分屏比例")
    private let label = NSTextField(labelWithString: "")
    private var hide: DispatchWorkItem?

    init() {
        super.init(title: "分屏中线")
        contentView = handle
        handle.toolTip = "拖动调整两侧大小，双击等分，右键查看更多操作"
        value.ignoresMouseEvents = true
        value.setContentSize(CGSize(width: 108, height: 30))
        let surface = NSView(frame: CGRect(x: 0, y: 0, width: 108, height: 30))
        label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        label.alignment = .center
        label.frame = CGRect(x: 0, y: 7, width: 108, height: 17)
        surface.addSubview(label)
        value.contentView = Glass.wrap(surface, radius: 15)
    }
    func position(_ split: SplitLayout, on display: Display) {
        let rect = display.flipped(split.area)
        let target = CGRect(x: split.boundary - 6, y: rect.minY + 8, width: 12, height: rect.height - 16)
        if frame != target { setFrame(target, display: true) }
    }
    func present(_ split: SplitLayout, on display: Display, feedback: Bool = false) {
        position(split, on: display)
        if !isVisible { orderFrontRegardless() }
        guard feedback else { return }
        label.stringValue = "\(split.percent)%  /  \(100 - split.percent)%"
        value.show(CGRect(x: split.boundary - 54, y: frame.midY + 34, width: 108, height: 30))
        hide?.cancel()
        let later = DispatchWorkItem { [weak self] in self?.value.orderOut(nil) }
        hide = later
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.65, execute: later)
    }
    func dismiss() {
        hide?.cancel()
        value.orderOut(nil)
        orderOut(nil)
    }
}
