import Cocoa
import SwiftUI

// MARK: - Automatic Panel Height Measurement

private struct PanelMeasuredHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

extension View {
    /// Measures the view's exact laid-out height on every SwiftUI layout pass and reports changes.
    /// Prevents top/bottom clipping when tabs, drawers, or async lists change height dynamically.
    func onPanelHeightChange(_ onChange: @escaping (CGFloat) -> Void) -> some View {
        self
            .background(
                GeometryReader { geo in
                    Color.clear.preference(key: PanelMeasuredHeightKey.self, value: geo.size.height)
                }
            )
            .onPreferenceChange(PanelMeasuredHeightKey.self) { height in
                guard height > 1 else { return }
                let rounded = ceil(height)
                DispatchQueue.main.async {
                    onChange(rounded)
                }
            }
    }
}

// MARK: - Restrained Status Trio Palette

/// Desaturated, cohesive macOS glass palette inspired by Status Trio:
/// 90% monochrome translucent glass + muted semantic accents only where meaning demands it.
enum PanelPalette {
    /// Luminous emerald-sage (CPU / charging / healthy)
    static let sageGreen = Color(nsColor: nsSageGreen)
    /// Luminous glacial cyan (MEM / GPU / data)
    static let steelBlue = Color(nsColor: nsCyan)
    /// Refined warm amber (warning / manual fan / disk)
    static let warmAmber = Color(nsColor: nsWarmAmber)
    /// Clean cool silver-slate (neutral hardware track)
    static let neutralSilver = Color(red: 0.62, green: 0.68, blue: 0.76)
    /// Crisp coral red for critical load / low battery
    static let softRed = Color(nsColor: nsSoftRed)

    /// Brand primary foreground/stroke accent (Glacial Cyan-Blue, independent of macOS theme color)
    static let nsInk = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return dark
            ? NSColor(srgbRed: 0.30, green: 0.76, blue: 1.00, alpha: 1.0)  // #4CC2FF luminous glacial cyan
            : NSColor(srgbRed: 0.055, green: 0.47, blue: 0.835, alpha: 1.0) // #0E78D5 crisp cerulean
    }

    /// Brand solid-fill surface (slightly deeper in dark mode so pure white text pops cleanly)
    static let nsInkFill = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return dark
            ? NSColor(srgbRed: 0.14, green: 0.55, blue: 0.94, alpha: 1.0)  // #248CF0
            : NSColor(srgbRed: 0.055, green: 0.47, blue: 0.835, alpha: 1.0) // #0E78D5
    }

    /// Crisp white foreground drawn on top of solid `ink` / `inkFill` pills & circles
    static let nsInkContrast = NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)

    /// Curated adaptive instrument colors for taskbar hardware gauges
    static let nsSageGreen = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return dark
            ? NSColor(srgbRed: 0.29, green: 0.87, blue: 0.50, alpha: 1.0)  // #4ADE80
            : NSColor(srgbRed: 0.07, green: 0.54, blue: 0.28, alpha: 1.0)  // #128A47 crisp emerald on light glass
    }
    static let nsCyan = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return dark
            ? NSColor(srgbRed: 0.22, green: 0.74, blue: 0.97, alpha: 1.0)  // #38BDF8
            : NSColor(srgbRed: 0.05, green: 0.53, blue: 0.83, alpha: 1.0)  // #0D87D4
    }
    static let nsTeal = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return dark
            ? NSColor(srgbRed: 0.18, green: 0.83, blue: 0.75, alpha: 1.0)  // #2DD4BF
            : NSColor(srgbRed: 0.05, green: 0.58, blue: 0.53, alpha: 1.0)  // #0D9488
    }
    static let nsViolet = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return dark
            ? NSColor(srgbRed: 0.65, green: 0.55, blue: 0.98, alpha: 1.0)  // #A78BFA
            : NSColor(srgbRed: 0.49, green: 0.23, blue: 0.93, alpha: 1.0)  // #7C3AED
    }
    static let nsWarmAmber = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return dark
            ? NSColor(srgbRed: 0.98, green: 0.75, blue: 0.14, alpha: 1.0)  // #FBBF24
            : NSColor(srgbRed: 0.85, green: 0.47, blue: 0.02, alpha: 1.0)  // #D97706
    }
    static let nsSoftRed = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return dark
            ? NSColor(srgbRed: 0.96, green: 0.36, blue: 0.40, alpha: 1.0)  // #F55C66
            : NSColor(srgbRed: 0.86, green: 0.21, blue: 0.27, alpha: 1.0)  // #DC3545
    }

    /// Primary WindowBar brand accent (never uses macOS system theme color)
    static let ink = Color(nsColor: nsInk)
    /// Solid fill variant of brand accent (for pills, circles, badges with white text)
    static let inkFill = Color(nsColor: nsInkFill)
    /// High-contrast white foreground on solid `ink` / `inkFill` fills
    static let inkContrast = Color(nsColor: nsInkContrast)
    /// Unified brand active accent token
    static let activeAccent: Color = ink
}

// MARK: - Panel Card Surface Strategy

enum PanelCardSurfaceMode: Equatable {
    case glass
    case material
    case solid

    static func current(level: Int = GlassMaterialSettings.shared.level) -> PanelCardSurfaceMode {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency || level <= 0 {
            return .solid
        }
        return level >= 4 ? .glass : .material
    }
}

enum PanelMetrics {
    static let panelPadding: CGFloat = 12
    static let sectionSpacing: CGFloat = 10
    static let gridSpacing: CGFloat = 6
    static let cardCorner: CGFloat = 11
    static let tileCorner: CGFloat = 10
    static let pillCorner: CGFloat = 6
    static let hoverFadeDuration: Double = 0.12
}

struct PanelCardSurfaceModifier: ViewModifier {
    var tint: Color = .clear
    var isActive: Bool = false
    var isNeutralActive: Bool = false
    var cornerRadius: CGFloat = PanelMetrics.cardCorner
    var isHovered: Bool = false

    @ObservedObject private var glassSettings = GlassMaterialSettings.shared
    @Environment(\.colorScheme) private var scheme

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    private var mode: PanelCardSurfaceMode {
        PanelCardSurfaceMode.current(level: glassSettings.level)
    }

    func body(content: Content) -> some View {
        content
            .background(shape.fill(fillColor))
            .overlay {
                shape.strokeBorder(borderColor, lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
    }

    private var fillColor: Color {
        let dark = (scheme == .dark)

        if isNeutralActive {
            switch mode {
            case .glass:
                return dark
                    ? Color.white.opacity(isHovered ? 0.26 : 0.20)
                    : Color.white.opacity(isHovered ? 0.72 : 0.60)
            case .material:
                return dark
                    ? Color.white.opacity(isHovered ? 0.22 : 0.17)
                    : Color.black.opacity(isHovered ? 0.14 : 0.10)
            case .solid:
                return dark
                    ? Color.white.opacity(isHovered ? 0.20 : 0.15)
                    : Color.black.opacity(isHovered ? 0.13 : 0.09)
            }
        }

        if isActive && tint != .clear {
            switch mode {
            case .glass:
                return tint.opacity(isHovered ? (dark ? 0.36 : 0.28) : (dark ? 0.28 : 0.22))
            case .material:
                return tint.opacity(isHovered ? (dark ? 0.30 : 0.24) : (dark ? 0.24 : 0.18))
            case .solid:
                return tint.opacity(isHovered ? (dark ? 0.32 : 0.24) : (dark ? 0.26 : 0.18))
            }
        }

        switch mode {
        case .glass:
            return dark
                ? Color.white.opacity(isHovered ? 0.12 : 0.078)
                : Color.white.opacity(isHovered ? 0.86 : 0.74)
        case .material:
            return dark
                ? Color.white.opacity(isHovered ? 0.11 : 0.068)
                : Color.white.opacity(isHovered ? 0.78 : 0.64)
        case .solid:
            if dark {
                return isHovered
                    ? Color(red: 0x32 / 255.0, green: 0x35 / 255.0, blue: 0x3A / 255.0)
                    : Color(red: 0x29 / 255.0, green: 0x2B / 255.0, blue: 0x2F / 255.0)
            } else {
                return isHovered
                    ? Color(red: 0xE9 / 255.0, green: 0xEB / 255.0, blue: 0xEF / 255.0)
                    : Color(red: 0xF2 / 255.0, green: 0xF3 / 255.0, blue: 0xF5 / 255.0)
            }
        }
    }

    private var borderColor: Color {
        let dark = (scheme == .dark)
        if isNeutralActive {
            return dark ? Color.white.opacity(0.24) : Color.black.opacity(0.12)
        }
        if isActive && tint != .clear {
            return tint.opacity(dark ? 0.42 : 0.34)
        }
        switch mode {
        case .glass:
            return dark
                ? Color.white.opacity(isHovered ? 0.18 : 0.11)
                : Color.black.opacity(isHovered ? 0.11 : 0.07)
        case .material:
            return Color.primary.opacity(isHovered ? 0.13 : 0.08)
        case .solid:
            return dark
                ? Color(red: 0x39 / 255.0, green: 0x3C / 255.0, blue: 0x42 / 255.0)
                : Color(red: 0xDF / 255.0, green: 0xE2 / 255.0, blue: 0xE6 / 255.0)
        }
    }
}

extension View {
    func panelCardSurface(
        tint: Color = .clear,
        isActive: Bool = false,
        isNeutralActive: Bool = false,
        cornerRadius: CGFloat = PanelMetrics.cardCorner,
        isHovered: Bool = false
    ) -> some View {
        modifier(PanelCardSurfaceModifier(
            tint: tint,
            isActive: isActive,
            isNeutralActive: isNeutralActive,
            cornerRadius: cornerRadius,
            isHovered: isHovered
        ))
    }
}

/// Delicate horizontal hairline separating logical sections on the glass canvas (no box-in-box clutter).
struct PanelSectionDivider: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Rectangle()
            .fill(scheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.08))
            .frame(height: 0.75)
    }
}

// MARK: - Shared Hover & Press Feedback

struct PanelHoverHighlightModifier: ViewModifier {
    var cornerRadius: CGFloat = 7
    var washInset: CGFloat = 3

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.primary.opacity(isHovering && isEnabled ? 0.085 : 0))
                    .padding(-washInset)
                    .allowsHitTesting(false)
            }
            .onHover { inside in
                isHovering = inside
            }
            .animation(
                reduceMotion ? nil : .easeOut(duration: PanelMetrics.hoverFadeDuration),
                value: isHovering
            )
    }
}

struct PanelHoverButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 7
    var washInset: CGFloat = 3

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed && isEnabled ? 0.65 : 1.0)
            .modifier(PanelHoverHighlightModifier(cornerRadius: cornerRadius, washInset: washInset))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

struct PanelInteractiveSurfaceButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = PanelMetrics.cardCorner

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.primary.opacity(isHovering && isEnabled ? 0.05 : 0))
                    .allowsHitTesting(false)
            }
            .opacity(configuration.isPressed && isEnabled ? 0.76 : 1.0)
            .scaleEffect(configuration.isPressed && isEnabled && !reduceMotion ? 0.98 : 1.0)
            .onHover { inside in
                isHovering = inside
            }
            .animation(reduceMotion ? nil : .easeOut(duration: PanelMetrics.hoverFadeDuration), value: isHovering)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

extension View {
    func panelHoverHighlight(cornerRadius: CGFloat = 7, washInset: CGFloat = 3) -> some View {
        modifier(PanelHoverHighlightModifier(cornerRadius: cornerRadius, washInset: washInset))
    }
}

extension ButtonStyle where Self == PanelHoverButtonStyle {
    static var panelHover: PanelHoverButtonStyle { PanelHoverButtonStyle() }

    static func panelHover(cornerRadius: CGFloat = 7, washInset: CGFloat = 3) -> PanelHoverButtonStyle {
        PanelHoverButtonStyle(cornerRadius: cornerRadius, washInset: washInset)
    }
}

// MARK: - Status Trio Pure-White Level Slider (Capsule + Slim Variants)

enum PanelSliderVariant {
    /// Full 15pt white capsule with optional inline label inside the bar (Status Trio brightness bar)
    case capsule
    /// Sleek 4pt white bar with subtle hover knob (Status Trio volume / fine-tune bar)
    case slim
}

struct PanelCapsuleSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double? = nil
    var variant: PanelSliderVariant = .capsule
    var inlineTitle: String? = nil
    var tint: Color? = nil
    var isDisabled: Bool = false
    var onEditingChanged: (Bool) -> Void = { _ in }

    @State private var isHovering = false
    @State private var isDragging = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var glassSettings = GlassMaterialSettings.shared

    private var fraction: Double {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        return min(1.0, max(0.0, (value - range.lowerBound) / span))
    }

    private var barHeight: CGFloat {
        variant == .capsule ? 15 : 4
    }

    private var controlHeight: CGFloat {
        variant == .capsule ? 18 : 16
    }

    private var trackColor: Color {
        let mode = PanelCardSurfaceMode.current(level: glassSettings.level)
        if mode == .solid {
            return scheme == .dark
                ? Color(red: 0x41 / 255.0, green: 0x44 / 255.0, blue: 0x4A / 255.0)
                : Color(red: 0xDD / 255.0, green: 0xE0 / 255.0, blue: 0xE4 / 255.0)
        }
        return scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.12)
    }

    private var fillColor: Color {
        if let tint {
            return isDisabled ? tint.opacity(0.45) : tint.opacity(0.92)
        }
        if scheme == .dark {
            return Color.white.opacity(isDisabled ? 0.45 : 0.94)
        } else {
            return variant == .capsule
                ? Color.white.opacity(isDisabled ? 0.55 : 0.96)
                : Color.primary.opacity(isDisabled ? 0.35 : 0.78)
        }
    }

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let fillW = max(variant == .capsule ? barHeight : 4, w * CGFloat(fraction))
            let showKnob = (isHovering || isDragging) && !isDisabled

            ZStack(alignment: .leading) {
                // Track groove
                Capsule(style: .continuous)
                    .fill(trackColor)
                    .frame(height: barHeight)

                // Pure white (or tinted) fill bar
                Capsule(style: .continuous)
                    .fill(fillColor)
                    .frame(width: min(w, fillW), height: barHeight)
                    .shadow(
                        color: scheme == .light && variant == .capsule ? Color.black.opacity(0.10) : .clear,
                        radius: 1.5, x: 0, y: 0.5
                    )

                // Inline label inside the capsule (just like Status Trio's "XV272U" inside brightness bar)
                if variant == .capsule, let title = inlineTitle, !title.isEmpty {
                    let overFill = fraction >= 0.26
                    Text(title)
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundColor(
                            overFill
                                ? Color.black.opacity(0.72)
                                : (scheme == .dark ? Color.white.opacity(0.75) : Color.black.opacity(0.55))
                        )
                        .lineLimit(1)
                        .padding(.leading, 8)
                        .padding(.trailing, 8)
                        .allowsHitTesting(false)
                }

                // Subtle pill knob only on hover/drag (for slim bar or active dragging)
                if variant == .slim {
                    let knobW: CGFloat = showKnob ? 14 : 10
                    let knobH: CGFloat = showKnob ? 11 : 8
                    let knobX = max(0, min(w - knobW, w * CGFloat(fraction) - knobW / 2))
                    Capsule(style: .continuous)
                        .fill(Color.white)
                        .shadow(color: Color.black.opacity(0.22), radius: 2, x: 0, y: 0.5)
                        .frame(width: knobW, height: knobH)
                        .offset(x: knobX)
                        .opacity(showKnob ? 1.0 : 0.0)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: w, height: controlHeight)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        guard !isDisabled else { return }
                        if !isDragging {
                            isDragging = true
                            onEditingChanged(true)
                        }
                        updateValue(at: gesture.location.x, width: w)
                    }
                    .onEnded { gesture in
                        guard !isDisabled else { return }
                        updateValue(at: gesture.location.x, width: w)
                        isDragging = false
                        onEditingChanged(false)
                    }
            )
            .onHover { inside in
                isHovering = inside
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovering)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: isDragging)
        }
        .frame(height: controlHeight)
        .opacity(isDisabled ? 0.55 : 1.0)
    }

    private func updateValue(at x: CGFloat, width: CGFloat) {
        let ratio = min(1.0, max(0.0, Double(x / max(1, width))))
        var raw = range.lowerBound + ratio * (range.upperBound - range.lowerBound)
        if let step, step > 0 {
            raw = (raw / step).rounded() * step
        }
        let clamped = min(range.upperBound, max(range.lowerBound, raw))
        if abs(clamped - value) > 0.0001 {
            value = clamped
        }
    }
}

// MARK: - Monochrome / Calm Active Pill Button

struct PanelPillButton: View {
    let title: String
    var icon: String? = nil
    var isActive: Bool = false
    var tint: Color? = nil
    var fontSize: CGFloat = 10.5
    var horizontalPadding: CGFloat = 7
    var verticalPadding: CGFloat = 3
    var expandWidth: Bool = false
    var action: () -> Void

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = (scheme == .dark)
        let activeFill: Color = {
            let effectiveTint = tint ?? PanelPalette.ink
            return effectiveTint.opacity(dark ? 0.24 : 0.14)
        }()
        let activeForeground: Color = {
            let effectiveTint = tint ?? PanelPalette.ink
            return dark ? Color.white : effectiveTint
        }()

        Button(action: action) {
            HStack(spacing: 3.5) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: fontSize - 0.5, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: fontSize, weight: isActive ? .semibold : .medium))
                    .lineLimit(1)
            }
            .frame(maxWidth: expandWidth ? .infinity : nil)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background(
                RoundedRectangle(cornerRadius: PanelMetrics.pillCorner, style: .continuous)
                    .fill(isActive ? activeFill : (dark ? Color.white.opacity(0.08) : Color.white.opacity(0.58)))
            )
            .overlay {
                RoundedRectangle(cornerRadius: PanelMetrics.pillCorner, style: .continuous)
                    .strokeBorder(
                        isActive
                            ? (tint ?? PanelPalette.ink).opacity(dark ? 0.40 : 0.30)
                            : (dark ? Color.white.opacity(0.08) : Color.black.opacity(0.08)),
                        lineWidth: 0.75
                    )
            }
            .foregroundColor(isActive ? activeForeground : .secondary)
        }
        .buttonStyle(PanelInteractiveSurfaceButtonStyle(cornerRadius: PanelMetrics.pillCorner))
    }
}

// MARK: - Status Trio Open-Bottom Horseshoe Ring Gauge

/// Matches Status Trio's signature 4-ring hardware strip:
/// - 260° open-bottom arc with muted semantic color
/// - Small percentage on top, bold primary reading in center, label tucked into bottom arc opening
struct HardwareMetricRingView: View {
    let label: String
    let topText: String
    let centerText: String
    let progress: Double
    let tint: Color

    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var glassSettings = GlassMaterialSettings.shared
    @State private var isHovering = false

    private var clampedProgress: Double {
        min(1.0, max(0.0, progress))
    }

    private var trackColor: Color {
        let mode = PanelCardSurfaceMode.current(level: glassSettings.level)
        if mode == .solid {
            return scheme == .dark
                ? Color(red: 0x41 / 255.0, green: 0x44 / 255.0, blue: 0x4A / 255.0)
                : Color(red: 0xDD / 255.0, green: 0xE0 / 255.0, blue: 0xE4 / 255.0)
        }
        return Color.primary.opacity(scheme == .dark ? 0.16 : 0.12)
    }

    // 252° arc (0.70 of full circle), centered symmetrically with a 108° opening at the bottom
    private let arcSpan: CGFloat = 0.70
    private let startAngle: Angle = .degrees(144)

    var body: some View {
        ZStack {
            // Background horseshoe track
            Circle()
                .trim(from: 0, to: arcSpan)
                .stroke(
                    trackColor,
                    style: StrokeStyle(lineWidth: 4.0, lineCap: .round)
                )
                .rotationEffect(startAngle)
                .frame(width: 54, height: 54)

            // Active progress arc
            Circle()
                .trim(from: 0, to: max(0.03, CGFloat(clampedProgress) * arcSpan))
                .stroke(
                    tint,
                    style: StrokeStyle(lineWidth: 4.0, lineCap: .round)
                )
                .rotationEffect(startAngle)
                .frame(width: 54, height: 54)
                .animation(.easeOut(duration: 0.35), value: clampedProgress)

            // Top percentage + Center main value + Bottom label inside the arc opening
            VStack(spacing: 1) {
                Text(topText)
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(.primary.opacity(0.82))
                    .lineLimit(1)

                Text(centerText)
                    .font(.system(size: 13.5, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)

                Text(label)
                    .font(.system(size: 8.5, weight: .medium))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .padding(.top, 1)
            }
            .frame(width: 48)
            .offset(y: 2)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 68)
        .panelCardSurface(
            tint: .clear,
            isActive: false,
            cornerRadius: 12,
            isHovered: isHovering
        )
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: PanelMetrics.hoverFadeDuration), value: isHovering)
    }
}

// MARK: - Status Trio Square Quick-Action Tile

/// Matches Status Trio's signature vertical quick-action tile:
/// centered glyph on top, crisp title & subtle status subtitle below.
/// Inactive = neutral frosted glass; Active = calm cyan-blue or frosted white.
struct PanelQuickActionTile: View {
    let icon: String
    let title: String
    let subtitle: String
    var isActive: Bool = false
    var useNeutralActive: Bool = false
    var action: () -> Void

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let activeIconColor: Color = PanelPalette.ink

        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(isActive ? activeIconColor : .primary.opacity(0.74))
                    .frame(height: 18)

                Text(title)
                    .font(.system(size: 10.5, weight: isActive ? .semibold : .medium))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                Text(subtitle)
                    .font(.system(size: 9))
                    .foregroundColor(isActive ? .primary.opacity(0.78) : .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .padding(.horizontal, 4)
            .panelCardSurface(
                tint: useNeutralActive ? .clear : PanelPalette.ink,
                isActive: isActive && !useNeutralActive,
                isNeutralActive: isActive && useNeutralActive,
                cornerRadius: PanelMetrics.tileCorner
            )
        }
        .buttonStyle(PanelInteractiveSurfaceButtonStyle(cornerRadius: PanelMetrics.tileCorner))
    }
}

// MARK: - Level-1 Primary Tab Bar (Sliding Frosted Pill)

struct PanelPrimaryTabItem<T: Hashable>: Identifiable {
    let value: T
    let title: String
    let icon: String
    var id: T { value }
}

struct PanelPrimaryTabBar<T: Hashable>: View {
    let items: [PanelPrimaryTabItem<T>]
    @Binding var selection: T

    @Namespace private var tabNamespace
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered: T?

    var body: some View {
        let dark = (scheme == .dark)

        HStack(spacing: 3) {
            ForEach(items) { item in
                let isSelected = (selection == item.value)
                let isHover = (hovered == item.value)

                Button {
                    guard selection != item.value else { return }
                    selection = item.value
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: item.icon)
                            .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                        Text(item.title)
                            .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)
                    }
                    .foregroundColor(
                        isSelected
                            ? PanelPalette.ink
                            : (isHover ? .primary : .secondary)
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(dark ? PanelPalette.ink.opacity(0.24) : Color.white.opacity(0.92))
                                .shadow(color: dark ? .clear : Color.black.opacity(0.08), radius: 2, x: 0, y: 1)
                                .overlay {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(
                                            dark ? PanelPalette.ink.opacity(0.42) : Color.black.opacity(0.06),
                                            lineWidth: 0.75
                                        )
                                }
                                .matchedGeometryEffect(id: "primaryTabPill", in: tabNamespace)
                        } else if isHover {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.primary.opacity(0.055))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    hovered = inside ? item.value : (hovered == item.value ? nil : hovered)
                }
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                .fill(dark ? Color.white.opacity(0.065) : Color.black.opacity(0.045))
        )
        .overlay {
            RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                .strokeBorder(dark ? Color.white.opacity(0.10) : Color.black.opacity(0.06), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
        .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.86), value: selection)
    }
}

// MARK: - Level-2 Secondary Tab Bar (Lightweight Underline Strip)

struct PanelSecondaryTabItem<T: Hashable>: Identifiable {
    let value: T
    let title: String
    var id: T { value }
}

struct PanelSecondaryTabBar<T: Hashable>: View {
    let items: [PanelSecondaryTabItem<T>]
    @Binding var selection: T

    @Namespace private var underlineNamespace
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered: T?

    var body: some View {
        let dark = (scheme == .dark)

        VStack(spacing: 0) {
            HStack(spacing: 2) {
                ForEach(items) { item in
                    let isSelected = (selection == item.value)
                    let isHover = (hovered == item.value)

                    Button {
                        guard selection != item.value else { return }
                        selection = item.value
                    } label: {
                        VStack(spacing: 5) {
                            Text(item.title)
                                .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                                .foregroundColor(
                                    isSelected
                                        ? PanelPalette.ink
                                        : (isHover ? .primary : .secondary)
                                )
                                .lineLimit(1)

                            ZStack {
                                Color.clear.frame(height: 2)
                                if isSelected {
                                    Capsule(style: .continuous)
                                        .fill(PanelPalette.ink)
                                        .frame(width: 22, height: 2)
                                        .matchedGeometryEffect(id: "secondaryUnderline", in: underlineNamespace)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(isHover && !isSelected ? Color.primary.opacity(0.045) : Color.clear)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { inside in
                        hovered = inside ? item.value : (hovered == item.value ? nil : hovered)
                    }
                }
            }

            Rectangle()
                .fill(dark ? Color.white.opacity(0.08) : Color.black.opacity(0.07))
                .frame(height: 0.75)
        }
        .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.88), value: selection)
    }
}
