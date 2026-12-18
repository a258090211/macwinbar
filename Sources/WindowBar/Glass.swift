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

    static var supportsDock: Bool { writer != nil }
    static var useDock: Bool {
        supportsDock && !accessible && !UserDefaults.standard.bool(forKey: "standardGlass")
    }

    static func drawSurface(in rect: CGRect, radius: CGFloat, titles: Bool = false, native: Bool = false) {
        if native && !accessible { return }  // The material supplies the rim and the tint.
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        if accessible {
            NSColor.windowBackgroundColor.setFill()
            path.fill()
            NSColor.labelColor.withAlphaComponent(0.65).setStroke()
            path.lineWidth = 2
            path.stroke()
            return
        }
        let dark = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let shade = dark ? NSColor.black : NSColor.white
        shade.withAlphaComponent(titles ? 0.20 : 0.075).setFill()
        path.fill()
        let pixel = 1 / max(1, NSGraphicsContext.current?.cgContext.ctm.a ?? 1)
        // Two narrow highlights. The opposing corners stay bright even on a short bar.
        for (n, strength) in [0.62, 0.24].enumerated() {
            let offset = CGFloat(n) * pixel
            let rim = NSBezierPath(roundedRect: rect.insetBy(dx: offset, dy: offset),
                                   xRadius: radius - offset, yRadius: radius - offset)
            let inside = offset + pixel
            rim.append(NSBezierPath(roundedRect: rect.insetBy(dx: inside, dy: inside),
                                    xRadius: radius - inside, yRadius: radius - inside))
            rim.windingRule = .evenOdd
            let colors = [1.0, 0.34, 0.20, 0.38, 0.92].map { NSColor.white.withAlphaComponent(strength * $0) }
            NSGradient(colors: colors)?.draw(in: rim, angle: -32)
        }
    }

    static func radius(_ value: CGFloat, on view: NSView) {
        if #available(macOS 26.0, *), let host = view as? StripGlassHost {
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
        strip?.nativeGlass = false
        if #available(macOS 26.0, *) {
            let glass = TaskGlass(frame: content.bounds)
            glass.cornerRadius = radius
            if let strip, useDock, let writer {
                // Use the un-tinted system plate behind the controls. A title's
                // own glass should not be a child of the plate it samples.
                glass.contentView = NSView(frame: content.bounds)
                writer(glass, variant, 3)
                glass.adjustOptics = true
                strip.nativeGlass = true
                return StripGlassHost(strip: strip, plate: glass)
            }
            glass.style = strip == nil ? .regular : .clear
            glass.contentView = content
            guard strip == nil else { return glass }
            return GlassShell(glass: glass, radius: radius)
        }
        let blur = NSVisualEffectView(frame: content.bounds)
        blur.material = strip == nil ? .popover : .menu
        blur.state = .active
        blur.blendingMode = .behindWindow
        clip(blur, radius: radius)
        blur.addSubview(content)
        return blur
    }
}
