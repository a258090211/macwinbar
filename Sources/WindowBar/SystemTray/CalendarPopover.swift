import Cocoa
import SwiftUI
import EventKit

// MARK: - Dynamic Menu Bar Calendar Icon Factory (Calendr-inspired)

enum CalendarStatusIconFactory {
    static func icon(style: CalendarMenuIconStyle, date: Date = Date()) -> NSImage {
        let cal = Calendar.current
        let day = cal.component(.day, from: date)
        let wd = calWeekdaysZh[cal.component(.weekday, from: date) - 1]

        switch style {
        case .classic:
            let img = NSImage(systemSymbolName: "calendar", accessibilityDescription: "日历") ?? NSImage()
            img.isTemplate = true
            return img

        case .dateIcon, .compactIconOnly:
            return drawDateBoxIcon(day: day)

        case .dayOfWeekIcon:
            return drawWeekdayAndDateIcon(weekday: "周\(wd)", day: day)
        }
    }

    private static func drawDateBoxIcon(day: Int) -> NSImage {
        let w: CGFloat = 17
        let h: CGFloat = 15
        let img = NSImage(size: NSSize(width: w, height: h), flipped: true) { _ in
            let rect = NSRect(x: 1, y: 0.5, width: w - 2, height: h - 1)
            NSColor.black.setStroke()
            NSColor.black.setFill()

            let path = NSBezierPath(roundedRect: rect, xRadius: 2.6, yRadius: 2.6)
            path.lineWidth = 1.4
            path.stroke()

            // Top calendar header bar
            let barRect = NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: 3.4)
            let barPath = NSBezierPath(roundedRect: barRect, xRadius: 2.2, yRadius: 2.2)
            barPath.fill()
            NSRect(x: rect.minX, y: rect.minY + 1.8, width: rect.width, height: 1.8).fill()

            // Day number centered in lower body
            let str = "\(day)" as NSString
            let font = NSFont.systemFont(ofSize: day >= 10 ? 8.6 : 9.2, weight: .bold)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: NSColor.black
            ]
            let size = str.size(withAttributes: attrs)
            let tx = rect.midX - size.width / 2
            let ty = rect.minY + 3.4 + (rect.height - 3.4 - size.height) / 2 - 0.3
            str.draw(at: NSPoint(x: tx, y: ty), withAttributes: attrs)
            return true
        }
        img.isTemplate = true
        return img
    }

    private static func drawWeekdayAndDateIcon(weekday: String, day: Int) -> NSImage {
        let w: CGFloat = 24
        let h: CGFloat = 18
        let img = NSImage(size: NSSize(width: w, height: h), flipped: true) { _ in
            NSColor.black.setFill()
            let wdStr = weekday as NSString
            let wdAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 7.2, weight: .semibold),
                .foregroundColor: NSColor.black
            ]
            let wdSize = wdStr.size(withAttributes: wdAttrs)
            wdStr.draw(at: NSPoint(x: (w - wdSize.width) / 2, y: 0.2), withAttributes: wdAttrs)

            let dayStr = "\(day)" as NSString
            let dayAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .bold),
                .foregroundColor: NSColor.black
            ]
            let daySize = dayStr.size(withAttributes: dayAttrs)
            dayStr.draw(at: NSPoint(x: (w - daySize.width) / 2, y: 7.2), withAttributes: dayAttrs)
            return true
        }
        img.isTemplate = true
        return img
    }
}

// MARK: - Popover UI Mode State

enum CalendarPopoverTab: String {
    case calendar
    case weather
}

final class CalendarPopoverUIState: ObservableObject {
    @Published var activeTab: CalendarPopoverTab = .calendar
    @Published var showMonthPicker = false
    @Published var showQuickAdd = false
    @Published var showSettings = false
    @Published var showWeatherCityPicker = false
    @Published var quickAddText = ""
    @Published var quickAddFeedback: String? = nil

    func closeSubpanels() -> Bool {
        if showMonthPicker || showQuickAdd || showSettings || showWeatherCityPicker {
            showMonthPicker = false
            showQuickAdd = false
            showSettings = false
            showWeatherCityPicker = false
            quickAddFeedback = nil
            return true
        }
        return false
    }
}

// MARK: - Grid Day Model

private struct CalendarGridCell: Identifiable {
    let id: String
    let date: Date
    let iso: String
    let day: Int
    let isOtherMonth: Bool
    let isWeekend: Bool
    let weekOfYear: Int
}

// MARK: - Native SwiftUI Calendar Popover View

private struct CalendarPopoverView: View {
    @ObservedObject var data: CalendarDataManager
    @ObservedObject var weather: WeatherDataManager
    @ObservedObject var ui: CalendarPopoverUIState
    let onClose: () -> Void

    @FocusState private var quickAddFocused: Bool

    private static let offColor = Color(red: 0.16, green: 0.71, blue: 0.28)
    private static let workColor = Color(red: 1.0, green: 0.23, blue: 0.19)

    private var gridRows: [[CalendarGridCell]] {
        let cal = Calendar.current
        var comps = DateComponents()
        comps.year = data.viewYear
        comps.month = data.viewMonth
        comps.day = 1
        guard let firstDay = cal.date(from: comps) else { return [] }

        let weekday = cal.component(.weekday, from: firstDay) // 1=Sun, 2=Mon...
        let startOffset = (weekday + 5) % 7 // Monday-first offset (0..6)
        guard let gridStart = cal.date(byAdding: .day, value: -startOffset, to: firstDay) else { return [] }

        var rows: [[CalendarGridCell]] = []
        var idx = 0
        for _ in 0..<6 {
            var row: [CalendarGridCell] = []
            for col in 0..<7 {
                let dt = cal.date(byAdding: .day, value: idx, to: gridStart) ?? firstDay
                let c = cal.dateComponents([.year, .month, .day, .weekOfYear], from: dt)
                let iso = ChineseCalendarHelper.isoString(from: dt)
                let isOther = (c.month != data.viewMonth || c.year != data.viewYear)
                row.append(CalendarGridCell(
                    id: iso,
                    date: dt,
                    iso: iso,
                    day: c.day ?? 1,
                    isOtherMonth: isOther,
                    isWeekend: col >= 5,
                    weekOfYear: c.weekOfYear ?? 1
                ))
                idx += 1
            }
            rows.append(row)
        }
        return rows
    }

    private var monthHolidayCounts: (off: Int, work: Int) {
        var off = 0, work = 0
        let prefix = String(format: "%04d-%02d-", data.viewYear, data.viewMonth)
        for (k, v) in data.holidays where k.hasPrefix(prefix) {
            if v.isOffDay { off += 1 } else { work += 1 }
        }
        return (off, work)
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 8)

            if ui.showSettings {
                settingsView
            } else {
                if ui.showQuickAdd {
                    quickAddBar
                        .padding(.horizontal, 14)
                        .padding(.bottom, 8)
                }

                if ui.showMonthPicker {
                    monthYearPickerView
                        .padding(.horizontal, 14)
                        .padding(.bottom, 8)
                } else {
                    calendarGridSection
                        .padding(.horizontal, 12)
                }

                Divider().opacity(0.45).padding(.horizontal, 14).padding(.top, 7)

                selectedDateDetailCard
                    .padding(.horizontal, 14)
                    .padding(.top, 8)

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 10) {
                        eventsAndRemindersSection
                        holidaysSection
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
                    .padding(.bottom, 12)
                }
            }
        }
        .frame(width: 344, height: 576)
        .onChange(of: ui.showQuickAdd) { shown in
            if shown {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    quickAddFocused = true
                }
            }
        }
    }

    // MARK: - Unified Panel Tab Switcher (Calendar / Weather)

    private var panelTabSwitcher: some View {
        let snap = weather.snapshot
        let cond = snap.map { WeatherConditionInfo.from(code: $0.current.weatherCode, isDay: $0.current.isDay) }

        return HStack(spacing: 4) {
            panelTabButton(
                tab: .calendar,
                symbol: "calendar",
                title: "日历",
                badge: nil,
                multicolor: false
            )
            panelTabButton(
                tab: .weather,
                symbol: cond?.symbolName ?? "cloud.sun.fill",
                title: "天气",
                badge: snap.map { weather.formatTemp($0.current.temperatureC) },
                multicolor: true
            )
        }
        .padding(3)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func panelTabButton(
        tab: CalendarPopoverTab,
        symbol: String,
        title: String,
        badge: String?,
        multicolor: Bool
    ) -> some View {
        let selected = (ui.activeTab == tab)
        return Button {
            withAnimation(.easeInOut(duration: 0.14)) {
                ui.activeTab = tab
                if tab == .weather {
                    weather.refreshIfStale(maxAge: 900)
                } else {
                    data.reloadVisibleData()
                }
            }
        } label: {
            HStack(spacing: 5) {
                if multicolor {
                    Image(systemName: symbol)
                        .symbolRenderingMode(.multicolor)
                        .font(.system(size: 11.5))
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(selected ? PanelPalette.ink : .secondary)
                }
                Text(title)
                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                    .foregroundColor(selected ? .primary : .secondary)
                if let badge = badge {
                    Text(badge)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(selected ? PanelPalette.ink : .secondary)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(selected ? Color.primary.opacity(0.11) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.14)) {
                    ui.showSettings = false
                    ui.showMonthPicker.toggle()
                }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("\(data.viewMonth)月")
                        .font(.system(size: 16, weight: .semibold))
                    Text("\(String(data.viewYear))")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundColor(.secondary)
                    Image(systemName: ui.showMonthPicker ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer()

            HStack(spacing: 4) {
                headerSmallButton(title: "今天") {
                    ui.showMonthPicker = false
                    ui.showSettings = false
                    data.jumpToToday()
                }
                headerIconButton(symbol: "chevron.left", help: "上个月 (⌘←)") {
                    data.shiftMonth(by: -1)
                }
                headerIconButton(symbol: "chevron.right", help: "下个月 (⌘→)") {
                    data.shiftMonth(by: 1)
                }
                headerIconButton(
                    symbol: "plus",
                    active: ui.showQuickAdd,
                    help: "自然语言新建日程 (N)"
                ) {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        ui.showSettings = false
                        ui.showQuickAdd.toggle()
                    }
                }
                headerIconButton(
                    symbol: "gearshape",
                    active: ui.showSettings,
                    help: "日历设置"
                ) {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        ui.showMonthPicker = false
                        ui.showQuickAdd = false
                        ui.showSettings.toggle()
                    }
                }
            }
        }
    }

    private func headerSmallButton(title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(Color.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 6.5, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func headerIconButton(symbol: String, active: Bool = false, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(active ? PanelPalette.inkContrast : .primary)
                .frame(width: 24, height: 24)
                .background(
                    active ? PanelPalette.ink : Color.primary.opacity(0.065),
                    in: RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }

    // MARK: - Month / Year Quick Picker

    private var monthYearPickerView: some View {
        VStack(spacing: 10) {
            HStack {
                Button { data.jumpToMonth(year: data.viewYear - 1, month: data.viewMonth) } label: {
                    Image(systemName: "chevron.left")
                        .frame(width: 26, height: 24)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)

                Spacer()
                Text("\(String(data.viewYear)) 年")
                    .font(.system(size: 14, weight: .semibold))
                    .monospacedDigit()
                Spacer()

                Button { data.jumpToMonth(year: data.viewYear + 1, month: data.viewMonth) } label: {
                    Image(systemName: "chevron.right")
                        .frame(width: 26, height: 24)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                ForEach(1...12, id: \.self) { m in
                    let selected = (m == data.viewMonth)
                    Button {
                        data.jumpToMonth(year: data.viewYear, month: m)
                        withAnimation(.easeInOut(duration: 0.12)) {
                            ui.showMonthPicker = false
                        }
                    } label: {
                        Text("\(m)月")
                            .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                            .foregroundColor(selected ? PanelPalette.inkContrast : .primary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 32)
                            .background(
                                selected ? PanelPalette.ink : Color.primary.opacity(0.055),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - Quick Natural-Language Event Entry

    private var quickAddBar: some View {
        let calList = data.availableCalendars.map { (id: $0.calendarIdentifier, title: $0.title) }
        let refDate = ChineseCalendarHelper.date(fromIso: data.selectedIso) ?? Date()
        let draft = NaturalLanguageEventParser.parse(ui.quickAddText, referenceDate: refDate, availableCalendars: calList)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 11.5))
                    .foregroundColor(PanelPalette.ink)

                TextField("如：明天 14:00-15:00 评审 /工作", text: $ui.quickAddText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($quickAddFocused)
                    .onSubmit {
                        submitQuickAdd(draft)
                    }

                if !ui.quickAddText.isEmpty {
                    Button {
                        submitQuickAdd(draft)
                    } label: {
                        Text("创建")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(PanelPalette.inkContrast)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(PanelPalette.ink, in: RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            if let d = draft, !ui.quickAddText.isEmpty {
                HStack(spacing: 5) {
                    Text(d.title)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                    Spacer()
                    ForEach(d.matchedTags.prefix(3), id: \.self) { tag in
                        Text(tag)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(PanelPalette.ink)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color.primary.opacity(0.11), in: Capsule())
                    }
                }
            }

            if let fb = ui.quickAddFeedback {
                Text(fb)
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
            }
        }
    }

    private func submitQuickAdd(_ draft: ParsedEventDraft?) {
        guard let draft = draft else { return }
        if !data.hasCalendarAccess {
            ui.quickAddFeedback = "请先在下方授予「系统日历」访问权限"
            data.requestCalendarAccess()
            return
        }
        if data.createEvent(from: draft) {
            ui.quickAddText = ""
            ui.quickAddFeedback = "已创建：\(draft.title)"
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                ui.quickAddFeedback = nil
                ui.showQuickAdd = false
            }
        } else {
            ui.quickAddFeedback = "创建失败，请检查默认日历是否可写"
        }
    }

    // MARK: - Calendar Grid

    private var calendarGridSection: some View {
        let showWeeks = data.settings.showWeekNumbers
        let headers = ["一", "二", "三", "四", "五", "六", "日"]

        return VStack(spacing: 4) {
            HStack(spacing: 2) {
                if showWeeks {
                    Text("周")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.secondary.opacity(0.65))
                        .frame(width: 22)
                }
                ForEach(0..<7, id: \.self) { i in
                    Text(headers[i])
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(i >= 5 ? .secondary.opacity(0.7) : .secondary)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.bottom, 2)

            ForEach(0..<gridRows.count, id: \.self) { rIdx in
                let row = gridRows[rIdx]
                HStack(spacing: 2) {
                    if showWeeks, let first = row.first {
                        Text("\(first.weekOfYear)")
                            .font(.system(size: 9.5, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .foregroundColor(.secondary.opacity(0.55))
                            .frame(width: 22)
                    }
                    ForEach(row) { cell in
                        dayCellView(cell)
                    }
                }
            }

            // Legend + month summary
            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    Circle().fill(Self.offColor).frame(width: 5.5, height: 5.5)
                    Text("法定放假")
                }
                HStack(spacing: 4) {
                    Circle().fill(Self.workColor).frame(width: 5.5, height: 5.5)
                    Text("调休补班")
                }
                Spacer()
                let counts = monthHolidayCounts
                let summary: String = {
                    var parts: [String] = []
                    if counts.off > 0 { parts.append("休 \(counts.off) 天") }
                    if counts.work > 0 { parts.append("班 \(counts.work) 天") }
                    return parts.isEmpty ? "本月无调休" : parts.joined(separator: " · ")
                }()
                Text(summary)
            }
            .font(.system(size: 10.5))
            .foregroundColor(.secondary)
            .padding(.horizontal, 4)
            .padding(.top, 5)
        }
    }

    private func dayCellView(_ cell: CalendarGridCell) -> some View {
        let isToday = (cell.iso == data.todayIso)
        let isSelected = (cell.iso == data.selectedIso)
        let holiday = data.holidays[cell.iso]
        let lunar = ChineseCalendarHelper.lunarInfo(for: cell.date)
        let eventDots = data.monthEventDots[cell.iso] ?? []

        let lunarText = !lunar.label.isEmpty ? lunar.label : lunar.shortLunar
        let lunarColor: Color = {
            if cell.isOtherMonth { return .secondary.opacity(0.35) }
            if lunar.isFestival { return .orange }
            if lunar.isSolarTerm { return .blue }
            return .secondary
        }()

        return Button {
            data.selectDate(cell.iso)
        } label: {
            ZStack(alignment: .topTrailing) {
                VStack(spacing: 1) {
                    Text("\(cell.day)")
                        .font(.system(size: 12, weight: (isToday || isSelected) ? .semibold : .regular))
                        .monospacedDigit()
                        .foregroundColor(
                            isToday ? PanelPalette.inkContrast :
                            isSelected ? PanelPalette.ink :
                            cell.isOtherMonth ? .secondary.opacity(0.35) :
                            cell.isWeekend ? .secondary : .primary
                        )
                        .frame(width: 21, height: 21)
                        .background(
                            Circle().fill(isToday ? PanelPalette.ink : Color.clear)
                        )

                    Text(lunarText)
                        .font(.system(size: 8.5, weight: (lunar.isFestival || lunar.isSolarTerm) ? .medium : .regular))
                        .foregroundColor(lunarColor)
                        .lineLimit(1)
                        .frame(height: 10)

                    HStack(spacing: 2) {
                        ForEach(0..<eventDots.count, id: \.self) { idx in
                            Circle()
                                .fill(Color(nsColor: eventDots[idx]))
                                .frame(width: 3.5, height: 3.5)
                        }
                    }
                    .frame(height: 4)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 40)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isSelected && !isToday ? Color.primary.opacity(0.12) : Color.clear)
                )

                if let h = holiday {
                    Circle()
                        .fill(h.isOffDay ? Self.offColor : Self.workColor)
                        .frame(width: 4.5, height: 4.5)
                        .opacity(cell.isOtherMonth ? 0.35 : 1)
                        .padding(.top, 3)
                        .padding(.trailing, 4)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Selected Date Detail Card

    private var selectedDateDetailCard: some View {
        let dt = ChineseCalendarHelper.date(fromIso: data.selectedIso) ?? Date()
        let cal = Calendar.current
        let y = cal.component(.year, from: dt)
        let m = cal.component(.month, from: dt)
        let d = cal.component(.day, from: dt)
        let wdIdx = cal.component(.weekday, from: dt) - 1
        let wd = calWeekdaysZh[wdIdx]
        let lunar = ChineseCalendarHelper.lunarInfo(for: dt)
        let holiday = data.holidays[data.selectedIso]

        let badgeText: String
        let badgeFg: Color
        let badgeBg: Color
        if let h = holiday {
            badgeText = h.isOffDay ? "休 · \(h.name)" : "班 · \(h.name)"
            badgeFg = h.isOffDay ? Self.offColor : Self.workColor
            badgeBg = badgeFg.opacity(0.15)
        } else {
            let isWknd = (wdIdx == 0 || wdIdx == 6)
            badgeText = isWknd ? "周末" : "工作日"
            badgeFg = .secondary
            badgeBg = Color.primary.opacity(0.08)
        }

        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(String(y))年\(m)月\(d)日 周\(wd)")
                    .font(.system(size: 12.5, weight: .semibold))
                Text(lunar.full)
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Text(badgeText)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(badgeFg)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(badgeBg, in: RoundedRectangle(cornerRadius: 5, style: .continuous))

            Button {
                data.openAppleCalendar(at: data.selectedIso)
                onClose()
            } label: {
                Image(systemName: "arrow.up.forward.app")
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                    .frame(width: 22, height: 22)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .help("在系统日历中打开此日期")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    // MARK: - Events & Reminders Section

    @ViewBuilder
    private var eventsAndRemindersSection: some View {
        if !data.hasCalendarAccess && !data.hasReminderAccess {
            HStack(spacing: 8) {
                Image(systemName: "calendar.badge.clock")
                    .font(.system(size: 13))
                    .foregroundColor(PanelPalette.ink)
                VStack(alignment: .leading, spacing: 1) {
                    Text("同步系统日程与提醒事项")
                        .font(.system(size: 11.5, weight: .medium))
                    Text("按需授权后显示当日会议、一键入会与待办")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                }
                Spacer()
                Button("授权") {
                    data.requestCalendarAccess()
                    data.requestReminderAccess()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        } else {
            VStack(alignment: .leading, spacing: 6) {
                // Summary Bar (Calendr EventListSummaryView style)
                HStack(spacing: 8) {
                    Text("日程与提醒")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.secondary)
                    Spacer()
                    if !data.selectedDaySummary.isEmpty {
                        HStack(spacing: 8) {
                            if data.selectedDaySummary.overdueCount > 0 {
                                summaryBadge("过期", count: data.selectedDaySummary.overdueCount, colors: data.selectedDaySummary.overdueColors)
                            }
                            if data.selectedDaySummary.allDayCount > 0 {
                                summaryBadge("全天", count: data.selectedDaySummary.allDayCount, colors: data.selectedDaySummary.allDayColors)
                            }
                            if data.selectedDaySummary.timedCount > 0 {
                                summaryBadge("日程", count: data.selectedDaySummary.timedCount, colors: data.selectedDaySummary.timedColors)
                            }
                        }
                    }
                }

                if data.selectedDayItems.isEmpty {
                    Text("当日无日程或提醒")
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary.opacity(0.75))
                        .padding(.vertical, 4)
                } else {
                    VStack(spacing: 5) {
                        ForEach(data.selectedDayItems) { item in
                            eventRowView(item)
                        }
                    }
                }
            }
        }
    }

    private func summaryBadge(_ label: String, count: Int, colors: [NSColor]) -> some View {
        HStack(spacing: 3) {
            HStack(spacing: 1.5) {
                ForEach(0..<min(colors.count, 3), id: \.self) { i in
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color(nsColor: colors[i]))
                        .frame(width: 2, height: 9)
                }
            }
            Text("\(label) \(count)")
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(.secondary)
        }
    }

    private func eventRowView(_ item: CalendarEventItem) -> some View {
        HStack(spacing: 8) {
            if item.isReminder {
                Button {
                    data.toggleReminderCompletion(item)
                } label: {
                    Image(systemName: item.isCompleted ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 13))
                        .foregroundColor(item.isCompleted ? .secondary : Color(nsColor: item.color))
                }
                .buttonStyle(.plain)
            } else {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color(nsColor: item.color))
                    .frame(width: 3, height: 24)
            }

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 5) {
                    Text(item.title)
                        .font(.system(size: 12, weight: .medium))
                        .strikethrough(item.isCompleted)
                        .foregroundColor(item.isCompleted ? .secondary : .primary)
                        .lineLimit(1)
                    if item.isInProgress {
                        Text("进行中")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(PanelPalette.inkContrast)
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .background(PanelPalette.ink, in: Capsule())
                    } else if item.isOverdue {
                        Text("已过期")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(Self.workColor)
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .background(Self.workColor.opacity(0.14), in: Capsule())
                    }
                }
                HStack(spacing: 5) {
                    Text(item.timeLabel)
                        .font(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                    if let loc = item.location, !loc.isEmpty {
                        Text("· \(loc)")
                            .font(.system(size: 10.5))
                            .foregroundColor(.secondary.opacity(0.8))
                            .lineLimit(1)
                    }
                }
            }

            Spacer()

            if let link = item.meetingLink {
                Button {
                    NSWorkspace.shared.open(link.url)
                    onClose()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: link.sfSymbol)
                            .font(.system(size: 9.5))
                        Text("加入")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundColor(PanelPalette.inkContrast)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3.5)
                    .background(PanelPalette.ink, in: RoundedRectangle(cornerRadius: 5.5, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("打开 \(link.provider)")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contextMenu {
            if let link = item.meetingLink {
                Button("加入 \(link.provider)") {
                    NSWorkspace.shared.open(link.url)
                    onClose()
                }
                Button("复制会议链接") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(link.url.absoluteString, forType: .string)
                }
                Divider()
            }
            if !item.isReminder {
                Button("跳过此日程的菜单栏提醒") {
                    data.skipEvent(item)
                }
            }
            Button("在系统日历中查看") {
                data.openAppleCalendar(at: data.selectedIso)
                onClose()
            }
        }
    }

    // MARK: - Holidays Section

    private var holidaysSection: some View {
        let monthGroups = data.groupedHolidays(year: data.viewYear, month: data.viewMonth)
        return VStack(alignment: .leading, spacing: 5) {
            Divider().opacity(0.4)
            if !monthGroups.isEmpty {
                Text("\(data.viewMonth)月节假日与调休")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.secondary)
                ForEach(monthGroups.prefix(4)) { g in
                    HStack {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(g.isOffDay ? Self.offColor : Self.workColor)
                                .frame(width: 5.5, height: 5.5)
                            Text("\(g.name)（\(g.isOffDay ? "休" : "班")）")
                                .font(.system(size: 11.5))
                        }
                        Spacer()
                        let extra = (g.isOffDay && g.days > 1) ? " · \(g.days)天" : ""
                        Text("\(formatRange(g.start, g.end))\(extra)")
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundColor(.secondary)
                    }
                }
            } else {
                Text("近期法定节假日")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.secondary)
                let upcoming = data.groupedHolidays()
                    .filter { $0.isOffDay && $0.end >= data.todayIso }
                    .prefix(3)
                ForEach(Array(upcoming)) { g in
                    let diff = ChineseCalendarHelper.diffDays(from: data.todayIso, to: g.start)
                    HStack {
                        HStack(spacing: 6) {
                            Circle().fill(Self.offColor).frame(width: 5.5, height: 5.5)
                            Text(g.name).font(.system(size: 11.5))
                        }
                        Spacer()
                        let right = diff <= 0 ? "假期中" : "还有 \(diff) 天 · \(formatRange(g.start, g.end))"
                        Text(right)
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundColor(.secondary)
                    }
                }
            }
        }
    }

    private func formatRange(_ s: String, _ e: String) -> String {
        let sp = s.split(separator: "-")
        let ep = e.split(separator: "-")
        guard sp.count == 3, ep.count == 3 else { return s }
        return s == e ? "\(sp[1])/\(sp[2])" : "\(sp[1])/\(sp[2])-\(ep[1])/\(ep[2])"
    }

    // MARK: - Inline Settings View

    private var settingsView: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("菜单栏图标样式")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(.secondary)
                    Picker("", selection: $data.settings.iconStyle) {
                        ForEach(CalendarMenuIconStyle.allCases) { style in
                            Text(style.title).tag(style)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                // Live Menu Bar Tag Composer
                menuBarTagComposerSection

                VStack(alignment: .leading, spacing: 6) {
                    Text("月历与提醒")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(.secondary)
                    Toggle("月历显示周数 (Week Number)", isOn: $data.settings.showWeekNumbers)
                    Toggle("会议开始前 1 分钟全屏防错过提醒", isOn: $data.settings.enableFullscreenAlert)
                }
                .font(.system(size: 12))
                .toggleStyle(ThemedSwitchToggleStyle())
                .controlSize(.small)

                VStack(alignment: .leading, spacing: 5) {
                    Text("高级多时区自定义格式（可选，留空使用上方标签）")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.secondary)
                    TextField("如 HH:mm | HH:mm@GMT-8 'PT'", text: $data.settings.customMenuBarFormat)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11))
                    if !data.settings.customMenuBarFormat.isEmpty {
                        Text("多时区预览：\(MenuBarDateFormatter.format(data.settings.customMenuBarFormat))")
                            .font(.system(size: 10.5))
                            .foregroundColor(PanelPalette.ink)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("系统权限与日历筛选")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(.secondary)

                    HStack {
                        Text("系统日历")
                            .font(.system(size: 12))
                        Spacer()
                        if data.hasCalendarAccess {
                            Text("已授权").font(.system(size: 11)).foregroundColor(Self.offColor)
                        } else {
                            Button("请求授权") { data.requestCalendarAccess() }
                                .controlSize(.mini)
                        }
                    }

                    HStack {
                        Text("提醒事项 (Reminders)")
                            .font(.system(size: 12))
                        Spacer()
                        if data.hasReminderAccess {
                            Text("已授权").font(.system(size: 11)).foregroundColor(Self.offColor)
                        } else {
                            Button("请求授权") { data.requestReminderAccess() }
                                .controlSize(.mini)
                        }
                    }

                    if !data.availableCalendars.isEmpty {
                        Divider().opacity(0.4)
                        ForEach(data.availableCalendars, id: \.calendarIdentifier) { cal in
                            let isOn = !data.settings.disabledCalendarIDs.contains(cal.calendarIdentifier)
                            Toggle(isOn: Binding(
                                get: { isOn },
                                set: { enabled in
                                    var set = Set(data.settings.disabledCalendarIDs)
                                    if enabled { set.remove(cal.calendarIdentifier) }
                                    else { set.insert(cal.calendarIdentifier) }
                                    data.settings.disabledCalendarIDs = Array(set)
                                }
                            )) {
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(Color(nsColor: cal.color ?? .systemBlue))
                                        .frame(width: 7, height: 7)
                                    Text(cal.title)
                                        .font(.system(size: 11.5))
                                        .lineLimit(1)
                                }
                            }
                            .toggleStyle(.checkbox)
                        }
                    }
                }

                HStack {
                    Button("刷新节假日与日程") {
                        data.loadAllHolidays(forceNetwork: true)
                        data.reloadEventKitData()
                    }
                    .controlSize(.small)
                    Spacer()
                    Button("完成") {
                        withAnimation(.easeInOut(duration: 0.12)) {
                            ui.showSettings = false
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
        }
    }

    // MARK: - Tag-Based Live-Preview Menu Bar Composer

    private var menuBarTagComposerSection: some View {
        let now = Date()
        let previewText = data.settings.formattedMenuBarText(
            date: now,
            holidays: data.holidays,
            nextEventSummary: data.nextEventMenuBarSummary(),
            previewMode: true
        )
        let iconImg = CalendarStatusIconFactory.icon(style: data.settings.iconStyle, date: now)

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("菜单栏实时预览与自由组合")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(.secondary)
                Spacer()
                Menu("快捷预设") {
                    Button("中文经典 (12/08 周二 休)") {
                        data.settings.customMenuBarFormat = ""
                        data.settings.menuBarSeparator = .space
                        data.settings.menuBarTokens = [.monthDaySlash, .weekdayZh, .holidayBadge, .nextEvent]
                    }
                    Button("英文极简 (Tue Dec 8)") {
                        data.settings.customMenuBarFormat = ""
                        data.settings.menuBarSeparator = .space
                        data.settings.menuBarTokens = [.weekdayEnShort, .monthShortDayEn, .nextEvent]
                    }
                    Button("英文完整 (Tuesday, Dec 8 · 4:24 PM)") {
                        data.settings.customMenuBarFormat = ""
                        data.settings.menuBarSeparator = .comma
                        data.settings.menuBarTokens = [.weekdayEnFull, .monthShortDayEn, .time12En]
                    }
                    Button("中英混排 (Dec 8 周二 休)") {
                        data.settings.customMenuBarFormat = ""
                        data.settings.menuBarSeparator = .space
                        data.settings.menuBarTokens = [.monthShortDayEn, .weekdayZh, .holidayBadge, .nextEvent]
                    }
                    Button("日期 + 时间 + 农历") {
                        data.settings.customMenuBarFormat = ""
                        data.settings.menuBarSeparator = .dot
                        data.settings.menuBarTokens = [.monthDayZh, .weekdayZh, .lunarShort, .time24]
                    }
                }
                .menuStyle(.borderlessButton)
                .font(.system(size: 10.5))
                .fixedSize()
            }

            // Live Menu Bar Preview Pill
            HStack(spacing: 5) {
                Image(nsImage: iconImg)
                    .renderingMode(.template)
                    .foregroundColor(.primary)
                if data.settings.iconStyle != .compactIconOnly {
                    Text(previewText.isEmpty ? "（未选标签，仅显示图标）" : previewText)
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                        .foregroundColor(previewText.isEmpty ? .secondary : .primary)
                        .lineLimit(1)
                } else {
                    Text("仅图标模式")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.6)
            )

            // Active tokens sequence (reorderable + removable)
            if !data.settings.menuBarTokens.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("已选顺序（点击箭头调整顺序）")
                            .font(.system(size: 10.5))
                            .foregroundColor(.secondary)
                        Spacer()
                        Button("清空") {
                            data.settings.menuBarTokens = []
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(Array(data.settings.menuBarTokens.enumerated()), id: \.offset) { idx, token in
                                activeTokenChip(token: token, index: idx)
                            }
                        }
                        .padding(.vertical, 1)
                    }
                }
            }

            // Separator selector
            HStack(spacing: 6) {
                Text("分隔符")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                Picker("", selection: $data.settings.menuBarSeparator) {
                    ForEach(CalendarMenuBarSeparator.allCases) { sep in
                        Text(sep.title).tag(sep)
                    }
                }
                .pickerStyle(.segmented)
                .controlSize(.mini)
                .labelsHidden()
            }

            // Interactive Tag Palette (tap to add/remove, with live examples)
            VStack(alignment: .leading, spacing: 5) {
                Text("点击添加或取消标签（支持中/英文月份与星期）")
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 3), spacing: 5) {
                    ForEach(CalendarMenuBarToken.allCases) { token in
                        let isSelected = data.settings.menuBarTokens.contains(token)
                        let sample = token.render(
                            date: now,
                            holidays: data.holidays,
                            nextEventSummary: data.nextEventMenuBarSummary(),
                            previewMode: true
                        ) ?? token.label

                        Button {
                            toggleToken(token)
                        } label: {
                            VStack(spacing: 1.5) {
                                Text(sample)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(isSelected ? PanelPalette.inkContrast : .primary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                                Text(token.label)
                                    .font(.system(size: 9))
                                    .foregroundColor(isSelected ? PanelPalette.inkContrast.opacity(0.82) : .secondary)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .padding(.horizontal, 4)
                            .background(
                                isSelected ? PanelPalette.ink : Color.primary.opacity(0.055),
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func activeTokenChip(token: CalendarMenuBarToken, index: Int) -> some View {
        let count = data.settings.menuBarTokens.count
        return HStack(spacing: 3) {
            if index > 0 {
                Button {
                    data.settings.menuBarTokens.swapAt(index, index - 1)
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 8.5, weight: .bold))
                }
                .buttonStyle(.plain)
            }

            Text(token.label)
                .font(.system(size: 10.5, weight: .medium))

            if index < count - 1 {
                Button {
                    data.settings.menuBarTokens.swapAt(index, index + 1)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8.5, weight: .bold))
                }
                .buttonStyle(.plain)
            }

            Button {
                data.settings.menuBarTokens.remove(at: index)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .opacity(0.75)
            }
            .buttonStyle(.plain)
        }
        .foregroundColor(PanelPalette.ink)
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(Color.primary.opacity(0.11), in: Capsule())
    }

    private func toggleToken(_ token: CalendarMenuBarToken) {
        if let idx = data.settings.menuBarTokens.firstIndex(of: token) {
            data.settings.menuBarTokens.remove(at: idx)
        } else {
            data.settings.menuBarTokens.append(token)
        }
    }
}

// MARK: - Bottom Taskbar Calendar & Weather Controller

struct TrayClockSnapshot: Equatable {
    var timeText: String
    var dateText: String
    var holidayTag: String?   // "休" or "班"
    var isHolidayOff: Bool
    var weatherSymbol: String?
    var weatherTemp: String?
    var tooltip: String
}

final class CalendarTrayController: NSObject {
    private let panel: GlassPopoverPanel
    private let hostingVC: NSHostingController<CalendarPopoverView>
    private let data = CalendarDataManager.shared
    private let weather = WeatherDataManager.shared
    private let uiState = CalendarPopoverUIState()

    private var keyMonitor: Any?
    private var scrollMonitor: Any?
    private var lastScrollSwitchTime: TimeInterval = 0
    private var minuteTimer: Timer?
    private var weatherObserver: Any?
    private var dataObserver: Any?

    var onWillOpen: (() -> Void)?
    var onSummaryChanged: (() -> Void)?

    var isShown: Bool { panel.isShown }

    override init() {
        hostingVC = NSHostingController(
            rootView: CalendarPopoverView(
                data: CalendarDataManager.shared,
                weather: WeatherDataManager.shared,
                ui: CalendarPopoverUIState(),
                onClose: {}
            )
        )
        panel = GlassPopoverPanel(contentViewController: hostingVC)

        super.init()

        hostingVC.rootView = CalendarPopoverView(
            data: data,
            weather: weather,
            ui: uiState,
            onClose: { [weak self] in self?.closePopover() }
        )

        panel.onClose = { [weak self] in
            self?.removeInputMonitors()
        }

        // Refresh taskbar clock & weather summary periodically and on changes.
        let timer = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
            self?.onSummaryChanged?()
        }
        RunLoop.main.add(timer, forMode: .common)
        minuteTimer = timer

        dataObserver = data.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.onSummaryChanged?() }
        }
        weatherObserver = weather.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.onSummaryChanged?() }
        }
        weather.refreshIfStale(maxAge: 1800)
    }

    deinit {
        minuteTimer?.invalidate()
        removeInputMonitors()
    }

    func currentSnapshot(now: Date = Date()) -> TrayClockSnapshot {
        let cal = Calendar.current
        let hour = cal.component(.hour, from: now)
        let minute = cal.component(.minute, from: now)
        let timeText = String(format: "%02d:%02d", hour, minute)

        let month = cal.component(.month, from: now)
        let day = cal.component(.day, from: now)
        let weekdayIndex = cal.component(.weekday, from: now)
        let weekdays = ["", "周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        let wd = (weekdayIndex >= 1 && weekdayIndex <= 7) ? weekdays[weekdayIndex] : ""
        let dateText = "\(month)/\(day) \(wd)"

        let iso = String(format: "%04d-%02d-%02d",
                         cal.component(.year, from: now), month, day)
        var holidayTag: String? = nil
        var isOff = false
        if let info = data.holidays[iso] {
            holidayTag = info.isOffDay ? "休" : "班"
            isOff = info.isOffDay
        }

        var weatherSymbol: String? = nil
        var weatherTemp: String? = nil
        var tooltipParts = ["\(dateText) \(timeText)"]
        if let info = data.holidays[iso] {
            tooltipParts.append("\(info.name)（\(info.isOffDay ? "休" : "班")）")
        }
        if let w = weather.snapshot {
            let cond = WeatherConditionInfo.from(code: w.current.weatherCode, isDay: w.current.isDay)
            weatherSymbol = cond.menuBarSymbolName
            weatherTemp = "\(Int(round(w.current.temperatureC)))°"
            tooltipParts.append("\(w.cityName) \(cond.label) \(Int(round(w.current.temperatureC)))°C")
        }

        return TrayClockSnapshot(
            timeText: timeText,
            dateText: dateText,
            holidayTag: holidayTag,
            isHolidayOff: isOff,
            weatherSymbol: weatherSymbol,
            weatherTemp: weatherTemp,
            tooltip: tooltipParts.joined(separator: " · ")
        )
    }

    func toggle(above taskbar: TaskbarPanel, anchor: NSView, tab: CalendarPopoverTab = .calendar) {
        if panel.isShown {
            let sameHost = panel.currentHost === taskbar && uiState.activeTab == tab
            closePopover()
            if sameHost { return }
        }
        openPopover(above: taskbar, anchor: anchor, tab: tab)
    }

    func openPopover(above taskbar: TaskbarPanel, anchor: NSView, tab: CalendarPopoverTab = .calendar) {
        onWillOpen?()
        uiState.activeTab = .calendar
        data.reloadVisibleData()
        panel.show(above: taskbar, anchor: anchor, size: NSSize(width: 344, height: 576))
        installInputMonitors()
    }

    func closePopover() {
        removeInputMonitors()
        panel.closePanel()
    }

    func contextMenu(for taskbar: TaskbarPanel, anchor: NSView) -> NSMenu {
        let menu = NSMenu()
        let calItem = NSMenuItem(title: "打开日历浮窗", action: nil, keyEquivalent: "")
        calItem.representedObject = MenuActionBox { [weak self, weak taskbar, weak anchor] in
            guard let self, let taskbar, let anchor else { return }
            self.openPopover(above: taskbar, anchor: anchor)
        }
        calItem.target = MenuActionDispatcher.shared
        calItem.action = #selector(MenuActionDispatcher.invoke(_:))
        menu.addItem(calItem)

        menu.addItem(.separator())

        let sysCal = NSMenuItem(title: "打开系统日历", action: #selector(openSystemCalendar), keyEquivalent: "")
        sysCal.target = self
        menu.addItem(sysCal)

        let refresh = NSMenuItem(title: "刷新节假日与日程", action: #selector(refreshAll), keyEquivalent: "")
        refresh.target = self
        menu.addItem(refresh)

        return menu
    }

    @objc private func openSystemCalendar() {
        data.openAppleCalendar(at: data.selectedIso)
    }

    @objc private func refreshAll() {
        data.loadAllHolidays(forceNetwork: true)
        data.reloadEventKitData()
        weather.refresh(force: true)
    }

    private func installInputMonitors() {
        removeInputMonitors()

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] ev in
            guard let self, self.panel.isShown, ev.window === self.panel else { return ev }

            if ev.keyCode == 53 {
                if self.uiState.closeSubpanels() { return nil }
                self.closePopover()
                return nil
            }
            if self.panel.firstResponder is NSTextView { return ev }
            guard self.uiState.activeTab == .calendar else { return ev }

            let cmd = ev.modifierFlags.contains(.command)
            switch ev.keyCode {
            case 123:
                if cmd { self.data.shiftMonth(by: -1) } else { self.data.moveSelection(byDays: -1) }
                return nil
            case 124:
                if cmd { self.data.shiftMonth(by: 1) } else { self.data.moveSelection(byDays: 1) }
                return nil
            case 125:
                self.data.moveSelection(byDays: 7)
                return nil
            case 126:
                self.data.moveSelection(byDays: -7)
                return nil
            default:
                if let ch = ev.charactersIgnoringModifiers?.lowercased() {
                    switch ch {
                    case "t": self.data.jumpToToday(); return nil
                    case "[": self.data.shiftMonth(by: -1); return nil
                    case "]": self.data.shiftMonth(by: 1); return nil
                    case "n":
                        self.uiState.showSettings = false
                        self.uiState.showMonthPicker = false
                        self.uiState.showQuickAdd = true
                        return nil
                    default: break
                    }
                }
            }
            return ev
        }

        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] ev in
            guard let self, self.panel.isShown, ev.window === self.panel else { return ev }
            guard self.uiState.activeTab == .calendar && !self.uiState.showSettings && !self.uiState.showMonthPicker else { return ev }
            guard ev.locationInWindow.y > 260 else { return ev }
            let primary = abs(ev.scrollingDeltaX) > abs(ev.scrollingDeltaY) ? ev.scrollingDeltaX : ev.scrollingDeltaY
            guard abs(primary) > 6 else { return ev }
            let now = ProcessInfo.processInfo.systemUptime
            if now - self.lastScrollSwitchTime > 0.35 {
                self.lastScrollSwitchTime = now
                self.data.shiftMonth(by: primary < 0 ? 1 : -1)
            }
            return nil
        }
    }

    private func removeInputMonitors() {
        if let km = keyMonitor { NSEvent.removeMonitor(km); keyMonitor = nil }
        if let sm = scrollMonitor { NSEvent.removeMonitor(sm); scrollMonitor = nil }
    }
}

private final class MenuActionBox: NSObject {
    let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
}

private final class MenuActionDispatcher: NSObject {
    static let shared = MenuActionDispatcher()
    @objc func invoke(_ sender: NSMenuItem) {
        (sender.representedObject as? MenuActionBox)?.handler()
    }
}
