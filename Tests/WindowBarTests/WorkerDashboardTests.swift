import Foundation
import XCTest
@testable import WindowBar

final class WorkerDashboardTests: XCTestCase {

    private var utcCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return cal
    }

    private func makeDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 10, _ minute: Int = 0) -> Date {
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = 0
        return utcCalendar.date(from: comps)!
    }

    func testOffWorkCountdownDuringWorkHours() {
        var cfg = WorkerDashboardConfig()
        cfg.workStartMinutes = 9 * 60
        cfg.workEndMinutes = 18 * 60
        cfg.workSchedule = .fiveDay
        cfg.useHolidayCalendar = false

        // 2026-06-15 is Monday
        let now = makeDate(2026, 6, 15, 13, 30)
        let status = WorkerDashboardCalculator.offWorkStatus(now: now, config: cfg, calendar: utcCalendar)
        if case let .working(remaining, progress) = status {
            XCTAssertEqual(remaining, 4.5 * 3600, accuracy: 1)
            XCTAssertEqual(progress, 0.5, accuracy: 0.001)
        } else {
            XCTFail("Expected working status, got \(status)")
        }
    }

    func testHolidayLinkageStatutoryHolidayAndMakeupWorkday() {
        var cfg = WorkerDashboardConfig()
        cfg.workSchedule = .fiveDay
        cfg.useHolidayCalendar = true

        // 2026-05-01 (Friday) is Labor Day off; 2026-05-09 (Saturday) is makeup workday
        let holidays: [String: HolidayInfo] = [
            "2026-05-01": HolidayInfo(name: "劳动节", isOffDay: true),
            "2026-05-09": HolidayInfo(name: "劳动节", isOffDay: false),
        ]

        let holidayDate = makeDate(2026, 5, 1, 11, 0)
        XCTAssertEqual(
            WorkerDashboardCalculator.offWorkStatus(now: holidayDate, config: cfg, holidays: holidays, calendar: utcCalendar),
            .restDay(holidayName: "劳动节")
        )

        let makeupDate = makeDate(2026, 5, 9, 10, 0)
        XCTAssertTrue(WorkerDashboardCalculator.isAdjustedWorkday(date: makeupDate, config: cfg, holidays: holidays, calendar: utcCalendar))
        if case .working = WorkerDashboardCalculator.offWorkStatus(now: makeupDate, config: cfg, holidays: holidays, calendar: utcCalendar) {
            // Expected working on makeup Saturday
        } else {
            XCTFail("Expected working status on statutory makeup workday")
        }

        // Day before Labor Day (2026-04-30 Thursday 10:00) should count down to 18:00 for Labor Day
        let eve = makeDate(2026, 4, 30, 10, 0)
        let restStatus = WorkerDashboardCalculator.restDayStatus(now: eve, config: cfg, holidays: holidays, calendar: utcCalendar)
        if case let .upcoming(remaining, name) = restStatus {
            XCTAssertEqual(name, "劳动节")
            XCTAssertEqual(remaining, 8 * 3600, accuracy: 1)
        } else {
            XCTFail("Expected upcoming Labor Day rest status, got \(restStatus)")
        }
    }

    func testPaydayClampingAndHolidayShiftBack() {
        var cfg = WorkerDashboardConfig()
        cfg.paydayDay = 1
        cfg.paydayShiftWeekend = true
        cfg.useHolidayCalendar = true

        // 2026-05-01 is Friday (Labor Day off) -> shifts back to 2026-04-30 (Thursday)
        let holidays: [String: HolidayInfo] = [
            "2026-05-01": HolidayInfo(name: "劳动节", isOffDay: true),
        ]
        let effective = WorkerDashboardCalculator.effectivePayday(
            year: 2026, month: 5, config: cfg, holidays: holidays, calendar: utcCalendar
        )
        XCTAssertEqual(
            effective.map { WorkerDashboardCalculator.isoDateString($0, calendar: utcCalendar) },
            "2026-04-30"
        )
    }

    func testProgressiveFormatting() {
        XCTAssertEqual(WorkerDashboardCalculator.formatProgressiveCountdown(5 * 24 * 3600), "5D")
        XCTAssertEqual(WorkerDashboardCalculator.formatProgressiveCountdown(38 * 3600), "1D14H")
        XCTAssertEqual(WorkerDashboardCalculator.formatProgressiveCountdown(7 * 3600 + 25 * 60), "7H25")
        XCTAssertEqual(WorkerDashboardCalculator.formatProgressiveCountdown(42 * 60 + 15), "42:15")
    }

    func testSedentarySleepResetAndNonWorkingHibernation() {
        let suiteName = "WorkerDashboardTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tracker = SedentaryTracker(store: defaults, calendar: utcCalendar, observeWorkspace: false)
        let t0 = makeDate(2026, 6, 15, 10, 0)
        tracker.reset(now: t0, showConfirmation: false)

        let tOverdue = t0.addingTimeInterval(46 * 60)
        let snapOverdue = tracker.snapshot(now: tOverdue, isWorkingHours: true, thresholdMinutes: 45, playSound: false)
        XCTAssertTrue(snapOverdue.isOverdue)
        XCTAssertTrue(snapOverdue.isActive)

        // Away for 6 minutes resets timer
        tracker.recordSleep(at: tOverdue)
        let tWake = tOverdue.addingTimeInterval(6 * 60)
        tracker.recordWake(at: tWake)
        let snapAfterWake = tracker.snapshot(now: tWake.addingTimeInterval(30), isWorkingHours: true, thresholdMinutes: 45, playSound: false)
        XCTAssertFalse(snapAfterWake.isOverdue)
        XCTAssertLessThan(snapAfterWake.elapsed, 60)

        // Outside working hours hibernates
        let snapOff = tracker.snapshot(now: tWake.addingTimeInterval(3600), isWorkingHours: false, thresholdMinutes: 45, playSound: false)
        XCTAssertFalse(snapOff.isActive)
        XCTAssertFalse(snapOff.isOverdue)
    }
}
