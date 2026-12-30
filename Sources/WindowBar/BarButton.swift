import AppKit

struct BarItem: Equatable {
    enum ID: Hashable {
        case launcher, permission, pin(URL), task(UUID), app(pid_t), overflow, drawer, trash, showDesktop, settings, clock
        case nowPlaying, nowPlayingPrev, nowPlayingPlayPause, nowPlayingNext
        case systemMonitor, controlCenter, inputSource, weather, vpn, battery, agentQuota, workerDashboard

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
    var fullScreen = false
    var members: [NSImage] = []
    var partiallyMinimized = false
    var canJoinGroup = true
    var windowKeys: String? = nil
    var caption: WindowCaption = .original
    var badge: String? = nil
    var badgeAttention = false
    var aiActivity: AIActivityInfo? = nil
    var applications: [URL] = []
    var traySubtitle: String? = nil
    var traySymbol: String? = nil
    var trayAccentText: String? = nil
    var trayAccentPositive: Bool = true
    var trayMetricCells: [TrayMetricCell] = []
    var trayStackedMetrics: Bool = true
    var trayGraphicalMetrics: Bool = true
    var trayAgentQuotaCells: [TrayAgentQuotaCell] = []
    var trayWorkerSnapshot: TrayWorkerSnapshot? = nil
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
                live.badgeAttention = live.badgeAttention || pin.badgeAttention
                if let pinAI = pin.aiActivity {
                    if let liveAI = live.aiActivity {
                        if pinAI.state > liveAI.state { live.aiActivity = pinAI }
                    } else {
                        live.aiActivity = pinAI
                    }
                }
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
        var basic = help.isEmpty ? title : help
        if let badge { basic += " · " + badge }
        if let ai = aiActivity, ai.state != .idle {
            let line = ai.hoverStatusLine
            if !line.isEmpty && !basic.contains(line) { basic += " · " + line }
        }
        return basic
    }
    var toolTip: String {
        if case .task = id, !isFolder {
            if let ai = aiActivity, ai.state != .idle, !ai.hoverStatusLine.isEmpty {
                return "\(title)\n\(ai.hoverStatusLine)"
            }
            return title
        }
        return label
    }

    var isFolder: Bool { members.count > 1 }
    var isPinnedDirectory: Bool {
        if case .pin(let url) = id { return !Launcher.isApplication(url) }
        return false
    }
    var iconOnly: Bool {
        if isPinnedDirectory { return false }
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

    // 3pt margin, 7pt padding, 20pt icon, 6pt gap, text and mirrored padding.
    static let captionStart: CGFloat = 36
    static let captionInset: CGFloat = 10
    var preferredWidth: CGFloat {
        if isFolder { return 38 }
        if isPinnedDirectory {
            let font = NSFont.systemFont(ofSize: 11, weight: .medium)
            let tw = ceil((title as NSString).size(withAttributes: [.font: font]).width)
            return min(124, max(56, 36 + tw))
        }
        if iconOnly { return 34 }
        let base = Self.captionStart + Self.captionInset
        if case .label(_, fixed: true) = caption { return base + 140 }
        let width = (captionText as NSString).size(withAttributes: [.font: Self.captionFont]).width
        return base + min(140, ceil(width))
    }

    var images: [NSImage] { isFolder ? members : [icon].compactMap { $0 } }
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
            if oldValue.aiActivity != item.aiActivity || oldValue.badge != item.badge || oldValue.isFolder != item.isFolder || oldValue.iconOnly != item.iconOnly {
                updateAIPulseLayer()
            }
            if item.id == .nowPlaying && (oldValue.traySubtitle != item.traySubtitle || oldValue.active != item.active) {
                syncLyricMarquee()
            }
            needsDisplay = true
        }
    }
    var compact = false { didSet { if compact != oldValue { updateAIPulseLayer(); syncLyricMarquee(); needsDisplay = true } } }
    var preview: [NSImage] = [] { didSet { if oldValue != preview { updateAIPulseLayer(); needsDisplay = true } } }
    var hovering = false { didSet { if oldValue != hovering { updateAIPulseLayer(); needsDisplay = true } } }
    private var aiPulseHalo: CALayer?
    private var aiPulseCore: CALayer?
    private var marqueeTimer: Timer?
    private var marqueeText: String = ""
    private var marqueeOverflow: CGFloat = 0
    private var marqueeOffset: CGFloat = 0
    private var marqueeStartTime: CFTimeInterval = 0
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
        wantsLayer = true
        updateGroupAction()
        updateAIPulseLayer()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutAIPulseLayer()
        if item.id == .nowPlaying { syncLyricMarquee() }
    }

    override func layout() {
        super.layout()
        layoutAIPulseLayer()
        if item.id == .nowPlaying { syncLyricMarquee() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            stopLyricMarquee()
        } else if item.id == .nowPlaying {
            syncLyricMarquee()
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            stopLyricMarquee()
        }
    }

    deinit {
        marqueeTimer?.invalidate()
    }

    private func stopLyricMarquee() {
        marqueeTimer?.invalidate()
        marqueeTimer = nil
        marqueeOffset = 0
    }

    private func syncLyricMarquee() {
        guard item.id == .nowPlaying,
              item.active,
              window != nil,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let sub = item.traySubtitle, !sub.isEmpty,
              bounds.width > 44 else {
            marqueeText = ""
            marqueeOverflow = 0
            marqueeStartTime = 0
            stopLyricMarquee()
            return
        }

        let artSize: CGFloat = compact ? 20 : 24
        let textX = 6 + artSize + 7
        let textW = max(1, bounds.width - textX - 6)
        let subFont = NSFont.systemFont(ofSize: compact ? 8.5 : 9.5, weight: .medium)
        let fullW = ceil((sub as NSString).size(withAttributes: [.font: subFont]).width)
        let overflow = fullW - textW

        guard overflow > 1 else {
            marqueeText = ""
            marqueeOverflow = 0
            marqueeStartTime = 0
            stopLyricMarquee()
            return
        }

        if marqueeText != sub || marqueeTimer == nil {
            marqueeText = sub
            marqueeOffset = 0
            marqueeStartTime = CACurrentMediaTime()
        }
        marqueeOverflow = overflow + 6

        if marqueeTimer == nil {
            let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
                self?.tickLyricMarquee()
            }
            RunLoop.main.add(timer, forMode: .common)
            marqueeTimer = timer
        }
    }

    private func tickLyricMarquee() {
        guard item.id == .nowPlaying, item.active, window != nil, marqueeOverflow > 0 else {
            stopLyricMarquee()
            return
        }
        let speed: Double = 42.0
        let leadPause: Double = 0.35
        let endPause: Double = 0.80
        let travel = Double(marqueeOverflow) / speed
        let cycle = leadPause + travel + endPause
        let elapsed = (CACurrentMediaTime() - marqueeStartTime).truncatingRemainder(dividingBy: cycle)
        let nextOffset: CGFloat
        if elapsed <= leadPause {
            nextOffset = 0
        } else if elapsed <= leadPause + travel {
            nextOffset = CGFloat((elapsed - leadPause) * speed)
        } else {
            nextOffset = marqueeOverflow
        }
        if abs(nextOffset - marqueeOffset) >= 0.25 {
            marqueeOffset = nextOffset
            needsDisplay = true
        }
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
        if case .task = item.id, bar?.isDragging == false { bar?.hoverGroup?(self, true) }
    }
    override func mouseMoved(with event: NSEvent) {
        ungroupHovered = item.isFolder && bar?.isDragging == false &&
            ungroupRect.contains(convert(event.locationInWindow, from: nil))
    }
    override func mouseExited(with event: NSEvent) {
        hovering = false
        ungroupHovered = false
        if case .task = item.id { bar?.hoverGroup?(self, false) }
    }
    override func rightMouseDown(with event: NSEvent) { bar?.invoke?(item.id, self, true) }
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
        let side = min(rect.width, rect.height)
        guard side > 0 else { return }
        let square = CGRect(x: floor(rect.midX - side / 2), y: floor(rect.midY - side / 2), width: side, height: side)
        let scale = window?.backingScaleFactor ?? 1
        let required = Int(ceil(side * scale))
        // Avoid upscaling a small, pre-framed icon. Pick the smallest suitable
        // logical size and prefer the display's scale when both are available.
        let artwork = icon.representations.filter { rep in
            rep.size.width >= side && rep.pixelsWide >= required &&
                (rep.size.width >= 128 || CGFloat(rep.pixelsWide) > rep.size.width)
        }.min { left, right in
            if left.size.width != right.size.width { return left.size.width < right.size.width }
            return left.pixelsWide < right.pixelsWide
        }
        let fraction: CGFloat = item.minimized && !hovering ? 0.57 : 1
        let hints: [NSImageRep.HintKey: Any] = [.interpolation: NSImageInterpolation.high.rawValue]
        if let artwork, artwork.draw(in: square, from: CGRect(origin: .zero, size: artwork.size), operation: .sourceOver,
                                     fraction: fraction, respectFlipped: true, hints: hints) { return }
        icon.draw(in: square, from: .zero, operation: .sourceOver, fraction: fraction, respectFlipped: true, hints: hints)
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
        let h: CGFloat = min(28, max(22, bounds.height - 6))
        return CGRect(x: 3, y: floor(bounds.midY - h / 2), width: bounds.width - 6, height: h)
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
            PanelPalette.nsInk.withAlphaComponent(0.75).setStroke()
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: radius, yRadius: radius)
            path.lineWidth = 2
            path.stroke()
        }
        let size: CGFloat = iconOnly ? 26 : 20
        let iconY: CGFloat = iconOnly
            ? (isFlipped ? floor(bounds.midY - size / 2 - 1) : floor(bounds.midY - size / 2 + 1))
            : floor(bounds.midY - size / 2)
        let icon = CGRect(x: iconOnly ? floor((bounds.width - size) / 2) : BarItem.captionInset,
                          y: iconY, width: size, height: size)
        if merging || item.isFolder {
            let side: CGFloat = 26
            let tileY: CGFloat = isFlipped ? floor(bounds.midY - side / 2 - 1) : floor(bounds.midY - side / 2 + 1)
            let tile = CGRect(x: floor(bounds.midX - side / 2), y: tileY, width: side, height: side)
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
        if item.fullScreen && !item.isFolder && !merging {
            let badgeSize: CGFloat = compact ? 11 : (iconOnly ? 13 : 11)
            let bx: CGFloat = iconOnly ? max(1, icon.minX) : max(2, icon.minX - 2)
            let by: CGFloat = isFlipped
                ? min(bounds.height - badgeSize - 1, icon.maxY - badgeSize + 1)
                : max(1, icon.minY - 1)
            let outer = CGRect(x: bx, y: by, width: badgeSize, height: badgeSize)
            fill(outer, badgeSize / 2, NSColor.white.withAlphaComponent(0.92))
            let inner = outer.insetBy(dx: 0.8, dy: 0.8)
            fill(inner, inner.height / 2, NSColor(srgbRed: 0.16, green: 0.78, blue: 0.25, alpha: 1))
            symbol("arrow.up.left.and.arrow.down.right", inner, .white, badgeSize * 0.56)
        }
        if item.isFolder && item.partiallyMinimized && !merging {
            let rect = CGRect(x: 2, y: isFlipped ? bounds.height - 12 : 2, width: 11, height: 10)
            fill(rect, 4, PanelPalette.nsInk)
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
        if item.badgeAttention {
            let glow = outer.insetBy(dx: -2, dy: -2)
            fill(glow, glow.height / 2, NSColor.systemRed.withAlphaComponent(0.32))
        }
        fill(outer, height / 2, .white.withAlphaComponent(0.85))
        let inner = outer.insetBy(dx: 0.6, dy: 0.6)
        fill(inner, inner.height / 2, NSColor(srgbRed: 0.91, green: 0.14, blue: 0.19, alpha: 1))
        text(badge, outer, font, .white, centered: true)
    }

    private func aiIndicatorCenter() -> CGPoint {
        let iconOnly = compact || item.iconOnly || item.isFolder
        let hasUnreadBadge = item.badge != nil
        let yTop: CGFloat = isFlipped ? 6.5 : bounds.height - 6.5
        if hasUnreadBadge {
            let xLeft: CGFloat = iconOnly ? 6.5 : max(6.5, BarItem.captionInset + 1)
            return CGPoint(x: xLeft, y: yTop)
        }
        let end = iconOnly ? bounds.maxX : min(41, bounds.maxX)
        return CGPoint(x: max(6.5, end - 6.5), y: yTop)
    }

    private func updateAIPulseLayer() {
        let shouldPulse = item.aiActivity?.state == .working && preview.isEmpty && !(item.isFolder && hovering)
        guard shouldPulse else {
            aiPulseHalo?.removeAllAnimations()
            aiPulseHalo?.removeFromSuperlayer()
            aiPulseCore?.removeFromSuperlayer()
            aiPulseHalo = nil
            aiPulseCore = nil
            return
        }
        if aiPulseHalo == nil {
            wantsLayer = true
            let halo = CALayer()
            halo.backgroundColor = AIActivityState.working.tintColor.withAlphaComponent(0.42).cgColor
            let core = CALayer()
            core.backgroundColor = AIActivityState.working.tintColor.cgColor
            core.borderColor = NSColor.white.withAlphaComponent(0.92).cgColor
            core.borderWidth = 1.2
            layer?.addSublayer(halo)
            layer?.addSublayer(core)
            aiPulseHalo = halo
            aiPulseCore = core

            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 0.85
            scale.toValue = 1.85
            let opacity = CABasicAnimation(keyPath: "opacity")
            opacity.fromValue = 0.85
            opacity.toValue = 0.0
            let group = CAAnimationGroup()
            group.animations = [scale, opacity]
            group.duration = 1.65
            group.repeatCount = .infinity
            group.timingFunction = CAMediaTimingFunction(name: .easeOut)
            group.isRemovedOnCompletion = false
            halo.add(group, forKey: "aiPulse")
        }
        layoutAIPulseLayer()
    }

    private func layoutAIPulseLayer() {
        guard let halo = aiPulseHalo, let core = aiPulseCore, bounds.width > 0, bounds.height > 0 else { return }
        let center = aiIndicatorCenter()
        let coreSize: CGFloat = compact ? 7.5 : 8.5
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        halo.bounds = CGRect(x: 0, y: 0, width: coreSize, height: coreSize)
        halo.position = center
        halo.cornerRadius = coreSize / 2
        core.bounds = CGRect(x: 0, y: 0, width: coreSize, height: coreSize)
        core.position = center
        core.cornerRadius = coreSize / 2
        CATransaction.commit()
    }

    private func drawAIActivity() {
        guard let ai = item.aiActivity, ai.state != .idle, preview.isEmpty, !(item.isFolder && hovering) else { return }
        if ai.state == .working {
            layoutAIPulseLayer()
            return
        }
        let center = aiIndicatorCenter()
        let size: CGFloat = compact || !item.iconOnly ? 13 : 15
        let outer = CGRect(
            x: max(0, min(bounds.width - size, center.x - size / 2)),
            y: max(0, min(bounds.height - size, center.y - size / 2)),
            width: size,
            height: size
        )
        let color = ai.state.tintColor
        let glow = outer.insetBy(dx: -2, dy: -2)
        fill(glow, glow.height / 2, color.withAlphaComponent(ai.state == .needsInput ? 0.34 : 0.24))
        fill(outer, size / 2, .white.withAlphaComponent(0.90))
        let inner = outer.insetBy(dx: 0.7, dy: 0.7)
        fill(inner, inner.height / 2, color)
        let glyph = ai.state == .needsInput ? "!" : "✓"
        let font = NSFont.systemFont(ofSize: compact ? 8.5 : 9.5, weight: .bold)
        text(glyph, outer, font, .white, centered: true)
    }

    override func draw(_ dirtyRect: NSRect) {
        defer {
            drawBadge()
            drawAIActivity()
        }
        let accent = PanelPalette.nsInk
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
                drawGrid(in: bounds.insetBy(dx: 4, dy: 4))
            case .drawer:
                symbol(isHighlighted ? "tray.full.fill" : "tray.full", bounds, .labelColor, 15)
            case .trash:
                if item.icon != nil {
                    drawAppIcon(in: bounds.insetBy(dx: 2, dy: 2))
                } else {
                    symbol("trash", bounds, .labelColor, 15)
                }
                if isHighlighted {
                    accent.setStroke()
                    let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: radius, yRadius: radius)
                    ring.lineWidth = 1.75
                    ring.stroke()
                }
            case .showDesktop:
                let p = ThemeManager.shared.palette
                if item.active {
                    p.nsAccent.withAlphaComponent(0.28).setFill()
                    bounds.fill()
                } else if isHighlighted {
                    p.nsAccent.withAlphaComponent(0.22).setFill()
                    bounds.fill()
                } else if hovering {
                    p.nsSurfaceHover.setFill()
                    bounds.fill()
                }
                let lineColor = item.active ? p.nsAccent.withAlphaComponent(0.85) : p.nsBorder
                lineColor.setFill()
                NSRect(x: 0, y: 6, width: 1, height: max(1, bounds.height - 12)).fill()
            case .settings:
                symbol("ellipsis", bounds, .labelColor.withAlphaComponent(0.74), compact ? 15 : 17)
            case .pin:
                if item.isPinnedDirectory {
                    drawPinnedDirectoryCapsule()
                } else {
                    drawAppIcon(in: bounds.insetBy(dx: 2, dy: 2))
                }
            case .overflow:
                text(item.title, bounds, .systemFont(ofSize: 13, weight: .medium), .labelColor, centered: true)
            case .clock:
                drawClockCapsule()
            case .nowPlaying:
                drawNowPlayingCapsule()
            case .nowPlayingPrev:
                drawNowPlayingControlCapsule(symbolName: "backward.fill", emphasized: false)
            case .nowPlayingPlayPause:
                drawNowPlayingControlCapsule(symbolName: item.active ? "pause.fill" : "play.fill", emphasized: true)
            case .nowPlayingNext:
                drawNowPlayingControlCapsule(symbolName: "forward.fill", emphasized: false)
            case .systemMonitor:
                drawSystemMonitorCapsule()
            case .controlCenter:
                drawControlCenterCapsule()
            case .inputSource:
                drawInputSourceCapsule()
            case .weather:
                drawWeatherCapsule()
            case .vpn:
                drawVPNCapsule()
            case .battery:
                drawBatteryCapsule()
            case .agentQuota:
                drawAgentQuotaCapsule()
            case .workerDashboard:
                drawWorkerDashboardCapsule()
            default: break
            }
        }
    }

    private func drawPinnedDirectoryCapsule() {
        let p = ThemeManager.shared.palette
        let folderTint = p.nsCyan

        if bounds.width < 48 {
            let pill = bounds.insetBy(dx: 1, dy: 1)
            let bgColor = hovering ? p.nsSurfaceHover : p.nsElevated
            fill(pill, 7, bgColor)
            let iconRect = NSRect(x: bounds.minX, y: isFlipped ? 2 : bounds.height - 16, width: bounds.width, height: 14)
            symbol("folder.fill", iconRect, folderTint, 11.5)
            let nameRect = NSRect(x: 2, y: isFlipped ? 16 : 2, width: max(1, bounds.width - 4), height: 13)
            text(item.title, nameRect, .systemFont(ofSize: 8.5, weight: .medium), .labelColor, centered: true)
            return
        }

        let pillH = min(28, max(24, bounds.height - 4))
        let pill = NSRect(x: 2, y: floor((bounds.height - pillH) / 2), width: bounds.width - 4, height: pillH)
        let bgColor = isHighlighted ? p.nsSurfaceHover : (hovering ? p.nsSurfaceHover : p.nsElevated)
        fill(pill, 8, bgColor)
        let strokeColor = hovering ? p.nsAccent.withAlphaComponent(0.45) : p.nsBorder
        strokeColor.setStroke()
        let border = NSBezierPath(roundedRect: pill.insetBy(dx: 0.5, dy: 0.5), xRadius: 7.5, yRadius: 7.5)
        border.lineWidth = 0.85
        border.stroke()

        let iconRect = NSRect(x: pill.minX + 6, y: pill.minY, width: 15, height: pill.height)
        symbol("folder.fill", iconRect, folderTint, 12.5)

        let titleRect = NSRect(x: pill.minX + 24, y: pill.minY, width: max(1, pill.width - 30), height: pill.height)
        text(item.title, titleRect, .systemFont(ofSize: 11, weight: .medium), .labelColor)
    }

    private func drawClockCapsule() {
        let textRect = bounds.insetBy(dx: 5, dy: 0)
        if let sub = item.traySubtitle, !sub.isEmpty, !compact {
            let timeFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
            let subFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .medium)
            let topH: CGFloat = 14
            let botH: CGFloat = 13
            let lineGap: CGFloat = 1
            let totalH = topH + lineGap + botH
            let topY: CGFloat = isFlipped ? floor((bounds.height - totalH) / 2) : floor((bounds.height - totalH) / 2) + botH + lineGap
            let botY: CGFloat = isFlipped ? topY + topH + lineGap : floor((bounds.height - totalH) / 2)
            text(item.title, NSRect(x: textRect.minX, y: topY, width: textRect.width, height: topH),
                 timeFont, .labelColor, centered: true)
            let subColor: NSColor = item.trayAccentPositive ? .secondaryLabelColor : .systemOrange
            text(sub, NSRect(x: textRect.minX, y: botY, width: textRect.width, height: botH),
                 subFont, subColor, centered: true)
        } else {
            text(item.title, textRect, .monospacedDigitSystemFont(ofSize: 12, weight: .medium), .labelColor, centered: true)
        }
    }

    private func drawWeatherCapsule() {
        let sym = item.traySymbol ?? "cloud.sun"
        let tint: NSColor = item.active ? PanelPalette.nsInk : .labelColor.withAlphaComponent(0.84)
        if compact || bounds.width <= 34 {
            symbol(sym, bounds, tint, 13.5)
            return
        }
        let iconRect = NSRect(x: 5, y: 0, width: 17, height: bounds.height)
        symbol(sym, iconRect, tint, 13)
        let tempRect = NSRect(x: 23, y: 0, width: max(1, bounds.width - 27), height: bounds.height)
        text(item.title, tempRect, .monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold), .labelColor)
    }

    private func drawNowPlayingCapsule() {
        let iconName = item.traySymbol ?? (item.active ? "waveform" : "music.note")
        let iconColor: NSColor = item.active ? PanelPalette.nsInk : .labelColor.withAlphaComponent(0.72)
        if bounds.width <= 44 {
            symbol(iconName, bounds, iconColor, compact ? 13.5 : 15)
            return
        }

        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let artSize: CGFloat = compact ? 20 : 24
        let artX: CGFloat = 6
        let artY = floor((bounds.height - artSize) / 2)
        let artRect = NSRect(x: artX, y: artY, width: artSize, height: artSize)

        if let art = item.icon {
            NSGraphicsContext.saveGraphicsState()
            let clip = NSBezierPath(roundedRect: artRect, xRadius: compact ? 5 : 6, yRadius: compact ? 5 : 6)
            clip.addClip()
            art.draw(in: artRect, from: .zero, operation: .sourceOver, fraction: 1.0)
            NSGraphicsContext.restoreGraphicsState()
            (dark ? NSColor.white : NSColor.black).withAlphaComponent(0.14).setStroke()
            let border = NSBezierPath(roundedRect: artRect.insetBy(dx: 0.5, dy: 0.5),
                                      xRadius: compact ? 4.5 : 5.5, yRadius: compact ? 4.5 : 5.5)
            border.lineWidth = 0.75
            border.stroke()
        } else {
            let bg = PanelPalette.nsInk.withAlphaComponent(item.active ? (dark ? 0.16 : 0.10) : 0.06)
            fill(artRect, compact ? 5 : 6, bg)
            symbol(iconName, artRect, iconColor, compact ? 11 : 12.5)
        }

        let textX = artRect.maxX + 7
        let textW = max(1, bounds.width - textX - 6)

        if let sub = item.traySubtitle, !sub.isEmpty {
            let titleFont = NSFont.systemFont(ofSize: compact ? 9.5 : 11, weight: .semibold)
            let subFont = NSFont.systemFont(ofSize: compact ? 8.5 : 9.5, weight: .medium)
            let topH: CGFloat = compact ? 12 : 14
            let botH: CGFloat = compact ? 11 : 13
            let lineGap: CGFloat = 1
            let totalH = topH + lineGap + botH
            let topY: CGFloat = isFlipped
                ? floor((bounds.height - totalH) / 2)
                : floor((bounds.height - totalH) / 2) + botH + lineGap
            let botY: CGFloat = isFlipped
                ? topY + topH + lineGap
                : floor((bounds.height - totalH) / 2)

            text(item.title, NSRect(x: textX, y: topY, width: textW, height: topH),
                 titleFont, .labelColor)
            let subColor: NSColor = (item.trayAccentPositive && item.active)
                ? PanelPalette.nsInk.withAlphaComponent(0.90)
                : .secondaryLabelColor
            let subRect = NSRect(x: textX, y: botY, width: textW, height: botH)
            if marqueeOverflow > 0 && marqueeText == sub {
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(rect: subRect).addClip()
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: subFont,
                    .foregroundColor: subColor
                ]
                let size = (sub as NSString).size(withAttributes: attrs)
                let drawY = subRect.minY + (subRect.height - size.height) / 2
                (sub as NSString).draw(
                    at: NSPoint(x: subRect.minX - marqueeOffset, y: drawY),
                    withAttributes: attrs
                )
                NSGraphicsContext.restoreGraphicsState()
            } else {
                text(sub, subRect, subFont, subColor)
            }
        } else {
            let titleRect = NSRect(x: textX, y: 0, width: textW, height: bounds.height)
            text(item.title, titleRect, .systemFont(ofSize: compact ? 10.5 : 11.5, weight: .medium), .labelColor)
        }
    }

    private func drawNowPlayingControlCapsule(symbolName: String, emphasized: Bool) {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        if emphasized && item.active {
            let size: CGFloat = compact ? 20 : 24
            let circle = NSRect(
                x: floor((bounds.width - size) / 2),
                y: floor((bounds.height - size) / 2),
                width: size,
                height: size
            )
            fill(circle, size / 2, PanelPalette.nsInk.withAlphaComponent(dark ? 0.18 : 0.11))
        }
        let color: NSColor
        if emphasized {
            color = item.active ? PanelPalette.nsInk : .labelColor.withAlphaComponent(0.86)
        } else {
            color = .labelColor.withAlphaComponent(hovering ? 0.96 : 0.74)
        }
        let drawRect = symbolName == "play.fill" ? bounds.offsetBy(dx: 0.75, dy: 0) : bounds
        let pt: CGFloat = emphasized ? (compact ? 10.5 : 12) : (compact ? 9.5 : 11)
        symbol(symbolName, drawRect, color, pt)
    }

    private func drawSystemMonitorCapsule() {
        let cells = item.trayMetricCells
        guard !cells.isEmpty else {
            let tint: NSColor = item.trayAccentPositive ? .labelColor : PanelPalette.nsWarmAmber
            text(item.title, bounds.insetBy(dx: 4, dy: 0), .monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold), tint, centered: true)
            return
        }
        let useStacked = item.trayStackedMetrics && !compact
        let useGraphical = item.trayGraphicalMetrics && !compact
        let cellGap: CGFloat = useStacked ? 9 : 10
        let valFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        let lblFont = NSFont.systemFont(ofSize: useStacked ? 7.5 : 9.5, weight: .semibold)

        func alertTint(for alert: TrayMetricCell.AlertLevel, defaultColor: NSColor) -> NSColor {
            switch alert {
            case .normal: return defaultColor
            case .warning, .manual: return PanelPalette.nsWarmAmber
            case .critical: return PanelPalette.nsSoftRed
            }
        }

        let cellLayouts: [(cell: TrayMetricCell, gw: CGFloat, tw: CGFloat)] = cells.map { cell in
            let gw = useGraphical ? SystemMonitorTrayFormatter.graphicWidth(for: cell.graphic) : 0
            let tw: CGFloat
            if useGraphical, case .battery = cell.graphic {
                tw = ceil((cell.value as NSString).size(withAttributes: [.font: valFont]).width)
            } else if useStacked {
                let lw = ceil((cell.label as NSString).size(withAttributes: [.font: lblFont]).width)
                let vw = ceil((cell.value as NSString).size(withAttributes: [.font: valFont]).width)
                tw = max(24, max(lw, vw))
            } else {
                let combined = "\(cell.label) \(cell.value)" as NSString
                tw = ceil(combined.size(withAttributes: [.font: valFont]).width)
            }
            return (cell, gw, tw)
        }
        let totalWidth = cellLayouts.reduce(0) { $0 + $1.gw + ($1.gw > 0 ? 4 : 0) + $1.tw }
            + CGFloat(max(0, cellLayouts.count - 1)) * cellGap
        var x = max(5, floor((bounds.width - totalWidth) / 2))

        for entry in cellLayouts {
            let cell = entry.cell
            let w = entry.gw + (entry.gw > 0 ? 4 : 0) + entry.tw
            if x + w > bounds.width - 2 { break }

            if entry.gw > 0 {
                let gRect = NSRect(x: x, y: floor(bounds.midY - 8), width: entry.gw, height: 16)
                switch cell.graphic {
                case .sparkline(let history):
                    let tint = alertTint(for: cell.alert, defaultColor: PanelPalette.nsSageGreen)
                    drawMiniSparkline(history, in: gRect, tint: tint)
                case .cpuChip(let progress):
                    let tint = alertTint(for: cell.alert, defaultColor: PanelPalette.nsSageGreen)
                    drawMiniCPUChip(progress: progress, in: gRect, tint: tint)
                case .memoryBars(let progress):
                    let tint = alertTint(for: cell.alert, defaultColor: PanelPalette.nsCyan)
                    drawMiniMemoryBars(progress: progress, in: gRect, tint: tint)
                case .thermometer(let progress):
                    let tint = alertTint(for: cell.alert, defaultColor: PanelPalette.nsTeal)
                    drawMiniThermometer(progress: progress, in: gRect, tint: tint)
                case .fanBlades(let progress, let manual):
                    let tint = alertTint(for: cell.alert, defaultColor: PanelPalette.nsCyan)
                    drawMiniFanDial(progress: progress, manual: manual, in: gRect, tint: tint)
                case .gpuArc(let progress):
                    let tint = alertTint(for: cell.alert, defaultColor: PanelPalette.nsViolet)
                    drawMiniGPUArc(progress: progress, in: gRect, tint: tint)
                case .diskDrive(let progress):
                    let tint = alertTint(for: cell.alert, defaultColor: PanelPalette.nsWarmAmber)
                    drawMiniDiskDrive(progress: progress, in: gRect, tint: tint)
                case .networkArrows(let downActive, let upActive):
                    drawMiniNetworkArrows(downActive: downActive, upActive: upActive, in: gRect)
                case .battery(let pct, let charging, let external, let lowPower):
                    drawMiniBattery(percent: pct, charging: charging, external: external, lowPower: lowPower, in: gRect)
                case .none:
                    break
                }
            }

            let tx = x + entry.gw + (entry.gw > 0 ? 4 : 0)
            let valColor = alertTint(for: cell.alert, defaultColor: .labelColor)
            if useGraphical, case .battery = cell.graphic {
                text(cell.value, NSRect(x: tx, y: 0, width: entry.tw, height: bounds.height),
                     valFont, valColor, centered: false)
            } else if useStacked {
                let topH: CGFloat = 11
                let botH: CGFloat = 14
                let lineGap: CGFloat = 1
                let totalH = topH + lineGap + botH
                let topY: CGFloat = isFlipped ? floor((bounds.height - totalH) / 2) : floor((bounds.height - totalH) / 2) + botH + lineGap
                let botY: CGFloat = isFlipped ? topY + topH + lineGap : floor((bounds.height - totalH) / 2)
                text(cell.label, NSRect(x: tx, y: topY, width: entry.tw, height: topH),
                     lblFont, .secondaryLabelColor.withAlphaComponent(0.76), centered: true)
                text(cell.value, NSRect(x: tx, y: botY, width: entry.tw, height: botH),
                     valFont, valColor, centered: true)
            } else {
                let combined = "\(cell.label) \(cell.value)"
                text(combined, NSRect(x: tx, y: 0, width: entry.tw, height: bounds.height),
                     valFont, valColor, centered: false)
            }
            x += w + cellGap
        }
    }

    private func drawMiniSparkline(_ values: [Double], in rect: NSRect, tint: NSColor) {
        fill(rect, 3.5, NSColor.labelColor.withAlphaComponent(0.08))
        let padded = Array(repeating: 0.05, count: max(0, 10 - values.count)) + values.suffix(10)
        let inset = rect.insetBy(dx: 2, dy: 2)
        guard padded.count >= 2, inset.width > 1, inset.height > 1 else { return }
        let step = inset.width / CGFloat(padded.count - 1)
        let pts: [NSPoint] = padded.enumerated().map { idx, v in
            let clamped = max(0.06, min(1.0, v))
            let px = inset.minX + CGFloat(idx) * step
            let py = isFlipped
                ? inset.maxY - CGFloat(clamped) * inset.height
                : inset.minY + CGFloat(clamped) * inset.height
            return NSPoint(x: px, y: py)
        }
        let area = NSBezierPath()
        let baseY = isFlipped ? inset.maxY : inset.minY
        area.move(to: NSPoint(x: pts.first!.x, y: baseY))
        for pt in pts { area.line(to: pt) }
        area.line(to: NSPoint(x: pts.last!.x, y: baseY))
        area.close()
        tint.withAlphaComponent(0.22).setFill()
        area.fill()

        let stroke = NSBezierPath()
        stroke.move(to: pts[0])
        for pt in pts.dropFirst() { stroke.line(to: pt) }
        stroke.lineWidth = 1.25
        stroke.lineCapStyle = .round
        stroke.lineJoinStyle = .round
        tint.setStroke()
        stroke.stroke()
    }

    /// Precision microchip silhouette with 4-side pins and internal rising load level
    private func drawMiniCPUChip(progress: Double, in rect: NSRect, tint: NSColor) {
        let body = NSRect(x: floor(rect.midX - 5.5), y: floor(rect.midY - 5.5), width: 11, height: 11)
        let frameColor = NSColor.labelColor.withAlphaComponent(0.46)
        frameColor.setStroke()

        // 2 micro-pins on each side
        let pins = NSBezierPath()
        pins.lineWidth = 1.0
        pins.lineCapStyle = .round
        for offset: CGFloat in [3.2, 7.8] {
            // Top & Bottom
            pins.move(to: NSPoint(x: body.minX + offset, y: body.minY - 1.8))
            pins.line(to: NSPoint(x: body.minX + offset, y: body.minY - 0.3))
            pins.move(to: NSPoint(x: body.minX + offset, y: body.maxY + 0.3))
            pins.line(to: NSPoint(x: body.minX + offset, y: body.maxY + 1.8))
            // Left & Right
            pins.move(to: NSPoint(x: body.minX - 1.8, y: body.minY + offset))
            pins.line(to: NSPoint(x: body.minX - 0.3, y: body.minY + offset))
            pins.move(to: NSPoint(x: body.maxX + 0.3, y: body.minY + offset))
            pins.line(to: NSPoint(x: body.maxX + 1.8, y: body.minY + offset))
        }
        pins.stroke()

        // Chip die housing
        fill(body, 2.5, NSColor.labelColor.withAlphaComponent(0.08))
        let shell = NSBezierPath(roundedRect: body.insetBy(dx: 0.5, dy: 0.5), xRadius: 2.2, yRadius: 2.2)
        shell.lineWidth = 1.0
        frameColor.setStroke()
        shell.stroke()

        // Internal rising load fill
        let inner = body.insetBy(dx: 2.2, dy: 2.2)
        let clamped = max(0.14, min(1.0, progress))
        let fillH = max(1.6, inner.height * CGFloat(clamped))
        let fillY = isFlipped ? inner.maxY - fillH : inner.minY
        fill(NSRect(x: inner.minX, y: fillY, width: inner.width, height: fillH), 1.0, tint)
    }

    /// 4-segment stacked precision memory level bars
    private func drawMiniMemoryBars(progress: Double, in rect: NSRect, tint: NSColor) {
        let barW: CGFloat = 11
        let barH: CGFloat = 2.2
        let gap: CGFloat = 1.6
        let count = 4
        let totalH = CGFloat(count) * barH + CGFloat(count - 1) * gap
        let startX = floor(rect.midX - barW / 2)
        let startY = floor(rect.midY - totalH / 2)
        let clamped = max(0.0, min(1.0, progress))
        let exactLit = clamped * Double(count)

        for i in 0..<count {
            // Index 0 = bottom bar, index 3 = top bar
            let y: CGFloat = isFlipped
                ? startY + CGFloat(count - 1 - i) * (barH + gap)
                : startY + CGFloat(i) * (barH + gap)
            let barRect = NSRect(x: startX, y: y, width: barW, height: barH)
            let level = max(0.0, min(1.0, exactLit - Double(i)))
            if level >= 0.65 {
                fill(barRect, 1.1, tint)
            } else if level > 0.15 {
                fill(barRect, 1.1, tint.withAlphaComponent(0.45))
            } else {
                fill(barRect, 1.1, NSColor.labelColor.withAlphaComponent(0.16))
            }
        }
    }

    /// Precision thermometer silhouette (stem + bulb) with rising thermal level
    private func drawMiniThermometer(progress: Double, in rect: NSRect, tint: NSColor) {
        let cx = floor(rect.midX) + 0.5
        let topY: CGFloat = isFlipped ? rect.minY + 1.5 : rect.maxY - 1.5
        let bulbCenterY: CGFloat = isFlipped ? rect.maxY - 4.0 : rect.minY + 4.0
        let bulbR: CGFloat = 3.1
        let stemW: CGFloat = 3.6
        let stemMinY = min(topY, bulbCenterY)
        let stemH = abs(bulbCenterY - topY)

        // Outer glass tube + bulb track
        let trackColor = NSColor.labelColor.withAlphaComponent(0.16)
        let stemRect = NSRect(x: cx - stemW / 2, y: stemMinY, width: stemW, height: stemH)
        fill(stemRect, stemW / 2, trackColor)
        let bulbRect = NSRect(x: cx - bulbR, y: bulbCenterY - bulbR, width: bulbR * 2, height: bulbR * 2)
        fill(bulbRect, bulbR, tint)

        // Subtle outline on stem
        let outline = NSBezierPath(roundedRect: stemRect.insetBy(dx: 0.35, dy: 0.35), xRadius: stemW / 2, yRadius: stemW / 2)
        outline.lineWidth = 0.85
        NSColor.labelColor.withAlphaComponent(0.42).setStroke()
        outline.stroke()

        // Rising liquid column
        let clamped = max(0.12, min(1.0, progress))
        let colW: CGFloat = 1.8
        let maxColH = max(2, stemH - 2.2)
        let colH = max(2.0, maxColH * CGFloat(clamped))
        let colY: CGFloat = isFlipped ? bulbCenterY - colH : bulbCenterY
        fill(NSRect(x: cx - colW / 2, y: colY, width: colW, height: colH), colW / 2, tint)
    }

    /// 270° open dial arc around a micro fan glyph
    private func drawMiniFanDial(progress: Double, manual: Bool, in rect: NSRect, tint: NSColor) {
        let center = NSPoint(x: rect.midX, y: rect.midY)
        let radius: CGFloat = 6.6
        let startDeg: CGFloat = isFlipped ? 135 : 225
        let sweepDeg: CGFloat = 270
        let endTrackDeg: CGFloat = isFlipped ? startDeg + sweepDeg : startDeg - sweepDeg

        let track = NSBezierPath()
        track.appendArc(withCenter: center, radius: radius, startAngle: startDeg, endAngle: endTrackDeg, clockwise: !isFlipped)
        track.lineWidth = 1.6
        track.lineCapStyle = .round
        NSColor.labelColor.withAlphaComponent(0.16).setStroke()
        track.stroke()

        let clamped = max(0.08, min(1.0, progress))
        let endFillDeg: CGFloat = isFlipped ? startDeg + sweepDeg * CGFloat(clamped) : startDeg - sweepDeg * CGFloat(clamped)
        let arc = NSBezierPath()
        arc.appendArc(withCenter: center, radius: radius, startAngle: startDeg, endAngle: endFillDeg, clockwise: !isFlipped)
        arc.lineWidth = 1.6
        arc.lineCapStyle = .round
        tint.setStroke()
        arc.stroke()

        let iconTint = manual ? PanelPalette.nsWarmAmber : NSColor.labelColor.withAlphaComponent(0.76)
        symbol("fanblades.fill", rect.insetBy(dx: 3.5, dy: 3.5), iconTint, 7.2)
    }

    /// 240° precision horseshoe gauge with center pip (GPU load)
    private func drawMiniGPUArc(progress: Double, in rect: NSRect, tint: NSColor) {
        let center = NSPoint(x: rect.midX, y: rect.midY + (isFlipped ? 0.5 : -0.5))
        let radius: CGFloat = 6.2
        let startDeg: CGFloat = isFlipped ? 150 : 210
        let sweepDeg: CGFloat = 240
        let endTrackDeg: CGFloat = isFlipped ? startDeg + sweepDeg : startDeg - sweepDeg

        let track = NSBezierPath()
        track.appendArc(withCenter: center, radius: radius, startAngle: startDeg, endAngle: endTrackDeg, clockwise: !isFlipped)
        track.lineWidth = 2.0
        track.lineCapStyle = .round
        NSColor.labelColor.withAlphaComponent(0.16).setStroke()
        track.stroke()

        let clamped = max(0.06, min(1.0, progress))
        let endFillDeg: CGFloat = isFlipped ? startDeg + sweepDeg * CGFloat(clamped) : startDeg - sweepDeg * CGFloat(clamped)
        let arc = NSBezierPath()
        arc.appendArc(withCenter: center, radius: radius, startAngle: startDeg, endAngle: endFillDeg, clockwise: !isFlipped)
        arc.lineWidth = 2.0
        arc.lineCapStyle = .round
        tint.setStroke()
        arc.stroke()

        let pip = NSRect(x: center.x - 1.5, y: center.y - 1.5, width: 3.0, height: 3.0)
        fill(pip, 1.5, tint.withAlphaComponent(0.82))
    }

    /// Precision horizontal SSD enclosure with internal capacity fill and LED pip
    private func drawMiniDiskDrive(progress: Double, in rect: NSRect, tint: NSColor) {
        let body = NSRect(x: floor(rect.midX - 7.0), y: floor(rect.midY - 4.8), width: 14, height: 9.6)
        let frameColor = NSColor.labelColor.withAlphaComponent(0.46)
        fill(body, 2.4, NSColor.labelColor.withAlphaComponent(0.08))
        let shell = NSBezierPath(roundedRect: body.insetBy(dx: 0.5, dy: 0.5), xRadius: 2.2, yRadius: 2.2)
        shell.lineWidth = 1.0
        frameColor.setStroke()
        shell.stroke()

        // Horizontal usage track inside drive
        let barRect = NSRect(x: body.minX + 2.2, y: floor(body.midY - 1.3), width: body.width - 6.8, height: 2.6)
        fill(barRect, 1.3, NSColor.labelColor.withAlphaComponent(0.16))
        let clamped = max(0.10, min(1.0, progress))
        let fillW = max(1.8, barRect.width * CGFloat(clamped))
        fill(NSRect(x: barRect.minX, y: barRect.minY, width: fillW, height: barRect.height), 1.3, tint)

        // Activity LED dot on right
        let dot = NSRect(x: body.maxX - 3.6, y: floor(body.midY - 1.0), width: 2.0, height: 2.0)
        fill(dot, 1.0, tint.withAlphaComponent(0.85))
    }

    /// Paired vertical micro throughput arrows (↓ / ↑)
    private func drawMiniNetworkArrows(downActive: Bool, upActive: Bool, in rect: NSRect) {
        let downColor = downActive ? PanelPalette.nsCyan : NSColor.labelColor.withAlphaComponent(0.34)
        let upColor = upActive ? PanelPalette.nsSageGreen : NSColor.labelColor.withAlphaComponent(0.34)
        let leftRect = NSRect(x: rect.minX, y: rect.minY, width: rect.width / 2, height: rect.height)
        let rightRect = NSRect(x: rect.midX, y: rect.minY, width: rect.width / 2, height: rect.height)
        symbol("arrow.down", leftRect, downColor, 9.0)
        symbol("arrow.up", rightRect, upColor, 9.0)
    }

    private func drawMiniBattery(percent: Int, charging: Bool, external: Bool, lowPower: Bool, in rect: NSRect) {
        let bodyRect = NSRect(x: floor(rect.minX), y: floor(rect.midY - 5.5), width: 20.0, height: 11.0)
        let isLowCritical = !charging && !external && percent <= 20
        let strokeColor: NSColor
        if charging {
            strokeColor = PanelPalette.nsSageGreen.withAlphaComponent(0.75)
        } else if external {
            strokeColor = (percent >= 99 ? PanelPalette.nsSageGreen : PanelPalette.nsCyan).withAlphaComponent(0.75)
        } else if isLowCritical {
            strokeColor = PanelPalette.nsSoftRed.withAlphaComponent(0.85)
        } else if lowPower {
            strokeColor = PanelPalette.nsWarmAmber.withAlphaComponent(0.75)
        } else {
            strokeColor = NSColor.labelColor.withAlphaComponent(0.52)
        }

        let shell = NSBezierPath(roundedRect: bodyRect.insetBy(dx: 0.5, dy: 0.5), xRadius: 2.8, yRadius: 2.8)
        shell.lineWidth = 1.0
        strokeColor.setStroke()
        shell.stroke()

        let cap = NSRect(x: bodyRect.maxX + 1, y: floor(bodyRect.midY - 2), width: 1.8, height: 4)
        fill(cap, 0.9, strokeColor)

        let inner = bodyRect.insetBy(dx: 2.0, dy: 2.0)
        let clamped = max(0.06, min(1.0, Double(percent) / 100.0))
        let fillW = max(1.5, inner.width * CGFloat(clamped))
        let fillColor: NSColor
        if charging {
            fillColor = PanelPalette.nsSageGreen
        } else if external {
            fillColor = percent >= 99 ? PanelPalette.nsSageGreen : PanelPalette.nsCyan
        } else if lowPower {
            fillColor = PanelPalette.nsWarmAmber
        } else if isLowCritical {
            fillColor = PanelPalette.nsSoftRed
        } else {
            fillColor = NSColor.labelColor.withAlphaComponent(0.84)
        }
        fill(NSRect(x: inner.minX, y: inner.minY, width: fillW, height: inner.height), 1.3, fillColor)

        if charging || external {
            // Subtle matte badge behind the glyph so ⚡ / 🔌 remains razor-sharp across partial charge levels
            let badgeW: CGFloat = charging ? 7.5 : 9.0
            let badgeH: CGFloat = 8.5
            let badgeRect = NSRect(
                x: floor(bodyRect.midX - badgeW / 2),
                y: floor(bodyRect.midY - badgeH / 2),
                width: badgeW,
                height: badgeH
            )
            fill(badgeRect, badgeH / 2, ThemeManager.shared.palette.nsBase.withAlphaComponent(0.82))
            let glyphName = charging ? "bolt.fill" : "powerplug.fill"
            let glyphColor = charging ? PanelPalette.nsSageGreen : (percent >= 99 ? PanelPalette.nsSageGreen : PanelPalette.nsCyan)
            symbol(glyphName, bodyRect, glyphColor, charging ? 7.6 : 6.8)
        }
    }

    private func drawControlCenterCapsule() {
        let iconName = item.traySymbol ?? "switch.2"
        symbol(iconName, bounds, item.active ? PanelPalette.nsInk : .labelColor.withAlphaComponent(0.80), compact ? 14 : 16)
    }

    private func drawVPNCapsule() {
        let iconName = item.active ? "network.badge.shield.half.filled" : "network"
        let color: NSColor = item.active ? PanelPalette.nsInk : .labelColor.withAlphaComponent(0.62)
        symbol(iconName, bounds, color, compact ? 13.5 : 15)
    }

    private func drawBatteryCapsule() {
        if item.active {
            let pill = bounds.insetBy(dx: 2, dy: 4)
            fill(pill, 7, PanelPalette.nsInk.withAlphaComponent(0.16))
        }
        guard let cell = item.trayMetricCells.first,
              case .battery(let pct, let charging, let external, let lowPower) = cell.graphic else {
            symbol("powerplug.fill", bounds, item.active ? PanelPalette.nsInk : .labelColor.withAlphaComponent(0.80), 14)
            return
        }
        let valFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        let tw = ceil((cell.value as NSString).size(withAttributes: [.font: valFont]).width)
        let gw: CGFloat = 22
        let gap: CGFloat = 4
        let totalW = gw + gap + tw
        let startX = max(4, floor((bounds.width - totalW) / 2))
        let gRect = NSRect(x: startX, y: floor((bounds.height - 14) / 2), width: gw, height: 14)
        drawMiniBattery(percent: pct, charging: charging, external: external, lowPower: lowPower, in: gRect)

        let valColor: NSColor = {
            switch cell.alert {
            case .critical: return PanelPalette.nsSoftRed
            case .warning: return PanelPalette.nsWarmAmber
            default:
                if charging { return PanelPalette.nsSageGreen }
                return .labelColor
            }
        }()
        text(cell.value, NSRect(x: gRect.maxX + gap, y: 0, width: tw + 2, height: bounds.height),
             valFont, valColor, centered: false)
    }

    private func drawAgentQuotaCapsule() {
        let cells = item.trayAgentQuotaCells
        guard !cells.isEmpty else {
            symbol("sparkles", bounds, item.active ? PanelPalette.nsInk : .labelColor.withAlphaComponent(0.80), compact ? 13.5 : 15)
            return
        }
        func tintColor(for alert: TrayAgentQuotaCell.Alert) -> NSColor {
            switch alert {
            case .normal: return PanelPalette.nsSageGreen
            case .warning: return PanelPalette.nsWarmAmber
            case .critical: return PanelPalette.nsSoftRed
            }
        }
        if compact {
            let first = cells[0]
            let color: NSColor = first.alert == .normal ? .labelColor : tintColor(for: first.alert)
            text("\(first.label) \(first.value)", bounds.insetBy(dx: 4, dy: 0),
                 .monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold), color, centered: true)
            return
        }
        let valFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        let lblFont = NSFont.systemFont(ofSize: 8.5, weight: .medium)
        let cellGap: CGFloat = 10
        let layouts: [(cell: TrayAgentQuotaCell, textW: CGFloat)] = cells.map { c in
            let lw = ceil((c.label as NSString).size(withAttributes: [.font: lblFont]).width)
            let vw = ceil((c.value as NSString).size(withAttributes: [.font: valFont]).width)
            return (c, max(36, max(lw, vw)))
        }
        let totalW = layouts.reduce(0) { $0 + $1.textW } + CGFloat(max(0, layouts.count - 1)) * cellGap
        var x = max(5, floor((bounds.width - totalW) / 2))
        for entry in layouts {
            let w = entry.textW
            if x + w > bounds.width - 2 { break }
            let tint = tintColor(for: entry.cell.alert)
            let topH: CGFloat = 11
            let botH: CGFloat = 14
            let lineGap: CGFloat = 1
            let totalH = topH + lineGap + botH
            let topY: CGFloat = isFlipped ? floor((bounds.height - totalH) / 2) : floor((bounds.height - totalH) / 2) + botH + lineGap
            let botY: CGFloat = isFlipped ? topY + topH + lineGap : floor((bounds.height - totalH) / 2)
            text(entry.cell.label, NSRect(x: x, y: topY, width: w, height: topH),
                 lblFont, .secondaryLabelColor.withAlphaComponent(0.88), centered: true)
            text(entry.cell.value, NSRect(x: x, y: botY, width: w, height: botH),
                 valFont, entry.cell.alert == .normal ? .labelColor : tint, centered: true)
            x += w + cellGap
        }
    }

    private func drawWorkerDashboardCapsule() {
        guard let snap = item.trayWorkerSnapshot else {
            symbol("clock.fill", bounds, item.active ? PanelPalette.nsInk : .labelColor.withAlphaComponent(0.84), compact ? 13 : 15)
            return
        }

        if snap.isSedentaryOverdue {
            let pill = bounds.insetBy(dx: 2, dy: compact ? 3 : 4)
            let red = PanelPalette.nsSoftRed
            fill(pill, compact ? 7 : 8, red.withAlphaComponent(snap.isAlertFlashOn ? 0.28 : 0.16))
            red.withAlphaComponent(snap.isAlertFlashOn ? 0.80 : 0.45).setStroke()
            let border = NSBezierPath(roundedRect: pill.insetBy(dx: 0.5, dy: 0.5), xRadius: compact ? 6.5 : 7.5, yRadius: compact ? 6.5 : 7.5)
            border.lineWidth = 1.0
            border.stroke()
        } else if item.active {
            let pill = bounds.insetBy(dx: 2, dy: compact ? 3 : 4)
            fill(pill, compact ? 7 : 8, PanelPalette.nsInk.withAlphaComponent(0.16))
        }

        let primaryColor: NSColor
        if snap.isSedentaryOverdue {
            primaryColor = PanelPalette.nsSoftRed
        } else if snap.mood == .justReset || snap.isAlmostOffWork || snap.mood == .celebrate {
            primaryColor = PanelPalette.nsSageGreen
        } else if snap.isPaydayToday || snap.mood == .warning {
            primaryColor = PanelPalette.nsWarmAmber
        } else {
            primaryColor = .labelColor
        }

        let iconSize: CGFloat = compact ? 14 : 16
        let leftPad: CGFloat = compact ? 5 : 6
        let iconRect = NSRect(
            x: leftPad,
            y: floor((bounds.height - iconSize) / 2),
            width: iconSize,
            height: iconSize
        )
        let iconName: String
        let iconTint: NSColor
        switch snap.mood {
        case .overdue:
            iconName = "figure.stand"
            iconTint = PanelPalette.nsSoftRed
        case .warning:
            iconName = "bell.badge.fill"
            iconTint = PanelPalette.nsWarmAmber
        case .justReset:
            iconName = "checkmark.circle.fill"
            iconTint = PanelPalette.nsSageGreen
        case .celebrate:
            iconName = "sun.max.fill"
            iconTint = PanelPalette.nsSageGreen
        case .beforeWork:
            iconName = "sunrise.fill"
            iconTint = .secondaryLabelColor
        case .working:
            iconName = "clock.fill"
            iconTint = snap.isAlmostOffWork ? PanelPalette.nsSageGreen : (snap.isPaydayToday ? PanelPalette.nsWarmAmber : PanelPalette.nsInk)
        }
        symbol(iconName, iconRect, iconTint, compact ? 11.5 : 13)

        let textX = iconRect.maxX + (compact ? 4 : 5)
        let textW = max(1, bounds.width - textX - 5)

        if let sub = snap.secondaryText, !sub.isEmpty, !compact {
            let topFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
            let botFont = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium)
            let topH: CGFloat = 13
            let botH: CGFloat = 11
            let lineGap: CGFloat = 1
            let totalH = topH + lineGap + botH
            let topY: CGFloat = isFlipped
                ? floor((bounds.height - totalH) / 2) - 1
                : floor((bounds.height - totalH) / 2) + botH + lineGap + 1
            let botY: CGFloat = isFlipped
                ? topY + topH + lineGap
                : floor((bounds.height - totalH) / 2) + 1

            text(snap.primaryText, NSRect(x: textX, y: topY, width: textW, height: topH),
                 topFont, primaryColor, centered: false)

            let subColor: NSColor
            if snap.isSedentaryOverdue {
                subColor = NSColor.white.withAlphaComponent(0.92)
            } else if snap.isSedentaryWarning {
                subColor = PanelPalette.nsWarmAmber
            } else if snap.isPaydayToday {
                subColor = PanelPalette.nsWarmAmber
            } else {
                subColor = .secondaryLabelColor
            }
            text(sub, NSRect(x: textX, y: botY, width: textW, height: botH),
                 botFont, subColor, centered: false)

            // Subtle bottom progress bar
            if !snap.isSedentaryOverdue && snap.progress > 0.005 {
                let barY: CGFloat = isFlipped ? bounds.height - 4.5 : 2.5
                let barRect = NSRect(x: textX, y: barY, width: max(12, textW - 2), height: 2)
                fill(barRect, 1, NSColor.labelColor.withAlphaComponent(0.14))
                let fillW = max(2, barRect.width * CGFloat(min(1, max(0, snap.progress))))
                let barTint: NSColor = snap.isAlmostOffWork ? PanelPalette.nsSageGreen : PanelPalette.nsCyan
                fill(NSRect(x: barRect.minX, y: barRect.minY, width: fillW, height: barRect.height), 1, barTint.withAlphaComponent(0.85))
            }
        } else {
            let font = NSFont.monospacedDigitSystemFont(ofSize: compact ? 10.5 : 11.5, weight: .semibold)
            text(snap.primaryText, NSRect(x: textX, y: 0, width: textW, height: bounds.height),
                 font, primaryColor, centered: false)
        }
    }

    private func drawInputSourceCapsule() {
        let badgeSize: CGFloat = compact ? 20 : 22
        let badgeRect = NSRect(
            x: floor(bounds.midX - badgeSize / 2),
            y: floor(bounds.midY - badgeSize / 2),
            width: badgeSize,
            height: badgeSize
        )
        let path = NSBezierPath(roundedRect: badgeRect.insetBy(dx: 0.5, dy: 0.5), xRadius: 5.5, yRadius: 5.5)
        NSColor.labelColor.withAlphaComponent(hovering ? 0.14 : 0.08).setFill()
        path.fill()
        NSColor.labelColor.withAlphaComponent(hovering ? 0.45 : 0.28).setStroke()
        path.lineWidth = 1.0
        path.stroke()
        let fontSize: CGFloat = item.title.count > 1 ? (compact ? 9 : 9.5) : (compact ? 11 : 12)
        text(item.title, badgeRect, .systemFont(ofSize: fontSize, weight: .semibold), .labelColor, centered: true)
    }
}
