import Foundation
import LintelKit

/// One Gregorian calendar day, the unit `ActionDateResolver` works in. A calendar day has no time zone, so a due date
/// never moves to the day before in another one (`ActionDate.day`). Arithmetic is the civil-calendar algorithm, so the
/// resolver is pure and deterministic; the caller converts the meeting's `Date` once with its own time zone.
struct ActionDay: Hashable, Comparable, Sendable {
    var year: Int
    var month: Int
    var day: Int

    init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    /// A valid Gregorian day, or `nil` for a date such as 30 February.
    static func valid(year: Int, month: Int, day: Int) -> ActionDay? {
        guard (1...12).contains(month), (1...31).contains(day) else { return nil }
        let candidate = ActionDay(year: year, month: month, day: day)
        guard day <= candidate.daysInMonth else { return nil }
        return candidate
    }

    /// The day of a `Date` in the given time zone (the meeting's starts at a moment, its cards name its local day).
    static func day(of date: Date, timeZone: TimeZone) -> ActionDay {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return ActionDay(year: parts.year ?? 1970, month: parts.month ?? 1, day: parts.day ?? 1)
    }

    /// The contract's representation of this day.
    var actionDate: ActionDate { .day(year: year, month: month, day: day) }

    var daysInMonth: Int {
        switch month {
        case 2: return isLeapYear ? 29 : 28
        case 4, 6, 9, 11: return 30
        default: return 31
        }
    }

    private var isLeapYear: Bool { year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) }

    /// Days since 1970-01-01 (the civil algorithm; negative before it).
    var serial: Int {
        var year = self.year
        if month <= 2 { year -= 1 }
        let era = (year >= 0 ? year : year - 399) / 400
        let yearOfEra = year - era * 400
        let monthPrime = (month + 9) % 12
        let dayOfYear = (153 * monthPrime + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }

    init(serial: Int) {
        let shifted = serial + 719_468
        let era = (shifted >= 0 ? shifted : shifted - 146_096) / 146_097
        let dayOfEra = shifted - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let year = yearOfEra + era * 400
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let monthPrime = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * monthPrime + 2) / 5 + 1
        let month = monthPrime < 10 ? monthPrime + 3 : monthPrime - 9
        self.year = year + (month <= 2 ? 1 : 0)
        self.month = month
        self.day = day
    }

    func adding(days: Int) -> ActionDay { ActionDay(serial: serial + days) }

    /// Monday is 0, Sunday is 6, as Python's `date.weekday()`.
    var weekday: Int {
        let value = (serial + 3) % 7
        return value >= 0 ? value : value + 7
    }

    static func < (lhs: ActionDay, rhs: ActionDay) -> Bool { lhs.serial < rhs.serial }
}

/// Resolves Polish and English date phrases against the meeting's day. A direct port of `scripts/actions-eval/dates.py`:
/// `resolve` returns the set of days the phrase can mean, and an empty set means no date expression was found.
/// Ambiguous phrases give every reading (`next Friday` -> two Fridays, `do końca tygodnia` -> Friday and Sunday), so the
/// guard only refuses a date no reading allows; the card leaves the field empty for the user when there is more than
/// one reading. Pure: the day comes in, no clock, locale or time zone is read.
struct ActionDateResolver: Sendable {
    let meetingDay: ActionDay

    init(meetingDay: ActionDay) {
        self.meetingDay = meetingDay
    }

    init(meetingDate: Date, timeZone: TimeZone) {
        meetingDay = ActionDay.day(of: meetingDate, timeZone: timeZone)
    }

    private static let plWeekdays = [
        "poniedzial(?:ek|ku|kowe|kowy|kowego|kowym)",
        "wtor(?:ek|ku|kowe|kowy|kowego|kowym)",
        "srod(?:a|e|y|zie|owe|owy|owego|owym)",
        "czwart(?:ek|ku|kowe|kowy|kowego|kowym)",
        "piat(?:ek|ku|kowe|kowy|kowego|kowym)",
        "sobot(?:a|e|y|nie|nia)",
        "niedziel(?:a|e|i)",
    ]
    private static let enWeekdays = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]
    private static let plMonthStems = [
        "stycz", "lut", "mar", "kwie", "maj", "czerw", "lip", "sierp", "wrze", "pazdz", "listopad", "grud",
    ]
    private static let plMonthPattern =
        "(stycznia|styczen|lutego|luty|marca|marzec|kwietnia|kwiecien|maja|maj|czerwca|czerwiec|lipca|lipiec|"
        + "sierpnia|sierpien|wrzesnia|wrzesien|pazdziernika|pazdziernik|listopada|listopad|grudnia|grudzien)"
    private static let enMonths = [
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october",
        "november", "december",
    ]
    private static let enMonthPattern = "(" + enMonths.joined(separator: "|") + ")"
    private static let nextPattern = "(?:przyszl\\w*|nastepn\\w*|next|kolejn\\w*)"

    private static func monthIndex(_ word: String) -> Int? {
        let folded = word.lowercased()
        if let index = enMonths.firstIndex(of: folded) { return index + 1 }
        if let index = plMonthStems.firstIndex(where: { folded.hasPrefix($0) }) { return index + 1 }
        return nil
    }

    /// The nearest such date not long before the meeting (a December date said in November is this year).
    private func year(for month: Int, day: Int, base: ActionDay) -> ActionDay? {
        for year in [base.year, base.year + 1] {
            guard let candidate = ActionDay.valid(year: year, month: month, day: day) else { continue }
            if candidate >= base.adding(days: -31) { return candidate }
        }
        return nil
    }

    /// The next such weekday, strictly after the base (`do piątku` on a Wednesday is this Friday).
    private static func nextWeekday(base: ActionDay, weekday: Int) -> ActionDay {
        var delta = (weekday - base.weekday) % 7
        if delta <= 0 { delta += 7 }
        return base.adding(days: delta)
    }

    private static func numericDay(_ word: String) -> Int? {
        guard let match = ActionRegex.fullMatch("(\\d{1,2})(st|nd|rd|th)?", word), match.count > 1,
            let day = match[1].flatMap(Int.init)
        else { return nil }
        return day
    }

    func resolve(_ phrase: String) -> Set<ActionDay> {
        let text = " " + ActionText.fold(phrase) + " "
        var out: Set<ActionDay> = []

        func day(_ offset: Int) {
            out.insert(meetingDay.adding(days: offset))
        }

        if ActionRegex.contains(" (pojutrze|day after tomorrow) ", in: text) {
            day(2)
        } else if ActionRegex.contains(" (jutro|jutra|jutrze|tomorrow) ", in: text) {
            day(1)
        }
        if ActionRegex.contains(
            " (dzis|dzisiaj|dzisiejsz\\w*|wieczorem|today|tonight|end of (the )?day|eod|this evening) ", in: text)
        {
            day(0)
        }
        if ActionRegex.contains(" (za tydzien|in a week|a week from now|in one week) ", in: text) {
            day(7)
        }
        if ActionRegex.contains(" (za dwa tygodnie|in two weeks|in 2 weeks|za 2 tygodnie) ", in: text) {
            day(14)
        }
        if ActionRegex.contains(" (do )?konc\\w* (tego )?tygodnia | end of (the |this )?week ", in: text) {
            let friday = meetingDay.adding(days: ((4 - meetingDay.weekday) % 7 + 7) % 7)
            out.insert(friday)
            out.insert(friday.adding(days: 2))
        }
        if ActionRegex.contains(" (do )?konc\\w* (tego )?miesiaca | end of (the |this )?month ", in: text) {
            out.insert(ActionDay(year: meetingDay.year, month: meetingDay.month, day: meetingDay.daysInMonth))
        }

        let weekWindows = [
            (1, "za tydzien|in a week|in one week|a week from now"),
            (2, "za dwa tygodnie|za 2 tygodnie|in two weeks|in 2 weeks|two weeks from now"),
        ]
        let weekdayPatterns = Self.plWeekdays + Self.enWeekdays
        for (weeks, words) in weekWindows {
            for (index, pattern) in weekdayPatterns.enumerated() {
                guard ActionRegex.contains(" (?:\(words)) (?:\\w+ )?(?:\(pattern)) ", in: text) else { continue }
                let later = meetingDay.adding(days: 7 * weeks)
                out.insert(later.adding(days: (index % 7) - later.weekday))
            }
        }

        for (index, pattern) in weekdayPatterns.enumerated() {
            let weekday = index % 7
            let regex = " (\(Self.nextPattern) )?(?:\\w+ )?(?:\(pattern)) "
            for match in ActionRegex.allMatches(regex, in: text) {
                let first = Self.nextWeekday(base: meetingDay, weekday: weekday)
                out.insert(first)
                if (match.count > 1 && match[1] != nil)
                    || ActionRegex.contains("(w przyszlym tygodniu|next week)", in: text)
                {
                    out.insert(first.adding(days: 7))
                }
            }
        }

        // 3 grudnia / trzeciego grudnia / 3.12 / December 1st / 1 December / December first
        for match in ActionRegex.allMatches(" (\\d{1,2}) " + Self.plMonthPattern + " ", in: text) {
            guard match.count > 2, let dayText = match[1], let day = Int(dayText), let monthText = match[2],
                let month = Self.monthIndex(monthText), let date = year(for: month, day: day, base: meetingDay)
            else { continue }
            out.insert(date)
        }
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        for (index, word) in words.enumerated() {
            guard let month = Self.monthIndex(word),
                ActionRegex.fullMatch(Self.plMonthPattern, word) != nil
                    || ActionRegex.fullMatch(Self.enMonthPattern, word) != nil
            else { continue }
            var candidates: [Int?] = []
            for size in [2, 1] {
                let before = Array(words[max(0, index - size)..<index])
                if before.count == size { candidates.append(ActionText.ordinalValue(before)) }
                let after = Array(words[(index + 1)..<min(words.count, index + 1 + size)])
                if after.count == size { candidates.append(ActionText.ordinalValue(after)) }
            }
            if index + 1 < words.count, let day = Self.numericDay(words[index + 1]) { candidates.append(day) }
            if index > 0, let day = Self.numericDay(words[index - 1]) { candidates.append(day) }
            for candidate in candidates {
                guard let day = candidate, day != 0 else { continue }
                if let date = year(for: month, day: day, base: meetingDay) {
                    out.insert(date)
                    break
                }
            }
        }
        for match in ActionRegex.allMatches(" (\\d{1,2})\\.(\\d{1,2})(?:\\.(\\d{4}))? ", in: text) {
            guard match.count > 2, let dayText = match[1], let day = Int(dayText), let monthText = match[2],
                let month = Int(monthText)
            else { continue }
            let date: ActionDay?
            if match.count > 3, let yearText = match[3], let year = Int(yearText) {
                date = ActionDay.valid(year: year, month: month, day: day)
            } else {
                date = year(for: month, day: day, base: meetingDay)
            }
            if let date { out.insert(date) }
        }
        for match in ActionRegex.allMatches(" (\\d{4})-(\\d{2})-(\\d{2}) ", in: text) {
            guard match.count > 3, let yearText = match[1], let year = Int(yearText), let monthText = match[2],
                let month = Int(monthText), let dayText = match[3], let day = Int(dayText),
                let date = ActionDay.valid(year: year, month: month, day: day)
            else { continue }
            out.insert(date)
        }
        return out
    }
}
