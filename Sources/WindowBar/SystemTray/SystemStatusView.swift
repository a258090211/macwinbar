import Cocoa
import SwiftUI

// MARK: - Smooth Area Sparkline (Status Trio-inspired)

private struct MiniAreaChart: View {
    let values: [Double]
    let tint: Color

    @ObservedObject private var glassSettings = GlassMaterialSettings.shared

    var body: some View {
        GeometryReader { geo in
            let count = SystemMetricsCollector.historyCapacity
            let padded = Array(repeating: 0.0, count: max(0, count - values.count)) + values
            let w = max(1, geo.size.width)
            let h = max(1, geo.size.height)
            let stepX = padded.count > 1 ? w / CGFloat(padded.count - 1) : w
            let isSolid = PanelCardSurfaceMode.current(level: glassSettings.level) == .solid

            let points: [CGPoint] = padded.enumerated().map { idx, raw in
                let clamped = max(0.04, min(1.0, raw))
                let x = CGFloat(idx) * stepX
                let y = h - CGFloat(clamped) * (h - 2) - 1
                return CGPoint(x: x, y: y)
            }

            ZStack {
                // Under-curve gradient fill
                Path { path in
                    guard let first = points.first, let last = points.last else { return }
                    path.move(to: CGPoint(x: first.x, y: h))
                    path.addLine(to: first)
                    for pt in points.dropFirst() {
                        path.addLine(to: pt)
                    }
                    path.addLine(to: CGPoint(x: last.x, y: h))
                    path.closeSubpath()
                }
                .fill(
                    LinearGradient(
                        colors: [
                            tint.opacity(isSolid ? 0.34 : 0.45),
                            tint.opacity(isSolid ? 0.04 : 0.06)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

                // Crisp metric stroke
                Path { path in
                    guard let first = points.first else { return }
                    path.move(to: first)
                    for pt in points.dropFirst() {
                        path.addLine(to: pt)
                    }
                }
                .stroke(tint.opacity(0.92), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
        }
        .frame(height: 22)
    }
}

// MARK: - Popover SwiftUI View

struct SystemStatusPopoverView: View {
    @ObservedObject var store = SystemMonitorStore.shared
    @ObservedObject var fan = FanController.shared
    var onSizeMayChange: () -> Void = {}
    var onMeasuredHeight: (CGFloat) -> Void = { _ in }

    @State private var sliderRPM: Double = 3500
    @State private var isDraggingRPM: Bool = false
    @State private var showDisplaySettings: Bool = false
    @State private var showTrends: Bool = false

    private let columns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]

    var body: some View {
        let snap = store.snapshot

        VStack(spacing: PanelMetrics.sectionSpacing) {
            // 1. Top Open-Bottom Horseshoe Ring Strip (Status Trio HardwareRingStrip)
            hardwareRingStrip(snap: snap)

            // 2. Monochrome Compact Summary Info Bar (Status Trio CompactSummaryInfoBar)
            compactSummaryInfoBar(snap: snap)

            // Optional Live Area Trend Cards (CPU / RAM)
            if showTrends {
                HStack(spacing: 6) {
                    trendCard(
                        title: "CPU 趋势",
                        value: "\(snap.cpuPercent)%",
                        tint: loadColor(percent: snap.cpuPercent, warn: 75, high: 90, normal: PanelPalette.sageGreen),
                        history: snap.cpuHistory
                    )

                    let memTint: Color = store.memoryPressure == .critical
                        ? PanelPalette.softRed
                        : PanelPalette.warmAmber
                    trendCard(
                        title: "内存趋势",
                        value: String(format: "%.1fG", snap.memoryUsedGB),
                        tint: memTint,
                        history: snap.memoryHistory
                    )
                }
            }

            // 3. Battery & 3-Card Power Flow Section (exact Status Trio layout)
            if let batPct = snap.batteryPercent {
                PanelSectionDivider()
                batteryPowerSection(snap: snap, batPct: batPct)
            }

            // 4. Fan Control Section (borderless section separated by hairline)
            if let rpm = snap.fanRPM {
                PanelSectionDivider()
                fanControlSection(snap: snap, rpm: rpm)
            }

            // Optional Menu Bar Display Settings Drawer
            if showDisplaySettings {
                PanelSectionDivider()
                displaySettingsDrawer
            }

            // Minimal Monochrome Footer Bar
            PanelSectionDivider()
            HStack(spacing: 8) {
                Button {
                    showDisplaySettings.toggle()
                    DispatchQueue.main.async { onSizeMayChange() }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "menubar.rectangle")
                            .font(.system(size: 11))
                        Text("状态栏设置")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundColor(showDisplaySettings ? .primary : .secondary)
                }
                .buttonStyle(.panelHover(cornerRadius: 6, washInset: 4))

                Spacer()

                Button {
                    showTrends.toggle()
                    DispatchQueue.main.async { onSizeMayChange() }
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: "chart.xyaxis.line")
                            .font(.system(size: 10.5))
                        Text("趋势图")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundColor(showTrends ? .primary : .secondary)
                }
                .buttonStyle(.panelHover(cornerRadius: 6, washInset: 4))
            }
            .padding(.horizontal, 2)
        }
        .padding(PanelMetrics.panelPadding)
        .frame(width: 324)
        .fixedSize(horizontal: false, vertical: true)
        .onPanelHeightChange { height in
            onMeasuredHeight(height)
        }
        .onAppear {
            fan.refreshAuthStatus()
            let initialTarget = snap.fanTargetRPM > 0 ? Double(snap.fanTargetRPM) : Double(snap.fanRPM ?? 3000)
            sliderRPM = min(snap.fanMaxRPM, max(snap.fanMinRPM, initialTarget))
        }
        .onChange(of: snap.fanTargetRPM) { newTarget in
            if !isDraggingRPM && newTarget > 0 {
                sliderRPM = min(snap.fanMaxRPM, max(snap.fanMinRPM, Double(newTarget)))
            }
        }
        .onChange(of: store.config) { _ in
            DispatchQueue.main.async { onSizeMayChange() }
        }
    }

    // MARK: - Subviews

    private var displaySettingsDrawer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("底部任务栏显示项与顺序（从左到右）")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(.secondary)
                Spacer()
                if store.config.metricOrder != MenuBarMetricKind.allCases {
                    Button("重置顺序") {
                        store.config.resetMetricOrder()
                    }
                    .buttonStyle(.panelHover(cornerRadius: 5, washInset: 2))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(.primary)
                }
            }

            VStack(spacing: 3) {
                ForEach(Array(store.config.metricOrder.enumerated()), id: \.element.id) { idx, kind in
                    let enabled = store.config.isEnabled(kind)
                    HStack(spacing: 6) {
                        Button {
                            store.config.setEnabled(!enabled, for: kind)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: enabled ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 11))
                                    .foregroundColor(enabled ? .primary : .secondary.opacity(0.6))
                                Text(kind.label)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(enabled ? .primary : .secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.panelHover(cornerRadius: 5, washInset: 2))

                        HStack(spacing: 2) {
                            Button {
                                store.config.moveMetric(kind, by: -1)
                            } label: {
                                Image(systemName: "chevron.up")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .frame(width: 20, height: 18)
                                    .foregroundColor(idx == 0 ? .secondary.opacity(0.3) : .secondary)
                            }
                            .buttonStyle(.panelHover(cornerRadius: 4, washInset: 0))
                            .disabled(idx == 0)

                            Button {
                                store.config.moveMetric(kind, by: 1)
                            } label: {
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .frame(width: 20, height: 18)
                                    .foregroundColor(idx == store.config.metricOrder.count - 1 ? .secondary.opacity(0.3) : .secondary)
                            }
                            .buttonStyle(.panelHover(cornerRadius: 4, washInset: 0))
                            .disabled(idx == store.config.metricOrder.count - 1)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(enabled ? Color.primary.opacity(0.06) : Color.clear)
                    )
                }
            }

            HStack(spacing: 8) {
                PanelSegmentedBar(
                    options: [(true, "双行紧凑"), (false, "单行")],
                    selection: $store.config.stackedMenuBar
                )
                .frame(maxWidth: 132)

                PanelPillButton(
                    title: "图形",
                    isActive: store.config.graphicalBar,
                    fontSize: 10,
                    horizontalPadding: 7,
                    verticalPadding: 3.5
                ) {
                    store.config.graphicalBar.toggle()
                }

                Spacer(minLength: 0)

                Picker("", selection: $store.config.refreshInterval) {
                    Text("1s").tag(1.0)
                    Text("2s").tag(2.0)
                    Text("3s").tag(3.0)
                    Text("5s").tag(5.0)
                }
                .pickerStyle(.menu)
                .controlSize(.small)
                .frame(width: 52)
            }
        }
        .padding(9)
        .panelCardSurface(cornerRadius: PanelMetrics.cardCorner)
    }

    private func hardwareRingStrip(snap: SystemMetricsCollector.Snapshot) -> some View {
        let cpuTint = loadColor(percent: snap.cpuPercent, warn: 78, high: 92, normal: PanelPalette.sageGreen)
        let memTint: Color = store.memoryPressure == .critical
            ? PanelPalette.softRed
            : PanelPalette.warmAmber
        let diskTint = loadColor(percent: snap.diskUsedPercent, warn: 85, high: 95, normal: PanelPalette.neutralSilver)

        let cpuCenter: String = {
            if let temp = snap.temperatureCelsius {
                return "\(Int(temp.rounded()))°"
            }
            return "\(snap.cpuPercent)%"
        }()

        let ramCenter: String = {
            if let label = store.memoryPressure.label {
                return label
            }
            return "正常"
        }()

        return HStack(spacing: 6) {
            HardwareMetricRingView(
                label: "CPU",
                topText: "\(snap.cpuPercent)%",
                centerText: cpuCenter,
                progress: Double(snap.cpuPercent) / 100.0,
                tint: cpuTint
            )

            if let gpu = snap.gpuPercent {
                HardwareMetricRingView(
                    label: "GPU",
                    topText: "\(gpu)%",
                    centerText: "\(gpu)%",
                    progress: Double(gpu) / 100.0,
                    tint: loadColor(percent: gpu, warn: 78, high: 92, normal: PanelPalette.steelBlue)
                )
            }

            HardwareMetricRingView(
                label: "RAM",
                topText: "\(snap.memoryPercent)%",
                centerText: ramCenter,
                progress: Double(snap.memoryPercent) / 100.0,
                tint: memTint
            )

            HardwareMetricRingView(
                label: "SSD",
                topText: "\(snap.diskUsedPercent)%",
                centerText: "\(Int(snap.diskFreeGB.rounded()))GB",
                progress: Double(snap.diskUsedPercent) / 100.0,
                tint: diskTint
            )
        }
    }

    private func compactSummaryInfoBar(snap: SystemMetricsCollector.Snapshot) -> some View {
        HStack(spacing: 0) {
            summaryCell(
                icon: "arrow.down",
                value: MetricFormatters.formatRate(snap.netDownBytesPerSec)
            )

            summaryDivider

            summaryCell(
                icon: "arrow.up",
                value: MetricFormatters.formatRate(snap.netUpBytesPerSec)
            )

            if let rpm = snap.fanRPM {
                summaryDivider
                summaryCell(
                    icon: "fanblades",
                    value: "\(rpm) RPM"
                )
            } else if let temp = snap.temperatureCelsius {
                summaryDivider
                summaryCell(
                    icon: "thermometer.medium",
                    value: "\(Int(temp.rounded()))°C"
                )
            }

            if snap.systemLoadWatts > 0.5 {
                summaryDivider
                summaryCell(
                    icon: "bolt",
                    value: MetricFormatters.formatWatts(snap.systemLoadWatts)
                )
            }
        }
        .frame(height: 28)
        .panelCardSurface(cornerRadius: 9)
    }

    private var summaryDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.09))
            .frame(width: 1, height: 13)
    }

    private func summaryCell(icon: String, value: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 9, weight: .medium))
                .foregroundColor(.secondary)
            Text(value)
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundColor(.primary.opacity(0.88))
                .lineLimit(1)
                .minimumScaleFactor(0.78)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 3)
    }

    private func trendCard(
        title: String,
        value: String,
        tint: Color,
        history: [Double]
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(.secondary)
                Spacer()
                Text(value)
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(.primary.opacity(0.9))
            }

            MiniAreaChart(values: history, tint: tint)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .panelCardSurface(cornerRadius: 10)
    }

    private func batteryPowerSection(snap: SystemMetricsCollector.Snapshot, batPct: Int) -> some View {
        let batIcon = snap.batteryExternalConnected
            ? "battery.100.bolt"
            : (batPct <= 20 ? "battery.25" : (batPct <= 60 ? "battery.50" : "battery.100"))
        let batColor: Color = snap.batteryIsCharging
            ? PanelPalette.sageGreen
            : (batPct <= 10 ? PanelPalette.softRed : (batPct <= 20 ? PanelPalette.warmAmber : PanelPalette.sageGreen))

        let statusText: String = {
            if snap.batteryIsCharging { return "正在充电" }
            if snap.batteryExternalConnected { return snap.batteryFullyCharged ? "已充满 · 已连接电源" : "已连接电源" }
            return "使用电池"
        }()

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

        return VStack(spacing: 8) {
            // Header Row (clean, no outer box)
            HStack(spacing: 7) {
                Image(systemName: batIcon)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(batColor)

                VStack(alignment: .leading, spacing: 1) {
                    Text("电池 · \(batPct)%")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Text(statusText)
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                }

                Spacer()

                if snap.batteryHealthPercent > 0 {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text("健康 \(snap.batteryHealthPercent)%")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.secondary)
                        if snap.batteryCycleCount > 0 {
                            Text("循环 \(snap.batteryCycleCount) 次")
                                .font(.system(size: 9.5))
                                .foregroundColor(.secondary.opacity(0.8))
                        }
                    }
                }
            }

            // 3 Compact Power Flow Cards (Status Trio style)
            HStack(spacing: 6) {
                powerFlowCard(
                    icon: "powerplug.fill",
                    value: chargerValue,
                    subtitle: chargerSub,
                    tint: .clear,
                    isActive: false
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

            // Power Mode Row (minimal monochrome pills)
            HStack(spacing: 5) {
                Text("电源模式")
                    .font(.system(size: 10.5, weight: .medium))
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
                    .foregroundColor(isActive ? .primary : .secondary)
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

    private func fanControlSection(snap: SystemMetricsCollector.Snapshot, rpm: Int) -> some View {
        let activePreset = FanControlPreset.matching(
            isManual: snap.fanIsManual,
            targetRPM: snap.fanTargetRPM,
            maxRPM: snap.fanMaxRPM
        )

        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "fanblades")
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                Text("风扇")
                    .font(.system(size: 11.5, weight: .semibold))

                Text(snap.fanIsManual ? "手动" : "自动")
                    .font(.system(size: 9.5, weight: .medium))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color.primary.opacity(0.08))
                    )
                    .foregroundColor(.secondary)

                Spacer()

                Text("\(rpm) RPM")
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(.primary.opacity(0.9))
            }

            // 5 Presets
            HStack(spacing: 5) {
                ForEach(FanControlPreset.allCases) { preset in
                    let isSelected = (preset == activePreset)
                    PanelPillButton(
                        title: preset.shortLabel,
                        isActive: isSelected,
                        tint: isSelected && preset != .auto ? PanelPalette.warmAmber : nil,
                        fontSize: 10,
                        horizontalPadding: 4,
                        verticalPadding: 4,
                        expandWidth: true
                    ) {
                        applyPreset(preset)
                    }
                    .disabled(fan.isBusy)
                }
            }

            // Custom RPM Pure-White Slim Slider
            HStack(spacing: 8) {
                Image(systemName: "dial.low")
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)

                PanelCapsuleSlider(
                    value: $sliderRPM,
                    range: snap.fanMinRPM...max(snap.fanMinRPM + 500, snap.fanMaxRPM),
                    step: 100,
                    variant: .slim,
                    isDisabled: fan.isBusy
                ) { editing in
                    isDraggingRPM = editing
                    if !editing {
                        let target = Int(sliderRPM.rounded())
                        fan.setManualRPM(target) { _, _ in
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                store.sampleNow(allMetrics: true)
                            }
                        }
                    }
                }

                Text("\(Int(sliderRPM.rounded()))")
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(.secondary)
                    .frame(width: 38, alignment: .trailing)
            }

            // Auth status / Error row (only show if busy, error, or needs auth)
            if fan.isBusy || fan.lastError != nil || !fan.isAuthorized {
                HStack(spacing: 6) {
                    if fan.isBusy {
                        ProgressView().controlSize(.mini)
                        Text("正在写入 SMC…")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                    } else if let err = fan.lastError {
                        Text(err)
                            .font(.system(size: 10))
                            .foregroundColor(PanelPalette.warmAmber)
                            .lineLimit(1)
                    } else {
                        Text("首次调速需一次性管理员授权")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                    }

                    Spacer()

                    if !fan.isAuthorized {
                        PanelPillButton(
                            title: "授权免密",
                            isActive: true,
                            tint: nil,
                            fontSize: 10,
                            horizontalPadding: 7,
                            verticalPadding: 2.5
                        ) {
                            fan.installPasswordlessHelper { _, _ in
                                store.sampleNow(allMetrics: true)
                            }
                        }
                        .disabled(fan.isBusy)
                    }
                }
            }
        }
    }

    private func applyPreset(_ preset: FanControlPreset) {
        fan.applyPreset(preset) { _, _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                store.sampleNow(allMetrics: true)
            }
        }
    }

    private func loadColor(percent: Int, warn: Int, high: Int, normal: Color) -> Color {
        if percent >= high { return PanelPalette.softRed }
        if percent >= warn { return PanelPalette.warmAmber }
        return normal
    }
}

// MARK: - Menu Bar Controller


// MARK: - Bottom Taskbar System Monitor Metric Cells & Standalone Controller

struct TrayMetricCell: Equatable {
    enum AlertLevel: Equatable {
        case normal, warning, critical, manual
    }
    enum Graphic: Equatable {
        case none
        case sparkline([Double])
        case cpuChip(Double)
        case memoryBars(Double)
        case thermometer(Double)
        case fanBlades(progress: Double, manual: Bool)
        case gpuArc(Double)
        case diskDrive(Double)
        case networkArrows(downActive: Bool, upActive: Bool)
        case battery(percent: Int, charging: Bool, external: Bool, lowPower: Bool)
    }
    let label: String
    let value: String
    let alert: AlertLevel
    var graphic: Graphic = .none
}

enum SystemMonitorTrayFormatter {
    static func cells(snapshot snap: SystemMetricsCollector.Snapshot, config: SystemMonitorConfig, isLowPower: Bool) -> [TrayMetricCell] {
        var result: [TrayMetricCell] = []
        for kind in config.metricOrder where config.isEnabled(kind) {
            switch kind {
            case .cpu:
                let alert: TrayMetricCell.AlertLevel = snap.cpuPercent >= 90 ? .critical : (snap.cpuPercent >= 75 ? .warning : .normal)
                result.append(TrayMetricCell(label: "CPU", value: "\(snap.cpuPercent)%", alert: alert, graphic: .cpuChip(Double(snap.cpuPercent) / 100.0)))
            case .memory:
                let alert: TrayMetricCell.AlertLevel = snap.memoryPercent >= 90 ? .critical : (snap.memoryPercent >= 78 ? .warning : .normal)
                result.append(TrayMetricCell(label: "MEM", value: "\(snap.memoryPercent)%", alert: alert, graphic: .memoryBars(Double(snap.memoryPercent) / 100.0)))
            case .temperature:
                if let temp = snap.temperatureCelsius {
                    let t = Int(temp.rounded())
                    let alert: TrayMetricCell.AlertLevel = t >= 85 ? .critical : (t >= 72 ? .warning : .normal)
                    let norm = max(0.08, min(1.0, (temp - 30.0) / 70.0))
                    result.append(TrayMetricCell(label: "TMP", value: "\(t)°", alert: alert, graphic: .thermometer(norm)))
                }
            case .fan:
                if let rpm = snap.fanRPM {
                    let text = snap.fanIsManual ? "M\(MetricFormatters.formatRPM(rpm))" : MetricFormatters.formatRPM(rpm)
                    let maxRPM = max(2000, snap.fanMaxRPM)
                    let norm = max(0.08, min(1.0, Double(rpm) / Double(maxRPM)))
                    result.append(TrayMetricCell(label: "FAN", value: text, alert: snap.fanIsManual ? .manual : .normal, graphic: .fanBlades(progress: norm, manual: snap.fanIsManual)))
                }
            case .battery:
                if let bat = snap.batteryPercent {
                    let alert: TrayMetricCell.AlertLevel
                    if bat <= 20 && !snap.batteryIsCharging && !snap.batteryExternalConnected {
                        alert = .critical
                    } else if isLowPower {
                        alert = .warning
                    } else {
                        alert = .normal
                    }
                    result.append(TrayMetricCell(
                        label: "BAT",
                        value: "\(bat)%",
                        alert: alert,
                        graphic: .battery(
                            percent: bat,
                            charging: snap.batteryIsCharging,
                            external: snap.batteryExternalConnected,
                            lowPower: isLowPower
                        )
                    ))
                }
            case .gpu:
                if let gpu = snap.gpuPercent {
                    let alert: TrayMetricCell.AlertLevel = gpu >= 88 ? .critical : (gpu >= 72 ? .warning : .normal)
                    result.append(TrayMetricCell(label: "GPU", value: "\(gpu)%", alert: alert, graphic: .gpuArc(Double(gpu) / 100.0)))
                }
            case .disk:
                let alert: TrayMetricCell.AlertLevel = snap.diskUsedPercent >= 92 ? .critical : (snap.diskUsedPercent >= 82 ? .warning : .normal)
                result.append(TrayMetricCell(label: "DSK", value: "\(snap.diskUsedPercent)%", alert: alert, graphic: .diskDrive(Double(snap.diskUsedPercent) / 100.0)))
            case .network:
                let downActive = snap.netDownBytesPerSec >= 1024
                let upActive = snap.netUpBytesPerSec >= 1024
                result.append(TrayMetricCell(label: "NET", value: MetricFormatters.formatRate(snap.netDownBytesPerSec), alert: .normal, graphic: .networkArrows(downActive: downActive, upActive: upActive)))
            }
        }
        if result.isEmpty {
            result.append(TrayMetricCell(label: "CPU", value: "\(snap.cpuPercent)%", alert: .normal, graphic: .cpuChip(Double(snap.cpuPercent) / 100.0)))
        }
        return result
    }

    static func graphicWidth(for graphic: TrayMetricCell.Graphic) -> CGFloat {
        switch graphic {
        case .none: return 0
        case .sparkline: return 22
        case .cpuChip: return 16
        case .memoryBars: return 14
        case .thermometer: return 11
        case .fanBlades: return 16
        case .gpuArc: return 16
        case .diskDrive: return 16
        case .networkArrows: return 12
        case .battery: return 23
        }
    }

    static func preferredWidth(cells: [TrayMetricCell], stacked: Bool, compact: Bool, graphical: Bool = true) -> CGFloat {
        let cellGap: CGFloat = stacked ? 8 : 9
        let padX: CGFloat = 12
        let useStacked = stacked && !compact
        let useGraphical = graphical && !compact
        let valFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        let lblFont = NSFont.systemFont(ofSize: useStacked ? 8.0 : 9.5, weight: .medium)
        var total: CGFloat = padX
        for (idx, cell) in cells.enumerated() {
            if idx > 0 { total += cellGap }
            let gw = useGraphical ? graphicWidth(for: cell.graphic) : 0
            let gGap: CGFloat = gw > 0 ? 4 : 0
            if useGraphical, case .battery = cell.graphic {
                let vw = ceil((cell.value as NSString).size(withAttributes: [.font: valFont]).width)
                total += gw + gGap + vw
            } else if useStacked {
                let lw = ceil((cell.label as NSString).size(withAttributes: [.font: lblFont]).width)
                let vw = ceil((cell.value as NSString).size(withAttributes: [.font: valFont]).width)
                total += gw + gGap + max(24, max(lw, vw))
            } else {
                let combined = "\(cell.label) \(cell.value)" as NSString
                let cw = ceil(combined.size(withAttributes: [.font: valFont]).width)
                total += gw + gGap + cw
            }
        }
        return min(380, max(44, ceil(total)))
    }
}

private struct SystemMonitorPopoverContainer: View {
    var onSizeMayChange: () -> Void
    var onMeasuredHeight: (CGFloat) -> Void

    static let panelWidth: CGFloat = 336
    static let maxPanelHeight: CGFloat = 580

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            SystemStatusPopoverView(
                onSizeMayChange: onSizeMayChange,
                onMeasuredHeight: { _ in }
            )
            .padding(.horizontal, PanelMetrics.panelPadding)
            .padding(.vertical, 12)
            .onPanelHeightChange { h in
                let target = min(Self.maxPanelHeight, max(240, ceil(h)))
                onMeasuredHeight(target)
            }
        }
        .frame(width: Self.panelWidth)
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

final class SystemMonitorTrayController: NSObject {
    private let panel: GlassPopoverPanel
    private let hostingVC: NSHostingController<SystemMonitorPopoverContainer>
    private var lastMeasuredHeight: CGFloat = 420

    var onWillOpen: (() -> Void)?
    var isShown: Bool { panel.isShown }

    override init() {
        hostingVC = NSHostingController(
            rootView: SystemMonitorPopoverContainer(onSizeMayChange: {}, onMeasuredHeight: { _ in })
        )
        panel = GlassPopoverPanel(contentViewController: hostingVC)
        super.init()

        hostingVC.rootView = SystemMonitorPopoverContainer(
            onSizeMayChange: { [weak self] in self?.resizeIfNeeded() },
            onMeasuredHeight: { [weak self] height in
                guard let self else { return }
                let clamped = max(240, min(SystemMonitorPopoverContainer.maxPanelHeight, height))
                if abs(clamped - self.lastMeasuredHeight) > 2 {
                    self.lastMeasuredHeight = clamped
                    self.panel.updateSize(
                        NSSize(width: SystemMonitorPopoverContainer.panelWidth, height: clamped),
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
        FanController.shared.refreshAuthStatus()
        panel.show(
            above: taskbar,
            anchor: anchor,
            size: NSSize(width: SystemMonitorPopoverContainer.panelWidth, height: lastMeasuredHeight)
        )
    }

    func closePopover() {
        panel.closePanel()
    }

    private func resizeIfNeeded() {
        panel.updateSize(
            NSSize(width: SystemMonitorPopoverContainer.panelWidth, height: lastMeasuredHeight),
            animated: true
        )
    }
}
