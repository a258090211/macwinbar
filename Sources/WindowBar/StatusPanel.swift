import AppKit
import CoreAudio
import SwiftUI

@MainActor
private final class StatusPanelModel: ObservableObject {
    @Published var snapshot = SystemStatusSnapshot()
    @Published var showOutputs = false
    var onVolume: (Double) -> Void = { _ in }
    var onToggleMute: () -> Void = {}
    var onSelectOutput: (AudioDeviceID) -> Void = { _ in }
    var onToggleWiFi: (Bool) -> Void = { _ in }
    var onOpenSettings: (String) -> Void = { _ in }
    var onResize: () -> Void = {}
}

/// Non-activating glass quick-control panel anchored above the taskbar's Status Trio icon.
@MainActor
final class StatusPanel: NSPanel {
    private weak var host: TaskbarPanel?
    private weak var anchor: NSView?
    private let surface = GlassSurface(radius: 20, flipped: true)
    private let model = StatusPanelModel()
    private let hosting: NSHostingView<StatusControlView>
    private let monitor: SystemStatus
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(monitor: SystemStatus) {
        self.monitor = monitor
        hosting = NSHostingView(rootView: StatusControlView(model: model))
        super.init(contentRect: CGRect(x: 0, y: 0, width: 304, height: 240),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "快捷控制"
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isOpaque = false
        isMovable = false
        backgroundColor = .clear
        animationBehavior = .none
        level = .init(rawValue: NSWindow.Level.floating.rawValue + 1)
        collectionBehavior = [.transient, .ignoresCycle, .moveToActiveSpace, .fullScreenNone]
        surface.frame = CGRect(origin: .zero, size: frame.size)
        hosting.frame = surface.bounds
        hosting.autoresizingMask = [.width, .height]
        surface.addSubview(hosting)
        contentView = Glass.wrap(surface, radius: 20)

        model.onVolume = { [weak monitor] in monitor?.setVolume($0) }
        model.onToggleMute = { [weak monitor] in monitor?.toggleMute() }
        model.onSelectOutput = { [weak monitor] in monitor?.selectOutput($0) }
        model.onToggleWiFi = { [weak monitor] in monitor?.setWiFiPower($0) }
        model.onOpenSettings = { [weak self] pane in
            self?.dismiss()
            SystemStatus.openSettings(pane)
        }
        model.onResize = { [weak self] in self?.layoutPanel() }
    }

    func toggle(on panel: TaskbarPanel, at button: NSView) {
        if isVisible {
            let same = host === panel
            dismiss()
            if same { return }
        }
        host = panel
        anchor = button
        model.snapshot = monitor.snapshot
        model.showOutputs = false
        panel.setLauncher(self, visible: true)
        monitor.setPanelOpen(true)
        layoutPanel()
        makeKeyAndOrderFront(nil)
    }

    func refresh() {
        guard isVisible else { return }
        let old = model.snapshot
        let next = monitor.snapshot
        model.snapshot = next
        if old.battery.present != next.battery.present
            || (old.battery.detailLine == nil) != (next.battery.detailLine == nil)
            || old.audio.canControl != next.audio.canControl
            || (model.showOutputs && old.audio.outputs.count != next.audio.outputs.count) {
            DispatchQueue.main.async { [weak self] in self?.layoutPanel() }
        }
    }

    private func layoutPanel() {
        guard let host else { return }
        let button = anchor ?? host.strip
        let screen = host.display.visible
        let width: CGFloat = min(304, max(248, screen.width - 20))
        hosting.frame.size.width = width
        hosting.layoutSubtreeIfNeeded()
        let fitting = hosting.fittingSize.height
        let y = host.frame.maxY + 9
        let maxHeight = max(170, screen.maxY - y - 10)
        let height = min(maxHeight, max(168, ceil(fitting)))
        let center = host.convertToScreen(button.convert(button.bounds, to: nil)).midX
        let x = min(screen.maxX - width - 10, max(screen.minX + 10, floor(center - width / 2)))
        let rect = CGRect(x: x, y: y, width: width, height: height)
        if frame != rect {
            setFrame(rect, display: false)
            invalidateShadow()
        }
        surface.frame = CGRect(origin: .zero, size: rect.size)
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

    func dismiss() {
        guard host != nil || isVisible else { return }
        monitor.setPanelOpen(false)
        host?.setLauncher(self, visible: false)
        host = nil
        anchor = nil
        if isVisible { orderOut(nil) }
    }
}

private struct SoftHoverStyle: ButtonStyle {
    var radius: CGFloat = 8
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.12 : (hovered ? 0.065 : 0)))
            )
            .onHover { hovered = $0 }
    }
}

private struct ControlCard<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        content
            .background(
                shape.fill(scheme == .dark ? Color.white.opacity(0.11) : Color.white.opacity(0.68))
                    .shadow(color: Color.black.opacity(scheme == .dark ? 0.18 : 0.055), radius: 3, x: 0, y: 1)
            )
            .overlay(
                shape.strokeBorder(
                    scheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.06),
                    lineWidth: 0.5
                )
            )
    }
}

/// Tactile macOS Control Center-style capsule volume slider with integrated mute icon.
private struct ControlVolumeSlider: View {
    @Environment(\.colorScheme) private var scheme
    let value: Double
    let muted: Bool
    let enabled: Bool
    let symbol: String
    let onChange: (Double) -> Void
    let onToggleMute: () -> Void
    @State private var draggingValue: Double?

    private var displayed: Double {
        if let draggingValue { return draggingValue }
        return (muted || !enabled) ? 0 : max(0, min(1, value))
    }

    var body: some View {
        GeometryReader { geo in
            let height = geo.size.height
            let width = max(height, geo.size.width)
            let fillWidth = height + (width - height) * CGFloat(displayed)
            let shape = Capsule(style: .continuous)

            ZStack(alignment: .leading) {
                shape
                    .fill(scheme == .dark ? Color.black.opacity(0.28) : Color.black.opacity(0.075))
                    .overlay(
                        shape.strokeBorder(
                            scheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06),
                            lineWidth: 0.5
                        )
                    )

                shape
                    .fill(scheme == .dark ? Color.white.opacity(enabled ? 0.90 : 0.35) : Color.white.opacity(enabled ? 0.98 : 0.55))
                    .shadow(color: Color.black.opacity(scheme == .dark ? 0.25 : 0.14), radius: 2.5, x: 0, y: 1)
                    .frame(width: fillWidth)

                Image(systemName: symbol)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.black.opacity(enabled ? (muted && draggingValue == nil ? 0.45 : 0.78) : 0.32))
                    .frame(width: height, height: height)
            }
            .contentShape(shape)
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { gesture in
                        guard enabled else { return }
                        let usable = max(1, width - height)
                        let next = max(0, min(1, Double((gesture.location.x - height / 2) / usable)))
                        draggingValue = next
                        onChange(next)
                    }
                    .onEnded { gesture in
                        guard enabled else { draggingValue = nil; return }
                        let usable = max(1, width - height)
                        let next = max(0, min(1, Double((gesture.location.x - height / 2) / usable)))
                        draggingValue = nil
                        onChange(next)
                    }
            )
            .onTapGesture { location in
                guard enabled else { return }
                if location.x <= height {
                    onToggleMute()
                } else {
                    let usable = max(1, width - height)
                    let next = max(0, min(1, Double((location.x - height / 2) / usable)))
                    onChange(next)
                }
            }
        }
        .frame(height: 26)
        .opacity(enabled ? 1 : 0.7)
    }
}

private struct StatusControlView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var model: StatusPanelModel
    private var snap: SystemStatusSnapshot { model.snapshot }

    var body: some View {
        VStack(spacing: 8) {
            networkCard
            audioCard
            batteryCard
        }
        .padding(10)
        .frame(maxWidth: .infinity)
    }

    private var networkCard: some View {
        ControlCard {
            HStack(spacing: 10) {
                Button {
                    model.onOpenSettings("x-apple.systempreferences:com.apple.Network-Settings.extension")
                } label: {
                    HStack(spacing: 10) {
                        Circle()
                            .fill(networkBadgeFill)
                            .frame(width: 32, height: 32)
                            .overlay(
                                Image(systemName: snap.network.symbol)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(networkBadgeIcon)
                            )
                        VStack(alignment: .leading, spacing: 1) {
                            Text(snap.network.title)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.primary)
                            Text(snap.network.subtitle)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                    }
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SoftHoverStyle(radius: 9))

                if snap.network.hasWiFi {
                    Toggle("", isOn: Binding(
                        get: { snap.network.wifiOn },
                        set: { model.onToggleWiFi($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(Color(nsColor: .systemBlue))
                    .controlSize(.small)
                    .accessibilityLabel("Wi-Fi 开关")
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
        }
    }

    private var networkBadgeFill: Color {
        switch snap.network.kind {
        case .wifi, .wired: return Color(nsColor: .systemBlue)
        case .hotspot: return Color(nsColor: .systemGreen)
        case .noInternet: return Color(nsColor: .systemOrange)
        case .wifiOff, .offline: return scheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08)
        }
    }

    private var networkBadgeIcon: Color {
        switch snap.network.kind {
        case .wifi, .wired, .hotspot, .noInternet: return .white
        case .wifiOff, .offline: return .secondary
        }
    }

    private var audioCard: some View {
        ControlCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("声音")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary.opacity(0.88))
                    Spacer()
                    if !snap.audio.deviceName.isEmpty {
                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                model.showOutputs.toggle()
                            }
                            DispatchQueue.main.async { model.onResize() }
                        } label: {
                            HStack(spacing: 4) {
                                Text(snap.audio.deviceName)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .frame(maxWidth: 162, alignment: .trailing)
                                Image(systemName: model.showOutputs ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 9, weight: .semibold))
                            }
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                        }
                        .buttonStyle(SoftHoverStyle(radius: 6))
                    }
                }

                HStack(spacing: 8) {
                    ControlVolumeSlider(
                        value: snap.audio.volume,
                        muted: snap.audio.muted,
                        enabled: snap.audio.canControl,
                        symbol: snap.audio.symbol,
                        onChange: model.onVolume,
                        onToggleMute: model.onToggleMute
                    )
                    Text(snap.audio.canControl ? "\(snap.audio.muted ? 0 : snap.audio.percent)%" : "--")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 30, alignment: .trailing)
                }

                if !snap.audio.canControl {
                    Text("当前输出设备不支持直接调节音量")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

                if model.showOutputs && !snap.audio.outputs.isEmpty {
                    Divider().opacity(0.55).padding(.vertical, 1)
                    ScrollView(.vertical, showsIndicators: snap.audio.outputs.count > 6) {
                        VStack(spacing: 2) {
                            ForEach(snap.audio.outputs) { device in
                                Button {
                                    model.onSelectOutput(device.id)
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: device.symbol)
                                            .font(.system(size: 12))
                                            .frame(width: 18)
                                            .foregroundStyle(device.isDefault ? Color(nsColor: .systemBlue) : .secondary)
                                        Text(device.name)
                                            .font(.system(size: 12, weight: device.isDefault ? .medium : .regular))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                        Spacer()
                                        if device.isDefault {
                                            Image(systemName: "checkmark")
                                                .font(.system(size: 11, weight: .semibold))
                                                .foregroundStyle(Color(nsColor: .systemBlue))
                                        }
                                    }
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 5)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(SoftHoverStyle(radius: 7))
                            }
                        }
                    }
                    .frame(maxHeight: min(174, CGFloat(snap.audio.outputs.count) * 29))
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 10)
        }
    }

    private var batteryCard: some View {
        ControlCard {
            Button {
                model.onOpenSettings("x-apple.systempreferences:com.apple.Battery-Settings.extension")
            } label: {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 10) {
                        Circle()
                            .fill(batteryBadgeFill)
                            .frame(width: 32, height: 32)
                            .overlay(
                                Image(systemName: snap.battery.symbol)
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(batteryBadgeIcon)
                            )
                        VStack(alignment: .leading, spacing: 1) {
                            Text(snap.battery.present ? "电池" : "电源")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.primary)
                            Text(snap.battery.statusLine)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        if snap.battery.present {
                            Text("\(snap.battery.percent)%")
                                .font(.system(size: 14, weight: .semibold).monospacedDigit())
                                .foregroundStyle(.primary)
                        } else {
                            Text("交流电源")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                    }

                    if snap.battery.present {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.08))
                                Capsule()
                                    .fill(batteryMeterColor)
                                    .frame(width: max(4, geo.size.width * CGFloat(max(0, min(1, snap.battery.level)))))
                            }
                        }
                        .frame(height: 4)
                    }

                    if let detail = snap.battery.detailLine {
                        Text(detail)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(SoftHoverStyle(radius: 13))
        }
    }

    private var batteryBadgeFill: Color {
        if !snap.battery.present { return scheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08) }
        if snap.battery.charging { return Color(nsColor: .systemGreen) }
        if snap.battery.level <= 0.15 { return Color(nsColor: .systemRed) }
        if snap.battery.lowPower { return Color(nsColor: .systemOrange) }
        return scheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.075)
    }

    private var batteryBadgeIcon: Color {
        if snap.battery.charging || (snap.battery.present && (snap.battery.level <= 0.15 || snap.battery.lowPower)) {
            return .white
        }
        return .primary.opacity(0.85)
    }

    private var batteryMeterColor: Color {
        if snap.battery.charging { return Color(nsColor: .systemGreen) }
        if snap.battery.level <= 0.15 { return Color(nsColor: .systemRed) }
        if snap.battery.lowPower { return Color(nsColor: .systemOrange) }
        if snap.battery.pluggedIn && snap.battery.charged { return Color(nsColor: .systemGreen).opacity(0.85) }
        return scheme == .dark ? Color.white.opacity(0.82) : Color.primary.opacity(0.68)
    }
}
