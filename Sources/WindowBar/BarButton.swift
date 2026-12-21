import AppKit

struct StatusGlyph: Equatable {
    enum Network: Equatable {
        case wifi(Int)   // 1...3 bars
        case hotspot
        case wired
        case wifiOff
        case offline
        case noInternet
    }
    var hasBattery = false
    var batteryLevel: Double = 1
    var charging = false
    var pluggedIn = false
    var lowPower = false
    var network: Network = .offline
    var volume: Double = 0.5
    var muted = false
    var canControlVolume = true
    var micMuted = false
    var keepAwake = false
}

struct MonitorBarGlyph: Equatable {
    struct Cell: Equatable {
        enum Tone: Equatable { case normal, warn, critical, accent }
        let top: String
        let bottom: String
        var topTone: Tone = .normal
        var bottomTone: Tone = .normal
        var isDualMetric: Bool = false
        var minWidth: CGFloat = 28
    }

    var cells: [Cell] = []
    var manualFan: Bool = false

    func preferredWidth(compact: Bool) -> CGFloat {
        guard !cells.isEmpty else { return compact ? 28 : 32 }
        let scale: CGFloat = compact ? 0.90 : 1.0
        let spacing: CGFloat = compact ? 5 : 7
        let hPad: CGFloat = compact ? 5 : 7
        let sum = cells.reduce(CGFloat(0)) { $0 + ceil($1.minWidth * scale) }
        return ceil(hPad * 2 + sum + spacing * CGFloat(max(0, cells.count - 1)))
    }
}

struct ClockGlyph: Equatable {
    var day: Int = 1
    var timeText: String = ""
    var dateText: String = ""
    var holidayBadge: String? = nil
    var isOffDay: Bool = false

    var preferredWidth: CGFloat {
        let timeFont = NSFont.monospacedDigitSystemFont(ofSize: 12.2, weight: .semibold)
        let dateFont = NSFont.systemFont(ofSize: 9.4, weight: .medium)
        let timeW = ceil((timeText as NSString).size(withAttributes: [.font: timeFont]).width)
        let dateW = ceil((dateText as NSString).size(withAttributes: [.font: dateFont]).width)
        let badgeW: CGFloat = holidayBadge != nil ? 16 : 0
        let textW = max(timeW, dateW + badgeW)
        // 6pt left pad + 20pt calendar icon + 6pt gap + textW + 6pt right pad
        return ceil(max(94, 38 + textW))
    }
}

struct BarItem: Equatable {
    enum ID: Hashable {
        case launcher, permission, pin(URL), task(UUID), app(pid_t), overflow, drawer, settings, monitorStatus, netStatus, audioStatus, powerStatus, clock

        var draggable: Bool {
            switch self { case .pin, .task: return true; default: return false }
        }
    }
    let id: ID
    var title = ""
    var icon: NSImage? = nil
    var help = ""
    var active = false
    var minimized = false
    var members: [NSImage] = []
    var partiallyMinimized = false
    var canJoinGroup = true
    var windowKeys: String? = nil
    var caption: WindowCaption = .original
    var badge: String? = nil
    var statusGlyph: StatusGlyph? = nil
    var monitorGlyph: MonitorBarGlyph? = nil
    var clockGlyph: ClockGlyph? = nil
    var applications: [URL] = []
    private(set) var anchor: URL?

    // Keep the same physical button when a launch shortcut acquires a live
    // window. Clicks, hover grouping and AX still use the window's identity.
    var buttonID: ID { anchor.map(ID.pin) ?? id }

    /// Bind each visible pin to one local window in stable order. A standalone
    /// window takes precedence over a workspace, even when the group has focus.
    static func combined(pins: [BarItem], tasks: [BarItem]) -> [BarItem] {
        guard !pins.isEmpty else { return tasks }
        var firstWindow = [String: Int]()
        var firstGroup = [String: Int]()
        for (index, task) in tasks.enumerated() {
            for url in task.applications {
                let path = url.standardizedFileURL.path
                if task.isFolder {
                    if firstGroup[path] == nil { firstGroup[path] = index }
                } else if firstWindow[path] == nil { firstWindow[path] = index }
            }
        }
        var used = Set<Int>()
        var seen = Set<String>()
        var items: [BarItem] = []
        for var pin in pins {
            guard case let .pin(url) = pin.id else { continue }
            let path = url.standardizedFileURL.path
            guard seen.insert(path).inserted else { continue }
            if let index = firstWindow[path] ?? firstGroup[path] {
                // One group can contain several pinned applications.
                guard used.insert(index).inserted else { continue }
                var live = tasks[index]
                live.anchor = url
                live.badge = live.badge ?? pin.badge
                items.append(live)
            } else {
                pin.caption = .icon
                items.append(pin)
            }
        }
        for (i, task) in tasks.enumerated() where !used.contains(i) { items.append(task) }
        return items
    }

    func canGroup(with other: BarItem) -> Bool {
        if case .task = id, case .task = other.id { return canJoinGroup && other.canJoinGroup }
        return false
    }

    /// Dragging between two fixed positions changes the saved pin order.
    /// A dwell always operates on the underlying windows instead.
    func reorderIDs(with other: BarItem) -> (ID, ID)? {
        if case .pin = buttonID, case .pin = other.buttonID { return (buttonID, other.buttonID) }
        guard canGroup(with: other) else { return nil }
        if let pinned = anchor ?? other.anchor {
            let pinnedPath = pinned.standardizedFileURL.path
            guard !isFolder, !other.isFolder,
                  applications.first?.standardizedFileURL.path == pinnedPath,
                  other.applications.first?.standardizedFileURL.path == pinnedPath
            else { return nil }
        }
        return (id, other.id)
    }

    var label: String {
        let basic = help.isEmpty ? title : help
        return badge.map { basic + " · " + $0 } ?? basic
    }
    var toolTip: String {
        if case .task = id, !isFolder { return title }
        return label
    }

    var isFolder: Bool { members.count > 1 }
    var iconOnly: Bool {
        switch caption {
        case .icon, .initial: return true
        default: return isFolder
        }
    }

    var captionText: String {
        if case let .label(text, _) = caption { return text }
        return title
    }

    static let captionFont: NSFont = {
        let font = NSFont.systemFont(ofSize: 12, weight: .medium)
        guard let rounded = font.fontDescriptor.withDesign(.rounded) else { return font }
        return NSFont(descriptor: rounded, size: 12) ?? font
    }()

    // 4pt margin, 10pt padding, 22pt icon, 6pt gap, text and mirrored padding.
    static let captionStart: CGFloat = 42
    static let captionInset: CGFloat = 14
    var preferredWidth: CGFloat {
        if isFolder { return 48 }
        if iconOnly { return 40 }
        let base = Self.captionStart + Self.captionInset
        if case .label(_, fixed: true) = caption { return base + 140 }
        let width = (captionText as NSString).size(withAttributes: [.font: Self.captionFont]).width
        return base + min(140, ceil(width))
    }

    var images: [NSImage] { isFolder ? members : [icon].compactMap { $0 } }

    func trayWidth(compact: Bool) -> CGFloat {
        switch id {
        case .monitorStatus:
            return monitorGlyph?.preferredWidth(compact: compact) ?? (compact ? 28 : 32)
        case .clock:
            return clockGlyph?.preferredWidth ?? 54
        default:
            return compact ? 28 : 32
        }
    }
}

final class BarButton: NSButton {
    var item: BarItem {
        didSet {
            guard item != oldValue else { return }
            if oldValue.windowKeys != item.windowKeys { setAccessibilityIdentifier(item.windowKeys) }
            if oldValue.toolTip != item.toolTip || oldValue.isFolder != item.isFolder { toolTip = item.isFolder ? nil : item.toolTip }
            if oldValue.isFolder != item.isFolder {
                updateGroupAction()
                updateTrackingAreas()
            }
            if oldValue.label != item.label {
                setAccessibilityLabel(item.label)
            }
            needsDisplay = true
        }
    }
    var compact = false { didSet { if compact != oldValue { needsDisplay = true } } }
    var preview: [NSImage] = [] { didSet { if oldValue != preview { needsDisplay = true } } }
    var hovering = false { didSet { if oldValue != hovering { needsDisplay = true } } }
    private var tracking: NSTrackingArea?
    private var start: CGPoint?
    private var ungroupPressed: BarItem.ID?
    private var ungroupHovered = false {
        didSet {
            guard oldValue != ungroupHovered else { return }
            toolTip = ungroupHovered ? "拆分窗口组" : (item.isFolder ? nil : item.toolTip)
            needsDisplay = true
        }
    }
    private var bar: TaskbarView? { superview as? TaskbarView }
    private var radius: CGFloat { compact ? 4 : 5 }
    private var ungroupRect: CGRect {
        let size: CGFloat = compact ? 16 : 20
        return CGRect(x: bounds.width - size, y: isFlipped ? 0 : bounds.height - size, width: size, height: size)
    }

    init(_ item: BarItem) {
        self.item = item
        super.init(frame: .zero)
        isBordered = false
        title = ""
        focusRingType = .none
        refusesFirstResponder = true
        setAccessibilityLabel(item.label)
        setAccessibilityIdentifier(item.windowKeys)
        toolTip = item.isFolder ? nil : item.toolTip
        target = self
        action = #selector(clicked)
        updateGroupAction()
    }

    private func updateGroupAction() {
        ungroupHovered = false
        setAccessibilityCustomActions(item.isFolder ? [
            NSAccessibilityCustomAction(name: "拆分窗口组") { [weak self] in
                guard let self, self.item.isFolder, let ungroup = self.bar?.ungroup else { return false }
                ungroup(self)
                return true
            }
        ] : [])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        var options: NSTrackingArea.Options = [.activeAlways, .inVisibleRect, .mouseEnteredAndExited]
        if item.isFolder { options.insert(.mouseMoved) }
        let area = NSTrackingArea(rect: .zero, options: options, owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
        if let window { hovering = bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) {
        hovering = true
        mouseMoved(with: event)
        if item.isFolder, bar?.isDragging == false { bar?.hoverGroup?(self, true) }
    }
    override func mouseMoved(with event: NSEvent) {
        ungroupHovered = item.isFolder && bar?.isDragging == false &&
            ungroupRect.contains(convert(event.locationInWindow, from: nil))
    }
    override func mouseExited(with event: NSEvent) {
        hovering = false
        ungroupHovered = false
        if item.isFolder { bar?.hoverGroup?(self, false) }
    }
    override func rightMouseDown(with event: NSEvent) { bar?.invoke?(item.id, self, true) }
    override func scrollWheel(with event: NSEvent) {
        if item.id == .audioStatus {
            bar?.scrollStatus?(event)
            return
        }
        super.scrollWheel(with: event)
    }
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { rightMouseDown(with: event); return }
        guard item.buttonID.draggable else { super.mouseDown(with: event); return }
        _ = bar?.consumeCancelledDrag()
        bar?.pressBegan?(self)
        start = event.locationInWindow
        let corner = item.isFolder && hovering && ungroupRect.contains(convert(event.locationInWindow, from: nil))
        ungroupPressed = corner ? item.id : nil
        isHighlighted = !corner
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start, let bar else { return }
        let point = event.locationInWindow
        if !bar.isDragging && hypot(point.x - start.x, point.y - start.y) < 5 { return }
        ungroupPressed = nil
        bar.drag(self, to: bar.convert(point, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        guard start != nil, let bar else { return }
        start = nil
        isHighlighted = false
        needsDisplay = true
        if bar.isDragging {
            bar.finishDrag(self, at: bar.convert(event.locationInWindow, from: nil))
            return
        }
        if bar.consumeCancelledDrag() { return }
        let point = convert(event.locationInWindow, from: nil)
        if let pressed = ungroupPressed {
            ungroupPressed = nil
            if pressed == item.id, ungroupRect.contains(point), item.isFolder { bar.ungroup?(self) }
        } else if bounds.contains(point) { clicked() }
    }

    @objc private func clicked() { bar?.invoke?(item.id, self, false) }

    private func fill(_ rect: NSRect, _ radius: CGFloat, _ color: NSColor) {
        color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    }

    private static let leftParagraph: NSMutableParagraphStyle = {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.alignment = .left
        return paragraph
    }()

    private static let centerParagraph: NSMutableParagraphStyle = {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.alignment = .center
        return paragraph
    }()

    private static var baseSymbols: [String: NSImage] = [:]

    private func symbol(_ name: String, _ rect: NSRect, _ color: NSColor, _ size: CGFloat) {
        let base = Self.baseSymbols[name] ?? NSImage(systemSymbolName: name, accessibilityDescription: nil)
        if let base, Self.baseSymbols[name] == nil { Self.baseSymbols[name] = base }
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: .semibold)
            .applying(.init(paletteColors: [color]))
        guard let image = base?.withSymbolConfiguration(config) else { return }
        let r = NSRect(x: (rect.midX - image.size.width / 2).rounded(),
                       y: (rect.midY - image.size.height / 2).rounded(), width: image.size.width, height: image.size.height)
        image.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    private func text(_ title: String, _ rect: NSRect, _ font: NSFont, _ color: NSColor, centered: Bool = false) {
        let paragraph = centered ? Self.centerParagraph : Self.leftParagraph
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
        let label = title as NSString
        let height = ceil(label.size(withAttributes: attrs).height)
        label.draw(in: NSRect(x: rect.minX, y: floor(rect.midY - height / 2), width: max(1, rect.width), height: height),
                   withAttributes: attrs)
    }

    private func drawGrid(in rect: CGRect) {
        let base = rect.insetBy(dx: 1, dy: 1)
        let shape = NSBezierPath(roundedRect: base, xRadius: radius, yRadius: radius)
        NSGradient(starting: NSColor(white: 0.45, alpha: 1), ending: NSColor(white: 0.17, alpha: 1))?
            .draw(in: shape, angle: isFlipped ? 80 : -80)
        let palette: [NSColor] = [.systemPink, .systemOrange, .systemYellow, .systemGreen,
                                   .systemMint, .systemCyan, .systemBlue, .systemIndigo, .systemPurple]
        let cell = base.width * 0.25
        for i in 0..<9 {
            let x = base.midX + CGFloat(i % 3 - 1) * cell
            let y = base.midY + CGFloat(i / 3 - 1) * cell
            let size = cell * 0.73
            fill(CGRect(x: x - size / 2, y: y - size / 2, width: size, height: size), 1, palette[i])
        }
    }

    private func drawAppIcon(in rect: CGRect) {
        guard let icon = item.icon else { return }
        let scale = window?.backingScaleFactor ?? 1
        let required = Int(ceil(rect.width * scale))
        // Avoid upscaling a small, pre-framed icon. Pick the smallest suitable
        // logical size and prefer the display's scale when both are available.
        let artwork = icon.representations.filter { rep in
            rep.size.width >= rect.width && rep.pixelsWide >= required &&
                (rep.size.width >= 128 || CGFloat(rep.pixelsWide) > rep.size.width)
        }.min { left, right in
            if left.size.width != right.size.width { return left.size.width < right.size.width }
            return left.pixelsWide < right.pixelsWide
        }
        let fraction: CGFloat = item.minimized && !hovering ? 0.57 : 1
        let hints: [NSImageRep.HintKey: Any] = [.interpolation: NSImageInterpolation.high.rawValue]
        if let artwork, artwork.draw(in: rect, from: CGRect(origin: .zero, size: artwork.size), operation: .sourceOver,
                                     fraction: fraction, respectFlipped: true, hints: hints) { return }
        icon.draw(in: rect, from: .zero, operation: .sourceOver, fraction: fraction, respectFlipped: true, hints: hints)
    }

    private func drawFolder(_ images: [NSImage], in rect: CGRect) {
        let background = NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4)
        NSColor.labelColor.withAlphaComponent(0.095).setFill()
        background.fill()
        NSColor.labelColor.withAlphaComponent(0.16).setStroke()
        background.lineWidth = 0.75
        background.stroke()
        let faded = item.minimized && preview.isEmpty && !hovering
        let side = floor((rect.width - 2) / 2)
        for (index, image) in images.prefix(4).enumerated() {
            let row = isFlipped ? index / 2 : 1 - index / 2
            let x = images.count == 3 && index == 2 ? rect.midX - side/2 : rect.minX + 1 + CGFloat(index % 2) * side
            let y = images.count == 2 ? rect.midY - side/2 : rect.minY + 1 + CGFloat(row) * side
            let tile = CGRect(x: x.rounded(), y: y.rounded(), width: side, height: side)
            if index == 3 && images.count > 4 {
                text("+\(images.count - 3)", tile, .systemFont(ofSize: 8, weight: .bold), .labelColor, centered: true)
            } else {
                image.draw(in: tile, from: .zero, operation: .sourceOver, fraction: faded ? 0.57 : 1,
                           respectFlipped: true, hints: nil)
            }
        }
    }

    var hasGlassTitle = false { didSet { if oldValue != hasGlassTitle { needsDisplay = true } } }
    var titleRect: CGRect {
        CGRect(x: 4, y: bounds.midY - 17, width: bounds.width - 8, height: 34)
    }

    private func drawTitlePlate(dark: Bool, hovered: Bool) {
        let rect = titleRect
        if Glass.accessible {
            fill(rect, 10, .controlBackgroundColor)
            NSColor.labelColor.setStroke()
            NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10).stroke()
        } else if hasGlassTitle {
            if hovered { fill(rect, 10, NSColor.white.withAlphaComponent(0.07)) }
        } else {
            let shade = dark ? NSColor.black : .white
            fill(rect, 10, shade.withAlphaComponent(dark ? (hovered ? 0.33 : 0.25) : (hovered ? 0.336 : 0.24)))
            let top = NSColor.white.withAlphaComponent(dark ? (hovered ? 0.34 : 0.22) : (hovered ? 0.7 : 0.55))
            let bottom = dark ? NSColor.white.withAlphaComponent(0.04) : NSColor.black.withAlphaComponent(0.1)
            let rim = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
            rim.append(NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 9.5, yRadius: 9.5))
            rim.windingRule = .evenOdd
            NSGradient(starting: top, ending: bottom)?.draw(in: rim, angle: isFlipped ? 90 : -90)
        }
    }

    private func drawWindow() {
        let merging = !preview.isEmpty
        let hovered = hovering && bar?.isDragging != true
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let ink = dark ? NSColor.white : .black
        let iconOnly = compact || item.iconOnly
        if !iconOnly { drawTitlePlate(dark: dark, hovered: hovered) }
        if isHighlighted || (hovered && iconOnly) {
            fill(iconOnly ? bounds : titleRect, iconOnly ? radius : 10,
                 ink.withAlphaComponent(isHighlighted ? 0.12 : 0.06))
        }
        if merging {
            NSColor.controlAccentColor.setStroke()
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: radius, yRadius: radius)
            path.lineWidth = 2
            path.stroke()
        }
        let size: CGFloat = compact ? 32 : (iconOnly ? 40 : 22)
        let icon = CGRect(x: iconOnly ? (bounds.width - size) / 2 : BarItem.captionInset,
                          y: bounds.midY - size / 2, width: size, height: size)
        if merging || item.isFolder {
            let side: CGFloat = compact ? 26 : 34
            let tile = CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
            drawFolder(merging ? preview : item.members, in: tile)
        } else {
            drawAppIcon(in: icon)
            if !iconOnly {
                let rect = CGRect(x: BarItem.captionStart, y: 1,
                                  width: bounds.width - BarItem.captionStart - BarItem.captionInset, height: bounds.height)
                let opacity: CGFloat = dark ? (item.minimized ? 0.60 : 0.92) : (item.minimized ? 0.62 : 0.85)
                text(item.captionText, rect, BarItem.captionFont, Glass.accessible ? .labelColor : ink.withAlphaComponent(opacity))
            } else if case let .initial(value) = item.caption, !compact {
                let width: CGFloat = value.count > 1 ? 20 : 16
                let plate = CGRect(x: bounds.maxX - width, y: isFlipped ? bounds.height - 22 : 6, width: width, height: 16)
                let plateFill: NSColor = Glass.accessible ? .controlBackgroundColor : (dark ? NSColor(white: 0.18, alpha: 0.94) : .white)
                let plateText: NSColor = Glass.accessible ? .labelColor : (dark ? .white : .black)
                fill(plate, 8, plateFill)
                if Glass.accessible || dark {
                    (Glass.accessible ? NSColor.labelColor : NSColor.white.withAlphaComponent(0.28)).setStroke()
                    NSBezierPath(roundedRect: plate.insetBy(dx: 0.5, dy: 0.5), xRadius: 7.5, yRadius: 7.5).stroke()
                }
                text(value, plate, .systemFont(ofSize: 10, weight: .medium), plateText, centered: true)
            }
        }
        if !merging && (item.active || iconOnly) {
            let w: CGFloat = item.active ? 12 : 4
            let h: CGFloat = item.active || compact ? 3 : 4
            fill(NSRect(x: floor(bounds.midX - w/2), y: isFlipped ? bounds.height - h : 0, width: w, height: h),
                 h/2, ink.withAlphaComponent(Glass.accessible ? 1 : (dark ? 0.57 : 0.50)))
        }
        if item.isFolder && item.partiallyMinimized && !merging {
            let rect = CGRect(x: 2, y: isFlipped ? bounds.height - 12 : 2, width: 11, height: 10)
            fill(rect, 4, .controlAccentColor)
            symbol("minus", rect, .white, 8)
        }
        if item.isFolder && hovered {
            let badge = ungroupRect.insetBy(dx: 0.5, dy: 0.5)
            let color = ungroupPressed != nil ? NSColor.black :
                (ungroupHovered ? .systemBlue : NSColor(white: 0.15, alpha: 0.97))
            fill(badge, 5, color)
            symbol("rectangle.split.2x1", badge, .white, compact ? 8 : 10)
        }
    }

    private func drawBadge() {
        guard let badge = item.badge, preview.isEmpty, !(item.isFolder && hovering) else { return }
        let font = NSFont.systemFont(ofSize: compact ? 9 : 10, weight: .bold)
        let height: CGFloat = compact || !item.iconOnly ? 13 : 15
        let textWidth = ceil((badge as NSString).size(withAttributes: [.font: font]).width)
        let width = max(height, textWidth + 6)
        let end = compact || item.iconOnly || item.isFolder ? bounds.maxX : min(41, bounds.maxX)
        let outer = CGRect(x: max(0, end - width), y: isFlipped ? 0 : bounds.height - height,
                           width: min(width, bounds.width), height: height)
        fill(outer, height / 2, .white.withAlphaComponent(0.8))
        let inner = outer.insetBy(dx: 0.6, dy: 0.6)
        fill(inner, inner.height / 2, NSColor(srgbRed: 0.91, green: 0.14, blue: 0.19, alpha: 1))
        text(badge, outer, font, .white, centered: true)
    }

    private func drawNetworkStatus(_ glyph: StatusGlyph, in rect: CGRect) {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let ink = NSColor.labelColor
        let size: CGFloat = compact ? 14.5 : 16.5
        switch glyph.network {
        case .wifi(let bars):
            let s: CGFloat = compact ? 0.88 : 1.0
            let up: CGFloat = isFlipped ? -1 : 1
            let clockwise = !isFlipped
            let origin = CGPoint(x: rect.midX, y: rect.midY - up * 5.2 * s)
            let active = ink.withAlphaComponent(dark ? 0.92 : 0.88)
            let dim = ink.withAlphaComponent(dark ? 0.25 : 0.18)
            for (idx, r) in [(3, 10.6 * s), (2, 6.7 * s)] {
                let path = NSBezierPath()
                path.lineWidth = 1.9 * s
                path.lineCapStyle = .round
                let a0: CGFloat = isFlipped ? 226 : 134
                let a1: CGFloat = isFlipped ? 314 : 46
                path.appendArc(withCenter: origin, radius: r, startAngle: a0, endAngle: a1, clockwise: clockwise)
                (bars >= idx ? active : dim).setStroke()
                path.stroke()
            }
            let dotR = 1.65 * s
            (bars >= 1 ? active : dim).setFill()
            NSBezierPath(ovalIn: CGRect(x: origin.x - dotR, y: origin.y - dotR, width: dotR * 2, height: dotR * 2)).fill()
        case .hotspot:
            symbol("personalhotspot", rect, .systemGreen, size)
        case .wired:
            symbol("network", rect, ink.withAlphaComponent(0.90), size)
        case .wifiOff, .offline:
            symbol("wifi.slash", rect, ink.withAlphaComponent(0.45), size)
        case .noInternet:
            symbol("wifi.exclamationmark", rect, .systemOrange, size)
        }
    }

    private func drawAudioStatus(_ glyph: StatusGlyph, in rect: CGRect) {
        let ink = NSColor.labelColor
        let size: CGFloat = compact ? 14.0 : 16.0
        let pct = Int((max(0, min(1, glyph.volume)) * 100).rounded())
        let name: String
        let color: NSColor
        if glyph.muted || !glyph.canControlVolume || pct == 0 {
            name = "speaker.slash.fill"
            color = ink.withAlphaComponent(0.48)
        } else if pct < 34 {
            name = "speaker.wave.1.fill"
            color = ink.withAlphaComponent(0.90)
        } else if pct < 67 {
            name = "speaker.wave.2.fill"
            color = ink.withAlphaComponent(0.90)
        } else {
            name = "speaker.wave.3.fill"
            color = ink.withAlphaComponent(0.90)
        }
        symbol(name, rect, color, size)
        if glyph.micMuted {
            let d: CGFloat = compact ? 4.5 : 5.0
            let dot = CGRect(x: rect.maxX - d - 3, y: isFlipped ? rect.minY + 6 : rect.maxY - d - 6, width: d, height: d)
            NSColor.systemRed.setFill()
            NSBezierPath(ovalIn: dot).fill()
        }
    }

    private func drawPowerStatus(_ glyph: StatusGlyph, in rect: CGRect) {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let ink = NSColor.labelColor
        if !glyph.hasBattery {
            symbol("switch.2", rect, ink.withAlphaComponent(0.86), compact ? 14.0 : 15.5)
        } else {
            let s: CGFloat = compact ? 0.88 : 1.0
            let bw: CGFloat = 22.0 * s
            let bh: CGFloat = 11.5 * s
            let nubW: CGFloat = 1.8 * s
            let nubH: CGFloat = 4.6 * s
            let totalW = bw + 1.1 + nubW
            let body = CGRect(x: (rect.midX - totalW / 2).rounded(), y: (rect.midY - bh / 2).rounded(), width: bw, height: bh)
            let strokeColor = ink.withAlphaComponent(Glass.accessible ? 0.92 : (dark ? 0.72 : 0.62))
            strokeColor.setStroke()
            let outline = NSBezierPath(roundedRect: body.insetBy(dx: 0.6, dy: 0.6), xRadius: 3.0 * s, yRadius: 3.0 * s)
            outline.lineWidth = 1.2
            outline.stroke()

            let nub = CGRect(x: body.maxX + 1.0, y: body.midY - nubH / 2, width: nubW, height: nubH)
            strokeColor.setFill()
            NSBezierPath(roundedRect: nub, xRadius: 0.8 * s, yRadius: 0.8 * s).fill()

            let clamped = max(0, min(1, glyph.batteryLevel))
            let inner = body.insetBy(dx: 2.2, dy: 2.2)
            let fillW = max(clamped > 0 ? 2.0 : 0, inner.width * CGFloat(clamped))
            let fillColor: NSColor
            if glyph.charging {
                fillColor = .systemGreen
            } else if clamped <= 0.15 {
                fillColor = .systemRed
            } else if glyph.lowPower {
                fillColor = .systemOrange
            } else {
                fillColor = ink.withAlphaComponent(dark ? 0.90 : 0.86)
            }
            if fillW > 0 {
                fillColor.setFill()
                NSBezierPath(roundedRect: CGRect(x: inner.minX, y: inner.minY, width: fillW, height: inner.height),
                             xRadius: 1.5 * s, yRadius: 1.5 * s).fill()
            }
            if glyph.charging {
                let boltColor: NSColor = dark ? .black : .white
                let boltRect = CGRect(x: body.midX - 5 * s, y: body.midY - 5 * s, width: 10 * s, height: 10 * s)
                symbol("bolt.fill", boltRect, boltColor, 8.2 * s)
            }
        }
        if glyph.keepAwake {
            let d: CGFloat = compact ? 4.5 : 5.0
            let dot = CGRect(x: rect.maxX - d - 2.5, y: isFlipped ? rect.minY + 6 : rect.maxY - d - 6, width: d, height: d)
            NSColor.systemOrange.setFill()
            NSBezierPath(ovalIn: dot).fill()
        }
    }

    private func monitorToneColor(_ tone: MonitorBarGlyph.Cell.Tone, secondary: Bool) -> NSColor {
        switch tone {
        case .warn: return .systemOrange
        case .critical: return .systemRed
        case .accent: return .systemCyan
        case .normal: return secondary ? .secondaryLabelColor : .labelColor
        }
    }

    private func drawMonitorStatus(_ glyph: MonitorBarGlyph, in rect: CGRect) {
        guard !glyph.cells.isEmpty, rect.width >= 46 else {
            symbol("gauge.with.dots.needle.67percent", rect, .labelColor.withAlphaComponent(0.86), compact ? 14.0 : 16.0)
            return
        }
        let scale: CGFloat = compact ? 0.90 : 1.0
        let spacing: CGFloat = compact ? 5 : 7
        let hPad: CGFloat = compact ? 5 : 7
        let labelFont = NSFont.systemFont(ofSize: compact ? 7.6 : 8.2, weight: .bold)
        let valueFont = NSFont.monospacedDigitSystemFont(ofSize: compact ? 10.4 : 11.2, weight: .semibold)
        let netFont = NSFont.monospacedDigitSystemFont(ofSize: compact ? 8.6 : 9.4, weight: .semibold)

        let colWidths = glyph.cells.map { ceil($0.minWidth * scale) }
        let contentW = colWidths.reduce(0, +) + spacing * CGFloat(max(0, colWidths.count - 1))
        var x = max(rect.minX + hPad, floor(rect.midX - contentW / 2))

        let topRectY: CGFloat = isFlipped ? rect.midY - (compact ? 11.5 : 13.0) : rect.midY + (compact ? 0.5 : 1.0)
        let botRectY: CGFloat = isFlipped ? rect.midY - (compact ? 0.5 : 1.0) : rect.midY - (compact ? 11.5 : 13.0)
        let rowH: CGFloat = compact ? 11.5 : 13.0

        for (idx, cell) in glyph.cells.enumerated() {
            let cw = colWidths[idx]
            let tFont = cell.isDualMetric ? netFont : labelFont
            let bFont = cell.isDualMetric ? netFont : valueFont
            let tColor = monitorToneColor(cell.topTone, secondary: !cell.isDualMetric)
            let bColor = monitorToneColor(cell.bottomTone, secondary: false)
            text(cell.top, CGRect(x: x, y: topRectY, width: cw, height: rowH), tFont, tColor, centered: true)
            text(cell.bottom, CGRect(x: x, y: botRectY, width: cw, height: rowH), bFont, bColor, centered: true)
            x += cw + spacing
        }
        if glyph.manualFan {
            let d: CGFloat = 4.5
            let dot = CGRect(x: rect.maxX - d - 2.5, y: isFlipped ? rect.minY + 4 : rect.maxY - d - 4, width: d, height: d)
            NSColor.systemOrange.setFill()
            NSBezierPath(ovalIn: dot).fill()
        }
    }

    private func drawClockStatus(_ glyph: ClockGlyph, in rect: CGRect) {
        guard rect.width >= 76 else {
            text(item.title, rect, .monospacedDigitSystemFont(ofSize: 12, weight: .medium), .labelColor, centered: true)
            return
        }
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let iconSize: CGFloat = 20
        let iconX = rect.minX + 6
        let iconY = floor(rect.midY - iconSize / 2)
        let iconRect = CGRect(x: iconX, y: iconY, width: iconSize, height: iconSize)

        // Calendar page card
        let cardFill: NSColor = dark ? NSColor.white.withAlphaComponent(0.13) : NSColor.white.withAlphaComponent(0.86)
        let cardStroke: NSColor = NSColor.labelColor.withAlphaComponent(dark ? 0.24 : 0.16)
        fill(iconRect, 4.5, cardFill)
        let headerColor: NSColor
        if glyph.holidayBadge == "休" {
            headerColor = .systemGreen
        } else if glyph.holidayBadge == "班" {
            headerColor = .systemRed
        } else {
            headerColor = NSColor.systemRed.withAlphaComponent(0.90)
        }
        let headerH: CGFloat = 5.6
        let headerRect = CGRect(x: iconRect.minX,
                                y: isFlipped ? iconRect.minY : iconRect.maxY - headerH,
                                width: iconRect.width,
                                height: headerH)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: iconRect, xRadius: 4.5, yRadius: 4.5).addClip()
        headerColor.setFill()
        headerRect.fill()
        NSGraphicsContext.restoreGraphicsState()

        let border = NSBezierPath(roundedRect: iconRect.insetBy(dx: 0.4, dy: 0.4), xRadius: 4.2, yRadius: 4.2)
        border.lineWidth = 0.8
        cardStroke.setStroke()
        border.stroke()

        let dayBody = CGRect(x: iconRect.minX,
                             y: isFlipped ? iconRect.minY + headerH : iconRect.minY,
                             width: iconRect.width,
                             height: iconRect.height - headerH)
        let dayFont = NSFont.monospacedDigitSystemFont(ofSize: glyph.day >= 10 ? 9.8 : 10.4, weight: .bold)
        text("\(glyph.day)", dayBody, dayFont, .labelColor, centered: true)

        // Two-line time + date (+ optional holiday pill) on the right
        let textX = iconRect.maxX + 6
        let textW = max(20, rect.maxX - textX - 5)
        let timeFont = NSFont.monospacedDigitSystemFont(ofSize: 12.2, weight: .semibold)
        let dateFont = NSFont.systemFont(ofSize: 9.4, weight: .medium)
        let topY = isFlipped ? rect.midY - 13.5 : rect.midY + 0.5
        let botY = isFlipped ? rect.midY + 0.5 : rect.midY - 12.5

        text(glyph.timeText, CGRect(x: textX, y: topY, width: textW, height: 13.5), timeFont, .labelColor, centered: false)

        let dateW = ceil((glyph.dateText as NSString).size(withAttributes: [.font: dateFont]).width)
        text(glyph.dateText, CGRect(x: textX, y: botY, width: min(textW, dateW + 2), height: 12), dateFont, .secondaryLabelColor, centered: false)

        if let badge = glyph.holidayBadge {
            let pillW: CGFloat = 13.5
            let pillH: CGFloat = 11.5
            let pillX = min(rect.maxX - pillW - 4, textX + dateW + 3)
            let pillY = botY + (12 - pillH) / 2
            let pillRect = CGRect(x: pillX, y: pillY, width: pillW, height: pillH)
            let pillColor: NSColor = badge == "休" ? .systemGreen : .systemRed
            fill(pillRect, 3.0, pillColor.withAlphaComponent(dark ? 0.28 : 0.16))
            text(badge, pillRect, .systemFont(ofSize: 7.8, weight: .bold), pillColor, centered: true)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        defer { drawBadge() }
        let accent = NSColor.controlAccentColor
        let offset: CGFloat = isHighlighted ? 0.13 : hovering ? 0.075 : 0
        switch item.id {
        case .task, .app:
            drawWindow()
        case .permission:
            fill(bounds, radius, accent.withAlphaComponent(0.14 + offset))
            let tiny = bounds.width < 80
            symbol("lock.open", tiny ? bounds : NSRect(x: 6, y: 0, width: 24, height: bounds.height), accent, 13)
            if !tiny { text(item.title, NSRect(x: 34, y: 0, width: bounds.width - 36, height: bounds.height),
                            .systemFont(ofSize: 12, weight: .medium), .labelColor) }
        default:
            if offset > 0 { fill(bounds, radius, NSColor.labelColor.withAlphaComponent(offset)) }
            switch item.id {
            case .launcher:
                drawGrid(in: bounds.insetBy(dx: 3, dy: 3))
            case .drawer:
                symbol(isHighlighted ? "tray.full.fill" : "tray.full", bounds, .labelColor, compact ? 15 : 17)
            case .settings:
                symbol("ellipsis", bounds, .labelColor.withAlphaComponent(0.74), compact ? 15 : 17)
            case .monitorStatus:
                if let glyph = item.monitorGlyph { drawMonitorStatus(glyph, in: bounds) }
                else { symbol("gauge.with.dots.needle.67percent", bounds, .labelColor.withAlphaComponent(0.86), compact ? 14.0 : 16.0) }
            case .netStatus:
                if let glyph = item.statusGlyph { drawNetworkStatus(glyph, in: bounds) }
                else { symbol("wifi", bounds, .labelColor.withAlphaComponent(0.85), compact ? 14.5 : 16.5) }
            case .audioStatus:
                if let glyph = item.statusGlyph { drawAudioStatus(glyph, in: bounds) }
                else { symbol("speaker.wave.2.fill", bounds, .labelColor.withAlphaComponent(0.85), compact ? 14.0 : 16.0) }
            case .powerStatus:
                if let glyph = item.statusGlyph { drawPowerStatus(glyph, in: bounds) }
                else { symbol("battery.100percent", bounds, .labelColor.withAlphaComponent(0.85), compact ? 14.0 : 16.0) }
            case .pin:
                drawAppIcon(in: bounds)
            case .overflow:
                text(item.title, bounds, .systemFont(ofSize: 13, weight: .medium), .labelColor, centered: true)
            case .clock:
                if let glyph = item.clockGlyph { drawClockStatus(glyph, in: bounds) }
                else { text(item.title, bounds, .monospacedDigitSystemFont(ofSize: 12, weight: .medium), .labelColor, centered: true) }
            default: break
            }
        }
    }
}
