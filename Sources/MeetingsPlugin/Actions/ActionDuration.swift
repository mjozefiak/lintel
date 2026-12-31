import Foundation

/// The lengths of time said in a line, in minutes: "30 minut", "trzydzieści minut", "na godzinę", "półtorej godziny",
/// "an hour and a half". They confirm the length a model gave an event and never choose one, so a form that is missing
/// here only leaves the end of the event to the user. A point in time or a rhythm is no length: "za godzinę", "godzinę
/// temu", "co godzinę", "in an hour", "an hour ago", "every hour". When a model gave an event no length, the same
/// reading keeps Lintel's half hour off a card whose meeting said one (`ActionGuard`). Pure.
enum ActionDuration {
    private static let minutes: Set<String> = ["minut", "minuty", "minute", "minutes", "min"]
    /// After a number; one hour is also said without one.
    private static let hours: Set<String> = ["godziny", "godzin", "hour", "hours"]
    private static let oneHour: Set<String> = ["godzine", "godzina"]

    /// Before a length, at most these words from it.
    private static let notBefore: Set<String> = [
        "za", "co", "o", "od", "po", "przed", "in", "within", "every", "each", "after", "before", "by", "since", "of",
        "per",
    ]
    private static let fillers: Set<String> = [
        "jakies", "jakas", "okolo", "niecala", "niecale", "mniej", "wiecej", "niz", "jeszcze", "about", "around",
        "roughly", "another", "less", "more", "than",
    ]
    private static let notAfter: Set<String> = ["temu", "ago", "earlier", "later", "wczesniej", "pozniej"]
    /// "Godzinę przed spotkaniem" is a point in time, "na godzinę po obiedzie" a length.
    private static let notAfterAlone: Set<String> = ["przed", "po", "before", "after"]

    /// Lengths no number is read from: a card with one asks rather than take a length of Lintel's.
    private static let vague: Set<String> = ["godzinke", "godzinka", "godzinki", "kwadrans", "kwadranse", "kwadransik"]
    private static let vaguePairs: Set<[String]> = [
        ["caly", "dzien"], ["pol", "dnia"], ["all", "day"], ["half", "day"],
    ]

    static func isVague(_ words: [String]) -> Bool {
        words.contains(where: vague.contains)
            || zip(words, words.dropFirst()).contains { vaguePairs.contains([$0, $1]) }
    }

    /// A word about how long, whether or not a length is read from it. "Za godzinę" says when, "o godzinie 14" names
    /// the hour and "dzień dobry" greets.
    static func speaksOfLength(_ word: String, after previous: String, before next: String) -> Bool {
        if ["za", "co"].contains(previous) { return false }
        if word.hasPrefix("godzin"), next.first?.isNumber == true { return false }
        if word == "dzien", next.hasPrefix("dobr") { return false }
        return ["godzin", "dniow", "calodzien", "kwadrans", "hour", "quarter", "minut"].contains(where: word.contains)
            || word.hasPrefix("dzien") || word.hasPrefix("day") || word.hasSuffix("-day") || word == "allday"
    }

    /// `words`: the folded words of one line (`ActionText.folded`).
    static func said(in words: [String]) -> Set<Int> {
        var result: Set<Int> = []
        var index = 0
        while index < words.count {
            guard let length = length(in: words, at: index) else {
                index += 1
                continue
            }
            if length.minutes <= 24 * 60, isLength(index..<length.end, in: words) { result.insert(length.minutes) }
            index = length.end
        }
        return result
    }

    private static func isLength(_ range: Range<Int>, in words: [String]) -> Bool {
        let after = range.upperBound < words.count ? words[range.upperBound] : ""
        var index = range.lowerBound - 1
        while index >= 0, fillers.contains(words[index]) { index -= 1 }
        let before = index >= 0 ? words[index] : ""
        if notBefore.contains(before) || notAfter.contains(after) { return false }
        return !notAfterAlone.contains(after) || ["na", "for", "przez"].contains(before)
    }

    /// The whole length that starts at this word: "godzinę i 15 minut" is 75, and not also 60.
    private static func length(in words: [String], at start: Int) -> (minutes: Int, end: Int)? {
        func word(_ index: Int) -> String { words.indices.contains(index) ? words[index] : "" }
        func isHour(_ index: Int) -> Bool { hours.contains(word(index)) || oneHour.contains(word(index)) }
        /// What follows the hours: "i 15 minut", "thirty minutes", "and a half", "i pół".
        func withRest(_ value: Int, _ end: Int) -> (minutes: Int, end: Int) {
            let next = ["i", "and"].contains(word(end)) ? end + 1 : end
            if let rest = number(in: words, at: next), rest.value < 60, minutes.contains(word(rest.end)) {
                return (value + rest.value, rest.end + 1)
            }
            if next > end, word(next) == "pol" { return (value + 30, next + 1) }
            if next > end, word(next) == "a", word(next + 1) == "half" { return (value + 30, next + 2) }
            return (value, end)
        }

        switch word(start) {
        case "pol" where isHour(start + 1), "half" where isHour(start + 1):
            return (30, start + 2)
        case "half" where ["a", "an"].contains(word(start + 1)) && isHour(start + 2):
            return (30, start + 3)
        case "poltorej" where isHour(start + 1):
            return (90, start + 2)
        case "a" where word(start + 1) == "hour", "an" where word(start + 1) == "hour":
            return withRest(60, start + 2)
        case let one where oneHour.contains(one):
            // "Godzina 15" and "na godzinę dziesiątą" are times of day.
            return ActionDateResolver.hour(in: words, at: start + 1) == nil || minutes.contains(word(start + 2))
                ? withRest(60, start + 1) : nil
        default:
            guard let count = number(in: words, at: start) else { return nil }
            if minutes.contains(word(count.end)) { return (count.value, count.end + 1) }
            if word(count.end) == "i", word(count.end + 1) == "pol", isHour(count.end + 2) {
                return (count.value * 60 + 30, count.end + 3)
            }
            if word(count.end) == "and", word(count.end + 1) == "a", word(count.end + 2) == "half",
                isHour(count.end + 3)
            {
                return (count.value * 60 + 30, count.end + 4)
            }
            // "O 10 godzinę": the number is the hour of the day.
            guard hours.contains(word(count.end)) || count.value == 1 && oneHour.contains(word(count.end)) else {
                return nil
            }
            return withRest(count.value * 60, count.end + 1)
        }
    }

    /// A number in digits or words, with its tens: "45", "forty five".
    private static func number(in words: [String], at index: Int) -> (value: Int, end: Int)? {
        guard words.indices.contains(index), let value = Int(words[index]) ?? ActionText.cardinal(words[index]),
            (1...24 * 60).contains(value)
        else { return nil }
        if value >= 20, value < 100, value % 10 == 0, Int(words[index]) == nil, words.indices.contains(index + 1),
            let unit = ActionText.cardinal(words[index + 1]), (1...9).contains(unit)
        {
            return (value + unit, index + 2)
        }
        return (value, index + 1)
    }
}
