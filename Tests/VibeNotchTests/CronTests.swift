import Foundation
import Testing
@testable import VibeNotch

/// Five-field cron: the next run, and the common forms in words.
@Suite struct CronTests {
    let cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return c
    }()

    func date(_ y: Int, _ mo: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0) -> Date {
        cal.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
    }
    func next(_ cron: String, after: Date) -> Date? { Cron(cron)?.next(after: after, calendar: cal) }

    @Test func daily() {
        #expect(next("40 14 * * *", after: date(2026, 11, 28, 14, 39)) == date(2026, 11, 28, 14, 40))
        #expect(next("40 14 * * *", after: date(2026, 11, 28, 14, 40)) == date(2026, 11, 29, 14, 40))   // strictly after
    }

    @Test func weekdays() {
        // Saturday 28 Nov 2026: the next weekday run is Monday.
        #expect(next("0 9 * * 1-5", after: date(2026, 11, 28, 10)) == date(2026, 11, 30, 9, 0))
    }

    @Test func sundayIsZeroOrSeven() {
        #expect(next("0 9 * * 0", after: date(2026, 11, 28)) == date(2026, 11, 29, 9, 0))
        #expect(next("0 9 * * 7", after: date(2026, 11, 28)) == date(2026, 11, 29, 9, 0))
        #expect(Cron("0 9 * * 7")?.weekdays == [0])
    }

    @Test func hourlyAndSteps() {
        #expect(next("15 * * * *", after: date(2026, 11, 28, 10, 20)) == date(2026, 11, 28, 11, 15))
        #expect(next("*/15 * * * *", after: date(2026, 11, 28, 10, 20)) == date(2026, 11, 28, 10, 30))
        #expect(Cron("0-30/10 * * * *")?.minutes == [0, 10, 20, 30])
        #expect(Cron("5/20 * * * *")?.minutes == [5, 25, 45])
    }

    @Test func listsAndRanges() {
        #expect(Cron("0 9,13,17 * * *")?.hours == [9, 13, 17])
        #expect(Cron("0 9-11 * * *")?.hours == [9, 10, 11])
        #expect(next("0 9,17 * * *", after: date(2026, 11, 28, 10)) == date(2026, 11, 28, 17, 0))
    }

    @Test func dayOfMonthOrDayOfWeek() {
        // Both restricted: the 1st of the month or any Monday, whichever comes first.
        #expect(next("0 9 1 * 1", after: date(2026, 11, 28)) == date(2026, 11, 30, 9, 0))      // Monday the 30th
        #expect(next("0 9 1 * 1", after: date(2026, 11, 30, 10)) == date(2026, 12, 1, 9, 0))  // then the 1st
        // Only the day of month restricted: weekdays do not count.
        #expect(next("0 9 1 * *", after: date(2026, 11, 28)) == date(2026, 12, 1, 9, 0))
    }

    @Test func overMonthAndYear() {
        #expect(next("0 9 1 * *", after: date(2026, 12, 15)) == date(2027, 1, 1, 9, 0))
        #expect(next("0 0 29 2 *", after: date(2026, 3, 1)) == date(2028, 2, 29, 0, 0))
    }

    @Test func badExpressions() {
        for bad in ["", "* * * *", "60 * * * *", "* 24 * * *", "* * 0 * *", "* * * 13 *", "* * * * 8", "*/0 * * * *", "a * * * *", "5-1 * * * *"] {
            #expect(Cron(bad) == nil, "\(bad)")
        }
    }

    @Test func inWords() {
        let ru = L.isRussian
        #expect(Cron("40 14 * * *")?.text == (ru ? "Ежедневно в " : "Daily at ") + Fmt.clock(14, 40))
        #expect(Cron("0 9 * * 1-5")?.text == (ru ? "По будням в " : "Weekdays at ") + Fmt.clock(9, 0))
        #expect(Cron("0 9 * * 1")?.text == (ru ? "По понедельникам в " : "Mondays at ") + Fmt.clock(9, 0))
        #expect(Cron("15 * * * *")?.text == (ru ? "Каждый час в :15" : "Hourly at :15"))
        #expect(Cron("*/15 * * * *")?.text == (ru ? "Каждые 15 минут" : "Every 15 minutes"))
        #expect(Cron("0 9 1 * *")?.text == (ru ? "Ежемесячно, 1-го в " : "Monthly on day 1 at ") + Fmt.clock(9, 0))
        // Anything else: no words, only the next run.
        #expect(Cron("0 9 1 * 1")?.text == nil)
        #expect(Cron("0 9,17 * * *")?.text == nil)
        #expect(Cron("0 9 * 6 *")?.text == nil)
    }
}
