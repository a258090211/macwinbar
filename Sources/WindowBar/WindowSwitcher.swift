import AppKit
import Carbon

// MARK: - Configurable HotKey Combo & Zero-Permission Carbon Global HotKey

struct HotKeyCombo: Equatable, Codable, Sendable {
    var keyCode: UInt32
    var modifiers: UInt32

    static let defaultSwitcher = HotKeyCombo(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey))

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

@MainActor
final class GlobalHotKey {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private var action: (() -> Void)?
    private static let signature: OSType = 0x57425357 // "WBSW"

    private static weak var activeInstance: GlobalHotKey?

    deinit {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }

    func register(keyCode: UInt32 = UInt32(kVK_Space), modifiers: UInt32 = UInt32(optionKey), action: @escaping () -> Void) {
        unregister()
        self.action = action
        Self.activeInstance = self

        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let callback: EventHandlerUPP = { _, event, _ in
            guard let event else { return noErr }
            var id = EventHotKeyID()
            let err = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &id
            )
            guard err == noErr, id.signature == GlobalHotKey.signature else { return noErr }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { GlobalHotKey.activeInstance?.action?() }
            }
            return noErr
        }
        var handler: EventHandlerRef?
        guard InstallEventHandler(GetApplicationEventTarget(), callback, 1, &eventType, nil, &handler) == noErr else {
            return
        }
        handlerRef = handler

        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: 1)
        if RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref) == noErr {
            hotKeyRef = ref
        } else {
            if let handler { RemoveEventHandler(handler) }
            handlerRef = nil
        }
    }

    func unregister() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef); self.hotKeyRef = nil }
        if let handlerRef { RemoveEventHandler(handlerRef); self.handlerRef = nil }
        action = nil
    }
}

// MARK: - Searchable Window Item & Pure Fuzzy Filter

struct SwitcherEntry: Equatable {
    let id: UUID
    let title: String
    let appName: String
    let englishAppName: String
    let displayName: String
    let detail: String
    let badge: String?
    var aiActivity: AIActivityInfo? = nil
    let icon: NSImage
    let focused: Bool
    let minimized: Bool
    let thumbnail: ThumbnailSource?
    let recencyRank: Int
}

enum WindowSwitcherFilter {
    static func filter(_ entries: [SwitcherEntry], query: String) -> [SwitcherEntry] {
        let tokens = query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        guard !tokens.isEmpty else { return entries }

        return entries.compactMap { entry -> (SwitcherEntry, Int)? in
            guard let score = score(entry, tokens: tokens) else { return nil }
            return (entry, score)
        }
        .sorted { lhs, rhs in
            if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
            return lhs.0.recencyRank < rhs.0.recencyRank
        }
        .map(\.0)
    }

    private static func score(_ entry: SwitcherEntry, tokens: [String]) -> Int? {
        let title = entry.title.lowercased()
        let app = entry.appName.lowercased()
        let eng = entry.englishAppName.lowercased()
        let aiText = entry.aiActivity.map { "\($0.hoverStatusLine) \($0.state.searchKeywords)" } ?? ""
        let extra = (entry.displayName + " " + entry.detail + " " + (entry.badge ?? "") + " " + aiText).lowercased()

        var total = 0
        for token in tokens {
            if title == token || app == token || eng == token {
                total += 120
            } else if title.hasPrefix(token) || app.hasPrefix(token) || eng.hasPrefix(token) {
                total += 90
            } else if title.contains(token) {
                total += 70
            } else if app.contains(token) || eng.contains(token) {
                total += 60
            } else if extra.contains(token) {
                total += 35
            } else if isSubsequence(token, in: title) || isSubsequence(token, in: app) || isSubsequence(token, in: eng) {
                total += 25
            } else {
                return nil
            }
        }
        if entry.focused { total += 3 }
        return total
    }

    private static func isSubsequence(_ needle: String, in haystack: String) -> Bool {
        var idx = haystack.startIndex
        for ch in needle {
            guard let found = haystack[idx...].firstIndex(of: ch) else { return false }
            idx = haystack.index(after: found)
        }
        return true
    }
}

// MARK: - Native Glass Cross-Screen Window Switcher Panel

private final class SwitcherRowView: NSTableRowView {
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
    var hovered = false { didSet { if oldValue != hovered { needsDisplay = true } } }

    override func drawSelection(in dirtyRect: NSRect) {
        NSColor.controlAccentColor.withAlphaComponent(Glass.accessible ? 0.28 : 0.20).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 2), xRadius: 10, yRadius: 10).fill()
    }

    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        if hovered && !isSelected {
            NSColor.labelColor.withAlphaComponent(Glass.accessible ? 0.14 : 0.075).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 2), xRadius: 10, yRadius: 10).fill()
        }
    }
}

private final class SwitcherCellView: NSTableCellView {
    static let reuse = NSUserInterfaceItemIdentifier("switcher-row")
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subLabel = NSTextField(labelWithString: "")
    private let aiPill = NSTextField(labelWithString: "")
    private let pill = NSTextField(labelWithString: "")

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        identifier = Self.reuse
        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        subLabel.font = .systemFont(ofSize: 11)
        subLabel.textColor = .secondaryLabelColor
        subLabel.lineBreakMode = .byTruncatingTail
        aiPill.font = .systemFont(ofSize: 10, weight: .semibold)
        aiPill.alignment = .center
        aiPill.wantsLayer = true
        aiPill.layer?.cornerRadius = 5
        aiPill.layer?.masksToBounds = true
        pill.font = .systemFont(ofSize: 10, weight: .medium)
        pill.textColor = .secondaryLabelColor
        pill.alignment = .center
        pill.wantsLayer = true
        pill.layer?.cornerRadius = 5
        pill.layer?.masksToBounds = true
        for v in [iconView, titleLabel, subLabel, aiPill, pill] as [NSView] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(_ entry: SwitcherEntry) {
        iconView.image = entry.icon
        iconView.alphaValue = entry.minimized ? 0.58 : 1.0
        titleLabel.stringValue = entry.title
        titleLabel.textColor = entry.minimized ? .secondaryLabelColor : .labelColor
        if let ai = entry.aiActivity, ai.state != .idle {
            let suffix = ai.summary.isEmpty ? "" : " · \(ai.summary)"
            subLabel.stringValue = entry.detail + suffix
            aiPill.stringValue = ai.compactPillText
            aiPill.textColor = ai.state.tintColor
            aiPill.layer?.backgroundColor = ai.state.tintColor.withAlphaComponent(0.16).cgColor
            aiPill.isHidden = false
        } else {
            subLabel.stringValue = entry.detail
            aiPill.isHidden = true
        }
        if let badge = entry.badge, !badge.isEmpty, !(entry.aiActivity != nil && badge == "前台") {
            pill.stringValue = badge
            pill.isHidden = false
            pill.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
        } else {
            pill.isHidden = true
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        iconView.frame = CGRect(x: 12, y: floor((bounds.height - 28) / 2), width: 28, height: 28)
        var rightEdge = bounds.width - 12
        if !pill.isHidden {
            let pillWidth = max(40, ceil(pill.attributedStringValue.size().width) + 12)
            pill.frame = CGRect(x: rightEdge - pillWidth, y: floor((bounds.height - 18) / 2), width: pillWidth, height: 18)
            rightEdge = pill.frame.minX - 6
        }
        if !aiPill.isHidden {
            let aiWidth = max(44, ceil(aiPill.attributedStringValue.size().width) + 12)
            aiPill.frame = CGRect(x: rightEdge - aiWidth, y: floor((bounds.height - 18) / 2), width: aiWidth, height: 18)
            rightEdge = aiPill.frame.minX - 6
        }
        let textX: CGFloat = 49
        let textW = max(20, rightEdge - textX)
        titleLabel.frame = CGRect(x: textX, y: 7, width: textW, height: 17)
        subLabel.frame = CGRect(x: textX, y: 26, width: textW, height: 14)
    }
}

private final class SwitcherPreviewBox: NSView {
    private let plate = NSView()
    private let thumbView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let metaLabel = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "")

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        plate.wantsLayer = true
        plate.layer?.cornerRadius = 12
        plate.layer?.masksToBounds = true
        thumbView.imageScaling = .scaleProportionallyUpOrDown
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        metaLabel.font = .systemFont(ofSize: 11)
        metaLabel.textColor = .secondaryLabelColor
        metaLabel.lineBreakMode = .byTruncatingTail
        hintLabel.font = .systemFont(ofSize: 10.5)
        hintLabel.textColor = .tertiaryLabelColor
        hintLabel.stringValue = "⏎ 切换   ⌘W 关闭   ⌘M 收起   ⌘←/→ 分屏"
        hintLabel.lineBreakMode = .byTruncatingTail
        plate.addSubview(thumbView)
        for v in [plate, titleLabel, metaLabel, hintLabel] as [NSView] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ entry: SwitcherEntry?, image: NSImage?) {
        guard let entry else {
            titleLabel.stringValue = "没有匹配的窗口"
            metaLabel.stringValue = "尝试输入应用名、窗口标题或屏幕名"
            thumbView.image = nil
            needsLayout = true
            return
        }
        titleLabel.stringValue = entry.title
        if let ai = entry.aiActivity, ai.state != .idle {
            metaLabel.stringValue = "\(ai.hoverStatusLine)  ·  \(entry.detail)"
            metaLabel.textColor = ai.state.tintColor
        } else {
            metaLabel.stringValue = entry.detail
            metaLabel.textColor = .secondaryLabelColor
        }
        thumbView.image = image ?? entry.icon
        thumbView.imageScaling = image != nil ? .scaleProportionallyUpOrDown : .scaleNone
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        plate.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(dark ? 0.12 : 0.06).cgColor
        let pad: CGFloat = 14
        let w = max(40, bounds.width - pad * 2)
        let previewH = max(120, bounds.height - 96)
        plate.frame = CGRect(x: pad, y: pad, width: w, height: previewH)
        thumbView.frame = plate.bounds.insetBy(dx: 8, dy: 8)
        titleLabel.frame = CGRect(x: pad, y: plate.frame.maxY + 10, width: w, height: 18)
        metaLabel.frame = CGRect(x: pad, y: titleLabel.frame.maxY + 3, width: w, height: 15)
        hintLabel.frame = CGRect(x: pad, y: bounds.height - 24, width: w, height: 15)
    }
}

@MainActor
final class WindowSwitcher: NSPanel, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    enum Action {
        case activate(UUID)
        case close(UUID)
        case minimize(UUID)
        case arrange(UUID, Placement)
    }

    var onAction: ((Action) -> Void)?
    var reloadEntries: (() -> [SwitcherEntry])?

    private let surface = GlassSurface(radius: 18, flipped: true)
    private let searchField = NSTextField()
    private let searchIcon = NSImageView()
    private let countLabel = NSTextField(labelWithString: "")
    private let divider = NSView()
    private let verticalDivider = NSView()
    private let scroll = NSScrollView()
    private let table = NSTableView()
    private let previewBox = SwitcherPreviewBox()

    private var allEntries: [SwitcherEntry] = []
    private var filtered: [SwitcherEntry] = []
    private var thumbCache: [ThumbnailSource: NSImage] = [:]
    private var thumbTask: Task<Void, Never>?
    private var hoverRow = -1
    private var tracking: NSTrackingArea?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: CGRect(x: 0, y: 0, width: 680, height: 420),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "切换窗口"
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isMovable = false
        isOpaque = false
        backgroundColor = .clear
        animationBehavior = .none
        level = .init(rawValue: NSWindow.Level.floating.rawValue + 3)
        collectionBehavior = [.transient, .ignoresCycle, .moveToActiveSpace, .fullScreenNone]

        surface.frame = CGRect(origin: .zero, size: frame.size)
        contentView = Glass.wrap(surface, radius: 18)

        searchIcon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
        searchIcon.contentTintColor = .secondaryLabelColor

        searchField.isBordered = false
        searchField.isBezeled = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.font = .systemFont(ofSize: 16, weight: .regular)
        searchField.placeholderString = "搜索跨屏窗口、应用或桌面…"
        searchField.delegate = self

        countLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        countLabel.textColor = .tertiaryLabelColor
        countLabel.alignment = .right

        for line in [divider, verticalDivider] {
            line.wantsLayer = true
            line.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor
        }

        let col = NSTableColumn(identifier: .init("window"))
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.headerView = nil
        table.backgroundColor = .clear
        table.rowHeight = 48
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .regular
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked)
        table.doubleAction = #selector(rowClicked)

        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay

        for v in [searchIcon, searchField, countLabel, divider, scroll, verticalDivider, previewBox] as [NSView] {
            surface.addSubview(v)
        }
        layoutViews()
    }

    deinit {
        thumbTask?.cancel()
    }

    func toggle(entries: [SwitcherEntry], on screen: NSScreen?) {
        if isVisible {
            dismiss()
            return
        }
        present(entries: entries, on: screen)
    }

    func present(entries: [SwitcherEntry], on screen: NSScreen?) {
        allEntries = entries
        thumbCache.removeAll()
        searchField.stringValue = ""
        let targetScreen = screen ?? NSScreen.main ?? NSScreen.screens.first
        let visible = targetScreen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let w = min(680, max(440, visible.width - 48))
        let h = min(430, max(280, visible.height - 96))
        let x = floor(visible.midX - w / 2)
        let y = floor(visible.midY - h / 2 + 24)
        setFrame(CGRect(x: x, y: y, width: w, height: h), display: false)
        surface.frame = CGRect(origin: .zero, size: frame.size)
        layoutViews()
        applyFilter()
        installTableTracking()
        invalidateShadow()
        makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        makeFirstResponder(searchField)
    }

    func refreshEntries(_ entries: [SwitcherEntry]) {
        guard isVisible else { return }
        allEntries = entries
        applyFilter(preserveSelection: true)
    }

    func dismiss() {
        thumbTask?.cancel()
        thumbTask = nil
        hoverRow = -1
        if isVisible { orderOut(nil) }
    }

    override func cancelOperation(_ sender: Any?) { dismiss() }

    override func resignKey() {
        super.resignKey()
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isKeyWindow else { return }
                self.dismiss()
            }
        }
    }

    private func layoutViews() {
        let w = surface.bounds.width
        let h = surface.bounds.height
        let headerH: CGFloat = 48
        searchIcon.frame = CGRect(x: 16, y: 15, width: 18, height: 18)
        countLabel.frame = CGRect(x: w - 82, y: 16, width: 66, height: 16)
        searchField.frame = CGRect(x: 42, y: 12, width: max(120, w - 130), height: 24)
        divider.frame = CGRect(x: 12, y: headerH, width: w - 24, height: 1)

        let bodyY = headerH + 1
        let bodyH = max(80, h - bodyY - 8)
        let showPreview = w >= 560
        let listW = showPreview ? floor(w * 0.54) : w - 12
        scroll.frame = CGRect(x: 6, y: bodyY + 4, width: listW - 6, height: bodyH - 4)
        table.tableColumns.first?.width = max(120, scroll.frame.width - 4)
        verticalDivider.isHidden = !showPreview
        previewBox.isHidden = !showPreview
        if showPreview {
            verticalDivider.frame = CGRect(x: listW + 4, y: bodyY + 8, width: 1, height: bodyH - 12)
            previewBox.frame = CGRect(x: listW + 6, y: bodyY, width: w - listW - 10, height: bodyH)
        }
    }

    private func installTableTracking() {
        if let tracking { scroll.removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        scroll.addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = table.convert(event.locationInWindow, from: nil)
        let row = table.row(at: pt)
        if row != hoverRow {
            updateHover(row)
        }
    }

    override func mouseExited(with event: NSEvent) {
        updateHover(-1)
    }

    private func updateHover(_ next: Int) {
        if hoverRow >= 0, hoverRow < table.numberOfRows, let old = table.rowView(atRow: hoverRow, makeIfNecessary: false) as? SwitcherRowView {
            old.hovered = false
        }
        hoverRow = next
        if hoverRow >= 0, hoverRow < table.numberOfRows, let cur = table.rowView(atRow: hoverRow, makeIfNecessary: false) as? SwitcherRowView {
            cur.hovered = true
        }
    }

    private func applyFilter(preserveSelection: Bool = false) {
        let prevID = preserveSelection && table.selectedRow >= 0 && table.selectedRow < filtered.count
            ? filtered[table.selectedRow].id : nil
        filtered = WindowSwitcherFilter.filter(allEntries, query: searchField.stringValue)
        countLabel.stringValue = "\(filtered.count) 扇"
        table.reloadData()
        if !filtered.isEmpty {
            let targetRow = prevID.flatMap { id in filtered.firstIndex { $0.id == id } } ?? 0
            table.selectRowIndexes(IndexSet(integer: targetRow), byExtendingSelection: false)
            table.scrollRowToVisible(targetRow)
        }
        updatePreview()
    }

    private var selectedEntry: SwitcherEntry? {
        let row = table.selectedRow
        guard row >= 0, row < filtered.count else { return nil }
        return filtered[row]
    }

    private func updatePreview() {
        thumbTask?.cancel()
        thumbTask = nil
        guard let entry = selectedEntry else {
            previewBox.show(nil, image: nil)
            return
        }
        if let src = entry.thumbnail, let cached = thumbCache[src] {
            previewBox.show(entry, image: cached)
            return
        }
        previewBox.show(entry, image: nil)
        guard let src = entry.thumbnail else { return }
        thumbTask = Task { [weak self] in
            await GroupThumbnails.load([src]) { source, cgImage in
                guard let self, !Task.isCancelled else { return }
                let img = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
                self.thumbCache[source] = img
                if self.selectedEntry?.thumbnail == source {
                    self.previewBox.show(entry, image: img)
                }
            }
        }
    }

    @objc private func rowClicked() {
        guard let entry = selectedEntry else { return }
        dismiss()
        onAction?(.activate(entry.id))
    }

    private func moveSelection(_ delta: Int) {
        guard !filtered.isEmpty else { return }
        let current = table.selectedRow
        let next = current < 0 ? 0 : (current + delta + filtered.count) % filtered.count
        table.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        table.scrollRowToVisible(next)
        updatePreview()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if mods == .command, let entry = selectedEntry {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "w":
                onAction?(.close(entry.id))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                    if let updated = self?.reloadEntries?() { self?.refreshEntries(updated) }
                }
                return true
            case "m":
                onAction?(.minimize(entry.id))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                    if let updated = self?.reloadEntries?() { self?.refreshEntries(updated) }
                }
                return true
            default:
                if event.keyCode == 123 { // ⌘←
                    dismiss()
                    onAction?(.arrange(entry.id, .left))
                    return true
                }
                if event.keyCode == 124 { // ⌘→
                    dismiss()
                    onAction?(.arrange(entry.id, .right))
                    return true
                }
            }
        }
        if mods == .control {
            if event.charactersIgnoringModifiers?.lowercased() == "n" { moveSelection(1); return true }
            if event.charactersIgnoringModifiers?.lowercased() == "p" { moveSelection(-1); return true }
        }
        return super.performKeyEquivalent(with: event)
    }

    // MARK: - NSTextFieldDelegate

    func controlTextDidChange(_ obj: Notification) {
        applyFilter()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertTab(_:)):
            moveSelection(1)
            return true
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.insertBacktab(_:)):
            moveSelection(-1)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            rowClicked()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            dismiss()
            return true
        default:
            return false
        }
    }

    // MARK: - NSTableViewDataSource & Delegate

    func numberOfRows(in tableView: NSTableView) -> Int { filtered.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        SwitcherRowView()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = (tableView.makeView(withIdentifier: SwitcherCellView.reuse, owner: nil) as? SwitcherCellView)
            ?? SwitcherCellView()
        cell.configure(filtered[row])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updatePreview()
    }
}
