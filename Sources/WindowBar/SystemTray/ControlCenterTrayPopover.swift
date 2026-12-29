import Cocoa
import SwiftUI

enum ControlCenterTab: Int, CaseIterable, Identifiable {
    case controlCenter = 0
    case connectivity = 1

    var id: Int { rawValue }
    var label: String {
        switch self {
        case .controlCenter: return "控制"
        case .connectivity: return "连接"
        }
    }

    var icon: String {
        switch self {
        case .controlCenter: return "slider.horizontal.3"
        case .connectivity: return "antenna.radiowaves.left.and.right"
        }
    }
}

final class ControlCenterModel: ObservableObject {
    @Published var isCaffeinateOn: Bool = false
    @Published var caffeinateLabel: String = ""
    @Published var preventDisplaySleep: Bool = true
    @Published var desktopIconsVisible: Bool = true
    @Published var hiddenFilesVisible: Bool = false
    @Published var isDarkMode: Bool = false
    @Published var nightShiftAvailable: Bool = false
    @Published var nightShiftEnabled: Bool = false
    @Published var trueToneAvailable: Bool = false
    @Published var trueToneEnabled: Bool = false
    @Published var displays: [DisplayEntry] = []
    @Published var hiDPIStatusMessage: String = ""
    @Published var kbdAvailable: Bool = false
    @Published var kbdBrightness: Double = 0
    @Published var selectedTab: ControlCenterTab = .controlCenter

    func refresh() {
        let hw = HardwareControl.shared
        let visual = SystemVisualController.shared

        isCaffeinateOn = hw.isCaffeinateOn
        caffeinateLabel = hw.caffeinateRemainingLabel
        preventDisplaySleep = hw.preventDisplaySleep
        desktopIconsVisible = hw.isDesktopIconsVisible()
        hiddenFilesVisible = hw.isHiddenFilesVisible()

        isDarkMode = visual.isDarkMode
        nightShiftAvailable = visual.isNightShiftAvailable
        nightShiftEnabled = visual.isNightShiftEnabled
        trueToneAvailable = visual.isTrueToneAvailable
        trueToneEnabled = visual.isTrueToneEnabled

        displays = hw.listDisplays()

        if let kbd = hw.kbdGet() {
            kbdAvailable = true
            kbdBrightness = kbd
        } else {
            kbdAvailable = false
        }

        WiFiController.shared.refresh()
        BluetoothController.shared.refresh()
        AudioController.shared.refresh()
        AppVolumeController.shared.refresh()
        InputSourceController.shared.refresh()
        ProxyVPNController.shared.refresh()

        hw.probeExternalDDCAsync { [weak self] in
            self?.displays = hw.listDisplays()
        }
    }
}

struct ControlCenterView: View {
    @ObservedObject var model: ControlCenterModel
    @ObservedObject var wifi = WiFiController.shared
    @ObservedObject var bluetooth = BluetoothController.shared
    @ObservedObject var audio = AudioController.shared
    @ObservedObject var appVolume = AppVolumeController.shared
    @ObservedObject var inputSource = InputSourceController.shared
    @ObservedObject var proxy = ProxyVPNController.shared
    @ObservedObject var glassSettings = GlassMaterialSettings.shared
    @ObservedObject private var themeManager = ThemeManager.shared
    @State private var showGlassDrawer = false
    @State private var showDisplayAdvancedDrawer = false
    @State private var showAppVolumeMixer = false
    @State private var showProxyAPIConfig = false
    @State private var showProxyNodes = false
    @State private var passwordTargetSSID: String? = nil
    @State private var wifiPasswordInput: String = ""
    var onClosePopover: () -> Void
    var onSizeMayChange: () -> Void = {}
    var onMeasuredHeight: (CGFloat) -> Void = { _ in }

    static let panelWidth: CGFloat = 348
    static let maxPanelHeight: CGFloat = 600
    static let topChromeHeight: CGFloat = 52
    static let bottomChromeHeight: CGFloat = 36
    static var chromeHeight: CGFloat { topChromeHeight + bottomChromeHeight }

    @State private var contentHeight: CGFloat = 420

    private var primaryTabItems: [PanelPrimaryTabItem<ControlCenterTab>] {
        ControlCenterTab.allCases.map {
            PanelPrimaryTabItem(value: $0, title: $0.label, icon: $0.icon)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                PanelPrimaryTabBar(items: primaryTabItems, selection: $model.selectedTab)
                    .padding(.horizontal, PanelMetrics.panelPadding)
                    .padding(.top, 10)
                    .padding(.bottom, 8)
                PanelSectionDivider()
                    .padding(.horizontal, PanelMetrics.panelPadding)
            }
            .frame(height: Self.topChromeHeight, alignment: .bottom)

            ScrollView(.vertical, showsIndicators: false) {
                Group {
                    switch model.selectedTab {
                    case .controlCenter:
                        mainControlCenterBody
                    case .connectivity:
                        connectivityBody
                    }
                }
                .padding(.horizontal, PanelMetrics.panelPadding)
                .padding(.vertical, 10)
                .onPanelHeightChange { h in
                    let clampedContent = max(180, ceil(h))
                    if abs(clampedContent - contentHeight) > 0.5 {
                        contentHeight = clampedContent
                    }
                    let targetTotal = min(Self.maxPanelHeight, clampedContent + Self.chromeHeight)
                    onMeasuredHeight(targetTotal)
                }
            }
            .frame(maxHeight: .infinity)

            VStack(spacing: 0) {
                PanelSectionDivider()
                    .padding(.horizontal, PanelMetrics.panelPadding)
                footerBar
                    .padding(.horizontal, PanelMetrics.panelPadding + 2)
                    .frame(maxHeight: .infinity)
            }
            .frame(height: Self.bottomChromeHeight)
        }
        .frame(width: Self.panelWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .onChange(of: model.selectedTab) { _, newTab in
            if newTab == .connectivity {
                wifi.refresh()
                if wifi.isPoweredOn && wifi.networks.isEmpty { wifi.scanNetworks() }
                bluetooth.refresh()
                audio.refresh()
                proxy.refresh()
            }
            DispatchQueue.main.async { onSizeMayChange() }
        }
    }

    // MARK: - Tab 1: Control Center

    private var mainControlCenterBody: some View {
        VStack(spacing: PanelMetrics.sectionSpacing) {
            // 0. Quick Connectivity Row (Wi-Fi + Bluetooth)
            HStack(spacing: 8) {
                connectivityQuickCard(
                    icon: wifi.isPoweredOn ? "wifi" : "wifi.slash",
                    title: "Wi-Fi",
                    subtitle: wifi.isPoweredOn ? (wifi.currentSSID ?? "已开启") : "已关闭",
                    isActive: wifi.isPoweredOn,
                    onToggle: { wifi.setPower(!wifi.isPoweredOn) },
                    onDetail: { model.selectedTab = .connectivity }
                )

                connectivityQuickCard(
                    icon: bluetooth.isPoweredOn ? "dot.radiowaves.left.and.right" : "bolt.slash",
                    title: "蓝牙",
                    subtitle: bluetoothSubtitle,
                    isActive: bluetooth.isPoweredOn,
                    onToggle: { bluetooth.setPower(!bluetooth.isPoweredOn) },
                    onDetail: { model.selectedTab = .connectivity }
                )
            }

            // 0.5 Quick Proxy / VPN Card
            proxyQuickCard

            // 1. System Volume + Output Picker
            VStack(spacing: 4) {
                HStack(spacing: 5) {
                    Button {
                        audio.toggleMute()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: audio.volumeSymbol)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(audio.isMuted ? PanelPalette.softRed : .secondary)
                                .frame(width: 14)
                            Text("声音")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(.primary)
                        }
                    }
                    .buttonStyle(.panelHover(cornerRadius: 5, washInset: 2))

                    Spacer(minLength: 4)

                    Menu {
                        ForEach(audio.outputDevices) { dev in
                            Button {
                                audio.selectOutputDevice(dev.id)
                            } label: {
                                if dev.isDefault {
                                    Label(dev.name, systemImage: "checkmark")
                                } else {
                                    Label(dev.name, systemImage: dev.symbolName)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Text(audio.defaultOutputName)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundColor(.secondary)
                        }
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(Color.primary.opacity(0.06))
                        )
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()

                    Text(audio.isMuted ? "静音" : "\(Int((audio.volume * 100).rounded()))%")
                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                        .frame(minWidth: 34, alignment: .trailing)

                    Button {
                        showAppVolumeMixer.toggle()
                        if showAppVolumeMixer { appVolume.refresh() }
                        DispatchQueue.main.async { onSizeMayChange() }
                    } label: {
                        Image(systemName: "slider.vertical.3")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(showAppVolumeMixer ? PanelPalette.ink : .secondary)
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.panelHover(cornerRadius: 5, washInset: 1))
                    .help("按媒体/应用单独调节音量")
                }

                if audio.canControlVolume {
                    HStack(spacing: 7) {
                        Image(systemName: "speaker.fill")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                            .frame(width: 14)

                        PanelCapsuleSlider(
                            value: Binding(
                                get: { Double(audio.volume) * 100 },
                                set: { audio.setVolume(Float($0 / 100.0)) }
                            ),
                            range: 0...100,
                            variant: .slim
                        )
                    }
                }

                // Expandable Per-App / Per-Media Volume Mixer
                if showAppVolumeMixer {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text("应用音量（按媒体独立调节）")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundColor(.secondary)
                            Spacer()
                            Button {
                                appVolume.refresh()
                            } label: {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 10))
                                    .foregroundColor(.secondary)
                            }
                            .buttonStyle(.panelHover(cornerRadius: 4, washInset: 2))
                        }

                        if appVolume.sessions.isEmpty {
                            Text("当前没有正在发声的媒体或应用")
                                .font(.system(size: 10.5))
                                .foregroundColor(.secondary)
                                .padding(.vertical, 2)
                        } else {
                            ForEach(appVolume.sessions) { session in
                                HStack(spacing: 6) {
                                    Image(nsImage: appVolume.icon(for: session))
                                        .resizable()
                                        .frame(width: 16, height: 16)

                                    Button {
                                        appVolume.toggleMute(for: session)
                                    } label: {
                                        Image(systemName: session.isMuted || session.volume <= 0.005 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                            .font(.system(size: 10))
                                            .foregroundColor(session.isMuted ? PanelPalette.softRed : .secondary)
                                            .frame(width: 14, height: 14)
                                    }
                                    .buttonStyle(.plain)

                                    Text(session.name)
                                        .font(.system(size: 10.5, weight: .medium))
                                        .lineLimit(1)
                                        .frame(width: 66, alignment: .leading)

                                    PanelCapsuleSlider(
                                        value: Binding(
                                            get: { session.isMuted ? 0 : Double(session.volume) * 100 },
                                            set: { appVolume.setVolume(Float($0 / 100.0), for: session) }
                                        ),
                                        range: 0...100,
                                        variant: .slim
                                    )

                                    Text(session.isMuted ? "静音" : "\(Int((session.volume * 100).rounded()))%")
                                        .font(.system(size: 10, weight: .medium, design: .rounded))
                                        .monospacedDigit()
                                        .foregroundColor(.secondary)
                                        .frame(width: 30, alignment: .trailing)
                                }
                            }
                        }

                        if !appVolume.statusMessage.isEmpty {
                            Text(appVolume.statusMessage)
                                .font(.system(size: 9.5))
                                .foregroundColor(PanelPalette.warmAmber)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(8)
                    .panelCardSurface(cornerRadius: 9)
                }

                // Quick Input Source Switcher Row
                if inputSource.sources.count > 1 {
                    HStack(spacing: 5) {
                        Image(systemName: "globe")
                            .font(.system(size: 10.5))
                            .foregroundColor(.secondary)
                            .frame(width: 14)
                        Text("输入法")
                            .font(.system(size: 10.5))
                            .foregroundColor(.secondary)
                        Spacer()
                        ForEach(inputSource.sources.prefix(4)) { src in
                            PanelPillButton(
                                title: src.shortBadge,
                                isActive: src.isSelected,
                                tint: nil,
                                fontSize: 10,
                                horizontalPadding: 7,
                                verticalPadding: 2.5
                            ) {
                                inputSource.select(id: src.id)
                            }
                            .help(src.name)
                        }
                    }
                    .padding(.top, 2)
                }
            }

            PanelSectionDivider()

            // 2. Quick Action Grid
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    PanelQuickActionTile(
                        icon: model.isCaffeinateOn ? "cup.and.saucer.fill" : "cup.and.saucer",
                        title: "防休眠",
                        subtitle: model.isCaffeinateOn ? model.caffeinateLabel : "已关闭",
                        isActive: model.isCaffeinateOn
                    ) {
                        HardwareControl.shared.toggleCaffeinate()
                        model.refresh()
                    }

                    PanelQuickActionTile(
                        icon: model.preventDisplaySleep ? "display" : "moon.zzz",
                        title: "防锁屏",
                        subtitle: model.preventDisplaySleep ? "已开启" : "仅防休眠",
                        isActive: model.preventDisplaySleep
                    ) {
                        HardwareControl.shared.preventDisplaySleep.toggle()
                        model.refresh()
                    }

                    PanelQuickActionTile(
                        icon: model.desktopIconsVisible ? "macwindow" : "eye.slash",
                        title: "桌面图标",
                        subtitle: model.desktopIconsVisible ? "显示中" : "已隐藏",
                        isActive: !model.desktopIconsVisible
                    ) {
                        _ = HardwareControl.shared.toggleDesktopIcons()
                        model.refresh()
                    }

                    PanelQuickActionTile(
                        icon: model.isDarkMode ? "moon.fill" : "sun.max",
                        title: "深色模式",
                        subtitle: model.isDarkMode ? "已开启" : "已关闭",
                        isActive: model.isDarkMode,
                        useNeutralActive: true
                    ) {
                        SystemVisualController.shared.toggleDarkMode()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { model.refresh() }
                    }
                }

                HStack(spacing: 6) {
                    PanelQuickActionTile(
                        icon: model.hiddenFilesVisible ? "doc.text.magnifyingglass" : "doc",
                        title: "隐藏文件",
                        subtitle: model.hiddenFilesVisible ? "已显示" : "已隐藏",
                        isActive: model.hiddenFilesVisible
                    ) {
                        _ = HardwareControl.shared.toggleHiddenFiles()
                        model.refresh()
                    }

                    if model.nightShiftAvailable {
                        PanelQuickActionTile(
                            icon: model.nightShiftEnabled ? "sunset.fill" : "sunset",
                            title: "夜览",
                            subtitle: model.nightShiftEnabled ? "已开启" : "已关闭",
                            isActive: model.nightShiftEnabled
                        ) {
                            SystemVisualController.shared.toggleNightShift()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { model.refresh() }
                        }
                    }

                    if model.trueToneAvailable {
                        PanelQuickActionTile(
                            icon: model.trueToneEnabled ? "sun.and.horizon.fill" : "sun.and.horizon",
                            title: "原彩",
                            subtitle: model.trueToneEnabled ? "已开启" : "已关闭",
                            isActive: model.trueToneEnabled
                        ) {
                            SystemVisualController.shared.toggleTrueTone()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { model.refresh() }
                        }
                    }

                    PanelQuickActionTile(
                        icon: "sparkles",
                        title: "清洁屏幕",
                        subtitle: "点按执行",
                        isActive: false
                    ) {
                        onClosePopover()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                            HardwareControl.shared.startCleanMode()
                        }
                    }
                }

                HStack(spacing: 5) {
                    Text("防休眠定时")
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                    Spacer()
                    ForEach([("常驻", 0), ("30m", 1800), ("1h", 3600), ("2h", 7200)], id: \.0) { item in
                        PanelPillButton(
                            title: item.0,
                            isActive: model.isCaffeinateOn && model.caffeinateLabel == item.0,
                            tint: nil,
                            fontSize: 10,
                            horizontalPadding: 7,
                            verticalPadding: 2.5
                        ) {
                            HardwareControl.shared.startCaffeinate(seconds: item.1)
                            model.refresh()
                        }
                    }
                }
                .padding(.top, 2)
                .padding(.horizontal, 2)
            }

            PanelSectionDivider()

            // 3. Display Brightness, DDC Volume, EDR & Keyboard Backlight
            VStack(alignment: .leading, spacing: 9) {
                let externalDisplays = model.displays.filter { !$0.isBuiltin }

                ForEach($model.displays) { $entry in
                    VStack(spacing: 4) {
                        HStack(spacing: 5) {
                            Image(systemName: entry.isBuiltin ? "laptopcomputer" : "display")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(.secondary)
                                .frame(width: 14)

                            Text(entry.name)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(.primary)
                                .lineLimit(1)

                            Spacer(minLength: 4)

                            if entry.supportsEDR {
                                Button {
                                    let next = ExtraBrightnessManager.shared.toggleExtraBrightness(for: entry.id)
                                    entry.edrBoost = next
                                } label: {
                                    Image(systemName: entry.edrBoost > 1.02 ? "sun.max.trianglebadge.exclamationmark.fill" : "sun.max.trianglebadge.exclamationmark")
                                        .font(.system(size: 11))
                                        .foregroundColor(entry.edrBoost > 1.02 ? PanelPalette.ink : .secondary)
                                        .frame(width: 18, height: 18)
                                }
                                .buttonStyle(.panelHover(cornerRadius: 5, washInset: 1))
                                .help("XDR/HDR 超亮模式")
                            }

                            if !entry.isBuiltin && entry.usesDDC {
                                Menu {
                                    ForEach(NativeDDC.InputSource.allCases) { src in
                                        Button {
                                            HardwareControl.shared.setDisplayInputSource(entry, source: src)
                                            entry.inputSource = src.rawValue
                                        } label: {
                                            if let cur = entry.inputSource, (cur & 0xFF) == src.rawValue {
                                                Label(src.label, systemImage: "checkmark")
                                            } else {
                                                Text(src.label)
                                            }
                                        }
                                    }
                                } label: {
                                    Image(systemName: "rectangle.connected.to.line.below")
                                        .font(.system(size: 10.5))
                                        .foregroundColor(.secondary)
                                        .frame(width: 18, height: 18)
                                }
                                .menuStyle(.borderlessButton)
                                .panelHoverHighlight(cornerRadius: 5, washInset: 1)
                                .fixedSize()
                                .help("切换外接显示器信号输入源")
                            }

                            if !entry.isBuiltin && entry.id == externalDisplays.first?.id {
                                Button {
                                    showDisplayAdvancedDrawer.toggle()
                                    DispatchQueue.main.async { onSizeMayChange() }
                                } label: {
                                    Image(systemName: "gearshape")
                                        .font(.system(size: 11))
                                        .foregroundColor(showDisplayAdvancedDrawer ? PanelPalette.ink : .secondary)
                                        .frame(width: 18, height: 18)
                                }
                                .buttonStyle(.panelHover(cornerRadius: 5, washInset: 1))
                                .help("分辨率与 HiDPI 设置")
                            }

                            Text("\(Int(entry.brightness.rounded()))%")
                                .font(.system(size: 10.5, weight: .medium, design: .rounded))
                                .monospacedDigit()
                                .foregroundColor(.secondary)
                                .frame(minWidth: 34, alignment: .trailing)
                        }

                        HStack(spacing: 7) {
                            Image(systemName: "sun.max")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(.secondary)
                                .frame(width: 14)

                            PanelCapsuleSlider(
                                value: Binding(
                                    get: { entry.brightness },
                                    set: { newVal in
                                        entry.brightness = newVal
                                        HardwareControl.shared.setDisplayBrightness(entry, percent: newVal)
                                    }
                                ),
                                range: HardwareControl.shared.brightnessRange(for: entry),
                                variant: .slim
                            )
                        }

                        if entry.supportsEDR && entry.edrBoost > 1.02 {
                            HStack(spacing: 7) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 10.5))
                                    .foregroundColor(PanelPalette.ink)
                                    .frame(width: 14)

                                PanelCapsuleSlider(
                                    value: Binding(
                                        get: { entry.edrBoost },
                                        set: { newVal in
                                            entry.edrBoost = newVal
                                            ExtraBrightnessManager.shared.setBoost(for: entry.id, boost: newVal)
                                        }
                                    ),
                                    range: 1.0...max(1.2, entry.maxEDRHeadroom),
                                    variant: .slim,
                                    tint: nil
                                )

                                Text("\(Int((entry.edrBoost * 100).rounded()))%")
                                    .font(.system(size: 10, weight: .medium, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundColor(PanelPalette.ink)
                                    .frame(minWidth: 34, alignment: .trailing)
                            }
                        }

                        if !entry.isBuiltin && entry.usesDDC, let vol = entry.volume {
                            HStack(spacing: 7) {
                                Button {
                                    let muted = HardwareControl.shared.toggleDisplayMute(entry)
                                    entry.isMuted = muted
                                } label: {
                                    Image(systemName: entry.isMuted || vol <= 0 ? "speaker.slash" : "speaker.wave.2")
                                        .font(.system(size: 11))
                                        .foregroundColor(entry.isMuted ? PanelPalette.softRed : .secondary)
                                        .frame(width: 14, height: 16)
                                }
                                .buttonStyle(.panelHover(cornerRadius: 5, washInset: 1))

                                PanelCapsuleSlider(
                                    value: Binding(
                                        get: { entry.volume ?? 0 },
                                        set: { newVal in
                                            entry.volume = newVal
                                            if newVal > 0 { entry.isMuted = false }
                                            HardwareControl.shared.setDisplayVolume(entry, percent: newVal)
                                        }
                                    ),
                                    range: 0...100,
                                    variant: .slim
                                )

                                Text(entry.isMuted ? "静音" : "\(Int(vol.rounded()))%")
                                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundColor(.secondary)
                                    .frame(minWidth: 34, alignment: .trailing)
                            }
                        }
                    }
                }

                if showDisplayAdvancedDrawer && !externalDisplays.isEmpty {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("外接屏分辨率与 HiDPI 平滑缩放")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(.secondary)

                        ForEach(externalDisplays) { ext in
                            let modes = HiDPIManager.shared.availableResolutions(for: ext.id)
                            let hasOverride = HiDPIManager.shared.hasMacKitOverride(for: ext.id)
                            HStack(spacing: 5) {
                                Text(ext.name)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .lineLimit(1)
                                Spacer(minLength: 4)

                                if !modes.isEmpty {
                                    Menu {
                                        ForEach(modes) { opt in
                                            Button {
                                                _ = HiDPIManager.shared.applyResolution(opt, for: ext.id)
                                                model.refresh()
                                            } label: {
                                                if opt.isCurrent {
                                                    Label(opt.label, systemImage: "checkmark")
                                                } else {
                                                    Text(opt.label)
                                                }
                                            }
                                        }
                                    } label: {
                                        Text(modes.first(where: { $0.isCurrent })?.label ?? "分辨率")
                                            .font(.system(size: 9.5, weight: .medium))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 2)
                                            .background(
                                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                    .fill(Color.primary.opacity(0.07))
                                            )
                                    }
                                    .menuStyle(.borderlessButton)
                                    .fixedSize()
                                }

                                PanelPillButton(
                                    title: hasOverride ? "还原HiDPI" : "注入HiDPI",
                                    isActive: true,
                                    tint: hasOverride ? PanelPalette.warmAmber : nil,
                                    fontSize: 9.5,
                                    horizontalPadding: 6,
                                    verticalPadding: 2
                                ) {
                                    if hasOverride {
                                        HiDPIManager.shared.removeHiDPIOverride(for: ext.id) { _, msg in
                                            model.hiDPIStatusMessage = msg
                                            model.refresh()
                                            DispatchQueue.main.async { onSizeMayChange() }
                                        }
                                    } else {
                                        HiDPIManager.shared.installSmoothHiDPIOverride(for: ext.id, displayName: ext.name) { _, msg in
                                            model.hiDPIStatusMessage = msg
                                            model.refresh()
                                            DispatchQueue.main.async { onSizeMayChange() }
                                        }
                                    }
                                }
                            }
                        }

                        if !model.hiDPIStatusMessage.isEmpty {
                            Text(model.hiDPIStatusMessage)
                                .font(.system(size: 10))
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(9)
                    .panelCardSurface(cornerRadius: 9)
                }

                if model.kbdAvailable {
                    VStack(spacing: 4) {
                        HStack(spacing: 5) {
                            Button {
                                model.kbdBrightness = HardwareControl.shared.kbdToggle()
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: model.kbdBrightness > 0 ? "light.max" : "light.min")
                                        .font(.system(size: 11))
                                        .foregroundColor(.secondary)
                                        .frame(width: 14)
                                    Text("键盘背光")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundColor(.primary)
                                }
                            }
                            .buttonStyle(.panelHover(cornerRadius: 5, washInset: 2))

                            Spacer()

                            Button {
                                HardwareControl.shared.kbdSetAuto(true)
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                    model.refresh()
                                }
                            } label: {
                                Text("自动")
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundColor(.secondary)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1.5)
                            }
                            .buttonStyle(.panelHover(cornerRadius: 4, washInset: 1))

                            Text("\(Int(model.kbdBrightness.rounded()))%")
                                .font(.system(size: 10.5, weight: .medium, design: .rounded))
                                .monospacedDigit()
                                .foregroundColor(.secondary)
                                .frame(minWidth: 34, alignment: .trailing)
                        }

                        HStack(spacing: 7) {
                            Image(systemName: "keyboard")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                                .frame(width: 14)

                            PanelCapsuleSlider(
                                value: Binding(
                                    get: { model.kbdBrightness },
                                    set: { newVal in
                                        model.kbdBrightness = newVal
                                        HardwareControl.shared.kbdSet(newVal)
                                    }
                                ),
                                range: 0...100,
                                variant: .slim
                            )
                        }
                    }
                }
            }

            if showGlassDrawer {
                PanelSectionDivider()
                glassAppearanceDrawer
            }
        }
    }

    private var bluetoothSubtitle: String {
        guard bluetooth.isPoweredOn else { return "已关闭" }
        let connected = bluetooth.devices.filter(\.isConnected)
        if connected.isEmpty { return "已开启" }
        if connected.count == 1 { return connected[0].name }
        return "已连 \(connected.count) 台"
    }

    private func connectivityQuickCard(
        icon: String,
        title: String,
        subtitle: String,
        isActive: Bool,
        onToggle: @escaping () -> Void,
        onDetail: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Button(action: onToggle) {
                ZStack {
                    Circle()
                        .fill(isActive ? PanelPalette.ink : Color.primary.opacity(0.10))
                        .frame(width: 28, height: 28)
                    Image(systemName: icon)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(isActive ? PanelPalette.inkContrast : .secondary)
                }
            }
            .buttonStyle(.plain)

            Button(action: onDetail) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(.primary)
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 2)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundColor(.secondary.opacity(0.6))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .panelCardSurface(cornerRadius: 10)
    }

    private var proxyQuickCard: some View {
        HStack(spacing: 8) {
            Button {
                if proxy.apiConnected {
                    proxy.setMode(proxy.mode == .direct ? .rule : .direct)
                } else {
                    proxy.toggleSystemProxy()
                }
            } label: {
                ZStack {
                    Circle()
                        .fill(proxy.isProxyActive ? PanelPalette.ink : Color.primary.opacity(0.10))
                        .frame(width: 28, height: 28)
                    Image(systemName: proxy.isProxyActive ? "network.badge.shield.half.filled" : "network")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(proxy.isProxyActive ? PanelPalette.inkContrast : .secondary)
                }
            }
            .buttonStyle(.plain)

            Button {
                model.selectedTab = .connectivity
            } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(proxy.detectedClientName ?? "代理 / VPN")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(.primary)
                    Text(proxy.quickSummary)
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if proxy.apiConnected {
                    HStack(spacing: 3) {
                        ForEach(ProxyRunMode.allCases) { m in
                            PanelPillButton(
                                title: m.label,
                                isActive: proxy.mode == m,
                                tint: nil,
                                fontSize: 9.5,
                                horizontalPadding: 5.5,
                                verticalPadding: 2
                            ) {
                                proxy.setMode(m)
                            }
                        }
                    }
                } else {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(.secondary.opacity(0.6))
                }
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity)
        .panelCardSurface(cornerRadius: 10)
    }

    // MARK: - Tab 2: Connectivity (Proxy/VPN, Wi-Fi, Bluetooth, Audio)

    private var connectivityBody: some View {
        VStack(alignment: .leading, spacing: PanelMetrics.sectionSpacing) {
            proxyVPNSection

            PanelSectionDivider()

            // Wi-Fi Section
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: wifi.isPoweredOn ? "wifi" : "wifi.slash")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(wifi.isPoweredOn ? PanelPalette.ink : .secondary)
                    Text("Wi-Fi")
                        .font(.system(size: 12.5, weight: .semibold))
                    if let ssid = wifi.currentSSID, wifi.isPoweredOn {
                        Text(ssid)
                            .font(.system(size: 10.5))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    if wifi.isPoweredOn {
                        Button {
                            wifi.scanNetworks()
                        } label: {
                            Image(systemName: wifi.isScanning ? "arrow.triangle.2.circlepath.circle.fill" : "arrow.clockwise")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.panelHover(cornerRadius: 5, washInset: 2))
                        .help("扫描附近网络")
                    }
                    Toggle("", isOn: Binding(
                        get: { wifi.isPoweredOn },
                        set: { wifi.setPower($0) }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .labelsHidden()
                }

                if wifi.needsLocationPermission {
                    HStack(spacing: 6) {
                        Image(systemName: "location.slash")
                            .font(.system(size: 10.5))
                            .foregroundColor(PanelPalette.warmAmber)
                        Text("需定位权限以显示 Wi-Fi 名称")
                            .font(.system(size: 10.5))
                            .foregroundColor(.secondary)
                        Spacer()
                        PanelPillButton(title: "授权", isActive: true, tint: nil, fontSize: 10) {
                            wifi.requestLocationPermission()
                        }
                    }
                    .padding(7)
                    .panelCardSurface(cornerRadius: 8)
                }

                if let target = passwordTargetSSID {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("输入「\(target)」的密码")
                            .font(.system(size: 11, weight: .medium))
                        HStack(spacing: 6) {
                            SecureField("Wi-Fi 密码", text: $wifiPasswordInput)
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)
                            PanelPillButton(title: "连接", isActive: true, tint: nil, fontSize: 10.5) {
                                let pwd = wifiPasswordInput
                                passwordTargetSSID = nil
                                wifiPasswordInput = ""
                                wifi.connect(ssid: target, password: pwd)
                            }
                            PanelPillButton(title: "取消", isActive: false, fontSize: 10.5) {
                                passwordTargetSSID = nil
                                wifiPasswordInput = ""
                            }
                        }
                    }
                    .padding(8)
                    .panelCardSurface(cornerRadius: 8)
                }

                if !wifi.statusMessage.isEmpty {
                    Text(wifi.statusMessage)
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                }

                if wifi.isPoweredOn {
                    if wifi.networks.isEmpty && wifi.isScanning {
                        Text("正在扫描附近网络…")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .padding(.vertical, 4)
                    } else if !wifi.networks.isEmpty {
                        VStack(spacing: 2) {
                            ForEach(wifi.networks.prefix(8)) { net in
                                Button {
                                    if net.isCurrent { return }
                                    if net.isSecure {
                                        passwordTargetSSID = net.ssid
                                        wifiPasswordInput = ""
                                    } else {
                                        wifi.connect(ssid: net.ssid)
                                    }
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: net.isCurrent ? "checkmark.circle.fill" : "wifi")
                                            .font(.system(size: 11.5))
                                            .foregroundColor(net.isCurrent ? PanelPalette.ink : .secondary)
                                            .frame(width: 16)
                                        Text(net.ssid)
                                            .font(.system(size: 11.5, weight: net.isCurrent ? .semibold : .regular))
                                            .foregroundColor(.primary)
                                            .lineLimit(1)
                                        Spacer()
                                        if net.isSecure {
                                            Image(systemName: "lock.fill")
                                                .font(.system(size: 9))
                                                .foregroundColor(.secondary.opacity(0.7))
                                        }
                                        Text("\(net.rssi) dBm")
                                            .font(.system(size: 9.5, design: .rounded))
                                            .monospacedDigit()
                                            .foregroundColor(.secondary.opacity(0.75))
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.panelHover(cornerRadius: 6, washInset: 0))
                            }
                        }
                        .padding(4)
                        .panelCardSurface(cornerRadius: 9)
                    }
                }
            }

            PanelSectionDivider()

            // Bluetooth Section
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: bluetooth.isPoweredOn ? "dot.radiowaves.left.and.right" : "bolt.slash")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(bluetooth.isPoweredOn ? PanelPalette.ink : .secondary)
                    Text("蓝牙")
                        .font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    Button {
                        bluetooth.refresh()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.panelHover(cornerRadius: 5, washInset: 2))
                    .help("刷新蓝牙设备")

                    Toggle("", isOn: Binding(
                        get: { bluetooth.isPoweredOn },
                        set: { bluetooth.setPower($0) }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .labelsHidden()
                }

                if !bluetooth.statusMessage.isEmpty {
                    Text(bluetooth.statusMessage)
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                }

                if bluetooth.isPoweredOn {
                    if bluetooth.devices.isEmpty {
                        Text("未发现已配对蓝牙设备")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .padding(.vertical, 4)
                    } else {
                        VStack(spacing: 2) {
                            ForEach(bluetooth.devices.prefix(10)) { dev in
                                Button {
                                    bluetooth.toggleConnection(address: dev.id)
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: dev.symbolName)
                                            .font(.system(size: 12))
                                            .foregroundColor(dev.isConnected ? PanelPalette.ink : .secondary)
                                            .frame(width: 18)
                                        Text(dev.name)
                                            .font(.system(size: 11.5, weight: dev.isConnected ? .semibold : .regular))
                                            .foregroundColor(.primary)
                                            .lineLimit(1)
                                        Spacer()
                                        if let bat = dev.batteryPercent {
                                            Text("\(bat)%")
                                                .font(.system(size: 10, weight: .medium, design: .rounded))
                                                .monospacedDigit()
                                                .foregroundColor(.secondary)
                                        }
                                        if bluetooth.busyAddress == dev.id {
                                            ProgressView().controlSize(.mini)
                                        } else {
                                            Text(dev.isConnected ? "已连接" : "连接")
                                                .font(.system(size: 10, weight: .medium))
                                                .foregroundColor(dev.isConnected ? PanelPalette.ink : .secondary)
                                        }
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.panelHover(cornerRadius: 6, washInset: 0))
                            }
                        }
                        .padding(4)
                        .panelCardSurface(cornerRadius: 9)
                    }
                }
            }

            PanelSectionDivider()

            // Audio Output Devices Section
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: audio.volumeSymbol)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(PanelPalette.ink)
                    Text("音频输出")
                        .font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                }

                VStack(spacing: 2) {
                    ForEach(audio.outputDevices) { dev in
                        Button {
                            audio.selectOutputDevice(dev.id)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: dev.symbolName)
                                    .font(.system(size: 12))
                                    .foregroundColor(dev.isDefault ? PanelPalette.ink : .secondary)
                                    .frame(width: 18)
                                Text(dev.name)
                                    .font(.system(size: 11.5, weight: dev.isDefault ? .semibold : .regular))
                                    .foregroundColor(.primary)
                                    .lineLimit(1)
                                Spacer()
                                if dev.isDefault {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundColor(PanelPalette.ink)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.panelHover(cornerRadius: 6, washInset: 0))
                    }
                }
                .padding(4)
                .panelCardSurface(cornerRadius: 9)
            }
        }
    }

    // MARK: - Proxy / VPN Management Section

    private var proxyVPNSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: proxy.isProxyActive ? "network.badge.shield.half.filled" : "network")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(proxy.isProxyActive ? PanelPalette.ink : .secondary)
                Text(proxy.detectedClientName ?? "代理 / VPN")
                    .font(.system(size: 12.5, weight: .semibold))
                if proxy.apiConnected {
                    Text("API 已连接")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundColor(PanelPalette.sageGreen)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(PanelPalette.sageGreen.opacity(0.14), in: Capsule())
                }
                Spacer()
                Button {
                    proxy.refresh()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.panelHover(cornerRadius: 5, washInset: 2))
                .help("刷新代理状态")

                Button {
                    showProxyAPIConfig.toggle()
                    DispatchQueue.main.async { onSizeMayChange() }
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 11))
                        .foregroundColor(showProxyAPIConfig ? PanelPalette.ink : .secondary)
                }
                .buttonStyle(.panelHover(cornerRadius: 5, washInset: 2))
                .help("配置 Mihomo / Clash 控制端口")

                Button {
                    onClosePopover()
                    proxy.openClientApp()
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.panelHover(cornerRadius: 5, washInset: 2))
                .help("打开代理客户端")
            }

            // System Proxy & TUN toggles
            HStack(spacing: 6) {
                PanelPillButton(
                    title: proxy.systemProxy.isAnyEnabled ? "系统代理：\(proxy.systemProxy.summary)" : "系统代理：关",
                    isActive: proxy.systemProxy.isAnyEnabled,
                    tint: nil,
                    fontSize: 10,
                    horizontalPadding: 8,
                    verticalPadding: 3.5
                ) {
                    proxy.toggleSystemProxy()
                }

                if proxy.apiConnected {
                    PanelPillButton(
                        title: proxy.tunEnabled ? "TUN：开" : "TUN：关",
                        isActive: proxy.tunEnabled,
                        tint: nil,
                        fontSize: 10,
                        horizontalPadding: 8,
                        verticalPadding: 3.5
                    ) {
                        proxy.setTunEnabled(!proxy.tunEnabled)
                    }
                }
                Spacer()
            }

            // Mode Picker (Rule / Global / Direct)
            if proxy.apiConnected {
                Picker("", selection: Binding(
                    get: { proxy.mode },
                    set: { proxy.setMode($0) }
                )) {
                    ForEach(ProxyRunMode.allCases) { m in
                        Text(m.label).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .controlSize(.small)
                .labelsHidden()
            }

            // Custom Loopback API Config Drawer
            if showProxyAPIConfig {
                VStack(alignment: .leading, spacing: 6) {
                    Text("本机 Mihomo / Clash 控制接口（仅限 127.0.0.1）")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.secondary)
                    HStack(spacing: 6) {
                        TextField("127.0.0.1:9097", text: $proxy.customEndpoint)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                        SecureField("Secret（可选）", text: $proxy.customSecret)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                        PanelPillButton(title: "连接", isActive: true, tint: nil, fontSize: 10) {
                            proxy.refresh()
                        }
                    }
                }
                .padding(8)
                .panelCardSurface(cornerRadius: 8)
            }

            if !proxy.statusMessage.isEmpty {
                Text(proxy.statusMessage)
                    .font(.system(size: 10))
                    .foregroundColor(PanelPalette.warmAmber)
            }

            // Proxy Groups & Nodes (collapsed by default; inline tabs, no Menu focus loss)
            if proxy.apiConnected, let group = proxy.selectedGroup {
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        showProxyNodes.toggle()
                        DispatchQueue.main.async { onSizeMayChange() }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "point.3.connected.trianglepath.dotted")
                                .font(.system(size: 11))
                                .foregroundColor(PanelPalette.ink)
                            Text(group.name)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(.primary)
                                .lineLimit(1)
                            Text("·")
                                .foregroundColor(.secondary)
                            Text(group.current.isEmpty ? "未选择" : group.current)
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Image(systemName: showProxyNodes ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundColor(.secondary)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .panelCardSurface(cornerRadius: 8)

                    if showProxyNodes {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                if proxy.groups.count > 1 {
                                    ScrollView(.horizontal, showsIndicators: false) {
                                        HStack(spacing: 4) {
                                            ForEach(proxy.groups) { g in
                                                PanelPillButton(
                                                    title: g.name,
                                                    isActive: g.name == group.name,
                                                    tint: nil,
                                                    fontSize: 10,
                                                    horizontalPadding: 7,
                                                    verticalPadding: 2.5
                                                ) {
                                                    proxy.selectedGroupName = g.name
                                                }
                                            }
                                        }
                                    }
                                } else {
                                    Text("共 \(group.nodes.count) 个节点")
                                        .font(.system(size: 10))
                                        .foregroundColor(.secondary)
                                    Spacer()
                                }

                                Button {
                                    proxy.testGroupDelays(groupName: group.name)
                                } label: {
                                    HStack(spacing: 3) {
                                        Image(systemName: "speedometer")
                                            .font(.system(size: 10))
                                        Text(proxy.isTestingDelays ? "测速中" : "测速")
                                            .font(.system(size: 10, weight: .medium))
                                    }
                                    .foregroundColor(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2.5)
                                }
                                .buttonStyle(.panelHover(cornerRadius: 5, washInset: 0))
                                .disabled(proxy.isTestingDelays)
                            }

                            ScrollView(.vertical, showsIndicators: true) {
                                LazyVStack(spacing: 2) {
                                    ForEach(group.nodes) { node in
                                        Button {
                                            proxy.selectNode(node.name, inGroup: group.name)
                                        } label: {
                                            HStack(spacing: 7) {
                                                Image(systemName: node.isSelected ? "checkmark.circle.fill" : "circle")
                                                    .font(.system(size: 11))
                                                    .foregroundColor(node.isSelected ? PanelPalette.ink : .secondary.opacity(0.5))
                                                    .frame(width: 15)
                                                Text(node.name)
                                                    .font(.system(size: 11, weight: node.isSelected ? .semibold : .regular))
                                                    .foregroundColor(.primary)
                                                    .lineLimit(1)
                                                Spacer()
                                                if let ms = node.delayMs {
                                                    Text("\(ms) ms")
                                                        .font(.system(size: 9.5, weight: .medium, design: .rounded))
                                                        .monospacedDigit()
                                                        .foregroundColor(ms < 180 ? PanelPalette.sageGreen : (ms < 450 ? PanelPalette.warmAmber : PanelPalette.softRed))
                                                }
                                            }
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4.5)
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.panelHover(cornerRadius: 6, washInset: 0))
                                    }
                                }
                                .padding(4)
                            }
                            .frame(maxHeight: 184)
                            .panelCardSurface(cornerRadius: 9)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Theme Picker Drawer & Footer

    private var glassAppearanceDrawer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("外观主题")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)
                Spacer()
                Text(themeManager.themeID.displayName)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(PanelPalette.ink)
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("深色哑光")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundColor(.secondary.opacity(0.85))
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 5), GridItem(.flexible(), spacing: 5)], spacing: 5) {
                    ForEach(WindowBarThemeID.darkThemes) { id in
                        themeSwatchButton(id)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("浅色哑光")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundColor(.secondary.opacity(0.85))
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 5), GridItem(.flexible(), spacing: 5)], spacing: 5) {
                    ForEach(WindowBarThemeID.lightThemes) { id in
                        themeSwatchButton(id)
                    }
                }
            }
        }
        .padding(9)
        .panelCardSurface(cornerRadius: 9)
    }

    private func themeSwatchButton(_ id: WindowBarThemeID) -> some View {
        let p = id.palette
        let selected = themeManager.themeID == id
        return Button {
            themeManager.themeID = id
        } label: {
            HStack(spacing: 6) {
                HStack(spacing: 2) {
                    Circle().fill(p.base).frame(width: 8, height: 8)
                        .overlay(Circle().strokeBorder(p.border, lineWidth: 0.6))
                    Circle().fill(p.surface).frame(width: 8, height: 8)
                        .overlay(Circle().strokeBorder(p.border, lineWidth: 0.6))
                    Circle().fill(p.accent).frame(width: 8, height: 8)
                }
                Text(id.shortName)
                    .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                    .foregroundColor(selected ? themeManager.palette.accent : themeManager.palette.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundColor(themeManager.palette.accent)
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(selected ? themeManager.palette.accent.opacity(themeManager.palette.isDark ? 0.16 : 0.12) : themeManager.palette.elevated)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(selected ? themeManager.palette.accent : themeManager.palette.border, lineWidth: selected ? 1.1 : 0.8)
            )
        }
        .buttonStyle(.plain)
    }

    private var footerBar: some View {
        HStack(spacing: 8) {
            Button {
                showGlassDrawer.toggle()
                DispatchQueue.main.async { onSizeMayChange() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "paintpalette")
                        .font(.system(size: 10.5))
                    Text("外观主题")
                        .font(.system(size: 10.5, weight: .medium))
                }
                .foregroundColor(showGlassDrawer ? PanelPalette.ink : .secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
            }
            .buttonStyle(.panelHover(cornerRadius: 6, washInset: 0))

            Spacer()

            Button {
                onClosePopover()
                if let url = URL(string: "x-apple.systempreferences:") {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 10.5))
                    Text("系统设置")
                        .font(.system(size: 10.5, weight: .medium))
                }
                .foregroundColor(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
            }
            .buttonStyle(.panelHover(cornerRadius: 6, washInset: 0))
        }
    }
}

// MARK: - Bottom Taskbar Control Center Controller

final class ControlCenterTrayController: NSObject {
    private let model = ControlCenterModel()
    private let panel: GlassPopoverPanel
    private let hostingVC: NSHostingController<ControlCenterView>
    private var lastMeasuredHeight: CGFloat = 520

    var onWillOpen: (() -> Void)?
    var isShown: Bool { panel.isShown }

    override init() {
        let initialView = ControlCenterView(
            model: model,
            onClosePopover: {},
            onSizeMayChange: {},
            onMeasuredHeight: { _ in }
        )
        hostingVC = NSHostingController(rootView: initialView)
        panel = GlassPopoverPanel(contentViewController: hostingVC)

        super.init()

        hostingVC.rootView = ControlCenterView(
            model: model,
            onClosePopover: { [weak self] in self?.closePopover() },
            onSizeMayChange: { [weak self] in self?.resizeIfNeeded() },
            onMeasuredHeight: { [weak self] height in
                guard let self else { return }
                let clamped = max(280, min(ControlCenterView.maxPanelHeight, height))
                if abs(clamped - self.lastMeasuredHeight) > 2 {
                    self.lastMeasuredHeight = clamped
                    self.panel.updateSize(NSSize(width: ControlCenterView.panelWidth, height: clamped), animated: true)
                }
            }
        )
    }

    func toggle(above taskbar: TaskbarPanel, anchor: NSView, tab: ControlCenterTab = .controlCenter) {
        if panel.isShown {
            let same = panel.currentHost === taskbar && model.selectedTab == tab
            closePopover()
            if same { return }
        }
        openPopover(above: taskbar, anchor: anchor, tab: tab)
    }

    func openPopover(above taskbar: TaskbarPanel, anchor: NSView, tab: ControlCenterTab = .controlCenter) {
        onWillOpen?()
        model.selectedTab = tab
        model.refresh()
        if tab == .connectivity {
            if WiFiController.shared.isPoweredOn { WiFiController.shared.scanNetworks() }
        }
        panel.show(
            above: taskbar,
            anchor: anchor,
            size: NSSize(width: ControlCenterView.panelWidth, height: lastMeasuredHeight)
        )
    }

    func closePopover() {
        panel.closePanel()
    }

    private func resizeIfNeeded() {
        panel.updateSize(NSSize(width: ControlCenterView.panelWidth, height: lastMeasuredHeight), animated: true)
    }
}
