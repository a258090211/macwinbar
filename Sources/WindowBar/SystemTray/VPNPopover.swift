import AppKit
import SwiftUI

// MARK: - Standalone VPN / Proxy Popover View

struct VPNPopoverView: View {
    static let panelWidth: CGFloat = 324
    static let maxPanelHeight: CGFloat = 560

    @ObservedObject private var proxy = ProxyVPNController.shared
    @ObservedObject private var theme = ThemeManager.shared
    @State private var showProxyAPIConfig = false
    @State private var showProxyNodes = true

    let onClosePopover: () -> Void
    let onMeasuredHeight: (CGFloat) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: PanelMetrics.sectionSpacing) {
            // Header
            HStack(spacing: 7) {
                Image(systemName: proxy.isProxyActive ? "network.badge.shield.half.filled" : "network")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(proxy.isProxyActive ? PanelPalette.ink : .secondary)
                Text(proxy.detectedClientName ?? "代理 / VPN")
                    .font(.system(size: 13.5, weight: .semibold))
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
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.panelHover(cornerRadius: 5, washInset: 2))
                .help("刷新代理状态")

                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        showProxyAPIConfig.toggle()
                    }
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 11.5))
                        .foregroundColor(showProxyAPIConfig ? PanelPalette.ink : .secondary)
                }
                .buttonStyle(.panelHover(cornerRadius: 5, washInset: 2))
                .help("配置 Mihomo / Clash 控制端口")

                Button {
                    onClosePopover()
                    proxy.openClientApp()
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                        .font(.system(size: 11.5))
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
                    fontSize: 10.5,
                    horizontalPadding: 9,
                    verticalPadding: 4
                ) {
                    proxy.toggleSystemProxy()
                }

                if proxy.apiConnected {
                    PanelPillButton(
                        title: proxy.tunEnabled ? "TUN：开" : "TUN：关",
                        isActive: proxy.tunEnabled,
                        tint: nil,
                        fontSize: 10.5,
                        horizontalPadding: 9,
                        verticalPadding: 4
                    ) {
                        proxy.setTunEnabled(!proxy.tunEnabled)
                    }
                }
                Spacer()
            }

            // Mode Picker (Rule / Global / Direct)
            if proxy.apiConnected {
                PanelSegmentedBar(
                    options: ProxyRunMode.allCases.map { ($0, $0.label) },
                    selection: Binding(
                        get: { proxy.mode },
                        set: { proxy.setMode($0) }
                    )
                )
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
                    .font(.system(size: 10.5))
                    .foregroundColor(PanelPalette.warmAmber)
            }

            // Proxy Groups & Nodes
            if proxy.apiConnected, let group = proxy.selectedGroup {
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            showProxyNodes.toggle()
                        }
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

                            let listHeight = min(220, max(44, CGFloat(group.nodes.count) * 26 + 8))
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
                            .frame(height: listHeight)
                            .panelCardSurface(cornerRadius: 9)
                        }
                    }
                }
            } else if !proxy.apiConnected && !showProxyAPIConfig {
                Text("未检测到本地代理控制接口，可点击右上角设置图标手动配置 127.0.0.1 控制端口。")
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .panelCardSurface(cornerRadius: 9)
            }
        }
        .padding(PanelMetrics.panelPadding)
        .frame(width: Self.panelWidth)
        .panelThemed()
        .onPanelHeightChange(onMeasuredHeight)
    }
}

// MARK: - Standalone VPN Tray Controller

@MainActor
final class VPNTrayController: NSObject {
    private let panel: GlassPopoverPanel
    private let hostingVC: NSHostingController<VPNPopoverView>
    private var lastMeasuredHeight: CGFloat = 340

    var onWillOpen: (() -> Void)?
    var isShown: Bool { panel.isShown }

    override init() {
        hostingVC = NSHostingController(rootView: VPNPopoverView(onClosePopover: {}, onMeasuredHeight: { _ in }))
        panel = GlassPopoverPanel(contentViewController: hostingVC)
        super.init()

        hostingVC.rootView = VPNPopoverView(
            onClosePopover: { [weak self] in self?.closePopover() },
            onMeasuredHeight: { [weak self] height in
                guard let self else { return }
                let clamped = max(140, min(VPNPopoverView.maxPanelHeight, height))
                if abs(clamped - self.lastMeasuredHeight) > 2 {
                    self.lastMeasuredHeight = clamped
                    self.panel.updateSize(
                        NSSize(width: VPNPopoverView.panelWidth, height: clamped),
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
        ProxyVPNController.shared.refresh()
        panel.show(
            above: taskbar,
            anchor: anchor,
            size: NSSize(width: VPNPopoverView.panelWidth, height: lastMeasuredHeight)
        )
    }

    func closePopover() {
        panel.closePanel()
    }
}
