import AppKit
import CoreAudio
import SwiftUI

@MainActor
private final class StatusPanelModel: ObservableObject {
    @Published var mode: StatusPanel.Mode = .power
    @Published var panelWidth: CGFloat = 304
    @Published var snapshot = SystemStatusSnapshot()
    @Published var metrics = SystemMetricsSnapshot()
    @Published var fanBusy = false
    @Published var fanError: String?
    @Published var helperAuthorized = false
    @Published var taskbarMetrics: [TaskbarMetricKind] = TaskbarMetricKind.defaultEnabled
    @Published var showTaskbarMetricPicker = false

    var onVolume: (Double) -> Void = { _ in }
    var onToggleMute: () -> Void = {}
    var onToggleMicMute: () -> Void = {}
    var onSelectOutput: (AudioDeviceID) -> Void = { _ in }
    var onSelectInput: (AudioDeviceID) -> Void = { _ in }
    var onBrightness: (Double) -> Void = { _ in }
    var onToggleWiFi: (Bool) -> Void = { _ in }
    var onToggleKeepAwake: () -> Void = {}
    var onCycleInput: () -> Void = {}
    var onCleanScreen: () -> Void = {}
    var onSleepDisplay: () -> Void = {}
    var onActivityMonitor: () -> Void = {}
    var onFanPreset: (FanControlPreset) -> Void = { _ in }
    var onFanCustomRPM: (Int) -> Void = { _ in }
    var onPowerMode: (PowerModePreset) -> Void = { _ in }
    var onAuthorizeHelper: () -> Void = {}
    var onToggleTaskbarMetric: (TaskbarMetricKind) -> Void = { _ in }
    var onOpenSettings: (String) -> Void = { _ in }
    var onResize: () -> Void = {}
}

/// Non-activating glass popover hosting dedicated Network, Sound, Power, and Monitor views.
@MainActor
final class StatusPanel: NSPanel {
    enum Mode: Equatable {
        case network, audio, power, monitor
    }

    private weak var host: TaskbarPanel?
    private weak var anchor: NSView?
    private let surface = GlassSurface(radius: 20, flipped: true)
    private let model = StatusPanelModel()
    private let hosting: NSHostingController<StatusPopoverView>
    private let status: SystemStatus
    private let monitor: SystemMonitor
    private var samplingMetrics = false
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(status: SystemStatus, monitor: SystemMonitor) {
        self.status = status
        self.monitor = monitor
        hosting = NSHostingController(rootView: StatusPopoverView(model: model))
        super.init(contentRect: CGRect(x: 0, y: 0, width: 304, height: 240),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "系统状态"
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isOpaque = false
        isMovable = false
        backgroundColor = .clear
        animationBehavior = .none
        level = .init(rawValue: NSWindow.Level.floating.rawValue + 1)
        collectionBehavior = [.transient, .ignoresCycle, .moveToActiveSpace, .fullScreenNone]
        surface.frame = CGRect(origin: .zero, size: frame.size)
        hosting.sizingOptions = []
        hosting.view.frame = surface.bounds
        surface.addSubview(hosting.view)
        contentView = Glass.wrap(surface, radius: 20)

        model.onVolume = { [weak status] in status?.setVolume($0) }
        model.onToggleMute = { [weak status] in status?.toggleMute() }
        model.onToggleMicMute = { [weak status] in status?.toggleMicMute() }
        model.onSelectOutput = { [weak status] in status?.selectOutput($0) }
        model.onSelectInput = { [weak status] in status?.selectInput($0) }
        model.onBrightness = { [weak status] in status?.setBrightness($0) }
        model.onToggleWiFi = { [weak status] in status?.setWiFiPower($0) }
        model.onToggleKeepAwake = { [weak status] in status?.toggleKeepAwake() }
        model.onCycleInput = { [weak status] in status?.cycleInputSource() }
        model.onCleanScreen = { [weak self, weak status] in
            self?.dismiss()
            status?.startCleaning()
        }
        model.onSleepDisplay = { [weak self] in
            self?.dismiss()
            SystemStatus.sleepDisplay()
        }
        model.onActivityMonitor = { [weak self] in
            self?.dismiss()
            SystemStatus.openActivityMonitor()
        }
        model.onFanPreset = { [weak monitor] preset in monitor?.applyFanPreset(preset) }
        model.onFanCustomRPM = { [weak monitor] rpm in monitor?.setFanManual(rpm: rpm) }
        model.onPowerMode = { [weak monitor] mode in monitor?.setPowerMode(mode) }
        model.onAuthorizeHelper = { [weak monitor] in monitor?.authorizeHelper() }
        model.onToggleTaskbarMetric = { [weak monitor] kind in monitor?.toggleTaskbarMetric(kind) }
        model.onOpenSettings = { [weak self] pane in
            self?.dismiss()
            SystemStatus.openSettings(pane)
        }
        model.onResize = { [weak self] in self?.layoutPanel() }
    }

    func toggle(_ mode: Mode, on panel: TaskbarPanel, at button: NSView) {
        if isVisible {
            let same = host === panel && model.mode == mode
            dismiss()
            if same { return }
        }
        host = panel
        anchor = button
        model.mode = mode
        model.snapshot = status.snapshot
        model.metrics = monitor.snapshot
        model.fanBusy = monitor.fanBusy
        model.fanError = monitor.fanError
        model.helperAuthorized = monitor.helperAuthorized
        model.taskbarMetrics = monitor.taskbarMetrics
        model.showTaskbarMetricPicker = false
        panel.setLauncher(self, visible: true)
        status.setPanelOpen(mode != .monitor)
        if mode == .monitor || mode == .network {
            if !samplingMetrics {
                samplingMetrics = true
                monitor.retainSampling()
            }
        }
        layoutPanel()
        makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isVisible else { return }
            self.layoutPanel()
        }
    }

    func refreshStatus() {
        guard isVisible else { return }
        let old = model.snapshot
        let next = status.snapshot
        model.snapshot = next
        let structuralChange = old.battery.present != next.battery.present
            || (old.battery.detailLine == nil) != (next.battery.detailLine == nil)
            || old.brightness.available != next.brightness.available
            || old.audio.canControl != next.audio.canControl
            || old.audio.outputs.count != next.audio.outputs.count
            || old.audio.inputs.count != next.audio.inputs.count
        if structuralChange {
            DispatchQueue.main.async { [weak self] in self?.layoutPanel() }
        }
    }

    func refreshMetrics() {
        guard isVisible else { return }
        let oldFans = model.metrics.fans.count
        let oldErr = model.fanError
        let oldTemp = model.metrics.cpuTempC != nil
        let oldGPU = model.metrics.gpuPercent != nil
        let oldBatt = model.metrics.hasBattery
        model.metrics = monitor.snapshot
        model.fanBusy = monitor.fanBusy
        model.fanError = monitor.fanError
        model.helperAuthorized = monitor.helperAuthorized
        model.taskbarMetrics = monitor.taskbarMetrics
        if oldFans != model.metrics.fans.count
            || (oldErr == nil) != (model.fanError == nil)
            || oldTemp != (model.metrics.cpuTempC != nil)
            || oldGPU != (model.metrics.gpuPercent != nil)
            || oldBatt != model.metrics.hasBattery {
            DispatchQueue.main.async { [weak self] in self?.layoutPanel() }
        }
    }

    private func layoutPanel() {
        guard let host else { return }
        let button = anchor ?? host.strip
        let screen = host.display.visible
        let preferredWidth: CGFloat
        switch model.mode {
        case .network: preferredWidth = 288
        case .audio: preferredWidth = 308
        case .power: preferredWidth = 308
        case .monitor: preferredWidth = 338
        }
        let width = min(preferredWidth, max(248, screen.width - 20))
        if model.panelWidth != width { model.panelWidth = width }
        let y = host.frame.maxY + 9
        let maxHeight = max(140, screen.maxY - y - 10)
        hosting.view.layoutSubtreeIfNeeded()
        let fitted = hosting.sizeThatFits(in: NSSize(width: width, height: maxHeight))
        let height = min(maxHeight, max(120, ceil(fitted.height)))
        let center = host.convertToScreen(button.convert(button.bounds, to: nil)).midX
        let x = min(screen.maxX - width - 10, max(screen.minX + 10, floor(center - width / 2)))
        let rect = CGRect(x: x, y: y, width: width, height: height)
        if frame != rect {
            setFrame(rect, display: false)
            invalidateShadow()
        }
        let bounds = CGRect(origin: .zero, size: rect.size)
        surface.frame = bounds
        hosting.view.frame = bounds
        hosting.view.layoutSubtreeIfNeeded()
    }

    override func cancelOperation(_ sender: Any?) { dismiss() }

    override func resignKey() {
        super.resignKey()
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isKeyWindow else { return }
                // Keep open while macOS admin password sheet is up for fan control.
                if self.model.fanBusy { return }
                self.dismiss()
            }
        }
    }

    func dismiss() {
        guard host != nil || isVisible else { return }
        status.setPanelOpen(false)
        if samplingMetrics {
            samplingMetrics = false
            monitor.releaseSampling()
        }
        host?.setLauncher(self, visible: false)
        host = nil
        anchor = nil
        if isVisible { orderOut(nil) }
    }
}

// MARK: - Shared Controls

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

private struct ControlCapsuleSlider: View {
    @Environment(\.colorScheme) private var scheme
    let value: Double
    let dimmed: Bool
    let enabled: Bool
    let symbol: String
    let onChange: (Double) -> Void
    let onTapIcon: (() -> Void)?
    @State private var draggingValue: Double?

    private var displayed: Double {
        if let draggingValue { return draggingValue }
        return (dimmed || !enabled) ? 0 : max(0, min(1, value))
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
                    .foregroundStyle(Color.black.opacity(enabled ? (dimmed && draggingValue == nil ? 0.45 : 0.78) : 0.32))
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
                if let onTapIcon, location.x <= height {
                    onTapIcon()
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

// MARK: - Root Popover Switcher

private struct StatusPopoverView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var model: StatusPanelModel
    private var snap: SystemStatusSnapshot { model.snapshot }
    private var metrics: SystemMetricsSnapshot { model.metrics }

    var body: some View {
        VStack(spacing: 8) {
            switch model.mode {
            case .network: networkView
            case .audio: audioView
            case .power: powerView
            case .monitor: monitorView
            }
        }
        .padding(10)
        .frame(width: model.panelWidth, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func footerLink(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        HStack {
            Spacer()
            Button(action: action) {
                Label(title, systemImage: symbol)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
            }
            .buttonStyle(SoftHoverStyle(radius: 7))
        }
        .padding(.horizontal, 2)
    }

    // MARK: 1. Network Popover

    @ViewBuilder private var networkView: some View {
        ControlCard {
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
            .padding(.vertical, 10)
        }

        ControlCard {
            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    speedPill(label: "下载", symbol: "arrow.down", color: Color(nsColor: .systemBlue),
                              value: SystemMetricsSnapshot.formatSpeed(metrics.downloadBytesPerSec))
                    Divider().frame(height: 24).opacity(0.45)
                    speedPill(label: "上传", symbol: "arrow.up", color: Color(nsColor: .systemGreen),
                              value: SystemMetricsSnapshot.formatSpeed(metrics.uploadBytesPerSec))
                }
                if !metrics.localIP.isEmpty {
                    Divider().opacity(0.45)
                    HStack {
                        Text("本机 IP")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(metrics.localIP)
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(.primary.opacity(0.88))
                            .textSelection(.enabled)
                    }
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
        }

        footerLink("网络设置…", symbol: "gearshape") {
            model.onOpenSettings("x-apple.systempreferences:com.apple.Network-Settings.extension")
        }
    }

    private func speedPill(label: String, symbol: String, color: Color, value: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(color)
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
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

    // MARK: 2. Sound Popover

    @ViewBuilder private var audioView: some View {
        ControlCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("声音")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    Spacer()
                    if snap.audio.canMuteInput {
                        Button(action: model.onToggleMicMute) {
                            HStack(spacing: 4) {
                                Image(systemName: snap.audio.inputMuted ? "mic.slash.fill" : "mic.fill")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text(snap.audio.inputMuted ? "麦克风已静音" : "麦克风")
                                    .font(.system(size: 10.5, weight: .medium))
                            }
                            .foregroundStyle(snap.audio.inputMuted ? Color(nsColor: .systemRed) : .secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(
                                Capsule().fill(snap.audio.inputMuted ? Color(nsColor: .systemRed).opacity(0.14) : .clear)
                            )
                        }
                        .buttonStyle(SoftHoverStyle(radius: 7))
                    }
                }

                HStack(spacing: 8) {
                    ControlCapsuleSlider(
                        value: snap.audio.volume,
                        dimmed: snap.audio.muted,
                        enabled: snap.audio.canControl,
                        symbol: snap.audio.symbol,
                        onChange: model.onVolume,
                        onTapIcon: model.onToggleMute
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
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 10)
        }

        if !snap.audio.outputs.isEmpty || !snap.audio.inputs.isEmpty {
            ControlCard {
                let totalRows = snap.audio.outputs.count + snap.audio.inputs.count + (snap.audio.inputs.isEmpty ? 0 : 1)
                ScrollView(.vertical, showsIndicators: totalRows > 6) {
                    VStack(alignment: .leading, spacing: 2) {
                        if !snap.audio.outputs.isEmpty {
                            Text("输出设备")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 7)
                                .padding(.top, 2)
                            ForEach(snap.audio.outputs) { device in
                                deviceRow(device) { model.onSelectOutput(device.id) }
                            }
                        }
                        if !snap.audio.inputs.isEmpty {
                            Text("输入设备")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 7)
                                .padding(.top, snap.audio.outputs.isEmpty ? 2 : 6)
                            ForEach(snap.audio.inputs) { device in
                                deviceRow(device) { model.onSelectInput(device.id) }
                            }
                        }
                    }
                }
                .frame(height: min(200, CGFloat(totalRows) * 29 + 14))
                .padding(.horizontal, 6)
                .padding(.vertical, 7)
            }
        }

        footerLink("声音设置…", symbol: "gearshape") {
            model.onOpenSettings("x-apple.systempreferences:com.apple.Sound-Settings.extension")
        }
    }

    private func deviceRow(_ device: AudioOutputDevice, action: @escaping () -> Void) -> some View {
        Button(action: action) {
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

    // MARK: 3. Battery & Quick Controls Popover

    @ViewBuilder private var powerView: some View {
        ControlCard {
            Button {
                model.onOpenSettings("x-apple.systempreferences:com.apple.Battery-Settings.extension")
            } label: {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 10) {
                        Circle()
                            .fill(batteryBadgeFill)
                            .frame(width: 30, height: 30)
                            .overlay(
                                Image(systemName: snap.battery.symbol)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(batteryBadgeIcon)
                            )
                        VStack(alignment: .leading, spacing: 1) {
                            Text(snap.battery.present ? "电池" : "电源")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(.primary)
                            Text(snap.battery.statusLine)
                                .font(.system(size: 10.5))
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

        if snap.brightness.available {
            ControlCard {
                VStack(alignment: .leading, spacing: 7) {
                    Text("显示器亮度")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary.opacity(0.88))
                    HStack(spacing: 8) {
                        ControlCapsuleSlider(
                            value: snap.brightness.level,
                            dimmed: false,
                            enabled: true,
                            symbol: "sun.max.fill",
                            onChange: model.onBrightness,
                            onTapIcon: nil
                        )
                        Text("\(snap.brightness.percent)%")
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 30, alignment: .trailing)
                    }
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 9)
            }
        }

        ControlCard {
            HStack(spacing: 2) {
                quickAction(title: snap.keepAwake ? "防休眠开" : "防休眠",
                            help: snap.keepAwake ? "点击关闭防休眠" : "防止屏幕熄灭与休眠，退出时自动恢复",
                            active: snap.keepAwake, action: model.onToggleKeepAwake) {
                    Image(systemName: snap.keepAwake ? "cup.and.saucer.fill" : "cup.and.saucer")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(snap.keepAwake ? Color(nsColor: .systemOrange) : .primary.opacity(0.85))
                }
                quickAction(title: "输入法", help: snap.inputSource.name.isEmpty ? "切换输入法" : "当前：\(snap.inputSource.name)，点击切换",
                            disabled: !snap.inputSource.canCycle, action: model.onCycleInput) {
                    Text(snap.inputSource.shortLabel)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.primary.opacity(0.88))
                        .frame(width: 22, height: 18)
                        .background(
                            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.32), lineWidth: 1)
                        )
                }
                quickAction(title: "清洁屏", help: "全屏黑幕并锁定键盘（长按 Esc 或双击退出）", action: model.onCleanScreen) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.85))
                }
                quickAction(title: "熄屏", help: "立即熄灭显示器", action: model.onSleepDisplay) {
                    Image(systemName: "moon.fill")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.85))
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 5)
        }
    }

    private func quickAction<Icon: View>(
        title: String,
        help: String,
        active: Bool = false,
        disabled: Bool = false,
        action: @escaping () -> Void,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                icon().frame(height: 18)
                Text(title)
                    .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? Color(nsColor: .systemOrange) : .secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(active ? Color(nsColor: .systemOrange).opacity(0.14) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftHoverStyle(radius: 9))
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
        .help(help)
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

    // MARK: 4. System Monitor & Fan Control Popover (referencing mackit SystemStatusPopover)

    private func loadColor(percent: Double, warn: Double, high: Double, normal: Color) -> Color {
        if percent >= high { return Color(nsColor: .systemRed) }
        if percent >= warn { return Color(nsColor: .systemOrange) }
        return normal
    }

    @ViewBuilder private var monitorView: some View {
        let cpuPct = metrics.cpuTotal * 100
        let memPct = metrics.memoryRatio * 100
        let memColor: Color = metrics.memoryPressure == .critical ? Color(nsColor: .systemRed)
            : (metrics.memoryPressure == .warning ? Color(nsColor: .systemOrange)
               : loadColor(percent: memPct, warn: 75, high: 88, normal: Color(nsColor: .systemPurple)))
        let memSub = String(format: "%.1f / %.0f GB", metrics.memoryUsedGB, metrics.memoryTotalGB)
            + (metrics.memoryPressure.label.map { " · \($0)" } ?? "")

        // Header + inline Taskbar display metrics configurator (referencing mackit)
        HStack(spacing: 6) {
            Image(systemName: "waveform.path.ecg")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            Text("系统监控")
                .font(.system(size: 12.5, weight: .semibold))
            Spacer()
            Button {
                model.showTaskbarMetricPicker.toggle()
                DispatchQueue.main.async { model.onResize() }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "dock.rectangle")
                        .font(.system(size: 10, weight: .semibold))
                    Text("任务栏")
                        .font(.system(size: 10.5, weight: .medium))
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    Capsule().fill(model.showTaskbarMetricPicker
                                   ? Color.accentColor.opacity(0.20)
                                   : (scheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.06)))
                )
                .foregroundStyle(model.showTaskbarMetricPicker ? Color.accentColor : .primary.opacity(0.85))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 3)

        if model.showTaskbarMetricPicker {
            ControlCard {
                VStack(alignment: .leading, spacing: 6) {
                    Text("任务栏实时显示项（全不选则仅显示图标）")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 4), spacing: 5) {
                        ForEach(TaskbarMetricKind.allCases) { kind in
                            let active = model.taskbarMetrics.contains(kind)
                            Button {
                                model.onToggleTaskbarMetric(kind)
                            } label: {
                                Text(kind.title)
                                    .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                                    .foregroundStyle(active ? .white : .primary.opacity(0.82))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 4)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(active
                                                  ? Color.accentColor
                                                  : (scheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.055)))
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
        }

        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
            metricSparkCard(
                title: "CPU", symbol: "cpu",
                value: "\(Int(cpuPct.rounded()))%",
                subtitle: cpuPct >= 80 ? "高负载" : "正常",
                history: metrics.cpuHistory,
                color: loadColor(percent: cpuPct, warn: 70, high: 88, normal: Color(nsColor: .systemBlue))
            )
            metricSparkCard(
                title: "内存", symbol: "memorychip",
                value: "\(Int(memPct.rounded()))%",
                subtitle: memSub,
                history: metrics.memoryHistory,
                color: memColor
            )
            if let temp = metrics.cpuTempC {
                metricSparkCard(
                    title: "温度", symbol: "thermometer.medium",
                    value: "\(Int(temp.rounded()))°C",
                    subtitle: temp >= 85 ? "偏高" : (temp >= 70 ? "温热" : "凉爽"),
                    history: metrics.tempHistory,
                    color: loadColor(percent: temp, warn: 72, high: 85, normal: Color(nsColor: .systemTeal))
                )
            }
            if let gpu = metrics.gpuPercent {
                metricSparkCard(
                    title: "GPU", symbol: "gpu",
                    value: "\(Int(gpu.rounded()))%",
                    subtitle: gpu >= 75 ? "高占用" : (gpu < 10 ? "空闲" : "正常"),
                    history: metrics.gpuHistory,
                    color: loadColor(percent: gpu, warn: 70, high: 88, normal: Color(nsColor: .systemIndigo))
                )
            }
            metricSparkCard(
                title: "磁盘", symbol: "internaldrive",
                value: "\(Int(metrics.diskUsedPercent.rounded()))%",
                subtitle: String(format: "剩余 %.0f GB", metrics.diskFreeGB),
                history: metrics.diskHistory,
                color: loadColor(percent: metrics.diskUsedPercent, warn: 80, high: 92, normal: Color(nsColor: .systemMint))
            )
            metricSparkCard(
                title: "网络", symbol: "network",
                value: "↓\(SystemMetricsSnapshot.formatCompactRate(metrics.downloadBytesPerSec))",
                subtitle: "↑ \(SystemMetricsSnapshot.formatCompactRate(metrics.uploadBytesPerSec))/s",
                history: metrics.netHistory,
                color: Color(nsColor: .systemCyan)
            )
        }

        // Battery depth & Power mode card (works even on fanless MacBook Air)
        ControlCard {
            VStack(spacing: 7) {
                if metrics.hasBattery {
                    HStack(spacing: 8) {
                        if let health = metrics.batteryHealthPercent {
                            Label("健康 \(health)%", systemImage: "heart.fill")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        if let cycles = metrics.batteryCycleCount {
                            Text("循环 \(cycles) 次")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if metrics.systemLoadWatts > 0.2 {
                            Text("整机 \(SystemMetricsSnapshot.formatWatts(metrics.systemLoadWatts))")
                                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(.primary.opacity(0.85))
                        }
                    }
                    Divider().opacity(0.45)
                }
                HStack(spacing: 6) {
                    Text("电源模式")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    ForEach(PowerModePreset.allCases) { mode in
                        let active = (mode == .low && metrics.isLowPowerMode)
                        Button(mode.title) { model.onPowerMode(mode) }
                            .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                            .foregroundStyle(active ? .white : .primary.opacity(0.85))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                Capsule().fill(active
                                               ? Color(nsColor: .systemOrange)
                                               : (scheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.06)))
                            )
                            .buttonStyle(.plain)
                            .disabled(model.fanBusy)
                    }
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
        }

        // Fan Control Card (5 presets + custom slider + one-time passwordless auth)
        FanControlCard(
            metrics: metrics,
            busy: model.fanBusy,
            error: model.fanError,
            authorized: model.helperAuthorized,
            onPreset: model.onFanPreset,
            onCustomRPM: model.onFanCustomRPM,
            onAuthorize: model.onAuthorizeHelper
        )

        footerLink("活动监视器…", symbol: "waveform.path.ecg") {
            model.onActivityMonitor()
        }
    }

    private func metricSparkCard(title: String, symbol: String, value: String, subtitle: String,
                                 history: [Double], color: Color) -> some View {
        ControlCard {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 4) {
                    Image(systemName: symbol)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(color)
                    Text(title)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 2)
                    Text(value)
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                MiniBarChart(values: history, color: color)
                    .frame(height: 18)
                Text(subtitle)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(9)
        }
    }
}

private struct MiniBarChart: View {
    let values: [Double]
    let color: Color
    private let slots = 14

    var body: some View {
        let padded: [Double] = values.count >= slots
            ? Array(values.suffix(slots))
            : Array(repeating: 0, count: slots - values.count) + values
        GeometryReader { geo in
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<slots, id: \.self) { idx in
                    let v = max(0.08, min(1.0, padded[idx]))
                    let isLatest = idx == slots - 1 && !values.isEmpty
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(color.opacity(isLatest ? 0.95 : (padded[idx] > 0 ? 0.45 : 0.16)))
                        .frame(maxWidth: .infinity)
                        .frame(height: max(2, geo.size.height * CGFloat(v)))
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
    }
}

private struct FanControlCard: View {
    @Environment(\.colorScheme) private var scheme
    let metrics: SystemMetricsSnapshot
    let busy: Bool
    let error: String?
    let authorized: Bool
    let onPreset: (FanControlPreset) -> Void
    let onCustomRPM: (Int) -> Void
    let onAuthorize: () -> Void

    @State private var sliderRPM: Double = 2500
    @State private var isDragging = false

    var body: some View {
        ControlCard {
            if metrics.fans.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "fan.slash")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("当前设备未检测到物理风扇（无风扇机型）")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 9)
            } else {
                let minR = Double(metrics.fanMinRPM)
                let maxR = Double(max(metrics.fanMinRPM + 500, metrics.fanMaxRPM))
                let activePreset = FanControlPreset.matching(
                    isManual: metrics.fanIsManual,
                    targetRPM: metrics.fanTargetRPM,
                    maxRPM: metrics.fanMaxRPM
                )

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "fanblades.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(metrics.fanIsManual ? Color(nsColor: .systemOrange) : Color(nsColor: .systemBlue))
                        Text("风扇控制")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.primary.opacity(0.9))
                        Text(metrics.fanIsManual ? "手动" : "自动")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(metrics.fanIsManual ? Color(nsColor: .systemOrange) : Color(nsColor: .systemGreen))
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(
                                Capsule().fill((metrics.fanIsManual ? Color(nsColor: .systemOrange) : Color(nsColor: .systemGreen)).opacity(0.16))
                            )
                        Spacer()
                        Text("\(metrics.maxFanRPM) RPM")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.primary)
                    }

                    HStack(spacing: 4) {
                        ForEach(FanControlPreset.allCases) { preset in
                            let selected = preset == activePreset
                            let tint: Color = preset == .auto ? Color(nsColor: .systemBlue) : Color(nsColor: .systemOrange)
                            Button(preset.shortTitle) { onPreset(preset) }
                                .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                                .foregroundStyle(selected ? tint : .primary.opacity(0.85))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4.5)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(selected
                                              ? tint.opacity(0.20)
                                              : (scheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.055)))
                                )
                                .buttonStyle(.plain)
                                .disabled(busy)
                        }
                    }

                    HStack(spacing: 7) {
                        Text("自定义")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        Slider(
                            value: Binding(
                                get: {
                                    let raw = isDragging ? sliderRPM : Double(metrics.fanTargetRPM > 0 ? metrics.fanTargetRPM : metrics.maxFanRPM)
                                    return max(minR, min(maxR, raw))
                                },
                                set: { sliderRPM = $0 }
                            ),
                            in: minR...maxR,
                            step: 100,
                            onEditingChanged: { editing in
                                isDragging = editing
                                if !editing {
                                    onCustomRPM(Int(sliderRPM.rounded()))
                                }
                            }
                        )
                        .controlSize(.mini)
                        .disabled(busy)
                        Text("\(Int((isDragging ? sliderRPM : Double(metrics.fanTargetRPM > 0 ? metrics.fanTargetRPM : metrics.maxFanRPM)).rounded()))")
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 36, alignment: .trailing)
                    }

                    HStack(spacing: 6) {
                        if busy {
                            ProgressView().controlSize(.mini)
                            Text("正在写入 SMC…")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        } else if let error {
                            Text(error)
                                .font(.system(size: 10.5))
                                .foregroundStyle(Color(nsColor: .systemOrange))
                                .lineLimit(1)
                        } else if authorized {
                            Label("已免密授权", systemImage: "checkmark.shield.fill")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(Color(nsColor: .systemGreen))
                        } else {
                            Text("首次写入将请求管理员免密授权")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer()
                            Button("授权免密", action: onAuthorize)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(Color(nsColor: .systemBlue))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(Color(nsColor: .systemBlue).opacity(0.14), in: Capsule())
                                .buttonStyle(.plain)
                        }
                        Spacer(minLength: 0)
                    }
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 9)
            }
        }
    }
}
