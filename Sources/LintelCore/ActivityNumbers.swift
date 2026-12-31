import Foundation
import LintelKit

extension CalendarDay {
    /// Dates are counted on the Gregorian calendar in UTC, where every day has 24 hours: a clock change or a time zone
    /// never moves a stored day.
    private static var reckoning: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }

    /// The day `date` falls on in `timeZone`, on the Gregorian calendar.
    public init(_ date: Date, in timeZone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        self.init(year: parts.year ?? 1970, month: parts.month ?? 1, day: parts.day ?? 1)
    }

    private var noon: Date {
        Self.reckoning.date(from: DateComponents(year: year, month: month, day: day, hour: 12)) ?? .distantPast
    }

    /// The day `days` later, or earlier when negative.
    public func adding(days: Int) -> CalendarDay {
        CalendarDay(noon.addingTimeInterval(TimeInterval(days) * 86_400), in: .gmt)
    }

    /// 1 is Sunday, 7 is Saturday, as `Calendar.firstWeekday` counts.
    public var weekday: Int { Self.reckoning.component(.weekday, from: noon) }
}

/// The dictation numbers of Start (spec `2026-12-23-start-screen`, "Numbers"): words this week, pace, days in a row
/// and the wave. Pure: the days, today and the calendar are arguments. A stored day after `today` (after a flight
/// west) counts nowhere until it comes.
public struct ActivityNumbers: Sendable, Equatable {
    public static let waveLength = 30
    /// Pace is shown from this much recorded time in the week.
    static let paceMinimumMs = 60_000
    /// Days in a row are shown from this many.
    static let shownRow = 2

    public let wordsThisWeek: Int
    /// Words per recorded minute this week; `nil` below one recorded minute.
    public let wordsPerMinute: Int?
    /// Days with at least one word up to today, or up to yesterday while today has none; `nil` below two.
    public let daysInARow: Int?
    /// The last 30 days, today last; a day without words is there with zero.
    public let wave: [ActivityDay]

    /// `calendar` only decides which weekday starts the week.
    public init(days: [ActivityDay], today: CalendarDay, calendar: Calendar) {
        var byDay: [CalendarDay: ActivityDay] = [:]
        for day in days where day.day <= today { byDay[day.day] = day }

        let weekStart = today.adding(days: -((today.weekday - calendar.firstWeekday + 7) % 7))
        let week = byDay.values.filter { $0.day >= weekStart }
        let words = week.reduce(0) { $0 + $1.words }
        let recordedMs = week.reduce(0) { $0 + $1.recordedMs }
        wordsThisWeek = words
        wordsPerMinute =
            recordedMs >= Self.paceMinimumMs ? Int((Double(words) * 60_000 / Double(recordedMs)).rounded()) : nil

        var day = (byDay[today]?.words ?? 0) > 0 ? today : today.adding(days: -1)
        var row = 0
        while (byDay[day]?.words ?? 0) > 0 {
            row += 1
            day = day.adding(days: -1)
        }
        daysInARow = row >= Self.shownRow ? row : nil

        wave = (0..<Self.waveLength).reversed().map { back in
            let day = today.adding(days: -back)
            return byDay[day] ?? ActivityDay(day: day, words: 0, recordedMs: 0)
        }
    }
}
