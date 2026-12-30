import AppKit
import SwiftUI

// MARK: - Standalone Battery Control Popover View

struct BatteryPopoverView: View {
    static let panelWidth: CGFloat = 316
    static let maxPanelHeight: CGFloat = 420

    @ObservedObject private var store = SystemMonitorStore.shared
    @ObservedObject private var fan = FanController.shared
    @ObservedObject private var theme = ThemeManager.shared

    let onClosePopover: () -> Void
    let onMeasuredHeight: (CGFloat) -> Void

    var body: some View {
        let snap = store.snapshot
        let batPct = snap.batteryPercent

        VStack(alignment: .leading, spacing: PanelMetrics.sectionSpacing) {
            if let pct = batPct {
                batteryHeader(snap: snap, pct: pct)
                powerFlowTrio(snap: snap)
                if snap.batteryHistory.count >= 2 {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text("电量变化趋势")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundColor(.secondary)
                            Spacer()
                            Text("\(pct)%")
                                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundColor(batteryTint(snap: snap, pct: pct))
                        }
                        MiniAreaChart(
                            values: snap.batteryHistory,
                            tint: batteryTint(snap: snap, pct: pct)
                        )
                        .frame(height: 36)
                    }
                    .padding(9)
                    .panelCardSurface(cornerRadius: PanelMetrics.tileCorner)
                }
                PanelSectionDivider()
                powerModeRow
                PanelSectionDivider()
                footerBar
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "powerplug.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(PanelPalette.ink)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("交流电源供电")
                            .font(.system(size: 13, weight: .semibold))
                        Text("当前设备未检测到内置电池")
                            .font(.system(size: 10.5))
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                }
                PanelSectionDivider()
                powerModeRow
                PanelSectionDivider()
                footerBar
            }
        }
        .padding(PanelMetrics.panelPadding)
        .frame(width: Self.panelWidth)
        .panelThemed()
        .onPanelHeightChange(onMeasuredHeight)
    }

    private func batteryTint(snap: SystemMetricsCollector.Snapshot, pct: Int) -> Color {
        if snap.batteryIsCharging { return PanelPalette.sageGreen }
        if store.isLowPowerMode { return PanelPalette.warmAmber }
        if snap.batteryExternalConnected { return pct >= 99 ? PanelPalette.sageGreen : theme.palette.cyan }
        if pct <= 10 { return PanelPalette.softRed }
        if pct <= 20 { return PanelPalette.warmAmber }
        return PanelPalette.sageGreen
    }

    private func batteryHeader(snap: SystemMetricsCollector.Snapshot, pct: Int) -> some View {
        let icon: String = {
            if snap.batteryIsCharging { return "battery.100.bolt" }
            if snap.batteryExternalConnected { return "powerplug.fill" }
            if pct <= 20 { return "battery.25" }
            if pct <= 60 { return "battery.50" }
            return "battery.100"
        }()
        let tint = batteryTint(snap: snap, pct: pct)
        let statusText: String = {
            if snap.batteryIsCharging { return "正在充电" }
            if snap.batteryExternalConnected {
                return snap.batteryFullyCharged ? "已充满 · 已连接电源" : "已连接电源（未在充电）"
            }
            if store.isLowPowerMode { return "使用电池 · 低电量模式" }
            return "使用电池"
        }()

        return HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(tint)

            VStack(alignment: .leading, spacing: 1.5) {
                Text("电池 · \(pct)%")
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text(statusText)
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
            }

            Spacer()

            if snap.batteryHealthPercent > 0 {
                VStack(alignment: .trailing, spacing: 1.5) {
                    Text("健康度 \(snap.batteryHealthPercent)%")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(.secondary)
                    if snap.batteryCycleCount > 0 {
                        Text("循环 \(snap.batteryCycleCount) 次")
                            .font(.system(size: 9.5))
                            .foregroundColor(.secondary.opacity(0.85))
                    }
                }
            }
        }
    }

    private func powerFlowTrio(snap: SystemMetricsCollector.Snapshot) -> some View {
        let chargerValue = snap.batteryExternalConnected
            ? MetricFormatters.formatWatts(snap.systemPowerInWatts)
            : "0.0 W"
        let chargerSub = snap.adapterMaxWatts > 0 ? "电源 \(snap.adapterMaxWatts)W" : "充电器输入"

        let batteryWattsValue: String = {
            if snap.batteryIsCharging {
                return MetricFormatters.formatWatts(snap.batteryPowerWatts, signed: true)
            } else if snap.batteryExternalConnected {
                return "0.0 W"
            } else {
                return MetricFormatters.formatWatts(snap.batteryPowerWatts, signed: true)
            }
        }()
        let batteryWattsSub = snap.batteryIsCharging ? "正在充电" : (snap.batteryExternalConnected ? "未在充电" : "电池放电")

        let systemWattsValue = snap.systemLoadWatts > 0.1
            ? MetricFormatters.formatWatts(snap.systemLoadWatts)
            : "-- W"

        return HStack(spacing: 6) {
            powerFlowCard(
                icon: "powerplug.fill",
                value: chargerValue,
                subtitle: chargerSub,
                tint: theme.palette.cyan,
                isActive: snap.batteryExternalConnected
            )
            powerFlowCard(
                icon: "battery.100",
                value: batteryWattsValue,
                subtitle: batteryWattsSub,
                tint: PanelPalette.sageGreen,
                isActive: snap.batteryIsCharging
            )
            powerFlowCard(
                icon: "laptopcomputer",
                value: systemWattsValue,
                subtitle: "整机功耗",
                tint: PanelPalette.ink,
                isActive: snap.systemLoadWatts > 0.5
            )
        }
    }

    private func powerFlowCard(
        icon: String,
        value: String,
        subtitle: String,
        tint: Color,
        isActive: Bool
    ) -> some View {
        VStack(spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundColor(isActive ? tint : .secondary)
                Text(value)
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Text(subtitle)
                .font(.system(size: 9))
                .foregroundColor(isActive ? .primary.opacity(0.75) : .secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 7)
        .padding(.horizontal, 4)
        .panelCardSurface(
            tint: tint,
            isActive: isActive,
            cornerRadius: 9
        )
    }

    private var powerModeRow: some View {
        HStack(spacing: 5) {
            Text("电源模式")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.secondary)
            Spacer()
            ForEach(FanController.PowerMode.allCases) { mode in
                let isActive = (mode == .low && store.isLowPowerMode)
                PanelPillButton(
                    title: mode.label,
                    isActive: isActive,
                    tint: nil,
                    fontSize: 10,
                    horizontalPadding: 7,
                    verticalPadding: 2.5
                ) {
                    fan.setPowerMode(mode) { _, _ in
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            store.sampleNow(allMetrics: true)
                        }
                    }
                }
                .disabled(fan.isBusy)
            }
        }
    }

    private var footerBar: some View {
        HStack {
            Button {
                onClosePopover()
                if let url = URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension") {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 10.5))
                    Text("电池设置…")
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundColor(.secondary)
            }
            .buttonStyle(.panelHover(cornerRadius: 6, washInset: 2))
            Spacer()
            Button {
                store.sampleNow(allMetrics: true)
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.panelHover(cornerRadius: 5, washInset: 2))
            .help("刷新电池状态")
        }
    }
}

// MARK: - Standalone Battery Tray Controller

@MainActor
final class BatteryTrayController: NSObject {
    private let panel: GlassPopoverPanel
    private let hostingVC: NSHostingController<BatteryPopoverView>
    private var lastMeasuredHeight: CGFloat = 240

    var onWillOpen: (() -> Void)?
    var isShown: Bool { panel.isShown }

    override init() {
        hostingVC = NSHostingController(rootView: BatteryPopoverView(onClosePopover: {}, onMeasuredHeight: { _ in }))
        panel = GlassPopoverPanel(contentViewController: hostingVC)
        super.init()

        hostingVC.rootView = BatteryPopoverView(
            onClosePopover: { [weak self] in self?.closePopover() },
            onMeasuredHeight: { [weak self] height in
                guard let self else { return }
                let clamped = max(140, min(BatteryPopoverView.maxPanelHeight, height))
                if abs(clamped - self.lastMeasuredHeight) > 2 {
                    self.lastMeasuredHeight = clamped
                    self.panel.updateSize(
                        NSSize(width: BatteryPopoverView.panelWidth, height: clamped),
                        animated: true
                    )
                }
            }
        )
    }

    func toggle(above taskbar: TaskbarPanel, anchor: NSView) {
        if panel.isShown {
            let same = panel.currentHost === taskbar
            closePopover()
            if same { return }
        }
        onWillOpen?()
        SystemMonitorStore.shared.sampleNow(allMetrics: true)
        panel.show(
            above: taskbar,
            anchor: anchor,
            size: NSSize(width: BatteryPopoverView.panelWidth, height: lastMeasuredHeight)
        )
    }

    func closePopover() {
        panel.closePanel()
    }

    func contextMenu() -> NSMenu {
        let menu = NSMenu()
        let lowPower = NSMenuItem(
            title: "低电量模式",
            action: #selector(handleToggleLowPower),
            keyEquivalent: ""
        )
        lowPower.target = self
        lowPower.state = SystemMonitorStore.shared.isLowPowerMode ? .on : .off
        menu.addItem(lowPower)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(
            title: "打开系统电池设置…",
            action: #selector(handleOpenSettings),
            keyEquivalent: ""
        )
        settingsItem.target = self
        menu.addItem(settingsItem)
        return menu
    }

    @objc private func handleToggleLowPower() {
        let next: FanController.PowerMode = SystemMonitorStore.shared.isLowPowerMode ? .auto : .low
        FanController.shared.setPowerMode(next) { _, _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                SystemMonitorStore.shared.sampleNow(allMetrics: true)
            }
        }
    }

    @objc private func handleOpenSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}
