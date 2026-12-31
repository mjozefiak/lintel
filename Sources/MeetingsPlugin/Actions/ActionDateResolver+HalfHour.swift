/// "Half 10" is half past ten in English and half past nine in German or Dutch, and "at half 10 people" is no time. So
/// it is read only where the whole line says what it is; anywhere else the time stays empty and the card asks.
extension ActionDateResolver {
    /// Whether every "half <hour>" of this line is a time said in English. `false` for a line with none.
    static func saysHalfHours(_ text: String, folded: ActionText.Folded) -> Bool {
        let words = folded.tokens
        let places = words.indices.dropLast().filter { words[$0] == "half" && isHalfHour(words[$0 + 1]) }
        guard !places.isEmpty, isEnglish(text, words: words), !words.contains(where: opensTheHour.contains) else {
            return false
        }
        func gap(before index: Int) -> String { String(folded.gap(before: index, in: text)) }
        return places.allSatisfy { index in
            isAnnounced(index, in: words, gap: gap(before: index))
                && gap(before: index + 1).allSatisfy(\.isWhitespace)
                && endsTheHour(before: index + 2, in: words, gap: gap(before: index + 2))
        }
    }

    /// The same words with "half past" written out, as the clock reader knows it. Only for a line that
    /// `saysHalfHours`.
    static func writingOutHalfHours(_ text: String) -> String {
        let hours = (["1[0-2]", "[1-9]"] + englishHours.keys.sorted()).joined(separator: "|")
        return ActionRegex.replacing("(?i)\\bhalf(\\s+)(\(hours))\\b", in: text, with: "half past$1$2")
    }

    private static func isHalfHour(_ word: String) -> Bool {
        englishHours[word] != nil || ActionRegex.fullMatch("1[0-2]|[1-9]", word) != nil
    }

    /// Two words of English, none that only another of the languages has, and no letter English does not write.
    private static func isEnglish(_ text: String, words: [String]) -> Bool {
        let said = Set(words)
        return !text.unicodeScalars.contains { !$0.isASCII && $0.properties.isAlphabetic }
            && said.intersection(englishWords).count >= 2 && said.isDisjoint(with: foreignWords)
    }

    /// "At half 10", "for half 10", "Friday half 10".
    private static func isAnnounced(_ index: Int, in words: [String], gap: String) -> Bool {
        guard index > 0 else { return false }
        let previous = words[index - 1]
        if previous == "at" || previous == "for" { return gap.allSatisfy(\.isWhitespace) }
        return (enWeekdays + ["today", "tomorrow", "tonight"]).contains(previous)
            && gap.allSatisfy { $0.isWhitespace || $0 == "," }
    }

    /// The end of the line, punctuation that no other number follows, or a word that cannot be what the number counts.
    private static func endsTheHour(before index: Int, in words: [String], gap: String) -> Bool {
        guard gap.allSatisfy({ $0.isWhitespace || ".,!?;:…-–—\"'’)".contains($0) }) else { return false }
        guard index < words.count else { return true }
        let next = words[index]
        if !gap.allSatisfy(\.isWhitespace) {
            return next.first?.isNumber != true && englishHours[next] == nil && next != "half"
        }
        if next == "in" {
            return words.dropFirst(index + 1).prefix(2).first == "the"
                && ["morning", "afternoon", "evening"].contains(words.dropFirst(index + 2).first)
        }
        return followsAnHour.contains(next) || enWeekdays.contains(next)
    }

    private static let followsAnHour: Set<String> = [
        "am", "pm", "sharp", "on", "then", "so", "please", "today", "tomorrow", "tonight", "this", "next", "for",
        "with",
    ]
    /// Another hour is offered, or this one is taken back, denied or depends on something.
    private static let opensTheHour: Set<String> = [
        "or", "maybe", "perhaps", "actually", "instead", "rather", "sorry", "wait", "no", "not", "never", "cannot", "t",
        "mean", "meant", "if", "either", "scratch",
    ]
    private static let englishWords: Set<String> = [
        "i", "you", "we", "it", "the", "this", "next", "my", "our", "your", "and", "with", "will", "ll", "ve", "let",
        "lets", "put", "book",
    ]
    private static let foreignWords: Set<String> = [
        "ik", "het", "een", "om", "voor", "niet", "van", "met", "wij", "jij", "je", "naar", "uur", "ich", "der", "das",
        "und", "um", "nicht", "mit", "wir", "uhr", "jest", "sie", "nie", "na", "dobra",
    ]
}
