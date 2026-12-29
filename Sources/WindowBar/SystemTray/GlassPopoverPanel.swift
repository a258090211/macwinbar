import Cocoa
import SwiftUI

enum GlassAppearanceMode: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "暗夜玻璃"
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

/// Global glass panel appearance & transparency settings for SystemTray popovers.
final class GlassMaterialSettings: ObservableObject {
    static let shared = GlassMaterialSettings()
    static let didChangeNotification = Notification.Name("windowbar.tray.glass.transparencyChanged")

    private static let levelKey = "windowbar.tray.glass.transparency.level"
    private static let appearanceKey = "windowbar.tray.glass.appearance.mode"

    @Published var level: Int {
        didSet {
            let clamped = max(0, min(5, level))
            if clamped != level {
                level = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: Self.levelKey)
            NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
        }
    }

    @Published var appearanceMode: GlassAppearanceMode {
        didSet {
            UserDefaults.standard.set(appearanceMode.rawValue, forKey: Self.appearanceKey)
            NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
        }
    }

    static let materials: [NSVisualEffectView.Material] = [
        .contentBackground, // 0: 实色
        .sheet,             // 1: 柔和
        .headerView,        // 2: 轻透
        .menu,              // 3: 标准
        .popover,           // 4: 弹窗磨砂
        .hudWindow          // 5: 极透玻璃
    ]

    static let levelNames: [String] = [
        "实色", "柔和", "轻透", "标准", "弹窗磨砂", "极透玻璃"
    ]

    private init() {
        if UserDefaults.standard.object(forKey: Self.levelKey) != nil {
            self.level = max(0, min(5, UserDefaults.standard.integer(forKey: Self.levelKey)))
        } else {
            self.level = 5
        }
        if let raw = UserDefaults.standard.string(forKey: Self.appearanceKey),
           let mode = GlassAppearanceMode(rawValue: raw) {
            self.appearanceMode = mode
        } else {
            self.appearanceMode = .system
        }
    }

    var effectiveVisualEffectMaterial: NSVisualEffectView.Material {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            return .windowBackground
        }
        return Self.materials[max(0, min(Self.materials.count - 1, level))]
    }

    var levelName: String {
        Self.levelNames[max(0, min(Self.levelNames.count - 1, level))]
    }
}

/// Borderless glass panel anchored above WindowBar's bottom TaskbarPanel.
final class GlassPopoverPanel: NSPanel {
    static let cornerRadius: CGFloat = 18.0
    static var suppressDismiss: Bool = false

    private let childVC: NSViewController
    private let rootView = NSView()
    private let visualEffectView = NSVisualEffectView()
    private let veilView = GlassBackdropVeilView()
    private let contentHost = NSView()
    private var rimView: GlassRimOverlayView?
    private weak var hostPanel: TaskbarPanel?
    private weak var anchorView: NSView?
    private var globalMonitor: Any?
    private var localKeyMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var materialObserver: NSObjectProtocol?
    private var themeObserver: NSObjectProtocol?
    private var accessibilityObserver: NSObjectProtocol?
    private var currentSize = NSSize(width: 320, height: 320)

    private(set) var lastGlobalCloseTime: TimeInterval = 0
    var onClose: (() -> Void)?

    var isShown: Bool { isVisible }
    var currentHost: TaskbarPanel? { hostPanel }

    init(contentViewController: NSViewController) {
        self.childVC = contentViewController
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 320),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .init(rawValue: NSWindow.Level.floating.rawValue + 1)
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]

        setupFixedHierarchy()
        updateBackdrop()
        observeMaterialChanges()
    }

    deinit {
        if let obs = materialObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = themeObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = accessibilityObserver { NSWorkspace.shared.notificationCenter.removeObserver(obs) }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        closePanel()
    }

    private func setupFixedHierarchy() {
        let bounds = NSRect(origin: .zero, size: currentSize)

        rootView.frame = bounds
        rootView.autoresizingMask = [.width, .height]
        rootView.wantsLayer = true
        rootView.layer?.backgroundColor = NSColor.clear.cgColor
        rootView.layer?.cornerRadius = Self.cornerRadius
        rootView.layer?.cornerCurve = .continuous
        rootView.layer?.masksToBounds = true

        visualEffectView.frame = bounds
        visualEffectView.autoresizingMask = [.width, .height]
        visualEffectView.blendingMode = .behindWindow
        visualEffectView.state = .active
        visualEffectView.wantsLayer = true
        rootView.addSubview(visualEffectView)

        veilView.frame = bounds
        veilView.autoresizingMask = [.width, .height]
        rootView.addSubview(veilView)

        contentHost.frame = bounds
        contentHost.autoresizingMask = [.width, .height]
        contentHost.wantsLayer = true
        contentHost.layer?.backgroundColor = NSColor.clear.cgColor

        let childView = childVC.view
        childView.translatesAutoresizingMaskIntoConstraints = true
        childView.autoresizingMask = [.width, .height]
        childView.frame = contentHost.bounds
        contentHost.addSubview(childView)
        rootView.addSubview(contentHost)

        let rim = GlassRimOverlayView(frame: bounds, cornerRadius: Self.cornerRadius)
        rim.autoresizingMask = [.width, .height]
        rootView.addSubview(rim)
        rimView = rim

        contentView = rootView
    }

    private func updateBackdrop() {
        let palette = ThemeManager.shared.palette
        appearance = palette.id.nsAppearance
        visualEffectView.isHidden = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rootView.layer?.cornerRadius = palette.popoverRadius
        rootView.layer?.cornerCurve = .continuous
        rootView.layer?.backgroundColor = palette.nsBase.cgColor
        rootView.layer?.borderColor = palette.nsBorder.cgColor
        rootView.layer?.borderWidth = 1.0
        CATransaction.commit()
        veilView.isHidden = true
        rimView?.cornerRadius = palette.popoverRadius
        rimView?.isLiquidGlass = false
        rimView?.isSolid = true
        rimView?.needsDisplay = true
        invalidateShadow()
    }

    private func observeMaterialChanges() {
        materialObserver = NotificationCenter.default.addObserver(
            forName: GlassMaterialSettings.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.updateBackdrop()
        }
        themeObserver = NotificationCenter.default.addObserver(
            forName: ThemeManager.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.updateBackdrop()
        }
        accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.updateBackdrop()
        }
    }

    /// Show panel anchored above WindowBar's bottom TaskbarPanel.
    func show(above panel: TaskbarPanel, anchor: NSView, size: NSSize) {
        hostPanel?.setLauncher(self, visible: false)
        hostPanel = panel
        anchorView = anchor
        panel.setLauncher(self, visible: true)

        let targetFrame = anchoredFrame(above: panel, anchor: anchor, size: size)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        if reduceMotion {
            setFrame(targetFrame, display: true)
            syncChildFrame(size: targetFrame.size)
            invalidateShadow()
            alphaValue = 1
            orderFrontRegardless()
            makeKey()
            invalidateShadow()
        } else {
            var startFrame = targetFrame
            startFrame.origin.y -= 5
            setFrame(startFrame, display: true)
            syncChildFrame(size: targetFrame.size)
            invalidateShadow()

            alphaValue = 0
            orderFrontRegardless()
            makeKey()
            invalidateShadow()

            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.3, 1.0)
                animator().alphaValue = 1
                animator().setFrame(targetFrame, display: true)
            }
        }

        installDismissMonitors()
    }

    func updateSize(_ newSize: NSSize, animated: Bool = false) {
        guard isVisible, let panel = hostPanel, let anchor = anchorView else {
            setContentSize(newSize)
            syncChildFrame(size: newSize)
            return
        }
        let targetFrame = anchoredFrame(above: panel, anchor: anchor, size: newSize)
        let changed = abs(frame.width - targetFrame.width) > 0.5
            || abs(frame.height - targetFrame.height) > 0.5
            || abs(frame.origin.x - targetFrame.origin.x) > 0.5
            || abs(frame.origin.y - targetFrame.origin.y) > 0.5
        guard changed else { return }

        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                ctx.allowsImplicitAnimation = true
                self.animator().setFrame(targetFrame, display: true)
            }, completionHandler: { [weak self] in
                guard let self else { return }
                self.syncChildFrame(size: targetFrame.size)
                self.invalidateShadow()
            })
        } else {
            setFrame(targetFrame, display: true)
            syncChildFrame(size: targetFrame.size)
            invalidateShadow()
        }
    }

    func closePanel() {
        removeDismissMonitors()
        hostPanel?.setLauncher(self, visible: false)
        hostPanel = nil
        guard isVisible else { return }
        orderOut(nil)
        onClose?()
    }

    private func syncChildFrame(size: NSSize) {
        currentSize = size
        let bounds = NSRect(origin: .zero, size: size)
        rootView.frame = bounds
        visualEffectView.frame = bounds
        veilView.frame = bounds
        contentHost.frame = bounds
        childVC.view.frame = bounds
        rimView?.frame = bounds
    }

    private func anchoredFrame(above panel: TaskbarPanel, anchor: NSView, size: NSSize) -> NSRect {
        let gap: CGFloat = 10.0
        let screenMargin: CGFloat = 8.0
        let visible = panel.display.visible
        let anchorWindow = anchor.window ?? panel

        let maxAvailHeight = max(200, visible.maxY - (anchorWindow.frame.maxY + gap) - screenMargin)
        let clampedHeight = min(size.height, maxAvailHeight)
        let clampedWidth = min(size.width, visible.width - screenMargin * 2)

        let btnInWin = anchor.convert(anchor.bounds, to: nil)
        let anchorScreen = anchorWindow.convertToScreen(btnInWin)

        var x = round(anchorScreen.midX - clampedWidth / 2)
        x = max(visible.minX + screenMargin, min(x, visible.maxX - clampedWidth - screenMargin))

        let y = round(anchorWindow.frame.maxY + gap)
        return NSRect(x: x, y: y, width: clampedWidth, height: clampedHeight)
    }

    private func installDismissMonitors() {
        removeDismissMonitors()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, self.isVisible else { return }
            self.globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                guard let self, !Self.suppressDismiss else { return }
                let loc = NSEvent.mouseLocation
                if self.frame.contains(loc) { return }
                if let host = self.hostPanel, host.frame.contains(loc) { return }
                if let anchorWin = self.anchorView?.window, anchorWin.frame.contains(loc) { return }
                self.lastGlobalCloseTime = ProcessInfo.processInfo.systemUptime
                self.closePanel()
            }
            self.localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
                if event.keyCode == 53, let self, self.isVisible {
                    self.closePanel()
                    return nil
                }
                return event
            }
            self.resignObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification,
                object: self,
                queue: .main
            ) { [weak self] _ in
                guard let self, !Self.suppressDismiss else { return }
                let loc = NSEvent.mouseLocation
                if let host = self.hostPanel, host.frame.contains(loc) { return }
                if let anchorWin = self.anchorView?.window, anchorWin.frame.contains(loc) { return }
                self.closePanel()
            }
        }
    }

    private func removeDismissMonitors() {
        if let m = globalMonitor {
            NSEvent.removeMonitor(m)
            globalMonitor = nil
        }
        if let m = localKeyMonitor {
            NSEvent.removeMonitor(m)
            localKeyMonitor = nil
        }
        if let obs = resignObserver {
            NotificationCenter.default.removeObserver(obs)
            resignObserver = nil
        }
    }
}

/// Solid matte theme backdrop driven by `ThemeManager.shared.palette`.
private final class GlassBackdropVeilView: NSView {
    var level: Int = 5

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        ThemeManager.shared.palette.nsBase.setFill()
        bounds.fill()
    }
}

/// Crisp 1px theme border + subtle top inner bevel for matte popovers.
private final class GlassRimOverlayView: NSView {
    var cornerRadius: CGFloat
    var isLiquidGlass: Bool = false
    var isSolid: Bool = true

    init(frame: NSRect, cornerRadius: CGFloat) {
        self.cornerRadius = cornerRadius
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let p = ThemeManager.shared.palette
        // Outer 1px border is rendered by rootView.layer with continuous cornerCurve so fill & border match identically.
        if p.isDark {
            let topInset = bounds.insetBy(dx: cornerRadius, dy: 1.25)
            if topInset.width > 4 {
                let bevel = NSBezierPath()
                bevel.move(to: NSPoint(x: topInset.minX, y: bounds.maxY - 1.25))
                bevel.line(to: NSPoint(x: topInset.maxX, y: bounds.maxY - 1.25))
                bevel.lineWidth = 0.75
                NSColor.white.withAlphaComponent(0.08).setStroke()
                bevel.stroke()
            }
        }
    }
}

struct GlobalGlassBackgroundView: View {
    var cornerRadius: CGFloat = GlassPopoverPanel.cornerRadius
    @ObservedObject private var settings = GlassMaterialSettings.shared

    var body: some View {
        GlobalGlassBackdropRepresentable(
            cornerRadius: cornerRadius,
            level: settings.level,
            appearanceMode: settings.appearanceMode
        )
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

private struct GlobalGlassBackdropRepresentable: NSViewRepresentable {
    let cornerRadius: CGFloat
    let level: Int
    let appearanceMode: GlassAppearanceMode

    func makeNSView(context: Context) -> NSVisualEffectView {
        let fx = NSVisualEffectView()
        fx.blendingMode = .behindWindow
        fx.state = .active
        fx.wantsLayer = true
        fx.material = GlassMaterialSettings.shared.effectiveVisualEffectMaterial
        return fx
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.window?.appearance = appearanceMode.nsAppearance
        nsView.appearance = appearanceMode.nsAppearance
        nsView.material = GlassMaterialSettings.shared.effectiveVisualEffectMaterial
    }
}
