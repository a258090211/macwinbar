import AppKit
import EventKit
import SwiftUI

/// Non-activating glass monthly calendar popover anchored above the taskbar clock
/// (referencing a258090211/mackit CalendarPopover: lunar/24 solar terms, CN statutory holidays,
/// EventKit events & reminders, natural-language quick-add, meeting links, keyboard & scroll nav).
@MainActor
final class CalendarPanel: NSPanel {
    private weak var host: TaskbarPanel?
    private weak var anchor: NSView?
    private let surface = GlassSurface(radius: 20, flipped: true)
    let engine: CalendarEngine
    private let ui = CalendarUIState()
    private let hosting: NSHostingController<CalendarPopoverView>
    private var keyMonitor: Any?
    private var scrollMonitor: Any?
    private var lastScrollTime: TimeInterval = 0
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(engine: CalendarEngine) {
        self.engine = engine
        hosting = NSHostingController(rootView: CalendarPopoverView(engine: engine, ui: ui))
        super.init(contentRect: CGRect(x: 0, y: 0, width: 344, height: 540),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "日历"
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

        ui.onResize = { [weak self] in self?.layoutPanel() }
        ui.onOpenCalendar = { [weak self] date in
            self?.dismiss()
            self?.engine.openAppleCalendar(at: date)
        }
        engine.onDataChanged = { [weak self] in
            guard let self, self.isVisible else { return }
            DispatchQueue.main.async { [weak self] in self?.layoutPanel() }
        }
    }

    deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
    }

    func toggle(on panel: TaskbarPanel, at button: NSView) {
        if isVisible {
            let same = host === panel
            dismiss()
            if same { return }
        }
        host = panel
        anchor = button
        ui.showMonthPicker = false
        ui.showQuickAdd = false
        ui.quickAddText = ""
        engine.resetToToday()
        panel.setLauncher(self, visible: true)
        installMonitors()
        layoutPanel()
        makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isVisible else { return }
            self.layoutPanel()
        }
    }

    private func installMonitors() {
        removeMonitors()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible, self.isKeyWindow else { return event }
            return self.handleKey(event)
        }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, self.isVisible, event.window === self else { return event }
            return self.handleScroll(event)
        }
    }

    private func removeMonitors() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor); self.keyMonitor = nil }
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor); self.scrollMonitor = nil }
    }

    private func handleKey(_ event: NSEvent) -> NSEvent? {
        if event.keyCode == 53 { // Esc
            if ui.showQuickAdd { ui.showQuickAdd = false; ui.onResize(); return nil }
            if ui.showMonthPicker { ui.showMonthPicker = false; ui.onResize(); return nil }
            dismiss()
            return nil
        }
        if firstResponder is NSTextView { return event }
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if mods == .command {
            switch event.keyCode {
            case 123: engine.shiftMonth(-1); return nil // ⌘←
            case 124: engine.shiftMonth(1); return nil  // ⌘→
            default: return event
            }
        }
        if mods.isEmpty {
            switch event.keyCode {
            case 123: engine.moveSelection(days: -1); return nil
            case 124: engine.moveSelection(days: 1); return nil
            case 126: engine.moveSelection(days: -7); return nil
            case 125: engine.moveSelection(days: 7); return nil
            default: break
            }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "[": engine.shiftMonth(-1); return nil
            case "]": engine.shiftMonth(1); return nil
            case "t": engine.resetToToday(); return nil
            case "n":
                if engine.hasCalendarAccess {
                    ui.showMonthPicker = false
                    ui.showQuickAdd = true
                    ui.onResize()
                    return nil
                }
            default: break
            }
        }
        return event
    }

    private func handleScroll(_ event: NSEvent) -> NSEvent? {
        guard !ui.showMonthPicker else { return event }
        // Only intercept wheel gestures over the upper calendar grid (AppKit y-up coordinates)
        // so the lower agenda/holiday ScrollView scrolls normally.
        guard event.locationInWindow.y > frame.height * 0.44 else { return event }
        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY
        let primary = abs(dx) > abs(dy) ? dx : dy
        guard abs(primary) > 6 else { return event }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastScrollTime > 0.35 else { return nil }
        lastScrollTime = now
        engine.shiftMonth(primary < 0 ? 1 : -1)
        return nil
    }

    private func layoutPanel() {
        guard let host else { return }
        let button = anchor ?? host.strip
        let screen = host.display.visible
        let width: CGFloat = min(344, max(300, screen.width - 20))
        if ui.panelWidth != width { ui.panelWidth = width }
        let y = host.frame.maxY + 9
        let maxHeight = max(280, min(616, screen.maxY - y - 10))
        hosting.view.layoutSubtreeIfNeeded()
        let fitted = hosting.sizeThatFits(in: NSSize(width: width, height: maxHeight))
        let height = min(maxHeight, max(340, ceil(fitted.height)))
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
                self.dismiss()
            }
        }
    }

    func dismiss() {
        guard host != nil || isVisible else { return }
        removeMonitors()
        host?.setLauncher(self, visible: false)
        host = nil
        anchor = nil
        if isVisible { orderOut(nil) }
    }
}

@MainActor
private final class CalendarUIState: ObservableObject {
    @Published var panelWidth: CGFloat = 344
    @Published var showMonthPicker = false
    @Published var showQuickAdd = false
    @Published var quickAddText = ""
    @Published var quickAddSaved = false
    var onResize: () -> Void = {}
    var onOpenCalendar: (Date) -> Void = { _ in }
}

private struct CalendarHoverButtonStyle: ButtonStyle {
    var radius: CGFloat = 8
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.13 : (hovered ? 0.07 : 0)))
            )
            .onHover { hovered = $0 }
    }
}

private struct CalendarPopoverView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var engine: CalendarEngine
    @ObservedObject var ui: CalendarUIState
    @FocusState private var quickAddFocused: Bool
    @State private var pickerYear: Int = Calendar.current.component(.year, from: Date())

    private let weekdays = ["一", "二", "三", "四", "五", "六", "日"]
    private let offColor = Color(red: 0.16, green: 0.71, blue: 0.28)
    private let workColor = Color(red: 1.0, green: 0.23, blue: 0.19)

    var body: some View {
        VStack(spacing: 8) {
            headerCard
            if ui.showMonthPicker {
                monthYearPickerCard
            }
            if ui.showQuickAdd {
                quickAddCard
            }
            calendarGridCard
            selectedDayDetailCard
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 8) {
                    eventsCard
                    holidaysCard
                }
            }
            .frame(maxHeight: 205)
        }
        .padding(10)
        .frame(width: ui.panelWidth, alignment: .top)
    }

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        return content()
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

    // MARK: Header

    private var headerCard: some View {
        HStack(spacing: 4) {
            Button {
                pickerYear = Calendar.current.component(.year, from: engine.displayedMonth)
                ui.showMonthPicker.toggle()
                if ui.showMonthPicker { ui.showQuickAdd = false }
                DispatchQueue.main.async { ui.onResize() }
            } label: {
                HStack(spacing: 4) {
                    Text(engine.monthTitle)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    Image(systemName: ui.showMonthPicker ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
            }
            .buttonStyle(CalendarHoverButtonStyle(radius: 7))

            Spacer()

            if !engine.isShowingToday {
                Button("今天") { engine.resetToToday() }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color(nsColor: .systemBlue))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .buttonStyle(CalendarHoverButtonStyle(radius: 6))
            }

            Button { engine.shiftMonth(-1) } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(CalendarHoverButtonStyle(radius: 7))

            Button { engine.shiftMonth(1) } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(CalendarHoverButtonStyle(radius: 7))

            if engine.hasCalendarAccess {
                Button {
                    ui.showQuickAdd.toggle()
                    if ui.showQuickAdd {
                        ui.showMonthPicker = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                            quickAddFocused = true
                            ui.onResize()
                        }
                    } else {
                        DispatchQueue.main.async { ui.onResize() }
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(ui.showQuickAdd ? .white : .secondary)
                        .frame(width: 24, height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(ui.showQuickAdd ? Color(nsColor: .systemBlue) : .clear)
                        )
                }
                .buttonStyle(CalendarHoverButtonStyle(radius: 7))
                .help("自然语言快速新建日程 (N)")
            }

            Button { engine.refreshAll() } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(CalendarHoverButtonStyle(radius: 7))
            .help("刷新节假日与日程")
        }
        .padding(.horizontal, 2)
    }

    // MARK: Collapsible Month/Year Picker

    private var monthYearPickerCard: some View {
        let currentComps = Calendar.current.dateComponents([.year, .month], from: engine.displayedMonth)
        return card {
            VStack(spacing: 8) {
                HStack {
                    Button { pickerYear -= 1 } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 24, height: 22)
                    }
                    .buttonStyle(CalendarHoverButtonStyle(radius: 6))
                    Spacer()
                    Text("\(pickerYear) 年")
                        .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                    Spacer()
                    Button { pickerYear += 1 } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 24, height: 22)
                    }
                    .buttonStyle(CalendarHoverButtonStyle(radius: 6))
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 4), spacing: 5) {
                    ForEach(1...12, id: \.self) { m in
                        let selected = currentComps.year == pickerYear && currentComps.month == m
                        Button("\(m)月") {
                            engine.jumpTo(year: pickerYear, month: m)
                            ui.showMonthPicker = false
                            DispatchQueue.main.async { ui.onResize() }
                        }
                        .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? .white : .primary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(selected ? Color(nsColor: .systemBlue) : Color.primary.opacity(0.05))
                        )
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(9)
        }
    }

    // MARK: Natural Language Quick-Add Bar

    private var quickAddCard: some View {
        let draft = NaturalLanguageEventParser.parse(
            ui.quickAddText, referenceDate: engine.selectedDate,
            availableCalendars: engine.writableCalendarTitles
        )
        return card {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color(nsColor: .systemBlue))
                    TextField("如：明天下午3点 产品评审 1小时", text: $ui.quickAddText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .focused($quickAddFocused)
                        .onSubmit { submitQuickAdd(draft) }
                    Button("创建") { submitQuickAdd(draft) }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3.5)
                        .background(Color(nsColor: .systemBlue).opacity(draft == nil ? 0.4 : 1), in: Capsule())
                        .buttonStyle(.plain)
                        .disabled(draft == nil)
                }
                if ui.quickAddSaved {
                    Label("已添加到系统日历", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(offColor)
                } else if let draft {
                    HStack(spacing: 4) {
                        Text(draft.title)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.primary.opacity(0.85))
                            .lineLimit(1)
                        ForEach(draft.matchedTags.prefix(3), id: \.self) { tag in
                            Text(tag)
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(Color(nsColor: .systemBlue))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Color(nsColor: .systemBlue).opacity(0.14), in: Capsule())
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
    }

    private func submitQuickAdd(_ draft: ParsedEventDraft?) {
        guard let draft, engine.createEvent(from: draft) else { return }
        ui.quickAddText = ""
        ui.quickAddSaved = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            ui.quickAddSaved = false
            ui.showQuickAdd = false
            ui.onResize()
        }
    }

    // MARK: 6×7 Calendar Grid

    private var calendarGridCard: some View {
        let weeks = engine.monthGridWeeks()
        let counts = engine.monthHolidayCounts()
        return card {
            VStack(spacing: 4) {
                HStack(spacing: 2) {
                    Text("周")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.tertiary)
                        .frame(width: 20)
                    ForEach(weekdays, id: \.self) { name in
                        Text(name)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(.bottom, 2)

                ForEach(weeks, id: \.weekNumber) { week in
                    HStack(spacing: 2) {
                        Text("\(week.weekNumber)")
                            .font(.system(size: 9.5).monospacedDigit())
                            .foregroundStyle(.tertiary)
                            .frame(width: 20)
                        ForEach(week.days) { cell in
                            dayCellView(cell)
                        }
                    }
                }

                Divider().opacity(0.45).padding(.top, 3)
                HStack(spacing: 10) {
                    HStack(spacing: 4) {
                        Circle().fill(offColor).frame(width: 5, height: 5)
                        Text("法定放假").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 4) {
                        Circle().fill(workColor).frame(width: 5, height: 5)
                        Text("调休补班").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if counts.off > 0 || counts.work > 0 {
                        Text("休 \(counts.off) 天 · 班 \(counts.work) 天")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                    } else {
                        Text("本月无调休")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.horizontal, 4)
                .padding(.top, 1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
        }
    }

    private func dayCellView(_ cell: CalendarEngine.DayCell) -> some View {
        let selected = engine.selectedIso == cell.id
        let dots = engine.monthEventDots[cell.id] ?? []
        return Button {
            engine.select(cell.date)
        } label: {
            ZStack(alignment: .topTrailing) {
                VStack(spacing: 1) {
                    Text("\(cell.day)")
                        .font(.system(size: 12, weight: cell.isToday || selected ? .semibold : .regular).monospacedDigit())
                        .foregroundStyle(
                            cell.isToday ? .white :
                                (selected ? Color(nsColor: .systemBlue) :
                                    (cell.inMonth ? (cell.isWeekend ? .secondary : .primary) : .secondary.opacity(0.35)))
                        )
                        .frame(width: 21, height: 21)
                        .background(
                            Circle().fill(cell.isToday ? Color(nsColor: .systemBlue) : .clear)
                        )

                    Group {
                        if !cell.lunar.label.isEmpty {
                            Text(cell.lunar.label)
                                .font(.system(size: 8.5, weight: .medium))
                                .foregroundStyle(
                                    cell.inMonth
                                        ? (cell.lunar.isFestival ? Color(nsColor: .systemOrange) : Color(nsColor: .systemBlue))
                                        : .secondary.opacity(0.35)
                                )
                                .lineLimit(1)
                        } else if !dots.isEmpty {
                            HStack(spacing: 2) {
                                ForEach(0..<min(3, dots.count), id: \.self) { i in
                                    Circle()
                                        .fill(Color(nsColor: dots[i]).opacity(cell.inMonth ? 0.9 : 0.35))
                                        .frame(width: 4, height: 4)
                                }
                            }
                        } else {
                            Text(cell.lunar.shortLunar)
                                .font(.system(size: 8.2))
                                .foregroundStyle(Color.secondary.opacity(cell.inMonth ? 0.75 : 0.30))
                                .lineLimit(1)
                        }
                    }
                    .frame(height: 10)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(selected && !cell.isToday ? Color(nsColor: .systemBlue).opacity(0.15) : .clear)
                )

                if let h = cell.holiday {
                    Circle()
                        .fill((h.isOffDay ? offColor : workColor).opacity(cell.inMonth ? 1 : 0.35))
                        .frame(width: 4.5, height: 4.5)
                        .padding(.top, 3)
                        .padding(.trailing, 3)
                }
            }
        }
        .buttonStyle(CalendarHoverButtonStyle(radius: 8))
    }

    // MARK: Selected Date Detail Card

    private var selectedDayDetailCard: some View {
        let lunar = ChineseCalendarHelper.lunarInfo(for: engine.selectedDate)
        let holiday = engine.holidays[engine.selectedIso]
        let wd = Calendar.current.component(.weekday, from: engine.selectedDate)
        let isWeekend = wd == 1 || wd == 7
        let pillText: String
        let pillColor: Color
        if let holiday {
            pillText = (holiday.isOffDay ? "休 · " : "班 · ") + holiday.name
            pillColor = holiday.isOffDay ? offColor : workColor
        } else {
            pillText = isWeekend ? "周末" : "工作日"
            pillColor = .secondary
        }
        return card {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(engine.selectedDateTitle)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text(pillText)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(pillColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(pillColor.opacity(0.14), in: Capsule())
                    }
                    Text(lunar.full)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Button {
                    ui.onOpenCalendar(engine.selectedDate)
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(CalendarHoverButtonStyle(radius: 7))
                .help("在系统日历中查看此日期")
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
        }
    }

    // MARK: Events & Reminders

    @ViewBuilder private var eventsCard: some View {
        if !engine.hasCalendarAccess && !engine.hasReminderAccess {
            if engine.eventAuth == .notDetermined || engine.reminderAuth == .notDetermined {
                card {
                    HStack {
                        Label("显示系统日程与提醒事项", systemImage: "calendar.badge.clock")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("允许…") { engine.requestAccess() }
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color(nsColor: .systemBlue))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .buttonStyle(CalendarHoverButtonStyle(radius: 6))
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                }
            }
        } else {
            let overdueCount = engine.selectedItems.filter(\.isOverdue).count
            let allDayCount = engine.selectedItems.filter { !$0.isOverdue && $0.isAllDay }.count
            let timedCount = engine.selectedItems.filter { !$0.isOverdue && !$0.isAllDay }.count
            card {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text("日程与提醒")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if overdueCount > 0 {
                            summaryPill("过期 \(overdueCount)", color: workColor)
                        }
                        if allDayCount > 0 {
                            summaryPill("全天 \(allDayCount)", color: Color(nsColor: .systemBlue))
                        }
                        if timedCount > 0 {
                            summaryPill("日程 \(timedCount)", color: .secondary)
                        }
                    }

                    if engine.selectedItems.isEmpty {
                        Text("当日无日程或提醒")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    } else {
                        ForEach(engine.selectedItems) { item in
                            agendaRow(item)
                        }
                    }
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
            }
        }
    }

    private func summaryPill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .medium))
            .foregroundStyle(color)
            .padding(.horizontal, 5.5)
            .padding(.vertical, 1.5)
            .background(color.opacity(0.12), in: Capsule())
    }

    private func agendaRow(_ item: CalendarAgendaItem) -> some View {
        HStack(spacing: 7) {
            if item.isReminder {
                Button { engine.toggleReminder(item) } label: {
                    Image(systemName: item.isCompleted ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 13))
                        .foregroundStyle(item.isCompleted ? offColor : Color(nsColor: item.color))
                }
                .buttonStyle(.plain)
            } else {
                Capsule()
                    .fill(Color(nsColor: item.color))
                    .frame(width: 3, height: 22)
            }

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(item.title)
                        .font(.system(size: 11.5, weight: .medium))
                        .strikethrough(item.isCompleted)
                        .foregroundStyle(item.isCompleted ? .secondary : .primary)
                        .lineLimit(1)
                    if item.isHappeningNow {
                        Text("进行中")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Color(nsColor: .systemBlue))
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .background(Color(nsColor: .systemBlue).opacity(0.14), in: Capsule())
                    }
                }
                HStack(spacing: 4) {
                    Text(item.timeText)
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(item.isOverdue ? workColor : .secondary)
                    if let loc = item.location, !loc.isEmpty {
                        Text("· \(loc)")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 4)

            if let link = item.meetingLink {
                Button {
                    NSWorkspace.shared.open(link.url)
                } label: {
                    Label("加入", systemImage: link.sfSymbol)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color(nsColor: .systemBlue), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("加入 \(link.provider)")
            }
        }
        .contextMenu {
            if let link = item.meetingLink {
                Button("加入 \(link.provider)") { NSWorkspace.shared.open(link.url) }
                Button("复制会议链接") {
                    let b = NSPasteboard.general
                    b.clearContents()
                    b.setString(link.url.absoluteString, forType: .string)
                }
            }
            Button("在系统日历中查看") { ui.onOpenCalendar(item.startDate) }
        }
    }

    // MARK: Holidays & Countdown

    @ViewBuilder private var holidaysCard: some View {
        let monthGroups = engine.groupedHolidaysForDisplayedMonth()
        let upcoming = monthGroups.isEmpty ? engine.upcomingOffHolidays(limit: 3) : []
        if !monthGroups.isEmpty || !upcoming.isEmpty {
            card {
                VStack(alignment: .leading, spacing: 5) {
                    Text(monthGroups.isEmpty ? "近期法定节假日" : "本月节假日与调休")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    if !monthGroups.isEmpty {
                        ForEach(monthGroups.prefix(4)) { g in
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(g.isOffDay ? offColor : workColor)
                                    .frame(width: 5.5, height: 5.5)
                                Text("\(g.name)（\(g.isOffDay ? "休" : "班")）")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(.primary)
                                Spacer()
                                Text(shortRange(g.start, g.end) + " · \(g.days)天")
                                    .font(.system(size: 10.5).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        ForEach(upcoming, id: \.group.id) { entry in
                            HStack(spacing: 6) {
                                Circle().fill(offColor).frame(width: 5.5, height: 5.5)
                                Text(entry.group.name)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(.primary)
                                Text(shortRange(entry.group.start, entry.group.end))
                                    .font(.system(size: 10.5).monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(entry.daysUntil == 0 ? "假期中" : "还有 \(entry.daysUntil) 天")
                                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(offColor)
                            }
                        }
                    }
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
            }
        }
    }

    private func shortRange(_ start: String, _ end: String) -> String {
        func md(_ iso: String) -> String {
            let p = iso.split(separator: "-")
            guard p.count == 3, let m = Int(p[1]), let d = Int(p[2]) else { return iso }
            return "\(m)/\(d)"
        }
        return start == end ? md(start) : "\(md(start))–\(md(end))"
    }
}
