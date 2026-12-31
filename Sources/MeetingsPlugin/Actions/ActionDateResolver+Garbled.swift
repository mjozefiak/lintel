/// A weekday said so that it cannot be read ("w piontek", "w po niedziałek", "thirsday") beside a week phrase: the day
/// is unknown. The name is never corrected to the day it looks like.
extension ActionDateResolver {
    private static let weekPhrases: [[String]] = [
        "za tydzien", "za dwa tygodnie", "za 2 tygodnie", "w przyszlym tygodniu", "w nastepnym tygodniu", "in a week",
        "in one week", "in two weeks", "in 2 weeks", "a week from now", "two weeks from now", "next week",
    ].map { $0.split(separator: " ").map(String.init) }
    /// Words that may stand between a week phrase and its day.
    private static let dayLeads: Set<String> = ["w", "we", "na", "on", "the"]
    private static let weekdayForms =
        [
            "poniedzialek", "poniedzialku", "wtorek", "wtorku", "sroda", "srode", "srody", "srodzie", "czwartek",
            "czwartku", "piatek", "piatku", "sobota", "sobote", "soboty", "niedziela", "niedziele", "niedzieli",
        ] + enWeekdays

    /// Words after which a word is a day also when it stands a little further from the week phrase.
    private static let dayPrepositions: Set<String> = ["w", "we", "na", "on"]
    private static let reach = 5

    /// Whether a week phrase of the text has a garbled weekday beside it: directly after or before it, or a few words
    /// further after a preposition of a day ("za tydzień jakoś w piontek").
    static func saysGarbledWeekday(_ text: String) -> Bool {
        let words = clauseWords(text).words
        return words.indices.contains { start in
            weekPhrases.contains { phrase in
                guard words[start...].starts(with: phrase) else { return false }
                var after = start + phrase.count
                while after < words.count, dayLeads.contains(words[after]) { after += 1 }
                let end = start + phrase.count
                let further = (start - reach..<start - 1).map { $0 } + (end..<end + reach).map { $0 }
                return looksLikeAWeekday(words, at: after) || isSplitWeekday(words, at: after)
                    || looksLikeAWeekday(words, at: start - 1) || isSplitWeekday(words, at: start - 2)
                    || further.contains { index in
                        index > 0 && index < words.count && dayPrepositions.contains(words[index - 1])
                            && (looksLikeAWeekday(words, at: index) || isSplitWeekday(words, at: index))
                    }
            }
        }
    }

    private static func isKnownWeekday(_ word: String) -> Bool {
        isWeekday(word) || word.hasSuffix("s") && enWeekdays.contains(String(word.dropLast()))
    }

    /// "Po niedziałek": two words that are a weekday's name only together.
    private static func isSplitWeekday(_ words: [String], at index: Int) -> Bool {
        guard index >= 0, index + 1 < words.count, !isKnownWeekday(words[index]), !isKnownWeekday(words[index + 1])
        else { return false }
        return weekdayForms.contains(words[index] + words[index + 1])
    }

    /// Close to the name of a weekday and none: one letter off a name of five letters or more, or two letters off with
    /// the same beginning and end ("piontek").
    private static func looksLikeAWeekday(_ words: [String], at index: Int) -> Bool {
        guard words.indices.contains(index), words[index].count >= 4, !isKnownWeekday(words[index]) else {
            return false
        }
        let word = words[index]
        return weekdayForms.contains { form in
            guard form.count >= 5 else { return false }
            let distance = NotesText.editDistance(Array(word), Array(form), limit: 2)
            return distance == 1
                || distance == 2 && form.count >= 6 && word.prefix(2) == form.prefix(2)
                    && word.suffix(2) == form.suffix(2)
        }
    }
}
