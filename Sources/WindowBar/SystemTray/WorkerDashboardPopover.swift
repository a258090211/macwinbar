import AppKit
import SwiftUI

// MARK: - Circular Ring Gauge (Hero & Sedentary)

private struct WorkerRingGauge: View {
    let progress: Double
    let tint: Color
    var lineWidth: CGFloat = 5.5
    var size: CGFloat = 58

    @ObservedObject private var theme = ThemeManager.shared

    var body: some View {
        let clamped = max(0, min(1, progress))
        ZStack {
            Circle()
                .stroke(
                    theme.palette.border.opacity(theme.palette.isDark ? 0.55 : 0.72),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
            if clamped > 0 {
                Circle()
                    .trim(from: 0, to: clamped)
                    .stroke(
                        tint,
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
            }
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Mini Calendar Tear-Off Badge (Payday)

private struct PaydayCalendarBadge: View {
    let monthText: String
    let dayText: String
    let tint: Color

    @ObservedObject private var theme = ThemeManager.shared

    var body: some View {
        VStack(spacing: 0) {
            Text(monthText)
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(theme.palette.accentContrast)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 2)
                .background(tint)
            Text(dayText)
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(theme.palette.textPrimary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(theme.palette.elevated)
        }
        .frame(width: 34, height: 36)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(tint.opacity(0.45), lineWidth: 0.9)
        )
    }
}

// MARK: - Main Popover View

struct WorkerDashboardPopoverView: View {
    static let panelWidth: CGFloat = 340
    static let maxPanelHeight: CGFloat = 520

    @ObservedObject var store = WorkerDashboardStore.shared
    @ObservedObject private var theme = ThemeManager.shared
    @State private var showSettings = false

    let onMeasuredHeight: (CGFloat) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: PanelMetrics.sectionSpacing) {
            headerBar
            if showSettings {
                settingsSection
            } else {
                dashboardContent
            }
        }
        .padding(PanelMetrics.panelPadding)
        .frame(width: Self.panelWidth)
        .panelThemed()
        .onPanelHeightChange(onMeasuredHeight)
    }

    // MARK: - Header

    private var headerSymbolName: String {
        switch store.traySnapshot.mood {
        case .overdue: return "figure.stand"
        case .warning: return "bell.badge.fill"
        case .justReset: return "checkmark.circle.fill"
        case .celebrate: return "sun.max.fill"
        case .beforeWork: return "sunrise.fill"
        case .working: return "clock.fill"
        }
    }

    private var headerSymbolColor: Color {
        switch store.traySnapshot.mood {
        case .overdue: return PanelPalette.softRed
        case .warning: return PanelPalette.warmAmber
        case .justReset, .celebrate: return PanelPalette.sageGreen
        case .beforeWork: return theme.palette.textSecondary
        case .working: return store.traySnapshot.isAlmostOffWork ? PanelPalette.sageGreen : PanelPalette.ink
        }
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            Image(systemName: headerSymbolName)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(headerSymbolColor)
                .frame(width: 20, height: 20)
            Text(showSettings ? "看板设置" : "打工人看板")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(theme.palette.textPrimary)

            if !showSettings {
                if store.calc.isAdjustedWorkday {
                    badgePill("调休班", color: PanelPalette.warmAmber)
                } else if case .restDay(let name) = store.calc.offWork, let name {
                    badgePill(name, color: PanelPalette.sageGreen)
                } else if store.calc.payday == .today {
                    badgePill("发薪日", color: PanelPalette.warmAmber)
                }
            }

            Spacer()

            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    showSettings.toggle()
                }
            } label: {
                Image(systemName: showSettings ? "checkmark.circle.fill" : "gearshape")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(showSettings ? PanelPalette.ink : theme.palette.textSecondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(showSettings ? "返回看板" : "看板偏好设置")
        }
    }

    private func badgePill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                Capsule().fill(color.opacity(theme.palette.isDark ? 0.22 : 0.14))
            )
    }

    // MARK: - Main Dashboard Cards

    private var dashboardContent: some View {
        VStack(spacing: PanelMetrics.sectionSpacing) {
            offWorkHeroCard

            HStack(spacing: PanelMetrics.gridSpacing) {
                restDayCard
                paydayCard
            }

            sedentaryStripCard

            footerSummaryBar
        }
    }

    // MARK: - 1. Hero Card: Off-Work Ring Gauge + Workday Timeline

    private var offWorkHeroCard: some View {
        let title: String
        let value: String
        let sub: String
        let completion: Double
        let centerText: String
        let tint: Color

        switch store.calc.offWork {
        case .restDay(let name):
            title = name ?? "今日休息"
            value = "休息中"
            sub = "放松一下，远离工位"
            completion = 1.0
            centerText = "休"
            tint = PanelPalette.sageGreen
        case .beforeWork(let rem):
            title = "距离上班"
            value = WorkerDashboardCalculator.formatShortDuration(rem)
            sub = "\(WorkerDashboardCalculator.formatMinutesOfDay(store.config.workStartMinutes)) 开始今日工作"
            completion = 0
            centerText = "0%"
            tint = theme.palette.textSecondary
        case .working(let rem, let p):
            let clamped = max(0, min(1, p))
            let almost = rem <= 30 * 60
            title = almost ? "即将下班" : "下班倒计时"
            value = WorkerDashboardCalculator.formatCountdown(rem)
            sub = "预计 \(WorkerDashboardCalculator.formatMinutesOfDay(store.config.workEndMinutes)) 收工"
            completion = clamped
            centerText = "\(Int((clamped * 100).rounded()))%"
            tint = almost ? PanelPalette.sageGreen : PanelPalette.ink
        case .finished:
            title = "今日已收工"
            value = "已下班"
            sub = "辛苦了，享受下班时光"
            completion = 1.0
            centerText = "100%"
            tint = PanelPalette.sageGreen
        }

        return HStack(spacing: 12) {
            ZStack {
                WorkerRingGauge(progress: completion, tint: tint, lineWidth: 5.5, size: 58)
                Text(centerText)
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(tint)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(title)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(theme.palette.textSecondary)
                    Spacer()
                    Text(sub)
                        .font(.system(size: 10))
                        .foregroundStyle(theme.palette.textSecondary)
                        .lineLimit(1)
                }

                Text(value)
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(theme.palette.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                // Compact workday start-to-end node timeline
                HStack(spacing: 6) {
                    Text(WorkerDashboardCalculator.formatMinutesOfDay(store.config.workStartMinutes))
                        .font(.system(size: 9.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(theme.palette.textSecondary)
                    GeometryReader { geo in
                        let w = geo.size.width
                        let dotX = max(3, min(w - 3, w * completion))
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(theme.palette.border.opacity(theme.palette.isDark ? 0.55 : 0.7))
                                .frame(height: 2.5)
                            if completion > 0 {
                                Capsule()
                                    .fill(tint.opacity(0.85))
                                    .frame(width: max(3, w * completion), height: 2.5)
                            }
                            Circle()
                                .fill(tint)
                                .frame(width: 6.5, height: 6.5)
                                .offset(x: dotX - 3.25)
                        }
                        .frame(maxHeight: .infinity)
                    }
                    .frame(height: 8)
                    Text(WorkerDashboardCalculator.formatMinutesOfDay(store.config.workEndMinutes))
                        .font(.system(size: 9.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(theme.palette.textSecondary)
                }
            }
        }
        .padding(11)
        .panelCardSurface(
            tint: tint,
            isActive: !store.calc.offWork.isWorking,
            cornerRadius: PanelMetrics.cardCorner
        )
    }

    // MARK: - 2. Middle-Left Card: Rest Day / Holiday + 7-Day Week Strip

    private var restDayCard: some View {
        let title: String
        let value: String
        let tint: Color

        switch store.calc.restDay {
        case .inRest(let name):
            title = name ?? "休息日"
            value = "休假中"
            tint = PanelPalette.sageGreen
        case .upcoming(let rem, let name):
            title = name.map { "距离\($0)" } ?? "距离周末"
            value = WorkerDashboardCalculator.formatChineseCountdown(rem)
            tint = rem <= 24 * 3600 ? PanelPalette.sageGreen : PanelPalette.steelBlue
        }

        let weekDays = currentWeekDayStates()

        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 4) {
                Image(systemName: "sun.horizon.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tint)
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(theme.palette.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }

            Text(value)
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(theme.palette.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)

            // 7-day week matrix (Mon..Sun)
            HStack(spacing: 3) {
                ForEach(weekDays) { day in
                    let bg: Color = {
                        if day.isRest { return PanelPalette.sageGreen.opacity(day.isToday ? 0.85 : 0.22) }
                        if day.isMakeup { return PanelPalette.warmAmber.opacity(day.isToday ? 0.85 : 0.22) }
                        if day.isToday { return PanelPalette.ink }
                        return theme.palette.elevated
                    }()
                    let fg: Color = {
                        if day.isToday { return theme.palette.accentContrast }
                        if day.isRest { return PanelPalette.sageGreen }
                        if day.isMakeup { return PanelPalette.warmAmber }
                        return theme.palette.textSecondary
                    }()
                    Text(day.label)
                        .font(.system(size: 8.5, weight: day.isToday ? .bold : .medium))
                        .foregroundStyle(fg)
                        .frame(maxWidth: .infinity)
                        .frame(height: 17)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(bg)
                        )
                }
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .panelCardSurface(cornerRadius: PanelMetrics.tileCorner)
    }

    private struct WeekDayState: Identifiable {
        let id: Int
        let label: String
        let isToday: Bool
        let isRest: Bool
        let isMakeup: Bool
    }

    private func currentWeekDayStates() -> [WeekDayState] {
        var cal = Calendar(identifier: .gregorian)
        cal.firstWeekday = 2 // Monday
        let now = Date()
        let startOfToday = cal.startOfDay(for: now)
        let weekday = cal.component(.weekday, from: startOfToday)
        let offsetToMonday = (weekday == 1) ? -6 : (2 - weekday)
        guard let monday = cal.date(byAdding: .day, value: offsetToMonday, to: startOfToday) else { return [] }
        let labels = ["一", "二", "三", "四", "五", "六", "日"]
        let holidays = CalendarDataManager.shared.holidays
        return (0..<7).compactMap { idx in
            guard let date = cal.date(byAdding: .day, value: idx, to: monday) else { return nil }
            let isToday = cal.isDate(date, inSameDayAs: startOfToday)
            let isRest = WorkerDashboardCalculator.isRestDay(date: date, config: store.config, holidays: holidays, calendar: cal)
            let isMakeup = WorkerDashboardCalculator.isAdjustedWorkday(date: date, config: store.config, holidays: holidays, calendar: cal)
            return WeekDayState(id: idx, label: labels[idx], isToday: isToday, isRest: isRest, isMakeup: isMakeup)
        }
    }

    // MARK: - 3. Middle-Right Card: Payday Calendar Badge

    private var paydayCard: some View {
        let value: String
        let sub: String
        let tint: Color
        let highlight: Bool
        let badgeDate: Date

        switch store.calc.payday {
        case .today:
            value = "今日发薪"
            sub = "每月 \(store.config.paydayDay) 号"
            tint = PanelPalette.warmAmber
            highlight = true
            badgeDate = Date()
        case .upcoming(let rem, let targetDate):
            value = WorkerDashboardCalculator.formatChineseCountdown(rem)
            sub = store.config.paydayShiftWeekend ? "遇休提前顺延" : "每月 \(store.config.paydayDay) 号"
            let soon = rem <= 3 * 24 * 3600
            tint = soon ? PanelPalette.warmAmber : PanelPalette.ink
            highlight = soon
            badgeDate = targetDate
        }

        let cal = Calendar.current
        let monthText = "\(cal.component(.month, from: badgeDate))月"
        let dayText = "\(cal.component(.day, from: badgeDate))"

        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 4) {
                Image(systemName: "yensign.circle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tint)
                Text("距离发薪日")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(theme.palette.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }

            HStack(spacing: 8) {
                PaydayCalendarBadge(monthText: monthText, dayText: dayText, tint: tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(value)
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(highlight ? tint : theme.palette.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Text(sub)
                        .font(.system(size: 9.5))
                        .foregroundStyle(theme.palette.textSecondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .panelCardSurface(
            tint: highlight ? tint : .clear,
            isActive: highlight,
            cornerRadius: PanelMetrics.tileCorner
        )
    }

    // MARK: - 4. Bottom Interactive Strip: Sedentary Ring + Stand-Up Action

    private var sedentaryStripCard: some View {
        let s = store.sedentary
        let headline: String
        let sub: String
        let ringProgress: Double
        let tint: Color
        let highlight: Bool

        if s.justReset {
            headline = "已重置久坐计时"
            sub = "活力恢复，继续保持好节奏"
            ringProgress = 1
            tint = PanelPalette.sageGreen
            highlight = true
        } else if !s.isActive {
            headline = "久坐提醒已休眠"
            sub = "非工作时间自动暂停 · 每 \(store.config.sedentaryMinutes) 分钟提醒"
            ringProgress = 0
            tint = theme.palette.textSecondary
            highlight = false
        } else if s.isOverdue {
            headline = "已久坐 \(Int(s.elapsed / 60)) 分钟，请起身活动"
            sub = "点击右侧按钮重置本轮计时"
            ringProgress = 1
            tint = PanelPalette.softRed
            highlight = true
        } else if s.remaining < 60 {
            headline = "距下次起身还剩 \(max(0, Int(ceil(s.remaining)))) 秒"
            sub = "每 \(store.config.sedentaryMinutes) 分钟提醒 · 锁屏 5 分钟自动重置"
            ringProgress = max(0, min(1, 1.0 - s.progress))
            tint = PanelPalette.warmAmber
            highlight = true
        } else {
            headline = "距下次起身 \(max(1, Int(ceil(s.remaining / 60)))) 分钟"
            sub = s.isWarning ? "快到活动时间，准备起身走走" : "每 \(store.config.sedentaryMinutes) 分钟提醒 · 锁屏 5 分钟自动重置"
            ringProgress = max(0, min(1, 1.0 - s.progress))
            tint = s.isWarning ? PanelPalette.warmAmber : PanelPalette.sageGreen
            highlight = s.isWarning
        }

        return HStack(spacing: 10) {
            ZStack {
                WorkerRingGauge(progress: ringProgress, tint: tint, lineWidth: 3.0, size: 32)
                Image(systemName: s.justReset ? "checkmark" : "figure.stand")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tint)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(headline)
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(s.isOverdue ? PanelPalette.softRed : theme.palette.textPrimary)
                    .lineLimit(1)
                Text(sub)
                    .font(.system(size: 9.5))
                    .foregroundStyle(theme.palette.textSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if s.isActive || s.isOverdue {
                Button {
                    store.acknowledgeStandUp()
                } label: {
                    Text(s.isOverdue ? "已起身" : "重置")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(s.isOverdue ? .white : theme.palette.textPrimary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: PanelMetrics.pillCorner, style: .continuous)
                                .fill(s.isOverdue ? PanelPalette.softRed : theme.palette.elevated)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: PanelMetrics.pillCorner, style: .continuous)
                                .strokeBorder(s.isOverdue ? Color.clear : theme.palette.border, lineWidth: 0.9)
                        )
                }
                .buttonStyle(.plain)
                .help("确认已起身活动，重置久坐计时")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .panelCardSurface(
            tint: highlight ? tint : .clear,
            isActive: highlight,
            cornerRadius: PanelMetrics.tileCorner
        )
    }

    private var footerSummaryBar: some View {
        VStack(spacing: 8) {
            PanelSectionDivider()
            HStack(spacing: 6) {
                Text(store.config.workSchedule.shortTitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(theme.palette.textSecondary)
                if store.config.useHolidayCalendar {
                    Text("·")
                        .foregroundStyle(theme.palette.textSecondary.opacity(0.6))
                    Text("法定节假日联动")
                        .font(.system(size: 10.5))
                        .foregroundStyle(PanelPalette.sageGreen)
                }
                Spacer()
                Text("右键胶囊可切换显示模式")
                    .font(.system(size: 10))
                    .foregroundStyle(theme.palette.textSecondary.opacity(0.85))
            }
            .padding(.horizontal, 2)
        }
    }

    // MARK: - Inline Settings Section

    private var settingsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 8) {
                settingRow("上班时间") {
                    timeStepper(
                        minutes: Binding(
                            get: { store.config.workStartMinutes },
                            set: { store.config.workStartMinutes = min($0, store.config.workEndMinutes - 15) }
                        )
                    )
                }
                settingRow("下班时间") {
                    timeStepper(
                        minutes: Binding(
                            get: { store.config.workEndMinutes },
                            set: { store.config.workEndMinutes = max($0, store.config.workStartMinutes + 15) }
                        )
                    )
                }
                settingRow("工作制度") {
                    PanelSegmentedBar(
                        options: WorkSchedule.allCases.map { ($0, $0.shortTitle) },
                        selection: $store.config.workSchedule
                    )
                    .frame(width: 120)
                }
                settingRow("联动法定节假日与调休") {
                    Toggle("", isOn: $store.config.useHolidayCalendar)
                        .labelsHidden()
                        .toggleStyle(ThemedSwitchToggleStyle())
                }
            }
            .padding(10)
            .panelCardSurface(cornerRadius: PanelMetrics.tileCorner)

            VStack(alignment: .leading, spacing: 8) {
                settingRow("每月发薪日") {
                    HStack(spacing: 6) {
                        stepperButton("minus") {
                            store.config.paydayDay = max(1, store.config.paydayDay - 1)
                        }
                        Text("\(store.config.paydayDay) 号")
                            .font(.system(size: 12, weight: .medium))
                            .monospacedDigit()
                            .frame(width: 38)
                        stepperButton("plus") {
                            store.config.paydayDay = min(31, store.config.paydayDay + 1)
                        }
                    }
                }
                settingRow("遇休息日提前至工作日") {
                    Toggle("", isOn: $store.config.paydayShiftWeekend)
                        .labelsHidden()
                        .toggleStyle(ThemedSwitchToggleStyle())
                }
            }
            .padding(10)
            .panelCardSurface(cornerRadius: PanelMetrics.tileCorner)

            VStack(alignment: .leading, spacing: 8) {
                settingRow("久坐提醒间隔") {
                    Picker("", selection: $store.config.sedentaryMinutes) {
                        ForEach([15, 30, 45, 60, 90, 120], id: \.self) { m in
                            Text("\(m) 分钟").tag(m)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 96)
                }
                settingRow("到点播放轻提示音") {
                    Toggle("", isOn: $store.config.sedentaryPlaySound)
                        .labelsHidden()
                        .toggleStyle(ThemedSwitchToggleStyle())
                }
                settingRow("任务栏胶囊显示") {
                    Picker("", selection: $store.config.trayDisplayMode) {
                        ForEach(WorkerTrayDisplayMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 130)
                }
            }
            .padding(10)
            .panelCardSurface(cornerRadius: PanelMetrics.tileCorner)

            HStack {
                Button("恢复默认设置") {
                    store.resetToDefaults()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11))
                .foregroundStyle(PanelPalette.softRed)
                Spacer()
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) { showSettings = false }
                } label: {
                    Text("完成")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(theme.palette.accentContrast)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(theme.palette.accent)
                        )
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 2)
        }
    }

    private func settingRow<Content: View>(_ title: String, @ViewBuilder control: () -> Content) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(theme.palette.textPrimary)
            Spacer()
            control()
        }
    }

    private func stepperButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(theme.palette.textPrimary)
                .frame(width: 22, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(theme.palette.elevated)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(theme.palette.border, lineWidth: 0.9)
                )
        }
        .buttonStyle(.plain)
    }

    private func timeStepper(minutes: Binding<Int>) -> some View {
        HStack(spacing: 6) {
            stepperButton("minus") {
                minutes.wrappedValue = max(0, minutes.wrappedValue - 15)
            }
            Text(WorkerDashboardCalculator.formatMinutesOfDay(minutes.wrappedValue))
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .frame(width: 44)
            stepperButton("plus") {
                minutes.wrappedValue = min(1440, minutes.wrappedValue + 15)
            }
        }
    }
}

// MARK: - Tray Popover Controller

@MainActor
final class WorkerDashboardTrayController: NSObject {
    private let panel: GlassPopoverPanel
    private let hostingVC: NSHostingController<WorkerDashboardPopoverView>
    private var lastMeasuredHeight: CGFloat = 260

    var onWillOpen: (() -> Void)?
    var isShown: Bool { panel.isShown }

    override init() {
        hostingVC = NSHostingController(rootView: WorkerDashboardPopoverView(onMeasuredHeight: { _ in }))
        panel = GlassPopoverPanel(contentViewController: hostingVC)
        super.init()

        hostingVC.rootView = WorkerDashboardPopoverView(onMeasuredHeight: { [weak self] height in
            guard let self else { return }
            let clamped = max(180, min(WorkerDashboardPopoverView.maxPanelHeight, height))
            if abs(clamped - self.lastMeasuredHeight) > 2 {
                self.lastMeasuredHeight = clamped
                self.panel.updateSize(
                    NSSize(width: WorkerDashboardPopoverView.panelWidth, height: clamped),
                    animated: true
                )
            }
        })
    }

    func toggle(above taskbar: TaskbarPanel, anchor: NSView) {
        if panel.isShown {
            let same = panel.currentHost === taskbar
            closePopover()
            if same { return }
        }
        onWillOpen?()
        WorkerDashboardStore.shared.refresh(now: Date())
        panel.show(
            above: taskbar,
            anchor: anchor,
            size: NSSize(width: WorkerDashboardPopoverView.panelWidth, height: lastMeasuredHeight)
        )
    }

    func closePopover() {
        panel.closePanel()
    }

    func contextMenu(for taskbar: TaskbarPanel, anchor: NSView) -> NSMenu {
        let menu = NSMenu()
        let store = WorkerDashboardStore.shared

        if store.sedentary.isActive || store.sedentary.isOverdue {
            let standItem = NSMenuItem(title: "我起身了（重置久坐）", action: #selector(handleStandUp), keyEquivalent: "")
            standItem.target = self
            menu.addItem(standItem)
            menu.addItem(.separator())
        }

        let modeMenu = NSMenu()
        for mode in WorkerTrayDisplayMode.allCases {
            let item = NSMenuItem(title: mode.title, action: #selector(handleSelectMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = (store.config.trayDisplayMode == mode) ? .on : .off
            modeMenu.addItem(item)
        }
        let modeParent = NSMenuItem(title: "胶囊显示内容", action: nil, keyEquivalent: "")
        modeParent.submenu = modeMenu
        menu.addItem(modeParent)

        let holidayItem = NSMenuItem(
            title: "联动法定节假日与调休",
            action: #selector(handleToggleHoliday),
            keyEquivalent: ""
        )
        holidayItem.target = self
        holidayItem.state = store.config.useHolidayCalendar ? .on : .off
        menu.addItem(holidayItem)

        return menu
    }

    @objc private func handleStandUp() {
        WorkerDashboardStore.shared.acknowledgeStandUp()
    }

    @objc private func handleSelectMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = WorkerTrayDisplayMode(rawValue: raw) else { return }
        WorkerDashboardStore.shared.config.trayDisplayMode = mode
    }

    @objc private func handleToggleHoliday() {
        WorkerDashboardStore.shared.config.useHolidayCalendar.toggle()
    }
}
