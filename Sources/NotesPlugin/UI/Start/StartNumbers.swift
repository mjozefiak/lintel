import Foundation
import LintelCore
import LintelKit

/// What the row of dictation numbers at the bottom of Start says (spec `2026-12-23-start-screen`, "Numbers"), made
/// once from the days a source answered: every sentence and bar is ready, so the view counts nothing. The formulas are
/// `ActivityNumbers`; the calendar and the language are arguments.
struct StartNumbers: Equatable, Sendable {
    /// How many days, today last, one read asks for: the store keeps 400, and a row of days may reach that far back.
    static let daysRead = 400

    /// One day of the wave.
    struct Bar: Equatable, Sendable, Identifiable {
        /// 0 is the oldest of the 30 days, 29 is today.
        let id: Int
        /// Its words as a share of the busiest of the 30 days; 0 is a day without words, drawn as a dot.
        let share: Double
        /// "1,240 words"
        let words: String
        /// "Monday, 23 November"
        let date: String
    }

    /// "4,320 words this week"
    let headline: String
    /// "117 a minute, 12 days in a row"; `nil` while neither is shown.
    let detail: String?
    /// The one sentence VoiceOver says for the whole wave.
    let spoken: String
    let bars: [Bar]

    /// `nil` when no word was dictated on any day the wave shows, so there is no row: never "0 words" over thirty dots.
    init?(days: [ActivityDay], today: CalendarDay, calendar: Calendar, locale: Locale) {
        let oldest = today.adding(days: 1 - ActivityNumbers.waveLength)
        guard days.contains(where: { $0.day >= oldest && $0.day <= today && $0.words > 0 }) else { return nil }
        let numbers = ActivityNumbers(days: days, today: today, calendar: calendar)
        headline = String(
            localized: "\(numbers.wordsThisWeek) words this week", locale: locale,
            comment: "Start, dictation numbers: words dictated since the week began")
        var parts: [String] = []
        if let pace = numbers.wordsPerMinute {
            parts.append(
                String(
                    localized: "\(pace) a minute", locale: locale,
                    comment: "Start, dictation numbers: words per recorded minute this week"))
        }
        if let row = numbers.daysInARow {
            parts.append(
                String(
                    localized: "\(row) days in a row", locale: locale,
                    comment: "Start, dictation numbers: days with dictated words, one after another"))
        }
        detail = parts.isEmpty ? nil : parts.joined(separator: ", ")
        let total = numbers.wave.reduce(0) { $0 + $1.words }
        spoken = String(
            localized: "Words dictated in the last 30 days: \(total)", locale: locale,
            comment: "Start, dictation numbers: what VoiceOver says for the chart of the last 30 days")

        // A stored day is a date of the Gregorian calendar, so its name is one too, whatever calendar the user has.
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let style = Date.FormatStyle(locale: locale, calendar: gregorian, timeZone: gregorian.timeZone)
            .weekday(.wide).day().month(.wide)
        let busiest = numbers.wave.map(\.words).max() ?? 0
        bars = numbers.wave.enumerated().map { index, day in
            let noon = gregorian.date(
                from: DateComponents(year: day.day.year, month: day.day.month, day: day.day.day, hour: 12))
            return Bar(
                id: index, share: busiest > 0 ? Double(day.words) / Double(busiest) : 0,
                words: String(
                    localized: "\(day.words) words", locale: locale,
                    comment: "Explorer row: the length of a dictation"),
                date: noon?.formatted(style).capitalizedFirst(locale: locale) ?? "")
        }
    }
}
