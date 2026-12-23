import AppKit
import Carbon
import CoreGraphics

// MARK: - Configurable HotKey Combo

struct HotKeyCombo: Equatable, Codable, Sendable {
    var keyCode: UInt32
    var modifiers: UInt32

    static let defaultSwitcher = HotKeyCombo(keyCode: UInt32(kVK_Tab), modifiers: UInt32(cmdKey))

    private static let codeKey = "switcherHotKeyCode"
    private static let modifiersKey = "switcherHotKeyModifiers"

    static func load(from defaults: UserDefaults = .standard) -> HotKeyCombo {
        guard defaults.object(forKey: codeKey) != nil,
              defaults.object(forKey: modifiersKey) != nil else {
            return .defaultSwitcher
        }
        let code = UInt32(defaults.integer(forKey: codeKey))
        let mods = UInt32(defaults.integer(forKey: modifiersKey))
        guard mods != 0 else { return .defaultSwitcher }
        return HotKeyCombo(keyCode: code, modifiers: mods)
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(Int(keyCode), forKey: Self.codeKey)
        defaults.set(Int(modifiers), forKey: Self.modifiersKey)
    }

    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var result: UInt32 = 0
        if flags.contains(.command) { result |= UInt32(cmdKey) }
        if flags.contains(.option) { result |= UInt32(optionKey) }
        if flags.contains(.control) { result |= UInt32(controlKey) }
        if flags.contains(.shift) { result |= UInt32(shiftKey) }
        return result
    }

    static func from(event: NSEvent) -> HotKeyCombo? {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        // Require at least one primary modifier (Command, Option, or Control)
        guard !flags.intersection([.command, .option, .control]).isEmpty else { return nil }
        let mods = carbonModifiers(from: flags)
        guard mods != 0 else { return nil }
        return HotKeyCombo(keyCode: UInt32(event.keyCode), modifiers: mods)
    }

    /// Primary modifier flags that stay held while cycling through windows (excluding Shift, which reverses direction).
    var primaryHoldCGFlags: CGEventFlags {
        var flags: CGEventFlags = []
        if modifiers & UInt32(cmdKey) != 0 { flags.insert(.maskCommand) }
        if modifiers & UInt32(optionKey) != 0 { flags.insert(.maskAlternate) }
        if modifiers & UInt32(controlKey) != 0 { flags.insert(.maskControl) }
        return flags
    }

    var includesShift: Bool {
        modifiers & UInt32(shiftKey) != 0
    }

    var displayString: String {
        var text = ""
        if modifiers & UInt32(controlKey) != 0 { text += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { text += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { text += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { text += "⌘" }
        text += Self.keyName(for: keyCode)
        return text
    }

    static func keyName(for keyCode: UInt32) -> String {
        switch Int(keyCode) {
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Escape: return "⎋"
        case kVK_Delete: return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_ANSI_Grave: return "`"
        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_Equal: return "="
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Backslash: return "\\"
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Slash: return "/"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        default: return "Key(\(keyCode))"
        }
    }
}

// MARK: - MRU Focus History

struct WindowFocusHistory: Equatable {
    private(set) var order: [UUID] = []

    mutating func recordFocus(_ id: UUID) {
        if order.first == id { return }
        order.removeAll { $0 == id }
        order.insert(id, at: 0)
    }

    mutating func prune(keeping valid: Set<UUID>) {
        order.removeAll { !valid.contains($0) }
    }

    func rank(of id: UUID, fallback: Int) -> Int {
        if let index = order.firstIndex(of: id) { return index }
        return 10_000 + fallback
    }
}

// MARK: - Command+Tab CGEvent Tap

@MainActor
final class SwitcherEventTap {
    private struct TapState {
        var combo: HotKeyCombo = .defaultSwitcher
        var isSwitcherOpen = false
        var holdMode = false
        var holdMask: CGEventFlags = .maskCommand
    }

    private let stateLock = NSLock()
    private nonisolated(unsafe) var state = TapState()
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var enabled = false

    var onTrigger: ((_ reverse: Bool) -> Void)?
    var onStep: ((_ delta: Int) -> Void)?
    var onStepRow: ((_ delta: Int) -> Void)?
    var onCommit: (() -> Void)?
    var onCancel: (() -> Void)?
    var onCloseSelected: (() -> Void)?
    var onMinimizeSelected: (() -> Void)?

    deinit {
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
        }
    }

    func start(enabled: Bool, combo: HotKeyCombo) {
        self.enabled = enabled
        stateLock.withLock {
            state.combo = combo
            state.holdMask = combo.primaryHoldCGFlags
        }
        guard enabled, AXIsProcessTrusted() else {
            stop()
            return
        }
        guard eventTap == nil else { return }

        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
            | CGEventMask(1 << CGEventType.flagsChanged.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let controller = Unmanaged<SwitcherEventTap>.fromOpaque(userInfo).takeUnretainedValue()
                return controller.handleTapEvent(type: type, event: event)
            },
            userInfo: refcon
        ) else {
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        eventTap = tap
        runLoopSource = source
    }

    func stop() {
        setSwitcherOpen(false, holdMode: false)
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            eventTap = nil
        }
    }

    func setSwitcherOpen(_ open: Bool, holdMode: Bool = false) {
        stateLock.withLock {
            state.isSwitcherOpen = open
            state.holdMode = open ? holdMode : false
        }
    }

    private nonisolated func handleTapEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.enabled, let tap = self.eventTap else { return }
                    CGEvent.tapEnable(tap: tap, enable: true)
                }
            }
            return Unmanaged.passUnretained(event)
        }

        let relevantFlags: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
        let flags = event.flags.intersection(relevantFlags)

        if type == .flagsChanged {
            let shouldCommit: Bool = stateLock.withLock {
                guard state.isSwitcherOpen, state.holdMode else { return false }
                guard !state.holdMask.isEmpty, !flags.contains(state.holdMask) else { return false }
                state.isSwitcherOpen = false
                state.holdMode = false
                return true
            }
            if shouldCommit {
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated { self?.onCommit?() }
                }
            }
            return Unmanaged.passUnretained(event)
        }

        guard type == .keyDown else {
            return Unmanaged.passUnretained(event)
        }

        let keyCode = UInt32(event.getIntegerValueField(.keyboardEventKeycode))
        let snapshot = stateLock.withLock { state }

        if !snapshot.isSwitcherOpen {
            guard keyCode == snapshot.combo.keyCode else {
                return Unmanaged.passUnretained(event)
            }
            let baseMask = snapshot.holdMask
            guard !baseMask.isEmpty else {
                return Unmanaged.passUnretained(event)
            }
            let withoutShift = flags.subtracting(.maskShift)
            guard withoutShift == baseMask else {
                return Unmanaged.passUnretained(event)
            }
            let hasShift = flags.contains(.maskShift)
            if snapshot.combo.includesShift && !hasShift {
                return Unmanaged.passUnretained(event)
            }
            let reverse = !snapshot.combo.includesShift && hasShift
            stateLock.withLock {
                state.isSwitcherOpen = true
                state.holdMode = true
            }
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.onTrigger?(reverse) }
            }
            return nil
        }

        // Switcher is open: handle cycling and quick actions.
        if keyCode == snapshot.combo.keyCode || keyCode == UInt32(kVK_Tab) {
            let reverse = flags.contains(.maskShift)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.onStep?(reverse ? -1 : 1) }
            }
            return nil
        }

        switch Int(keyCode) {
        case kVK_ANSI_Grave:
            if flags.contains(snapshot.holdMask) {
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated { self?.onStep?(-1) }
                }
                return nil
            }
        case kVK_LeftArrow:
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.onStep?(-1) }
            }
            return nil
        case kVK_RightArrow:
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.onStep?(1) }
            }
            return nil
        case kVK_UpArrow:
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.onStepRow?(-1) }
            }
            return nil
        case kVK_DownArrow:
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.onStepRow?(1) }
            }
            return nil
        case kVK_Escape:
            stateLock.withLock {
                state.isSwitcherOpen = false
                state.holdMode = false
            }
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.onCancel?() }
            }
            return nil
        case kVK_Return, kVK_Space:
            stateLock.withLock {
                state.isSwitcherOpen = false
                state.holdMode = false
            }
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.onCommit?() }
            }
            return nil
        case kVK_ANSI_W, kVK_ANSI_Q:
            if flags.contains(.maskCommand) || flags.contains(snapshot.holdMask) {
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated { self?.onCloseSelected?() }
                }
                return nil
            }
        case kVK_ANSI_M:
            if flags.contains(.maskCommand) || flags.contains(snapshot.holdMask) {
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated { self?.onMinimizeSelected?() }
                }
                return nil
            }
        default:
            break
        }

        return Unmanaged.passUnretained(event)
    }
}

// MARK: - Window Switcher Model & Layout

struct SwitcherEntry: Equatable {
    let id: UUID
    let title: String
    let appName: String
    let englishAppName: String
    let displayName: String
    let detail: String
    let badge: String?
    var fullScreen: Bool = false
    var aiActivity: AIActivityInfo? = nil
    let icon: NSImage
    let focused: Bool
    let minimized: Bool
    let thumbnail: ThumbnailSource?
    let recencyRank: Int
}

struct WindowSwitcherLayout: Equatable {
    static let cardSize = CGSize(width: 176, height: 132)
    static let gap: CGFloat = 12
    static let padding: CGFloat = 18
    static let footerHeight: CGFloat = 34

    let count: Int
    let columns: Int
    let rows: Int
    let visibleRows: Int
    let contentSize: CGSize
    let panelSize: CGSize

    init(count: Int, available: CGSize) {
        self.count = count
        let maxW = max(Self.cardSize.width + Self.padding * 2, available.width - 80)
        let maxCols = max(1, min(6, Int(floor((maxW - Self.padding * 2 + Self.gap) / (Self.cardSize.width + Self.gap)))))
        columns = max(1, min(max(1, count), maxCols))
        rows = max(1, Int(ceil(Double(max(1, count)) / Double(columns))))
        visibleRows = min(rows, 3)

        let gridW = CGFloat(columns) * Self.cardSize.width + CGFloat(columns - 1) * Self.gap
        let totalGridH = CGFloat(rows) * Self.cardSize.height + CGFloat(rows - 1) * Self.gap
        let visibleGridH = CGFloat(visibleRows) * Self.cardSize.height + CGFloat(visibleRows - 1) * Self.gap

        contentSize = CGSize(width: gridW, height: totalGridH)
        let panelW = max(360, gridW + Self.padding * 2)
        let panelH = visibleGridH + Self.padding * 2 + Self.footerHeight
        panelSize = CGSize(width: panelW, height: panelH)
    }

    func cardFrame(at index: Int) -> CGRect {
        let row = index / columns
        let col = index % columns
        let x = CGFloat(col) * (Self.cardSize.width + Self.gap)
        let y = CGFloat(row) * (Self.cardSize.height + Self.gap)
        return CGRect(origin: CGPoint(x: x, y: y), size: Self.cardSize)
    }

    static func initialSelection(count: Int, reverse: Bool) -> Int {
        guard count > 0 else { return -1 }
        guard count > 1 else { return 0 }
        return reverse ? count - 1 : 1
    }

    static func steppedIndex(current: Int, delta: Int, count: Int) -> Int {
        guard count > 0 else { return -1 }
        if current < 0 { return 0 }
        return ((current + delta) % count + count) % count
    }
}

// MARK: - Command+Tab Card View

private final class SwitcherCardView: NSView {
    let index: Int
    private(set) var entry: SwitcherEntry
    var thumbnail: NSImage? { didSet { needsDisplay = true } }
    var isSelected = false { didSet { if oldValue != isSelected { needsDisplay = true } } }
    private var hovered = false { didSet { if oldValue != hovered { needsDisplay = true } } }
    private var tracking: NSTrackingArea?
    var onClick: ((Int) -> Void)?

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(index: Int, entry: SwitcherEntry, frame: CGRect) {
        self.index = index
        self.entry = entry
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(entry: SwitcherEntry, thumbnail: NSImage?) {
        self.entry = entry
        self.thumbnail = thumbnail
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) { onClick?(index) }
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let ink = dark ? NSColor.white : NSColor.black
        let cardPath = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 12, yRadius: 12)

        if isSelected {
            NSColor.controlAccentColor.withAlphaComponent(dark ? 0.26 : 0.15).setFill()
            cardPath.fill()
            NSColor.controlAccentColor.withAlphaComponent(0.95).setStroke()
            cardPath.lineWidth = 2
            cardPath.stroke()
        } else if hovered {
            ink.withAlphaComponent(dark ? 0.10 : 0.06).setFill()
            cardPath.fill()
        } else {
            ink.withAlphaComponent(dark ? 0.05 : 0.035).setFill()
            cardPath.fill()
        }

        // Preview frame
        let previewRect = CGRect(x: 8, y: 8, width: bounds.width - 16, height: 84)
        let previewPath = NSBezierPath(roundedRect: previewRect, xRadius: 8, yRadius: 8)
        NSGraphicsContext.saveGraphicsState()
        previewPath.addClip()
        ink.withAlphaComponent(dark ? 0.12 : 0.06).setFill()
        previewRect.fill()

        if let thumbnail {
            let imgSize = thumbnail.size
            if imgSize.width > 0 && imgSize.height > 0 {
                let scale = min(previewRect.width / imgSize.width, previewRect.height / imgSize.height)
                let drawW = imgSize.width * scale
                let drawH = imgSize.height * scale
                let drawRect = CGRect(
                    x: previewRect.midX - drawW / 2,
                    y: previewRect.midY - drawH / 2,
                    width: drawW,
                    height: drawH
                )
                thumbnail.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: entry.minimized ? 0.65 : 1.0, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
            }
        } else {
            let iconSize: CGFloat = 36
            let iconRect = CGRect(x: previewRect.midX - iconSize / 2, y: previewRect.midY - iconSize / 2, width: iconSize, height: iconSize)
            entry.icon.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: entry.minimized ? 0.55 : 0.9, respectFlipped: true, hints: nil)
        }
        NSGraphicsContext.restoreGraphicsState()

        // Subtle inner border around preview
        ink.withAlphaComponent(dark ? 0.12 : 0.08).setStroke()
        previewPath.lineWidth = 0.75
        previewPath.stroke()

        // Status pill (top-right of preview)
        drawStatusPill(in: previewRect, dark: dark)

        // Bottom metadata row: app icon + title + app name
        let iconRect = CGRect(x: 9, y: 100, width: 20, height: 20)
        entry.icon.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: entry.minimized ? 0.65 : 1.0, respectFlipped: true, hints: nil)

        let textX: CGFloat = 35
        let textW = bounds.width - textX - 8
        let titleStyle = NSMutableParagraphStyle()
        titleStyle.lineBreakMode = .byTruncatingTail

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11.5, weight: isSelected ? .semibold : .medium),
            .foregroundColor: entry.minimized ? NSColor.secondaryLabelColor : NSColor.labelColor,
            .paragraphStyle: titleStyle
        ]
        let titleRect = CGRect(x: textX, y: 97, width: textW, height: 15)
        (entry.title as NSString).draw(in: titleRect, withAttributes: titleAttrs)

        let subText = entry.appName == entry.title ? entry.displayName : entry.appName
        if !subText.isEmpty {
            let subAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 10, weight: .regular),
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: titleStyle
            ]
            let subRect = CGRect(x: textX, y: 112, width: textW, height: 13)
            (subText as NSString).draw(in: subRect, withAttributes: subAttrs)
        }
    }

    private func drawStatusPill(in previewRect: CGRect, dark: Bool) {
        let pillText: String
        let pillColor: NSColor
        if entry.fullScreen {
            pillText = "全屏"
            pillColor = NSColor(srgbRed: 0.16, green: 0.74, blue: 0.25, alpha: 0.92)
        } else if let ai = entry.aiActivity, ai.state != .idle {
            pillText = ai.compactPillText
            pillColor = ai.state.tintColor.withAlphaComponent(0.92)
        } else if let badge = entry.badge, badge != "前台" {
            pillText = badge
            pillColor = (dark ? NSColor(white: 0.15, alpha: 0.85) : NSColor(white: 0.2, alpha: 0.78))
        } else {
            return
        }

        let font = NSFont.systemFont(ofSize: 9.5, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let size = (pillText as NSString).size(withAttributes: attrs)
        let w = ceil(size.width) + 10
        let h: CGFloat = 16
        let rect = CGRect(x: previewRect.maxX - w - 5, y: previewRect.minY + 5, width: w, height: h)
        pillColor.setFill()
        NSBezierPath(roundedRect: rect, xRadius: h / 2, yRadius: h / 2).fill()
        let textRect = CGRect(x: rect.minX + 5, y: rect.minY + (h - ceil(size.height)) / 2, width: size.width, height: size.height)
        (pillText as NSString).draw(in: textRect, withAttributes: attrs)
    }
}

private final class FlippedClipView: NSView {
    override var isFlipped: Bool { true }
}

// MARK: - Native Glass Command+Tab Window Switcher Panel

@MainActor
final class WindowSwitcher: NSPanel {
    enum Action {
        case activate(UUID)
        case close(UUID)
        case minimize(UUID)
        case arrange(UUID, Placement)
    }

    var onAction: ((Action) -> Void)?
    var reloadEntries: (() -> [SwitcherEntry])?
    var onDismiss: (() -> Void)?

    private let surface = GlassSurface(radius: 20, flipped: true)
    private let scroll = NSScrollView()
    private let gridContainer = FlippedClipView()
    private let footerDivider = NSView()
    private let footerTitle = NSTextField(labelWithString: "")
    private let footerHint = NSTextField(labelWithString: "Tab 切换 · ⇧Tab 反向 · ⌘W 关闭 · Esc 取消")

    private var entries: [SwitcherEntry] = []
    private var cards: [SwitcherCardView] = []
    private var layout = WindowSwitcherLayout(count: 0, available: CGSize(width: 1440, height: 900))
    private var selectedIndex = -1
    private var holdMode = false
    private var thumbCache: [ThumbnailSource: NSImage] = [:]
    private var thumbTask: Task<Void, Never>?

    override var canBecomeKey: Bool { !holdMode }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: CGRect(x: 0, y: 0, width: 580, height: 220),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "切换窗口"
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isMovable = false
        isOpaque = false
        backgroundColor = .clear
        animationBehavior = .none
        level = .init(rawValue: NSWindow.Level.popUpMenu.rawValue)
        collectionBehavior = [.transient, .ignoresCycle, .moveToActiveSpace, .fullScreenAuxiliary]

        surface.frame = CGRect(origin: .zero, size: frame.size)
        contentView = Glass.wrap(surface, radius: 20)

        scroll.documentView = gridContainer
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay

        footerDivider.wantsLayer = true
        footerDivider.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.32).cgColor

        footerTitle.font = .systemFont(ofSize: 12, weight: .medium)
        footerTitle.textColor = .labelColor
        footerTitle.lineBreakMode = .byTruncatingTail

        footerHint.font = .systemFont(ofSize: 10.5, weight: .regular)
        footerHint.textColor = .tertiaryLabelColor
        footerHint.alignment = .right
        footerHint.lineBreakMode = .byTruncatingTail

        for v in [scroll, footerDivider, footerTitle, footerHint] as [NSView] {
            surface.addSubview(v)
        }
    }

    deinit {
        thumbTask?.cancel()
    }

    func toggle(entries: [SwitcherEntry], on screen: NSScreen?) {
        if isVisible {
            dismiss()
            return
        }
        present(entries: entries, reverse: false, holdMode: false, on: screen)
    }

    func present(entries: [SwitcherEntry], reverse: Bool, holdMode: Bool, on screen: NSScreen?) {
        guard !entries.isEmpty else {
            dismiss()
            return
        }
        self.holdMode = holdMode
        self.entries = entries
        thumbCache.removeAll()
        selectedIndex = WindowSwitcherLayout.initialSelection(count: entries.count, reverse: reverse)

        let targetScreen = screen ?? NSScreen.main ?? NSScreen.screens.first
        let visible = targetScreen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        rebuildLayout(in: visible)
        rebuildCards()
        updateFooter()
        loadThumbnails()
        invalidateShadow()

        if holdMode {
            orderFrontRegardless()
        } else {
            makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func refreshEntries(_ updated: [SwitcherEntry]) {
        guard isVisible else { return }
        if updated.isEmpty {
            dismiss()
            return
        }
        let prevID = selectedEntry?.id
        entries = updated
        if let prevID, let idx = entries.firstIndex(where: { $0.id == prevID }) {
            selectedIndex = idx
        } else {
            selectedIndex = min(max(0, selectedIndex), entries.count - 1)
        }
        let visible = screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        rebuildLayout(in: visible)
        rebuildCards()
        updateFooter()
        loadThumbnails()
    }

    func step(_ delta: Int) {
        guard isVisible, !entries.isEmpty else { return }
        selectedIndex = WindowSwitcherLayout.steppedIndex(current: selectedIndex, delta: delta, count: entries.count)
        syncSelection()
    }

    func stepRow(_ delta: Int) {
        guard isVisible, !entries.isEmpty else { return }
        let target = selectedIndex + delta * layout.columns
        if target >= 0 && target < entries.count {
            selectedIndex = target
        } else {
            selectedIndex = WindowSwitcherLayout.steppedIndex(current: selectedIndex, delta: delta > 0 ? 1 : -1, count: entries.count)
        }
        syncSelection()
    }

    func commitSelection() {
        guard isVisible else { return }
        let chosen = selectedEntry
        dismiss()
        if let chosen {
            onAction?(.activate(chosen.id))
        }
    }

    func closeSelected() {
        guard isVisible, let entry = selectedEntry else { return }
        onAction?(.close(entry.id))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isVisible, let updated = self.reloadEntries?() else { return }
                self.refreshEntries(updated)
            }
        }
    }

    func minimizeSelected() {
        guard isVisible, let entry = selectedEntry, !entry.fullScreen else { return }
        onAction?(.minimize(entry.id))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isVisible, let updated = self.reloadEntries?() else { return }
                self.refreshEntries(updated)
            }
        }
    }

    func dismiss() {
        thumbTask?.cancel()
        thumbTask = nil
        holdMode = false
        if isVisible { orderOut(nil) }
        onDismiss?()
    }

    override func cancelOperation(_ sender: Any?) { dismiss() }

    override func resignKey() {
        super.resignKey()
        guard !holdMode else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.holdMode, !self.isKeyWindow else { return }
                self.dismiss()
            }
        }
    }

    private var selectedEntry: SwitcherEntry? {
        guard selectedIndex >= 0, selectedIndex < entries.count else { return nil }
        return entries[selectedIndex]
    }

    private func rebuildLayout(in visible: CGRect) {
        layout = WindowSwitcherLayout(count: entries.count, available: visible.size)
        let size = layout.panelSize
        let x = floor(visible.midX - size.width / 2)
        let y = floor(visible.midY - size.height / 2 + 12)
        setFrame(CGRect(origin: CGPoint(x: x, y: y), size: size), display: false)
        surface.frame = CGRect(origin: .zero, size: size)

        let pad = WindowSwitcherLayout.padding
        let footerH = WindowSwitcherLayout.footerHeight
        let scrollH = size.height - pad * 2 - footerH
        let scrollX = floor((size.width - layout.contentSize.width) / 2)
        scroll.frame = CGRect(x: scrollX, y: pad, width: layout.contentSize.width, height: scrollH)
        gridContainer.frame = CGRect(origin: .zero, size: layout.contentSize)

        let footerY = size.height - footerH
        footerDivider.frame = CGRect(x: 16, y: footerY, width: size.width - 32, height: 1)
        let hintW: CGFloat = min(230, size.width * 0.45)
        footerHint.frame = CGRect(x: size.width - hintW - 18, y: footerY + 10, width: hintW, height: 15)
        footerTitle.frame = CGRect(x: 18, y: footerY + 9, width: max(80, size.width - hintW - 44), height: 17)
    }

    private func rebuildCards() {
        cards.forEach { $0.removeFromSuperview() }
        cards.removeAll(keepingCapacity: true)
        for (idx, entry) in entries.enumerated() {
            let card = SwitcherCardView(index: idx, entry: entry, frame: layout.cardFrame(at: idx))
            card.isSelected = idx == selectedIndex
            if let src = entry.thumbnail, let cached = thumbCache[src] {
                card.thumbnail = cached
            }
            card.onClick = { [weak self] clicked in
                guard let self, clicked >= 0, clicked < self.entries.count else { return }
                let chosen = self.entries[clicked]
                self.dismiss()
                self.onAction?(.activate(chosen.id))
            }
            gridContainer.addSubview(card)
            cards.append(card)
        }
        scrollSelectedIntoView()
    }

    private func syncSelection() {
        for (idx, card) in cards.enumerated() {
            card.isSelected = idx == selectedIndex
        }
        scrollSelectedIntoView()
        updateFooter()
    }

    private func scrollSelectedIntoView() {
        guard selectedIndex >= 0, selectedIndex < cards.count else { return }
        gridContainer.scrollToVisible(cards[selectedIndex].frame.insetBy(dx: -4, dy: -4))
    }

    private func updateFooter() {
        guard let entry = selectedEntry else {
            footerTitle.stringValue = ""
            return
        }
        var parts = [entry.detail]
        if entry.fullScreen { parts.append("原生全屏") }
        else if let badge = entry.badge, !entry.detail.contains(badge) { parts.append(badge) }
        footerTitle.stringValue = "\(entry.title)  —  \(parts.joined(separator: " · "))"
    }

    private func loadThumbnails() {
        thumbTask?.cancel()
        thumbTask = nil
        let sources = entries.compactMap(\.thumbnail).filter { thumbCache[$0] == nil }
        guard !sources.isEmpty else { return }
        thumbTask = Task { [weak self] in
            await GroupThumbnails.load(sources) { source, cgImage in
                guard let self, !Task.isCancelled else { return }
                let img = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
                self.thumbCache[source] = img
                for card in self.cards where card.entry.thumbnail == source {
                    card.thumbnail = img
                }
            }
        }
    }
}
