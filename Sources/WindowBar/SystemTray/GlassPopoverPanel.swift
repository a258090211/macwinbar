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
        let settings = GlassMaterialSettings.shared
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        appearance = settings.appearanceMode.nsAppearance
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        // In Light mode, `.hudWindow` dims dark backdrops into muddy gray; `.popover` keeps light vibrancy crisp.
        if !reduceTransparency && !isDark && settings.level >= 4 {
            visualEffectView.material = .popover
        } else {
            visualEffectView.material = settings.effectiveVisualEffectMaterial
        }
        veilView.level = reduceTransparency ? 0 : settings.level
        veilView.needsDisplay = true
        rimView?.isLiquidGlass = (!reduceTransparency && settings.level >= 4)
        rimView?.isSolid = (reduceTransparency || settings.level <= 0)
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

/// Adaptive optical luminance veil that prevents light glass from turning muddy gray over dark windows
/// and keeps dark glass deep and crisp over bright backgrounds.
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
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let clamped = max(0, min(5, level))
        let fill: NSColor
        if isDark {
            let alphas: [CGFloat] = [0.96, 0.84, 0.74, 0.64, 0.56, 0.46]
            fill = NSColor(srgbRed: 0.08, green: 0.09, blue: 0.12, alpha: alphas[clamped])
        } else {
            let alphas: [CGFloat] = [0.98, 0.90, 0.84, 0.78, 0.70, 0.62]
            fill = NSColor(srgbRed: 0.955, green: 0.965, blue: 0.985, alpha: alphas[clamped])
        }
        fill.setFill()
        bounds.fill()
    }
}

/// Non-interactive Liquid Glass Fresnel rim border + subtle top curved-glass specular sheen.
private final class GlassRimOverlayView: NSView {
    private let cornerRadius: CGFloat
    var isLiquidGlass: Bool = true
    var isSolid: Bool = false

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
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

        if isLiquidGlass {
            ctx.saveGState()
            let clipPath = CGPath(roundedRect: bounds, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
            ctx.addPath(clipPath)
            ctx.clip()

            let sheenTopAlpha: CGFloat = isDark ? 0.11 : 0.28
            let sheenColors = [
                NSColor.white.withAlphaComponent(sheenTopAlpha).cgColor,
                NSColor.white.withAlphaComponent(0.0).cgColor
            ] as CFArray
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: sheenColors, locations: [0.0, 1.0]) {
                ctx.drawLinearGradient(
                    grad,
                    start: CGPoint(x: bounds.midX, y: bounds.maxY),
                    end: CGPoint(x: bounds.midX, y: bounds.maxY - 34),
                    options: []
                )
            }
            ctx.restoreGState()
        }

        if !isSolid {
            ctx.saveGState()
            let insetRect = bounds.insetBy(dx: 0.75, dy: 0.75)
            let rimPath = CGPath(roundedRect: insetRect, cornerWidth: cornerRadius - 0.75, cornerHeight: cornerRadius - 0.75, transform: nil)
            ctx.addPath(rimPath)
            ctx.setLineWidth(isLiquidGlass ? 1.25 : 1.0)
            ctx.replacePathWithStrokedPath()
            ctx.clip()

            let peakAlpha: CGFloat = isDark ? (isLiquidGlass ? 0.44 : 0.24) : (isLiquidGlass ? 0.88 : 0.65)
            let midAlpha: CGFloat = isDark ? 0.08 : 0.16
            let tailAlpha: CGFloat = isDark ? (isLiquidGlass ? 0.26 : 0.14) : (isLiquidGlass ? 0.58 : 0.35)
            let rimColors = [
                NSColor.white.withAlphaComponent(peakAlpha).cgColor,
                NSColor.white.withAlphaComponent(midAlpha).cgColor,
                NSColor.white.withAlphaComponent(tailAlpha).cgColor
            ] as CFArray
            if let rimGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: rimColors, locations: [0.0, 0.5, 1.0]) {
                ctx.drawLinearGradient(
                    rimGrad,
                    start: CGPoint(x: bounds.minX, y: bounds.maxY),
                    end: CGPoint(x: bounds.maxX, y: bounds.minY),
                    options: []
                )
            }
            ctx.restoreGState()
        }

        let outerPath = NSBezierPath(
            roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
            xRadius: cornerRadius - 0.5,
            yRadius: cornerRadius - 0.5
        )
        outerPath.lineWidth = isSolid ? 1.0 : 0.5
        let outerStroke: NSColor = isSolid
            ? (isDark ? NSColor.white.withAlphaComponent(0.14) : NSColor.black.withAlphaComponent(0.12))
            : (isDark ? NSColor.black.withAlphaComponent(0.32) : NSColor.black.withAlphaComponent(0.11))
        outerStroke.setStroke()
        outerPath.stroke()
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
