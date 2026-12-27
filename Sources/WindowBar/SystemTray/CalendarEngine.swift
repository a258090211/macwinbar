import Cocoa
import EventKit
import Combine

// MARK: - Holiday Data

private let calConfDir = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".config/swiftbar-switch")

let calWeekdaysZh = ["日", "一", "二", "三", "四", "五", "六"]

struct HolidayInfo: Codable, Equatable {
    let name: String
    let isOffDay: Bool
}

struct HolidayGroup: Identifiable, Equatable {
    var id: String { "\(start)-\(end)-\(name)-\(isOffDay)" }
    let name: String
    let isOffDay: Bool
    let start: String
    let end: String
    let days: Int
}

// MARK: - Calendar Settings

enum CalendarMenuIconStyle: String, CaseIterable, Codable, Identifiable {
    case dateIcon
    case dayOfWeekIcon
    case compactIconOnly
    case classic

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dateIcon: return "动态日期"
        case .dayOfWeekIcon: return "星期日期"
        case .compactIconOnly: return "仅图标"
        case .classic: return "经典图标"
        }
    }
}

enum CalendarMenuBarToken: String, CaseIterable, Codable, Identifiable {
    case monthDaySlash
    case monthDayZh
    case monthShortDayEn
    case monthFullDayEn
    case dayMonthEn
    case weekdayZh
    case weekdayEnShort
    case weekdayEnFull
    case holidayBadge
    case lunarShort
    case time24
    case time12En
    case time24Sec
    case weekNumber
    case nextEvent

    var id: String { rawValue }

    var label: String {
        switch self {
        case .monthDaySlash: return "斜杠日期"
        case .monthDayZh: return "中文月日"
        case .monthShortDayEn: return "英文短月"
        case .monthFullDayEn: return "英文全月"
        case .dayMonthEn: return "日+英文月"
        case .weekdayZh: return "中文星期"
        case .weekdayEnShort: return "英文短星期"
        case .weekdayEnFull: return "英文全星期"
        case .holidayBadge: return "休/班"
        case .lunarShort: return "农历/节气"
        case .time24: return "24h时间"
        case .time12En: return "12h英文"
        case .time24Sec: return "含秒时间"
        case .weekNumber: return "周数"
        case .nextEvent: return "下场日程"
        }
    }

    func render(date: Date, holidays: [String: HolidayInfo], nextEventSummary: String?, previewMode: Bool = false) -> String? {
        let cal = Calendar.current
        switch self {
        case .monthDaySlash:
            return String(format: "%02d/%02d", cal.component(.month, from: date), cal.component(.day, from: date))
        case .monthDayZh:
            return "\(cal.component(.month, from: date))月\(cal.component(.day, from: date))日"
        case .monthShortDayEn:
            return Self.enFormatter("MMM d").string(from: date)
        case .monthFullDayEn:
            return Self.enFormatter("MMMM d").string(from: date)
        case .dayMonthEn:
            return Self.enFormatter("d MMM").string(from: date)
        case .weekdayZh:
            return "周\(calWeekdaysZh[cal.component(.weekday, from: date) - 1])"
        case .weekdayEnShort:
            return Self.enFormatter("EEE").string(from: date)
        case .weekdayEnFull:
            return Self.enFormatter("EEEE").string(from: date)
        case .holidayBadge:
            let iso = ChineseCalendarHelper.isoString(from: date)
            if let info = holidays[iso] {
                return info.isOffDay ? "休" : "班"
            }
            return previewMode ? "休" : nil
        case .lunarShort:
            let lunar = ChineseCalendarHelper.lunarInfo(for: date)
            return !lunar.label.isEmpty ? lunar.label : lunar.shortLunar
        case .time24:
            return Self.enFormatter("HH:mm").string(from: date)
        case .time12En:
            return Self.enFormatter("h:mm a").string(from: date)
        case .time24Sec:
            return Self.enFormatter("HH:mm:ss").string(from: date)
        case .weekNumber:
            return "W\(cal.component(.weekOfYear, from: date))"
        case .nextEvent:
            if let s = nextEventSummary, !s.isEmpty { return s }
            return previewMode ? "12m · 评审" : nil
        }
    }

    private static var enFormatters: [String: DateFormatter] = [:]
    private static func enFormatter(_ format: String) -> DateFormatter {
        if let f = enFormatters[format] { return f }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        enFormatters[format] = f
        return f
    }
}

enum CalendarMenuBarSeparator: String, CaseIterable, Codable, Identifiable {
    case space = " "
    case dot = " · "
    case pipe = " | "
    case comma = ", "

    var id: String { rawValue }

    var title: String {
        switch self {
        case .space: return "空格"
        case .dot: return "圆点 ·"
        case .pipe: return "竖线 |"
        case .comma: return "逗号 ,"
        }
    }
}

struct CalendarSettings: Codable, Equatable {
    var iconStyle: CalendarMenuIconStyle = .dateIcon
    var showWeekNumbers: Bool = true
    var menuBarTokens: [CalendarMenuBarToken] = [.monthDaySlash, .weekdayZh, .holidayBadge, .nextEvent]
    var menuBarSeparator: CalendarMenuBarSeparator = .space
    var customMenuBarFormat: String = ""
    var enableFullscreenAlert: Bool = true
    var disabledCalendarIDs: [String] = []

    private static let storageKey = "mackit.calendar.settings.v2"

    static func load() -> CalendarSettings {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(CalendarSettings.self, from: data) else {
            return CalendarSettings()
        }
        return decoded
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }

    func formattedMenuBarText(
        date: Date = Date(),
        holidays: [String: HolidayInfo],
        nextEventSummary: String?,
        previewMode: Bool = false
    ) -> String {
        let custom = customMenuBarFormat.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty {
            var base = MenuBarDateFormatter.format(custom, date: date)
            if menuBarTokens.contains(.nextEvent), let next = nextEventSummary {
                base += " · " + next
            }
            return base
        }

        let parts = menuBarTokens.compactMap {
            $0.render(date: date, holidays: holidays, nextEventSummary: nextEventSummary, previewMode: previewMode)
        }
        return parts.joined(separator: menuBarSeparator.rawValue)
    }
}

// MARK: - Chinese Lunar & 24 Solar Terms

struct LunarDateInfo: Equatable {
    let label: String       // Shown in grid cell (festival or solar term)
    let shortLunar: String  // e.g. "初一" or "二月"
    let full: String        // e.g. "农历丙午年 二月廿一 · 清明"
    let isFestival: Bool
    let isSolarTerm: Bool
}

enum ChineseCalendarHelper {
    private static let chineseCal = Calendar(identifier: .chinese)
    private static let gregorianCal = Calendar(identifier: .gregorian)

    private static let heavenlyStems = ["甲", "乙", "丙", "丁", "戊", "己", "庚", "辛", "壬", "癸"]
    private static let earthlyBranches = ["子", "丑", "寅", "卯", "辰", "巳", "午", "未", "申", "酉", "戌", "亥"]
    private static let lunarMonths = ["", "正月", "二月", "三月", "四月", "五月", "六月", "七月", "八月", "九月", "十月", "冬月", "腊月"]
    private static let lunarDays = [
        "", "初一", "初二", "初三", "初四", "初五", "初六", "初七", "初八", "初九", "初十",
        "十一", "十二", "十三", "十四", "十五", "十六", "十七", "十八", "十九", "二十",
        "廿一", "廿二", "廿三", "廿四", "廿五", "廿六", "廿七", "廿八", "廿九", "三十"
    ]
    private static let lunarFestivals: [String: String] = [
        "1-1": "春节", "1-15": "元宵", "5-5": "端午",
        "7-7": "七夕", "7-15": "中元", "8-15": "中秋",
        "9-9": "重阳", "12-8": "腊八", "12-23": "小年"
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
        // Base UTC: 1900-01-06 02:05:00 UTC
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

        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!

        for offset in 0..<2 {
            let idx = (month - 1) * 2 + offset
            guard idx >= 0 && idx < solarTermInfo.count else { continue }
            let ts = baseSec + yearSec + solarTermInfo[idx] * 60.0
            let cstDate = Date(timeIntervalSince1970: ts)
            let c = utcCal.dateComponents([.month, .day], from: cstDate)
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
        let lYear = l.year ?? 1
        let lMonth = l.month ?? 1
        let lDay = l.day ?? 1
        let isLeap = l.isLeapMonth ?? false

        let stem = heavenlyStems[(lYear - 1) % 10]
        let branch = earthlyBranches[(lYear - 1) % 12]
        let monthName = (isLeap ? "闰" : "") + (lMonth < lunarMonths.count ? lunarMonths[lMonth] : "\(lMonth)月")
        let dayName = lDay < lunarDays.count ? lunarDays[lDay] : "\(lDay)"

        var fest = isLeap ? "" : (lunarFestivals["\(lMonth)-\(lDay)"] ?? "")
        if fest.isEmpty && !isLeap && lMonth == 12 && (lDay == 29 || lDay == 30) {
            if let nextDate = gregorianCal.date(byAdding: .day, value: 1, to: date) {
                let nextL = chineseCal.dateComponents([.month, .day], from: nextDate)
                if nextL.month == 1 && nextL.day == 1 {
                    fest = "除夕"
                }
            }
        }

        let term = solarTerm(year: g.year ?? 2000, month: g.month ?? 1, day: g.day ?? 1)
        let label = !fest.isEmpty ? fest : term
        let shortLunar = lDay == 1 ? monthName : dayName
        let extras = [fest, term].filter { !$0.isEmpty }.joined(separator: " · ")
        let full = "农历\(stem)\(branch)年 \(monthName)\(dayName)\(extras.isEmpty ? "" : " · " + extras)"

        let info = LunarDateInfo(
            label: label,
            shortLunar: shortLunar,
            full: full,
            isFestival: !fest.isEmpty,
            isSolarTerm: !term.isEmpty
        )
        cache[key] = info
        return info
    }
}

// MARK: - Multi-Timezone Menu Bar Formatter

enum MenuBarDateFormatter {
    /// Supports Calendr-style multi-timezone format strings, e.g.:
    /// `HH:mm | HH:mm@GMT+2 'LT' | HH:mm@GMT-8 'PT'`
    static func format(_ pattern: String, date: Date = Date()) -> String {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let segments = trimmed.components(separatedBy: "|")
        let formattedSegments = segments.map { rawSegment -> String in
            let seg = rawSegment.trimmingCharacters(in: .whitespaces)
            var tz = TimeZone.current
            var fmtStr = seg

            // Detect @GMT+N, @GMT-N, @UTC+N, @UTC-N, or @Identifier
            if let range = seg.range(of: #"@([A-Za-z0-9_/\+\-:]+)"#, options: .regularExpression) {
                let tzToken = String(seg[range].dropFirst())
                if let parsed = parseTimeZone(tzToken) {
                    tz = parsed
                }
                fmtStr.removeSubrange(range)
            }

            let df = DateFormatter()
            df.locale = Locale(identifier: "zh_CN")
            df.timeZone = tz
            df.dateFormat = fmtStr.trimmingCharacters(in: .whitespaces)
            return df.string(from: date)
        }
        return formattedSegments.joined(separator: " | ")
    }

    private static func parseTimeZone(_ token: String) -> TimeZone? {
        if let tz = TimeZone(identifier: token) { return tz }
        if let tz = TimeZone(abbreviation: token) { return tz }
        let upper = token.uppercased()
        if upper.hasPrefix("GMT") || upper.hasPrefix("UTC") {
            let offsetPart = String(upper.dropFirst(3))
            if offsetPart.isEmpty { return TimeZone(secondsFromGMT: 0) }
            let sign = offsetPart.hasPrefix("-") ? -1 : 1
            let clean = offsetPart.trimmingCharacters(in: CharacterSet(charactersIn: "+-"))
            let parts = clean.split(separator: ":").compactMap { Int($0) }
            if let hours = parts.first {
                let mins = parts.count > 1 ? parts[1] : 0
                return TimeZone(secondsFromGMT: sign * (hours * 3600 + mins * 60))
            }
        }
        return nil
    }
}

// MARK: - Meeting Link Detector

struct MeetingLink: Equatable {
    let url: URL
    let provider: String
    let sfSymbol: String
}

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
        (#"https?://facetime\.apple\.com/join[^\s<>"'\)]+"#, "FaceTime", "video.fill"),
    ]

    static func detect(url: URL?, location: String?, notes: String?) -> MeetingLink? {
        let candidates = [url?.absoluteString, location, notes].compactMap { $0 }
        let combined = candidates.joined(separator: "\n")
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

// MARK: - Event & Reminder Models

struct CalendarEventItem: Identifiable, Equatable {
    let id: String
    let eventIdentifier: String
    let title: String
    let startDate: Date
    let endDate: Date
    let isAllDay: Bool
    let calendarID: String
    let calendarTitle: String
    let color: NSColor
    let location: String?
    let notes: String?
    let meetingLink: MeetingLink?
    let isReminder: Bool
    let isCompleted: Bool

    var isInProgress: Bool {
        guard !isAllDay && !isReminder else { return false }
        let now = Date()
        return now >= startDate && now < endDate
    }

    var isOverdue: Bool {
        guard isReminder && !isCompleted else { return false }
        return startDate < Date()
    }

    var timeLabel: String {
        if isAllDay { return "全天" }
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        if isReminder {
            return df.string(from: startDate)
        }
        return "\(df.string(from: startDate))–\(df.string(from: endDate))"
    }

    static func == (lhs: CalendarEventItem, rhs: CalendarEventItem) -> Bool {
        lhs.id == rhs.id && lhs.title == rhs.title && lhs.startDate == rhs.startDate &&
        lhs.endDate == rhs.endDate && lhs.isCompleted == rhs.isCompleted
    }
}

struct EventListSummary: Equatable {
    let overdueCount: Int
    let overdueColors: [NSColor]
    let allDayCount: Int
    let allDayColors: [NSColor]
    let timedCount: Int
    let timedColors: [NSColor]

    var isEmpty: Bool { overdueCount == 0 && allDayCount == 0 && timedCount == 0 }
}

// MARK: - Natural Language Event Parser (Chinese + English)

struct ParsedEventDraft: Equatable {
    let title: String
    let startDate: Date
    let endDate: Date
    let isAllDay: Bool
    let matchedCalendarID: String?
    let matchedCalendarTitle: String?
    let matchedTags: [String]
}

enum NaturalLanguageEventParser {
    static func parse(
        _ input: String,
        referenceDate: Date = Date(),
        availableCalendars: [(id: String, title: String)] = []
    ) -> ParsedEventDraft? {
        let raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }

        let cal = Calendar.current
        var working = raw
        var tags: [String] = []

        // 1. Calendar fuzzy match via `/name`
        var matchedCalID: String?
        var matchedCalTitle: String?
        if let range = working.range(of: #"(?:^|\s)/([^\s]+)"#, options: .regularExpression) {
            let token = String(working[range]).trimmingCharacters(in: .whitespaces)
            let query = String(token.dropFirst()).lowercased()
            if !query.isEmpty,
               let found = availableCalendars.first(where: { $0.title.lowercased().contains(query) }) {
                matchedCalID = found.id
                matchedCalTitle = found.title
                tags.append("日历: \(found.title)")
                working.removeSubrange(range)
            }
        }

        // 2. All-day detection
        var isAllDay = false
        let allDayPatterns = ["全天", "整天", "all day", "full day"]
        for p in allDayPatterns {
            if let r = working.range(of: p, options: .caseInsensitive) {
                isAllDay = true
                tags.append("全天")
                working.removeSubrange(r)
                break
            }
        }

        // 3. Date detection
        var targetDay = cal.startOfDay(for: referenceDate)
        var dateDetected = false

        let relativeDayKeywords: [(String, Int, String)] = [
            ("大后天", 3, "大后天"), ("后天", 2, "后天"), ("明天", 1, "明天"), ("今天", 0, "今天"),
            ("tomorrow", 1, "明天"), ("today", 0, "今天")
        ]
        for (kw, offset, label) in relativeDayKeywords {
            if let r = working.range(of: kw, options: .caseInsensitive) {
                if let d = cal.date(byAdding: .day, value: offset, to: targetDay) {
                    targetDay = d
                    dateDetected = true
                    tags.append(label)
                    working.removeSubrange(r)
                    break
                }
            }
        }

        // Chinese weekday: 下周五 / 周三 / 星期二
        if !dateDetected,
           let r = working.range(of: #"(下)?(周|星期)([一二三四五六日天])"#, options: .regularExpression) {
            let match = String(working[r])
            let isNextWeek = match.hasPrefix("下")
            let wdChar = match.last!
            let map: [Character: Int] = ["日": 1, "天": 1, "一": 2, "二": 3, "三": 4, "四": 5, "五": 6, "六": 7]
            if let targetWD = map[wdChar] {
                let currentWD = cal.component(.weekday, from: targetDay)
                var delta = targetWD - currentWD
                if delta <= 0 { delta += 7 }
                if isNextWeek && delta < 7 { delta += 7 }
                if let d = cal.date(byAdding: .day, value: delta, to: targetDay) {
                    targetDay = d
                    dateDetected = true
                    tags.append(match)
                    working.removeSubrange(r)
                }
            }
        }

        // Chinese month/day: 5月12日 / 5月12号 / 12/25
        if !dateDetected,
           let r = working.range(of: #"(\d{1,2})[月/\-](\d{1,2})[日号]?"#, options: .regularExpression) {
            let match = String(working[r])
            let nums = match.components(separatedBy: CharacterSet.decimalDigits.inverted).compactMap { Int($0) }
            if nums.count >= 2, (1...12).contains(nums[0]), (1...31).contains(nums[1]) {
                var comps = cal.dateComponents([.year], from: targetDay)
                comps.month = nums[0]
                comps.day = nums[1]
                if let d = cal.date(from: comps) {
                    targetDay = d
                    dateDetected = true
                    tags.append("\(nums[0])月\(nums[1])日")
                    working.removeSubrange(r)
                }
            }
        }

        // 4. Time range / start time detection
        var startHour = cal.component(.hour, from: Date()) + 1
        if startHour >= 24 { startHour = 9 }
        var startMin = 0
        var endHour: Int?
        var endMin: Int?
        var durationMinutes = 60

        // Period prefix: 上午 / 下午 / 晚上
        var periodPM = false
        for (kw, isPM) in [("晚上", true), ("傍晚", true), ("下午", true), ("中午", true), ("上午", false), ("早上", false)] {
            if let r = working.range(of: kw) {
                periodPM = isPM
                working.removeSubrange(r)
                break
            }
        }

        // Range: 14:00-15:30 or 10点到12点 or from 10 to 12
        if !isAllDay,
           let r = working.range(of: #"(?:from\s+)?(\d{1,2})(?::(\d{2})|点(半|\d{1,2})?)?\s*(?:-|~|到|至|to)\s*(\d{1,2})(?::(\d{2})|点(半|\d{1,2})?)?"#, options: [.regularExpression, .caseInsensitive]) {
            let match = String(working[r])
            let parts = match.components(separatedBy: CharacterSet(charactersIn: "-~到至").union(.whitespaces)).filter { !$0.isEmpty && $0.lowercased() != "from" && $0.lowercased() != "to" }
            if parts.count >= 2,
               let t1 = parseClockToken(parts[0], pmHint: periodPM),
               let t2 = parseClockToken(parts[1], pmHint: periodPM && t1.hour >= 12) {
                startHour = t1.hour
                startMin = t1.minute
                endHour = t2.hour
                endMin = t2.minute
                tags.append(String(format: "%02d:%02d–%02d:%02d", startHour, startMin, t2.hour, t2.minute))
                working.removeSubrange(r)
            }
        } else if !isAllDay,
                  let r = working.range(of: #"(?:at\s+)?(\d{1,2})(?::(\d{2})|点(半|\d{1,2})?)\s*(am|pm)?"#, options: [.regularExpression, .caseInsensitive]) {
            let match = String(working[r])
            if let t1 = parseClockToken(match, pmHint: periodPM) {
                startHour = t1.hour
                startMin = t1.minute
                tags.append(String(format: "%02d:%02d", startHour, startMin))
                working.removeSubrange(r)
            }
        }

        // Duration: 30分钟 / 2小时 / for 30 minutes / for 2 hours
        if !isAllDay, endHour == nil {
            if let r = working.range(of: #"(?:for\s+)?(\d+)\s*(分钟|分|min|mins|minutes)"#, options: [.regularExpression, .caseInsensitive]) {
                let digits = String(working[r]).components(separatedBy: CharacterSet.decimalDigits.inverted).compactMap { Int($0) }.first
                if let m = digits, m > 0 {
                    durationMinutes = m
                    tags.append("\(m)分钟")
                    working.removeSubrange(r)
                }
            } else if let r = working.range(of: #"(?:for\s+)?(\d+)\s*(小时|时|h|hr|hrs|hours)"#, options: [.regularExpression, .caseInsensitive]) {
                let digits = String(working[r]).components(separatedBy: CharacterSet.decimalDigits.inverted).compactMap { Int($0) }.first
                if let h = digits, h > 0 {
                    durationMinutes = h * 60
                    tags.append("\(h)小时")
                    working.removeSubrange(r)
                }
            }
        }

        let cleanTitle = working
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let finalTitle = cleanTitle.isEmpty ? raw : cleanTitle

        let startDate: Date
        let endDate: Date
        if isAllDay {
            startDate = targetDay
            endDate = cal.date(byAdding: .day, value: 1, to: targetDay) ?? targetDay.addingTimeInterval(86400)
        } else {
            var sc = cal.dateComponents([.year, .month, .day], from: targetDay)
            sc.hour = startHour
            sc.minute = startMin
            startDate = cal.date(from: sc) ?? targetDay
            if let eh = endHour, let em = endMin {
                var ec = cal.dateComponents([.year, .month, .day], from: targetDay)
                ec.hour = eh
                ec.minute = em
                var candidateEnd = cal.date(from: ec) ?? startDate.addingTimeInterval(3600)
                if candidateEnd <= startDate {
                    candidateEnd = cal.date(byAdding: .day, value: 1, to: candidateEnd) ?? candidateEnd.addingTimeInterval(86400)
                }
                endDate = candidateEnd
            } else {
                endDate = startDate.addingTimeInterval(TimeInterval(durationMinutes * 60))
            }
        }

        return ParsedEventDraft(
            title: finalTitle,
            startDate: startDate,
            endDate: endDate,
            isAllDay: isAllDay,
            matchedCalendarID: matchedCalID,
            matchedCalendarTitle: matchedCalTitle,
            matchedTags: tags
        )
    }

    private static func parseClockToken(_ raw: String, pmHint: Bool) -> (hour: Int, minute: Int)? {
        let s = raw.lowercased().trimmingCharacters(in: .whitespaces)
        let hasPM = s.contains("pm") || pmHint
        let hasAM = s.contains("am")
        let hasHalf = s.contains("半")
        let nums = s.components(separatedBy: CharacterSet.decimalDigits.inverted).compactMap { Int($0) }
        guard var h = nums.first, (0...23).contains(h) else { return nil }
        var m = hasHalf ? 30 : (nums.count > 1 ? nums[1] : 0)
        if m > 59 { m = 0 }
        if hasPM && !hasAM && h >= 1 && h <= 11 { h += 12 }
        if hasAM && h == 12 { h = 0 }
        return (h, m)
    }
}

// MARK: - Calendar Data Manager (Holidays + EventKit + Next Event + Alerts)

final class CalendarDataManager: ObservableObject {
    static let shared = CalendarDataManager()

    @Published var settings: CalendarSettings {
        didSet {
            settings.save()
            updateClockTimerIfNeeded()
            reloadVisibleData()
            onMenuBarNeedsUpdate?()
        }
    }
    @Published var holidays: [String: HolidayInfo] = [:]
    @Published var todayIso: String = ChineseCalendarHelper.isoString(from: Date())
    @Published var viewYear: Int
    @Published var viewMonth: Int
    @Published var selectedIso: String

    // EventKit state
    @Published var calendarAuthStatus: EKAuthorizationStatus = .notDetermined
    @Published var reminderAuthStatus: EKAuthorizationStatus = .notDetermined
    @Published var availableCalendars: [EKCalendar] = []
    @Published var monthEventDots: [String: [NSColor]] = [:]
    @Published var selectedDayItems: [CalendarEventItem] = []
    @Published var selectedDaySummary: EventListSummary = EventListSummary(
        overdueCount: 0, overdueColors: [], allDayCount: 0, allDayColors: [], timedCount: 0, timedColors: []
    )
    @Published var nextEvent: CalendarEventItem?

    var onMenuBarNeedsUpdate: (() -> Void)?

    private let eventStore = EKEventStore()
    private var skippedEventKeys: Set<String> = []
    private var alertedEventKeys: Set<String> = []
    private var snoozedUntil: [String: Date] = [:]
    private var monitorTimer: Timer?
    private var clockTimer: Timer?
    private var storeObserver: NSObjectProtocol?

    private init() {
        let now = Date()
        let cal = Calendar.current
        self.settings = CalendarSettings.load()
        self.viewYear = cal.component(.year, from: now)
        self.viewMonth = cal.component(.month, from: now)
        self.selectedIso = ChineseCalendarHelper.isoString(from: now)

        refreshAuthStatuses()
        loadAllHolidays()
        reloadEventKitData()

        storeObserver = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged,
            object: eventStore,
            queue: .main
        ) { [weak self] _ in
            self?.reloadEventKitData()
        }

        monitorTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            self?.tick()
        }
        updateClockTimerIfNeeded()
    }

    deinit {
        monitorTimer?.invalidate()
        clockTimer?.invalidate()
        if let obs = storeObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    private func updateClockTimerIfNeeded() {
        clockTimer?.invalidate()
        clockTimer = nil
        let needsSecond = settings.menuBarTokens.contains(.time24Sec) || settings.customMenuBarFormat.contains("s")
        let needsMinute = settings.menuBarTokens.contains(.time24) || settings.menuBarTokens.contains(.time12En) || !settings.customMenuBarFormat.isEmpty
        if needsSecond {
            clockTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                self?.onMenuBarNeedsUpdate?()
            }
        } else if needsMinute {
            clockTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
                self?.onMenuBarNeedsUpdate?()
            }
        }
    }

    // MARK: - Authorization

    var hasCalendarAccess: Bool {
        if #available(macOS 14.0, *) {
            return calendarAuthStatus == .fullAccess || calendarAuthStatus == .authorized
        }
        return calendarAuthStatus == .authorized
    }

    var hasReminderAccess: Bool {
        if #available(macOS 14.0, *) {
            return reminderAuthStatus == .fullAccess || reminderAuthStatus == .authorized
        }
        return reminderAuthStatus == .authorized
    }

    func refreshAuthStatuses() {
        calendarAuthStatus = EKEventStore.authorizationStatus(for: .event)
        reminderAuthStatus = EKEventStore.authorizationStatus(for: .reminder)
    }

    func requestCalendarAccess() {
        let finish: (Bool) -> Void = { [weak self] _ in
            DispatchQueue.main.async {
                self?.refreshAuthStatuses()
                self?.reloadEventKitData()
            }
        }
        if #available(macOS 14.0, *) {
            eventStore.requestFullAccessToEvents { granted, _ in finish(granted) }
        } else {
            eventStore.requestAccess(to: .event) { granted, _ in finish(granted) }
        }
    }

    func requestReminderAccess() {
        let finish: (Bool) -> Void = { [weak self] _ in
            DispatchQueue.main.async {
                self?.refreshAuthStatuses()
                self?.reloadEventKitData()
            }
        }
        if #available(macOS 14.0, *) {
            eventStore.requestFullAccessToReminders { granted, _ in finish(granted) }
        } else {
            eventStore.requestAccess(to: .reminder) { granted, _ in finish(granted) }
        }
    }

    // MARK: - Navigation

    func selectDate(_ iso: String) {
        selectedIso = iso
        if let d = ChineseCalendarHelper.date(fromIso: iso) {
            let c = Calendar.current.dateComponents([.year, .month], from: d)
            if let y = c.year, let m = c.month, (y != viewYear || m != viewMonth) {
                viewYear = y
                viewMonth = m
                reloadMonthEventDots()
            }
        }
        reloadSelectedDayItems()
    }

    func jumpToMonth(year: Int, month: Int) {
        viewYear = year
        viewMonth = month
        reloadMonthEventDots()
    }

    func shiftMonth(by delta: Int) {
        var comps = DateComponents()
        comps.year = viewYear
        comps.month = viewMonth
        comps.day = 1
        if let base = Calendar.current.date(from: comps),
           let next = Calendar.current.date(byAdding: .month, value: delta, to: base) {
            let c = Calendar.current.dateComponents([.year, .month], from: next)
            viewYear = c.year ?? viewYear
            viewMonth = c.month ?? viewMonth
            reloadMonthEventDots()
        }
    }

    func moveSelection(byDays delta: Int) {
        guard let current = ChineseCalendarHelper.date(fromIso: selectedIso),
              let next = Calendar.current.date(byAdding: .day, value: delta, to: current) else { return }
        selectDate(ChineseCalendarHelper.isoString(from: next))
    }

    func jumpToToday() {
        let now = Date()
        todayIso = ChineseCalendarHelper.isoString(from: now)
        let c = Calendar.current.dateComponents([.year, .month], from: now)
        viewYear = c.year ?? viewYear
        viewMonth = c.month ?? viewMonth
        selectedIso = todayIso
        reloadMonthEventDots()
        reloadSelectedDayItems()
    }

    // MARK: - Holidays

    private func cacheFile(for year: Int) -> URL {
        calConfDir.appendingPathComponent("holidays_\(year).json")
    }

    private func parseHolidayData(_ data: Data) -> [String: HolidayInfo] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let days = obj["days"] as? [[String: Any]] else { return [:] }
        var out: [String: HolidayInfo] = [:]
        for item in days {
            if let d = item["date"] as? String {
                out[d] = HolidayInfo(name: item["name"] as? String ?? "", isOffDay: item["isOffDay"] as? Bool ?? true)
            }
        }
        return out
    }

    private func fetchHolidays(year: Int, completion: @escaping ([String: HolidayInfo]) -> Void) {
        guard let url = URL(string: "https://cdn.jsdelivr.net/gh/NateScarlet/holiday-cn@master/\(year).json") else {
            completion([:])
            return
        }
        var req = URLRequest(url: url, timeoutInterval: 6)
        req.setValue("MacKit-Calendar/2.0", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            guard let self = self, let data = data else { completion([:]); return }
            try? FileManager.default.createDirectory(at: calConfDir, withIntermediateDirectories: true)
            try? data.write(to: self.cacheFile(for: year), options: .atomic)
            completion(self.parseHolidayData(data))
        }.resume()
    }

    func loadAllHolidays(forceNetwork: Bool = false) {
        let year = Calendar.current.component(.year, from: Date())
        var missing: [Int] = []
        for y in [year - 1, year, year + 1] {
            if !forceNetwork, let data = try? Data(contentsOf: cacheFile(for: y)) {
                let parsed = parseHolidayData(data)
                for (k, v) in parsed { holidays[k] = v }
            } else {
                missing.append(y)
            }
        }
        onMenuBarNeedsUpdate?()

        for y in missing {
            fetchHolidays(year: y) { [weak self] fetched in
                guard let self = self, !fetched.isEmpty else { return }
                DispatchQueue.main.async {
                    for (k, v) in fetched { self.holidays[k] = v }
                    self.onMenuBarNeedsUpdate?()
                }
            }
        }
    }

    func groupedHolidays(year: Int? = nil, month: Int? = nil) -> [HolidayGroup] {
        let keys = holidays.keys.sorted()
        var groups: [HolidayGroup] = []
        for ds in keys {
            let parts = ds.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3 else { continue }
            if let fy = year, parts[0] != fy { continue }
            if let fm = month, parts[1] != fm { continue }
            guard let info = holidays[ds] else { continue }
            if let last = groups.last,
               last.name == info.name && last.isOffDay == info.isOffDay &&
               ChineseCalendarHelper.diffDays(from: last.end, to: ds) == 1 {
                groups[groups.count - 1] = HolidayGroup(
                    name: last.name, isOffDay: last.isOffDay,
                    start: last.start, end: ds, days: last.days + 1
                )
            } else {
                groups.append(HolidayGroup(name: info.name, isOffDay: info.isOffDay, start: ds, end: ds, days: 1))
            }
        }
        return groups
    }

    // MARK: - EventKit Loading

    private var enabledEventCalendars: [EKCalendar] {
        let disabled = Set(settings.disabledCalendarIDs)
        return availableCalendars.filter { !disabled.contains($0.calendarIdentifier) }
    }

    func reloadEventKitData() {
        refreshAuthStatuses()
        if hasCalendarAccess {
            availableCalendars = eventStore.calendars(for: .event)
                .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        } else {
            availableCalendars = []
        }
        reloadVisibleData()
    }

    func reloadVisibleData() {
        reloadMonthEventDots()
        reloadSelectedDayItems()
        reloadNextEvent()
    }

    func reloadMonthEventDots() {
        guard hasCalendarAccess else {
            monthEventDots = [:]
            return
        }
        let cal = Calendar.current
        var comps = DateComponents()
        comps.year = viewYear
        comps.month = viewMonth
        comps.day = 1
        guard let monthStart = cal.date(from: comps),
              let gridStart = cal.date(byAdding: .day, value: -7, to: monthStart),
              let gridEnd = cal.date(byAdding: .day, value: 45, to: monthStart) else { return }

        let cals = enabledEventCalendars
        guard !cals.isEmpty else {
            monthEventDots = [:]
            return
        }
        let pred = eventStore.predicateForEvents(withStart: gridStart, end: gridEnd, calendars: cals)
        let events = eventStore.events(matching: pred)

        var dots: [String: [NSColor]] = [:]
        for ev in events {
            guard let evStart = ev.startDate, let evEnd = ev.endDate else { continue }
            let color = ev.calendar.color ?? .systemBlue
            var day = cal.startOfDay(for: evStart)
            let endBoundary: Date = ev.isAllDay ? cal.startOfDay(for: evEnd) : evEnd
            var safety = 0
            while day <= endBoundary && safety < 45 {
                if ev.isAllDay && safety > 0 && day >= evEnd { break }
                let iso = ChineseCalendarHelper.isoString(from: day)
                var list = dots[iso] ?? []
                if list.count < 3 && !list.contains(where: { $0.isEqual(color) }) {
                    list.append(color)
                    dots[iso] = list
                }
                guard let next = cal.date(byAdding: .day, value: 1, to: day) else { break }
                day = next
                safety += 1
                if !ev.isAllDay && day > cal.startOfDay(for: evEnd) { break }
            }
        }
        monthEventDots = dots
    }

    func reloadSelectedDayItems() {
        guard let dayStart = ChineseCalendarHelper.date(fromIso: selectedIso) else { return }
        let cal = Calendar.current
        let dayEnd = cal.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86400)

        var collected: [CalendarEventItem] = []

        if hasCalendarAccess {
            let cals = enabledEventCalendars
            if !cals.isEmpty {
                let pred = eventStore.predicateForEvents(withStart: dayStart, end: dayEnd, calendars: cals)
                let events = eventStore.events(matching: pred)
                for ev in events {
                    let link = MeetingLinkDetector.detect(url: ev.url, location: ev.location, notes: ev.notes)
                    let item = CalendarEventItem(
                        id: "ev-\(ev.eventIdentifier ?? UUID().uuidString)-\(ev.startDate.timeIntervalSince1970)",
                        eventIdentifier: ev.eventIdentifier ?? "",
                        title: ev.title ?? "(无标题)",
                        startDate: ev.startDate,
                        endDate: ev.endDate,
                        isAllDay: ev.isAllDay,
                        calendarID: ev.calendar.calendarIdentifier,
                        calendarTitle: ev.calendar.title,
                        color: ev.calendar.color ?? .systemBlue,
                        location: ev.location,
                        notes: ev.notes,
                        meetingLink: link,
                        isReminder: false,
                        isCompleted: false
                    )
                    collected.append(item)
                }
            }
        }

        if hasReminderAccess {
            let remCals = eventStore.calendars(for: .reminder)
            let pred = eventStore.predicateForReminders(in: remCals)
            let targetIso = selectedIso
            let isViewingToday = (targetIso == todayIso)
            eventStore.fetchReminders(matching: pred) { [weak self] reminders in
                guard let self = self else { return }
                var remItems: [CalendarEventItem] = []
                for rem in reminders ?? [] {
                    guard let dueComps = rem.dueDateComponents,
                          let dueDate = cal.date(from: dueComps) else { continue }
                    let dueIso = ChineseCalendarHelper.isoString(from: dueDate)
                    let isOverdueForToday = isViewingToday && !rem.isCompleted && dueDate < dayStart
                    guard dueIso == targetIso || isOverdueForToday else { continue }
                    let hasTime = (dueComps.hour != nil)
                    let item = CalendarEventItem(
                        id: "rem-\(rem.calendarItemIdentifier)",
                        eventIdentifier: rem.calendarItemIdentifier,
                        title: rem.title ?? "(无标题提醒)",
                        startDate: dueDate,
                        endDate: dueDate,
                        isAllDay: !hasTime,
                        calendarID: rem.calendar.calendarIdentifier,
                        calendarTitle: rem.calendar.title,
                        color: rem.calendar.color ?? .systemOrange,
                        location: nil,
                        notes: rem.notes,
                        meetingLink: MeetingLinkDetector.detect(url: rem.url, location: nil, notes: rem.notes),
                        isReminder: true,
                        isCompleted: rem.isCompleted
                    )
                    remItems.append(item)
                }
                DispatchQueue.main.async {
                    guard self.selectedIso == targetIso else { return }
                    self.applySelectedDayItems(collected + remItems)
                }
            }
        } else {
            applySelectedDayItems(collected)
        }
    }

    private func applySelectedDayItems(_ items: [CalendarEventItem]) {
        let sorted = items.sorted { a, b in
            if a.isOverdue != b.isOverdue { return a.isOverdue }
            if a.isAllDay != b.isAllDay { return a.isAllDay }
            if a.startDate != b.startDate { return a.startDate < b.startDate }
            return a.title < b.title
        }
        selectedDayItems = sorted

        let overdue = sorted.filter { $0.isOverdue }
        let allDay = sorted.filter { !$0.isOverdue && $0.isAllDay }
        let timed = sorted.filter { !$0.isOverdue && !$0.isAllDay }

        func uniqueColors(_ list: [CalendarEventItem]) -> [NSColor] {
            var res: [NSColor] = []
            for item in list {
                if res.count < 4 && !res.contains(where: { $0.isEqual(item.color) }) {
                    res.append(item.color)
                }
            }
            return res
        }

        selectedDaySummary = EventListSummary(
            overdueCount: overdue.count,
            overdueColors: uniqueColors(overdue),
            allDayCount: allDay.count,
            allDayColors: uniqueColors(allDay),
            timedCount: timed.count,
            timedColors: uniqueColors(timed)
        )
    }

    func reloadNextEvent() {
        guard hasCalendarAccess else {
            nextEvent = nil
            onMenuBarNeedsUpdate?()
            return
        }
        let now = Date()
        let end = now.addingTimeInterval(24 * 3600)
        let cals = enabledEventCalendars
        guard !cals.isEmpty else {
            nextEvent = nil
            onMenuBarNeedsUpdate?()
            return
        }

        let pred = eventStore.predicateForEvents(withStart: now.addingTimeInterval(-3600), end: end, calendars: cals)
        let upcoming = eventStore.events(matching: pred)
            .filter { !$0.isAllDay && $0.endDate > now }
            .sorted { $0.startDate < $1.startDate }

        var chosen: CalendarEventItem?
        for ev in upcoming {
            let key = "\(ev.eventIdentifier ?? "")-\(Int(ev.startDate.timeIntervalSince1970))"
            if skippedEventKeys.contains(key) { continue }
            let link = MeetingLinkDetector.detect(url: ev.url, location: ev.location, notes: ev.notes)
            chosen = CalendarEventItem(
                id: key,
                eventIdentifier: ev.eventIdentifier ?? "",
                title: ev.title ?? "(无标题)",
                startDate: ev.startDate,
                endDate: ev.endDate,
                isAllDay: false,
                calendarID: ev.calendar.calendarIdentifier,
                calendarTitle: ev.calendar.title,
                color: ev.calendar.color ?? .systemBlue,
                location: ev.location,
                notes: ev.notes,
                meetingLink: link,
                isReminder: false,
                isCompleted: false
            )
            break
        }

        if nextEvent != chosen {
            nextEvent = chosen
        }
        onMenuBarNeedsUpdate?()
        checkFullscreenAlertIfNeeded()
    }

    // MARK: - Actions

    func skipEvent(_ item: CalendarEventItem) {
        skippedEventKeys.insert(item.id)
        reloadNextEvent()
    }

    func snoozeEvent(_ item: CalendarEventItem, minutes: Int = 5) {
        snoozedUntil[item.id] = Date().addingTimeInterval(TimeInterval(minutes * 60))
        alertedEventKeys.remove(item.id)
    }

    func toggleReminderCompletion(_ item: CalendarEventItem) {
        guard item.isReminder, hasReminderAccess,
              let rem = eventStore.calendarItem(withIdentifier: item.eventIdentifier) as? EKReminder else { return }
        rem.isCompleted = !rem.isCompleted
        try? eventStore.save(rem, commit: true)
        reloadSelectedDayItems()
    }

    @discardableResult
    func createEvent(from draft: ParsedEventDraft) -> Bool {
        guard hasCalendarAccess else { return false }
        let ev = EKEvent(eventStore: eventStore)
        ev.title = draft.title
        ev.startDate = draft.startDate
        ev.endDate = draft.endDate
        ev.isAllDay = draft.isAllDay
        if let calID = draft.matchedCalendarID,
           let target = availableCalendars.first(where: { $0.calendarIdentifier == calID && $0.allowsContentModifications }) {
            ev.calendar = target
        } else {
            ev.calendar = eventStore.defaultCalendarForNewEvents
        }
        do {
            try eventStore.save(ev, span: .thisEvent, commit: true)
            selectDate(ChineseCalendarHelper.isoString(from: draft.startDate))
            reloadEventKitData()
            return true
        } catch {
            return false
        }
    }

    func openAppleCalendar(at iso: String? = nil) {
        let targetDate = iso.flatMap { ChineseCalendarHelper.date(fromIso: $0) } ?? Date()
        let comps = Calendar.current.dateComponents([.year, .month, .day], from: targetDate)
        let y = comps.year ?? 2026
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        // Calendr-style AppleScript jump directly to specific date in Apple Calendar
        let scriptSource = """
        set targetDate to current date
        set year of targetDate to \(y)
        set month of targetDate to \(m)
        set day of targetDate to \(d)
        set time of targetDate to 0
        tell application "Calendar"
            activate
            view calendar at targetDate
        end tell
        """
        DispatchQueue.global(qos: .userInitiated).async {
            var err: NSDictionary?
            if let script = NSAppleScript(source: scriptSource) {
                script.executeAndReturnError(&err)
                if err == nil { return }
            }
            DispatchQueue.main.async {
                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Calendar.app"))
            }
        }
    }

    // MARK: - Periodic Tick & Fullscreen Alert

    private func tick() {
        let nowIso = ChineseCalendarHelper.isoString(from: Date())
        if nowIso != todayIso {
            todayIso = nowIso
            loadAllHolidays()
            reloadEventKitData()
        } else {
            reloadNextEvent()
        }
    }

    private func checkFullscreenAlertIfNeeded() {
        guard settings.enableFullscreenAlert, let ev = nextEvent else { return }
        guard !alertedEventKeys.contains(ev.id) else { return }
        let now = Date()
        if let snoozeTarget = snoozedUntil[ev.id], now < snoozeTarget { return }

        let secondsUntilStart = ev.startDate.timeIntervalSince(now)
        // Trigger within 60 seconds before start (or if snoozed and still within 15m of start)
        let shouldTrigger = (secondsUntilStart <= 60 && secondsUntilStart >= -60) ||
            (snoozedUntil[ev.id] != nil && ev.endDate > now)

        if shouldTrigger {
            alertedEventKeys.insert(ev.id)
            snoozedUntil.removeValue(forKey: ev.id)
            CalendarFullscreenAlertController.shared.show(event: ev)
        }
    }

    /// Concise menu bar suffix for next event starting within 2 hours or in progress
    func nextEventMenuBarSummary() -> String? {
        guard settings.menuBarTokens.contains(.nextEvent), let ev = nextEvent else { return nil }
        let now = Date()
        let diffSec = ev.startDate.timeIntervalSince(now)
        guard diffSec <= 2 * 3600 else { return nil }

        let shortTitle = ev.title.count > 12 ? String(ev.title.prefix(12)) + "…" : ev.title
        if diffSec <= 0 {
            let remMin = max(1, Int(ceil(ev.endDate.timeIntervalSince(now) / 60)))
            return "进行中 \(remMin)m · \(shortTitle)"
        } else {
            let minUntil = max(1, Int(ceil(diffSec / 60)))
            if minUntil >= 60 {
                let h = minUntil / 60
                let m = minUntil % 60
                return m > 0 ? "\(h)h\(m)m · \(shortTitle)" : "\(h)h · \(shortTitle)"
            }
            return "\(minUntil)m · \(shortTitle)"
        }
    }
}
