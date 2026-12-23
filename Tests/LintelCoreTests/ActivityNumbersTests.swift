import Foundation
import LintelKit
import Testing

@testable import LintelCore

/// The formulas of the dictation numbers (spec `2026-12-23-start-screen`, "Numbers").
@Suite struct ActivityNumbersTests {
    /// Wednesday.
    private let today = CalendarDay(year: 2026, month: 12, day: 23)

    private func calendar(firstWeekday: Int = 2) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = firstWeekday
        return calendar
    }

    private func day(_ back: Int, words: Int = 10, recordedMs: Int = 0) -> ActivityDay {
        ActivityDay(day: today.adding(days: -back), words: words, recordedMs: recordedMs)
    }

    private func numbers(_ days: [ActivityDay], firstWeekday: Int = 2) -> ActivityNumbers {
        ActivityNumbers(days: days, today: today, calendar: calendar(firstWeekday: firstWeekday))
    }

    @Test func datesStepOverMonthsYearsAndWeekdays() {
        #expect(
            CalendarDay(year: 2026, month: 12, day: 31).adding(days: 1) == CalendarDay(year: 2027, month: 1, day: 1))
        #expect(
            CalendarDay(year: 2028, month: 3, day: 1).adding(days: -1) == CalendarDay(year: 2028, month: 2, day: 29))
        #expect(today.weekday == 4)
    }

    @Test func theWeekStartsOnTheUsersFirstDay() {
        // Today, Monday the 21st, Sunday the 20th and Saturday the 19th.
        let days = [day(0, words: 1), day(2, words: 10), day(3, words: 100), day(4, words: 1000)]
        #expect(numbers(days, firstWeekday: 2).wordsThisWeek == 11)
        #expect(numbers(days, firstWeekday: 1).wordsThisWeek == 111)
        #expect(numbers(days, firstWeekday: 7).wordsThisWeek == 1111)
        // Today is the first day of the week.
        #expect(numbers(days, firstWeekday: 4).wordsThisWeek == 1)
    }

    /// Warsaw loses an hour on 2027-03-28 and gains one on 2026-10-25: dictations just after and just before
    /// midnight around those days still stand on consecutive dates.
    @Test(arguments: [
        ["2027-03-27T23:30:00+01:00", "2027-03-28T23:30:00+02:00", "2027-03-29T00:30:00+02:00"],
        ["2026-10-24T23:30:00+02:00", "2026-10-25T23:30:00+01:00", "2026-10-26T00:30:00+01:00"],
    ])
    func aShortAndALongDayDoNotBreakTheRow(moments: [String]) throws {
        let warsaw = try #require(TimeZone(identifier: "Europe/Warsaw"))
        let days = try moments.map { moment in
            let date = try #require(ISO8601DateFormatter().date(from: moment))
            return ActivityDay(day: CalendarDay(date, in: warsaw), words: 5, recordedMs: 0)
        }
        let last = try #require(days.last?.day)
        #expect(Set(days.map(\.day)).count == 3)
        #expect(ActivityNumbers(days: days, today: last, calendar: calendar()).daysInARow == 3)
    }

    @Test func anEmptyTodayKeepsTheRowOfYesterday() {
        #expect(numbers([day(1), day(2), day(3)]).daysInARow == 3)
        #expect(numbers([day(0), day(1), day(2), day(3)]).daysInARow == 4)
        // A day with no words ends the row, also when it has recorded time.
        #expect(numbers([day(0), day(1), day(2, words: 0, recordedMs: 5_000), day(3)]).daysInARow == 2)
        #expect(numbers([day(2), day(3)]).daysInARow == nil)
        #expect(numbers([day(0)]).daysInARow == nil)
        #expect(numbers([]).daysInARow == nil)
    }

    @Test func aDayThatIsStillTomorrowCountsNowhere() {
        let days = [day(-1, words: 500, recordedMs: 600_000), day(0, words: 20, recordedMs: 60_000), day(1, words: 30)]
        let numbers = numbers(days)
        #expect(numbers.wordsThisWeek == 50)
        #expect(numbers.wordsPerMinute == 50)
        #expect(numbers.daysInARow == 2)
        #expect(numbers.wave.last?.day == today)
        #expect(numbers.wave.map(\.words).reduce(0, +) == 50)
    }

    @Test func paceNeedsOneRecordedMinute() {
        #expect(numbers([]).wordsPerMinute == nil)
        #expect(numbers([day(0, words: 300, recordedMs: 59_999)]).wordsPerMinute == nil)
        #expect(numbers([day(0, words: 117, recordedMs: 60_000)]).wordsPerMinute == 117)
        // 100 words in 90 seconds, over two days of the week.
        let week = [day(0, words: 60, recordedMs: 45_000), day(1, words: 40, recordedMs: 45_000)]
        #expect(numbers(week).wordsPerMinute == 67)
        // Last week's time does not count.
        #expect(numbers([day(7, words: 200, recordedMs: 600_000)]).wordsPerMinute == nil)
    }

    @Test func theWaveHasThirtyDaysWithTodayLast() {
        let numbers = numbers([day(0, words: 1), day(29, words: 2), day(30, words: 4)])
        #expect(numbers.wave.count == 30)
        #expect(numbers.wave.first == day(29, words: 2))
        #expect(numbers.wave.last == day(0, words: 1))
        #expect(numbers.wave.map(\.words).reduce(0, +) == 3)
        #expect(numbers.wave.map(\.day) == numbers.wave.map(\.day).sorted())
        #expect(Set(numbers.wave.map(\.day)).count == 30)
    }
}
