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
        /// Said as a Polish ordinal ("piętnastego", "28-go").
        var isPolish = false
        /// Nothing says whether it is a day or a count ("w czwartek 28 spotkanie"), so the phrase gives no date.
        var isUnclear = false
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
    /// "May" and "maja" are also a verb and a name ("the 28th may work", "do piętnastego Maja pomoże"). After a comma,
    /// before a word the verb could stand before, or written with the capital letter of a name, the word may be no
    /// month, and then the day is not certain.
    static func isDoubtfulMay(_ phrase: String) -> Bool {
        let english =
            "first|second|third|(?:four|fif|six|seven|eigh|nin|ten|eleven|twelf|\\p{L}+teen|twentie|thirtie)th"
        let polish =
            "(?:pierwsz|drugi|trzeci|czwart|pi[ąa]t|sz[óo]st|si[óo]dm|[óo]sm|dziewi[ąa]t|dziesi[ąa]t|\\p{L}+nast"
            + "|dwudziest|trzydziest)ego"
        let number = "(?:\\d{1,2}(?:st|nd|rd|th|-?go)?|\(english)|\(polish))"
        let pattern = [
            "\\b\(number)\\s*[,;:.]\\s*(?:may|maja)\\b",
            // "28 May at 3" and "28 May 2027" are dates; "the 28th may clash" is not.
            "\\b\(number)\\s+may\\s+(?!(?:at|around)\\b)\\p{L}",
            "(?:^|[,;:.!?])\\s*maja\\s*,\\s*\(polish)\\b",
        ].joined(separator: "|")
        // The month is written in lower case in Polish, a person's name is not.
        let name = "(?<![\\p{L}\\p{N}])(?i:\(number))\\s+Maja\\b"
        return ActionRegex.contains("(?i)(?:\(pattern))", in: phrase) || ActionRegex.contains(name, in: phrase)
    }

    // MARK: What follows a number

    /// What is counted or ordered with a number: "the second half", "drugiego dnia", "czwartego kwartału".
    private static let ordinalNouns =
        "week|weeks|day|days|month|months|year|years|half|quarter|one|floor|draft|version|round|stage|phase|sprint"
        + "|edition|time|thing|anniversary|birthday|meeting|call|sync|standup|demo|review|release|milestone|deadline"
        + "|tydzien|tygodni\\w*|dnia|miesiac\\w*|miesiec\\w*|roku|lat|lata|kwartal\\w*|spotkani\\w*|raz|razu"
        + "|pietr\\w*|etap\\w*|sprint\\w*|wersj\\w*|rund\\w*|faz\\w*|edycj\\w*|rocznic\\w*|urodzin\\w*"
    /// Words after a day that are neither date nor clock words: "do piętnastego włącznie".
    private static let afterADay: Set<String> = [
        "wlacznie", "najpozniej", "latest", "earliest", "bm", "godz", "godzine", "godzinie", "godziny",
    ]
    /// Words no number counts: they begin something else after "the 28th".
    private static let englishAfterADay: Set<String> = [
        "a", "about", "after", "again", "also", "an", "and", "any", "are", "around", "as", "at", "be", "because",
        "been", "before", "but", "by", "can", "cannot", "could", "d", "did", "do", "does", "for", "from", "had",
        "has", "have", "he", "her", "here", "him", "his", "how", "i", "if", "in", "instead", "into", "is", "it",
        "its", "just", "let", "ll", "m", "may", "maybe", "me", "might", "must", "my", "no", "not", "now", "of", "off",
        "ok", "okay", "on", "once", "only", "or", "our", "out", "over", "please", "re", "s", "shall", "she", "should",
        "since", "so", "still", "than", "thanks", "that", "the", "their", "them", "then", "there", "these", "they",
        "this", "those", "though", "through", "till", "to", "too", "unless", "until", "up", "us", "ve", "was", "we",
        "were", "what", "when", "where", "which", "while", "who", "will", "with", "would", "yet", "you", "your",
        "everyone", "everybody", "someone", "somebody", "anyone", "nobody", "everything", "nothing",
        // Verbs said right after a day, also those that end like a plural.
        "add", "book", "bring", "call", "check", "come", "comes", "create", "deliver", "ends", "file", "finish",
        "fits", "get", "gets", "give", "go", "goes", "handle", "join", "looks", "make", "means", "meet", "move",
        "need", "needs", "plan", "post", "prepare", "put", "schedule", "see", "seems", "send", "set", "share",
        "ship", "sign", "sounds", "starts", "submit", "suits", "take", "try", "update", "want", "work", "works",
        "write",
    ]
    private static let polishAfterADay: Set<String> = [
        "a", "albo", "ale", "bez", "bo", "chyba", "czy", "da", "dla", "do", "i", "ja", "jak", "jednak", "jest", "juz",
        "lub", "ma", "mam", "mamy", "mozemy", "mozna", "musimy", "musze", "my", "na", "nad", "nie", "niz", "o", "od",
        "on", "ona", "one", "oni", "oraz", "po", "pod", "powinien", "powinna", "przed", "przez", "przy", "sa", "sie",
        "tak", "tez", "to", "trzeba", "tylko", "u", "w", "we", "wiec", "z", "za", "ze", "zeby", "aby", "tu", "tam",
        // "Dwudziestego ósmego tego miesiąca": whose month it is, not what is counted.
        "tego", "biezacego", "przyszlego", "nastepnego",
    ]
    /// Things that are counted, as far as a plain number beside a weekday or an hour goes: "w czwartek 17 osób".
    static let countedThings =
        "\\w+ow|osob\\w*|sztuk\\w*|krzes\\w*|faktur\\w*|ofert\\w*|raport\\w*|klient\\w*|zamowien\\w*|stron\\w*"
        + "|miejsc\\w*|zadan\\w*|paczek|procent|zl|zlotych|euro|people|guests|staff|percent|\\p{L}{3,}s"

    private enum Follower {
        /// The number stays a day.
        case keeps
        /// The number counts or orders this word.
        case counts
        case unclear
    }

    private static func follower(_ word: String, then next: String?, of day: BareDay) -> Follower {
        if ActionRegex.fullMatch(ordinalNouns, word) != nil { return .counts }
        // "The first two items"; "on the 28th 3 pm".
        if word.allSatisfy(\.isNumber) || ActionText.cardinal(word) != nil {
            return next.map(["am", "pm", "o", "oclock", "clock"].contains) != false ? .keeps : .unclear
        }
        if afterADay.contains(word) || englishAfterADay.contains(word) && !day.isPolish { return .keeps }
        if day.isPlainNumber {
            if polishAfterADay.contains(word) || belongsToDate(word) || belongsToClock(word) || isDay(word) {
                return .keeps
            }
            // A verb of the first person plural or of the past ("mamy", "robimy", "miałem"), or of a task.
            if ActionRegex.fullMatch("\\w+(?:emy|imy|ymy|lem|lam)", word) != nil || ActionAssignment.isTaskVerb(word) {
                return .keeps
            }
            return ActionRegex.fullMatch(countedThings, word) != nil ? .counts : .unclear
        }
        if belongsToDate(word) || belongsToClock(word) || isDay(word) || isMonthName(word) { return .keeps }
        if !day.isPolish { return word.hasSuffix("ly") ? .keeps : .unclear }
        // A noun that agrees with "piętnastego" ends in -a or -u, an adjective before it in -ego. Nothing else can be
        // what is counted.
        if polishAfterADay.contains(word) { return .keeps }
        // A feminine noun in the nominative is who or what comes next, never what is counted: "do piętnastego firma".
        if ActionRegex.fullMatch("\\w+(?:cja|sja|zja|tura|mowa)|firma|ekipa|agencja|ksiegowa|szefowa|sama", word) != nil
        {
            return .keeps
        }
        return ["a", "u", "ego"].contains { word.hasSuffix($0) } ? .counts : .keeps
    }

    /// A number of 23 or less before one of these is an hour.
    private static let afterAnHour: Set<String> = [
        "am", "pm", "h", "o", "oclock", "rano", "wieczorem", "in", "po", "popoludniu", "godz",
    ]
    /// A number before one of these counts something.
    private static let countedUnits =
        "tygodni\\w*|weeks?|dni|days?|miesiac\\w*|miesiec\\w*|months?|minut\\w*|godzin\\w*|hours?"

    /// The days of a month among the words that no month name and no year takes (`taken`). A clause ends after each
    /// word of `breaks`.
    static func bareDays(in words: [String], except taken: Set<Int>, breaks: Set<Int>) -> [BareDay] {
        var result: [BareDay] = []
        var index = 0
        while index < words.count {
            let found = taken.contains(index) ? nil : bareDay(in: words, at: index)
            if var day = found?.day, let end = found?.end, (1...31).contains(day.day) {
                var follows = Follower.keeps
                if end < words.count, !breaks.contains(end - 1) {
                    let next = end + 1 < words.count && !breaks.contains(end) ? words[end + 1] : nil
                    follows = follower(words[end], then: next, of: day)
                }
                // "W czwartek 17 osób" counts people; "do drugiego etapu" orders a stage, which may only be read
                // beside the weekday it agrees with.
                if follows == .counts, day.isPlainNumber {
                    index = end
                    continue
                }
                if follows != .keeps { day.isCertain = false }
                day.isUnclear = follows == .unclear && day.isPlainNumber
                day.isBesideNumber = [index - 1, end].contains {
                    words.indices.contains($0) && words[$0].allSatisfy(\.isNumber)
                }
                result.append(day)
            }
            index = max(found?.end ?? 0, index + 1)
        }
        return result
    }

    /// "Piętnastego pierwszego" is 15 January: a day and the number of its month, both as Polish ordinals. The words
    /// of each pair are added to `taken`.
    static func numberedMonths(
        in words: [String], breaks: Set<Int>, taking taken: inout Set<Int>
    ) -> [(month: Int, day: Int)] {
        var result: [(month: Int, day: Int)] = []
        var index = 0
        while index < words.count {
            guard !taken.contains(index), let found = bareDay(in: words, at: index), found.day.isPolish,
                !found.day.isPlainNumber, (1...31).contains(found.day.day), found.end < words.count,
                !taken.contains(found.end), !breaks.contains(found.end - 1), words[found.end].hasSuffix("ego"),
                let month = ActionText.polishOrdinal(words[found.end]), month <= 12
            else {
                index += 1
                continue
            }
            let end = found.end + 1
            // "Do piętnastego pierwszego etapu" numbers no month.
            if end < words.count, !breaks.contains(end - 1),
                follower(words[end], then: nil, of: found.day) != .keeps
            {
                index += 1
                continue
            }
            result.append((month, found.day.day))
            taken.formUnion(index..<end)
            index = end
        }
        return result
    }

    private static func bareDay(in words: [String], at index: Int) -> (day: BareDay, end: Int)? {
        let word = words[index]
        let next = index + 1 < words.count ? words[index + 1] : ""
        let previous = index > 0 ? words[index - 1] : ""
        let followsWeekday = isWeekday(previous)
        func found(
            _ day: Int, words count: Int = 1, isCertain: Bool = true, isPlainNumber: Bool = false,
            isPolish: Bool = false
        ) -> (day: BareDay, end: Int) {
            let bare = BareDay(
                day: day, start: index, isCertain: isCertain, isPlainNumber: isPlainNumber, isPolish: isPolish)
            return (bare, index + count)
        }

        if let match = ActionRegex.fullMatch("(\\d{1,2})(?:st|nd|rd|th|ego|go)", word), match.count > 1,
            let day = match[1].flatMap(Int.init)
        {
            return found(day, isPolish: word.hasSuffix("go"))
        }
        if word.count <= 2, word.allSatisfy(\.isNumber), let day = Int(word) {
            if polishSuffixes.contains(next) { return found(day, words: 2, isPolish: true) }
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
        if let compound { return found(compound, words: 2, isPolish: word.hasSuffix("go")) }
        if let day = ActionText.polishOrdinal(word) {
            // "Do piętnastego" is a day; "drugi etap" mostly is not.
            return word.hasSuffix("ego")
                ? found(day, isPolish: true) : followsWeekday ? found(day, isCertain: false, isPolish: true) : nil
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
            guard !day.isBesideNumber, !day.isUnclear, !Self.isMoved(wordsBefore: words[..<day.start]),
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
    func next(dayOfMonth day: Int) -> ActionDay? {
        var year = meetingDay.year
        var month = meetingDay.month
        for _ in 0...12 {
            if let date = ActionDay(year: year, month: month, day: day), date >= meetingDay { return date }
            (year, month) = month == 12 ? (year + 1, 1) : (year, month + 1)
        }
        return nil
    }
}
