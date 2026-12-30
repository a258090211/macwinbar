import AppKit
import Combine
import Foundation

// MARK: - Work Schedule & Display Mode

enum WorkSchedule: String, CaseIterable, Identifiable {
    case fiveDay = "fiveDay"
    case sixDay = "sixDay"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fiveDay: return "双休（周一至周五）"
        case .sixDay: return "单休（周一至周六）"
        }
    }

    var shortTitle: String {
        switch self {
        case .fiveDay: return "双休"
        case .sixDay: return "单休"
        }
    }

    /// Calendar weekday numbers (1 = Sunday ... 7 = Saturday) considered rest days.
    var restWeekdays: Set<Int> {
        switch self {
        case .fiveDay: return [1, 7]
        case .sixDay: return [1]
        }
    }
}

enum WorkerTrayDisplayMode: String, CaseIterable, Identifiable {
    case offWorkAndSedentary = "offWorkAndSedentary"
    case offWorkOnly = "offWorkOnly"
    case offWorkAndRest = "offWorkAndRest"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .offWorkAndSedentary: return "下班 + 久坐"
        case .offWorkOnly: return "仅下班倒计时"
        case .offWorkAndRest: return "下班 + 假期/发薪"
        }
    }
}

// MARK: - Persistent Configuration

struct WorkerDashboardConfig: Equatable {
    var workStartMinutes: Int = 9 * 60
    var workEndMinutes: Int = 18 * 60
    var workSchedule: WorkSchedule = .fiveDay
    var useHolidayCalendar: Bool = true
    var paydayDay: Int = 15
    var paydayShiftWeekend: Bool = true
    var sedentaryMinutes: Int = 45
    var sedentaryPlaySound: Bool = true
    var trayDisplayMode: WorkerTrayDisplayMode = .offWorkAndSedentary

    private enum Keys {
        static let workStartMinutes = "workerDashboardWorkStartMinutes"
        static let workEndMinutes = "workerDashboardWorkEndMinutes"
        static let workSchedule = "workerDashboardWorkSchedule"
        static let useHolidayCalendar = "workerDashboardUseHolidayCalendar"
        static let paydayDay = "workerDashboardPaydayDay"
        static let paydayShiftWeekend = "workerDashboardPaydayShiftWeekend"
        static let sedentaryMinutes = "workerDashboardSedentaryMinutes"
        static let sedentaryPlaySound = "workerDashboardSedentaryPlaySound"
        static let trayDisplayMode = "workerDashboardTrayDisplayMode"
    }

    static func load(from store: UserDefaults = .standard) -> WorkerDashboardConfig {
        var cfg = WorkerDashboardConfig()
        if store.object(forKey: Keys.workStartMinutes) != nil {
            cfg.workStartMinutes = clamp(store.integer(forKey: Keys.workStartMinutes), 0...1435)
        }
        if store.object(forKey: Keys.workEndMinutes) != nil {
            cfg.workEndMinutes = clamp(store.integer(forKey: Keys.workEndMinutes), 5...1440)
        }
        if let raw = store.string(forKey: Keys.workSchedule), let parsed = WorkSchedule(rawValue: raw) {
            cfg.workSchedule = parsed
        }
        if store.object(forKey: Keys.useHolidayCalendar) != nil {
            cfg.useHolidayCalendar = store.bool(forKey: Keys.useHolidayCalendar)
        }
        if store.object(forKey: Keys.paydayDay) != nil {
            cfg.paydayDay = clamp(store.integer(forKey: Keys.paydayDay), 1...31)
        }
        if store.object(forKey: Keys.paydayShiftWeekend) != nil {
            cfg.paydayShiftWeekend = store.bool(forKey: Keys.paydayShiftWeekend)
        }
        if store.object(forKey: Keys.sedentaryMinutes) != nil {
            cfg.sedentaryMinutes = clamp(store.integer(forKey: Keys.sedentaryMinutes), 10...240)
        }
        if store.object(forKey: Keys.sedentaryPlaySound) != nil {
            cfg.sedentaryPlaySound = store.bool(forKey: Keys.sedentaryPlaySound)
        }
        if let raw = store.string(forKey: Keys.trayDisplayMode), let parsed = WorkerTrayDisplayMode(rawValue: raw) {
            cfg.trayDisplayMode = parsed
        }
        return cfg
    }

    func save(to store: UserDefaults = .standard) {
        store.set(Self.clamp(workStartMinutes, 0...1435), forKey: Keys.workStartMinutes)
        store.set(Self.clamp(workEndMinutes, 5...1440), forKey: Keys.workEndMinutes)
        store.set(workSchedule.rawValue, forKey: Keys.workSchedule)
        store.set(useHolidayCalendar, forKey: Keys.useHolidayCalendar)
        store.set(Self.clamp(paydayDay, 1...31), forKey: Keys.paydayDay)
        store.set(paydayShiftWeekend, forKey: Keys.paydayShiftWeekend)
        store.set(Self.clamp(sedentaryMinutes, 10...240), forKey: Keys.sedentaryMinutes)
        store.set(sedentaryPlaySound, forKey: Keys.sedentaryPlaySound)
        store.set(trayDisplayMode.rawValue, forKey: Keys.trayDisplayMode)
    }

    static func reset(in store: UserDefaults = .standard) {
        [
            Keys.workStartMinutes, Keys.workEndMinutes, Keys.workSchedule,
            Keys.useHolidayCalendar, Keys.paydayDay, Keys.paydayShiftWeekend,
            Keys.sedentaryMinutes, Keys.sedentaryPlaySound, Keys.trayDisplayMode,
            "workerDashboardSitStartDate", "workerDashboardLastAlertDate",
        ].forEach(store.removeObject(forKey:))
    }

    private static func clamp(_ value: Int, _ range: ClosedRange<Int>) -> Int {
        min(max(value, range.lowerBound), range.upperBound)
    }
}

// MARK: - Pure Date / Countdown Calculator

enum WorkerDashboardCalculator {

    enum OffWorkStatus: Equatable {
        case restDay(holidayName: String?)
        case beforeWork(remaining: TimeInterval)
        case working(remaining: TimeInterval, progress: Double)
        case finished

        var isWorking: Bool {
            if case .working = self { return true }
            return false
        }
    }

    enum RestDayStatus: Equatable {
        case inRest(holidayName: String?)
        case upcoming(remaining: TimeInterval, holidayName: String?)
    }

    enum PaydayStatus: Equatable {
        case today
        case upcoming(remaining: TimeInterval, targetDate: Date)
    }

    struct Snapshot: Equatable {
        var offWork: OffWorkStatus
        var restDay: RestDayStatus
        var payday: PaydayStatus
        var isAdjustedWorkday: Bool
    }

    static func snapshot(
        now: Date = Date(),
        config: WorkerDashboardConfig,
        holidays: [String: HolidayInfo] = [:],
        calendar: Calendar = .current
    ) -> Snapshot {
        let adjusted = isAdjustedWorkday(date: now, config: config, holidays: holidays, calendar: calendar)
        return Snapshot(
            offWork: offWorkStatus(now: now, config: config, holidays: holidays, calendar: calendar),
            restDay: restDayStatus(now: now, config: config, holidays: holidays, calendar: calendar),
            payday: paydayStatus(now: now, config: config, holidays: holidays, calendar: calendar),
            isAdjustedWorkday: adjusted
        )
    }

    // MARK: - Holiday-Aware Rest Day Helpers

    static func isoDateString(_ date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
    }

    static func holidayInfo(
        for date: Date,
        config: WorkerDashboardConfig,
        holidays: [String: HolidayInfo],
        calendar: Calendar = .current
    ) -> HolidayInfo? {
        guard config.useHolidayCalendar, !holidays.isEmpty else { return nil }
        return holidays[isoDateString(date, calendar: calendar)]
    }

    /// Returns true if `date` is a non-working day (statutory holiday or scheduled weekend,
    /// respecting statutory makeup workdays when `useHolidayCalendar` is enabled).
    static func isRestDay(
        date: Date,
        config: WorkerDashboardConfig,
        holidays: [String: HolidayInfo],
        calendar: Calendar = .current
    ) -> Bool {
        if let info = holidayInfo(for: date, config: config, holidays: holidays, calendar: calendar) {
            return info.isOffDay
        }
        let weekday = calendar.component(.weekday, from: date)
        return config.workSchedule.restWeekdays.contains(weekday)
    }

    /// True when today is normally a weekend day but marked as a statutory makeup workday.
    static func isAdjustedWorkday(
        date: Date,
        config: WorkerDashboardConfig,
        holidays: [String: HolidayInfo],
        calendar: Calendar = .current
    ) -> Bool {
        guard let info = holidayInfo(for: date, config: config, holidays: holidays, calendar: calendar) else {
            return false
        }
        return !info.isOffDay
    }

    // MARK: - Off-Work

    static func offWorkStatus(
        now: Date,
        config: WorkerDashboardConfig,
        holidays: [String: HolidayInfo] = [:],
        calendar: Calendar = .current
    ) -> OffWorkStatus {
        if isRestDay(date: now, config: config, holidays: holidays, calendar: calendar) {
            let info = holidayInfo(for: now, config: config, holidays: holidays, calendar: calendar)
            let name = (info?.isOffDay == true && !(info?.name.isEmpty ?? true)) ? info?.name : nil
            return .restDay(holidayName: name)
        }

        let startOfDay = calendar.startOfDay(for: now)
        let startMinutes = max(0, min(config.workStartMinutes, 1435))
        let endMinutes = max(startMinutes + 1, min(config.workEndMinutes, 1440))

        guard let workStart = calendar.date(byAdding: .minute, value: startMinutes, to: startOfDay),
              let workEnd = calendar.date(byAdding: .minute, value: endMinutes, to: startOfDay) else {
            return .finished
        }

        if now < workStart {
            return .beforeWork(remaining: max(0, workStart.timeIntervalSince(now)))
        } else if now < workEnd {
            let remaining = max(0, workEnd.timeIntervalSince(now))
            let total = max(1, workEnd.timeIntervalSince(workStart))
            let elapsed = now.timeIntervalSince(workStart)
            let progress = min(max(elapsed / total, 0), 1)
            return .working(remaining: remaining, progress: progress)
        } else {
            return .finished
        }
    }

    // MARK: - Next Rest Day / Holiday

    /// Counts down to the end of the last workday before the next rest day
    /// (statutory holiday or weekend, respecting makeup workdays when enabled).
    static func restDayStatus(
        now: Date,
        config: WorkerDashboardConfig,
        holidays: [String: HolidayInfo] = [:],
        calendar: Calendar = .current
    ) -> RestDayStatus {
        if isRestDay(date: now, config: config, holidays: holidays, calendar: calendar) {
            let info = holidayInfo(for: now, config: config, holidays: holidays, calendar: calendar)
            let name = (info?.isOffDay == true && !(info?.name.isEmpty ?? true)) ? info?.name : nil
            return .inRest(holidayName: name)
        }

        let startOfToday = calendar.startOfDay(for: now)
        var offsetToRest: Int?
        var restHolidayName: String?

        // Search up to 21 days ahead (covers long makeup workday streaks)
        for offset in 1...21 {
            guard let candidate = calendar.date(byAdding: .day, value: offset, to: startOfToday) else { continue }
            if isRestDay(date: candidate, config: config, holidays: holidays, calendar: calendar) {
                offsetToRest = offset
                if let info = holidayInfo(for: candidate, config: config, holidays: holidays, calendar: calendar),
                   info.isOffDay, !info.name.isEmpty {
                    restHolidayName = info.name
                }
                break
            }
        }

        guard let daysToRest = offsetToRest else {
            return .inRest(holidayName: nil)
        }

        let endMinutes = max(1, min(config.workEndMinutes, 1440))
        guard let lastWorkdayStart = calendar.date(byAdding: .day, value: daysToRest - 1, to: startOfToday),
              let restStart = calendar.date(byAdding: .minute, value: endMinutes, to: lastWorkdayStart) else {
            return .inRest(holidayName: restHolidayName)
        }

        let remaining = restStart.timeIntervalSince(now)
        return remaining <= 0
            ? .inRest(holidayName: restHolidayName)
            : .upcoming(remaining: remaining, holidayName: restHolidayName)
    }

    // MARK: - Payday

    static func paydayStatus(
        now: Date,
        config: WorkerDashboardConfig,
        holidays: [String: HolidayInfo] = [:],
        calendar: Calendar = .current
    ) -> PaydayStatus {
        let today = calendar.startOfDay(for: now)
        let comps = calendar.dateComponents([.year, .month], from: today)
        guard let baseYear = comps.year, let baseMonth = comps.month else {
            return .today
        }

        for monthOffset in 0...2 {
            let totalMonths = (baseYear * 12 + (baseMonth - 1)) + monthOffset
            let targetYear = totalMonths / 12
            let targetMonth = (totalMonths % 12) + 1
            if let candidate = effectivePayday(
                year: targetYear,
                month: targetMonth,
                config: config,
                holidays: holidays,
                calendar: calendar
            ), candidate >= today {
                if candidate == today {
                    return .today
                }
                let remaining = max(0, candidate.timeIntervalSince(now))
                return remaining <= 0 ? .today : .upcoming(remaining: remaining, targetDate: candidate)
            }
        }
        return .today
    }

    static func effectivePayday(
        year: Int,
        month: Int,
        config: WorkerDashboardConfig,
        holidays: [String: HolidayInfo] = [:],
        calendar: Calendar = .current
    ) -> Date? {
        var firstComps = DateComponents()
        firstComps.year = year
        firstComps.month = month
        firstComps.day = 1
        guard let firstOfMonth = calendar.date(from: firstComps),
              let dayRange = calendar.range(of: .day, in: .month, for: firstOfMonth) else {
            return nil
        }

        let clampedDay = min(max(config.paydayDay, 1), dayRange.upperBound - 1)
        var targetComps = DateComponents()
        targetComps.year = year
        targetComps.month = month
        targetComps.day = clampedDay
        guard let rawDate = calendar.date(from: targetComps) else { return nil }

        var date = calendar.startOfDay(for: rawDate)
        guard config.paydayShiftWeekend else { return date }

        if config.useHolidayCalendar && !holidays.isEmpty {
            // Shift back to the nearest preceding workday (respecting statutory holidays)
            for _ in 0..<10 {
                if !isRestDay(date: date, config: config, holidays: holidays, calendar: calendar) {
                    return date
                }
                guard let prev = calendar.date(byAdding: .day, value: -1, to: date) else { break }
                date = prev
            }
            return date
        } else {
            let weekday = calendar.component(.weekday, from: date)
            if weekday == 7 { // Saturday -> Friday
                return calendar.date(byAdding: .day, value: -1, to: date)
            } else if weekday == 1 { // Sunday -> Friday
                return calendar.date(byAdding: .day, value: -2, to: date)
            }
            return date
        }
    }

    // MARK: - Formatting

    static func formatCountdown(_ interval: TimeInterval) -> String {
        let totalSeconds = max(0, Int(ceil(interval)))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        return String(format: "%02d:%02d:%02d", hours, minutes, seconds)
    }

    static func formatCompactOffWork(_ interval: TimeInterval) -> String {
        let totalSeconds = max(0, Int(ceil(interval)))
        if totalSeconds < 3600 {
            let mins = totalSeconds / 60
            let secs = totalSeconds % 60
            return String(format: "%02d:%02d", mins, secs)
        }
        let hours = totalSeconds / 3600
        let mins = (totalSeconds % 3600) / 60
        return String(format: "%02d:%02d", hours, mins)
    }

    static func formatShortDuration(_ interval: TimeInterval) -> String {
        let totalMinutes = max(0, Int(ceil(interval / 60)))
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours > 0 {
            return String(format: "%dh%02dm", hours, minutes)
        }
        return "\(minutes)m"
    }

    static func formatMinutesOfDay(_ minutes: Int) -> String {
        let clamped = max(0, min(minutes, 1440))
        return String(format: "%02d:%02d", clamped / 60, clamped % 60)
    }

    /// Progressive countdown string that increases precision as target approaches:
    /// - >= 72h (3d+): "14D", "3D"
    /// - 24h ..< 72h:  "2D14H", "1D05H"
    /// - 1h ..< 24h:   "13H25", "4H08"
    /// - < 1h:         "42:15", "00:59"
    static func formatProgressiveCountdown(_ interval: TimeInterval) -> String {
        let totalSeconds = max(0, Int(interval))
        if totalSeconds < 3600 {
            let mins = totalSeconds / 60
            let secs = totalSeconds % 60
            return String(format: "%02d:%02d", mins, secs)
        }
        let totalMinutes = totalSeconds / 60
        let totalHours = totalMinutes / 60
        if totalHours < 24 {
            let mins = totalMinutes % 60
            return String(format: "%dH%02d", totalHours, mins)
        }
        let days = totalHours / 24
        if days < 3 {
            let hours = totalHours % 24
            return String(format: "%dD%02dH", days, hours)
        }
        return "\(days)D"
    }

    static func formatChineseCountdown(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(ceil(seconds)))
        if total >= 48 * 3600 {
            let days = Int(ceil(Double(total) / 86400.0))
            return "\(days)天"
        }
        if total >= 24 * 3600 {
            let days = total / 86400
            let remHours = (total % 86400) / 3600
            return remHours > 0 ? "\(days)天\(remHours)时" : "\(days)天"
        }
        if total >= 3600 {
            let hours = total / 3600
            let mins = (total % 3600) / 60
            return mins > 0 ? "\(hours)时\(mins)分" : "\(hours)时"
        }
        let mins = total / 60
        let secs = total % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    static func formatPaydayDate(_ date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.month, .day], from: date)
        return "\(comps.month ?? 1)月\(comps.day ?? 1)日"
    }
}

// MARK: - Sedentary Tracker (Wall-clock + Sleep/Screen-Off Auto Reset)

final class SedentaryTracker {

    struct Snapshot: Equatable {
        var isActive: Bool
        var elapsed: TimeInterval
        var remaining: TimeInterval
        var threshold: TimeInterval
        var progress: Double
        var isWarning: Bool
        var isOverdue: Bool
        var justReset: Bool
    }

    private enum Persistence {
        static let sitStartDate = "workerDashboardSitStartDate"
        static let lastAlertDate = "workerDashboardLastAlertDate"
    }

    private let autoResetAwaySeconds: TimeInterval = 5 * 60
    private let store: UserDefaults
    private let calendar: Calendar

    private var sitStartDate: Date
    private var lastAlertDate: Date?
    private var sleepStartDate: Date?
    private var justResetUntil: Date?

    var onAlertTriggered: (() -> Void)?

    init(store: UserDefaults = .standard, calendar: Calendar = .current, observeWorkspace: Bool = true) {
        self.store = store
        self.calendar = calendar
        if let saved = store.object(forKey: Persistence.sitStartDate) as? Date {
            sitStartDate = saved
        } else {
            sitStartDate = Date()
            store.set(sitStartDate, forKey: Persistence.sitStartDate)
        }
        lastAlertDate = store.object(forKey: Persistence.lastAlertDate) as? Date
        reconcileDayRollover(now: Date())
        if observeWorkspace {
            observeWorkspaceEvents()
        }
    }

    deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    func reset(now: Date = Date(), showConfirmation: Bool = true) {
        sitStartDate = now
        lastAlertDate = nil
        justResetUntil = showConfirmation ? now.addingTimeInterval(2.5) : nil
        persist()
    }

    func snapshot(
        now: Date = Date(),
        isWorkingHours: Bool,
        thresholdMinutes: Int,
        playSound: Bool
    ) -> Snapshot {
        let threshold = TimeInterval(max(10, thresholdMinutes) * 60)

        guard isWorkingHours else {
            if lastAlertDate != nil || abs(now.timeIntervalSince(sitStartDate)) > 60 {
                sitStartDate = now
                lastAlertDate = nil
                justResetUntil = nil
                persist()
            }
            return Snapshot(
                isActive: false,
                elapsed: 0,
                remaining: threshold,
                threshold: threshold,
                progress: 0,
                isWarning: false,
                isOverdue: false,
                justReset: false
            )
        }

        reconcileDayRollover(now: now)

        let elapsed = max(0, now.timeIntervalSince(sitStartDate))
        let remaining = max(0, threshold - elapsed)
        let progress = threshold > 0 ? min(max(elapsed / threshold, 0), 1) : 1
        let isOverdue = elapsed >= threshold
        let isWarning = !isOverdue && progress >= 0.75
        let justReset = justResetUntil.map { now < $0 } ?? false

        if isOverdue {
            maybeTriggerOverdueAlert(now: now, playSound: playSound)
        }

        return Snapshot(
            isActive: true,
            elapsed: elapsed,
            remaining: remaining,
            threshold: threshold,
            progress: progress,
            isWarning: isWarning,
            isOverdue: isOverdue,
            justReset: justReset
        )
    }

    // Exposed for deterministic testing
    func recordSleep(at date: Date = Date()) {
        if sleepStartDate == nil {
            sleepStartDate = date
        }
    }

    func recordWake(at date: Date = Date()) {
        defer { sleepStartDate = nil }
        guard let sleptAt = sleepStartDate else { return }
        if date.timeIntervalSince(sleptAt) >= autoResetAwaySeconds {
            reset(now: date, showConfirmation: false)
        }
    }

    private func observeWorkspaceEvents() {
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(self, selector: #selector(handleSleep), name: NSWorkspace.willSleepNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleSleep), name: NSWorkspace.screensDidSleepNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleWake), name: NSWorkspace.didWakeNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleWake), name: NSWorkspace.screensDidWakeNotification, object: nil)
    }

    @objc private func handleSleep() { recordSleep(at: Date()) }
    @objc private func handleWake() { recordWake(at: Date()) }

    private func reconcileDayRollover(now: Date) {
        if !calendar.isDate(sitStartDate, inSameDayAs: now) || sitStartDate > now {
            sitStartDate = now
            lastAlertDate = nil
            persist()
        }
    }

    private func maybeTriggerOverdueAlert(now: Date, playSound: Bool) {
        guard sleepStartDate == nil else { return }
        if let last = lastAlertDate, last >= sitStartDate { return }
        lastAlertDate = now
        persist()
        if playSound {
            NSSound(named: NSSound.Name("Glass"))?.play()
        }
        onAlertTriggered?()
    }

    private func persist() {
        store.set(sitStartDate, forKey: Persistence.sitStartDate)
        if let lastAlertDate {
            store.set(lastAlertDate, forKey: Persistence.lastAlertDate)
        } else {
            store.removeObject(forKey: Persistence.lastAlertDate)
        }
    }
}

// MARK: - Taskbar Tray Snapshot

enum WorkerStatusMood: Equatable {
    case working
    case warning
    case overdue
    case justReset
    case celebrate
    case beforeWork
}

struct TrayWorkerSnapshot: Equatable {
    var primaryText: String
    var secondaryText: String?
    var progress: Double
    var mood: WorkerStatusMood
    var isAlertFlashOn: Bool
    var isAlmostOffWork: Bool
    var isPaydayToday: Bool
    var isSedentaryWarning: Bool
    var isSedentaryOverdue: Bool
    var tooltip: String

    static func make(
        calc: WorkerDashboardCalculator.Snapshot,
        sedentary: SedentaryTracker.Snapshot,
        config: WorkerDashboardConfig,
        flashOn: Bool
    ) -> TrayWorkerSnapshot {
        let mood: WorkerStatusMood
        if sedentary.justReset {
            mood = .justReset
        } else if sedentary.isOverdue {
            mood = .overdue
        } else if sedentary.isWarning {
            mood = .warning
        } else {
            switch calc.offWork {
            case .working: mood = .working
            case .beforeWork: mood = .beforeWork
            case .finished, .restDay: mood = .celebrate
            }
        }

        let isAlmostOffWork: Bool
        if case .working(let rem, _) = calc.offWork, rem <= 30 * 60 {
            isAlmostOffWork = true
        } else {
            isAlmostOffWork = false
        }

        let offWorkPrimary: String
        let offWorkProgress: Double
        let offWorkTooltip: String
        switch calc.offWork {
        case .restDay(let name):
            offWorkPrimary = "休息"
            offWorkProgress = 0
            offWorkTooltip = name.map { "今日休息（\($0)）" } ?? "今日休息"
        case .beforeWork(let rem):
            offWorkPrimary = "上班 " + WorkerDashboardCalculator.formatShortDuration(rem)
            offWorkProgress = 1
            offWorkTooltip = "距上班还有 \(WorkerDashboardCalculator.formatShortDuration(rem))"
        case .working(let rem, let p):
            offWorkPrimary = WorkerDashboardCalculator.formatCompactOffWork(rem)
            offWorkProgress = max(0, min(1, 1.0 - p))
            offWorkTooltip = "距下班还有 \(WorkerDashboardCalculator.formatCountdown(rem))"
        case .finished:
            offWorkPrimary = "已下班"
            offWorkProgress = 0
            offWorkTooltip = "今日已下班"
        }

        let restTooltip: String
        let restShort: String
        switch calc.restDay {
        case .inRest(let name):
            restShort = name ?? "休假中"
            restTooltip = name.map { "正在享受\($0)" } ?? "周末休息中"
        case .upcoming(let rem, let name):
            let prog = WorkerDashboardCalculator.formatChineseCountdown(rem)
            let label = name ?? "休"
            restShort = "\(label) \(prog)"
            restTooltip = "距\(name ?? "休息日") \(prog)"
        }

        let paydayTooltip: String
        let paydayShort: String
        let isPaydayToday: Bool
        switch calc.payday {
        case .today:
            isPaydayToday = true
            paydayShort = "发薪日"
            paydayTooltip = "今天是发薪日"
        case .upcoming(let rem, let target):
            isPaydayToday = false
            let prog = WorkerDashboardCalculator.formatChineseCountdown(rem)
            paydayShort = "薪 \(prog)"
            paydayTooltip = "距发薪(\(WorkerDashboardCalculator.formatPaydayDate(target))) \(prog)"
        }

        let sedentaryShort: String
        let sedentaryTooltip: String
        if sedentary.justReset {
            sedentaryShort = "已重置"
            sedentaryTooltip = "已起身活动，久坐计时已重置"
        } else if !sedentary.isActive {
            sedentaryShort = "休眠"
            sedentaryTooltip = "久坐提醒：非工作时间已休眠"
        } else if sedentary.isOverdue {
            sedentaryShort = "起身活动"
            sedentaryTooltip = "已久坐 \(Int(sedentary.elapsed / 60)) 分钟，快起来活动一下！"
        } else if sedentary.remaining < 60 {
            let secs = max(0, Int(ceil(sedentary.remaining)))
            sedentaryShort = "坐 \(secs)s"
            sedentaryTooltip = "距久坐提醒还有 \(secs) 秒"
        } else {
            let mins = max(1, Int(ceil(sedentary.remaining / 60)))
            sedentaryShort = "坐 \(mins)m"
            sedentaryTooltip = "距久坐提醒还有 \(mins) 分钟"
        }

        let primaryText: String
        let secondaryText: String?
        let progress: Double

        if sedentary.isOverdue {
            primaryText = "请起身"
            secondaryText = "已坐 \(Int(sedentary.elapsed / 60))m"
            progress = 1.0
        } else if sedentary.justReset {
            primaryText = "已起身"
            secondaryText = offWorkPrimary
            progress = offWorkProgress
        } else {
            primaryText = offWorkPrimary
            progress = offWorkProgress
            switch config.trayDisplayMode {
            case .offWorkAndSedentary:
                secondaryText = sedentary.isActive ? sedentaryShort : (isPaydayToday ? paydayShort : restShort)
            case .offWorkOnly:
                secondaryText = nil
            case .offWorkAndRest:
                secondaryText = isPaydayToday ? paydayShort : restShort
            }
        }

        let makeupTag = calc.isAdjustedWorkday ? "（调休班）" : ""
        let tooltip = """
        打工人看板\(makeupTag)
        \(offWorkTooltip) · \(restTooltip)
        \(paydayTooltip) · \(sedentaryTooltip)
        左键展开看板 · 右键快速操作
        """

        return TrayWorkerSnapshot(
            primaryText: primaryText,
            secondaryText: secondaryText,
            progress: progress,
            mood: mood,
            isAlertFlashOn: sedentary.isOverdue && flashOn,
            isAlmostOffWork: isAlmostOffWork,
            isPaydayToday: isPaydayToday,
            isSedentaryWarning: sedentary.isWarning,
            isSedentaryOverdue: sedentary.isOverdue,
            tooltip: tooltip
        )
    }
}

// MARK: - Live Store

@MainActor
final class WorkerDashboardStore: ObservableObject {
    static let shared = WorkerDashboardStore()

    @Published var config: WorkerDashboardConfig {
        didSet {
            guard config != oldValue else { return }
            config.save()
            refresh(now: Date())
        }
    }
    @Published private(set) var calc: WorkerDashboardCalculator.Snapshot
    @Published private(set) var sedentary: SedentaryTracker.Snapshot
    @Published private(set) var traySnapshot: TrayWorkerSnapshot

    private let tracker = SedentaryTracker()
    private var timer: Timer?
    private var isEnabled = false
    private var flashPhase = false
    private var cancellables = Set<AnyCancellable>()

    private init() {
        let initialConfig = WorkerDashboardConfig.load()
        self.config = initialConfig
        let holidays = CalendarDataManager.shared.holidays
        let now = Date()
        let initialCalc = WorkerDashboardCalculator.snapshot(now: now, config: initialConfig, holidays: holidays)
        let initialSed = tracker.snapshot(
            now: now,
            isWorkingHours: initialCalc.offWork.isWorking,
            thresholdMinutes: initialConfig.sedentaryMinutes,
            playSound: false
        )
        self.calc = initialCalc
        self.sedentary = initialSed
        self.traySnapshot = TrayWorkerSnapshot.make(
            calc: initialCalc,
            sedentary: initialSed,
            config: initialConfig,
            flashOn: false
        )

        CalendarDataManager.shared.$holidays
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.refresh(now: Date())
            }
            .store(in: &cancellables)
    }

    func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        if enabled {
            refresh(now: Date())
            scheduleTimer()
        } else {
            timer?.invalidate()
            timer = nil
        }
    }

    func acknowledgeStandUp() {
        tracker.reset(now: Date(), showConfirmation: true)
        flashPhase = false
        refresh(now: Date())
        scheduleTimer()
    }

    func resetToDefaults() {
        WorkerDashboardConfig.reset()
        tracker.reset(now: Date(), showConfirmation: false)
        config = WorkerDashboardConfig()
    }

    func refresh(now: Date = Date()) {
        let holidays = CalendarDataManager.shared.holidays
        let newCalc = WorkerDashboardCalculator.snapshot(now: now, config: config, holidays: holidays)
        let newSed = tracker.snapshot(
            now: now,
            isWorkingHours: newCalc.offWork.isWorking,
            thresholdMinutes: config.sedentaryMinutes,
            playSound: isEnabled && config.sedentaryPlaySound
        )
        let wasOverdue = sedentary.isOverdue
        let newTray = TrayWorkerSnapshot.make(
            calc: newCalc,
            sedentary: newSed,
            config: config,
            flashOn: flashPhase
        )
        if calc != newCalc { calc = newCalc }
        if sedentary != newSed { sedentary = newSed }
        if traySnapshot != newTray { traySnapshot = newTray }
        if isEnabled && wasOverdue != newSed.isOverdue {
            scheduleTimer()
        }
    }

    private func scheduleTimer() {
        timer?.invalidate()
        guard isEnabled else { return }
        // Faster tick (0.55s) only while overdue for smooth red-orange flash; 1.0s normally.
        let interval: TimeInterval = sedentary.isOverdue ? 0.55 : 1.0
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.sedentary.isOverdue {
                    self.flashPhase.toggle()
                } else {
                    self.flashPhase = false
                }
                self.refresh(now: Date())
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
}
