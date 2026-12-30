import Foundation

enum Placement: String, CaseIterable {
    case left = "左半屏"
    case right = "右半屏"
    case fill = "最大化"
    case center = "居中"
}

enum TrayWidgetID: String, CaseIterable, Codable, Identifiable {
    case systemMonitor
    case workerDashboard
    case agentQuota
    case vpn
    case battery
    case inputSource
    case controlCenter
    case weather
    case clockCalendar

    var id: String { rawValue }

    static let defaultOrder: [TrayWidgetID] = [
        .systemMonitor,
        .workerDashboard,
        .agentQuota,
        .vpn,
        .battery,
        .inputSource,
        .controlCenter,
        .weather,
        .clockCalendar,
    ]

    static func normalized(_ raw: [String]?) -> [TrayWidgetID] {
        guard let raw, !raw.isEmpty else { return defaultOrder }
        var seen = Set<TrayWidgetID>()
        var result: [TrayWidgetID] = []
        for s in raw {
            if let id = TrayWidgetID(rawValue: s), seen.insert(id).inserted {
                result.append(id)
            }
        }
        for id in defaultOrder where seen.insert(id).inserted {
            result.append(id)
        }
        return result
    }

    var title: String {
        switch self {
        case .systemMonitor: return "系统监控指标"
        case .workerDashboard: return "打工人看板"
        case .agentQuota: return "Agent 余量看板"
        case .vpn: return "代理 / VPN"
        case .battery: return "电池"
        case .inputSource: return "输入法切换"
        case .controlCenter: return "控制中心"
        case .weather: return "天气预报"
        case .clockCalendar: return "时钟与日历"
        }
    }

    var detail: String {
        switch self {
        case .systemMonitor: return "实时显示 CPU、内存、温度与风扇，点击展开硬件监控与风扇控制。"
        case .workerDashboard: return "显示下班与久坐倒计时，联动法定节假日与调休，点击展开看板浮窗。"
        case .agentQuota: return "实时监测 Codex、Antigravity、Claude Code 等本地 Agent 配额余量。"
        case .vpn: return "显示代理状态图标，左键展开独立节点与模式控制面板，右键快速切换。"
        case .battery: return "显示独立电池状态与电量百分比，点击展开电源功耗与电源模式面板。"
        case .inputSource: return "显示当前输入法标识，左键选择输入法，右键一键循环切换。"
        case .controlCenter: return "集成 Wi-Fi、蓝牙、音量、多屏亮度/DDC、防休眠与外观主题切换。"
        case .weather: return "显示实时天气图标与温度，点击展开独立天气预报浮窗。"
        case .clockCalendar: return "显示时间与日期/休班，点击展开独立节假日月历浮窗。"
        }
    }
}

/// AppKit uses a bottom-left origin. Accessibility uses the top left of the primary display.
struct Display: Equatable {
    var barHeight: CGFloat { 40 }
    static let barRadiusValue: CGFloat = 0
    var barRadius: CGFloat { Self.barRadiusValue }
    var bottomGap: CGFloat { 0 }
    let frame: CGRect
    let visible: CGRect
    let primaryTop: CGFloat
    var screenID: UInt32 = 0
    var uuid: String = ""
    var name: String = ""

    func bar(width: CGFloat) -> CGRect {
        let w = max(0, min(width, visible.width))
        return CGRect(x: floor(visible.midX - w / 2), y: visible.minY, width: w, height: barHeight)
    }

    var fullBar: CGRect {
        CGRect(x: visible.minX, y: visible.minY, width: visible.width, height: barHeight)
    }

    func flipped(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: primaryTop - rect.maxY, width: rect.width, height: rect.height)
    }

    var workArea: CGRect {
        var area = flipped(visible)
        area.size.height = max(1, area.height - barHeight - bottomGap)
        return area
    }

    func target(_ placement: Placement, current: CGRect) -> CGRect {
        let area = workArea
        let half = floor(area.width / 2)
        switch placement {
        case .left:
            return CGRect(x: area.minX, y: area.minY, width: half, height: area.height)
        case .right:
            return CGRect(x: area.minX + half, y: area.minY, width: area.width - half, height: area.height)
        case .fill:
            return area
        case .center:
            let size = CGSize(width: min(area.width, current.width), height: min(area.height, current.height))
            return CGRect(x: floor(area.midX - size.width / 2), y: floor(area.midY - size.height / 2),
                          width: size.width, height: size.height)
        }
    }

    func transfer(_ rect: CGRect, from source: Display) -> CGRect {
        let old = source.workArea, new = workArea
        let size = CGSize(width: min(rect.width, new.width), height: min(rect.height, new.height))
        func map(_ origin: CGFloat, _ length: CGFloat, _ spare: CGFloat) -> CGFloat {
            length <= 0 ? floor(spare / 2) : (spare * min(1, max(0, origin / length))).rounded()
        }
        return CGRect(x: new.minX + map(rect.minX - old.minX, old.width - rect.width, new.width - size.width),
                      y: new.minY + map(rect.minY - old.minY, old.height - rect.height, new.height - size.height),
                      width: size.width, height: size.height)
    }

    func coversWorkArea(_ frame: CGRect) -> Bool {
        let area = flipped(visible)
        return abs(frame.minX - area.minX) <= 3 && abs(frame.minY - area.minY) <= 3 &&
            abs(frame.maxX - area.maxX) <= 3 && abs(frame.maxY - area.maxY) <= 3
    }

    static func owner(of rect: CGRect?, displayUUID: String? = nil, among displays: [Display]) -> Int {
        guard !displays.isEmpty else { return 0 }
        if let displayUUID, !displayUUID.isEmpty {
            if displayUUID == "Main" { return 0 }
            if let matched = displays.firstIndex(where: {
                !$0.uuid.isEmpty && $0.uuid.caseInsensitiveCompare(displayUUID) == .orderedSame
            }) {
                return matched
            }
        }
        guard let rect else { return 0 }
        var best = 0
        var largest: CGFloat = 0
        for (index, display) in displays.enumerated() {
            let intersection = display.flipped(display.frame).intersection(rect)
            guard !intersection.isNull else { continue }
            let area = intersection.width * intersection.height
            if area > largest {
                best = index
                largest = area
            }
        }
        return best
    }
}

/// Both the panel and its contents share this calculation. The transparent desktop
/// on either side of the bar remains outside the window's hit region.
struct StripLayout: Equatable {
    let visible: Int
    let overflow: Int
    let widths: [CGFloat]
    let width: CGFloat
    let taskStart: CGFloat
    let trailingStart: CGFloat
    let button: CGFloat
    let gap: CGFloat
    let margin: CGFloat
    let launcherWidth: CGFloat
    let clockWidth: CGFloat
    let nowPlayingWidth: CGFloat
    let monitorWidth: CGFloat
    let controlCenterWidth: CGFloat
    let permissionWidth: CGFloat
    let drawerWidth: CGFloat
    let trashWidth: CGFloat
    let desktopWidth: CGFloat
    static let more: CGFloat = 44

    init(screenWidth: CGFloat, preferredWidths: [CGFloat],
         permission: Bool, launcher: Bool = true, drawer: Bool = false, trash: Bool = false, showDesktop: Bool = false,
         nowPlayingWidth: CGFloat = 0, monitorWidth: CGFloat = 0,
         controlCenter: Bool = false, clockWidth: CGFloat = 0,
         exactMaxWidth: CGFloat? = nil) {
        let count = preferredWidths.count
        button = 32
        gap = 2
        margin = 6
        let maxWidth = exactMaxWidth ?? max(0, floor(min(screenWidth - 24, screenWidth * 0.89)))
        launcherWidth = launcher ? button : 0
        drawerWidth = drawer && screenWidth >= 460 ? button : 0
        trashWidth = trash && screenWidth >= 520 ? button : 0
        self.nowPlayingWidth = nowPlayingWidth > 0 && screenWidth >= 760 ? nowPlayingWidth : 0
        self.monitorWidth = monitorWidth > 0 && screenWidth >= 820 ? monitorWidth : 0
        self.controlCenterWidth = controlCenter && screenWidth >= 600 ? 32 : 0
        self.clockWidth = clockWidth > 0 && screenWidth >= 640 ? clockWidth : 0
        desktopWidth = showDesktop && screenWidth >= 560 ? 24 : 0
        let trailingParts = [
            drawerWidth, trashWidth,
            self.nowPlayingWidth, self.monitorWidth, self.controlCenterWidth, self.clockWidth,
            desktopWidth
        ].filter { $0 > 0 }
        let trailingItems = trailingParts.reduce(0, +) + CGFloat(max(0, trailingParts.count - 1)) * gap
        let trailing = margin + trailingItems
        let rawPermission: CGFloat = permission ? (screenWidth < 560 ? 38 : 118) : 0
        let hasLeading = launcherWidth > 0 || permission
        let rawDividers: CGFloat = count == 0 ? 0 : 11
        let leadingDivider: CGFloat = (count > 0 && hasLeading) ? rawDividers : 0
        let trailingDivider: CGFloat = (count > 0 && !trailingParts.isEmpty) ? rawDividers : 0
        let reserve = margin + launcherWidth + trailing + leadingDivider + trailingDivider + (count > 0 ? Self.more : 0)
        permissionWidth = permission ? max(0, min(rawPermission, maxWidth - reserve - gap)) : 0
        let leadingGap: CGFloat = (launcherWidth > 0 && permissionWidth > 0) ? gap : 0
        let leading = margin + launcherWidth + leadingGap + permissionWidth
        let desired = preferredWidths
        let minima = desired.map { min($0, 100) }
        let maxDivSpace = max(0, floor(maxWidth - leading - trailing))
        let totalRawDiv = leadingDivider + trailingDivider
        let divScale: CGFloat = totalRawDiv > 0 ? min(1, maxDivSpace / totalRawDiv) : 0
        let actualLeadingDiv = floor(leadingDivider * divScale)
        let actualTrailingDiv = floor(trailingDivider * divScale)
        taskStart = leading + actualLeadingDiv
        let available = max(0, maxWidth - taskStart - trailing - actualTrailingDiv)
        let total = minima.reduce(0, +) + CGFloat(max(0, count - 1)) * gap
        let reserveMore = total > available ? Self.more + gap : 0
        var fit = 0
        var minimum: CGFloat = 0
        for width in minima {
            let next = minimum + (fit > 0 ? gap : 0) + width
            guard next + reserveMore <= available else { break }
            fit += 1
            minimum = next
        }
        visible = fit
        overflow = count - fit
        let more = overflow > 0 ? Self.more + (fit > 0 ? gap : 0) : 0
        let shown = desired.prefix(fit)
        var remaining = max(0, available - more - CGFloat(max(0, fit - 1)) * gap)
        var cap = CGFloat.greatestFiniteMagnitude
        if shown.reduce(0, +) > remaining {
            for (index, width) in shown.sorted().enumerated() {
                cap = floor(remaining / CGFloat(fit - index))
                if width > cap { break }
                remaining -= width
            }
        }
        widths = shown.map { min($0, cap) }
        let used = more + widths.reduce(0, +) + CGFloat(max(0, fit - 1)) * gap
        let emptyGap = min(8, max(0, maxWidth - taskStart - trailing))
        trailingStart = taskStart + used + (count == 0 ? emptyGap : actualTrailingDiv)
        width = min(maxWidth, trailingStart + trailing)
    }
}

/// AX reports windows in z-order. Preserve existing slots even when titles or focus change.
func stableOrder<Key: Hashable>(previous: [Key], incoming: [Key]) -> [Key] {
    var remaining = Set(incoming)
    return (previous + incoming).filter { remaining.remove($0) != nil }
}

struct TaskTitle: Hashable {
    let pid: pid_t
    let title: String

    /// Prefix only colliding titles in the same process. Keep the index visible even at minimum width.
    static func distinct(_ titles: [Self]) -> [String] {
        let counts = Dictionary(grouping: titles, by: { $0 }).mapValues(\.count)
        var seen: [Self: Int] = [:]
        return titles.map { item in
            guard counts[item, default: 0] > 1 else { return item.title }
            seen[item, default: 0] += 1
            return "\(seen[item]!) · \(item.title)"
        }
    }
}
