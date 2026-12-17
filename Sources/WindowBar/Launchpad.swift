import AppKit

private final class LaunchSurface: NSView {
    override func draw(_ dirtyRect: NSRect) { Glass.drawSurface(in: bounds, radius: Glass.launchpadRadius) }
}

private final class AppTile: NSButton {
    var launch: (() -> Void)?
    var context: ((NSView) -> Void)?
    var selected = false { didSet { needsDisplay = true } }
    var running = false
    private var hovered = false { didSet { needsDisplay = true } }

    init() {
        super.init(frame: .zero)
        isBordered = false
        refusesFirstResponder = true
        target = self
        action = #selector(pressed)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                      owner: self, userInfo: nil))
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func pressed() { launch?() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func rightMouseDown(with event: NSEvent) { context?(self) }

    override func draw(_ dirtyRect: NSRect) {
        if selected || hovered || isHighlighted {
            (selected ? NSColor.controlAccentColor : .labelColor).withAlphaComponent(isHighlighted ? 0.2 : selected ? 0.16 : 0.08).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5).fill()
        }
        let box = CGRect(x: floor(bounds.midX - 28), y: isFlipped ? 3 : bounds.height - 59, width: 56, height: 56)
        image?.draw(in: box, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.alignment = .center
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
                                                    .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph]
        let label = CGRect(x: 2, y: isFlipped ? 60 : bounds.height - 76, width: bounds.width - 4, height: 16)
        (title as NSString).draw(in: label, withAttributes: attrs)
        if running {
            NSColor.controlAccentColor.setFill()
            NSBezierPath(ovalIn: CGRect(x: bounds.midX - 2, y: isFlipped ? 77 : bounds.height - 81, width: 4, height: 4)).fill()
        }
    }
}

final class Launchpad: NSPanel, NSSearchFieldDelegate {
    private let launcher: Launcher
    private let field = NSSearchField()
    private let surface = LaunchSurface()
    private let empty = NSTextField(labelWithString: "没有找到应用")
    private let previousPage = NSButton()
    private let nextPage = NSButton()
    private var tiles: [AppTile] = []
    private var dots: [NSButton] = []
    private var all: [Launcher.Entry] = []
    private var results: [Launcher.Entry] = []
    private var columns = 6
    private var rows = 4
    private var page = 0
    private var selected: Int?
    private var pageSize: Int { columns * rows }
    private var pages: Int { max(1, (results.count + pageSize - 1) / pageSize) }
    private var lastScroll: TimeInterval = 0
    private var contextOpen = false
    private weak var host: TaskbarPanel?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(launcher: Launcher) {
        self.launcher = launcher
        super.init(contentRect: CGRect(x: 0, y: 0, width: 552, height: 444),
                   styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        title = "启动台"
        level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        animationBehavior = .none
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.transient, .ignoresCycle, .moveToActiveSpace]
        surface.frame = CGRect(origin: .zero, size: frame.size)
        contentView = Glass.wrap(surface, radius: Glass.launchpadRadius)
        field.placeholderString = "搜索应用"
        field.sendsSearchStringImmediately = true
        field.delegate = self
        field.focusRingType = .none
        field.bezelStyle = .squareBezel
        surface.addSubview(field)
        empty.textColor = .secondaryLabelColor
        empty.alignment = .center
        surface.addSubview(empty)
        for (i, button) in [previousPage, nextPage].enumerated() {
            button.target = self
            button.action = #selector(turn(_:))
            button.isBordered = false
            button.refusesFirstResponder = true
            button.image = NSImage(systemSymbolName: i == 0 ? "chevron.left" : "chevron.right",
                                   accessibilityDescription: i == 0 ? "上一页" : "下一页")
            button.setAccessibilityLabel(i == 0 ? "上一页" : "下一页")
            surface.addSubview(button)
        }
    }

    func toggle(from panel: TaskbarPanel, button: NSView, entries: [Launcher.Entry]) {
        if isVisible { dismiss(); return }
        let area = panel.display.visible
        host = panel
        panel.showingLauncher = true
        columns = max(2, min(6, Int((area.width - 60) / 86)))
        rows = max(1, min(4, Int((area.maxY - panel.frame.maxY - 130) / 86)))
        let width = CGFloat(columns) * 86 + 36
        let height = CGFloat(rows) * 86 + 100
        let anchor = panel.convertToScreen(button.convert(button.bounds, to: nil))
        let x = min(max(area.minX + 12, floor(anchor.midX - width / 2)), area.maxX - width - 12)
        let rect = CGRect(x: x, y: panel.frame.maxY + 10, width: width, height: height)
        setFrame(rect, display: false)
        surface.frame = CGRect(origin: .zero, size: rect.size)
        let fieldWidth = min(width - 36, 266)
        field.frame = CGRect(x: floor((width - fieldWidth) / 2), y: height - 47, width: fieldWidth, height: 28)
        empty.frame = CGRect(x: 0, y: height/2 - 12, width: width, height: 24)
        previousPage.frame = CGRect(x: 18, y: 9, width: 32, height: 28)
        nextPage.frame = CGRect(x: width - 50, y: 9, width: 32, height: 28)
        all = entries
        field.stringValue = ""
        filter()
        makeKeyAndOrderFront(nil)
        makeFirstResponder(field)
    }

    func dismiss() {
        host?.showingLauncher = false
        host = nil
        if isVisible { orderOut(nil) }
    }

    override func resignKey() {
        super.resignKey()
        if !contextOpen && isVisible {
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.isKeyWindow, !self.contextOpen else { return }
                self.dismiss()
            }
        }
    }

    func controlTextDidChange(_ obj: Notification) { filter() }
    private func filter() {
        let query = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        results = all.filter { $0.matches(query) }
        selected = query.isEmpty || results.isEmpty ? nil : 0
        page = 0
        drawPage()
    }

    private func launch(_ entry: Launcher.Entry) {
        dismiss()
        launcher.open(entry.url)
    }

    private func pinMenu(_ entry: Launcher.Entry, at view: NSView) {
        let menu = NSMenu()
        let pinned = launcher.isPinned(entry.url)
        menu.command(pinned ? "取消固定应用" : "固定应用到任务栏", symbol: pinned ? "pin.slash" : "pin") {
            [weak self] in self?.launcher.toggle(entry.url)
        }
        contextOpen = true
        menu.above(view)
        contextOpen = false
        if isVisible { makeKey() }
    }

    private func drawPage() {
        while tiles.count < pageSize {
            let tile = AppTile()
            surface.addSubview(tile)
            tiles.append(tile)
        }
        for (index, tile) in tiles.enumerated() {
            let i = page * pageSize + index
            tile.isHidden = index >= pageSize || i >= results.count
            guard !tile.isHidden else { continue }
            let entry = results[i]
            tile.title = entry.name
            tile.image = launcher.icon(entry.url)
            tile.toolTip = entry.name
            tile.running = entry.running
            tile.selected = i == selected
            tile.setAccessibilityLabel(entry.name)
            tile.frame = CGRect(x: 18 + CGFloat(index % columns) * 86,
                                y: surface.bounds.height - 60 - CGFloat(index / columns + 1) * 86,
                                width: 86, height: 86)
            tile.launch = { [weak self] in self?.launch(entry) }
            tile.context = { [weak self] in self?.pinMenu(entry, at: $0) }
        }
        empty.isHidden = !results.isEmpty
        previousPage.isHidden = pages < 2
        nextPage.isHidden = pages < 2
        previousPage.isEnabled = page > 0
        nextPage.isEnabled = page + 1 < pages
        dots.forEach { $0.removeFromSuperview() }
        dots.removeAll()
        if pages > 1 {
            let span = min(pages, max(3, Int((surface.bounds.width - 112) / 17)))
            let first = max(0, min(page - span / 2, pages - span))
            for index in first..<(first + span) {
                let dot = NSButton(frame: CGRect(x: surface.bounds.midX + CGFloat(index-first)*17 - CGFloat(span)*8.5,
                                                  y: 12, width: 17, height: 22))
                dot.isBordered = false
                dot.refusesFirstResponder = true
                dot.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: index == page ? 7 : 5, weight: .regular))
                dot.contentTintColor = index == page ? .labelColor : .tertiaryLabelColor
                dot.setAccessibilityLabel("第 \(index + 1) 页")
                dot.tag = index
                dot.target = self
                dot.action = #selector(turn(_:))
                surface.addSubview(dot)
                dots.append(dot)
            }
        }
    }

    @objc private func turn(_ button: NSButton) {
        go(to: button === previousPage ? page-1 : button === nextPage ? page+1 : button.tag)
    }

    private func go(to number: Int) {
        guard number >= 0, number < pages, number != page else { return }
        page = number
        selected = nil
        drawPage()
    }

    override func scrollWheel(with event: NSEvent) {
        let distance = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
        guard event.momentumPhase.isEmpty, abs(distance) >= 0.5, event.timestamp - lastScroll > 0.32 else { return }
        lastScroll = event.timestamp
        go(to: page + (distance < 0 ? 1 : -1))
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53 { dismiss(); return }
        super.sendEvent(event)
    }

    override func cancelOperation(_ sender: Any?) { dismiss() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        if command == #selector(NSResponder.cancelOperation(_:)) { dismiss(); return true }
        guard !results.isEmpty else { return false }
        let start = page * pageSize
        let delta: Int
        switch command {
        case #selector(NSResponder.insertNewline(_:)):
            launch(results[selected ?? start]); return true
        case #selector(NSResponder.moveDown(_:)): delta = columns
        case #selector(NSResponder.moveUp(_:)): delta = -columns
        case #selector(NSResponder.moveLeft(_:)) where field.stringValue.isEmpty: delta = -1
        case #selector(NSResponder.moveRight(_:)) where field.stringValue.isEmpty: delta = 1
        default: return false
        }
        let next = selected.map { min(results.count - 1, max(0, $0 + delta)) } ?? start
        selected = next
        page = next / pageSize
        drawPage()
        return true
    }
}
