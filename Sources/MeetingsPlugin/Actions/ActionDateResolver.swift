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

    /// Any offset is safe: past the years 1–9999 it is the nearest day inside them.
    func adding(days: Int) -> ActionDay {
        let (sum, isOverflow) = serial.addingReportingOverflow(days)
        return ActionDay(serial: isOverflow ? (days > 0 ? .max : .min) : sum)
    }

    /// Monday is 0, Sunday is 6, as Python's `date.weekday()`.
    var weekday: Int {
        let value = (serial + 3) % 7
        return value >= 0 ? value : value + 7
    }

    static func < (lhs: ActionDay, rhs: ActionDay) -> Bool { lhs.serial < rhs.serial }
}

/// Resolves Polish and English date phrases against the meeting's day. It started as a port of
/// `scripts/actions-eval/dates.py`: `resolve` returns the set of days the phrase can mean, and an empty set means that
/// no date expression was found, or one with a word that moves or denies the day and is not computed here ("after
/// Friday", "nie w piątek", "za trzy tygodnie"). Ambiguous phrases give every reading (`next Friday` -> two Fridays,
/// `do końca tygodnia` -> Friday and Sunday, "tomorrow or the day after" -> both), and the guard leaves the field empty
/// for the user when there is more than one (spec rule 6). A year that is said wins over the nearest one. `clock` reads the time of a
/// phrase in the same way. Pure: the day comes in, no clock, locale or time zone is read.
struct ActionDateResolver: Sendable {
    let meetingDay: ActionDay

    init(meetingDay: ActionDay) {
        self.meetingDay = meetingDay
    }

    init(meetingDate: Date, timeZone: TimeZone) {
        meetingDay = ActionDay.day(of: meetingDate, timeZone: timeZone)
    }

    static let plWeekdays = [
        "poniedzial(?:ek|ku|kiem|kowe|kowy|kowego|kowym)",
        "wtor(?:ek|ku|kiem|kowe|kowy|kowego|kowym)",
        "srod(?:a|e|y|zie|owe|owy|owego|owym)",
        "czwart(?:ek|ku|kiem|kowe|kowy|kowego|kowym)",
        "piat(?:ek|ku|kiem|kowe|kowy|kowego|kowym)",
        "sobot(?:a|e|y|nie|nia)",
        "niedziel(?:a|e|i)",
    ]
    static let enWeekdays = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]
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

    /// The forms that name a month without a day beside them ("w grudniu").
    private static let monthLocatives =
        "styczniu|lutym|marcu|kwietniu|maju|czerwcu|lipcu|sierpniu|wrzesniu|pazdzierniku|listopadzie|grudniu"

    static func isMonthName(_ word: String) -> Bool {
        ActionRegex.fullMatch(plMonthPattern + "|" + enMonthPattern + "|" + monthLocatives, word) != nil
    }

    static func isWeekday(_ word: String) -> Bool {
        ActionRegex.fullMatch((plWeekdays + enWeekdays).joined(separator: "|"), word) != nil
    }

    private static func monthIndex(_ word: String) -> Int? {
        let folded = word.lowercased()
        if let index = enMonths.firstIndex(of: folded) { return index + 1 }
        if let index = plMonthStems.firstIndex(where: { folded.hasPrefix($0) }) { return index + 1 }
        return nil
    }

    /// The nearest such date not long before the meeting (a December date said in November is this year).
    func year(for month: Int, day: Int, base: ActionDay) -> ActionDay? {
        for year in [base.year, base.year + 1] {
            guard let candidate = ActionDay(year: year, month: month, day: day) else { continue }
            if candidate >= base.adding(days: -31) { return candidate }
        }
        return nil
    }

    /// The next such weekday, strictly after the base (`do piątku` on a Wednesday is this Friday).
    static func nextWeekday(base: ActionDay, weekday: Int) -> ActionDay {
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

    // MARK: Days beside a month name

    /// Words that join two days of one month ("3 or 4 December", "od 3 do 5 grudnia").
    private static let dayJoiners: Set<String> = [
        "or", "lub", "albo", "czy", "i", "oraz", "and", "a", "to", "do", "till", "until", "through",
    ]

    /// The days said right before the month at `index`: "3", "trzeciego", "twenty first", "3rd of", "3 lub 4". Their
    /// words are added to `taken`.
    static func days(before index: Int, in words: [String], taking taken: inout Set<Int>) -> [Int] {
        var result: [Int] = []
        var end = index - 1
        if end >= 0, words[end] == "of" { end -= 1 }
        while end >= 0 {
            if end > 0, let day = ActionText.ordinalValue([words[end - 1], words[end]]) {
                result.append(day)
                taken.formUnion([end - 1, end])
                end -= 2
            } else if let day = ActionText.ordinalValue([words[end]]) ?? numericDay(words[end]) {
                result.append(day)
                taken.insert(end)
                end -= 1
            } else {
                break
            }
            guard end > 0, dayJoiners.contains(words[end]) else { break }
            end -= 1
        }
        return result
    }

    /// The days said right after it: "December 3rd", "December the 3rd", "December third or fourth". An hour is no day
    /// ("3 December 10 am").
    static func days(after index: Int, in words: [String], taking taken: inout Set<Int>) -> [Int] {
        var result: [Int] = []
        var start = index + 1
        if start < words.count, words[start] == "the" { start += 1 }
        while start < words.count {
            let next = start + 1
            if next < words.count, let day = ActionText.dayValue([words[start], words[next]]) {
                result.append(day)
                taken.formUnion([start, next])
                start += 2
            } else if let day = ActionText.dayValue([words[start]]) ?? numericDay(words[start]) {
                if next < words.count, ["am", "pm", "o", "oclock"].contains(words[next]) { break }
                result.append(day)
                taken.insert(start)
                start += 1
            } else {
                break
            }
            guard start < words.count, dayJoiners.contains(words[start]) else { break }
            start += 1
        }
        return result
    }

    /// The years the phrase says, in digits, in words or relative to this one.
    private func years(in words: [String]) -> Set<Int> {
        var result: Set<Int> = []
        for (index, word) in words.enumerated() {
            let next = index + 1 < words.count ? words[index + 1] : ""
            if ActionRegex.fullMatch("(?:19|20|21)\\d{2}", word) != nil, let year = Int(word) {
                result.insert(year)
            } else if word == "dwa" && next == "tysiace" || word == "two" && next == "thousand" {
                let rest = Array(words.dropFirst(index + 2).prefix(3).drop { $0 == "and" }.prefix(2))
                let value = ActionText.ordinalValue(rest) ?? rest.first.flatMap { ActionText.ordinalValue([$0]) }
                if let value = value ?? Self.cardinal(rest) { result.insert(2000 + value) }
            } else if word == "twenty", let value = Self.cardinal(Array(words.dropFirst(index + 1).prefix(2))),
                (10...99).contains(value)
            {
                result.insert(2000 + value)
            } else if word == "roku" || word == "year", index > 0 {
                switch words[index - 1] {
                case let side where side.hasPrefix("przyszl") || side.hasPrefix("nastepn") || side == "next":
                    result.insert(meetingDay.year + 1)
                case "tego", "biezacego", "this": result.insert(meetingDay.year)
                case let side where side.hasPrefix("zeszl") || side.hasPrefix("ubiegl") || side == "last":
                    result.insert(meetingDay.year - 1)
                default: break
                }
            }
        }
        return result
    }

    /// "Twenty seven" is 27, "dwadzieścia" 20.
    private static func cardinal(_ words: [String]) -> Int? {
        guard let first = words.first.flatMap(ActionText.cardinal) else { return nil }
        guard first >= 20, first % 10 == 0, words.count > 1, let unit = ActionText.cardinal(words[1]),
            (1...9).contains(unit)
        else { return first }
        return first + unit
    }

    // MARK: Phrases

    static let weekdayWords = (plWeekdays + enWeekdays).joined(separator: "|")
    static let dayWords =
        weekdayWords + "|tomorrow|today|jutro|jutra|jutrze\\w*|pojutrze|dzis|dzisiaj|\\d{1,2}\\.\\d{1,2}(?:\\.\\d{4})?"
        + "|(?:(?:\\d{1,2}|\\w+(?:ego|im|ym)) ){1,2}\(plMonthPattern)"
        + "|(?:(?:\\d{1,2}(?:st|nd|rd|th)?|twenty|thirty|\\w+(?:st|nd|rd|th)) )*(?:of )?\(enMonthPattern)"
    /// Weeks from now that are computed below.
    private static let countedWeeks =
        " (?:za tydzien|in a week|a week from now|in one week|za dwa tygodnie|za 2 tygodnie|in two weeks|in 2 weeks"
        + "|two weeks from now)(?= )"
    /// Whether a phrase gives its day by counting weeks alone ("za tydzień", "in two weeks"): it names no day.
    func countsWeeksAlone(_ phrase: String) -> Bool {
        let words = Self.clauseWords(phrase).words
        let text = " " + words.joined(separator: " ") + " "
        guard ActionRegex.contains(Self.countedWeeks, in: text), !words.contains(where: Self.isWeekday) else {
            return false
        }
        let days = resolve(phrase)
        return days == [meetingDay.adding(days: 7)] || days == [meetingDay.adding(days: 14)]
    }

    private static let quantities =
        "(?:\\d{1,3}|a|the|next|few|couple|of|one|two|three|four|five|six|seven|eight|nine|ten|jeden|dwa|dwie|trzy"
        + "|cztery|piec|szesc|siedem|osiem|dziewiec|dziesiec|kilka|pare|kolejne|najblizsze)"
    /// Words that move, deny or repeat the day beside them in a way that is not computed: no day is certain then.
    private static let openQualifiers = [
        " (?:after|before|przed|po) (?:the |nastepn\\w* )?(?:\(dayWords)) ",
        " (?:nie|not) (?:on |by |in |the |w |we |na |do )*(?:\(dayWords)) ",
        " (?:co|every|each|kazd\\w*) (?:\(weekdayWords)) ",
        " (?:last|zeszl\\w*|ubiegl\\w*|minion\\w*|poprzedni\\w*) (?:\(weekdayWords)|week|tydzien|tygodni\\w*) ",
        " (?:pierwsz\\w*|drug\\w*|trzeci\\w*|czwart[aey]\\w*|ostatni\\w*|first|second|third|fourth)"
            + " (?:\(weekdayWords)) ",
        " after next ", " (?:day after|day before|days? later|dzien po|dzien pozniej|dzien wczesniej) ",
        " (?:za|in) (?:\(quantities) ){1,4}(?:tygodni\\w*|weeks?|dni|days?|miesiac\\w*|miesiec\\w*|months?|lat|lata|years?) ",
        " (?:weeks|days|months) from ", " za (?:rok|miesiac|kwartal) ",
    ]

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
        var (words, breaks) = Self.clauseWords(ActionRegex.replacing(isoDate, in: phrase, with: " "))
        // A count said again as its own date is read by the date alone.
        for pair in countsBesideTheirDates(in: words, breaks: breaks) {
            for index in pair.count { words[index] = "_" }
        }
        // The weekday in "a week from Friday" has no nearest day of its own, so its words are read once.
        for counted in weeksFromADay(in: words, breaks: breaks) where counted.isCertain {
            out.formUnion(counted.days)
            for index in counted.words { words[index] = "_" }
        }
        let text = " " + words.joined(separator: " ") + " "
        if Self.saysUncomputedCount(text) { return [] }

        func day(_ offset: Int) {
            out.insert(meetingDay.adding(days: offset))
        }

        // "Tomorrow or the day after tomorrow" says both, and so does "tomorrow or the day after".
        var rest = ActionRegex.replacing(" (?:pojutrze|(?:the )?day after tomorrow)(?= )", in: text, with: " _")
        if rest != text { day(2) }
        if ActionRegex.contains(" (jutro|jutra|jutrze|tomorrow) ", in: rest) {
            day(1)
            let nextDay = ActionRegex.replacing(
                " (?:(?:the )?day after|dzien (?:po|pozniej)|a day later)(?= )", in: rest, with: " _")
            if nextDay != rest { day(2) }
            rest = nextDay
        }
        let open = ActionRegex.replacing(Self.countedWeeks, in: rest, with: " _")
        if Self.openQualifiers.contains(where: { ActionRegex.contains($0, in: open) }) || Self.movesTheDay(words) {
            return []
        }
        if ActionRegex.contains(
            " (dzis|dzisiaj|dzisiejsz\\w*|wieczorem|today|tonight|end of (the )?day|eod|this evening) ", in: text)
        {
            day(0)
        }
        let shifted = daysOfNextWeek(in: Self.marked(words, breaks: breaks))
        if shifted.isEmpty,
            ActionRegex.contains(" (za tydzien|in a week|a week from now|in one week) ", in: text)
        {
            day(7)
        }
        if ActionRegex.contains(" (za dwa tygodnie|in two weeks|in 2 weeks|za 2 tygodnie) ", in: text) {
            day(14)
        }
        // The end of a week is its Friday or its Sunday.
        func endOfWeek(_ friday: ActionDay) {
            out.insert(friday)
            out.insert(friday.adding(days: 2))
        }
        if ActionRegex.contains(Self.endOfThisWeek, in: text) {
            endOfWeek(meetingDay.adding(days: ((4 - meetingDay.weekday) % 7 + 7) % 7))
        }
        if ActionRegex.contains(Self.endOfNextWeek, in: text) {
            endOfWeek(meetingDay.adding(days: 7 + 4 - meetingDay.weekday))
        }
        if ActionRegex.contains(" (do )?konc\\w* (tego )?miesiaca | end of (the |this )?month ", in: text) {
            out.insert(meetingDay.adding(days: meetingDay.daysInMonth - meetingDay.day))
        }

        let years = years(in: words)
        var taken: Set<Int> = []
        var monthDays: [(month: Int, day: Int)] = []
        for (index, word) in words.enumerated() {
            guard let month = Self.monthIndexOfWord(word) else { continue }
            let days =
                Self.days(before: index, in: words, taking: &taken)
                + Self.days(after: index, in: words, taking: &taken)
            monthDays += days.map { (month, $0) }
        }
        monthDays += Self.numberedMonths(in: words, breaks: breaks, taking: &taken)

        // 3 grudnia / trzeciego grudnia / 3.12 / December 1st / 1 December / December first, with a year or without
        var dated: Set<ActionDay> = []
        func add(month: Int, day: Int) {
            if years.isEmpty {
                if let date = year(for: month, day: day, base: meetingDay) { dated.insert(date) }
            } else {
                // "2000 osób 3 grudnia": a number that is no year near the meeting leaves the year open.
                guard years.allSatisfy((meetingDay.year - 1...meetingDay.year + 20).contains) else { return }
                for year in years { if let date = ActionDay(year: year, month: month, day: day) { dated.insert(date) } }
            }
        }
        for said in monthDays { add(month: said.month, day: said.day) }
        var hasNumericDate = false
        for (index, word) in words.enumerated() {
            guard let match = ActionRegex.fullMatch("(\\d{1,2})\\.(\\d{1,2})(?:\\.(\\d{4}))?", word), match.count > 3,
                let dayText = match[1], let day = Int(dayText), let monthText = match[2], let month = Int(monthText),
                Self.isNumericDate(words, at: index, month: monthText, hasYear: match[3] != nil)
            else { continue }
            hasNumericDate = true
            if let yearText = match[3], let year = Int(yearText) {
                if let date = ActionDay(year: year, month: month, day: day) { dated.insert(date) }
            } else {
                add(month: month, day: day)
            }
        }
        out.formUnion(dated)

        let weekdayPatterns = Self.plWeekdays + Self.enWeekdays
        let weekdays = Set(
            weekdayPatterns.indices.filter { ActionRegex.contains(" (?:\(weekdayPatterns[$0])) ", in: text) }
                .map { $0 % 7 })
        if !weekdays.isEmpty, monthDays.isEmpty, !hasNumericDate, Self.namesAMonthAlone(words) { return [] }
        let bare = Self.bareDays(in: words, except: taken, breaks: breaks)
            .filter { $0.isCertain || !weekdays.isEmpty }
        if !bare.isEmpty {
            guard years.isEmpty, let dates = dates(of: bare, in: words, weekdays: weekdays) else { return [] }
            out.formUnion(dates)
        }
        // A weekday beside its own full date ("Friday, December 18th") names that day, and so does one beside a day of
        // the month ("Thursday the twenty-eighth"): neither has a nearest day of its own.
        let offersAnother = words.contains { Self.alternatives.contains($0) && $0 != "nie" && $0 != "not" }
        let isNamedByDate = !offersAnother && !dated.isEmpty && Set(dated.map(\.weekday)) == weekdays
        let namedWeekdays = bare.isEmpty && !isNamedByDate ? weekdayPatterns : []

        for (index, pattern) in namedWeekdays.enumerated() {
            guard
                ActionRegex.contains(
                    " (?:za dwa tygodnie|za 2 tygodnie|in two weeks|in 2 weeks|two weeks from now) (?:\\w+ )?"
                        + "(?:\(pattern)) ", in: text)
            else { continue }
            let later = meetingDay.adding(days: 14)
            out.insert(later.adding(days: (index % 7) - later.weekday))
        }

        let saysNextWeek = ActionRegex.contains("(w przyszlym tygodniu|next week)", in: text)
        for (index, pattern) in namedWeekdays.enumerated() {
            let weekday = index % 7
            let regex = " (\(Self.nextPattern) )?(?:\\w+ )?(?:\(pattern)) "
            for match in ActionRegex.allMatches(regex, in: text) {
                if let later = shifted[weekday] {
                    out.insert(later)
                    continue
                }
                let first = Self.nextWeekday(base: meetingDay, weekday: weekday)
                out.insert(first)
                if saysNextWeek || (match.count > 1 && match[1] != nil) {
                    out.insert(first.adding(days: 7))
                }
            }
        }
        return out
    }

    private static let endOfThisWeek = " (do )?konc\\w* (tego )?tygodnia | end of (the |this )?week "
    private static let endOfNextWeek =
        " konc\\w* (?:przyszlego|nastepnego|kolejnego) tygodnia | end of (?:the )?(?:next|following) week "
    /// "Pod koniec tygodnia", "nie do końca tygodnia", "after the end of the week", "do końca tygodnia po świętach": not
    /// by that week's Friday.
    private static let notByTheEnd =
        " (?:po|od|pod|kolo|okolo|blizej|okolicach|after|from|since|past|towards|around|about|near) (?:the )?"
        + "(?:konc\\w*|end) | (?:tygodnia|week) (?:po|przed|kiedy|gdy|after|before|of|following|when) "
        + "| (?:nie|not) (?:(?:do|przed|by|before|until|the) )*(?:konc\\w*|end) "

    /// "Do końca (przyszłego) tygodnia" leaves the day open between a Friday and its Sunday, and Lintel suggests the
    /// Friday (an assumption of 2026-12-23, spec "Detection guard", rule 6). `isSuggestion` is `false` when the phrase
    /// names that Friday as well. `nil` for a phrase that says anything else, and for "this week" said on a weekend,
    /// when its Friday is over.
    func endOfWeek(_ phrase: String) -> (friday: ActionDay, isSuggestion: Bool)? {
        let text = " " + Self.clauseWords(phrase).words.joined(separator: " ") + " "
        let isThis = ActionRegex.contains(Self.endOfThisWeek, in: text)
        let isNext = ActionRegex.contains(Self.endOfNextWeek, in: text)
        guard isThis != isNext, !ActionRegex.contains(Self.notByTheEnd, in: text)
        else { return nil }
        let friday = meetingDay.adding(days: (isThis ? 4 : 11) - meetingDay.weekday)
        // On a weekend "this week" is read as the next one, so this refuses it: its Friday is over.
        guard resolve(phrase) == [friday, friday.adding(days: 2)] else { return nil }
        // What the phrase says besides.
        let rest = ActionRegex.replacing(isThis ? Self.endOfThisWeek : Self.endOfNextWeek, in: text, with: " _ ")
        let said = resolve(rest)
        if said == [friday] { return (friday, false) }
        // A day that cannot be read ("trzydziestego lutego") is still a day that was said.
        let saysADay = rest.split(separator: " ").map(String.init).contains { word in
            Self.isDay(word) || Self.isMonthName(word) || ActionText.ordinalValue([word]) != nil
                || word.contains(where: \.isNumber)
        }
        return said.isEmpty && !saysADay ? (friday, true) : nil
    }

    /// Words after which the next one says what "after" or "before" is about.
    private static let linkingWords: Set<String> = [
        "po", "przed", "after", "before", "the", "nowym", "our", "my", "this",
    ]

    /// The word after one of these says what the number is ("the 2nd draft", "28th of Jan", "28 XI"), so a phrase is
    /// read together with it.
    static func isReadWithTheNextWord(_ word: String) -> Bool {
        word == "of" || linkingWords.contains(word) || ActionText.ordinalValue([word]) != nil
            || ActionRegex.fullMatch("\\d{1,2}(?:st|nd|rd|th)?", word) != nil
    }

    /// Words that change the meaning of a date phrase beside them ("przyszły", "za dwa tygodnie", a month name, a year,
    /// "or", "not", "after"), and the small words between them. A phrase is read together with these neighbours, so that
    /// "wtorek" cut out of "w przyszły wtorek" keeps both of its readings.
    static func belongsToDate(_ word: String) -> Bool {
        dateWords.contains(word) || isMonthName(word) || ActionText.ordinalValue([word]) != nil
            || ActionRegex.fullMatch(
                nextPattern
                    + "|najblizsz\\w*|konc\\w*|tygodni\\w*|miesiac\\w*|miesiec\\w*|zeszl\\w*|ubiegl\\w*|minion\\w*"
                    + "|poprzedni\\w*|ostatni\\w*|kazd\\w*|\\d{1,4}(?:st|nd|rd|th)?|\\d{1,2}\\.\\d{1,2}(?:\\.\\d{4})?",
                word) != nil
    }

    /// A day by itself. It belongs to a phrase beside it only through a word of `alternatives` ("Friday or Monday").
    static func isDay(_ word: String) -> Bool {
        ActionRegex.fullMatch(weekdayWords + "|tomorrow|today|jutro|jutra|pojutrze|dzis|dzisiaj", word) != nil
    }

    /// Words that offer or deny another reading, for days and for hours.
    static let alternatives: Set<String> = [
        "or", "lub", "albo", "czy", "ewentualnie", "maybe", "moze", "nie", "not",
    ]

    private static let dateWords: Set<String> = alternatives.union([
        "za", "w", "we", "na", "do", "ten", "ta", "te", "tego", "tym", "tydzien", "jeden", "dwa", "trzy", "cztery",
        "in", "from", "now", "on", "of", "by", "the", "this", "a", "one", "two", "three", "four", "week", "weeks",
        "end",
        "month", "months", "day", "days", "after", "before", "po", "przed", "dzien", "dni", "pozniej", "later", "last",
        "every", "each", "co", "rok", "roku", "lat", "lata", "year", "years", "tysiace", "thousand", "twenty",
        "biezacego", "go", "dnia", "following", "previous", "coming",
        // What moves a weekday: "a week from Friday", "every other Friday", "po nowym roku", "right after".
        "od", "other", "between", "miedzy", "pomiedzy", "zaraz", "tuz", "razu", "right", "just", "straight",
        "shortly", "christmas", "easter", "holidays", "new", "swietach", "swietami", "nowym",
        // What names the same day again: "w czwartek, czyli dwudziestego ósmego", "Thursday, which is the 28th".
        "czyli", "tj", "to", "znaczy", "jest", "bedzie", "which", "that", "is", "s",
    ])

    static func monthIndexOfWord(_ word: String) -> Int? {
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
        let (words, breaks) = wordsOfClock(phrase)
        var said: [Mention] = []
        var index = 0
        while index < words.count {
            guard let mention = mention(in: words, at: index, breaks: breaks) else {
                index += 1
                continue
            }
            // "After three" is not three, and "not at three" even less.
            let before = words[max(0, mention.start - 2)..<mention.start]
            guard mention.isValid, before.last.map(movedStarts.contains) != true,
                !before.contains(where: { $0 == "nie" || $0 == "not" })
            else { return [] }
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
        let text = " " + words.joined(separator: " ") + " "
        let isMorning = ActionRegex.contains(" (rano|przed poludniem|am|morning) ", in: text)
        let isAfternoon = ActionRegex.contains(" (po poludniu|popoludni\\w*|pm|afternoon) ", in: text)
        // "Twelve in the evening" is midnight to some; it stays open.
        let isEvening =
            ActionRegex.contains(" (wieczor\\w*|evening|tonight) ", in: text) && !readings.contains { $0 < 60 }
        // "14:00 rano" says two things, so it says nothing.
        if isMorning != (isAfternoon || isEvening) { readings = readings.filter { ($0 < 720) == isMorning } }
        return readings
    }

    /// Every time the text says, in every reading of each: what a written "8:15" may stand for. The hour inside a whole
    /// expression is not one of its own: "wpół do trzeciej" says no three o'clock.
    ///
    /// `rangeEnds` reads the end of a range as a time of its own too: "from 2 pm to 3", "2 till 3 pm", "z 14 do 15".
    static func saidTimes(_ text: String, rangeEnds: Bool = false) -> Set<Int> {
        var (words, breaks) = wordsOfClock(text)
        var times: Set<Int> = []
        var index = 0
        func isRangeWord(_ word: String) -> Bool { ["to", "till", "until", "do"].contains(word) }
        while index < words.count {
            if let mention = mention(in: words, at: index, breaks: breaks), mention.isValid {
                times.formUnion(mention.readings)
                // A range reads as its start, so go on from its "to". "Quarter to nine" names its hour and is no range.
                let inside = (index + 1)..<max(index + 1, min(mention.end, words.count))
                let joiner = rangeEnds && mention.hourWords == nil ? words[inside].firstIndex(where: isRangeWord) : nil
                index = joiner ?? inside.upperBound
            } else {
                if rangeEnds, isRangeWord(words[index]) { words[index] = "at" }
                index += 1
            }
        }
        return times
    }

    /// A clock phrase that names another hour than the one it means: "wpół do trzeciej", "quarter to nine".
    struct Shifted {
        /// Its words and, among them, those of the hour it names.
        var words: Range<Int>
        var hour: Range<Int>
        var readings: Set<Int>
    }

    /// The phrases of this kind among folded words, so that their hour is not counted as a number of its own.
    static func shiftedHours(_ words: [String]) -> [Shifted] {
        // Only these can begin such a phrase, or stand before its "to"; a long meeting is not read word by word.
        let openers: Set<String> = ["wpol", "pol", "kwadrans", "quarter", "trzy", "za"]
        return words.indices.compactMap { index in
            guard openers.contains(words[index]) || words.dropFirst(index + 1).prefix(2).contains("to"),
                let mention = mention(in: words, at: index, breaks: []), let hour = mention.hourWords
            else { return nil }
            return Shifted(words: mention.start..<mention.end, hour: hour, readings: mention.readings)
        }
    }

    /// A sentence that moves a meeting says its old time too, and that one is never the card's: "move the call from 2
    /// to 3 pm", "przesunę spotkanie o 14 na 15", "postpone the 2 pm call". A time something is moved to stays, also
    /// when it shares its hour with the old one ("from 9 am to 9 pm").
    static func isOldTime(_ minutes: Int, in sentence: String) -> Bool {
        let (words, breaks) = wordsOfClock(sentence)
        func isChanging(_ word: String) -> Bool { ActionRegex.fullMatch(changingWords, word) != nil }
        // "Re-schedule" is two words.
        let isMove =
            words.contains(where: isMoving)
            || zip(words, words.dropFirst()).contains(where: { $0 == "re" && $1.hasPrefix("schedul") })
        guard isMove || words.contains(where: isChanging) else { return false }
        /// The time said from this word on, read as an hour also without "at" before it. A bare number that counts
        /// something or is a day of a month is none.
        func time(at start: Int) -> Mention? {
            var cued = ["od"] + words
            cued[start] = "od"
            guard var found = mention(in: cued, at: start + 1, breaks: Set(breaks.map { $0 + 1 })) else { return nil }
            found.start -= 1
            found.end -= 1
            if found.end == start + 1, found.end < words.count, !breaks.contains(found.end),
                words[found.end] == "of" || isMonthName(words[found.end])
                    || ActionRegex.fullMatch(countedThings + "|\\w+(?:ach|ami)", words[found.end]) != nil
            {
                return nil
            }
            return found
        }
        func time(after index: Int) -> Mention? {
            var start = index + 1
            // "From today at 2" and "from Monday 2 pm".
            while start < words.count, timeFillers.contains(words[start]) || isDay(words[start]) { start += 1 }
            return start < words.count ? time(at: start) : nil
        }
        func word(at index: Int) -> String { words.indices.contains(index) ? words[index] : "" }
        func isMeeting(_ index: Int) -> Bool { ActionRegex.fullMatch(movedThings, word(at: index)) != nil }
        /// What changes after this word is a meeting or its hour: "change the 2 pm call", "zmienię godzinę".
        func changesMeeting(_ index: Int) -> Bool {
            var next = index + 1
            while determiners.contains(word(at: next)) { next += 1 }
            if next < words.count, let found = time(at: next) { next = found.end }
            return isMeeting(next) || ActionRegex.fullMatch(hourNouns, word(at: next)) != nil
        }

        /// Hours of the old times, on a 12-hour clock: "from 2 to 3 pm" moves what was at 14:00.
        var old: Set<Int> = []
        var new: Set<Int> = []
        /// "Spotkanie o 14 zmienimy": the meeting stands before the word that changes it.
        var isChangedAfter = false
        var next = 0
        for index in words.indices where index >= next {
            let joiner = words[index]
            if ["at", "o", "na", "to", "for"].contains(joiner),
                ActionRegex.fullMatch(plannedWords, word(at: index - 1)) != nil, let found = time(after: index)
            {
                // "Spotkanie zaplanowane na 14" is where it stood, not where it goes.
                old.insert(found.minutes % 720)
                next = found.end
            } else if ["to", "na", "until", "till"].contains(joiner), let found = time(after: index) {
                // "Move the 2 pm call to 3": what was said before the first new time is old.
                if new.isEmpty { old.formUnion((0..<index).compactMap { time(at: $0).map { $0.minutes % 720 } }) }
                new.formUnion(found.readings)
                next = found.end
            } else if ["from", "was", "z", "ze", "od", "zamiast", "instead"].contains(joiner),
                let found = time(after: index)
            {
                old.insert(found.minutes % 720)
                next = found.end
            } else if ["the", "our", "my", "this", "that"].contains(joiner)
                // "Tomorrow's 9 am".
                || joiner == "s" && isDay(word(at: index - 1)), index + 1 < words.count,
                let found = time(at: index + 1),
                found.is24Hour || isMeeting(found.end) || ["o", "oclock"].contains(word(at: found.end))
            {
                old.insert(found.minutes % 720)
                next = found.end
            } else if ["at", "o"].contains(joiner), isMeeting(index - 1), let found = time(after: index),
                // "Przełożę spotkanie o 14", but not "I'll change the slides before the call at 3".
                words[max(0, index - 4)..<index - 1].contains(where: { isMoving($0) || isChanging($0) })
                    || isMoving(word(at: found.end)) || isChanging(word(at: found.end))
            {
                old.insert(found.minutes % 720)
                next = found.end
                if isChanging(word(at: found.end)) { isChangedAfter = true }
            }
        }
        // "Change" and "zmienić" change many things ("zmienię hasło od 22 do 23"): alone they move an hour only when
        // the sentence says where to, or what changes is the meeting.
        let isMeant =
            isMove || isChangedAfter || !new.isEmpty || words.contains("instead") || words.contains("zamiast")
            || words.indices.contains { isChanging(words[$0]) && changesMeeting($0) }
        return isMeant && old.contains(minutes % 720) && !new.contains(minutes)
    }

    /// Whether this folded word moves something elsewhere in time: "przełóżmy", "rescheduled".
    static func isMoving(_ word: String) -> Bool { ActionRegex.fullMatch(movingWords, word) != nil }

    private static let movingWords =
        "mov(?:e|es|ed|ing)|push(?:es|ed|ing)?|shift(?:s|ed|ing)?|reschedul(?:e|es|ed|ing)"
        + "|bump(?:s|ed|ing)?|switch(?:es|ed|ing)?|delay(?:s|ed|ing)?|postpon(?:e|es|ed|ing)"
        // "Przesunąć", "przełożyć", "przenieść" in their forms.
        + "|przesun\\w*|przesuw\\w*|przeloz\\w*|przeklad\\w*|przenies\\w*|przenios\\w*|przenos\\w*"
    private static let changingWords = "chang(?:e|es|ed|ing)|zmien\\w*|zmian\\w*"
    private static let hourNouns = "time|hour|godzin\\w*"
    private static let determiners: Set<String> = [
        "the", "a", "our", "my", "your", "their", "this", "that", "to", "ten", "te", "ta", "nasz", "nasze", "nasza",
    ]
    private static let plannedWords = "scheduled|planned|booked|set|zaplanowan\\w*|umowion\\w*|ustawion\\w*"
    private static let movedThings = meetingWords + "|meetings|slot|termin\\w*|wizyt\\w*|rozmow\\w*"
    private static let timeFillers: Set<String> = [
        "the", "a", "our", "my", "at", "o", "of", "about", "around", "okolo", "godz", "godzine", "godzinie", "godziny",
    ]

    /// The words of a clock phrase, and the places where a clause ends before one.
    private static func wordsOfClock(_ phrase: String) -> ([String], Set<Int>) {
        // "3-4 pm" is a range, and its hyphen is gone with the other punctuation.
        let ranged = ActionRegex.replacing(
            "(?<![\\d:.\\-–—])(\\d{1,2}(?:[:.]\\d{2})?)\\s*[-–—]\\s*(\\d{1,2}(?:[:.]\\d{2})?)(?![\\d\\-–—])",
            in: phrase, with: "$1 to $2")
        let (tokens, ends) = clauseWords(ranged)
        // "3pm" and "p.m." as separate, whole words.
        var words: [String] = []
        var breaks: Set<Int> = []
        for (index, token) in tokens.enumerated() {
            var parts = [token]
            if let match = ActionRegex.fullMatch("(\\d{1,2}(?:[:.]\\d{2})?)(am|pm|h)", token), match.count > 2,
                let time = match[1], let half = match[2]
            {
                parts = [time, half]
            }
            if index > 0, ends.contains(index - 1) { breaks.insert(words.count) }
            for word in parts {
                if word == "m", let last = words.last, last == "a" || last == "p" {
                    words[words.count - 1] = last + "m"
                    breaks.remove(words.count)
                } else {
                    words.append(word)
                }
            }
        }
        return (words, breaks)
    }

    /// Words that belong to a clock time beside them: the minutes, "wpół do", the part of the day, the other end of a
    /// range. A phrase is read together with these neighbours.
    static func belongsToClock(_ word: String) -> Bool {
        clockWords.contains(word) || alternatives.contains(word) || minuteValue([word], at: 0) != nil
            || polishHour([word], at: 0) != nil
            || ActionRegex.fullMatch(
                "\\d{1,2}(?:[:.]\\d{2})?(?:am|pm|h)?|kwadrans\\w*|minut\\w*|wieczor\\w*|poludni\\w*|popoludni\\w*", word
            ) != nil
    }

    private static let clockWords: Set<String> = [
        "wpol", "pol", "do", "za", "po", "przed", "o", "na", "od", "miedzy", "a", "i", "rano", "half", "quarter",
        "past",
        "to", "from", "between", "and", "at", "am", "pm", "p", "m", "clock", "oclock", "in", "the", "morning",
        "afternoon",
        "evening", "tonight", "noon", "midday", "after", "before", "trzy", "kwadranse", "oh", "zero",
    ]
    /// The hour after one of these is a limit, not the time.
    private static let movedStarts: Set<String> = ["po", "przed", "after", "before"]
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
        /// The words of the hour the phrase names, when it means another one.
        var hourWords: Range<Int>?

        var readings: Set<Int> { is24Hour ? [minutes] : [minutes % 720, minutes % 720 + 720] }

        /// With "am" or "pm" right after it the hour is on a 12-hour clock, also when it is written "09:00".
        func marked(by word: String) -> Mention {
            guard word == "am" || word == "pm", isValid else { return self }
            var result = self
            result.isValid = (1...12).contains(minutes / 60)
            result.minutes = minutes % 720 + (word == "pm" ? 720 : 0)
            result.is24Hour = true
            result.end += 1
            return result
        }
    }

    private static func mention(in words: [String], at index: Int, breaks: Set<Int>) -> Mention? {
        guard let mention = unmarkedMention(in: words, at: index, breaks: breaks) else { return nil }
        return words.indices.contains(mention.end) ? mention.marked(by: words[mention.end]) : mention
    }

    private static func unmarkedMention(in words: [String], at index: Int, breaks: Set<Int>) -> Mention? {
        func word(_ offset: Int) -> String { words.indices.contains(index + offset) ? words[index + offset] : "" }
        let unclear = Mention(start: index, end: index + 1, isValid: false)
        /// A time before or after the full hour: "wpół do trzeciej" is 2:30.
        func relative(_ offset: Int, _ minutes: Int) -> Mention? {
            guard let (hour, end) = hour(in: words, at: index + offset) else { return nil }
            guard (0...24).contains(hour) else { return Mention(start: index, end: end, isValid: false) }
            let total = hour * 60 + minutes
            return Mention(
                minutes: (total + 1440) % (hour > 12 ? 1440 : 720), is24Hour: hour > 12, start: index, end: end,
                hourWords: minutes < 0 ? index + offset..<end : nil)
        }

        switch word(0) {
        case "wpol", "pol":
            if word(1) == "do" { return relative(2, -30) }
            // "O pół dziewiątej" leaves the "do" out.
            if polishHour(words, at: index + 1) != nil { return relative(1, -30) }
        case "half":
            if word(1) == "past" { return relative(2, 30) }
        case "kwadrans", "quarter":
            if ["po", "past", "after"].contains(word(1)) { return relative(2, 15) }
            if ["do", "to"].contains(word(1)) { return relative(2, -15) }
            // "Kwadrans na dziewiątą" is 8:15. "Na kwadrans na dziewiątą" is a visit of a quarter of an hour, or a
            // meeting at that time: nothing says which.
            if word(0) == "kwadrans", word(1) == "na", let time = relative(2, -45) {
                return word(-1) == "na" ? unclear : time
            }
        case "trzy":
            if word(1) == "kwadranse", word(2) == "na", let time = relative(3, -15) {
                return word(-1) == "na" ? unclear : time
            }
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
        if let range = digitRange(in: words, at: index) { return range }
        if !rangeStarts.contains(word(-1)), let minute = minuteValue(words, at: index),
            [5, 10, 20, 25].contains(minute.value),
            ["past", "to"].contains(word(minute.end - index))
        {
            let joiner = word(minute.end - index)
            // "Ten to eleven" may be a booking from ten to eleven, unless a word says it is a moment.
            if joiner == "to", !timeCues.contains(word(-1)),
                let (hour, _) = hour(in: words, at: minute.end + 1), minute.value < hour
            {
                return Mention(start: index, end: minute.end + 2, isValid: false)
            }
            return relative(minute.end - index + 1, joiner == "past" ? minute.value : -minute.value)
        }

        if let match = ActionRegex.fullMatch("(\\d{1,2})[:.](\\d{2})", word(0)), match.count > 2,
            let hourText = match[1], let hour = Int(hourText), let minute = match[2].flatMap(Int.init)
        {
            return Mention(
                minutes: hour * 60 + minute, is24Hour: hour == 0 || hour > 12 || hourText.hasPrefix("0"), start: index,
                end: index + 1, isValid: hour < 24 && minute < 60)
        }
        guard let (hour, hourEnd) = hour(in: words, at: index) else { return nil }
        /// The word at this place of the list, in the same clause.
        func next(_ place: Int) -> String {
            words.indices.contains(place) && !breaks.contains(place) ? words[place] : ""
        }
        // "Na 15 minut" and "2 godziny" say how long, not when.
        let isOrdinalHour = polishHour(words, at: index) != nil
        if !isOrdinalHour, isDurationUnit(next(hourEnd)) { return nil }

        var end = hourEnd
        var minutes = 0
        var isOpen = false
        if ["zero", "oh"].contains(next(end)), let unit = unitValue(next(end + 1)) {
            // "Zero pięć" and "oh five".
            minutes = unit
            end += 2
        } else if !breaks.contains(end), let minute = minuteValue(words, at: end),
            minute.value >= 10 || words[end].hasPrefix("0")
        {
            minutes = minute.value
            end = minute.end
        } else if let unit = unitValue(next(end)), !isDurationUnit(next(end + 1)),
            ActionRegex.fullMatch(countedThings, next(end + 1)) == nil
        {
            // "O czternastej pięć" may be 14:05, or five of something at two.
            if next(end + 1).hasPrefix("minut") { minutes = unit } else { isOpen = true }
        } else if next(end) == "i" && next(end + 1) == "pol" || next(end) == "and" && next(end + 2) == "half" {
            isOpen = true
        }
        // "At nine or ten", "o drugiej, może trzeciej": another hour is offered instead. "Maybe two people" is none.
        if ["or", "albo", "lub", "czy", "maybe", "moze"].contains(words.indices.contains(end) ? words[end] : ""),
            let (_, otherEnd) = self.hour(in: words, at: end + 1), !isDurationUnit(next(otherEnd)),
            ActionRegex.fullMatch(countedThings, next(otherEnd)) == nil
        {
            isOpen = true
        }
        let isCued =
            isOrdinalHour || hourCues.contains(word(-1))
            || [hourEnd, end].contains { ["am", "pm", "h", "clock", "oclock"].contains(next($0)) }
            || (next(hourEnd) == "o" && next(hourEnd + 1) == "clock") || isPartOfDay(words, at: end)
        guard isCued else { return nil }
        return Mention(
            minutes: hour * 60 + minutes, is24Hour: hour == 0 || hour > 12 || word(0).hasPrefix("0"), start: index,
            end: end,
            isValid: hour < 24 && !isOpen)
    }

    /// "5 to 6 pm", "14 do 15", "3-4 pm": a range in digits starts at its first hour and is never minutes before the
    /// second one. With "from" or "od" before it, it is read as two times.
    private static func digitRange(in words: [String], at index: Int) -> Mention? {
        func word(_ offset: Int) -> String { words.indices.contains(index + offset) ? words[index + offset] : "" }
        func clockTime(_ text: String) -> (minutes: Int, is24Hour: Bool)? {
            guard let match = ActionRegex.fullMatch("(\\d{1,2})(?:[:.](\\d{2}))?", text), match.count > 2,
                let hourText = match[1], let hour = Int(hourText), hour < 24
            else { return nil }
            let minute = match[2].flatMap(Int.init) ?? 0
            return minute < 60 ? (hour * 60 + minute, hour == 0 || hour > 12 || hourText.hasPrefix("0")) : nil
        }
        guard ["to", "do", "till", "until"].contains(word(1)), let first = clockTime(word(0)),
            let last = clockTime(word(2)),
            !["od", "from", "between", "wpol", "pol", "za", "kwadrans", "quarter", "half"].contains(word(-1)),
            !isDurationUnit(word(3))
        else { return nil }
        // "11 to 1 pm" starts before noon and "12 to 1 pm" at noon; any other range that runs backwards is unknown.
        let isAtNoon = ["am", "pm"].contains(word(3)) && first.minutes / 60 == 12
        return Mention(
            minutes: first.minutes, is24Hour: first.is24Hour, start: index, end: index + 3,
            isValid: first.minutes < last.minutes || isAtNoon)
    }

    private static func isDurationUnit(_ word: String) -> Bool {
        // "O 12 godzinie" is the clock; "na 2 godziny" and "1 godzinę" are how long.
        ActionRegex.fullMatch("minut\\w*|mins?|godzin(?:y|e|a|ach)?|hours?|hrs?", word) != nil
    }

    private static func unitValue(_ word: String) -> Int? {
        let value = word.count == 1 && word.allSatisfy(\.isNumber) ? Int(word) : ActionText.cardinal(word)
        return value.flatMap { (0...9).contains($0) ? $0 : nil }
    }

    /// "8 rano", "8 wieczorem", "3 po południu", "8 in the morning".
    private static func isPartOfDay(_ words: [String], at index: Int) -> Bool {
        let tail = words.dropFirst(index).prefix(3).joined(separator: " ")
        return ActionRegex.fullMatch(
            "(?:rano|wieczorem|popoludniu|po poludniu|in the (?:morning|afternoon|evening))(?: .*)?", tail) != nil
    }

    private static let timeCues: Set<String> = ["at", "around", "about", "by", "for", "until", "till", "before", "s"]

    /// The hour that starts at this word and the index after it.
    static func hour(in words: [String], at index: Int) -> (Int, Int)? {
        guard words.indices.contains(index) else { return nil }
        if let hour = polishHour(words, at: index) { return hour }
        let word = words[index]
        if word.count <= 2, word.allSatisfy(\.isNumber), let hour = Int(word) { return (hour, index + 1) }
        return englishHours[word].map { ($0, index + 1) }
    }

    /// "Czternastej" is 14, "dwudziestej pierwszej" 21; a weekday or another ordinal is no hour.
    private static func polishHour(_ words: [String], at index: Int) -> (Int, Int)? {
        guard words.indices.contains(index), let hour = NotesNumberForms.spokenHours([words[index]]).first else {
            return nil
        }
        if hour == 20, words.indices.contains(index + 1),
            let unit = NotesNumberForms.spokenHours([words[index + 1]]).first, unit < 4
        {
            return (20 + unit, index + 2)
        }
        return (hour, index + 1)
    }

    static let englishHours: [String: Int] = [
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
