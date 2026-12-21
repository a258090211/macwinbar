import AppKit
import EventKit
import Foundation

// MARK: - Holiday & Lunar Models (referencing a258090211/mackit CalendarEngine)

struct HolidayInfo: Codable, Equatable, Sendable {
    let name: String
    let isOffDay: Bool
}

struct HolidayGroup: Identifiable, Equatable, Sendable {
    var id: String { "\(start)-\(end)-\(name)-\(isOffDay)" }
    let name: String
    let isOffDay: Bool
    let start: String
    let end: String
    let days: Int
}

struct LunarDateInfo: Equatable, Sendable {
    let label: String       // Festival or 24 solar term, empty if neither
    let shortLunar: String  // Month name on 初一, otherwise day name
    let full: String        // e.g. "农历丙午年 十一月十二 · 冬至"
    let isFestival: Bool
    let isSolarTerm: Bool
}

struct MeetingLink: Equatable, Sendable {
    let url: URL
    let provider: String
    let sfSymbol: String
}

struct CalendarAgendaItem: Identifiable, Equatable {
    let id: String
    let eventIdentifier: String
    let title: String
    let startDate: Date
    let endDate: Date
    let isAllDay: Bool
    let calendarTitle: String
    let color: NSColor
    let location: String?
    let meetingLink: MeetingLink?
    let isReminder: Bool
    let isCompleted: Bool
    let isOverdue: Bool

    var isHappeningNow: Bool {
        guard !isAllDay && !isReminder else { return false }
        let now = Date()
        return startDate <= now && endDate > now
    }

    var timeText: String {
        if isReminder {
            return isOverdue ? "已过期" : (isAllDay ? "提醒" : Self.timeFormatter.string(from: startDate))
        }
        if isAllDay { return "全天" }
        return Self.timeFormatter.string(from: startDate)
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()
}

struct ParsedEventDraft: Equatable {
    let title: String
    let startDate: Date
    let endDate: Date
    let isAllDay: Bool
    let calendarTitle: String?
    let matchedTags: [String]
}

// MARK: - Chinese Lunar Calendar & 24 Solar Terms

@MainActor
enum ChineseCalendarHelper {
    private static let gregorianCal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.firstWeekday = 2
        c.locale = Locale(identifier: "zh_CN")
        return c
    }()
    private static let chineseCal = Calendar(identifier: .chinese)

    private static let heavenlyStems = ["甲", "乙", "丙", "丁", "戊", "己", "庚", "辛", "壬", "癸"]
    private static let earthlyBranches = ["子", "丑", "寅", "卯", "辰", "巳", "午", "未", "申", "酉", "戌", "亥"]
    private static let lunarMonths = ["", "正月", "二月", "三月", "四月", "五月", "六月", "七月", "八月", "九月", "十月", "冬月", "腊月"]
    private static let lunarDays = [
        "", "初一", "初二", "初三", "初四", "初五", "初六", "初七", "初八", "初九", "初十",
        "十一", "十二", "十三", "十四", "十五", "十六", "十七", "十八", "十九", "二十",
        "廿一", "廿二", "廿三", "廿四", "廿五", "廿六", "廿七", "廿八", "廿九", "三十"
    ]
    private static let lunarFestivals: [String: String] = [
        "1-1": "春节", "1-15": "元宵", "5-5": "端午", "7-7": "七夕",
        "7-15": "中元", "8-15": "中秋", "9-9": "重阳", "12-8": "腊八", "12-23": "小年"
    ]
    private static let solarTerms = [
        "小寒", "大寒", "立春", "雨水", "惊蛰", "春分",
        "清明", "谷雨", "立夏", "小满", "芒种", "夏至",
        "小暑", "大暑", "立秋", "处暑", "白露", "秋分",
        "寒露", "霜降", "立冬", "小雪", "大雪", "冬至"
    ]
    private static let solarTermInfo: [Double] = [
        0, 21208, 42467, 63836, 85337, 107014, 128867, 150921, 173149, 195551, 218072, 240693,
        263343, 285989, 308563, 331033, 353350, 375494, 397447, 419210, 440795, 462224, 483532, 504758
    ]

    private static var cache: [String: LunarDateInfo] = [:]

    static func isoString(from date: Date) -> String {
        let c = gregorianCal.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 2000, c.month ?? 1, c.day ?? 1)
    }

    static func date(fromIso iso: String) -> Date? {
        let parts = iso.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var comps = DateComponents()
        comps.year = parts[0]
        comps.month = parts[1]
        comps.day = parts[2]
        return gregorianCal.date(from: comps)
    }

    static func diffDays(from a: String, to b: String) -> Int {
        guard let da = date(fromIso: a), let db = date(fromIso: b) else { return 0 }
        return gregorianCal.dateComponents([.day], from: da, to: db).day ?? 0
    }

    static func solarTerm(year: Int, month: Int, day: Int) -> String {
        var baseComps = DateComponents()
        baseComps.timeZone = TimeZone(secondsFromGMT: 0)
        baseComps.year = 1900
        baseComps.month = 1
        baseComps.day = 6
        baseComps.hour = 2
        baseComps.minute = 5
        guard let baseDate = gregorianCal.date(from: baseComps) else { return "" }
        let baseSec = baseDate.timeIntervalSince1970
        let yearSec = 31556925.9747 * Double(year - 1900)

        var cstCal = Calendar(identifier: .gregorian)
        cstCal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!

        for offset in 0..<2 {
            let idx = (month - 1) * 2 + offset
            guard idx >= 0 && idx < solarTermInfo.count else { continue }
            let ts = baseSec + yearSec + solarTermInfo[idx] * 60.0
            let c = cstCal.dateComponents([.month, .day], from: Date(timeIntervalSince1970: ts))
            if c.month == month && c.day == day {
                return solarTerms[idx]
            }
        }
        return ""
    }

    static func lunarInfo(for date: Date) -> LunarDateInfo {
        let key = isoString(from: date)
        if let cached = cache[key] { return cached }

        let g = gregorianCal.dateComponents([.year, .month, .day], from: date)
        let l = chineseCal.dateComponents([.year, .month, .day], from: date)
        let lYear = max(1, l.year ?? 1)
        let lMonth = l.month ?? 1
        let lDay = l.day ?? 1
        let isLeap = l.isLeapMonth ?? false

        let stem = heavenlyStems[(lYear - 1) % 10]
        let branch = earthlyBranches[(lYear - 1) % 12]
        let monthName = (isLeap ? "闰" : "") + (lMonth >= 1 && lMonth < lunarMonths.count ? lunarMonths[lMonth] : "\(lMonth)月")
        let dayName = lDay >= 1 && lDay < lunarDays.count ? lunarDays[lDay] : "\(lDay)"

        var fest = isLeap ? "" : (lunarFestivals["\(lMonth)-\(lDay)"] ?? "")
        if fest.isEmpty && !isLeap && lMonth == 12 && (lDay == 29 || lDay == 30) {
            if let nextDate = gregorianCal.date(byAdding: .day, value: 1, to: date) {
                let nextL = chineseCal.dateComponents([.month, .day], from: nextDate)
                if nextL.month == 1 && nextL.day == 1 { fest = "除夕" }
            }
        }

        let term = solarTerm(year: g.year ?? 2000, month: g.month ?? 1, day: g.day ?? 1)
        let label = !fest.isEmpty ? fest : term
        let shortLunar = lDay == 1 ? monthName : dayName
        let extras = [fest, term].filter { !$0.isEmpty }.joined(separator: " · ")
        let full = "农历\(stem)\(branch)年 \(monthName)\(dayName)\(extras.isEmpty ? "" : " · " + extras)"

        let info = LunarDateInfo(label: label, shortLunar: shortLunar, full: full,
                                 isFestival: !fest.isEmpty, isSolarTerm: !term.isEmpty)
        cache[key] = info
        return info
    }
}

// MARK: - Meeting Link Detector

enum MeetingLinkDetector {
    private static let providers: [(pattern: String, name: String, symbol: String)] = [
        (#"https?://([a-z0-9-]+\.)?zoom\.us/(j|my|w)/[^\s<>"'\)]+"#, "Zoom", "video.fill"),
        (#"https?://meet\.google\.com/[a-z]{3}-[a-z]{4}-[a-z]{3}[^\s<>"'\)]*"#, "Google Meet", "video.fill"),
        (#"https?://teams\.(microsoft|live)\.com/l/meetup-join/[^\s<>"'\)]+"#, "Teams", "video.fill"),
        (#"https?://([a-z0-9-]+\.)?webex\.com/[^\s<>"'\)]+"#, "Webex", "video.fill"),
        (#"https?://meeting\.tencent\.com/(dm|p|s)/[^\s<>"'\)]+"#, "腾讯会议", "video.fill"),
        (#"https?://voovmeeting\.com/[^\s<>"'\)]+"#, "VooV 会议", "video.fill"),
        (#"https?://(vc|meetings)\.feishu\.cn/[^\s<>"'\)]+"#, "飞书会议", "video.fill"),
        (#"https?://meeting\.dingtalk\.com/[^\s<>"'\)]+"#, "钉钉会议", "video.fill"),
        (#"https?://facetime\.apple\.com/join[^\s<>"'\)]+"#, "FaceTime", "video.fill")
    ]

    static func detect(url: URL?, location: String?, notes: String?) -> MeetingLink? {
        let combined = [url?.absoluteString, location, notes].compactMap { $0 }.joined(separator: "\n")
        guard !combined.isEmpty else { return nil }
        for p in providers {
            if let range = combined.range(of: p.pattern, options: [.regularExpression, .caseInsensitive]) {
                let raw = String(combined[range]).trimmingCharacters(in: CharacterSet(charactersIn: ".,;)]}>\"'"))
                if let u = URL(string: raw) {
                    return MeetingLink(url: u, provider: p.name, sfSymbol: p.symbol)
                }
            }
        }
        if let u = url, ["http", "https"].contains(u.scheme?.lowercased() ?? "") {
            return MeetingLink(url: u, provider: "会议链接", sfSymbol: "link")
        }
        return nil
    }
}

// MARK: - Bilingual Natural Language Event Parser

enum NaturalLanguageEventParser {
    static func parse(_ rawInput: String, referenceDate: Date, availableCalendars: [String]) -> ParsedEventDraft? {
        var text = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        let cal = Calendar.current
        var targetDate = referenceDate
        var tags: [String] = []
        var calendarMatch: String?
        var isAllDay = false
        var startHour: Int?
        var startMinute = 0
        var endHour: Int?
        var endMinute = 0
        var durationMinutes = 60

        func removeMatch(_ range: Range<String.Index>) {
            text.removeSubrange(range)
        }

        // 1. /calendar fuzzy match
        if let range = text.range(of: #"(?:^|\s)/([^\s]+)"#, options: .regularExpression) {
            let token = String(text[range]).trimmingCharacters(in: .whitespaces).dropFirst()
            if let found = availableCalendars.first(where: { $0.localizedCaseInsensitiveContains(token) }) {
                calendarMatch = found
                tags.append(found)
                removeMatch(range)
            }
        }

        // 2. All-day keywords
        if let range = text.range(of: #"(全天|整天|all\s*day|full\s*day)"#, options: [.regularExpression, .caseInsensitive]) {
            isAllDay = true
            tags.append("全天")
            removeMatch(range)
        }

        // 3. Relative dates
        let relativeDays: [(pattern: String, offset: Int, tag: String)] = [
            (#"大后天"#, 3, "大后天"),
            (#"后天"#, 2, "后天"),
            (#"(明天|tomorrow)"#, 1, "明天"),
            (#"(今天|today)"#, 0, "今天")
        ]
        var dateMatched = false
        for item in relativeDays {
            if let r = text.range(of: item.pattern, options: [.regularExpression, .caseInsensitive]) {
                targetDate = cal.date(byAdding: .day, value: item.offset, to: Date()) ?? targetDate
                tags.append(item.tag)
                removeMatch(r)
                dateMatched = true
                break
            }
        }

        // 4. Chinese weekday (e.g. 下周三 / 周五)
        if !dateMatched, let r = text.range(of: #"(下)?(周|星期)([一二三四五六日天])"#, options: .regularExpression) {
            let match = String(text[r])
            let isNextWeek = match.hasPrefix("下")
            let map: [Character: Int] = ["日": 1, "天": 1, "一": 2, "二": 3, "三": 4, "四": 5, "五": 6, "六": 7]
            if let last = match.last, let desired = map[last] {
                let now = Date()
                let todayWD = cal.component(.weekday, from: now)
                var delta = (desired - todayWD + 7) % 7
                if isNextWeek { delta += 7 }
                else if delta == 0 { delta = 7 }
                targetDate = cal.date(byAdding: .day, value: delta, to: now) ?? targetDate
                tags.append(match)
                removeMatch(r)
                dateMatched = true
            }
        }

        // 5. Explicit M月D日 / M/D / M-D
        if !dateMatched, let regex = try? NSRegularExpression(pattern: #"(\d{1,2})(?:月|[/-])(\d{1,2})[日号]?"#) {
            let ns = text as NSString
            if let m = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
               let month = Int(ns.substring(with: m.range(at: 1))),
               let day = Int(ns.substring(with: m.range(at: 2))),
               (1...12).contains(month), (1...31).contains(day),
               let swiftRange = Range(m.range, in: text) {
                var comps = cal.dateComponents([.year], from: referenceDate)
                comps.month = month
                comps.day = day
                if let built = cal.date(from: comps) {
                    targetDate = built
                    tags.append("\(month)月\(day)日")
                    removeMatch(swiftRange)
                }
            }
        }

        // 6. Period hint (AM/PM)
        var pmHint = false
        if let r = text.range(of: #"(晚上|傍晚|下午|午后|今晚)"#, options: .regularExpression) {
            pmHint = true
            removeMatch(r)
        } else if let r = text.range(of: #"(上午|早上|清晨|今早)"#, options: .regularExpression) {
            removeMatch(r)
        }

        // 7. Time range (14:00-15:30 or 10点到12点)
        if !isAllDay,
           let regex = try? NSRegularExpression(pattern: #"(\d{1,2})(?:[:：](\d{2})|点(半)?)?\s*(?:-|~|到|至|to)\s*(\d{1,2})(?:[:：](\d{2})|点(半)?)?"#, options: .caseInsensitive) {
            let ns = text as NSString
            if let m = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
               let h1 = Int(ns.substring(with: m.range(at: 1))),
               let h2 = Int(ns.substring(with: m.range(at: 4))),
               (0...23).contains(h1), (0...23).contains(h2),
               let swiftRange = Range(m.range, in: text) {
                let m1 = m.range(at: 2).location != NSNotFound ? (Int(ns.substring(with: m.range(at: 2))) ?? 0) : (m.range(at: 3).location != NSNotFound ? 30 : 0)
                let m2 = m.range(at: 5).location != NSNotFound ? (Int(ns.substring(with: m.range(at: 5))) ?? 0) : (m.range(at: 6).location != NSNotFound ? 30 : 0)
                startHour = (pmHint && h1 < 12) ? h1 + 12 : h1
                startMinute = m1
                endHour = (pmHint && h2 < 12) ? h2 + 12 : h2
                endMinute = m2
                tags.append(String(format: "%02d:%02d-%02d:%02d", startHour!, startMinute, endHour!, endMinute))
                removeMatch(swiftRange)
            }
        }

        // 8. Single time (e.g. 14:30 / 3点半 / 3:30pm)
        if !isAllDay && startHour == nil,
           let regex = try? NSRegularExpression(pattern: #"(?:at\s+)?(\d{1,2})(?:[:：](\d{2})|点(半|(\d{1,2})分?)?)(\s*[ap]m)?"#, options: .caseInsensitive) {
            let ns = text as NSString
            if let m = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
               let h = Int(ns.substring(with: m.range(at: 1))), (0...23).contains(h),
               let swiftRange = Range(m.range, in: text) {
                let matchedStr = ns.substring(with: m.range)
                // Require an explicit time delimiter (:, 点, am/pm) so plain numbers in titles aren't eaten.
                if matchedStr.contains(":") || matchedStr.contains("：") || matchedStr.contains("点")
                    || matchedStr.lowercased().contains("am") || matchedStr.lowercased().contains("pm") {
                    var mins = 0
                    if m.range(at: 2).location != NSNotFound { mins = Int(ns.substring(with: m.range(at: 2))) ?? 0 }
                    else if m.range(at: 3).location != NSNotFound {
                        let sub = ns.substring(with: m.range(at: 3))
                        mins = sub == "半" ? 30 : (Int(sub.filter(\.isNumber)) ?? 0)
                    }
                    let ampm = m.range(at: 5).location != NSNotFound ? ns.substring(with: m.range(at: 5)).lowercased() : ""
                    var adjustedH = h
                    if ampm.contains("pm") && adjustedH < 12 { adjustedH += 12 }
                    else if ampm.contains("am") && adjustedH == 12 { adjustedH = 0 }
                    else if pmHint && adjustedH < 12 { adjustedH += 12 }
                    startHour = adjustedH
                    startMinute = min(59, max(0, mins))
                    tags.append(String(format: "%02d:%02d", adjustedH, startMinute))
                    removeMatch(swiftRange)
                }
            }
        }

        // 9. Duration (30分钟 / 2小时 / 1.5h)
        if !isAllDay && endHour == nil,
           let regex = try? NSRegularExpression(pattern: #"(\d+(?:\.\d+)?)\s*(小时|个小时|分钟|分|hours?|hrs?|h|mins?|minutes?)"#, options: .caseInsensitive) {
            let ns = text as NSString
            if let m = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
               let val = Double(ns.substring(with: m.range(at: 1))),
               let swiftRange = Range(m.range, in: text) {
                let unit = ns.substring(with: m.range(at: 2)).lowercased()
                let isHour = unit.contains("时") || unit.hasPrefix("h")
                durationMinutes = max(5, Int((isHour ? val * 60 : val).rounded()))
                tags.append(isHour ? "\(Int(val))小时" : "\(Int(val))分钟")
                removeMatch(swiftRange)
            }
        }

        let cleaned = text
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let title = cleaned.isEmpty ? rawInput.trimmingCharacters(in: .whitespacesAndNewlines) : cleaned

        let startDate: Date
        let endDate: Date
        if isAllDay {
            startDate = cal.startOfDay(for: targetDate)
            endDate = cal.date(byAdding: .day, value: 1, to: startDate) ?? startDate
        } else {
            let defaultHour = min(23, (cal.component(.hour, from: Date()) + 1))
            var sc = cal.dateComponents([.year, .month, .day], from: targetDate)
            sc.hour = startHour ?? (defaultHour >= 24 ? 9 : defaultHour)
            sc.minute = startHour != nil ? startMinute : 0
            startDate = cal.date(from: sc) ?? targetDate
            if let eh = endHour {
                var ec = cal.dateComponents([.year, .month, .day], from: targetDate)
                ec.hour = eh
                ec.minute = endMinute
                var e = cal.date(from: ec) ?? startDate.addingTimeInterval(3600)
                if e <= startDate { e = cal.date(byAdding: .day, value: 1, to: e) ?? e }
                endDate = e
            } else {
                endDate = startDate.addingTimeInterval(Double(durationMinutes) * 60)
            }
        }

        return ParsedEventDraft(title: title, startDate: startDate, endDate: endDate,
                                isAllDay: isAllDay, calendarTitle: calendarMatch, matchedTags: tags)
    }
}

// MARK: - Calendar Engine (Holidays + Lunar + EventKit Events & Reminders)

@MainActor
final class CalendarEngine: ObservableObject {
    @Published var displayedMonth: Date
    @Published var selectedDate: Date
    @Published var holidays: [String: HolidayInfo] = [:]
    @Published var monthEventDots: [String: [NSColor]] = [:]
    @Published var selectedItems: [CalendarAgendaItem] = []
    @Published var eventAuth: EKAuthorizationStatus = EKEventStore.authorizationStatus(for: .event)
    @Published var reminderAuth: EKAuthorizationStatus = EKEventStore.authorizationStatus(for: .reminder)
    @Published var isRefreshing = false

    var onDataChanged: (() -> Void)?
    var onHolidaysChanged: (() -> Void)?

    private let store = EKEventStore()
    nonisolated(unsafe) private var storeObserver: NSObjectProtocol?
    private let gregorian: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.firstWeekday = 2
        c.locale = Locale(identifier: "zh_CN")
        return c
    }()
    nonisolated private static let cacheDir: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("WindowBar", isDirectory: true)
    }()
    nonisolated private static let legacyMacKitCacheDir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/swiftbar-switch", isDirectory: true)

    private static let titleFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy年 M月"
        return f
    }()
    private static let detailFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy年M月d日 EEEE"
        return f
    }()

    init() {
        let now = Date()
        displayedMonth = now
        selectedDate = now
        storeObserver = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged, object: store, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadEventKit() }
        }
        loadHolidaysAround(date: now, forceNetwork: false)
        reloadEventKit()
    }

    deinit {
        if let storeObserver { NotificationCenter.default.removeObserver(storeObserver) }
    }

    var monthTitle: String { Self.titleFormatter.string(from: displayedMonth) }
    var selectedDateTitle: String { Self.detailFormatter.string(from: selectedDate) }
    var selectedIso: String { ChineseCalendarHelper.isoString(from: selectedDate) }
    var todayIso: String { ChineseCalendarHelper.isoString(from: Date()) }

    var todayHolidayBadge: String? {
        guard let info = holidays[todayIso] else { return nil }
        return info.isOffDay ? "休" : "班"
    }

    var todayIsOffDay: Bool {
        holidays[todayIso]?.isOffDay == true
    }

    var isShowingToday: Bool {
        gregorian.isDate(displayedMonth, equalTo: Date(), toGranularity: .month)
            && gregorian.isDateInToday(selectedDate)
    }

    var hasCalendarAccess: Bool { eventAuth == .fullAccess }
    var hasReminderAccess: Bool { reminderAuth == .fullAccess }

    var writableCalendarTitles: [String] {
        guard hasCalendarAccess else { return [] }
        return store.calendars(for: .event).filter(\.allowsContentModifications).map(\.title)
    }

    // MARK: - Navigation

    func resetToToday() {
        let now = Date()
        displayedMonth = now
        selectedDate = now
        loadHolidaysAround(date: now, forceNetwork: false)
        reloadEventKit()
    }

    func shiftMonth(_ delta: Int) {
        guard let next = gregorian.date(byAdding: .month, value: delta, to: displayedMonth) else { return }
        displayedMonth = next
        loadHolidaysAround(date: next, forceNetwork: false)
        reloadMonthEventDots()
        onDataChanged?()
    }

    func jumpTo(year: Int, month: Int) {
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = 1
        guard let next = gregorian.date(from: comps) else { return }
        displayedMonth = next
        loadHolidaysAround(date: next, forceNetwork: false)
        reloadMonthEventDots()
        onDataChanged?()
    }

    func moveSelection(days: Int) {
        guard let next = gregorian.date(byAdding: .day, value: days, to: selectedDate) else { return }
        select(next)
    }

    func select(_ date: Date) {
        selectedDate = date
        if !gregorian.isDate(date, equalTo: displayedMonth, toGranularity: .month) {
            displayedMonth = date
            loadHolidaysAround(date: date, forceNetwork: false)
            reloadMonthEventDots()
        }
        reloadSelectedDayItems()
        onDataChanged?()
    }

    func refreshAll() {
        isRefreshing = true
        loadHolidaysAround(date: displayedMonth, forceNetwork: true)
        reloadEventKit()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            MainActor.assumeIsolated { self?.isRefreshing = false }
        }
    }

    // MARK: - Month Grid Data

    struct DayCell: Identifiable, Equatable {
        let id: String // yyyy-MM-dd
        let date: Date
        let day: Int
        let inMonth: Bool
        let isToday: Bool
        let isWeekend: Bool
        let lunar: LunarDateInfo
        let holiday: HolidayInfo?
    }

    func monthGridWeeks() -> [(weekNumber: Int, days: [DayCell])] {
        guard let interval = gregorian.dateInterval(of: .month, for: displayedMonth) else { return [] }
        let first = interval.start
        let wd = gregorian.component(.weekday, from: first)
        let leading = (wd + 5) % 7 // Monday-first
        guard let start = gregorian.date(byAdding: .day, value: -leading, to: first) else { return [] }

        var weeks: [(Int, [DayCell])] = []
        for row in 0..<6 {
            var cells: [DayCell] = []
            var weekNum = 0
            for col in 0..<7 {
                guard let date = gregorian.date(byAdding: .day, value: row * 7 + col, to: start) else { continue }
                if col == 0 { weekNum = gregorian.component(.weekOfYear, from: date) }
                let iso = ChineseCalendarHelper.isoString(from: date)
                let day = gregorian.component(.day, from: date)
                let inMonth = gregorian.isDate(date, equalTo: displayedMonth, toGranularity: .month)
                let isToday = gregorian.isDateInToday(date)
                let w = gregorian.component(.weekday, from: date)
                cells.append(DayCell(
                    id: iso, date: date, day: day, inMonth: inMonth, isToday: isToday,
                    isWeekend: w == 1 || w == 7,
                    lunar: ChineseCalendarHelper.lunarInfo(for: date),
                    holiday: holidays[iso]
                ))
            }
            weeks.append((weekNum, cells))
        }
        return weeks
    }

    func monthHolidayCounts() -> (off: Int, work: Int) {
        let c = gregorian.dateComponents([.year, .month], from: displayedMonth)
        let prefix = String(format: "%04d-%02d-", c.year ?? 2000, c.month ?? 1)
        var off = 0, work = 0
        for (iso, info) in holidays where iso.hasPrefix(prefix) {
            if info.isOffDay { off += 1 } else { work += 1 }
        }
        return (off, work)
    }

    func groupedHolidaysForDisplayedMonth() -> [HolidayGroup] {
        let c = gregorian.dateComponents([.year, .month], from: displayedMonth)
        let prefix = String(format: "%04d-%02d-", c.year ?? 2000, c.month ?? 1)
        let sorted = holidays.filter { $0.key.hasPrefix(prefix) }.sorted { $0.key < $1.key }
        return group(sorted)
    }

    func upcomingOffHolidays(limit: Int = 3) -> [(group: HolidayGroup, daysUntil: Int)] {
        let today = todayIso
        let futureOff = holidays
            .filter { $0.value.isOffDay && $0.key >= today }
            .sorted { $0.key < $1.key }
        let groups = group(futureOff)
        return groups.prefix(limit).map { g in
            let diff = ChineseCalendarHelper.diffDays(from: today, to: g.start)
            return (g, max(0, diff))
        }
    }

    private func group(_ sorted: [(key: String, value: HolidayInfo)]) -> [HolidayGroup] {
        var result: [HolidayGroup] = []
        for (iso, info) in sorted {
            if let last = result.last,
               last.name == info.name,
               last.isOffDay == info.isOffDay,
               ChineseCalendarHelper.diffDays(from: last.end, to: iso) == 1 {
                result[result.count - 1] = HolidayGroup(
                    name: last.name, isOffDay: last.isOffDay,
                    start: last.start, end: iso, days: last.days + 1
                )
            } else {
                result.append(HolidayGroup(name: info.name, isOffDay: info.isOffDay, start: iso, end: iso, days: 1))
            }
        }
        return result
    }

    // MARK: - Holiday Fetch & Disk Cache (NateScarlet/holiday-cn)

    private struct HolidayCNResponse: Decodable {
        struct Day: Decodable {
            let name: String
            let date: String
            let isOffDay: Bool
        }
        let days: [Day]
    }

    private func loadHolidaysAround(date: Date, forceNetwork: Bool) {
        let year = gregorian.component(.year, from: date)
        for y in [year - 1, year, year + 1] {
            loadHolidayYear(y, forceNetwork: forceNetwork)
        }
    }

    private func loadHolidayYear(_ year: Int, forceNetwork: Bool) {
        if !forceNetwork, let cached = readCachedHolidays(year: year) {
            mergeHolidays(cached)
            return
        }
        guard let url = URL(string: "https://cdn.jsdelivr.net/gh/NateScarlet/holiday-cn@master/\(year).json") else { return }
        var req = URLRequest(url: url, timeoutInterval: 6)
        req.setValue("WindowBar/0.9", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { [weak self] data, response, _ in
            guard let data, (response as? HTTPURLResponse)?.statusCode == 200,
                  let decoded = try? JSONDecoder().decode(HolidayCNResponse.self, from: data) else { return }
            var map: [String: HolidayInfo] = [:]
            for d in decoded.days {
                map[d.date] = HolidayInfo(name: d.name, isOffDay: d.isOffDay)
            }
            Self.writeCachedHolidays(data, year: year)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.mergeHolidays(map) }
            }
        }.resume()
    }

    private func mergeHolidays(_ incoming: [String: HolidayInfo]) {
        var changed = false
        for (k, v) in incoming where holidays[k] != v {
            holidays[k] = v
            changed = true
        }
        if changed {
            onDataChanged?()
            onHolidaysChanged?()
        }
    }

    private func readCachedHolidays(year: Int) -> [String: HolidayInfo]? {
        let candidates = [
            Self.cacheDir.appendingPathComponent("holidays_\(year).json"),
            Self.legacyMacKitCacheDir.appendingPathComponent("holidays_\(year).json")
        ]
        for file in candidates {
            guard let data = try? Data(contentsOf: file),
                  let decoded = try? JSONDecoder().decode(HolidayCNResponse.self, from: data) else { continue }
            var map: [String: HolidayInfo] = [:]
            for d in decoded.days { map[d.date] = HolidayInfo(name: d.name, isOffDay: d.isOffDay) }
            if !map.isEmpty { return map }
        }
        return nil
    }

    nonisolated private static func writeCachedHolidays(_ data: Data, year: Int) {
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let dst = cacheDir.appendingPathComponent("holidays_\(year).json")
        try? data.write(to: dst, options: .atomic)
    }

    // MARK: - EventKit Events & Reminders

    func requestAccess() {
        Task {
            if EKEventStore.authorizationStatus(for: .event) == .notDetermined {
                _ = try? await store.requestFullAccessToEvents()
            }
            if EKEventStore.authorizationStatus(for: .reminder) == .notDetermined {
                _ = try? await store.requestFullAccessToReminders()
            }
            await MainActor.run {
                self.reloadEventKit()
                self.onDataChanged?()
            }
        }
    }

    func reloadEventKit() {
        eventAuth = EKEventStore.authorizationStatus(for: .event)
        reminderAuth = EKEventStore.authorizationStatus(for: .reminder)
        reloadMonthEventDots()
        reloadSelectedDayItems()
    }

    private func reloadMonthEventDots() {
        guard hasCalendarAccess,
              let interval = gregorian.dateInterval(of: .month, for: displayedMonth),
              let start = gregorian.date(byAdding: .day, value: -7, to: interval.start),
              let end = gregorian.date(byAdding: .day, value: 45, to: interval.start) else {
            monthEventDots = [:]
            return
        }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        let events = store.events(matching: predicate)
        var dots: [String: [NSColor]] = [:]
        for ev in events {
            guard let s = ev.startDate, let e = ev.endDate else { continue }
            let color = ev.calendar.color ?? .controlAccentColor
            var cursor = gregorian.startOfDay(for: s)
            let lastDay = gregorian.startOfDay(for: e.addingTimeInterval(-1))
            var guardSteps = 0
            while cursor <= lastDay && guardSteps < 45 {
                let key = ChineseCalendarHelper.isoString(from: cursor)
                var list = dots[key] ?? []
                if list.count < 3 && !list.contains(where: { $0.isEqual(color) }) {
                    list.append(color)
                    dots[key] = list
                }
                guard let next = gregorian.date(byAdding: .day, value: 1, to: cursor) else { break }
                cursor = next
                guardSteps += 1
            }
        }
        monthEventDots = dots
    }

    private func reloadSelectedDayItems() {
        let targetIso = selectedIso
        let dayStart = gregorian.startOfDay(for: selectedDate)
        guard let dayEnd = gregorian.date(byAdding: .day, value: 1, to: dayStart) else { return }

        var eventItems: [CalendarAgendaItem] = []
        if hasCalendarAccess {
            let predicate = store.predicateForEvents(withStart: dayStart, end: dayEnd, calendars: nil)
            let events = store.events(matching: predicate)
            eventItems = events.compactMap { ev -> CalendarAgendaItem? in
                guard let s = ev.startDate, let e = ev.endDate else { return nil }
                let id = (ev.eventIdentifier ?? UUID().uuidString) + "-\(Int(s.timeIntervalSince1970))"
                return CalendarAgendaItem(
                    id: id,
                    eventIdentifier: ev.eventIdentifier ?? "",
                    title: ev.title ?? "无标题日程",
                    startDate: s, endDate: e,
                    isAllDay: ev.isAllDay,
                    calendarTitle: ev.calendar.title,
                    color: ev.calendar.color ?? .controlAccentColor,
                    location: ev.location?.trimmingCharacters(in: .whitespacesAndNewlines),
                    meetingLink: MeetingLinkDetector.detect(url: ev.url, location: ev.location, notes: ev.notes),
                    isReminder: false, isCompleted: false, isOverdue: false
                )
            }
        }

        guard hasReminderAccess else {
            selectedItems = sortItems(eventItems)
            onDataChanged?()
            return
        }

        let predicate = store.predicateForReminders(in: nil)
        let isViewingToday = targetIso == todayIso
        store.fetchReminders(matching: predicate) { [weak self] reminders in
            let list = reminders ?? []
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.selectedIso == targetIso else { return }
                    var remItems: [CalendarAgendaItem] = []
                    for rem in list {
                        guard let dueComps = rem.dueDateComponents,
                              let dueDate = self.gregorian.date(from: dueComps) else { continue }
                        let dueIso = ChineseCalendarHelper.isoString(from: dueDate)
                        let isOverdue = !rem.isCompleted && dueDate < dayStart
                        guard dueIso == targetIso || (isViewingToday && isOverdue) else { continue }
                        let hasTime = dueComps.hour != nil
                        remItems.append(CalendarAgendaItem(
                            id: "rem-" + rem.calendarItemIdentifier,
                            eventIdentifier: rem.calendarItemIdentifier,
                            title: rem.title ?? "未命名提醒",
                            startDate: dueDate, endDate: dueDate,
                            isAllDay: !hasTime,
                            calendarTitle: rem.calendar.title,
                            color: rem.calendar.color ?? .systemOrange,
                            location: nil,
                            meetingLink: nil,
                            isReminder: true,
                            isCompleted: rem.isCompleted,
                            isOverdue: isOverdue
                        ))
                    }
                    self.selectedItems = self.sortItems(eventItems + remItems)
                    self.onDataChanged?()
                }
            }
        }
    }

    private func sortItems(_ items: [CalendarAgendaItem]) -> [CalendarAgendaItem] {
        items.sorted { a, b in
            if a.isOverdue != b.isOverdue { return a.isOverdue }
            if a.isAllDay != b.isAllDay { return a.isAllDay }
            if a.startDate != b.startDate { return a.startDate < b.startDate }
            return a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
    }

    @discardableResult
    func createEvent(from draft: ParsedEventDraft) -> Bool {
        guard hasCalendarAccess else { return false }
        let event = EKEvent(eventStore: store)
        event.title = draft.title
        event.startDate = draft.startDate
        event.endDate = draft.endDate
        event.isAllDay = draft.isAllDay
        if let name = draft.calendarTitle,
           let matched = store.calendars(for: .event).first(where: { $0.allowsContentModifications && $0.title == name }) {
            event.calendar = matched
        } else {
            event.calendar = store.defaultCalendarForNewEvents
        }
        guard (try? store.save(event, span: .thisEvent, commit: true)) != nil else { return false }
        select(draft.startDate)
        reloadEventKit()
        return true
    }

    func toggleReminder(_ item: CalendarAgendaItem) {
        guard item.isReminder, hasReminderAccess,
              let rem = store.calendarItem(withIdentifier: item.eventIdentifier) as? EKReminder else { return }
        rem.isCompleted.toggle()
        try? store.save(rem, commit: true)
        reloadSelectedDayItems()
    }

    func openAppleCalendar(at date: Date) {
        let secs = Int(date.timeIntervalSince1970)
        DispatchQueue.global(qos: .userInitiated).async {
            let script = """
            tell application "Calendar"
                activate
                view calendar at (do shell script "date -r \(secs) '+%Y-%m-%d %H:%M:%S'")
            end tell
            """
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            proc.arguments = ["-e", script]
            proc.standardError = Pipe()
            proc.standardOutput = Pipe()
            do {
                try proc.run()
                proc.waitUntilExit()
                if proc.terminationStatus == 0 { return }
            } catch {}
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") {
                NSWorkspace.shared.openApplication(at: url, configuration: .init())
            }
        }
    }
}
