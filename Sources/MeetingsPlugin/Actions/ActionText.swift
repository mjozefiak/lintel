import Foundation

/// Text helpers of the actions guard and the date resolver: folding, names in other grammatical cases and numbers
/// said in words or digits (Polish and English). A direct port of `scripts/actions-eval/textnorm.py`, so the spike's
/// measured behaviour holds in the app. Pure: no I/O, no locale, no clock.
///
/// The folded form lower-cases, drops diacritics (including `ł`), turns punctuation into spaces and keeps `.` and `:`
/// only between digits, so `17.4` and `10:30` stay whole. Nothing here logs or stores its input.
enum ActionText {
    // MARK: Folding

    /// Lower case without diacritics; punctuation becomes a space (`.` and `:` survive between digits).
    static func fold(_ text: String?) -> String {
        guard let text else { return "" }
        // `ł`, `đ` and `ø` do not decompose into a base letter plus a combining mark.
        let extra: [Character: Character] = ["ł": "l", "Ł": "l", "đ": "d", "ø": "o"]
        var scalars = String.UnicodeScalarView()
        for scalar in String(text.map { extra[$0] ?? $0 }).decomposedStringWithCanonicalMapping.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .nonspacingMark, .spacingMark, .enclosingMark:
                continue
            default:
                scalars.append(scalar)
            }
        }
        let kept = String(scalars).lowercased()
        var word = ""
        word.reserveCapacity(kept.utf8.count)
        for character in kept {
            if character.isLetter || character.isNumber || character == "_" || character == "@" || character == "."
                || character == ":"
            {
                word.append(character)
            } else {
                word.append(" ")
            }
        }
        let characters = Array(word)
        // A `.` or `:` between digits is part of a number ("17.4", "10:30"); anywhere else it separates words.
        var result = ""
        result.reserveCapacity(characters.count)
        for (index, character) in characters.enumerated() {
            if character == "." || character == ":" {
                let afterDigit = index > 0 && characters[index - 1].isNumber
                let beforeDigit = index + 1 < characters.count && characters[index + 1].isNumber
                result.append(afterDigit && beforeDigit ? character : " ")
            } else {
                result.append(character)
            }
        }
        return result.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func tokens(_ text: String?) -> [String] {
        fold(text).split(separator: " ").map(String.init)
    }

    // MARK: Names

    /// Words that carry no identity, so a name made of them names nobody.
    static let stopWords: Set<String> = [
        "at", "from", "of", "the", "and", "team", "z", "ze", "i", "oraz", "pan", "pani", "panem", "panu", "pana",
        "mr", "mrs", "ms", "w", "we", "do", "dla", "na",
    ]

    /// A name in another case (`Ola`/`Oli`, `Tomek`/`Tomka`, `Halina`/`Halinie`) shares a long prefix.
    static func nameTokenMatches(_ nameToken: String, _ textToken: String) -> Bool {
        if nameToken == textToken { return true }
        let name = Array(nameToken)
        let text = Array(textToken)
        let need = name.count <= 4 ? max(2, name.count - 1) : max(3, name.count - 2)
        return text.count >= need && Array(text.prefix(need)) == Array(name.prefix(need))
    }

    /// Every content token of the name appears (in some case) among the transcript's tokens.
    static func nameSupported(_ name: String, haystack: [String]) -> Bool {
        let parts = tokens(name).filter { !stopWords.contains($0) && !$0.allSatisfy(\.isNumber) }
        guard !parts.isEmpty else { return false }
        return parts.allSatisfy { part in
            haystack.contains { nameTokenMatches(part, $0) }
        }
    }

    /// Two person strings name the same person: some content token of one matches one of the other.
    static func namesMatch(_ first: String, _ second: String) -> Bool {
        let left = tokens(first).filter { !stopWords.contains($0) }
        let right = tokens(second).filter { !stopWords.contains($0) }
        return left.contains { a in
            right.contains { b in nameTokenMatches(a, b) || nameTokenMatches(b, a) }
        }
    }

    // MARK: Numbers

    private static let plHours: [String: Int] = [
        "pierwsz": 1, "drug": 2, "trzeci": 3, "czwart": 4, "piat": 5, "szost": 6, "siodm": 7, "osm": 8,
        "dziewiat": 9, "dziesiat": 10, "jedenast": 11, "dwunast": 12, "trzynast": 13, "czternast": 14,
        "pietnast": 15, "szesnast": 16, "siedemnast": 17, "osiemnast": 18, "dziewietnast": 19, "dwudziest": 20,
    ]

    private static let plUnits: [String: Int] = [
        "zero": 0, "jeden": 1, "jedna": 1, "jedno": 1, "jednego": 1, "dwa": 2, "dwie": 2, "dwoch": 2, "dwu": 2,
        "trzy": 3, "trzech": 3, "cztery": 4, "czterech": 4, "piec": 5, "pieciu": 5, "szesc": 6, "szesciu": 6,
        "siedem": 7, "siedmiu": 7, "osiem": 8, "osmiu": 8, "dziewiec": 9, "dziewieciu": 9,
        "dziesiec": 10, "dziesieciu": 10, "jedenascie": 11, "jedenastu": 11, "dwanascie": 12, "dwunastu": 12,
        "trzynascie": 13, "trzynastu": 13, "czternascie": 14, "czternastu": 14, "pietnascie": 15, "pietnastu": 15,
        "szesnascie": 16, "szesnastu": 16, "siedemnascie": 17, "siedemnastu": 17, "osiemnascie": 18,
        "osiemnastu": 18, "dziewietnascie": 19, "dziewietnastu": 19,
    ]
    private static let plTens: [String: Int] = [
        "dwadziescia": 20, "dwudziestu": 20, "trzydziesci": 30, "trzydziestu": 30, "czterdziesci": 40,
        "czterdziestu": 40, "piecdziesiat": 50, "piecdziesieciu": 50, "szescdziesiat": 60, "szescdziesieciu": 60,
        "siedemdziesiat": 70, "siedemdziesieciu": 70, "osiemdziesiat": 80, "osiemdziesieciu": 80,
        "dziewiecdziesiat": 90, "dziewiecdziesieciu": 90,
    ]
    private static let plHundreds: [String: Int] = [
        "sto": 100, "stu": 100, "dwiescie": 200, "dwustu": 200, "trzysta": 300, "trzystu": 300, "czterysta": 400,
        "czterystu": 400, "piecset": 500, "pieciuset": 500, "szescset": 600, "szesciuset": 600, "siedemset": 700,
        "siedmiuset": 700, "osiemset": 800, "osmiuset": 800, "dziewiecset": 900, "dziewieciuset": 900,
    ]
    private static let plThousand: Set<String> = ["tysiac", "tysiace", "tysiecy", "tysiaca", "tysiacach"]
    private static let enUnits: [String: Int] = [
        "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9,
        "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16,
        "seventeen": 17, "eighteen": 18, "nineteen": 19,
    ]
    private static let enTens: [String: Int] = [
        "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90,
    ]
    private static let plOrdinals: [String: Int] = [
        "pierwszy": 1, "pierwszego": 1, "drugi": 2, "drugiego": 2, "trzeci": 3, "trzeciego": 3, "czwarty": 4,
        "czwartego": 4, "piaty": 5, "piatego": 5, "szosty": 6, "szostego": 6, "siodmy": 7, "siodmego": 7, "osmy": 8,
        "osmego": 8, "dziewiaty": 9, "dziewiatego": 9, "dziesiaty": 10, "dziesiatego": 10, "jedenasty": 11,
        "jedenastego": 11, "dwunasty": 12, "dwunastego": 12, "trzynasty": 13, "trzynastego": 13, "czternasty": 14,
        "czternastego": 14, "pietnasty": 15, "pietnastego": 15, "szesnasty": 16, "szesnastego": 16,
        "siedemnasty": 17, "siedemnastego": 17, "osiemnasty": 18, "osiemnastego": 18, "dziewietnasty": 19,
        "dziewietnastego": 19, "dwudziesty": 20, "dwudziestego": 20, "trzydziesty": 30, "trzydziestego": 30,
    ]
    private static let enOrdinals: [String: Int] = [
        "first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5, "sixth": 6, "seventh": 7, "eighth": 8,
        "ninth": 9, "tenth": 10, "eleventh": 11, "twelfth": 12, "thirteenth": 13, "fourteenth": 14, "fifteenth": 15,
        "sixteenth": 16, "seventeenth": 17, "eighteenth": 18, "nineteenth": 19, "twentieth": 20, "thirtieth": 30,
    ]

    /// Hours are said with feminine ordinals: "o jedenastej", "na dziewiątą", "czternasta".
    private static let ordinals: [String: Int] = {
        var result = plOrdinals
        for (stem, value) in plHours {
            for ending in ["a", "ej", "e"] where result[stem + ending] == nil {
                result[stem + ending] = value
            }
        }
        result.merge(enOrdinals) { _, new in new }
        return result
    }()

    /// `dwudziestego pierwszego` / `twenty first` / `trzeciego` as a day number, else `nil`.
    static func ordinalValue(_ words: [String]) -> Int? {
        let words = words.filter { !$0.isEmpty }
        guard !words.isEmpty else { return nil }
        if words.count == 2,
            ["dwudziesty", "dwudziestego", "twenty", "trzydziesty", "trzydziestego", "thirty"]
                .contains(words[0])
        {
            let base = ["dwudziesty", "dwudziestego", "twenty"].contains(words[0]) ? 20 : 30
            if let unit = ordinals[words[1]], unit < 10 { return base + unit }
        }
        if words.count == 1 { return ordinals[words[0]] }
        return nil
    }

    private static func wordValue(_ token: String) -> Int? {
        for table in [plUnits, plTens, plHundreds, enUnits, enTens] {
            if let value = table[token] { return value }
        }
        return nil
    }

    /// Every number written in words or digits in the text (`osiemnaście tysięcy czterysta` -> 18400).
    static func spokenNumbers(_ text: String?) -> Set<Double> {
        var found: Set<Double> = []
        let raw = (text ?? "").replacingOccurrences(of: "\u{a0}", with: " ")
        let pattern = "\\d+(?:[ ,.]\\d{3})+(?!\\d)|\\d+(?:[.,]\\d+)?"
        for match in ActionRegex.allMatches(pattern, in: raw) {
            guard let scalar = match.first ?? nil else { continue }
            if ActionRegex.fullMatch("\\d+(?:[ ,.]\\d{3})+", scalar) != nil {
                let digits = scalar.filter(\.isNumber)
                if let value = Double(digits) { found.insert(value) }
            }
            if let value = Double(scalar.replacingOccurrences(of: ",", with: ".")) { found.insert(value) }
            for part in scalar.split(whereSeparator: { " ,.".contains($0) }) where part.allSatisfy(\.isNumber) {
                if let value = Double(part) { found.insert(value) }
            }
        }

        let words = tokens(raw)
        var index = 0
        while index < words.count {
            var total = 0
            var current = 0
            var used = false
            var cursor = index
            while cursor < words.count {
                let word = words[cursor]
                if let value = wordValue(word) {
                    current += value
                    used = true
                } else if plThousand.contains(word) || word == "thousand" {
                    total += max(current, 1) * 1000
                    current = 0
                    used = true
                } else if word == "hundred", used {
                    current *= 100
                } else if word == "and", used {
                    // A filler inside a number ("one hundred and five").
                } else if word == "point" || word == "przecinek", used, cursor + 1 < words.count,
                    wordValue(words[cursor + 1]) != nil
                {
                    var decimals = ""
                    var scan = cursor + 1
                    while scan < words.count, let value = wordValue(words[scan]), value < 10 {
                        decimals += String(value)
                        scan += 1
                    }
                    if !decimals.isEmpty, let value = Double("\(total + current).\(decimals)") {
                        found.insert(value)
                    }
                    cursor = scan - 1
                } else {
                    break
                }
                cursor += 1
            }
            if used {
                found.insert(Double(total + current))
                // Every prefix value too, so "dwadzieścia procent" and "czterdzieści pięć" both count.
                var prefix = 0
                for word in words[index..<cursor] {
                    if let value = wordValue(word) {
                        prefix += value
                        found.insert(Double(prefix))
                    }
                }
                index = cursor
            } else {
                let first = Array(words[index..<min(index + 2, words.count)])
                if let value = ordinalValue(first) ?? ordinalValue([words[index]]) {
                    found.insert(Double(value))
                }
                index += 1
            }
        }
        return found
    }

    /// Numbers written with digits in a model's field, as doubles (`18 400` -> 18400, `17.4` -> 17.4).
    static func digitNumbers(_ text: String?) -> [Double] {
        var result: [Double] = []
        let raw = (text ?? "").replacingOccurrences(of: "\u{a0}", with: " ")
        for match in ActionRegex.allMatches("(?<!\\d)(\\d{1,2}):(\\d{2})(?!\\d)", in: raw) {
            guard match.count > 2, let hourText = match[1], let hour = Int(hourText), let minute = match[2] else {
                continue
            }
            result.append(Double(hour))
            if minute != "00", let minuteValue = Int(minute) { result.append(Double(minuteValue)) }
        }
        let withoutClock = raw.replacingOccurrences(
            of: "(?<!\\d)\\d{1,2}:\\d{2}(?!\\d)", with: " ", options: .regularExpression)
        for match in ActionRegex.allMatches("\\d{1,3}(?:[ ,]\\d{3})+(?!\\d)|\\d+(?:[.,]\\d+)?", in: withoutClock) {
            guard let scalar = match.first ?? nil else { continue }
            if ActionRegex.fullMatch("\\d{1,3}(?:[ ,]\\d{3})+", scalar) != nil {
                let digits = scalar.filter { $0.isNumber }
                if let value = Double(digits) { result.append(value) }
            } else if let value = Double(scalar.replacingOccurrences(of: ",", with: ".")) {
                result.append(value)
            }
        }
        return result
    }
}

/// Regular expressions over `String`, built on demand. The patterns are constants; a pattern that does not compile
/// (never in the tables below) reads as no match rather than trapping, because plugin code never traps.
enum ActionRegex {
    static func contains(_ pattern: String, in text: String) -> Bool {
        firstMatch(pattern, in: text) != nil
    }

    static func firstMatch(_ pattern: String, in text: String) -> [String?]? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range) else { return nil }
        return groups(match, in: text)
    }

    static func allMatches(_ pattern: String, in text: String) -> [[String?]] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, options: [], range: range).map { groups($0, in: text) }
    }

    static func fullMatch(_ pattern: String, _ text: String) -> [String?]? {
        firstMatch("^(?:\(pattern))$", in: text)
    }

    private static func groups(_ match: NSTextCheckingResult, in text: String) -> [String?] {
        (0..<match.numberOfRanges).map { index in
            let range = match.range(at: index)
            guard range.location != NSNotFound, let swiftRange = Range(range, in: text) else { return nil }
            return String(text[swiftRange])
        }
    }
}
