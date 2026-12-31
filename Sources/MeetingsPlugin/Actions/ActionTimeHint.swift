/// What a card may suggest as the hour of an event beside its day (LIN-124). It reads words more freely than the clock
/// of the guard does, because a suggestion is never taken for said: the card goes on asking until the user confirms it.
/// It never offers an hour the words do not name, or one the conversation calls off.
enum ActionTimeHint {
    /// Every clock time the words name, in every reading of each. `rangeEnds`: the end of a range too. `isStrict`, for
    /// what makes a card ask: no "at" is put before the words ("2 of us" is no two o'clock), and a number that reads as
    /// a year is no hour.
    static func times(in words: String, rangeEnds: Bool = false, isStrict: Bool = false) -> Set<Int> {
        var times: Set<Int> = []
        for clause in clauses(words) {
            let written = writtenOut(clause)
            let variants = isStrict ? [written] : [written, "at " + written]
            // "After three" and "po trzeciej" are a limit and no time; "kwadrans po 9" is one.
            if ActionRegex.contains(
                "\\b(after|before|przed|po) +(at |the |o )?(\\d|" + numberWords + ")", in: folded(written)),
                variants.allSatisfy({ ActionDateResolver.clock($0).isEmpty })
            {
                continue
            }
            for variant in variants {
                // The clock reads a range as its start: "od 14 do 15" offers no 15:00.
                let one = rangeEnds ? [] : ActionDateResolver.clock(variant)
                times.formUnion(one.isEmpty ? ActionDateResolver.saidTimes(variant, rangeEnds: rangeEnds) : one)
            }
            let tokens = ActionText.tokens(written)
            times.formUnion(longHours(isStrict ? tokens.filter { !isYear($0) } : tokens))
        }
        return times
    }

    /// The end of a range that says where it starts is no start: "od 14 do 15", "from two to three".
    static func isRangeEnd(_ minutes: Int, in words: String) -> Bool {
        guard ActionRegex.contains("\\b(od|from|between|miedzy)\\b", in: folded(words)) else { return false }
        let start = ActionDateResolver.clock(words).union(ActionDateResolver.clock("at " + words))
        return !start.isEmpty && !start.contains(minutes)
    }

    /// The sentence moves something away from this hour, says no to it or takes it back.
    static func isRefused(_ minutes: Int, in sentence: String) -> Bool {
        let written = writtenOut(sentence)
        return ActionDateResolver.isOldTime(minutes, in: written) || isNegated(minutes, in: written)
    }

    /// The sentence says no to this hour: "nie o dziesiątej", "instead of ten", "o dziesiątej nie mogę".
    static func isNegated(_ minutes: Int, in sentence: String) -> Bool {
        isCalledOff(minutes, in: sentence)
            || clauses(sentence).contains { clause in
                let words = ActionText.tokens(clause)
                return words.indices.contains { index in
                    // What stands after the "no" is refused, and what stands before it is not.
                    isNegation(words[index], before: index + 1 < words.count ? words[index + 1] : "")
                        && names(minutes, words[index...].joined(separator: " "))
                        && !names(minutes, words[..<index].joined(separator: " "))
                }
            }
    }

    /// Words that take an hour back wherever they are said: "jedenasta jednak odpada", "cancel the three o'clock".
    static func isCalledOff(_ minutes: Int, in sentence: String) -> Bool {
        clauses(sentence).contains { clause in
            let words = ActionText.tokens(clause).joined(separator: " ")
            return ActionRegex.contains("\\b(" + callingOff + ")\\b", in: words) && names(minutes, words)
        }
    }

    /// A bare "instead" answers what was said before ("Instead I'll call at two"); only "instead of" refuses.
    private static func isNegation(_ word: String, before next: String) -> Bool {
        switch word {
        case "instead": next == "of"
        case "rather": next == "than"
        default: negations.contains(word)
        }
    }

    /// Read from every word on, so an hour in the middle of a sentence is seen ("jednak 11 30 odpada"), and on either
    /// half of the day: who refuses "three" refuses it at 15:00 too.
    private static func names(_ minutes: Int, _ words: String) -> Bool {
        let tokens = words.split(separator: " ")
        return tokens.indices.contains { start in
            times(in: tokens[start...].joined(separator: " "), rangeEnds: true)
                .contains { $0 % 720 == minutes % 720 }
        }
    }

    private static func clauses(_ text: String) -> [String] {
        ActionRegex.replacing(
            "(?i)[,;!?()…]|\\.(?!\\d)| [-–—] | (?=(ale|tylko|lecz|but) )", in: text, with: "\n"
        )
        .split(separator: "\n").map(String.init)
    }

    private static func folded(_ text: String) -> String {
        ActionText.tokens(text).joined(separator: " ")
    }

    /// "Half seven" is 7:30 in British speech, and "half passed eight" is what recognition writes for "half past".
    static func writtenOut(_ clause: String) -> String {
        let passed = ActionRegex.replacing("(?i)\\bhalf passed\\b", in: clause, with: "half past")
        return ActionRegex.replacing(
            "(?i)(?<!\\ba )(?<!\\band )\\bhalf (?=(one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|"
                + "\\d{1,2})\\b)", in: passed, with: "half past ")
    }

    /// "1400", "sixteen hundred", "thirteen thirty": hours of a 24-hour clock the guard does not read.
    private static func longHours(_ words: [String]) -> Set<Int> {
        var times: Set<Int> = []
        for (index, word) in words.enumerated() {
            if word.count == 4, let number = Int(word), number / 100 < 24, number % 100 < 60, number % 5 == 0 {
                times.insert(number / 100 * 60 + number % 100)
            }
            var hour = longHourWords[word]
            var next = index + 1
            if word == "twenty", next < words.count, let unit = ["one": 1, "two": 2, "three": 3][words[next]] {
                (hour, next) = (20 + unit, next + 1)
            }
            guard let hour, next < words.count else { continue }
            if words[next] == "forty", next + 1 < words.count, words[next + 1] == "five" {
                times.insert(hour * 60 + 45)
            } else if let minutes = ["hundred": 0, "fifteen": 15, "thirty": 30][words[next]] {
                times.insert(hour * 60 + minutes)
            }
        }
        return times
    }

    private static func isYear(_ word: String) -> Bool {
        word.count == 4 && Int(word).map((1900...2099).contains) == true
    }

    private static let longHourWords = [
        "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18,
        "nineteen": 19, "twenty": 20,
    ]
    private static let numberWords =
        "one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|noon|pierwsz|drugi|trzeci|czwart|piat|szost|"
        + "siodm|osm|dziewiat|dziesiat|jedenast|dwunast|trzynast|czternast|pietnast|szesnast|siedemnast|osiemnast|"
        + "dziewietnast|dwudziest"
    private static let negations: Set<String> = ["nie", "not", "zamiast", "never"]
    private static let callingOff =
        "odpada\\w*|nieaktualn\\w*|odwol\\w*|cancel\\w*|scrap\\w*|nie (?:moge|mozemy|moze|mozesz|da|dam|damy|pasuje)"
        + "|cannot|can not|can t|cant|won t|wont|doesn t work|does not work|is out|is off|no good"
}
