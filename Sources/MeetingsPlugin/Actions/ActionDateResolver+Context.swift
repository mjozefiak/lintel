/// The words around a day: those that move it to another day, so that the phrase gives none, and those of its sentence
/// that take it back. An empty date is filled in by the user; a wrong one goes unnoticed.
extension ActionDateResolver {
    /// The folded words of a text, and the words a clause ends after.
    static func clauseWords(_ text: String) -> (words: [String], breaks: Set<Int>) {
        let folded = ActionText.folded(text)
        let breaks = folded.ranges.indices.dropLast().filter { index in
            folded.gap(before: index + 1, in: text).contains {
                $0 == "\n" || !$0.properties.isWhitespace && !"'’-".unicodeScalars.contains($0)
            }
        }
        return (folded.tokens, Set(breaks))
    }

    /// The words as one string with a space at both ends, and "|" where a clause ends, so that no pattern of words
    /// that belong together matches across it.
    static func marked(_ words: [String], breaks: Set<Int>) -> String {
        " "
            + words.enumerated().map { breaks.contains($0.offset) ? $0.element + " |" : $0.element }
            .joined(separator: " ") + " "
    }

    // MARK: Words that move a day

    /// "Three weeks from Friday", "Friday week", "every other Friday", "the Monday after Christmas", "po świętach w
    /// piątek", "between Monday and Wednesday".
    static func movesTheDay(_ words: [String]) -> Bool {
        let text = " " + words.joined(separator: " ") + " "
        let count = "(?:a|one|two|three|\\d{1,2}|couple of|few)"
        let period = "swietach|swietami|nowym roku|christmas|new year|easter|holidays"
        let patterns = [
            " \(count) weeks? (?:from|on) (?:(?:the|this|next|coming|following) )*(?:\(dayWords)) ",
            " (?:tydzien|tygodnie|tygodni) od (?:\(dayWords)) ",
            " (?:\(weekdayWords)) week ",
            " (?:co|every|each|kazd\\w*) (?:other |second |drugi\\w* |trzeci\\w* )?(?:\(weekdayWords)) ",
            " (?:po|przed|after|before) (?:the )?(?:\(period)) (?:(?:w|we|on|the) )?(?:\(weekdayWords)) ",
            " (?:between|miedzy|pomiedzy) (?:the )?(?:\(dayWords)) ",
        ]
        if patterns.contains(where: { ActionRegex.contains($0, in: text) }) { return true }
        // "After" or "before" behind a weekday, unless an hour or a part of that day follows.
        let fillers: Set<String> = ["zaraz", "tuz", "jeszcze", "od", "razu", "right", "just", "straight", "shortly"]
        return words.indices.contains { index in
            guard isWeekday(words[index]) else { return false }
            var next = index + 1
            while next < words.count, fillers.contains(words[next]) { next += 1 }
            guard next < words.count, ["po", "przed", "after", "before"].contains(words[next]) else { return false }
            // "The Monday after the demo" is another Monday than "on Monday after the demo".
            let isThatOne = index > 0 && words[index - 1] == "the"
            return !isTimeOfDay(words, at: next + 1, orMeeting: !isThatOne)
        }
    }

    /// Whether what stands here is a part of the weekday itself: an hour, lunch, or with `orMeeting` a meeting.
    private static func isTimeOfDay(_ words: [String], at index: Int, orMeeting: Bool) -> Bool {
        var index = index
        if index < words.count, ["the", "a", "our", "my", "this"].contains(words[index]) { index += 1 }
        guard index < words.count else { return false }
        let next = index + 1 < words.count ? words[index + 1] : ""
        // "After 3 days" and "after 20 December" are other days.
        if isMonthName(next) || ActionRegex.fullMatch("days?|dni|weeks?|tygodni\\w*", next) != nil { return false }
        let parts =
            "poludni\\w*|popoludni\\w*|polnocy|noon|midday|midnight|obied\\w*|obiad\\w*|lunch\\w*|pracy|work|prostu"
            + "|godzin\\w*|kwadrans\\w*|\\d{1,2}(?:[.:]\\d{2})?(?:am|pm|h)?"
        return ActionRegex.fullMatch(parts, words[index]) != nil || hour(in: words, at: index) != nil
            || orMeeting && ActionRegex.fullMatch(meetingWords, words[index]) != nil
    }

    static let meetingWords =
        "spotkani\\w*|zebrani\\w*|standup\\w*|daily|meeting|call\\w*|demo|retro\\w*|sync|planning\\w*|weekend\\w*"

    /// A month with no day of it beside: "w piątek w styczniu", "a Monday in January". The weekday is not the next one
    /// then, and nothing says which.
    static func namesAMonthAlone(_ words: [String]) -> Bool {
        let before: Set<String> = [
            "in", "of", "next", "this", "w", "we", "przyszlego", "przyszlym", "tego", "tym",
        ]
        return words.enumerated().contains { index, word in
            guard isMonthName(word) else { return false }
            let previous = index > 0 ? words[index - 1] : ""
            // "Friday I may call" and "w piątek Maja przyjdzie" name no month.
            if ["may", "maj", "maja"].contains(word) { return ["in", "of", "next", "this"].contains(previous) }
            return word.hasSuffix("u") || word == "lutym" || word == "listopadzie" || before.contains(previous)
        }
    }

    // MARK: Weeks from a day

    /// "A week from Friday", "two weeks from tomorrow".
    struct WeeksFromADay: Equatable, Sendable {
        var words: Range<Int>
        /// Two on a Friday, when "Friday" may be today.
        var days: Set<ActionDay>
        /// The words before it may make it a length or a rate: "for a week from Friday", "twice a week from Friday".
        var isCertain: Bool
    }

    func weeksFromADay(in words: [String], breaks: Set<Int>) -> [WeeksFromADay] {
        guard words.count > 3 else { return [] }
        return (0..<words.count - 3).compactMap { start in
            guard let weeks = ["a": 1, "one": 1, "two": 2][words[start]], ["week", "weeks"].contains(words[start + 1]),
                words[start + 2] == "from", !(start..<start + 3).contains(where: breaks.contains)
            else { return nil }
            let bases: [ActionDay]
            switch words[start + 3] {
            case "today": bases = [meetingDay]
            case "tomorrow": bases = [meetingDay.adding(days: 1)]
            case let word:
                guard let weekday = Self.enWeekdays.firstIndex(of: word) else { return nil }
                let next = Self.nextWeekday(base: meetingDay, weekday: weekday)
                bases = weekday == meetingDay.weekday ? [meetingDay, next] : [next]
            }
            var before = words[max(0, start - 3)..<start]
            if let end = before.indices.last(where: breaks.contains) { before = before[(end + 1)...] }
            return WeeksFromADay(
                words: start..<start + 4, days: Set(bases.map { $0.adding(days: 7 * weeks) }),
                isCertain: !before.contains(where: Self.countsPerWeek)
                    && !(before.last.map(Self.beforeALength.contains) ?? false))
        }
    }

    /// "Two drafts a week", "once a week", "20 hours a week".
    private static func countsPerWeek(_ word: String) -> Bool {
        ["once", "twice", "times", "hours", "days", "every", "each", "per"].contains(word)
            || word.allSatisfy(\.isNumber) || ActionText.cardinal(word) != nil
    }

    /// Before "a week from Friday" these give how long it takes, about when it is, or another day.
    private static let beforeALength: Set<String> = [
        "for", "off", "take", "takes", "taking", "spend", "last", "lasts", "half", "within", "over", "about", "around",
        "roughly", "almost", "after", "before", "until", "till", "not", "than", "have", "has", "had", "get", "got",
        "need", "needs", "give", "gives", "want", "another",
    ]

    /// Whether the clause tells something done once, so that "two weeks from Monday" can only be its day. "I'll be on
    /// leave two weeks from Monday" and "a week from Monday to test it" may also be a length that starts on Monday:
    /// two readings, which leave the date to the user (spec rule 6). Only the words known to happen at one moment
    /// count, so a verb that is missing here costs an empty field and never a wrong date.
    private static func isDoneOnce(_ counted: WeeksFromADay, in words: [String], breaks: Set<Int>) -> Bool {
        let start = words.indices.last { $0 < counted.words.lowerBound && breaks.contains($0) }.map { $0 + 1 } ?? 0
        let end = words.indices.first { $0 >= counted.words.upperBound - 1 && breaks.contains($0) } ?? words.count - 1
        let clause = words[start...end]
        let after = words[counted.words.upperBound...]
        let happensOnce =
            clause.contains(where: momentVerbs.contains)
            || clause.contains(where: bookingVerbs.contains) && isHour(after, breaks: breaks)
        return happensOnce && !clause.contains(where: lengthWords.contains)
            && after.first.map(rangeEnds.contains) != true
    }

    /// A verb whose result lasts is left out, because the weeks may be how long: "close the office", "share the desk",
    /// "put Anna on support", "set the price", "run the pilot", "move it two weeks from Monday".
    private static let momentVerbs: Set<String> = [
        "send", "resend", "forward", "file", "call", "email", "mail", "message", "ping", "submit", "deliver", "post",
        "publish", "release", "ship", "launch", "meet", "sign", "create", "start", "finish", "pay", "order", "announce",
    ]
    /// What is booked may last too ("book the lab two weeks from Monday"), but an hour after the day makes it a day:
    /// "book the room a week from Friday at nine".
    private static let bookingVerbs: Set<String> = ["book", "schedule"]

    /// "At nine", "at 9:30", "at nine in the morning"; not "at two sites".
    private static func isHour(_ after: ArraySlice<String>, breaks: Set<Int>) -> Bool {
        let start = after.startIndex
        guard after.count > 1, after[start] == "at", !breaks.contains(start - 1) else { return false }
        let hour = after[start + 1]
        if ActionRegex.fullMatch("noon|\\d{1,2}[:.]\\d{2}(?:am|pm)?|\\d{1,2}(?:am|pm)", hour) != nil { return true }
        // A bare number may count something, so only the words of a clock follow it.
        guard hour.allSatisfy(\.isNumber) || ActionText.cardinal(hour) != nil else { return false }
        guard after.count > 2, !breaks.contains(start + 1) else { return true }
        let next = after[start + 2]
        return ["am", "pm", "o", "oclock", "sharp", "in"].contains(next) || ActionText.cardinal(next) != nil
    }

    static let lengthWords: Set<String> = [
        "leave", "away", "off", "vacation", "holiday", "holidays", "pto", "sabbatical", "trip", "busy", "free", "until",
        "till", "through",
    ]
    private static let rangeEnds: Set<String> = ["to", "until", "till", "through"]

    // MARK: The next week

    /// The weekdays a phrase puts into the next week ("Friday next week", "za tydzień w piątek"), by weekday.
    func daysOfNextWeek(in marked: String) -> [Int: ActionDay] {
        var result: [Int: ActionDay] = [:]
        let next = "next week|w przyszlym tygodniu|w nastepnym tygodniu|za tydzien|in a week|in one week"
        let later = meetingDay.adding(days: 7)
        for (index, pattern) in (Self.plWeekdays + Self.enWeekdays).enumerated() {
            let regex =
                " (?:\(next)|a week from now) (?:(?:on|w|we|the) )?(?:\(pattern)) | (?:\(pattern)) (?:\(next)) "
            guard ActionRegex.contains(regex, in: marked) else { continue }
            result[index % 7] = later.adding(days: index % 7 - later.weekday)
        }
        return result
    }

    // MARK: A date in digits

    /// "3.12" and "do 3.1" are dates; "wersję 2.1" and "release 3.12" are not.
    static func isNumericDate(_ words: [String], at index: Int, month: String, hasYear: Bool) -> Bool {
        if hasYear { return true }
        guard index > 0 else { return true }
        let previous = words[index - 1]
        let versions =
            "wersj\\w*|version\\w*|v|release\\w*|build\\w*|ios|android|python|punkt\\w*|rozdzial\\w*|chapter|section"
        if ActionRegex.fullMatch(versions, previous) != nil { return false }
        // With one digit for the month only a word that introduces a date makes it one.
        let introducers: Set<String> = [
            "od", "dnia", "dniu", "till", "until", "from", "termin", "terminu", "deadline", "due", "date", "data",
            "dzien",
        ]
        return month.count == 2 || belongsToDate(previous) || isDay(previous) || introducers.contains(previous)
    }

    // MARK: The sentence

    /// Words that take something said before back and put another thing in its place.
    static let takingBack: Set<String> = [
        "mean", "meant", "actually", "rather", "sorry", "wait", "instead", "raczej", "jednak", "lepiej", "zamiast",
        "poprawka",
    ]
    /// Those, and the words that say which was meant.
    private static let corrections = takingBack.union([
        "specifically", "exactly", "precisely", "konkretnie", "wlasciwie", "najlepiej", "czyli", "znaczy", "tzn",
        "tj", "dokladnie",
    ])

    /// Whether the sentence that holds the phrase leaves this date in doubt: it takes the day back in words of
    /// correction ("Friday, no, Monday", "w czwartek, a konkretnie dwudziestego ósmego"), it gives a range of days, or
    /// it has a "may" that may be no month. A day that is only a reason or a purpose ("bo piętnastego mam urlop")
    /// changes nothing.
    func isDoubted(_ date: ActionDay, by sentence: String) -> Bool {
        guard !Self.isDoubtfulMay(sentence) else { return true }
        let (words, breaks) = Self.clauseWords(sentence)
        // The phrase may be cut out of "twice a week from Friday" or "on leave a week from Friday".
        // "Two weeks from tomorrow, that's Thursday the 15th" is that day, when the sentence names no other.
        let named = mentions(in: words, breaks: breaks)
        let again = countsBesideTheirDates(in: words, breaks: breaks).first { pair in
            pair.day == date && named.allSatisfy { pair.said.overlaps($0.words) || $0.day == date }
        }
        let isLength = weeksFromADay(in: words, breaks: breaks).contains {
            $0.days.contains(date) && $0.words.lowerBound != again?.count.lowerBound
                && !($0.isCertain && Self.isDoneOnce($0, in: words, breaks: breaks))
        }
        if isLength { return true }
        let day =
            "(?:(?:poniedzial|wtor|srod|czwart|piat|sobot|niedziel)\\w*|monday|tuesday|wednesday|thursday|friday"
            + "|saturday|sunday|tomorrow|today|jutr\\w*|\\d{1,2}(?:st|nd|rd|th)|\\w+(?:ego|nastym|dziestym))"
        let range = " (?:between|miedzy|pomiedzy) (?:the )?\(day) (?:and|a|i) (?:(?:the|w|we) )?\(day) "
        if ActionRegex.contains(range, in: " " + words.joined(separator: " ") + " ") { return true }

        let reasons: Set<String> = [
            "bo", "poniewaz", "gdyz", "zeby", "aby", "because", "since", "so", "as", "cause", "cuz",
        ]
        var previous: Int?
        for mention in named where again?.said.overlaps(mention.words) != true {
            if let previous, previous <= mention.words.lowerBound, mention.day != date {
                let between = words[previous..<mention.words.lowerBound]
                // "Friday, no, let's do Monday": a "no" that stands by itself.
                let isCorrected =
                    between.contains(where: Self.corrections.contains)
                    || between.indices.contains { ["no", "nie"].contains(words[$0]) && breaks.contains($0) }
                    || Self.isSaidAgain(words, at: mention.words.lowerBound, after: previous)
                if isCorrected, !between.contains(where: reasons.contains) {
                    return true
                }
            }
            previous = mention.words.upperBound
        }
        return false
    }

    /// Whether the sentence names a day other than this one, in words that are a day by themselves.
    func namesAnotherDay(than date: ActionDay, in sentence: String) -> Bool {
        let (words, breaks) = Self.clauseWords(sentence)
        return mentions(in: words, breaks: breaks).contains { $0.day != date }
    }

    /// "No", "nie", "that is" and "to będzie" take a day back only right before the other one: "Friday, no, Monday",
    /// but not "nie czekam do piątku" or "that is due Monday".
    private static func isSaidAgain(_ words: [String], at day: Int, after previous: Int) -> Bool {
        var index = day - 1
        while index >= previous, ["w", "we", "na", "do", "on", "the", "by", "at", "a", "to"].contains(words[index]) {
            index -= 1
        }
        guard index >= previous else { return false }
        if ["no", "nie", "not"].contains(words[index]) { return true }
        let pair = words[max(index - 1, 0)...index].joined(separator: " ")
        return ["that is", "that s", "which is", "which s", "to jest", "to bedzie", "it is", "it s"].contains(pair)
    }

    /// Whether the text puts this day aside: another stands in its place ("nie w środę, tylko w czwartek", "zamiast
    /// środy", "ze środy na czwartek", "instead of Wednesday") or it is said not to work ("środa odpada", "Wednesday
    /// is off"). Reading a day so when it was not meant costs only the suggestion of it (LIN-124).
    func replaces(_ day: ActionDay, in text: String) -> Bool {
        let (words, breaks) = Self.clauseWords(text)
        return mentions(in: words, breaks: breaks).contains { mention in
            guard mention.day == day || Self.weekday(words[mention.words.lowerBound]) == day.weekday else {
                return false
            }
            return Self.isPutAside(words, breaks: breaks, before: mention.words.lowerBound)
                || Self.isRuledOut(words, breaks: breaks, after: mention.words.upperBound - 1)
        }
    }

    /// The word before the day, past a preposition and within its clause: "No, Friday" takes nothing from Friday.
    private static func isPutAside(_ words: [String], breaks: Set<Int>, before day: Int) -> Bool {
        let between: Set<String> = [
            "w", "we", "na", "do", "od", "on", "the", "by", "at", "a", "this", "next", "ten", "te", "ta", "tym",
        ]
        var index = day - 1
        while index >= 0, !breaks.contains(index), between.contains(words[index]) { index -= 1 }
        guard index >= 0, !breaks.contains(index) else { return false }
        let previous = index > 0 ? words[index - 1] : ""
        // "A week from Friday" counts from that day.
        if words[index] == "from" { return !["week", "weeks", "day", "days"].contains(previous) }
        // "Z piątku" is from Friday; "że piątek", folded to the same letters, is not.
        if ["z", "ze"].contains(words[index]) {
            return ["ku", "dy", "ty", "li", "ego", "jutra"].contains { words[day].hasSuffix($0) }
        }
        return ["nie", "not", "zamiast"].contains(words[index])
            || ["instead of", "rather than"].contains("\(previous) \(words[index])")
    }

    private static func isRuledOut(_ words: [String], breaks: Set<Int>, after day: Int) -> Bool {
        let between: Set<String> = ["jednak", "akurat", "raczej", "mi", "nam", "is", "s"]
        var index = day
        while index + 1 < words.count, !breaks.contains(index), between.contains(words[index + 1]) { index += 1 }
        guard index + 1 < words.count, !breaks.contains(index) else { return false }
        let next = words[index + 1]
        if ["odpada", "off", "out", "doesn", "doesnt", "won", "wont", "cannot", "isn", "isnt"].contains(next) {
            return true
        }
        // "W środę nie później niż o dziesiątej" is that Wednesday.
        let after = index + 2 < words.count ? words[index + 2] : ""
        return ["nie", "not"].contains(next) && !["pozniej", "wczesniej", "later", "earlier"].contains(after)
    }

    /// Every day a sentence names, in order.
    private func mentions(in words: [String], breaks: Set<Int>) -> [(words: Range<Int>, day: ActionDay)] {
        var result: [(words: Range<Int>, day: ActionDay)] = []
        var taken: Set<Int> = []
        for (index, word) in words.enumerated() {
            guard let month = Self.monthIndexOfWord(word) else { continue }
            var own: Set<Int> = []
            let days =
                Self.days(before: index, in: words, taking: &own) + Self.days(after: index, in: words, taking: &own)
            taken.formUnion(own)
            for said in days {
                if let date = year(for: month, day: said, base: meetingDay) {
                    result.append((min(index, own.min() ?? index)..<max(index, own.max() ?? index) + 1, date))
                }
            }
        }
        for bare in Self.bareDays(in: words, except: taken, breaks: breaks) where bare.isCertain {
            if let date = next(dayOfMonth: bare.day) { result.append((bare.start..<bare.start + 1, date)) }
        }
        for (index, word) in words.enumerated() where Self.isDay(word) {
            let date: ActionDay? =
                switch word {
                case "tomorrow", "jutro", "jutra": meetingDay.adding(days: 1)
                case "pojutrze": meetingDay.adding(days: 2)
                case "today", "dzis", "dzisiaj": meetingDay
                default:
                    (Self.plWeekdays + Self.enWeekdays).firstIndex { ActionRegex.fullMatch($0, word) != nil }
                        .map { Self.nextWeekday(base: meetingDay, weekday: $0 % 7) }
                }
            if let date { result.append((index..<index + 1, date)) }
        }
        return result.sorted { $0.words.lowerBound < $1.words.lowerBound }
    }
}
