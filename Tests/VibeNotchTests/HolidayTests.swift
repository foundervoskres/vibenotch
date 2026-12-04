import Foundation
import Testing
@testable import VibeNotch

/// The mascot's hat is worn on its days only: New Year from December to 7 January, Halloween its last week.
struct HolidayTests {
    private func day(_ m: Int, _ d: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: 2026, month: m, day: d, hour: 12))!
    }

    @Test func hatsOnTheirDaysOnly() {
        #expect(Holiday.at(day(12, 1)) == .newYear)
        #expect(Holiday.at(day(1, 7)) == .newYear)
        #expect(Holiday.at(day(1, 8)) == nil)
        #expect(Holiday.at(day(10, 24)) == nil)
        #expect(Holiday.at(day(10, 31)) == .halloween)
        #expect(Holiday.at(day(6, 15)) == nil)
    }
}
