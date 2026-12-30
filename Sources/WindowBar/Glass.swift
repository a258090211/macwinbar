import AppKit
import MaterialSupport

@available(macOS 26, *)
private final class TaskGlass: NSGlassEffectView {
    var adjustOptics = false
    private var pending = false
    private var refreshAppearance = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        guard adjustOptics, let window else { return }
        center.addObserver(self, selector: #selector(visibilityChanged(_:)), name: NSWindow.didChangeOcclusionStateNotification,
                           object: window)
        visibilityChanged(nil)
    }

    @objc private func visibilityChanged(_ notification: Notification?) {
        refreshAppearance = true
        refresh()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        visibilityChanged(nil)
    }
    override func setFrameSize(_ size: NSSize) { super.setFrameSize(size); refresh() }
    private func refresh() {
        guard adjustOptics, !pending, window != nil else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                defer { self.pending = false }
                guard self.window != nil else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                if self.refreshAppearance {
                    self.refreshAppearance = false
                    WBRefreshGlassAppearance(self)
                }
                if let layer = self.layer { WBAdjustMaterial(layer) }
                CATransaction.commit()
            }
        }
    }
}

@available(macOS 26, *)
private final class StripGlassHost: NSView {
    let plate: TaskGlass

    init(strip: TaskbarView, plate: TaskGlass) {
        self.plate = plate
        super.init(frame: strip.bounds)
        plate.autoresizingMask = [.width, .height]
        addSubview(plate)
        addSubview(strip)
    }

    required init?(coder: NSCoder) { fatalError() }
}

@available(macOS 26, *)
private final class GlassShell: NSView {
    let glass: TaskGlass

    init(glass: TaskGlass, radius: CGFloat) {
        self.glass = glass
        super.init(frame: glass.frame)
        Glass.clip(self, radius: radius)
        glass.autoresizingMask = [.width, .height]
        addSubview(glass)
    }

    required init?(coder: NSCoder) { fatalError() }
}

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

final class GlassSurface: NSView {
    private let radius: CGFloat
    private let useFlipped: Bool
    override var isFlipped: Bool { useFlipped }

    init(radius: CGFloat, flipped: Bool = false) {
        self.radius = radius
        self.useFlipped = flipped
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard Glass.accessible else { return }
        Glass.drawSurface(in: bounds, radius: radius, native: true)
    }
}

/// Solid matte themed plate replacing blurry liquid glass on bottom islands and popups.
/// Uses CALayer's native background + border + continuous cornerCurve so fill, clip, and 1px border
/// share the exact same subpixel super-ellipse curve with zero corner gap.
final class ThemeMattePlateView: NSView {
    var cornerRadius: CGFloat {
        didSet {
            applyLayerStyle()
        }
    }
    private let topHairline = CALayer()
    private var themeObserver: NSObjectProtocol?

    init(frame: NSRect, radius: CGFloat) {
        self.cornerRadius = radius
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.addSublayer(topHairline)
        applyLayerStyle()
        themeObserver = NotificationCenter.default.addObserver(
            forName: ThemeManager.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.applyLayerStyle()
            self.syncWindowAppearance()
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        topHairline.frame = CGRect(x: 0, y: max(0, bounds.height - 1), width: bounds.width, height: 1)
        CATransaction.commit()
    }

    deinit {
        if let obs = themeObserver { NotificationCenter.default.removeObserver(obs) }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncWindowAppearance()
    }

    private func syncWindowAppearance() {
        let appAppearance = ThemeManager.shared.themeID.nsAppearance
        appearance = appAppearance
        window?.appearance = appAppearance
        func markDirty(_ view: NSView) {
            view.needsDisplay = true
            for sub in view.subviews { markDirty(sub) }
        }
        markDirty(self)
    }

    private func applyLayerStyle() {
        let p = ThemeManager.shared.palette
        appearance = p.id.nsAppearance
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.cornerRadius = cornerRadius
        layer?.backgroundColor = p.nsBase.cgColor
        if cornerRadius > 0 {
            layer?.borderColor = p.nsBorder.cgColor
            layer?.borderWidth = 1.0
            topHairline.isHidden = true
        } else {
            layer?.borderWidth = 0
            topHairline.isHidden = false
            topHairline.backgroundColor = p.nsBorder.cgColor
            topHairline.frame = CGRect(x: 0, y: max(0, bounds.height - 1), width: bounds.width, height: 1)
        }
        CATransaction.commit()
    }
}

enum Glass {
    static let launchpadRadius: CGFloat = 15
    static var accessible: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ||
        NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }

    // A different macOS release can replace or remove this private setter. Validate
    // its complete calling convention before using it, and keep .clear as the baseline.
    private static let variant = NSSelectorFromString("set_variant:")
    private static let writer: (@convention(c) (AnyObject, Selector, Int) -> Void)? = {
        guard #available(macOS 26, *), ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 26,
              let method = class_getInstanceMethod(NSGlassEffectView.self, variant),
              let encoding = method_getTypeEncoding(method), String(cString: encoding) == "v24@0:8q16"
        else { return nil }
        return unsafeBitCast(method_getImplementation(method),
                             to: (@convention(c) (AnyObject, Selector, Int) -> Void).self)
    }()

    static var supportsDock: Bool { false }
    static var useDock: Bool { false }

    static func drawSurface(in rect: CGRect, radius: CGFloat, titles: Bool = false, native: Bool = false) {
        if native { return }
        let p = ThemeManager.shared.palette
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        p.nsBase.setFill()
        path.fill()
        let border = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5),
                                  xRadius: max(0, radius - 0.5), yRadius: max(0, radius - 0.5))
        border.lineWidth = 1.0
        p.nsBorder.setStroke()
        border.stroke()
    }

    static func radius(_ value: CGFloat, on view: NSView) {
        if let plate = view as? ThemeMattePlateView {
            plate.cornerRadius = value
        } else if #available(macOS 26.0, *), let host = view as? StripGlassHost {
            host.plate.cornerRadius = value
        } else if #available(macOS 26.0, *), let shell = view as? GlassShell {
            shell.glass.cornerRadius = value
            shell.layer?.cornerRadius = value
        } else if #available(macOS 26.0, *), let glass = view as? NSGlassEffectView {
            glass.cornerRadius = value
        } else { view.layer?.cornerRadius = value }
    }

    /// The material owns its highlight. Clip the entire stack too, including
    /// hosted preview layers, during frame changes and appearance transitions.
    static func clip(_ view: NSView, radius: CGFloat) {
        view.wantsLayer = true
        view.layer?.cornerRadius = radius
        view.layer?.masksToBounds = true
    }

    static func wrap(_ content: NSView, radius: CGFloat) -> NSView {
        content.autoresizingMask = [.width, .height]
        let strip = content as? TaskbarView
        strip?.nativeGlass = true
        let plate = ThemeMattePlateView(frame: content.bounds, radius: radius)
        content.frame = plate.bounds
        plate.addSubview(content)
        return plate
    }
}
