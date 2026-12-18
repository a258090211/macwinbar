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
    private let surface = GlassSurface(radius: 19, flipped: true)
    private let model = StatusPanelModel()
    private let hosting: NSHostingView<StatusControlView>
    private let monitor: SystemStatus
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(monitor: SystemStatus) {
        self.monitor = monitor
        hosting = NSHostingView(rootView: StatusControlView(model: model))
        super.init(contentRect: CGRect(x: 0, y: 0, width: 320, height: 280),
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
        contentView = Glass.wrap(surface, radius: 19)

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
        let width: CGFloat = min(320, max(240, screen.width - 20))
        hosting.frame.size.width = width
        hosting.layoutSubtreeIfNeeded()
        let fitting = hosting.fittingSize.height
        let y = host.frame.maxY + 9
        let maxHeight = max(180, screen.maxY - y - 10)
        let height = min(maxHeight, max(190, ceil(fitting)))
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
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.14 : (hovered ? 0.08 : 0)))
            )
            .onHover { hovered = $0 }
    }
}

private struct StatusControlView: View {
    @ObservedObject var model: StatusPanelModel
    private var snap: SystemStatusSnapshot { model.snapshot }

    var body: some View {
        VStack(spacing: 10) {
            networkCard
            audioCard
            batteryCard
        }
        .padding(12)
        .frame(maxWidth: .infinity)
    }

    private var networkCard: some View {
        HStack(spacing: 11) {
            Button {
                model.onOpenSettings("x-apple.systempreferences:com.apple.Network-Settings.extension")
            } label: {
                HStack(spacing: 11) {
                    Image(systemName: snap.network.symbol)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(networkAccent)
                        .frame(width: 30, height: 30)
                        .background(networkAccent.opacity(0.14), in: Circle())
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
            .buttonStyle(SoftHoverStyle(radius: 10))

            if snap.network.hasWiFi {
                Toggle("", isOn: Binding(
                    get: { snap.network.wifiOn },
                    set: { model.onToggleWiFi($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel("Wi-Fi 开关")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }

    private var networkAccent: Color {
        switch snap.network.kind {
        case .wifi, .wired: return .accentColor
        case .hotspot: return .green
        case .noInternet: return .orange
        case .wifiOff, .offline: return .secondary
        }
    }

    private var audioCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("声音")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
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
                                .frame(maxWidth: 165, alignment: .trailing)
                            Image(systemName: model.showOutputs ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                    }
                    .buttonStyle(SoftHoverStyle(radius: 6))
                }
            }

            HStack(spacing: 9) {
                Button(action: model.onToggleMute) {
                    Image(systemName: snap.audio.symbol)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(snap.audio.muted ? .secondary : .primary)
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(SoftHoverStyle(radius: 7))
                .disabled(!snap.audio.canControl)
                .help(snap.audio.muted ? "取消静音" : "静音")

                Slider(
                    value: Binding(
                        get: { snap.audio.muted ? 0 : snap.audio.volume },
                        set: { model.onVolume($0) }
                    ),
                    in: 0...1
                )
                .disabled(!snap.audio.canControl)
                .controlSize(.small)

                Text(snap.audio.canControl ? "\(snap.audio.muted ? 0 : snap.audio.percent)%" : "--")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 32, alignment: .trailing)
            }

            if !snap.audio.canControl {
                Text("当前输出设备不支持直接调节音量")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            if model.showOutputs && !snap.audio.outputs.isEmpty {
                Divider().padding(.vertical, 2)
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
                                        .foregroundStyle(device.isDefault ? Color.accentColor : .secondary)
                                    Text(device.name)
                                        .font(.system(size: 12, weight: device.isDefault ? .medium : .regular))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    Spacer()
                                    if device.isDefault {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(SoftHoverStyle(radius: 7))
                        }
                    }
                }
                .frame(maxHeight: min(180, CGFloat(snap.audio.outputs.count) * 30))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }

    private var batteryCard: some View {
        Button {
            model.onOpenSettings("x-apple.systempreferences:com.apple.Battery-Settings.extension")
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline) {
                    Label(snap.battery.present ? "电池" : "电源",
                          systemImage: snap.battery.charging ? "battery.100percent.bolt" : (snap.battery.present ? "battery.75percent" : "powerplug.fill"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if snap.battery.present {
                        Text("\(snap.battery.percent)%")
                            .font(.system(size: 18, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.primary)
                    } else {
                        Text("交流电源")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.primary)
                    }
                }
                if snap.battery.present {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(0.10))
                            Capsule()
                                .fill(batteryColor)
                                .frame(width: max(6, geo.size.width * CGFloat(max(0, min(1, snap.battery.level)))))
                        }
                    }
                    .frame(height: 6)
                }
                Text(snap.battery.statusLine)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let detail = snap.battery.detailLine {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftHoverStyle(radius: 13))
    }

    private var batteryColor: Color {
        if snap.battery.charging || (snap.battery.pluggedIn && snap.battery.level >= 0.99) { return .green }
        if snap.battery.level <= 0.15 { return .red }
        if snap.battery.lowPower { return .yellow }
        return .primary.opacity(0.85)
    }
}
