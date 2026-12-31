import Foundation
import Synchronization

/// Text helpers of the actions guard and the date resolver: folding, names in other grammatical cases and numbers
/// said in words or digits (Polish and English). A port of `scripts/actions-eval/textnorm.py`. Pure: no I/O, no
/// locale, no clock. Nothing here logs or stores its input.
///
/// The folded form is Python's: compatibility decomposition (NFKD), combining marks dropped, case folded, `ł` as `l`,
/// punctuation turned into spaces, `.` and `:` kept only between digits (`17.4`, `10:30`). Two deliberate
/// differences: a decimal digit of any script becomes its ASCII digit, so every later number check can read it, and
/// `Đ`/`Ø` fold like `đ`/`ø`.
enum ActionText {
    // MARK: Folding

    /// The words of a folded text and where each one stands in the original.
    struct Folded: Sendable {
        var tokens: [String] = []
        var ranges: [Range<String.Index>] = []

        /// What stands in `text` before the word at `index`, back to the word before it or to the start; up to the end
        /// for the `index` after the last word. One scalar can be two words ("½", "℅"), whose places then overlap:
        /// nothing stands between them. Every gap is read here, so that no range between two words is reversed.
        func gap(before index: Int, in text: String) -> Substring.UnicodeScalarView {
            let start = index > 0 && index <= ranges.count ? ranges[index - 1].upperBound : text.startIndex
            let end = index < ranges.count ? ranges[index].lowerBound : text.endIndex
            return text.unicodeScalars[min(start, end)..<end]
        }
    }

    /// Lower case without diacritics; punctuation becomes a space (`.` and `:` survive between digits).
    static func fold(_ text: String?) -> String {
        tokens(text).joined(separator: " ")
    }

    /// A title as titles are compared: its letters and digits, folded. Every other sign parts two words, also the four
    /// that `fold` keeps ("_Oferta_" and "Oferta @" are "Oferta", in every width, and "1.5" is "1,5"), and a character
    /// that draws nothing parts none. A sign is judged as it is written: "™" is a symbol, and no word although its
    /// compatibility decomposition is "TM" ("Raport™" is "Raport", and "™" alone has no word). Empty when it has no word.
    static func title(_ text: String?) -> String {
        var shown = String.UnicodeScalarView()
        for scalar in (text ?? "").unicodeScalars
        where !scalar.properties.isDefaultIgnorableCodePoint && scalar.properties.generalCategory != .format {
            // `fold` keeps the four signs "_@.:" and a mark stays with its letter; any other sign is not a word.
            shown.append(scalar.isASCII || isWord(scalar) || isMark(scalar) ? scalar : " ")
        }
        return fold(String(shown)).split { " _@.:".contains($0) }.joined(separator: " ")
    }

    /// The words of a title as two titles are compared and as the evidence of a withdrawal is read: the words of
    /// `title` and every symbol (Unicode category S*) as its own sign, in its place. `title` drops a symbol, so two
    /// titles that differ only in it would look alike ("Pomiar 20℃" and "Pomiar 20℉", "Raport" and "Raport™", "№123"
    /// and "123"); a symbol keeps them apart. Punctuation parts two words as in `title`, and a character that draws
    /// nothing parts none.
    static func titleKeyWords(_ text: String?) -> [String] {
        var result: [String] = []
        var segment = String.UnicodeScalarView()
        func flush() {
            result.append(contentsOf: title(String(segment)).split(separator: " ").map(String.init))
            segment = String.UnicodeScalarView()
        }
        for scalar in (text ?? "").unicodeScalars
        where !scalar.properties.isDefaultIgnorableCodePoint && scalar.properties.generalCategory != .format {
            if isSymbol(scalar) {
                flush()
                result.append(String(scalar))
            } else {
                segment.append(scalar)
            }
        }
        flush()
        return result
    }

    /// A title as one value to compare: `titleKeyWords`, joined by spaces.
    static func titleKey(_ text: String?) -> String {
        titleKeyWords(text).joined(separator: " ")
    }

    private static func isSymbol(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol: true
        default: false
        }
    }

    static func tokens(_ text: String?) -> [String] {
        folded(text ?? "").tokens
    }

    static func folded(_ text: String) -> Folded {
        // The folded scalars with the original scalar each came from.
        var scalars: [Unicode.Scalar] = []
        var sources: [String.Index] = []
        let original = text.unicodeScalars
        for index in original.indices {
            let scalar = original[index]
            if scalar.isASCII {
                scalars.append(
                    scalar.value >= 65 && scalar.value <= 90 ? Unicode.Scalar(UInt8(scalar.value + 32)) : scalar)
                sources.append(index)
            } else {
                for part in folding(scalar) {
                    scalars.append(part)
                    sources.append(index)
                }
            }
        }

        var result = Folded()
        var word = String.UnicodeScalarView()
        var first: String.Index?
        var last: String.Index?
        func close() {
            if let first, let last {
                var end = original.index(after: last)
                // The marks of the last letter belong to it.
                while end < original.endIndex, isMark(original[end]) { end = original.index(after: end) }
                result.tokens.append(String(word))
                result.ranges.append(first..<end)
            }
            word = String.UnicodeScalarView()
            first = nil
            last = nil
        }
        for position in scalars.indices {
            let scalar = scalars[position]
            let kept: Bool
            if scalar == "." || scalar == ":" {
                kept =
                    position > 0 && isDigit(scalars[position - 1]) && position + 1 < scalars.count
                    && isDigit(scalars[position + 1])
            } else {
                kept = scalar == "@" || isWord(scalar)
            }
            if kept {
                word.append(scalar)
                if first == nil { first = sources[position] }
                last = sources[position]
            } else {
                close()
            }
        }
        close()
        return result
    }

    /// One non-ASCII scalar as Python folds it: NFKD, no combining marks, `casefold`.
    private static func folding(_ scalar: Unicode.Scalar) -> [Unicode.Scalar] {
        var result: [Unicode.Scalar] = []
        for part in String(scalar).decomposedStringWithCompatibilityMapping.unicodeScalars
        where part.properties.canonicalCombiningClass == .notReordered {
            if let letter = strokedLetter(part) {
                result.append(letter)
            } else if let digit = decimalDigit(part) {
                result.append(digit)
            } else if part == "ı" {
                result.append(part)
            } else {
                // Lower, upper and lower case again is the case folding: "ẞ" → "ß" → "SS" → "ss", "ς" → "Σ" → "σ".
                for lower in part.properties.lowercaseMapping.unicodeScalars {
                    for upper in lower.properties.uppercaseMapping.unicodeScalars {
                        result.append(contentsOf: upper.properties.lowercaseMapping.unicodeScalars)
                    }
                }
            }
        }
        return result
    }

    /// A letter that does not decompose into a base letter and a mark, as its base letter. It is read after the
    /// decomposition, so that a letter with two spellings folds the same in both: "Ǿ" is "Ø" and an acute accent.
    private static func strokedLetter(_ scalar: Unicode.Scalar) -> Unicode.Scalar? {
        switch scalar {
        case "ł", "Ł": "l"
        case "đ", "Đ": "d"
        case "ø", "Ø": "o"
        default: nil
        }
    }

    /// The ASCII digit of a decimal digit of any script, else `nil`.
    private static func decimalDigit(_ scalar: Unicode.Scalar) -> Unicode.Scalar? {
        guard scalar.properties.generalCategory == .decimalNumber, let value = scalar.properties.numericValue,
            value >= 0, value <= 9
        else { return nil }
        return Unicode.Scalar(UInt8(48 + Int(value)))
    }

    private static func isDigit(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.generalCategory == .decimalNumber
    }

    static func isMark(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: true
        default: false
        }
    }

    /// Python's `\w`.
    static func isWord(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber,
            .letterNumber, .otherNumber:
            true
        default: scalar == "_"
        }
    }

    // MARK: Names

    /// Words that carry no identity, so a name made of them names nobody.
    static let stopWords: Set<String> = [
        "at", "from", "of", "the", "and", "team", "z", "ze", "i", "oraz", "pan", "pani", "panem", "panu", "pana",
        "mr", "mrs", "ms", "w", "we", "do", "dla", "na",
    ]

    /// A name in another case (`Ola`/`Oli`, `Tomek`/`Tomka`, `Halina`/`Halinie`) shares a long prefix.
    static func nameTokenMatches(_ nameToken: String, _ textToken: String) -> Bool {
        nameToken == textToken || textToken.hasPrefix(nameStem(nameToken))
    }

    private static func nameStem(_ token: String) -> String {
        let count = token.count
        return String(token.prefix(count <= 4 ? max(2, count - 1) : max(3, count - 2)))
    }

    /// Every content token of the name appears (in some case) among the words.
    static func nameSupported(_ name: String, in words: Vocabulary) -> Bool {
        let parts = tokens(name).filter { !stopWords.contains($0) && !$0.allSatisfy(\.isNumber) }
        guard !parts.isEmpty else { return false }
        return parts.allSatisfy { words.contains($0) || words.hasForm(of: $0) }
    }

    /// Two person strings name the same person: some content token of one matches one of the other. The scorer's
    /// permissive rule ("Anna Nowak" matches "Anna Kowalska"): never a reason to fill an address.
    static func namesMatch(_ first: String, _ second: String) -> Bool {
        let left = tokens(first).filter { !stopWords.contains($0) }
        let right = tokens(second).filter { !stopWords.contains($0) }
        return left.contains { a in
            right.contains { b in nameTokenMatches(a, b) || nameTokenMatches(b, a) }
        }
    }

    /// The words that identify a person, for an exact comparison of full names.
    static func fullName(_ name: String) -> [String] {
        tokens(name).filter { !stopWords.contains($0) }
    }

    /// `heard` is the name word `name` in some grammatical case, and not another name with the same beginning
    /// (`Kowalska`/`Kowalski`, `Ada`/`Adam`, `Marta`/`Marek`).
    static func isForm(_ heard: String, of name: String) -> Bool {
        if heard == name { return true }
        guard heard.first == name.first else { return false }
        // Adjectival surnames: the ending tells a woman from a man.
        for (ending, forms) in [("a", ["iej"]), ("i", ["iego", "iemu", "im"])] {
            for stem in ["sk", "ck", "dzk"] where name.hasSuffix(stem + ending) {
                return forms.contains { heard == name.dropLast() + $0 }
            }
        }
        // "Agnieszka" → "Agnieszce", "Olga" → "Oldze", "Marta" → "Marcie", "Magda" → "Magdzie", "Barbara" → "Barbarze".
        for (ending, changed) in [("ka", "ce"), ("ga", "dze"), ("ta", "cie"), ("da", "dzie"), ("ra", "rze")]
        where name.hasSuffix(ending) && heard == name.dropLast(2) + changed {
            return true
        }
        return NotesText.namesMatch(name, heard)
    }

    /// `heard` passes `isForm` and is no case of `name` at all: "Daniel" and "Danielowi" for "Daniela", "Danieli" and
    /// "Danielę" for "Daniel". A name that ends in another vowel than "a" does not change.
    static func isNeverForm(_ heard: String, of name: String) -> Bool {
        guard heard != name, isForm(heard, of: name), let last = name.last, let end = heard.last else { return false }
        if isAdjectival(name) || isVocative(heard, of: name) { return false }
        if "eiouy".contains(last) { return true }
        if last == "a" {
            // "Kasi" is Kasia's own.
            return heard.hasSuffix("owi") || heard.hasSuffix("em") || end != "i" && heard == name.dropLast()
        }
        return end == "y" || end == "i" && !heard.hasSuffix("owi") || end == "e" && !heard.hasSuffix("ie")
    }

    /// "Michale", "Pawle", "Piotrze": how a name in "-ł" or "-r" is called, which is no other name. Folded words, so
    /// the "ł" is told by the letters before it ("Michał", "Rafał", "Paweł"; not "Daniel", whose "Danielę" is a
    /// woman's).
    private static func isVocative(_ heard: String, of name: String) -> Bool {
        name.hasSuffix("al") && heard == name + "e" || name.hasSuffix("wel") && heard == name.dropLast(2) + "le"
            || name.hasSuffix("r") && heard == name + "ze"
    }

    private static func isAdjectival(_ name: String) -> Bool {
        ["sk", "ck", "dzk"].contains { name.hasSuffix($0 + "a") || name.hasSuffix($0 + "i") }
    }

    /// The words that were heard can be said for this person: each one is a form of a different word of the name.
    static func couldName(_ heard: [String], _ name: [String]) -> Bool {
        guard let first = heard.first else { return true }
        guard heard.count <= name.count else { return false }
        // No name is this long: such a list of words is compared loosely, not in every order.
        if name.count > 8 { return heard.allSatisfy { word in name.contains { isForm(word, of: $0) } } }
        return name.indices.contains { index in
            guard isForm(first, of: name[index]) else { return false }
            var rest = name
            rest.remove(at: index)
            return couldName(Array(heard.dropFirst()), rest)
        }
    }

    /// Distinct words that can be asked for a prefix without scanning them all.
    struct Vocabulary: Sendable {
        private let words: Set<String>
        private let sorted: [String]

        init(_ tokens: some Sequence<String>) {
            words = Set(tokens)
            sorted = words.sorted()
        }

        func contains(_ word: String) -> Bool { words.contains(word) }

        /// Some word here is this name word in a grammatical case.
        func hasForm(of name: String) -> Bool {
            guard let first = name.first else { return false }
            let initial = String(first)
            var low = 0
            var high = sorted.count
            while low < high {
                let middle = (low + high) / 2
                if sorted[middle] < initial { low = middle + 1 } else { high = middle }
            }
            while low < sorted.count, sorted[low].first == first {
                if ActionText.isForm(sorted[low], of: name) { return true }
                low += 1
            }
            return false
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

    /// A Polish masculine ordinal, the form of a day of the month ("piętnasty", "piętnastego").
    static func polishOrdinal(_ word: String) -> Int? { plOrdinals[word] }

    static func englishOrdinal(_ word: String) -> Int? { enOrdinals[word] }

    /// `ordinalValue` of the forms a day of a month is said in. The feminine Polish ones are hours: in "dziesiąty
    /// grudnia, osiemnasta" the second word is the hour 18:00 and no other day.
    static func dayValue(_ words: [String]) -> Int? {
        guard words.allSatisfy({ plOrdinals[$0] != nil || enOrdinals[$0] != nil || $0 == "twenty" || $0 == "thirty" })
        else { return nil }
        return ordinalValue(words)
    }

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

    /// The value of one cardinal number word ("trzydzieści" is 30).
    static func cardinal(_ token: String) -> Int? {
        for table in [plUnits, plTens, plHundreds, enUnits, enTens] {
            if let value = table[token] { return value }
        }
        return nil
    }

    /// Above this a `Double` no longer holds every whole number, so two different numbers could compare equal. A
    /// larger one is never known, and a field that has one is refused.
    private static let largestExact = 9_007_199_254_740_992.0

    /// Digits of other scripts and typographic spaces as ASCII, and superscript or circled digits as plain ones
    /// (but not after a letter: "m²" is a unit, not the number 2).
    private static func numberText(_ text: String?) -> String {
        var result = String.UnicodeScalarView()
        for scalar in (text ?? "").unicodeScalars {
            if scalar.isASCII {
                result.append(scalar)
            } else if let digit = decimalDigit(scalar) {
                result.append(digit)
            } else if scalar.properties.generalCategory == .otherNumber,
                !(result.last?.properties.isAlphabetic ?? false)
            {
                result.append(contentsOf: String(scalar).decomposedStringWithCompatibilityMapping.unicodeScalars)
            } else {
                result.append(scalar.properties.isWhitespace ? " " : scalar)
            }
        }
        // "50k", "50tys" and "50M" are a number and its magnitude.
        var split = String(result)
        for (suffix, word) in [("[kK]", "k"), ("(?i:tys)", "tys"), ("(?i:mln)|M", "mln"), ("(?i:mld|bn)", "mld")] {
            split = ActionRegex.replacing("(\\d)(?:\(suffix))(?![\\p{L}\\p{N}])", in: split, with: "$1 \(word)")
        }
        return split
    }

    /// A date in digits, whose parts are numbers that were said as well: "3.12", not "3.5" or "1,250".
    private static let datedNumber = "\\d{1,2}\\.(?:0[1-9]|1[0-2])"

    /// Every number written in words or digits in the text (`osiemnaście tysięcy czterysta` -> 18400). `ignored` words
    /// are not read as numbers.
    static func spokenNumbers(_ text: String?, ignoring ignored: Set<String> = []) -> Set<Double> {
        var found: Set<Double> = []
        func add(_ value: Double) {
            if value <= largestExact { found.insert(value) }
        }
        let raw = numberText(text)
        let pattern = "\\d+(?:[ ,.]\\d{3})+(?!\\d)|\\d+(?:[.,]\\d+)?"
        for match in ActionRegex.allMatches(pattern, in: raw) {
            guard let scalar = match.first ?? nil else { continue }
            if ActionRegex.fullMatch("\\d+(?:[ ,.]\\d{3})+", scalar) != nil {
                if let value = Double(scalar.filter(\.isNumber)) { add(value) }
            }
            if let value = Double(scalar.replacingOccurrences(of: ",", with: ".")) { add(value) }
            // The parts of a grouped or decimal number were not said: "1,250" and "12 500" are no 250 or 12, "3.5" no
            // 5. Two numbers may stand with a space between them that groups nothing, and a date is written with a dot.
            let isGrouped = ActionRegex.fullMatch("\\d{1,3}(?: \\d{3})+", scalar) != nil
            if scalar.contains(" ") && !isGrouped || ActionRegex.fullMatch(datedNumber, scalar) != nil {
                for part in scalar.split(whereSeparator: { " ,.".contains($0) }) {
                    if let value = Double(part) { add(value) }
                }
            }
        }
        let words = NumberWords(raw, ignoring: ignored)
        let read = words.values(skipOne: false)
        (read.wholes + read.counts).forEach(add)
        // Hours are said with feminine ordinals, which are no counts.
        for word in words.words where plOrdinals[word] == nil && enOrdinals[word] == nil {
            if let value = ordinals[word] { add(Double(value)) }
        }
        return found
    }

    /// The value of one number word: a cardinal, an ordinal of a date, "półtora".
    private static func numberWord(_ word: String) -> Double? {
        if let value = cardinal(word) ?? plOrdinals[word] ?? enOrdinals[word] { return Double(value) }
        if word == "poltora" || word == "poltorej" { return 1.5 }
        // The other inflected forms; a word with a digit is never asked, so this is one table value.
        guard !word.contains(where: \.isNumber), magnitudes[word] == nil else { return nil }
        return NotesNumberForms.spokenValues([word]).first.map(Double.init)
    }

    /// The number words of a text, put together only the way a number is said: hundreds, then tens, then units, in
    /// groups of falling magnitude. "Two and three", "twenty, five" and "dwa trzy" are two numbers each, never their
    /// sum.
    private struct NumberWords {
        private enum Gap { case none, comma, stop }

        let words: [String]
        private let gaps: [Gap]

        init(_ text: String, ignoring ignored: Set<String>) {
            let folded = ActionText.folded(text)
            words = folded.tokens.map { ignored.contains($0) ? "_" : $0 }
            gaps = folded.ranges.indices.map { index in
                guard index > 0 else { return .none }
                let between = folded.gap(before: index, in: text)
                let signs = between.filter { !$0.properties.isWhitespace }
                if between.contains("\n") { return .stop }
                // A hyphen joins ("twenty-five"); a dash between spaces does not.
                if signs.isEmpty || (signs.count == between.count && signs.allSatisfy { $0 == "-" }) { return .none }
                return signs.allSatisfy { $0 == "," } ? .comma : .stop
            }
        }

        /// The whole numbers, and apart from them the counts before a magnitude ("osiemnaście" of "osiemnaście
        /// tysięcy"). `skipOne` leaves out a bare "one", which is mostly a pronoun.
        func values(skipOne: Bool) -> (wholes: [Double], counts: [Double]) {
            var reader = NumberReader(skipsOne: skipOne)
            func word(_ index: Int) -> String { index < words.count ? words[index] : "" }
            var index = 0
            while index < words.count {
                let current = words[index]
                // "Two thousand, five hundred" is one number; any other punctuation ends it.
                if gaps[index] == .stop || (gaps[index] == .comma && reader.last != .magnitude) { reader.close() }
                let isAfterDigits = index > 0 && words[index - 1].contains(where: \.isNumber)
                index += 1
                if let (fraction, next) = fraction(at: index - 1) {
                    reader.add(fraction: fraction, isQuarters: current == "quarters")
                    index = next
                } else if current == "and" {
                    // "One hundred and five", but "two and three" and "one hundred and two hundred" are two numbers.
                    let next = ActionText.numberWord(word(index)) ?? 0
                    let isInside =
                        (reader.last == .hundred || reader.last == .magnitude) && next >= 1 && next < 100
                        && word(index + 1) != "hundred"
                    if !isInside { reader.close() }
                } else if current == "point" || current == "przecinek" {
                    var decimals = ""
                    while let digit = ActionText.cardinal(word(index)), digit < 10 {
                        decimals += String(digit)
                        index += 1
                    }
                    let magnitude = decimals.isEmpty ? nil : ActionText.spokenMagnitude(word(index))
                    reader.addDecimals(decimals, magnitude: magnitude)
                    if magnitude != nil { index += 1 }
                } else if let magnitude = ActionText.spokenMagnitude(current) {
                    // After digits ("28 tysięcy") it is read by `digitMagnitudes`.
                    if isAfterDigits { reader.close() } else { reader.add(magnitude: magnitude) }
                } else if current == "hundred" {
                    if isAfterDigits { reader.close() } else { reader.addHundred() }
                } else if let value = ActionText.numberWord(current) {
                    reader.add(value)
                    // "The second hundred" is not two hundred.
                    if value < 20, (ActionText.plOrdinals[current] ?? ActionText.enOrdinals[current]) != nil {
                        reader.close()
                    }
                } else {
                    reader.close()
                }
            }
            reader.close()
            return (reader.wholes, reader.counts)
        }

        /// The half or quarter that starts here, when it belongs to a number: "i pół", "and a half", or one before a
        /// magnitude ("pół miliona", "a quarter million"). With the index of the first word after it.
        private func fraction(at index: Int) -> (Double, Int)? {
            func word(_ index: Int) -> String { index < words.count ? words[index] : "" }
            let values = ["pol": 0.5, "half": 0.5, "quarter": 0.25, "cwierc": 0.25, "quarters": 0.25]
            var next = index
            let isAdded = word(next) == "i" || word(next) == "and"
            if isAdded { next += 1 }
            if isAdded, word(next) == "a" { next += 1 }
            guard let value = values[word(next)] else { return nil }
            next += 1
            var after = next
            while ["a", "of"].contains(word(after)) { after += 1 }
            // "Dwa i pół tysiąca" and "dwie i pół godziny", but not "one and half of them".
            if ActionText.spokenMagnitude(word(after)) != nil { return (value, after) }
            return isAdded && word(next) != "of" ? (value, next) : nil
        }
    }

    /// Puts number words together while they can be one number; what cannot join starts the next one.
    private struct NumberReader {
        enum Part { case none, unit, teen, ten, hundred, magnitude }

        let skipsOne: Bool
        private(set) var wholes: [Double] = []
        private(set) var counts: [Double] = []
        private(set) var last = Part.none
        private var total = 0.0
        /// The part under a thousand that no magnitude has closed yet, and what it was before its last word.
        private var group: Double?
        private var groupBefore = 0.0
        private var magnitude = Double.infinity
        private var words = 0

        init(skipsOne: Bool) {
            self.skipsOne = skipsOne
        }

        mutating func close() {
            let value = total + (group ?? 0)
            if words > 0, !(skipsOne && words == 1 && value == 1) { wholes.append(value) }
            total = 0
            group = nil
            groupBefore = 0
            magnitude = .infinity
            last = .none
            words = 0
        }

        mutating func add(_ value: Double) {
            let part: Part = value < 10 ? .unit : value < 20 ? .teen : value < 100 ? .ten : .hundred
            let isNext =
                switch last {
                case .none, .magnitude: true
                case .hundred: part != .hundred && value > 0
                case .ten: part == .unit && value > 0
                case .unit, .teen: false
                }
            if !isNext { close() }
            groupBefore = group ?? 0
            group = groupBefore + value
            last = part
            words += 1
        }

        /// A half or a quarter: of the number before it ("two and a half"), of the magnitude before it ("a million
        /// and a half") or a number by itself ("half a million"). "Three quarters" counts them.
        mutating func add(fraction: Double, isQuarters: Bool) {
            if isQuarters, let group {
                self.group = group * fraction
            } else if let group {
                self.group = group + fraction
            } else if last == .magnitude {
                total += fraction * magnitude
            } else {
                close()
                group = fraction
            }
            last = .unit
            words += 1
        }

        /// English "two hundred", "fifteen hundred" and a bare "hundred".
        mutating func addHundred() {
            if let group, last == .unit || last == .teen, group >= 1 {
                if groupBefore >= 100 {
                    // "Two hundred three hundred": the three belongs to the second number.
                    splitOff(group - groupBefore, keeping: groupBefore)
                }
                self.group = (self.group ?? 1) * 100
            } else {
                if last != .none, last != .magnitude { close() }
                group = 100
            }
            last = .hundred
            words += 1
        }

        mutating func add(magnitude next: Double) {
            if last == .magnitude { close() }
            // "Two thousand three thousand": the three belongs to the second number.
            if next >= magnitude, let group { splitOff(group, keeping: nil) }
            if let group { counts.append(group) }
            total += (group ?? 1) * next
            group = nil
            last = .magnitude
            magnitude = next
            words += 1
        }

        /// "Zero point four", "two point five million".
        mutating func addDecimals(_ decimals: String, magnitude: Double?) {
            let whole = total + (group ?? 0)
            guard group != nil, whole <= largestExact, let value = Double("\(Int(whole)).\(decimals)"),
                !decimals.isEmpty
            else { return close() }
            counts.append(whole)
            if magnitude != nil { counts.append(value) }
            wholes.append(value * (magnitude ?? 1))
            words = 0
            close()
        }

        /// Ends the number without its last part, which starts the next one.
        private mutating func splitOff(_ part: Double, keeping rest: Double?) {
            group = rest
            close()
            group = part
            words = 1
        }
    }

    /// Numbers written with digits in a model's field, as doubles (`18 400` -> 18400, `17.4` -> 17.4).
    static func digitNumbers(_ text: String?) -> [Double] {
        var result: [Double] = []
        let raw = numberText(text)
        let clock = "(?<!\\d)(\\d{1,2}):(\\d{2})(?!\\d)"
        for match in ActionRegex.allMatches(clock, in: raw) {
            guard match.count > 2, let hour = match[1].flatMap(Double.init), let minute = match[2].flatMap(Double.init)
            else { continue }
            result.append(hour)
            if minute != 0 { result.append(minute) }
        }
        let withoutClock = ActionRegex.replacing(clock, in: raw, with: " ")
        for match in ActionRegex.allMatches("\\d{1,3}(?:[ ,]\\d{3})+(?!\\d)|\\d+(?:[.,]\\d+)?", in: withoutClock) {
            guard let scalar = match.first ?? nil else { continue }
            let isGrouped = ActionRegex.fullMatch("\\d{1,3}(?:[ ,]\\d{3})+", scalar) != nil
            let plain = isGrouped ? scalar.filter(\.isNumber) : scalar.replacingOccurrences(of: ",", with: ".")
            // What does not read as an exact number is still a number: infinity is never among the said ones.
            let value = Double(plain) ?? .infinity
            result.append(value <= largestExact ? value : .infinity)
        }
        return result
    }

    /// "ten" and "one" are numbers only in an English meeting; in a Polish one they are "this" and "they".
    private static let pronouns: Set<String> = ["ten", "one"]
    /// Words for a number that mostly mean something else in an English text ("a second", "Stu").
    private static let englishOtherMeanings: Set<String> = ["second", "sto", "stu"]
    private static let magnitudes: [String: Double] = [
        "tys": 1e3, "k": 1e3, "tysiac": 1e3, "tysiace": 1e3, "tysiecy": 1e3, "tysiaca": 1e3, "tysiacach": 1e3,
        "thousand": 1e3, "mln": 1e6, "milion": 1e6, "miliony": 1e6, "milionow": 1e6, "miliona": 1e6, "million": 1e6,
        "mld": 1e9, "miliard": 1e9, "miliardy": 1e9, "miliardow": 1e9, "miliarda": 1e9, "billion": 1e9,
    ]
    /// These are magnitudes only after digits ("28 tys.").
    private static let writtenMagnitudes: Set<String> = ["tys", "k", "mln", "mld"]

    private static func spokenMagnitude(_ word: String) -> Double? {
        writtenMagnitudes.contains(word) ? nil : magnitudes[word]
    }

    /// Polish ways of saying a number that the readers above do not know: an ordinal in any case ("na czwartym"), a
    /// numeral for people ("troje", "trzej") and the noun of a number ("dziesiątkę"). Only for what a transcript says,
    /// so that a text with the digit is not emptied; a model's own words claim no more for them, and they confirm only
    /// `countedNumbers`.
    private static let otherSaidForms: [String: Int] = {
        var result: [String: Int] = [:]
        func add(_ value: Int, _ stem: String, _ endings: String) {
            for ending in endings.split(separator: " ") { result[stem + ending] = value }
        }
        let hard = "y ego emu ym a e ej ych ymi"
        for (stem, value) in plHours where !["drug", "trzeci"].contains(stem) { add(value, stem, hard) }
        add(30, "trzydziest", hard)
        let soft = "i iego iemu im a ie iej ich imi"
        add(2, "drug", soft)
        add(3, "trzec", "i ia ie iego iemu im iej ich imi")
        add(2, "dw", "aj oje ojga ojgu ojgiem")
        add(3, "tr", "zej oje ojga ojgu ojgiem")
        add(4, "cz", "terej woro worga worgu worgiem")
        let collective = ["piec", "szesc", "siedm", "osm", "dziewiec", "dziesiec"]
        for (offset, stem) in collective.enumerated() { add(offset + 5, stem, "ioro iorga iorgu") }
        let nouns = [
            "jedyn": 1, "dwoj": 2, "troj": 3, "czwor": 4, "piat": 5, "szost": 6, "siodem": 7, "osem": 8,
            "dziewiat": 9, "dziesiat": 10, "jedenast": 11, "dwunast": 12, "trzynast": 13, "czternast": 14,
            "pietnast": 15, "szesnast": 16, "siedemnast": 17, "osiemnast": 18, "dziewietnast": 19, "dwudziest": 20,
            "trzydziest": 30,
        ]
        for (stem, value) in nouns { add(value, stem, "ka ke ce") }
        // Without "piątki", which are also Fridays, and "dziesiątki", which are also dozens.
        for (stem, value) in nouns where !["piat", "dziesiat"].contains(stem) { add(value, stem, "ki") }
        return result
    }()

    /// The numbers one utterance says in `otherSaidForms`; "dwudziestym pierwszym" is 21 and no 20 and 1. A masculine
    /// ordinal `spokenNumbers` reads is left to it.
    static func otherSaidNumbers(_ text: String) -> Set<Double> {
        let words = tokens(numberText(text))
        var result: Set<Double> = []
        var tens = 0
        for word in words {
            guard plOrdinals[word] == nil, let value = otherSaidForms[word] else {
                if tens > 0 { result.insert(Double(tens)) }
                tens = 0
                continue
            }
            if tens > 0, value < 10 {
                result.insert(Double(tens + value))
                tens = 0
            } else {
                if tens > 0 { result.insert(Double(tens)) }
                tens = [20, 30].contains(value) ? value : 0
                if tens == 0 { result.insert(Double(value)) }
            }
        }
        if tens > 0 { result.insert(Double(tens)) }
        return result
    }

    /// The numbers one utterance says, in every reading a field may use them in.
    static func saidNumbers(_ text: String, isEnglish: Bool) -> Set<Double> {
        var result = spokenNumbers(text, ignoring: isEnglish ? [] : pronouns)
        let words = tokens(numberText(text))
        result.formUnion(digitMagnitudes(words).map(\.product))
        result.formUnion(NotesNumberForms.spokenHours(words).map(Double.init))
        return result.filter { $0 <= largestExact }
    }

    /// The numbers a model's field claims, in digits and in words (spec rule 5).
    static func claimedNumbers(_ text: String, isEnglish: Bool) -> [Double] {
        let ignored = isEnglish ? englishOtherMeanings : pronouns.union(["second"])
        let words = NumberWords(numberText(text), ignoring: ignored)
        let magnified = digitMagnitudes(words.words)
        // "25 tys." claims 25 000 and no 25 of its own: "25 000" says it.
        var digits = digitNumbers(text)
        for number in magnified {
            if let index = digits.firstIndex(of: number.digits) { digits.remove(at: index) }
        }
        return digits + words.values(skipOne: true).wholes + magnified.map(\.product)
    }

    /// The numbers of a text that stand only before a thing counted ("3 osoby", "na 4. piętrze"): all that
    /// `otherSaidNumbers` may confirm. A number after a word of time, at the end of a sentence, alone, or written as a
    /// time or a date is none, and one that stands so anywhere in the text, or is written in words, is none. In doubt
    /// it is none: the card asks.
    static func countedNumbers(_ text: String, isEnglish: Bool) -> Set<Double> {
        let parts = numberText(text).split(whereSeparator: \.isWhitespace).map(String.init)
        var counted: Set<Double> = []
        var other: Set<Double> = []
        for (index, part) in parts.enumerated() {
            let numbers = digitNumbers(part)
            if numbers.isEmpty { continue }
            let previous = index > 0 ? parts[index - 1] : nil
            if index + 1 < parts.count, isCount(part, after: previous, before: parts[index + 1]) {
                counted.formUnion(numbers)
            } else {
                other.formUnion(numbers)
            }
        }
        var worded = claimedNumbers(text, isEnglish: isEnglish)
        for number in digitNumbers(text) {
            if let index = worded.firstIndex(of: number) { worded.remove(at: index) }
        }
        return counted.subtracting(other).subtracting(worded)
    }

    /// Folded words before a number that make it an hour or a day: "do 4", "by 4", "termin: 4".
    private static let wordsBeforeTime: Set<String> = [
        "a", "o", "do", "od", "po", "za", "przed", "miedzy", "okolo", "ok", "kolo", "godz", "g", "godzina", "godzine",
        "godziny", "godzinie", "termin", "terminie", "data", "dnia", "dzien", "at", "by", "before", "after", "from",
        "until", "till", "around", "between", "in", "on",
    ]

    /// Folded words after a number that name no thing counted.
    private static let noThingCounted: Set<String> = [
        "lub", "albo", "oraz", "czy", "czyli", "najpozniej", "bedzie", "beda", "bede", "jest", "sie", "punkt", "rano",
        "wieczorem", "wieczor", "poludniu", "popoludniu", "godzina", "godzine", "godzin", "godziny", "godzinie",
        "przed", "okolo", "miedzy", "kolo", "and", "sharp", "this", "next", "tonight", "morning", "afternoon",
        "evening",
    ]

    /// Whether the number `part` counts the thing named right after it. After "na" only "4." does, as in "na
    /// 4. piętrze": "na 4 będzie gotowe" is an hour.
    private static func isCount(_ part: String, after previous: String?, before next: String) -> Bool {
        let isOrdinal = part.hasSuffix(".")
        let digits = isOrdinal ? part.dropLast() : part[...]
        guard !digits.isEmpty, digits.allSatisfy(\.isNumber), let first = next.first, first.isLetter,
            !isOrdinal || first.isLowercase, let thing = tokens(next).first, thing.count > 2,
            !noThingCounted.contains(thing), !ActionDateResolver.isDay(thing), !ActionDateResolver.isMonthName(thing)
        else { return false }
        guard let before = tokens(previous).last else { return true }
        if before == "na" { return isOrdinal }
        return !wordsBeforeTime.contains(before) && !ActionDateResolver.isDay(before)
            && !ActionDateResolver.isMonthName(before)
    }

    /// A number in digits with its magnitude word ("28 tysięcy").
    private static func digitMagnitudes(_ words: [String]) -> [(digits: Double, product: Double)] {
        words.indices.dropFirst().compactMap { index in
            guard let magnitude = words[index] == "hundred" ? 100 : magnitudes[words[index]],
                words[index - 1].allSatisfy({ $0.isNumber || $0 == "." }), let digits = Double(words[index - 1])
            else { return nil }
            return (digits, digits * magnitude)
        }
    }
}

/// Finds email addresses and links in a text a model wrote, however they are written, and takes them out (spec
/// "Detection guard" rule 3, D1 and V5): literal, with spaces or brackets around the sign, percent or HTML encoded,
/// spoken in English or Polish ("ola małpa firma kropka pl", "ola at firma dot com"), with the words of the signs
/// spelled letter by letter ("a t", "d o t", "k r o p k a"), with hidden or lookalike characters, in any case, and with
/// a line break at the dot.
///
/// It errs on the side of taking out too much: a removed word is typed back on the card, a leaked address is not
/// taken back. Known limits, which stay in the text:
/// - neither the sign nor the dot is there: "ola firma pl";
/// - no dot and no ending: "anna at gmail", "anna na gmailu", "anna małpa firma" (only the `providers` are read
///   without one, and only after the sign or "małpa");
/// - other words for the signs: "ola przy firma punkt pl", "ola monkey firma period com", or the names of the letters:
///   "de o te com";
/// - everything in one word: "olaatfirmadotcom";
/// - a domain ending that is also a common word, after a dot and a space or line break: "firma. It", "firma.\nto";
/// - a spoken dot before an ending that `spokenDomains` does not have: "firma kropka to".
enum ActionContacts {
    struct Scrubbed: Equatable, Sendable {
        var text: String
        var addresses = 0
        var links = 0
    }

    /// The text without any address, and without any link that is not, whole and character for character, one of
    /// `links` (`webLinks`). A link that stays is not changed.
    static func scrubbed(_ text: String, keeping links: Set<String> = []) -> Scrubbed {
        var result = Scrubbed(text: text)
        // Removing one can bring the pieces of another together, so the text is read again until nothing is found.
        for _ in 0..<8 {
            let reading = Reading(result.text)
            var found = reading.addresses()
            if found.isEmpty {
                found = reading.links().filter { !$0.spellings.contains(where: links.contains) }.map(\.range)
                if found.isEmpty { return result }
                result.links += found.count
            } else {
                result.addresses += found.count
            }
            result.text = reading.removing(found)
        }
        result.text = ""
        return result
    }

    /// Any address or link at all, the user's own included: a person's name or a source phrase holds neither.
    static func isPresent(in text: String) -> Bool {
        let reading = Reading(text)
        return !reading.addresses().isEmpty || !reading.links().isEmpty
    }

    /// The web links a transcript line says literally, exactly as written there: the whole run of characters, and that
    /// run without the punctuation that may belong to the sentence ("…/Raport." and "…/Raport"). Nothing else is cut
    /// off, so "…/Report_" never gives "…/Report". A link that carries an address or a hidden character is left out.
    static func webLinks(in text: String) -> [String] {
        let reading = Reading(text)
        let links = reading.links()
        guard !links.isEmpty else { return [] }
        var isAddress = [Bool](repeating: false, count: text.unicodeScalars.count)
        for index in reading.addresses().joined() { isAddress[index] = true }
        return links.flatMap { link -> [String] in
            guard let whole = link.spellings.first, !isAddress[link.range].contains(true) else { return [] }
            let lower = whole.lowercased()
            let hasOtherScheme = lower.contains(":") && !lower.hasPrefix("http://") && !lower.hasPrefix("https://")
            // "firma.pl:8080/x" has a colon and no scheme.
            if hasOtherScheme, lower.contains("://") || !lower.prefix(while: { $0 != ":" }).contains(".") { return [] }
            return link.spellings.filter { !$0.unicodeScalars.contains(where: Reading.isHidden) }
        }
    }

    // MARK: Words

    /// The top-level domains a spoken or spaced-out domain may end with.
    private static let spokenDomains: Set<String> = [
        "pl", "com", "org", "net", "eu", "io", "de", "uk", "co", "ai", "dev", "info", "app", "gov", "edu", "biz", "cz",
        "sk", "fr", "es", "it", "us", "ua", "ch", "at", "nl", "be", "se", "no", "example", "online", "cloud", "shop",
        "store", "tech", "xyz", "site", "ru", "lt", "lv", "ee", "hu", "ro", "bg", "hr", "dk", "fi", "pt", "tr", "jp",
        "cn", "au", "nz", "ca", "br", "ie", "gr", "tv", "me", "cc", "ly", "gg",
    ]
    /// The ones that end an address even when nobody said the dot.
    private static let bareDomains: Set<String> = ["pl", "com", "org", "net", "eu", "io"]
    /// Endings that are no word, so they end a domain also after a dot and a space or line break, in any case.
    private static let splitDomains: Set<String> = ["pl", "com", "org", "biz", "gov", "edu", "xyz"]
    /// Endings that are also words: after a dot and a space they are the next sentence.
    private static let wordDomains: Set<String> = [
        "at", "it", "be", "no", "us", "es", "co", "de", "se", "me", "ca", "ie",
    ]
    /// Their full stop ends no sentence and no domain: "np. app".
    private static let abbreviations: Set<String> = [
        "np", "itd", "itp", "tj", "tzn", "tzw", "ul", "al", "nr", "str", "tel", "godz", "ok", "dr", "mgr", "inz",
        "prof",
        "etc", "eg", "ie", "vs", "mr", "mrs", "ms", "st", "no", "wg", "ds",
    ]
    /// Mail providers that are said without their ending: "anna małpa gmail".
    private static let providers: Set<String> = [
        "gmail", "outlook", "wp", "onet", "o2", "icloud", "interia", "yahoo", "hotmail", "proton", "tlen",
    ]
    /// After a bare "at" only these: "at the net" is ordinary English.
    private static let certainDomains: Set<String> = ["pl", "com"]
    /// Longer endings that are domains also when written with a capital ("firma.Online").
    private static let longDomains: Set<String> = [
        "com", "org", "net", "info", "app", "dev", "gov", "edu", "biz", "example", "online", "cloud", "shop", "store",
        "tech", "xyz", "site", "page", "link", "click", "live", "email", "zip", "mov",
    ]
    /// The country domains, for the same: "firma.Pl" is a domain, "Zrobione.Potem" a missing space.
    private static let countryDomains: Set<String> = [
        "ac", "ad", "ae", "af", "ag", "ai", "al", "am", "ao", "aq", "ar", "as", "at", "au", "aw", "ax", "az", "ba",
        "bb", "bd", "be", "bf", "bg", "bh", "bi", "bj", "bm", "bn", "bo", "br", "bs", "bt", "bw", "by", "bz", "ca",
        "cc", "cd", "cf", "cg", "ch", "ci", "ck", "cl", "cm", "cn", "co", "cr", "cu", "cv", "cw", "cx", "cy", "cz",
        "de", "dj", "dk", "dm", "do", "dz", "ec", "ee", "eg", "er", "es", "et", "eu", "fi", "fj", "fk", "fm", "fo",
        "fr", "ga", "gb", "gd", "ge", "gf", "gg", "gh", "gi", "gl", "gm", "gn", "gp", "gq", "gr", "gs", "gt", "gu",
        "gw", "gy", "hk", "hm", "hn", "hr", "ht", "hu", "id", "ie", "il", "im", "in", "io", "iq", "ir", "is", "it",
        "je", "jm", "jo", "jp", "ke", "kg", "kh", "ki", "km", "kn", "kp", "kr", "kw", "ky", "kz", "la", "lb", "lc",
        "li", "lk", "lr", "ls", "lt", "lu", "lv", "ly", "ma", "mc", "md", "me", "mg", "mh", "mk", "ml", "mm", "mn",
        "mo", "mp", "mq", "mr", "ms", "mt", "mu", "mv", "mw", "mx", "my", "mz", "na", "nc", "ne", "nf", "ng", "ni",
        "nl", "no", "np", "nr", "nu", "nz", "om", "pa", "pe", "pf", "pg", "ph", "pk", "pl", "pm", "pn", "pr", "ps",
        "pt", "pw", "py", "qa", "re", "ro", "rs", "ru", "rw", "sa", "sb", "sc", "sd", "se", "sg", "sh", "si", "sk",
        "sl", "sm", "sn", "so", "sr", "ss", "st", "su", "sv", "sx", "sy", "sz", "tc", "td", "tf", "tg", "th", "tj",
        "tk", "tl", "tm", "tn", "to", "tr", "tt", "tv", "tw", "tz", "ua", "ug", "uk", "us", "uy", "uz", "va", "vc",
        "ve", "vg", "vi", "vn", "vu", "wf", "ws", "ye", "yt", "za", "zm", "zw",
    ]
    /// File names and products that look like a domain and are not one (none of these is a top-level domain).
    private static let fileEndings: Set<String> = [
        "js", "ts", "jsx", "tsx", "css", "htm", "html", "sql", "swift", "log", "pdf", "doc", "docx", "xls", "xlsx",
        "ppt", "pptx", "csv", "txt", "json", "xml", "yml", "yaml", "png", "jpg", "jpeg", "gif",
    ]
    /// Letters of other scripts drawn like Latin ones, for recognising "at" and "dot" only.
    private static let lookalikes: [Character: Character] = [
        "а": "a", "е": "e", "о": "o", "р": "p", "с": "c", "у": "y", "х": "x", "т": "t", "к": "k", "м": "m", "ԁ": "d",
        "ο": "o", "α": "a", "τ": "t", "ı": "i", "і": "i", "ј": "j", "ѕ": "s", "ρ": "p", "κ": "k",
    ]

    /// `name.ending` in literal text is a domain, not a file, an abbreviation or a missing space after a full stop.
    private static func isDomain(_ labels: [Substring], hasPath: Bool) -> Bool {
        guard let last = labels.last, labels.count > 1 else { return false }
        if last.allSatisfy(\.isNumber) {
            return labels.count == 4 && labels.allSatisfy { Int($0).map { $0 < 256 } ?? false }
        }
        guard last.count > 1, last.contains(where: \.isLetter) else { return false }
        if hasPath { return true }
        let ending = last.lowercased()
        if fileEndings.contains(ending) { return false }
        if labels.count == 2, labels[0].lowercased() == "m", ending == "in" { return false }
        let isNextSentence =
            last.first?.isUppercase == true && last.dropFirst().first?.isLowercase == true
            && labels[labels.count - 2].last?.isLowercase == true
        return !isNextSentence || longDomains.contains(ending) || countryDomains.contains(ending)
    }

    /// Nothing but addresses and links is in the text: no other letter or digit.
    static func isNothingElse(in text: String) -> Bool {
        let reading = Reading(text)
        let found = reading.mentions().map(\.shown) + reading.links().map(\.range)
        guard !found.isEmpty else { return false }
        return !reading.removing(found).unicodeScalars.contains { ActionText.isWord($0) && $0 != "_" }
    }

    // MARK: Masking

    /// An address in a text as the evidence shows it: what stands before the sign stays, the rest is "@…".
    struct Mask: Sendable {
        var range: Range<String.Index>
        /// Where the sign begins, written or said.
        var sign: String.Index
    }

    /// Every address of a text, in order and without overlaps.
    static func masks(in text: String) -> [Mask] {
        var merged: [(range: Range<Int>, sign: Int)] = []
        for next in Reading(text).mentions().sorted(by: { $0.shown.lowerBound < $1.shown.lowerBound }) {
            if let last = merged.last, next.shown.lowerBound < last.range.upperBound {
                merged[merged.count - 1] = (
                    last.range.lowerBound..<max(last.range.upperBound, next.shown.upperBound), min(last.sign, next.sign)
                )
            } else {
                merged.append((next.shown, next.sign))
            }
        }
        let scalars = text.unicodeScalars
        var offset = 0
        var index = scalars.startIndex
        func move(to target: Int) -> String.Index {
            index = scalars.index(index, offsetBy: target - offset)
            offset = target
            return index
        }
        return merged.map { mention in
            let start = move(to: mention.range.lowerBound)
            let sign = move(to: mention.sign)
            return Mask(range: start..<move(to: mention.range.upperBound), sign: sign)
        }
    }

    /// A part of the text with its addresses masked: "anna małpa firma kropka pl" and "anna@firma.pl" are "anna@…". The
    /// masks are those of the whole text, so a part that begins or ends inside an address does not show its domain.
    static func masked(_ text: String, part: Range<String.Index>, masks: [Mask]) -> String {
        let scalars = text.unicodeScalars
        var result = ""
        var index = part.lowerBound
        for mask in masks where mask.range.upperBound > index && mask.sign < part.upperBound {
            let start = max(index, mask.range.lowerBound)
            result += String(scalars[index..<start])
            let local = scalars[start..<max(start, mask.sign)]
            // "anna (małpa) firma": the bracket belongs to the sign.
            let end = local.lastIndex { !$0.properties.isWhitespace && !"([{<,".unicodeScalars.contains($0) }
            if let end { result += String(local[...end]) }
            result += "@…"
            index = min(part.upperBound, mask.range.upperBound)
        }
        return result + String(scalars[index..<part.upperBound])
    }

    /// The whole text with its addresses masked.
    static func masked(_ text: String) -> String {
        masked(text, part: text.startIndex..<text.endIndex, masks: masks(in: text))
    }

    // MARK: Reading

    /// An address: what to take out of a field, and what to mask in the evidence.
    private struct Mention {
        var range: Range<Int>
        /// From the first word of its local part to the end of its domain.
        var shown: Range<Int>
        var sign: Int
    }

    private struct Link {
        /// Where it stands in the original, without the punctuation of the sentence around it.
        var range: Range<Int>
        /// The exact texts it can be, the whole run of characters first; none for a spoken link.
        var spellings: [String] = []
    }

    /// One text prepared for the search: hidden characters left out, lookalike signs as ASCII, encoded signs
    /// decoded, each with its place in the original.
    private struct Reading {
        private enum Kind: Equatable {
            case word(String)
            case at
            case dot
        }
        private struct Token {
            var kind: Kind
            var start: Int
            var end: Int
            /// Brackets stand right around it: "(at)", "[.]", "{ dot }".
            var isBracketed = false
            /// Put together from single letters: "a t".
            var isSpelled = false
        }

        private let original: [Unicode.Scalar]
        private let scalars: [Unicode.Scalar]
        /// The original scalars each scalar stands for.
        private let sources: [Range<Int>]
        private let tokens: [Token]

        init(_ text: String) {
            original = Array(text.unicodeScalars)
            var scalars: [Unicode.Scalar] = []
            var sources: [Range<Int>] = []
            var index = 0
            while index < original.count {
                let scalar = original[index]
                if scalar == "%" || scalar == "&", let (sign, length) = Self.encodedSign(original, at: index) {
                    scalars.append(sign)
                    sources.append(index..<index + length)
                    index += length
                    continue
                }
                if scalar.isASCII {
                    scalars.append(scalar)
                    sources.append(index..<index + 1)
                } else if !Self.isHidden(scalar) {
                    for part in String(scalar).precomposedStringWithCompatibilityMapping.unicodeScalars {
                        scalars.append(Self.sign(part))
                        sources.append(index..<index + 1)
                    }
                }
                index += 1
            }
            self.scalars = scalars
            self.sources = sources
            tokens = Self.tokens(scalars)
        }

        static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
            if scalar.properties.isWhitespace { return false }
            return scalar.properties.isDefaultIgnorableCodePoint || scalar.properties.generalCategory == .format
                || scalar.properties.generalCategory == .control
        }

        private static let encodedSigns: [(String, Unicode.Scalar)] = [
            ("%40", "@"), ("&#64;", "@"), ("&#064;", "@"), ("&#x40;", "@"), ("&commat;", "@"), ("%2e", "."),
            ("&#46;", "."), ("&#046;", "."), ("&#x2e;", "."), ("&period;", "."),
        ]

        private static func encodedSign(_ text: [Unicode.Scalar], at index: Int) -> (Unicode.Scalar, Int)? {
            for (code, sign) in encodedSigns {
                let length = code.unicodeScalars.count
                guard index + length <= text.count else { continue }
                let same = zip(text[index..<index + length], code.unicodeScalars).allSatisfy {
                    $0.properties.lowercaseMapping == String($1)
                }
                if same { return (sign, length) }
            }
            return nil
        }

        private static func sign(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
            switch scalar.value {
            case 0x3002, 0x00B7, 0x2027, 0x2219, 0x22C5, 0x06D4, 0xA4F8, 0x2022: "."
            case 0x2236, 0xA789, 0x02D0: ":"
            case 0x2215, 0x2044, 0x29F8, 0x2571: "/"
            default: scalar
            }
        }

        private static func isWordPart(_ scalar: Unicode.Scalar) -> Bool {
            scalar != "_" && (ActionText.isWord(scalar) || ActionText.isMark(scalar))
        }

        private static func tokens(_ scalars: [Unicode.Scalar]) -> [Token] {
            var result: [Token] = []
            var index = 0
            while index < scalars.count {
                let start = index
                if isWordPart(scalars[index]) {
                    while index < scalars.count, isWordPart(scalars[index]) { index += 1 }
                    let folded = ActionText.fold(String(String.UnicodeScalarView(scalars[start..<index])))
                    let word = String(folded.map { lookalikes[$0] ?? $0 })
                    result.append(Token(kind: .word(word), start: start, end: index))
                    continue
                }
                index += 1
                if scalars[start] == "@" { result.append(Token(kind: .at, start: start, end: index)) }
                if scalars[start] == "." { result.append(Token(kind: .dot, start: start, end: index)) }
            }
            result = joiningSpelledWords(result)
            for position in result.indices {
                var before = result[position].start - 1
                while before >= 0, scalars[before] == " " { before -= 1 }
                var after = result[position].end
                while after < scalars.count, scalars[after] == " " { after += 1 }
                result[position].isBracketed =
                    before >= 0 && after < scalars.count && "([{<".unicodeScalars.contains(scalars[before])
                    && ")]}>".unicodeScalars.contains(scalars[after])
            }
            return result
        }

        /// The words for the signs; `?` is any last vowel ("kropka", "kropkę").
        private static let signWords: [[Character]] = ["kropk?", "malp?", "dot", "at"].map(Array.init)

        /// "k r o p k a", "d-o-t" and "a. t." as the words they spell.
        private static func joiningSpelledWords(_ tokens: [Token]) -> [Token] {
            func letter(_ index: Int) -> Character? {
                guard index < tokens.count, case .word(let word) = tokens[index].kind, word.count == 1 else {
                    return nil
                }
                return word.first
            }
            /// The index after the last letter of `sign`, when it is spelled from `index` on.
            func end(of sign: [Character], at index: Int) -> Int? {
                var next = index
                var hasDots = false
                for (position, expected) in sign.enumerated() {
                    if position > 0, next < tokens.count, tokens[next].kind == .dot {
                        next += 1
                        hasDots = true
                    }
                    guard let letter = letter(next), letter == expected || (expected == "?" && "aeiyo".contains(letter))
                    else { return nil }
                    next += 1
                }
                // "D. o. t. com": the last letter has its full stop too.
                return hasDots && next < tokens.count && tokens[next].kind == .dot ? next + 1 : next
            }
            var result: [Token] = []
            var index = 0
            while index < tokens.count {
                let spelled =
                    letter(index) == nil
                    ? nil : signWords.lazy.compactMap { sign in end(of: sign, at: index).map { (sign, $0) } }.first
                guard let (sign, next) = spelled else {
                    result.append(tokens[index])
                    index += 1
                    continue
                }
                let word = String(sign).replacingOccurrences(of: "?", with: "a")
                result.append(
                    Token(kind: .word(word), start: tokens[index].start, end: tokens[next - 1].end, isSpelled: true))
                index = next
            }
            return result
        }

        // MARK: Tokens

        private func word(_ index: Int) -> String? {
            guard tokens.indices.contains(index), case .word(let word) = tokens[index].kind else { return nil }
            return word
        }

        private func isLetter(_ index: Int) -> Bool { word(index)?.count == 1 }

        /// A letter, or the "a t" inside a spelled name ("m a t e u s z").
        private func isSpelledPart(_ index: Int) -> Bool {
            isLetter(index) || (word(index) == "at" && tokens[index].isSpelled)
        }

        private func isSpaced(_ index: Int) -> Bool {
            index < 0 || index >= scalars.count || scalars[index].properties.isWhitespace
        }

        /// A dot said as a word or bracketed, or a full stop with no space at either side.
        private func isDot(_ index: Int) -> Bool {
            guard tokens.indices.contains(index) else { return false }
            let token = tokens[index]
            switch token.kind {
            case .dot: return token.isBracketed || !(isSpaced(token.start - 1) || isSpaced(token.end))
            case .word(let word): return word == "dot" || word.hasPrefix("kropk")
            case .at: return false
            }
        }

        /// The words from `index` that spell a domain ending of `known`, letter by letter or whole: the index after it.
        private func ending(at index: Int, in known: Set<String>) -> Int? {
            guard let first = word(index) else { return nil }
            if known.contains(first) { return index + 1 }
            var letters = ""
            var next = index
            var end: Int?
            while let letter = word(next), letter.count == 1, letters.count < 7 {
                letters += letter
                next += 1
                // The longest one: the letters after it may be words of their own ("p l a potem").
                if letters.count > 1, known.contains(letters) { end = next }
            }
            return end
        }

        /// The end of a domain ending that stands after a full stop and a space or line break: "firma.\nPL".
        private func splitEnding(after dot: Int) -> Int? {
            guard let previous = word(dot - 1), previous.count > 1, previous.contains(where: \.isLetter),
                !ActionContacts.abbreviations.contains(previous), !isSpaced(tokens[dot].start - 1),
                tokens.indices.contains(dot + 1),
                scalars[tokens[dot].end..<tokens[dot + 1].start].allSatisfy(\.properties.isWhitespace)
            else { return nil }
            if let end = ending(at: dot + 1, in: ActionContacts.splitDomains) { return end }
            // Other endings begin the next sentence when they have a capital or are ordinary words.
            let written = scalars[tokens[dot + 1].start..<tokens[dot + 1].end]
            guard let next = word(dot + 1), !ActionContacts.wordDomains.contains(next),
                !written.contains(where: \.properties.isUppercase)
            else { return nil }
            return ending(at: dot + 1, in: ActionContacts.spokenDomains)
        }

        // MARK: Addresses

        /// The places of every address, in original scalars.
        func addresses() -> [Range<Int>] { mentions().map(\.range) }

        func mentions() -> [Mention] {
            var found: [Mention] = []
            // The sign with something at both sides and no space: whatever is written there is an address.
            var chunk = 0
            while chunk < scalars.count {
                var end = chunk
                while end < scalars.count, !scalars[end].properties.isWhitespace { end += 1 }
                if let sign = scalars[chunk..<end].firstIndex(of: "@"),
                    scalars[chunk..<sign].contains(where: Self.isWordPart),
                    scalars[sign..<end].contains(where: Self.isWordPart)
                {
                    var start = sign
                    while start > chunk,
                        Self.isWordPart(scalars[start - 1]) || "._%+-".unicodeScalars.contains(scalars[start - 1])
                    {
                        start -= 1
                    }
                    var last = end
                    while last > sign + 1, !Self.isWordPart(scalars[last - 1]) { last -= 1 }
                    found.append(
                        Mention(range: place(chunk..<end), shown: place(start..<last), sign: sources[sign].lowerBound))
                }
                chunk = end + 1
            }
            var index = 0
            // Where the last one ended: each part of a chain is read once.
            var limit = 0
            while index < tokens.count {
                guard let isCertain = atSign(index), let end = domainEnd(after: index, isCertain: isCertain) else {
                    index += 1
                    continue
                }
                let local = localStart(before: index, limit: limit)
                // Before a bare or spelled "at" may stand any word of the sentence, so a field keeps it.
                let start = isCertain || tokens[index].isSpelled ? local : index
                let first = local == index && index > limit && word(index - 1) != nil ? index - 1 : local
                found.append(
                    Mention(
                        range: place(tokens[start].start..<tokens[end - 1].end),
                        shown: place(tokens[first].start..<tokens[end - 1].end),
                        sign: sources[tokens[index].start].lowerBound))
                limit = end
                index = max(end, index + 1)
            }
            return found
        }

        /// `true` for the sign, "małpa" and a bracketed "at"; `false` for a bare "at", which is mostly a preposition.
        private func atSign(_ index: Int) -> Bool? {
            switch tokens[index].kind {
            case .at: return true
            case .dot: return nil
            case .word(let word):
                if word.hasPrefix("malp"), word.count <= 7 { return true }
                if tokens[index].isBracketed, ["at", "a", "et"].contains(word) { return true }
                return ["at", "et"].contains(word) ? false : nil
            }
        }

        /// The end of the domain that follows an "at": its words, a dot, and what comes after the dot.
        private func domainEnd(after at: Int, isCertain: Bool) -> Int? {
            var next = at + 1
            var words = 0
            // A provider by itself, unless its ending follows ("gmail kropka com", "wp pl"). "Look at Gmail" is no
            // address, so only the sign and "małpa" count here.
            if isCertain, let provider = word(next), ActionContacts.providers.contains(provider), !isDot(next + 1),
                !(tokens.indices.contains(next + 1) && tokens[next + 1].kind == .dot
                    && ending(at: next + 2, in: ActionContacts.spokenDomains) != nil),
                ending(at: next + 1, in: ActionContacts.bareDomains) == nil
            {
                return next + 1
            }
            while next < tokens.count {
                if words > 0, words <= (isCertain ? 4 : 2),
                    let end = ending(at: next, in: isCertain ? bareDomains : certainDomains)
                {
                    return end
                }
                if words > 0, isDot(next) || (isCertain && tokens[next].kind == .dot) {
                    let isLiteral = tokens[next].kind == .dot
                    if let end = ending(at: next + 1, in: spokenDomains) { return chain(from: end) }
                    let isLoose = isLiteral && !isDot(next)
                    guard !isLoose, isCertain || !isLiteral, let last = word(next + 1),
                        last.contains(where: \.isLetter)
                    else { return nil }
                    return chain(from: isLetter(next + 1) ? lettersEnd(next + 1) : next + 2)
                }
                guard word(next) != nil else { return nil }
                words += 1
                let isSpelled = (at + 1...next).allSatisfy(isSpelledPart)
                if words > (isCertain ? 12 : (isSpelled ? 12 : 3)) { return nil }
                next += 1
            }
            return nil
        }

        private func lettersEnd(_ start: Int) -> Int {
            var end = start
            while isLetter(end), end - start < 7 { end += 1 }
            return end
        }

        /// Further ".pl" after the first ending ("com kropka pl").
        private func chain(from end: Int) -> Int {
            var end = end
            while isDot(end), word(end + 1) != nil { end = isLetter(end + 1) ? lettersEnd(end + 1) : end + 2 }
            return end
        }

        /// The first word of "jan kropka nowak małpa …" or of a name spelled in letters, not before `limit`. Before a
        /// spelled "a t" only letters and joined words count, as before a bare "at".
        private func localStart(before at: Int, limit: Int) -> Int {
            let connectors: Set<String> = ["myslnik", "podkreslnik", "podkreslenie", "minus", "dash", "underscore"]
            var start = at
            if at > limit, word(at - 1) != nil, !tokens[at].isSpelled || isSpelledPart(at - 1) { start = at - 1 }
            while start > limit, start < at {
                if isSpelledPart(start), isSpelledPart(start - 1) {
                    start -= 1
                } else if start > limit + 1, word(start - 2) != nil,
                    isDot(start - 1) || word(start - 1).map(connectors.contains) == true
                {
                    start -= 2
                } else {
                    break
                }
            }
            return start
        }

        // MARK: Links

        private static let label = "[\\p{L}\\p{N}\\p{M}_\\-]++"
        private static let literalLink =
            "(?i)[a-z][a-z0-9+.\\-]{0,20}://\\S*"
            + "|(?<![\\p{L}\\p{N}])(?:mailto|tel|sms|callto|skype|facetime|webcal|javascript|file|zoommtg|msteams):\\S+"
            + "|(?<![\\p{L}\\p{N}])www\\.\\S+"
        private static let literalDomain =
            "(?<![\\p{L}\\p{N}\\p{M}_.\\-])(\(label)(?:\\.\(label))++)(:\\d{1,5})?([/?#\\\\]\\S*)?"

        func links() -> [Link] {
            var found: [Link] = []
            let text = String(String.UnicodeScalarView(scalars))
            // UTF-16 offsets of the matches to scalars.
            var offsets: [Int] = []
            for (index, scalar) in scalars.enumerated() {
                offsets.append(index)
                if scalar.value > 0xFFFF { offsets.append(index) }
            }
            offsets.append(scalars.count)
            var covered = 0
            func add(_ range: NSRange) {
                let start = offsets[range.location]
                guard start >= covered, range.length > 0 else { return }
                let link = literal(from: start)
                covered = link.end
                found.append(link.link)
            }
            var matches = ActionRegex.ranges(Self.literalLink, in: text).map(\.range)
            for match in ActionRegex.ranges(Self.literalDomain, in: text) {
                let labels = (text as NSString).substring(with: match.range(at: 1)).split(separator: ".")
                let hasPath = match.range(at: 2).length > 0 || match.range(at: 3).length > 1
                if isDomain(labels, hasPath: hasPath) { matches.append(match.range) }
            }
            for range in matches.sorted(by: { ($0.location, -$0.length) < ($1.location, -$1.length) }) { add(range) }

            var dot = 1
            var limit = 0
            while dot < tokens.count {
                guard word(dot - 1) != nil, let end = spokenEnding(after: dot) else {
                    dot += 1
                    continue
                }
                var start = dot - 1
                while start > limit + 1, isDot(start - 1), word(start - 2) != nil { start -= 2 }
                while start > limit, isSpelledPart(start), isSpelledPart(start - 1) { start -= 1 }
                // Each part of a chain is read once.
                limit = chain(from: end)
                var last = tokens[limit - 1].end
                if last < scalars.count, "/?#:".unicodeScalars.contains(scalars[last]) { last = runEnd(from: last) }
                found.append(Link(range: place(tokens[start].start..<last)))
                dot = limit
            }
            return found
        }

        /// The end of the domain ending after a dot that is not simply written: said, bracketed, or with a space or a
        /// line break beside it.
        private func spokenEnding(after dot: Int) -> Int? {
            let token = tokens[dot]
            if token.kind != .dot { return isDot(dot) ? ending(at: dot + 1, in: spokenDomains) : nil }
            if token.isBracketed || isSpaced(token.start - 1) { return ending(at: dot + 1, in: spokenDomains) }
            return isSpaced(token.end) ? splitEnding(after: dot) : nil
        }

        private func runEnd(from start: Int) -> Int {
            var end = start
            while end < scalars.count, !scalars[end].properties.isWhitespace { end += 1 }
            return end
        }

        /// The link that starts here: everything up to the next space, and where the sentence's punctuation may begin.
        private func literal(from start: Int) -> (link: Link, end: Int) {
            let whole = runEnd(from: start)
            var end = whole
            var ends = [whole]
            /// Closing brackets that no bracket inside the link opens belong to the sentence.
            var unopened = [")": 0, "]": 0, "}": 0] as [Unicode.Scalar: Int]
            for scalar in scalars[start..<whole] {
                switch scalar {
                case ")", "]", "}": unopened[scalar, default: 0] += 1
                case "(": unopened[")", default: 0] -= 1
                case "[": unopened["]", default: 0] -= 1
                case "{": unopened["}", default: 0] -= 1
                default: break
                }
            }
            let isQuoted = start > 0 && scalars[start - 1] == "'"
            while end > start + 1 {
                let last = scalars[end - 1]
                if let count = unopened[last] {
                    guard count > 0 else { break }
                    unopened[last] = count - 1
                } else if last == "'" {
                    guard isQuoted else { break }
                } else if !".,;:!?\"”“„»«<>".unicodeScalars.contains(last) {
                    break
                }
                end -= 1
                // No sentence ends in more signs than this, and each one is another text to compare.
                if ends.count <= 8 { ends.append(end) }
            }
            if whole - end > 8 { ends = [whole] }
            let spellings = ends.map { String(String.UnicodeScalarView(original[place(start..<$0)])) }
            return (Link(range: place(start..<end), spellings: spellings), whole)
        }

        // MARK: Places

        private func place(_ range: Range<Int>) -> Range<Int> {
            sources[range.lowerBound].lowerBound..<sources[range.upperBound - 1].upperBound
        }

        /// The original text without these places, each replaced by a space so that its neighbours do not join.
        func removing(_ places: [Range<Int>]) -> String {
            var result = String.UnicodeScalarView()
            var index = 0
            func keep(to end: Int) {
                while index < end {
                    if original[index] != " " || result.last != " " { result.append(original[index]) }
                    index += 1
                }
            }
            for place in places.sorted(by: { $0.lowerBound < $1.lowerBound }) where place.upperBound > index {
                keep(to: place.lowerBound)
                if result.last != " " { result.append(" ") }
                index = place.upperBound
            }
            keep(to: original.count)
            return String(result).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}

/// Regular expressions over `String`. The patterns are constants, compiled once; a pattern that does not compile
/// (never in the tables of these files) reads as no match rather than trapping, because plugin code never traps.
enum ActionRegex {
    private static let compiled = Mutex<[String: NSRegularExpression]>([:])

    private static func regex(_ pattern: String) -> NSRegularExpression? {
        compiled.withLock { cache in
            if let known = cache[pattern] { return known }
            let regex = try? NSRegularExpression(pattern: pattern)
            cache[pattern] = regex
            return regex
        }
    }

    static func contains(_ pattern: String, in text: String) -> Bool {
        regex(pattern)?.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) != nil
    }

    static func firstMatch(_ pattern: String, in text: String) -> [String?]? {
        let source = text as NSString
        return regex(pattern)?.firstMatch(in: text, range: NSRange(location: 0, length: source.length))
            .map { groups($0, in: source) }
    }

    static func allMatches(_ pattern: String, in text: String) -> [[String?]] {
        let source = text as NSString
        return ranges(pattern, in: text).map { groups($0, in: source) }
    }

    /// The matches with their UTF-16 ranges.
    static func ranges(_ pattern: String, in text: String) -> [NSTextCheckingResult] {
        regex(pattern)?.matches(in: text, range: NSRange(location: 0, length: text.utf16.count)) ?? []
    }

    /// The whole text matches, to its very end (`$` would accept a trailing line break).
    static func fullMatch(_ pattern: String, _ text: String) -> [String?]? {
        firstMatch("\\A(?:\(pattern))\\z", in: text)
    }

    static func replacing(_ pattern: String, in text: String, with template: String) -> String {
        regex(pattern)?.stringByReplacingMatches(
            in: text, range: NSRange(location: 0, length: text.utf16.count), withTemplate: template) ?? text
    }

    /// Cut by UTF-16 offsets, so a capture that ends inside a grapheme (a digit with a combining mark) is not lost.
    private static func groups(_ match: NSTextCheckingResult, in text: NSString) -> [String?] {
        (0..<match.numberOfRanges).map { index in
            let range = match.range(at: index)
            return range.location == NSNotFound ? nil : text.substring(with: range)
        }
    }
}
