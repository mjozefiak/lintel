import Foundation
import LintelKit

/// One Gregorian calendar day, the unit `ActionDateResolver` works in. A calendar day has no time zone, so a due date
/// never moves to the day before in another one (`ActionDate.day`). Arithmetic is the civil-calendar algorithm, so the
/// resolver is pure and deterministic; the caller converts the meeting's `Date` once with its own time zone.
struct ActionDay: Hashable, Comparable, Sendable {
    let year: Int
    let month: Int
    let day: Int

    /// A day of the Gregorian calendar in the years 1–9999 (Python's `datetime.date`), or `nil` for a date such as
    /// 30 February. Every `ActionDay` is a real day.
    init?(year: Int, month: Int, day: Int) {
        guard (1...9999).contains(year), (1...12).contains(month),
            (1...Self.daysIn(month: month, year: year)).contains(day)
        else { return nil }
        self.year = year
        self.month = month
        self.day = day
    }

    /// The day of a `Date` in the given time zone (the meeting's starts at a moment, its cards name its local day).
    static func day(of date: Date, timeZone: TimeZone) -> ActionDay {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return ActionDay(year: parts.year ?? 0, month: parts.month ?? 0, day: parts.day ?? 0) ?? ActionDay(serial: 0)
    }

    /// The contract's representation of this day.
    var actionDate: ActionDate { .day(year: year, month: month, day: day) }

    var daysInMonth: Int { Self.daysIn(month: month, year: year) }

    private static func daysIn(month: Int, year: Int) -> Int {
        switch month {
        case 2: year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) ? 29 : 28
        case 4, 6, 9, 11: 30
        default: 31
        }
    }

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

    /// The serials of 0001-01-01 and 9999-12-31.
    private static let serials = -719_162...2_932_896

    /// A serial outside the years 1–9999 becomes the nearest day inside them.
    init(serial: Int) {
        let shifted = min(max(serial, Self.serials.lowerBound), Self.serials.upperBound) + 719_468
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
/// Ambiguous phrases give every reading (`next Friday` -> two Fridays, `do końca tygodnia` -> Friday and Sunday), and
/// the guard leaves the field empty for the user when there is more than one (spec rule 6). `clock` reads the time of a
/// phrase in the same way. Pure: the day comes in, no clock, locale or time zone is read.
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
            guard let candidate = ActionDay(year: year, month: month, day: day) else { continue }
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
        var out: Set<ActionDay> = []
        // Folding turns the hyphens of an ISO date into spaces, so it is read first.
        let isoDate = "(?<![\\d-])(\\d{4})-(\\d{2})-(\\d{2})(?![\\d-])"
        for match in ActionRegex.allMatches(isoDate, in: phrase) {
            let fields = match.dropFirst().compactMap { $0.flatMap { Int(ActionText.fold($0)) } }
            if fields.count == 3, let date = ActionDay(year: fields[0], month: fields[1], day: fields[2]) {
                out.insert(date)
            }
        }
        let text = " " + ActionText.fold(ActionRegex.replacing(isoDate, in: phrase, with: " ")) + " "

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
            out.insert(meetingDay.adding(days: meetingDay.daysInMonth - meetingDay.day))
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

        let saysNextWeek = ActionRegex.contains("(w przyszlym tygodniu|next week)", in: text)
        for (index, pattern) in weekdayPatterns.enumerated() {
            let weekday = index % 7
            let regex = " (\(Self.nextPattern) )?(?:\\w+ )?(?:\(pattern)) "
            for match in ActionRegex.allMatches(regex, in: text) {
                let first = Self.nextWeekday(base: meetingDay, weekday: weekday)
                out.insert(first)
                if saysNextWeek || (match.count > 1 && match[1] != nil) {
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
                date = ActionDay(year: year, month: month, day: day)
            } else {
                date = year(for: month, day: day, base: meetingDay)
            }
            if let date { out.insert(date) }
        }
        return out
    }

    /// Words that change the meaning of a date phrase beside them ("przyszły", "za dwa tygodnie", a month name), and
    /// the small words between them. A phrase is read together with these neighbours, so that "wtorek" cut out of "w
    /// przyszły wtorek" keeps both of its readings.
    static func belongsToDate(_ word: String) -> Bool {
        dateWords.contains(word) || monthIndexOfWord(word) != nil || ActionText.ordinalValue([word]) != nil
            || ActionRegex.fullMatch(
                nextPattern
                    + "|najblizsz\\w*|konc\\w*|tygodni\\w*|miesiac\\w*|\\d{1,4}(?:st|nd|rd|th)?|\\d{1,2}\\.\\d{1,2}",
                word) != nil
    }

    private static let dateWords: Set<String> = [
        "za", "w", "we", "na", "do", "ten", "ta", "te", "tego", "tym", "tydzien", "jeden", "dwa", "trzy", "cztery",
        "in",
        "from", "now", "on", "of", "by", "the", "this", "a", "one", "two", "three", "four", "week", "weeks", "end",
        "month",
        "day", "after",
    ]

    private static func monthIndexOfWord(_ word: String) -> Int? {
        guard ActionRegex.fullMatch(plMonthPattern + "|" + enMonthPattern, word) != nil else { return nil }
        return monthIndex(word)
    }
}

// MARK: - Clock times

extension ActionDateResolver {
    /// `HH:MM` as minutes after midnight, `nil` for anything a 24-hour clock does not show.
    static func minutes(_ time: String) -> Int? {
        guard let match = ActionRegex.fullMatch("(\\d{1,2}):(\\d{2})", ActionText.fold(time)), match.count > 2,
            let hour = match[1].flatMap(Int.init), let minute = match[2].flatMap(Int.init), hour < 24, minute < 60
        else { return nil }
        return hour * 60 + minute
    }

    static func time(_ minutes: Int) -> String {
        let hour = minutes / 60 % 24
        let minute = minutes % 60
        return "\(hour < 10 ? "0" : "")\(hour):\(minute < 10 ? "0" : "")\(minute)"
    }

    /// The clock time a phrase says, in minutes after midnight: one whole expression ("o czternastej", "wpół do
    /// trzeciej", "at ten thirty", "14:30", "3 pm"). Two values, twelve hours apart, when it names the position of the
    /// hands but not the half of the day ("o trzeciej"); none for no time, for several, and for one no clock shows
    /// ("25:00"). The start of a range ("od dziewiątej do dwunastej") is its time. A word that only shares a stem with
    /// an hour ("piątek") is not one.
    static func clock(_ phrase: String) -> Set<Int> {
        var words = ActionText.tokens(phrase)
        // "3pm" and "p.m." as separate, whole words.
        words = words.flatMap { word -> [String] in
            guard let match = ActionRegex.fullMatch("(\\d{1,2}(?:[:.]\\d{2})?)(am|pm|h)", word), match.count > 2,
                let time = match[1], let half = match[2]
            else { return [word] }
            return [time, half]
        }
        var joined: [String] = []
        for word in words {
            if word == "m", let last = joined.last, last == "a" || last == "p" {
                joined[joined.count - 1] = last + "m"
            } else {
                joined.append(word)
            }
        }
        words = joined

        var said: [Mention] = []
        var index = 0
        while index < words.count {
            guard let mention = mention(in: words, at: index) else {
                index += 1
                continue
            }
            guard mention.isValid else { return [] }
            said.append(mention)
            index = max(mention.end, index + 1)
        }
        guard let first = said.first else { return [] }
        var readings = said.reduce(first.readings) { $0.intersection($1.readings) }
        if readings.isEmpty {
            // A range starts with "od"/"from"/"between" and joins two times with one word.
            let isRange =
                said.count == 2 && first.start > 0 && rangeStarts.contains(words[first.start - 1])
                && said[1].start == first.end + 1 && rangeJoins.contains(words[first.end])
            guard isRange else { return [] }
            readings = first.readings
        }
        guard readings.count == 2 else { return readings }
        let text = " " + words.joined(separator: " ") + " "
        let isMorning = ActionRegex.contains(" (rano|przed poludniem|am|morning) ", in: text)
        let isAfternoon = ActionRegex.contains(" (po poludniu|popoludni\\w*|pm|afternoon) ", in: text)
        // "Twelve in the evening" is midnight to some; it stays open.
        let isEvening =
            ActionRegex.contains(" (wieczor\\w*|evening|tonight) ", in: text) && !readings.contains { $0 < 60 }
        if isMorning != (isAfternoon || isEvening) { readings = readings.filter { ($0 < 720) == isMorning } }
        return readings
    }

    /// Words that belong to a clock time beside them: the minutes, "wpół do", the part of the day, the other end of a
    /// range. A phrase is read together with these neighbours.
    static func belongsToClock(_ word: String) -> Bool {
        clockWords.contains(word) || minuteValue([word], at: 0) != nil || polishHour([word], at: 0) != nil
            || ActionRegex.fullMatch(
                "\\d{1,2}(?:[:.]\\d{2})?(?:am|pm|h)?|kwadrans\\w*|minut\\w*|wieczor\\w*|poludni\\w*|popoludni\\w*", word
            ) != nil
    }

    private static let clockWords: Set<String> = [
        "wpol", "pol", "do", "za", "po", "przed", "o", "na", "od", "miedzy", "a", "i", "rano", "half", "quarter",
        "past",
        "to", "from", "between", "and", "at", "am", "pm", "p", "m", "clock", "oclock", "in", "the", "morning",
        "afternoon",
        "evening", "tonight", "noon", "midday",
    ]
    private static let rangeStarts: Set<String> = ["od", "from", "between", "miedzy", "pomiedzy"]
    private static let rangeJoins: Set<String> = ["do", "to", "a", "and", "till", "until"]
    /// A bare number or an English number word is an hour only after one of these, or before "o'clock", "am" or "pm".
    private static let hourCues: Set<String> = [
        "o", "na", "od", "do", "po", "przed", "okolo", "kolo", "godzina", "godzinie", "godzine", "godziny", "godz",
        "at",
        "by", "from", "around", "about", "before", "after", "till", "until", "between", "miedzy", "pomiedzy",
    ]

    private struct Mention {
        var minutes = 0
        /// The hour is said on a 24-hour clock (13–23, "09:00", noon).
        var is24Hour = false
        var start: Int
        var end: Int
        var isValid = true

        var readings: Set<Int> { is24Hour ? [minutes] : [minutes % 720, minutes % 720 + 720] }
    }

    private static func mention(in words: [String], at index: Int) -> Mention? {
        func word(_ offset: Int) -> String { words.indices.contains(index + offset) ? words[index + offset] : "" }
        /// A time before or after the full hour: "wpół do trzeciej" is 2:30.
        func relative(_ offset: Int, _ minutes: Int) -> Mention? {
            guard let (hour, end) = hour(in: words, at: index + offset) else { return nil }
            guard (0...24).contains(hour) else { return Mention(start: index, end: end, isValid: false) }
            let total = hour * 60 + minutes
            return Mention(
                minutes: (total + 1440) % (hour > 12 ? 1440 : 720), is24Hour: hour > 12, start: index, end: end)
        }

        switch word(0) {
        case "wpol", "pol":
            if word(1) == "do" { return relative(2, -30) }
        case "half":
            if word(1) == "past" { return relative(2, 30) }
        case "kwadrans", "quarter":
            if ["po", "past", "after"].contains(word(1)) { return relative(2, 15) }
            if ["do", "to"].contains(word(1)) { return relative(2, -15) }
        case "za":
            if word(1) == "kwadrans" { return relative(2, -15) }
            if let minute = minuteValue(words, at: index + 1), minute.value < 30 {
                let after = word(minute.end - index).hasPrefix("minut") ? 1 : 0
                return relative(minute.end - index + after, -minute.value)
            }
        case "poludnie", "noon", "midday":
            // "W południe" is twelve; "do południa" and "po południu" are parts of the day.
            return word(-1) == "do" || word(-1) == "po"
                ? nil : Mention(minutes: 720, is24Hour: true, start: index, end: index + 1)
        default: break
        }
        if !rangeStarts.contains(word(-1)), let minute = minuteValue(words, at: index),
            [5, 10, 20, 25].contains(minute.value),
            ["past", "to"].contains(word(minute.end - index))
        {
            return relative(minute.end - index + 1, word(minute.end - index) == "past" ? minute.value : -minute.value)
        }

        if let match = ActionRegex.fullMatch("(\\d{1,2})[:.](\\d{2})", word(0)), match.count > 2,
            let hourText = match[1], let hour = Int(hourText), let minute = match[2].flatMap(Int.init)
        {
            return Mention(
                minutes: hour * 60 + minute, is24Hour: hour == 0 || hour > 12 || hourText.hasPrefix("0"), start: index,
                end: index + 1, isValid: hour < 24 && minute < 60)
        }
        guard let (hour, hourEnd) = hour(in: words, at: index) else { return nil }
        let isCued =
            polishHour(words, at: index) != nil || hourCues.contains(word(-1))
            || ["am", "pm", "h", "clock", "oclock"].contains(word(hourEnd - index))
            || (word(hourEnd - index) == "o" && word(hourEnd - index + 1) == "clock")
        guard isCued else { return nil }
        var end = hourEnd
        var minutes = 0
        if let minute = minuteValue(words, at: end), minute.value >= 10 || word(end - index).hasPrefix("0") {
            minutes = minute.value
            end = minute.end
        }
        return Mention(
            minutes: hour * 60 + minutes, is24Hour: hour == 0 || hour > 12 || word(0).hasPrefix("0"), start: index,
            end: end,
            isValid: hour < 24)
    }

    /// The hour that starts at this word and the index after it.
    private static func hour(in words: [String], at index: Int) -> (Int, Int)? {
        guard words.indices.contains(index) else { return nil }
        if let hour = polishHour(words, at: index) { return hour }
        let word = words[index]
        if word.count <= 2, word.allSatisfy(\.isNumber), let hour = Int(word) { return (hour, index + 1) }
        return englishHours[word].map { ($0, index + 1) }
    }

    /// "Czternastej" is 14, "dwudziestej pierwszej" 21; a weekday or another ordinal is no hour.
    private static func polishHour(_ words: [String], at index: Int) -> (Int, Int)? {
        guard let hour = NotesNumberForms.spokenHours([words[index]]).first else { return nil }
        if hour == 20, words.indices.contains(index + 1),
            let unit = NotesNumberForms.spokenHours([words[index + 1]]).first, unit < 4
        {
            return (20 + unit, index + 2)
        }
        return (hour, index + 1)
    }

    private static let englishHours: [String: Int] = [
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
        "eleven": 11, "twelve": 12,
    ]

    /// Minutes said as a number under 60: "trzydzieści", "czterdzieści pięć", "fifteen", "45".
    private static func minuteValue(_ words: [String], at index: Int) -> (value: Int, end: Int)? {
        guard words.indices.contains(index) else { return nil }
        let word = words[index]
        if word.count <= 2, word.allSatisfy(\.isNumber), let value = Int(word) {
            return value < 60 ? (value, index + 1) : nil
        }
        guard let value = ActionText.cardinal(word), value < 60 else { return nil }
        if value >= 20, value % 10 == 0, words.indices.contains(index + 1),
            let unit = ActionText.cardinal(words[index + 1]),
            (1...9).contains(unit)
        {
            return (value + unit, index + 2)
        }
        return (value, index + 1)
    }
}
