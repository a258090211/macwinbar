import AppKit

struct DrawerEntry {
    let url: URL
    let task: BarItem.ID?
    let title: String
    let detail: String
    let image: NSImage
    let badge: String?
}

private final class DrawerRow: NSButton, NSDraggingSource {
    var open: (() -> Void)?
    var restore: ((NSPoint?) -> Void)?
    var options: (() -> NSMenu?)?
    var contextChanged: ((Bool) -> Void)?
    private var start: NSPoint?
    private let entry: DrawerEntry
    private var hovered = false { didSet { if oldValue != hovered { needsDisplay = true } } }

    init(entry: DrawerEntry, frame: NSRect) {
        self.entry = entry
        super.init(frame: frame)
        title = ""
        isBordered = false
        focusRingType = .none
        setAccessibilityLabel(entry.title + "，" + entry.detail)
        toolTip = entry.title + "\n拖回任务栏或点击右侧箭头移出抽屉"
        target = self
        action = #selector(launch)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                      owner: self, userInfo: nil))
        let back = NSButton(image: NSImage(systemSymbolName: "arrow.down.to.line", accessibilityDescription: "移出抽屉") ?? NSImage(),
                            target: self, action: #selector(removeEntry))
        back.isBordered = false
        back.frame = NSRect(x: bounds.width - 36, y: 7, width: 30, height: 30)
        back.contentTintColor = .secondaryLabelColor
        back.toolTip = "移出抽屉"
        back.setAccessibilityLabel("移出抽屉，" + entry.title)
        addSubview(back)
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func launch() { open?() }
    @objc private func removeEntry() { restore?(nil) }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func rightMouseDown(with event: NSEvent) {
        if let menu = options?() {
            contextChanged?(true)
            NSMenu.popUpContextMenu(menu, with: event, for: self)
            contextChanged?(false)
        }
    }
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { rightMouseDown(with: event); return }
        start = event.locationInWindow
        isHighlighted = true
    }
    override func mouseUp(with event: NSEvent) {
        defer { start = nil; isHighlighted = false }
        if start != nil && bounds.contains(convert(event.locationInWindow, from: nil)) { launch() }
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start, hypot(event.locationInWindow.x-start.x, event.locationInWindow.y-start.y) >= 5 else { return }
        self.start = nil
        isHighlighted = false
        let data = NSPasteboardItem()
        data.setString("move", forType: .init("local.windowbar.drawer"))
        let item = NSDraggingItem(pasteboardWriter: data)
        let mouse = convert(event.locationInWindow, from: nil)
        item.setDraggingFrame(NSRect(x: mouse.x-16, y: mouse.y-16, width: 32, height: 32), contents: entry.image)
        let session = beginDraggingSession(with: [item], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if operation.contains(.move) { restore?(screenPoint) }
    }

    override func draw(_ dirtyRect: NSRect) {
        if isHighlighted || hovered {
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.12 : 0.07).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        }
        entry.image.draw(in: NSRect(x: 7, y: 6, width: 32, height: 32), from: .zero,
                         operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let width = max(1, bounds.width - 94)
        let primary: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .medium),
                                                     .foregroundColor: NSColor.labelColor, .paragraphStyle: style]
        var detail = primary
        detail[.foregroundColor] = NSColor.secondaryLabelColor
        detail[.font] = NSFont.systemFont(ofSize: 11)
        (entry.title as NSString).draw(in: NSRect(x: 47, y: isFlipped ? 5 : 22, width: width, height: 17), withAttributes: primary)
        (entry.detail as NSString).draw(in: NSRect(x: 47, y: isFlipped ? 23 : 6, width: width, height: 15), withAttributes: detail)
        if let badge = entry.badge {
            let attrs: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor.white,
                    .font: NSFont.systemFont(ofSize: 9, weight: .bold)]
            let label = badge as NSString
            let size = label.size(withAttributes: attrs)
            let rect = NSRect(x: 26, y: isFlipped ? 3 : 27, width: max(14, ceil(size.width)+6), height: 14)
            NSColor.systemRed.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7).fill()
            label.draw(at: NSPoint(x: rect.midX - size.width/2, y: rect.midY - size.height/2), withAttributes: attrs)
        }
    }
}

/// A non-activating panel keeps the current document in front while browsing.
final class Drawer: NSPanel {
    private weak var host: TaskbarPanel?
    private let surface = GlassSurface(radius: Glass.launchpadRadius)
    private let scroll = NSScrollView()
    private let list = FlippedView()
    private let caption = NSTextField(labelWithString: "应用抽屉")
    private let add = NSButton()
    private var contextOpen = false
    var choose: (() -> Void)?
    var open: ((DrawerEntry) -> Void)?
    var options: ((DrawerEntry) -> NSMenu?)?
    var putBack: ((DrawerEntry, NSPoint?) -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 312, height: 200),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        animationBehavior = .none
        level = .init(rawValue: NSWindow.Level.floating.rawValue + 1)
        collectionBehavior = [.transient, .ignoresCycle, .moveToActiveSpace]
        hidesOnDeactivate = false
        title = "应用抽屉"
        surface.frame = NSRect(origin: .zero, size: frame.size)
        contentView = Glass.wrap(surface, radius: Glass.launchpadRadius)
        caption.font = .systemFont(ofSize: 14, weight: .semibold)
        surface.addSubview(caption)
        add.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "添加应用")
        add.toolTip = "添加应用"
        add.isBordered = false
        add.target = self
        add.action = #selector(insertEntry)
        surface.addSubview(add)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = list
        surface.addSubview(scroll)
    }
    @objc private func insertEntry() { dismiss(); choose?() }

    func toggle(from panel: TaskbarPanel, at anchor: NSView, entries: [DrawerEntry]) {
        if isVisible { let same = host === panel; dismiss(); if same { return } }
        let screen = panel.display.visible
        let width = min(312, screen.width - 24)
        let height = min(max(140, CGFloat(entries.count) * 46 + 54), min(450, screen.height - 90))
        let x = panel.convertToScreen(anchor.convert(anchor.bounds, to: nil)).midX - width/2
        let rect = NSRect(x: floor(max(screen.minX+8, min(screen.maxX-width-8, x))),
                          y: panel.frame.maxY + 10, width: width, height: height)
        host = panel
        panel.setLauncher(self, visible: true)
        setFrame(rect, display: false)
        surface.frame = NSRect(origin: .zero, size: rect.size)
        caption.frame = NSRect(x: 16, y: height-33, width: width-70, height: 20)
        add.frame = NSRect(x: width-42, y: height-38, width: 30, height: 30)
        scroll.frame = NSRect(x: 7, y: 8, width: width-14, height: max(1, height-52))
        list.subviews.forEach { $0.removeFromSuperview() }
        list.frame = NSRect(x: 0, y: 0, width: scroll.contentSize.width, height: max(scroll.bounds.height, CGFloat(entries.count)*46))
        if entries.isEmpty {
            let hint = NSTextField(wrappingLabelWithString: "把窗口图标拖到抽屉上\n或点击右上角的 ＋ 添加应用")
            hint.textColor = .secondaryLabelColor
            hint.alignment = .center
            hint.frame = list.bounds.insetBy(dx: 10, dy: 19)
            list.addSubview(hint)
        }
        for (i, entry) in entries.enumerated() {
            let row = DrawerRow(entry: entry, frame: NSRect(x: 0, y: CGFloat(i) * 46, width: list.bounds.width-4, height: 44))
            row.options = { [weak self] in self?.options?(entry) }
            row.contextChanged = { [weak self] open in
                guard let self else { return }
                self.contextOpen = open
                if !open && self.isVisible { self.makeKey() }
            }
            row.open = { [weak self] in self?.dismiss(); self?.open?(entry) }
            row.restore = { [weak self] point in self?.dismiss(); self?.putBack?(entry, point) }
            list.addSubview(row)
        }
        list.scroll(.zero)
        makeKeyAndOrderFront(nil)
    }

    func dismiss() {
        host?.setLauncher(self, visible: false)
        host = nil
        if isVisible { orderOut(nil) }
    }
    override func cancelOperation(_ sender: Any?) { dismiss() }
    override func resignKey() {
        super.resignKey()
        guard !contextOpen else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isKeyWindow, !self.contextOpen else { return }
                self.dismiss()
            }
        }
    }
}
