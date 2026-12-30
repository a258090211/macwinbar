import AppKit
import SwiftUI

enum SettingsPage: String, CaseIterable {
    case bar = "任务栏"
    case windows = "窗口与分屏"
    case items = "应用与文件夹"
    case system = "系统与更新"

    var symbol: String {
        switch self {
        case .bar: return "menubar.dock.rectangle"
        case .windows: return "rectangle.split.2x1"
        case .items: return "folder"
        case .system: return "gearshape"
        }
    }
}

struct SettingsState: Equatable {
    struct Item: Identifiable, Equatable {
        var id: URL
        var name: String
        var icon: NSImage

        static func == (lhs: Item, rhs: Item) -> Bool {
            lhs.id.path == rhs.id.path && lhs.name == rhs.name
        }
    }

    var titles = TitleMode.automatic
    var badges = true
    var aiActivity = true
    var aiHookCopied = false
    var hoverPreview = true
    var showLauncher = true
    var showDrawer = true
    var showTrash = true
    var showClockCalendar = true
    var showWeather = true
    var showControlCenter = true
    var showSystemMonitor = true
    var showBattery = true
    var showNowPlaying = true
    var showInputSource = true
    var showVPN = true
    var showAgentQuota = true
    var showWorkerDashboard = true
    var trayOrder: [TrayWidgetID] = TrayWidgetID.defaultOrder
    var glass = true
    var supportsGlass = true
    var autoHide = false
    var avoid = false
    var topSplit = true
    var switcherHotKey = true
    var switcherCombo = HotKeyCombo.defaultSwitcher
    var exposeRightClickClose = true
    var fast = true
    var precise = true
    var supportsFocus = true
    var favorites = true
    var customFavorites = false
    var customOrder = false
    var pins: [Item] = []
    var drawer: [Item] = []
    var dock = false
    var launchAtLogin = false
    var launchAtLoginNeedsApproval = false
    var trusted = false
    var thumbnails = false
    var automaticUpdates: Bool?
    var canCheck = false
    var pending: String?
    var version = ""
}

enum SettingsAction {
    case titles(TitleMode), badges(Bool), aiActivity(Bool), openAIStatusDir, copyAIHookScript
    case hoverPreview(Bool), showLauncher(Bool), showDrawer(Bool), showTrash(Bool), glass(Bool), autoHide(Bool)
    case showClockCalendar(Bool), showWeather(Bool), showControlCenter(Bool), showSystemMonitor(Bool), showBattery(Bool), showNowPlaying(Bool), showInputSource(Bool), showVPN(Bool), showAgentQuota(Bool), showWorkerDashboard(Bool)
    case moveTrayWidget(TrayWidgetID, Int), resetTrayOrder
    case avoid(Bool), topSplit(Bool), switcherHotKey(Bool), switcherCombo(HotKeyCombo), resetSwitcherCombo, exposeRightClickClose(Bool), fast(Bool), precise(Bool)
    case favorites(Bool), resetFavorites, resetOrder
    case pinApp, pinFolder, addToDrawer, open(URL), unpin(URL), store(URL, Bool)
    case dock, launchAtLogin(Bool), openLoginItems, accessibility, thumbnails, automaticUpdates(Bool), checkUpdates
}

/// One snapshot of the live controls. The app applies each action to its
/// existing preferences and services, then reads back the effective values.
@MainActor
final class SettingsModel: ObservableObject {
    @Published var state = SettingsState()
    @Published var page = SettingsPage.bar
    var send: (SettingsAction) -> Void = { _ in }
}

@MainActor
final class SettingsWindow: NSWindow {
    let model = SettingsModel()
    var refresh: () -> Void = {}
    private var suppressNextBecomeKeyRefresh = false
    private var themeObserver: NSObjectProtocol?

    init() {
        super.init(contentRect: CGRect(x: 0, y: 0, width: 716, height: 536),
                   styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        title = "WindowBar 设置"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isReleasedWhenClosed = false
        isMovableByWindowBackground = true
        appearance = ThemeManager.shared.themeID.nsAppearance
        contentView = NSHostingView(rootView: SettingsView(model: model))
        minSize = NSSize(width: 660, height: 420)
        setFrameAutosaveName("WindowBarSettings")
        if !setFrameUsingName("WindowBarSettings") { center() }
        themeObserver = NotificationCenter.default.addObserver(
            forName: ThemeManager.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.appearance = ThemeManager.shared.themeID.nsAppearance
        }
    }

    deinit {
        if let obs = themeObserver { NotificationCenter.default.removeObserver(obs) }
    }

    func show(page: SettingsPage? = nil) {
        if let page { model.page = page }
        let wasKey = isKeyWindow
        refresh()
        suppressNextBecomeKeyRefresh = !wasKey
        NSApp.activate()
        makeKeyAndOrderFront(nil)
        if !isKeyWindow { suppressNextBecomeKeyRefresh = false }
    }

    override func becomeKey() {
        super.becomeKey()
        if suppressNextBecomeKeyRefresh {
            suppressNextBecomeKeyRefresh = false
            return
        }
        refresh()
    }

    override func cancelOperation(_ sender: Any?) { performClose(sender) }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "w":
                performClose(nil)
                return true
            case "q":
                NSApp.terminate(nil)
                return true
            case ",":
                return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

private struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    private var state: SettingsState { model.state }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 34, height: 34)
                    Text("WindowBar").font(.system(size: 16, weight: .semibold))
                }
                .padding(.leading, 8).padding(.bottom, 13)
                ForEach(SettingsPage.allCases, id: \.self) { page in
                    Button {
                        model.page = page
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: page.symbol).frame(width: 20)
                            Text(page.rawValue)
                        }
                        .font(.system(size: 13, weight: model.page == page ? .semibold : .regular))
                        .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                        .foregroundStyle(model.page == page ? PanelPalette.inkContrast : Color.primary)
                        .background(model.page == page ? PanelPalette.ink : .clear, in: RoundedRectangle(cornerRadius: 9))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(model.page == page ? .isSelected : [])
                }
                Spacer()
                Text(state.version).font(.caption).foregroundStyle(.secondary).padding(.leading, 13)
            }
            .padding(.horizontal, 12).padding(.top, 44).padding(.bottom, 18)
            .frame(width: 178)
            .background(.bar)
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                Text(model.page.rawValue).font(.system(size: 22, weight: .bold))
                    .padding(.leading, 24).padding(.top, 28).padding(.bottom, 4)
                Form {
                    switch model.page {
                    case .bar: bar
                    case .windows: windows
                    case .items: items
                    case .system: system
                    }
                }
                .id(model.page)
                .formStyle(.grouped)
                .toggleStyle(ThemedSwitchToggleStyle(compact: false))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .ignoresSafeArea()
    }

    private func binding<T>(_ key: KeyPath<SettingsState, T>, _ action: @escaping (T) -> SettingsAction) -> Binding<T> {
        Binding(get: { model.state[keyPath: key] }, set: { model.send(action($0)) })
    }

    private func label(_ title: String, _ detail: String = "") -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
            if !detail.isEmpty {
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func option(_ name: String, _ detail: String, _ key: KeyPath<SettingsState, Bool>,
                        _ action: @escaping (Bool) -> SettingsAction) -> some View {
        Toggle(isOn: binding(key, action)) { label(name, detail) }
    }

    private var titleHint: String {
        switch state.titles {
        case .automatic: return "同一应用打开多个窗口时，自动显示能区分它们的标题。"
        case .fixedWidth: return "同一应用打开多个窗口时，为每个标题预留 140 点。"
        case .iconOnly: return "同一应用打开多个窗口时，在图标旁显示标题首字。"
        case .always: return "所有独立窗口都显示标题，空间不足时自动截短。"
        }
    }

    private func trayToggleBinding(_ widget: TrayWidgetID) -> Binding<Bool> {
        switch widget {
        case .systemMonitor: return binding(\.showSystemMonitor, SettingsAction.showSystemMonitor)
        case .workerDashboard: return binding(\.showWorkerDashboard, SettingsAction.showWorkerDashboard)
        case .agentQuota: return binding(\.showAgentQuota, SettingsAction.showAgentQuota)
        case .vpn: return binding(\.showVPN, SettingsAction.showVPN)
        case .battery: return binding(\.showBattery, SettingsAction.showBattery)
        case .inputSource: return binding(\.showInputSource, SettingsAction.showInputSource)
        case .controlCenter: return binding(\.showControlCenter, SettingsAction.showControlCenter)
        case .weather: return binding(\.showWeather, SettingsAction.showWeather)
        case .clockCalendar: return binding(\.showClockCalendar, SettingsAction.showClockCalendar)
        }
    }

    @ViewBuilder private var bar: some View {
        Section("布局") {
            LabeledContent {
                Picker("窗口标题", selection: binding(\.titles, SettingsAction.titles)) {
                    Text("自动").tag(TitleMode.automatic)
                    Text("固定宽度").tag(TitleMode.fixedWidth)
                    Text("仅图标").tag(TitleMode.iconOnly)
                    Text("始终显示").tag(TitleMode.always)
                }.labelsHidden().frame(width: 118)
            } label: { label("窗口标题", titleHint) }
        }
        Section("外观与显示") {
            option("自动隐藏任务栏", "将指针移到屏幕底部时显示。", \.autoHide, SettingsAction.autoHide)
            option("单窗口悬停预览", "指针停留在任务栏窗口图标上时显示实时缩略图与快捷操作。", \.hoverPreview, SettingsAction.hoverPreview)
            option("显示新增消息角标", "仅提示后台新增的未读消息（+1 / 新），忽略原有历史未读。", \.badges, SettingsAction.badges)
            option("监控 AI 应用活动", "自动识别 Antigravity、Codex、Claude Code 的运行 / 待确认 / 后台完成状态，并支持本地 Hook 协议。", \.aiActivity, SettingsAction.aiActivity)
            if state.aiActivity {
                LabeledContent {
                    HStack(spacing: 8) {
                        Button("打开状态目录") { model.send(.openAIStatusDir) }
                        Button(state.aiHookCopied ? "已复制 Hook 脚本" : "复制 Hook 脚本") {
                            model.send(.copyAIHookScript)
                        }
                    }
                } label: {
                    label("本地 Hook 接入", "可选：将状态 JSON 写入 ai-status 目录即可精准上报审批与摘要。")
                }
            }
            if state.supportsGlass {
                option("程序坞玻璃", "使用系统程序坞风格的透明材质。", \.glass, SettingsAction.glass)
            }
        }
        Section("任务栏组件") {
            option("启动台", "在任务栏应用区左侧显示启动台按钮，点击快速检索并打开应用。", \.showLauncher, SettingsAction.showLauncher)
            option("应用抽屉", "在任务栏应用区右侧显示应用抽屉，支持拖入窗口或固定应用以收纳。", \.showDrawer, SettingsAction.showDrawer)
            option("废纸篓", "在任务栏应用区右侧显示原生废纸篓，支持拖入删除与右键清倒。", \.showTrash, SettingsAction.showTrash)
            option("正在播放", "在任务栏左侧显示当前音乐播放与歌词，点击展开媒体控制浮窗，右键播放/暂停。", \.showNowPlaying, SettingsAction.showNowPlaying)
        }
        Section {
            ForEach(Array(state.trayOrder.enumerated()), id: \.element.id) { idx, widget in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(widget.title)
                        Text(widget.detail)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    HStack(spacing: 2) {
                        Button {
                            model.send(.moveTrayWidget(widget, -1))
                        } label: {
                            Image(systemName: "chevron.up")
                                .font(.system(size: 10, weight: .semibold))
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.borderless)
                        .disabled(idx == 0)
                        .help("向左/前移动")

                        Button {
                            model.send(.moveTrayWidget(widget, 1))
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.borderless)
                        .disabled(idx == state.trayOrder.count - 1)
                        .help("向右/后移动")
                    }
                    Toggle("", isOn: trayToggleBinding(widget))
                        .labelsHidden()
                }
            }
            if state.trayOrder != TrayWidgetID.defaultOrder {
                Button("恢复默认图标顺序") {
                    model.send(.resetTrayOrder)
                }
            }
        } header: {
            Text("右侧托盘图标与顺序")
        }
    }

    @ViewBuilder private var windows: some View {
        Section("窗口布局") {
            option("拖到屏幕顶部分屏", "拖动标题栏到屏幕顶部，悬停预览，松手应用布局。",
                   \.topSplit, SettingsAction.topSplit)
            option("最大化窗口自动避让", state.autoHide ? "任务栏自动隐藏时暂停避让。" : "为常驻任务栏留出底部空间。",
                   \.avoid, SettingsAction.avoid)
        }
        Section("窗口切换") {
            option("⌘Tab 窗口切换器", "按住快捷键呼出跨屏窗口切换器，按 Tab 连续切换，松手即切到目标窗口。", \.switcherHotKey, SettingsAction.switcherHotKey)
            if state.switcherHotKey {
                LabeledContent {
                    HStack(spacing: 8) {
                        ShortcutRecorderButton(combo: state.switcherCombo) { next in
                            model.send(.switcherCombo(next))
                        }
                        if state.switcherCombo != .defaultSwitcher {
                            Button("恢复默认") { model.send(.resetSwitcherCombo) }
                        }
                    }
                } label: {
                    label("快捷键组合", "默认 ⌘⇥；点击按钮后按下任意组合键（需含 ⌘ / ⌥ / ⌃），按 Esc 取消。")
                }
            }
            option("调度中心右键关闭窗口", "在 Mission Control 或应用程序窗口预览中右键缩略图直接关闭窗口。",
                   \.exposeRightClickClose, SettingsAction.exposeRightClickClose)
            option("快速收起", "并行处理多个应用，缩短收起整组窗口的等待时间。", \.fast, SettingsAction.fast)
            if state.supportsFocus {
                option("精准窗口激活", "切换应用时优先把选中的窗口带到最前面。", \.precise, SettingsAction.precise)
            }
        }
    }

    private func item(_ entry: SettingsState.Item, drawer: Bool) -> some View {
        HStack(spacing: 9) {
            Image(nsImage: entry.icon).resizable().frame(width: 25, height: 25)
            Button(entry.name) { model.send(.open(entry.id)) }
                .buttonStyle(.plain).lineLimit(1).truncationMode(.middle).help(entry.id.path)
            Spacer()
            if drawer {
                Button("移出抽屉") { model.send(.store(entry.id, false)) }
            } else {
                if state.drawer.contains(where: { $0.id.path == entry.id.path }) {
                    Text("已收纳").foregroundStyle(.secondary).font(.callout)
                } else if Launcher.isApplication(entry.id) {
                    Button("收纳到抽屉") { model.send(.store(entry.id, true)) }
                }
                Button("取消固定") { model.send(.unpin(entry.id)) }
            }
        }
    }

    @ViewBuilder private var items: some View {
        Section("固定项目") {
            HStack {
                Button("固定应用…") { model.send(.pinApp) }
                Button("固定文件夹…") { model.send(.pinFolder) }
            }
            ForEach(state.pins) { entry in item(entry, drawer: false) }
        }
        Section("应用抽屉") {
            LabeledContent("收纳独立窗口，保留已有窗口组") {
                Button("添加应用…") { model.send(.addToDrawer) }
            }
            ForEach(state.drawer) { entry in item(entry, drawer: true) }
        }
        Section("启动台") {
            option("显示常用应用", "在启动台顶部显示常用行。", \.favorites, SettingsAction.favorites)
            HStack {
                Button("恢复自动推荐") { model.send(.resetFavorites) }.disabled(!state.customFavorites)
                Button("恢复按名称排列") { model.send(.resetOrder) }.disabled(!state.customOrder)
            }
        }
    }

    private func permission(_ name: String, _ detail: String, _ granted: Bool, _ action: SettingsAction) -> some View {
        LabeledContent {
            if granted { Label("已允许", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
            else { Button("去授权…") { model.send(action) } }
        } label: { label(name, detail) }
    }

    @ViewBuilder private var system: some View {
        Section("启动与程序坞") {
            Toggle(isOn: binding(\.launchAtLogin, SettingsAction.launchAtLogin)) {
                label("开机自动启动",
                      state.launchAtLoginNeedsApproval
                        ? "已提交开机启动，请在「系统设置 → 通用 → 登录项」中允许 WindowBar。"
                        : "登录 macOS 时自动在后台启动 WindowBar。")
            }
            if state.launchAtLoginNeedsApproval {
                LabeledContent("登录项权限") {
                    Button("打开登录项设置…") { model.send(.openLoginItems) }
                }
            }
            LabeledContent {
                Button(state.dock ? "恢复系统程序坞" : "替代系统程序坞…") { model.send(.dock) }
            } label: {
                label(state.dock ? "正在使用 WindowBar" : "保留系统程序坞",
                      state.dock ? "退出时会提示是否恢复系统程序坞。" : "在启用期间隐藏系统程序坞，可随时恢复。")
            }
        }
        Section("隐私与权限") {
            permission("辅助功能", "按窗口切换、管理窗口组和调整分屏。", state.trusted, .accessibility)
            permission("屏幕录制", "可选，仅在窗口组浮窗中显示缩略图。", state.thumbnails, .thumbnails)
        }
        Section("软件更新") {
            LabeledContent("WindowBar " + state.version) {
                Button(state.pending.map { "查看更新 \($0)…" } ?? "检查更新…") {
                    model.send(.checkUpdates)
                }.disabled(!state.canCheck)
            }
            if state.automaticUpdates != nil {
                Toggle(isOn: Binding(get: { state.automaticUpdates ?? false },
                                     set: { model.send(.automaticUpdates($0)) })) {
                    label("自动检查更新", "每天检查一次，安装前由你确认。")
                }
            }
        }
    }
}

private struct ShortcutRecorderButton: View {
    let combo: HotKeyCombo
    let onRecord: (HotKeyCombo) -> Void

    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        Button {
            if recording { stopRecording() } else { startRecording() }
        } label: {
            Text(recording ? "请按下快捷键…" : combo.displayString)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .frame(minWidth: 84)
        }
        .buttonStyle(.bordered)
        .tint(recording ? PanelPalette.ink : nil)
        .onDisappear { stopRecording() }
    }

    private func startRecording() {
        stopRecording()
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { // Escape
                stopRecording()
                return nil
            }
            if let captured = HotKeyCombo.from(event: event) {
                stopRecording()
                onRecord(captured)
                return nil
            }
            NSSound.beep()
            return nil
        }
    }

    private func stopRecording() {
        recording = false
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}
