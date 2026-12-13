/// A day of the month said without the month: "the 28th", "Thursday the twenty-eighth", "do piętnastego", "28-go".
/// It is the next such day on or after the meeting day, and never another day: whatever in the phrase disagrees with
/// that day, or may mean another month, leaves the phrase open.
extension ActionDateResolver {
    struct BareDay: Equatable, Sendable {
        var day: Int
        /// The first word that says it.
        var start: Int
        /// Without it the number may be something else ("Thursday 3" may be three o'clock), so it is no day by itself:
        /// it only has to agree with the weekday beside it.
        var isCertain = true
        /// Another number stands right before or after it, which may be its month ("28/11").
        var isBesideNumber = false
        /// Said as a number and not as an ordinal ("28", not "28th"), so it may count something ("do 30 osób").
        var isPlainNumber = false
    }

    /// A month the resolver does not read: cut short ("28th of Jan") or in Roman figures ("28 XI").
    private static let shortMonths: Set<String> = [
        "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec", "sty", "lut", "kwi", "cze",
        "lip", "sie", "wrz", "paz", "lis", "gru", "ii", "iii", "iv", "v", "vi", "vii", "viii", "ix", "x", "xi", "xii",
    ]

    private static let polishSuffixes: Set<String> = ["go", "ego", "giego", "ciego", "tego", "mego", "szego"]
    private static let tens: Set<String> = [
        "twenty", "thirty", "dwudziesty", "dwudziestego", "trzydziesty", "trzydziestego",
    ]
    /// "May" and "maja" are also a verb and a name ("the 28th may work", "do piętnastego, Maja"). After a comma, or
    /// before what only a verb stands before, the word may be no month, and then the day is not certain.
    static func isDoubtfulMay(_ phrase: String) -> Bool {
        let english =
            "first|second|third|(?:four|fif|six|seven|eigh|nin|ten|eleven|twelf|\\p{L}+teen|twentie|thirtie)th"
        let polish =
            "(?:pierwsz|drugi|trzeci|czwart|pi[ąa]t|sz[óo]st|si[óo]dm|[óo]sm|dziewi[ąa]t|dziesi[ąa]t|\\p{L}+nast"
            + "|dwudziest|trzydziest)ego"
        let number = "(?:\\d{1,2}(?:st|nd|rd|th|-?go)?|\(english)|\(polish))"
        let pattern = [
            "\\b\(number)\\s*[,;:.]\\s*(?:may|maja)\\b",
            "\\b\(number)\\s+may\\s+(?:be|not|work|have|need|suit|also|well|still|i|we|you|he|she|they|it)\\b",
            "(?:^|[,;:.!?])\\s*maja\\s*,\\s*\(polish)\\b",
        ].joined(separator: "|")
        return ActionRegex.contains("(?i)(?:\(pattern))", in: phrase)
    }

    /// What is often counted with an ordinal: "the second half", "the 25th anniversary", "drugiego sprintu".
    private static let ordinalNouns =
        "week|half|quarter|one|floor|draft|version|round|stage|phase|sprint|edition|time|thing|anniversary|birthday"
        + "|tydzien|tygodniu|raz|razu|pietr\\w*|etap\\w*|sprint\\w*|wersj\\w*|rund\\w*|faz\\w*|edycj\\w*|rocznic\\w*"
        + "|urodzin\\w*"
    /// Words after a day that are neither date nor clock words: "do piętnastego włącznie".
    private static let afterADay: Set<String> = [
        "wlacznie", "najpozniej", "latest", "bm", "godz", "godzine", "godzinie", "godziny",
    ]
    /// A number of 23 or less before one of these is an hour.
    private static let afterAnHour: Set<String> = [
        "am", "pm", "h", "o", "oclock", "rano", "wieczorem", "in", "po", "popoludniu", "godz",
    ]
    /// A number before one of these counts something.
    private static let countedUnits =
        "tygodni\\w*|weeks?|dni|days?|miesiac\\w*|miesiec\\w*|months?|minut\\w*|godzin\\w*|hours?"

    /// The days of a month among the words that no month name and no year takes (`taken`).
    static func bareDays(in words: [String], except taken: Set<Int>) -> [BareDay] {
        var result: [BareDay] = []
        var index = 0
        while index < words.count {
            let found = taken.contains(index) ? nil : bareDay(in: words, at: index)
            if var day = found?.day, let end = found?.end, (1...31).contains(day.day) {
                // "Do drugiego etapu", "do 30 osób": the word after the number makes it something else than a day.
                if end < words.count, !canFollow(words[end], day) { day.isCertain = false }
                day.isBesideNumber = [index - 1, end].contains {
                    words.indices.contains($0) && words[$0].allSatisfy(\.isNumber)
                }
                result.append(day)
            }
            index = max(found?.end ?? 0, index + 1)
        }
        return result
    }

    /// Any word may follow "the 28th" ("on the 28th for the board", "do dwudziestego ósmego wyślę"). After "the 2nd"
    /// and after a plain number only a word of a date or a clock keeps it a day.
    private static func canFollow(_ word: String, _ day: BareDay) -> Bool {
        guard ActionRegex.fullMatch(ordinalNouns, word) == nil else { return false }
        if belongsToDate(word) || belongsToClock(word) || isDay(word) || afterADay.contains(word) { return true }
        return !day.isPlainNumber && day.day > 3
    }

    private static func bareDay(in words: [String], at index: Int) -> (day: BareDay, end: Int)? {
        let word = words[index]
        let next = index + 1 < words.count ? words[index + 1] : ""
        let previous = index > 0 ? words[index - 1] : ""
        let followsWeekday = isWeekday(previous)
        func found(_ day: Int, words count: Int = 1, isCertain: Bool = true, isPlainNumber: Bool = false) -> (
            day: BareDay, end: Int
        ) {
            (BareDay(day: day, start: index, isCertain: isCertain, isPlainNumber: isPlainNumber), index + count)
        }

        if let match = ActionRegex.fullMatch("(\\d{1,2})(?:st|nd|rd|th|ego|go)", word), match.count > 1,
            let day = match[1].flatMap(Int.init)
        {
            return found(day)
        }
        if word.count <= 2, word.allSatisfy(\.isNumber), let day = Int(word) {
            if polishSuffixes.contains(next) { return found(day, words: 2) }
            if ActionRegex.fullMatch(countedUnits, next) != nil || (day <= 23 && afterAnHour.contains(next)) {
                return nil
            }
            if followsWeekday || previous == "the" { return found(day, isCertain: day > 23, isPlainNumber: true) }
            // No clock shows it.
            let isLimit = day > 23 && ["do", "na", "on", "by", "until", "till", "dnia"].contains(previous)
            return isLimit ? found(day, isPlainNumber: true) : nil
        }

        let compound = tens.contains(word) ? ActionText.ordinalValue([word, next]) : nil
        // "Dwa tysiące dwudziestego siódmego" is a year: its words are passed over, as no day.
        if ["tysiace", "tysiecy", "thousand"].contains(previous) { return found(0, words: compound == nil ? 1 : 2) }
        if let compound { return found(compound, words: 2) }
        if let day = ActionText.polishOrdinal(word) {
            // "Do piętnastego" is a day; "drugi etap" mostly is not.
            return word.hasSuffix("ego") ? found(day) : followsWeekday ? found(day, isCertain: false) : nil
        }
        if let day = ActionText.englishOrdinal(word) {
            if previous == "the" { return found(day) }
            return followsWeekday ? found(day, isCertain: false) : nil
        }
        return nil
    }

    /// The dates of the bare days of a phrase, or `nil` when they are not certain: a word moves or denies the day or
    /// names another month, or a weekday beside it is not the weekday of that date.
    func dates(of bare: [BareDay], in words: [String], weekdays: Set<Int>) -> Set<ActionDay>? {
        var result: Set<ActionDay> = []
        for day in bare {
            guard !day.isBesideNumber, !Self.isMoved(wordsBefore: words[..<day.start]),
                let date = next(dayOfMonth: day.day)
            else {
                return nil
            }
            result.insert(date)
        }
        for (index, word) in words.enumerated() {
            if Self.isMonthName(word) || Self.shortMonths.contains(word) { return nil }
            guard ActionRegex.fullMatch("months?|miesiac\\w*|miesiec\\w*", word) != nil else { continue }
            switch index > 0 ? words[index - 1] : "" {
            case "the", "of", "end", "konca", "koniec", "koncu": continue
            case "this", "tego", "biezacego":
                guard result.allSatisfy({ $0.month == meetingDay.month && $0.year == meetingDay.year }) else {
                    return nil
                }
            default: return nil
            }
        }
        guard !weekdays.isEmpty else { return result }
        // "Friday or the 28th" offers two days, and a weekday of another date contradicts the number.
        let offersAnother = words.contains { Self.alternatives.contains($0) && $0 != "nie" && $0 != "not" }
        return !offersAnother && Set(result.map(\.weekday)) == weekdays ? result : nil
    }

    /// "After the 28th", "not on the 28th", "każdego piętnastego": the day said is not the day meant, or not one day.
    private static func isMoved(wordsBefore: ArraySlice<String>) -> Bool {
        let moved: Set<String> = [
            "after", "before", "po", "przed", "since", "past", "every", "each", "co", "kazdego", "kazdy", "last",
            "zeszlego", "ubieglego", "minionego", "poprzedniego",
        ]
        if let word = wordsBefore.reversed().first(where: { !["the", "on", "dnia"].contains($0) }),
            moved.contains(word)
        {
            return true
        }
        let small: Set<String> = ["the", "on", "by", "na", "w", "we", "do", "dnia"]
        let word = wordsBefore.reversed().first { !small.contains($0) }
        return word == "nie" || word == "not"
    }

    /// The first date with this day of the month that is not before the meeting. A month without it is passed over.
    private func next(dayOfMonth day: Int) -> ActionDay? {
        var year = meetingDay.year
        var month = meetingDay.month
        for _ in 0...12 {
            if let date = ActionDay(year: year, month: month, day: day), date >= meetingDay { return date }
            (year, month) = month == 12 ? (year + 1, 1) : (year, month + 1)
        }
        return nil
    }
}
