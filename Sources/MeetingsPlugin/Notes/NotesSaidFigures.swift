import Foundation
import LintelCore

/// The numbers a meeting said, read in more of the ways people say them than `NotesNumberForms` knows. The fact
/// guard asks it when a number of a line is not found the plain way:
/// - "and", or a number before "hundred": "nine hundred and ten", "fifteen hundred";
/// - a half: "two and a half grand", "dwa i pół tysiąca", "ninety seven and a half";
/// - two numbers said short: "cztery dwieście" (4200, Polish), "two ten" (2.10), "nineteen ninety-six",
///   "seventeen nine" (17 900, English);
/// - money and length in two parts: "five pounds eighty" (5.80), "1 metre 60" and "a metre forty" (1.4 m and 140 cm);
/// - a colloquial thousand or million behind it: "piętnaście kafli", "dwie bańki", "fifteen k";
/// - an ordinal in digits ("28th"), and a Polish ordinal as the hour of a time ("między dziesiątą a szesnastą").
///
/// Where a way of saying could also be two things said side by side, it is read only when nothing counted follows:
/// a number that nobody said is worse in the notes than a true one that is missing.
///
/// Every value here is in hundredths. A value backs a line's number for the unit or currency it was said with; one
/// said bare backs any unit the meeting names, and any currency while the meeting names none.
struct NotesSaidFigures: Sendable {
    enum Unit: Hashable, Sendable {
        case zloty, pound, dollar, euro
        case percent, millimetre, centimetre, metre, kilometre, gram, kilogram, millilitre, litre
        case minute, hour, day, week, month

        var isCurrency: Bool { [.zloty, .pound, .dollar, .euro].contains(self) }
    }

    /// A number said with a magnitude word right behind it: "jedenaście tysięcy trzysta" says 11 thousand.
    struct Head: Hashable, Sendable {
        var number: Int
        var magnitude: Int
    }

    /// One number of a line of the notes.
    struct LineNumber: Equatable, Sendable {
        /// The number as `NotesText.numberUnits` writes it; digits grouped by spaces ("25 000") are one number.
        var written: String
        /// The same with the letters written onto it ("1.5h", "25k"), when there are any.
        var withSuffix: String?
        /// The magnitude written behind it ("tys.", "mln", "k").
        var magnitude: Int?
        var unit: Unit?
        /// The word before it, which tells a time of day ("o 10", "między 10 a 16").
        var previousWord: String?
        /// No word follows it but the one to the other end of a range: "o 10" is a time, "do 10 osób" is not.
        var closesTime = false
    }

    /// The words after which a number is a time of day.
    static let timeWords: Set<String> = [
        "o", "od", "do", "miedzy", "a", "na", "po", "przed", "godz", "godzina", "godzinie", "godziny",
    ]

    private(set) var figures: [Int: Set<Unit?>] = [:]
    private(set) var heads: Set<Head> = []
    private(set) var clockHours: Set<Int> = []
    private var named: Set<Unit> = []
    /// The numbers the meeting writes in digits right behind a word: "etap 3", "sala 2".
    private var labels: Set<String> = []

    init(texts: [String], language: NotesLanguage) {
        for text in texts {
            read(Self.tokens(text), english: language == .english)
            for match in TextNormalizer.normalize(text).matches(of: /(\p{L}+) ?(\d+)/) {
                labels.insert("\(match.output.1) \(match.output.2)")
            }
        }
    }

    /// Whether `number` can stand with `magnitude`: it was said with it, or it was said on its own, with no unit, in a
    /// meeting that says that magnitude ("płace to 780 tysięcy, media 210").
    func said(_ number: Int, with magnitude: Int) -> Bool {
        heads.contains(Head(number: number, magnitude: magnitude))
            || (figures[number]?.contains(Unit?.none) == true && heads.contains { $0.magnitude == magnitude })
    }

    /// Whether the meeting said `value` for a number written with `unit`.
    func backs(_ value: Int, unit: Unit?) -> Bool {
        guard let said = figures[value] else { return false }
        guard let unit else { return true }
        if !named.contains(unit), !unit.isCurrency || named.contains(where: \.isCurrency) { return false }
        return said.contains(Unit?.none) || said.contains(unit)
    }

    // MARK: A line

    /// "25 000" is one number. "Q3 250" and, in a meeting that writes "etap 3", "Etap 3 250" are two: a label and a
    /// number, unless the second group starts with a zero, which no number of its own does.
    func lineNumbers(in text: String) -> [LineNumber] {
        let normalized = TextNormalizer.normalize(text)
        var found: [(range: Range<String.Index>, written: String)] = []
        for match in normalized.matches(of: /\d[\p{L}\p{N}]*(?:[.,:\/\-]\d[\p{L}\p{N}]*)*/) {
            let written = String(match.output).replacingOccurrences(of: ",", with: ".")
            if let last = found.last, written.hasPrefix("0") || !isLabel(last.range, in: normalized),
                Self.isSpace(normalized[last.range.upperBound..<match.range.lowerBound]),
                last.written.wholeMatch(of: /\d{1,3}(?:\d{3})*/) != nil,
                written.wholeMatch(of: /\d{3}(?:\.\d{1,2})?/) != nil
            {
                found[found.count - 1] = (last.range.lowerBound..<match.range.upperBound, last.written + written)
                continue
            }
            found.append((match.range, written))
        }
        return found.map { range, written -> LineNumber in
            var number = LineNumber(written: written)
            var rest = normalized[range.upperBound...]
            // "25k", "2.5mln", "1.5h"; an ordinal ("28th") is a number of its own.
            if let joined = written.wholeMatch(of: /(\d+(?:\.\d+)?)(\p{L}+)/),
                !["st", "nd", "rd", "th"].contains(joined.output.2)
            {
                (number.written, number.withSuffix) = (String(joined.output.1), written)
                let suffix = String(joined.output.2)
                // A "k" of its own, or behind thousands, is left alone: "3000 K" is a colour of light.
                if suffix != "k" || joined.output.1.wholeMatch(of: /\d{1,3}(?:\.\d+)?/) != nil {
                    number.magnitude = Self.magnitude(of: suffix, afterDigits: true)
                }
                number.unit = Self.unit(named: suffix)
            } else if let next = rest.prefixMatch(of: /[ \u{a0}\u{202f}]*(\p{L}+)\.?/),
                next.output.1 != "k", let magnitude = Self.magnitude(of: String(next.output.1), afterDigits: true)
            {
                number.magnitude = magnitude
                rest = rest[next.range.upperBound...]
            }
            var before = normalized[..<range.lowerBound]
            while let last = before.last, last.isWhitespace { before.removeLast() }
            if let next = rest.prefixMatch(of: /[ \u{a0}\u{202f}\-]*(\p{L}+|[£$€%])/),
                let unit = Self.unit(named: String(next.output.1))
            {
                number.unit = unit
            } else if let symbol = before.last, "£$€".contains(symbol), let unit = Self.unit(named: String(symbol)) {
                number.unit = unit
            }
            number.previousWord = before.matches(of: /\p{L}+/).last.map { String($0.output) }
            let following = normalized[range.upperBound...].prefixMatch(of: /[ \u{a0}\u{202f}]*(\p{L}+|\d+)/)
            number.closesTime = following.map { ["a", "do"].contains($0.output.1) } ?? true
            return number
        }
    }

    /// A written number in hundredths: an integer, a decimal of one or two places, thousands grouped by a point, or
    /// an ordinal in digits. `nil` for a time, a range and anything too large to compute with.
    static func hundredths(_ written: String) -> Int? {
        var digits = Substring(written)
        if let ordinal = written.wholeMatch(of: /(\d+)(?:st|nd|rd|th)/) { digits = ordinal.output.1 }
        if digits.wholeMatch(of: /\d{1,3}(?:[.,]\d{3})+/) != nil {
            return bounded(Int(digits.filter(\.isNumber)), times: 100)
        }
        guard let match = digits.wholeMatch(of: /(\d+)(?:[.,](\d{1,2}))?/),
            let whole = bounded(Int(match.output.1), times: 100)
        else { return nil }
        guard let fraction = match.output.2 else { return whole }
        return whole + (Int(fraction) ?? 0) * (fraction.count == 1 ? 10 : 1)
    }

    /// `value * factor`, or `nil` when it is too large to be a number of a meeting: nothing here may trap (R7).
    static func bounded(_ value: Int?, times factor: Int) -> Int? {
        guard let value else { return nil }
        let (product, overflow) = value.multipliedReportingOverflow(by: factor)
        return overflow || product > 1_000_000_000_000_000 ? nil : product
    }

    private func isLabel(_ number: Range<String.Index>, in line: String) -> Bool {
        var before = line[..<number.lowerBound]
        if before.last?.isLetter == true { return true }
        while let last = before.last, last.isWhitespace { before.removeLast() }
        guard let word = before.matches(of: /\p{L}+/).last, word.range.upperBound == before.endIndex else {
            return false
        }
        return labels.contains("\(word.output) \(line[number])")
    }

    private static func isSpace(_ gap: Substring) -> Bool {
        gap == " " || gap == "\u{a0}" || gap == "\u{202f}"
    }

    // MARK: Words

    private static func magnitude(of word: String, afterDigits: Bool) -> Int? {
        switch word {
        case "thousand", "thousands", "grand", "tysiac", "tysiace", "tysiecy", "tysiaca", "tysiacem", "tysiacach",
            "tysiacami":
            1000
        case "tys", "k": afterDigits ? 1000 : nil
        case "million", "millions", "milion", "miliony", "milionow", "miliona", "milionem", "milionie", "mln":
            1_000_000
        case "billion", "billions", "miliard", "miliardy", "miliardow", "miliarda", "mld", "bn": 1_000_000_000
        default: nil
        }
    }

    private static let unitWords: [String: Unit] = {
        var result: [String: Unit] = [:]
        func add(_ unit: Unit, _ forms: String) {
            for form in forms.split(separator: " ") { result[String(form)] = unit }
        }
        add(.zloty, "zl zloty zlote zlotych zlotym zlotymi pln")
        add(.pound, "£ pound pounds funt funty funtow funta gbp")
        add(.dollar, "$ dollar dollars dolar dolary dolarow dolara usd")
        add(.euro, "€ euro euros eur")
        add(.percent, "% percent procent procenta procenty procentow procentach proc")
        add(.millimetre, "mm millimetre millimetres millimeter millimeters milimetr milimetry milimetrow")
        add(.centimetre, "cm centimetre centimetres centimeter centimeters")
        add(.centimetre, "centymetr centymetry centymetrow centymetrach")
        add(.metre, "m metre metres meter meters metr metry metrow metra metrach metrami metrze")
        add(.kilometre, "km kilometre kilometres kilometer kilometers kilometr kilometry kilometrow")
        add(.gram, "g gram grams gramy gramow")
        add(.kilogram, "kg kilo kilos kilogram kilograms kilogramy kilogramow")
        add(.millilitre, "ml millilitre millilitres mililitr mililitry mililitrow")
        add(.litre, "l litre litres liter liters litr litry litrow")
        add(.minute, "min minute minutes minut minuty minuta minutach")
        add(.hour, "h hour hours godzin godziny godzina godzinach")
        add(.day, "day days dzien dni dnia dniach dniami")
        add(.week, "week weeks tydzien tygodnie tygodni tygodnia tygodniach")
        add(.month, "month months miesiac miesiace miesiecy miesiaca miesiacach")
        return result
    }()

    private static func unit(named word: String) -> Unit? { unitWords[word] }

    /// A thousand or a million as people say it behind a number. It backs the magnitude a line writes for that
    /// number, and the number itself is still read as said: "cztery koła" may be four wheels.
    private static func colloquialMagnitude(of word: String) -> Int? {
        switch word {
        case "k", "tys", "kafel", "kafla", "kafle", "kafli", "kola", "tysiak", "tysiaka", "tysiaki", "tysiakow": 1000
        case "mil", "banka", "banke", "banki", "baniek": 1_000_000
        default: nil
        }
    }

    // MARK: The transcript

    private enum Token: Equatable {
        case word(String)
        case digits(Int)
        /// Punctuation: nothing is joined over it.
        case stop
    }

    private static func tokens(_ text: String) -> [Token] {
        var flat = TextNormalizer.normalize(text)
        flat = flat.replacing(/\b\d{1,3}(?:[ \u{a0}\u{202f}]\d{3})+\b/) { String($0.output.filter(\.isNumber)) }
        flat = flat.replacing(/(\d)\s*[\-–—]\s*(\d)/) { "\($0.output.1) to \($0.output.2)" }
        return flat.matches(of: /\d+(?:[.,]\d+)*(?:st|nd|rd|th)?|\p{L}+|[£$€%]|[.,;:!?…]/).map { match in
            let piece = String(match.output)
            if piece.first?.isNumber == true { return hundredths(piece).map(Token.digits) ?? .stop }
            if ".,;:!?…".contains(piece) { return .stop }
            return .word(piece)
        }
    }

    private struct Phrase {
        var value: Int
        var start: Int
        var end: Int
        var isWords = false
        /// Said with "hundred" or a word for some hundreds.
        var isHundreds = false
        var magnitude: Int?
        var heads: [Head] = []

        /// Its value as a whole number, `nil` for a fraction.
        var whole: Int? { value % 100 == 0 ? value / 100 : nil }
    }

    /// The phrases of one utterance.
    private struct Reader {
        let tokens: [Token]
        let english: Bool

        func word(_ index: Int) -> String? {
            guard tokens.indices.contains(index), case .word(let word) = tokens[index] else { return nil }
            return word
        }

        /// Whether nothing counted follows at `index`: the utterance or the clause ends there, or one of `words` does.
        func closes(_ index: Int, or words: Set<String>) -> Bool {
            !tokens.indices.contains(index) || tokens[index] == .stop || word(index).map(words.contains) == true
        }

        /// The value of one number word that is no magnitude, `nil` for any other word.
        private func value(_ index: Int) -> Int? {
            guard let word = word(index), NotesSaidFigures.magnitude(of: word, afterDigits: true) == nil,
                word != "poltora", word != "poltorej", english || (word != "ten" && word != "one")
            else { return nil }
            return NotesNumberForms.spokenValues([word]).first
        }

        /// 1 to 99: "five", "piętnaście", "sixty two", "dwudziestego piątego".
        private func small(_ index: Int) -> (value: Int, end: Int)? {
            guard let first = value(index), (1...99).contains(first) else { return nil }
            if first >= 20, first % 10 == 0, let unit = value(index + 1), (1...9).contains(unit) {
                return (first + unit, index + 2)
            }
            return (first, index + 1)
        }

        /// 1 to 99 in digits, which recognition mixes into words: "three hundred and 10".
        private func smallDigits(_ index: Int) -> (value: Int, end: Int)? {
            guard tokens.indices.contains(index), case .digits(let value) = tokens[index], value % 100 == 0,
                (100..<10_000).contains(value)
            else { return nil }
            return (value / 100, index + 1)
        }

        /// Up to 9999: "nine hundred and ten", "a hundred and forty", "fifteen hundred", "trzysta dwa".
        private func hundreds(_ start: Int, joinsAnd: Bool) -> (value: Int, end: Int, isHundreds: Bool)? {
            var index = start
            if word(index) == "a", word(index + 1) == "hundred" { index += 1 }
            var total: Int
            var end: Int
            if word(index) == "hundred" {
                (total, end) = (100, index + 1)
            } else if let named = value(index), (100...900).contains(named) {
                (total, end) = (named, index + 1)
            } else if let first = small(index) {
                // "twenty hundred gram bars" are twenty bars: a round ten is not said before "hundred".
                guard word(first.end) == "hundred", first.value % 10 != 0,
                    !["gram", "page", "litre", "liter", "millilitre", "metre", "meter", "watt"].contains(
                        word(first.end + 1))
                else {
                    return (first.value, first.end, false)
                }
                (total, end) = (first.value * 100, first.end + 1)
            } else {
                return nil
            }
            // In "two hundred and three hundred" the three belongs to the hundred behind it.
            if joinsAnd, word(end) == "and", let rest = small(end + 1) ?? smallDigits(end + 1),
                word(rest.end) != "hundred"
            {
                (total, end) = (total + rest.value, rest.end)
            } else if let rest = small(end), word(rest.end) != "hundred" {
                (total, end) = (total + rest.value, rest.end)
            }
            return (total, end, true)
        }

        /// The number in front of a magnitude, with a half or a spoken decimal point.
        private func group(_ index: Int, joinsAnd: Bool) -> Phrase? {
            guard tokens.indices.contains(index) else { return nil }
            var phrase: Phrase
            if word(index) == "zero", ["point", "przecinek", "kropka"].contains(word(index + 1)) {
                phrase = Phrase(value: 0, start: index, end: index + 1, isWords: true)
            } else if case .digits(let value) = tokens[index] {
                phrase = Phrase(value: value, start: index, end: index + 1)
            } else if word(index) == "poltora" || word(index) == "poltorej" {
                phrase = Phrase(value: 150, start: index, end: index + 1, isWords: true)
            } else if word(index) == "pol",
                word(index + 1).flatMap({ NotesSaidFigures.magnitude(of: $0, afterDigits: false) }) != nil
            {
                phrase = Phrase(value: 50, start: index, end: index + 1, isWords: true)
            } else if let found = hundreds(index, joinsAnd: joinsAnd) {
                phrase = Phrase(
                    value: found.value * 100, start: index, end: found.end, isWords: true,
                    isHundreds: found.isHundreds)
            } else {
                return nil
            }
            let end = phrase.end
            if word(end) == "and", word(end + 1) == "a", word(end + 2) == "half" {
                (phrase.value, phrase.end) = (phrase.value + 50, end + 3)
            } else if word(end) == "i", word(end + 1) == "pol" {
                (phrase.value, phrase.end) = (phrase.value + 50, end + 2)
            } else if ["point", "przecinek", "kropka"].contains(word(end)), let places = small(end + 1),
                phrase.value % 100 == 0
            {
                var fraction = places.value < 10 ? places.value * 10 : places.value
                var last = places.end
                if places.value < 10, let second = value(last), (0...9).contains(second) {
                    (fraction, last) = (fraction + second, last + 1)
                }
                (phrase.value, phrase.end) = (phrase.value + fraction, last)
            }
            return phrase
        }

        private func magnitude(_ index: Int) -> Int? {
            guard let word = word(index) else { return nil }
            var digits: Int?
            if index > 0, case .digits(let value) = tokens[index - 1] { digits = value }
            // "3000 K" is a colour of light, not three million.
            if word == "k", let digits, digits >= 100_000 { return nil }
            return NotesSaidFigures.magnitude(of: word, afterDigits: digits != nil)
        }

        /// The number that starts at `index`, its magnitudes included ("dwa i pół tysiąca", "thirty seven thousand
        /// two hundred"). "and" joins nothing after "between", where it parts the two ends of a range.
        func phrase(_ index: Int) -> Phrase? {
            let joinsAnd = !(max(0, index - 3)..<index).contains { word($0) == "between" }
            var current: Phrase
            if let found = group(index, joinsAnd: joinsAnd) {
                current = found
            } else if magnitude(index) != nil {
                // "a thousand", "tysiąc": one of them.
                current = Phrase(value: 100, start: index, end: index, isWords: true)
            } else {
                return nil
            }
            var result = current
            var total = 0
            while let factor = magnitude(current.end) {
                guard let scaled = NotesSaidFigures.bounded(current.value, times: factor) else { return nil }
                total += scaled
                result.heads.append(Head(number: current.value, magnitude: factor))
                result.magnitude = result.magnitude ?? factor
                result.value = total
                result.end = current.end + 1
                var next = result.end
                if joinsAnd, word(next) == "and" { next += 1 }
                guard let rest = group(next, joinsAnd: joinsAnd) else { break }
                if let smaller = magnitude(rest.end) {
                    guard smaller < factor else { break }
                    current = rest
                    continue
                }
                result.value = total + rest.value
                result.end = rest.end
                break
            }
            return result
        }
    }

    private mutating func say(_ value: Int, _ unit: Unit?) {
        figures[value, default: []].insert(unit)
        if let unit { named.insert(unit) }
    }

    private mutating func read(_ tokens: [Token], english: Bool) {
        let reader = Reader(tokens: tokens, english: english)
        var phrases: [Phrase] = []
        var index = 0
        while index < tokens.count {
            if let word = reader.word(index) {
                if let unit = Self.unit(named: word) { named.insert(unit) }
                // "a druga sprawa" is no time: "a" leads to one only in "między X a Y".
                if let hour = NotesNumberForms.spokenHours([word]).first,
                    let previous = reader.word(index - 1), Self.timeWords.contains(previous),
                    previous != "a" || reader.word(index - 3) == "miedzy"
                {
                    clockHours.insert(hour * 100)
                }
            }
            if let phrase = reader.phrase(index), phrase.end > index {
                // The words inside a phrase are still read for units and hours.
                for inner in (index + 1)..<phrase.end {
                    if let unit = reader.word(inner).flatMap(Self.unit(named:)) { named.insert(unit) }
                }
                phrases.append(phrase)
                index = phrase.end
            } else {
                index += 1
            }
        }
        var previous: Phrase?
        for phrase in phrases {
            let unit =
                reader.word(phrase.end).flatMap(Self.unit(named:))
                ?? reader.word(phrase.start - 1).flatMap { "£$€".contains($0) ? Self.unit(named: $0) : nil }
            say(phrase.value, unit)
            heads.formUnion(phrase.heads)
            if let factor = reader.word(phrase.end).flatMap(Self.colloquialMagnitude(of:)) {
                heads.insert(Head(number: phrase.value, magnitude: factor))
            }
            if let previous { join(previous, phrase, unit: unit, reader) }
            // "a metre forty": one metre and so many centimetres. Not the Polish "co metr dwadzieścia śrub".
            if reader.word(phrase.start - 2) == "a", ["metre", "meter"].contains(reader.word(phrase.start - 1)),
                previous.map({ $0.end < phrase.start - 1 }) ?? true, let parts = phrase.whole, parts < 100
            {
                say(100 + parts, .metre)
                say((100 + parts) * 100, .centimetre)
            }
            previous = phrase
        }
    }

    /// The words that may follow the second part of an amount or a length without making it a count.
    private static let afterSubunit: Set<String> = [
        "more", "less", "per", "each", "a", "pence", "p", "cents", "groszy", "wiecej", "mniej", "za",
    ]
    private static let englishTeens: Set<String> = [
        "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen",
    ]

    /// What two phrases say together.
    private mutating func join(_ first: Phrase, _ second: Phrase, unit: Unit?, _ reader: Reader) {
        guard second.magnitude == nil, let left = first.whole, let right = second.whole else { return }
        // Money and length in two parts: "five pounds eighty", "1 metre 60". "five pounds eighty people" is not one.
        if second.start == first.end + 1, let link = reader.word(first.end).flatMap(Self.unit(named:)),
            (1..<100).contains(right), unit == .centimetre || reader.closes(second.end, or: Self.afterSubunit)
        {
            if link.isCurrency { say(first.value + right, link) }
            if link == .metre {
                say(first.value + right, .metre)
                say(first.value * 100 + second.value, .centimetre)
            }
        }
        // Two numbers said short, with nothing between them.
        guard second.start == first.end, first.isWords, second.isWords, first.magnitude == nil, !first.isHundreds,
            (1..<100).contains(left)
        else { return }
        if second.isHundreds {
            // "cztery dwieście": 4200. Only with one Polish word for the hundreds ("two three hundred" is a range),
            // and not in front of a thing counted ("sześć pięćset gramowych opakowań").
            if left < 10, second.end == second.start + 1,
                unit?.isCurrency == true || reader.closes(second.end, or: ["mniej"])
            {
                say((left * 1000 + right) * 100, unit)
            }
        } else if (10..<100).contains(right) {
            // "two ten", "sześć siedemdziesiąt pięć"; "nineteen ninety six" is a year too.
            say(left * 100 + right, unit)
            if left == 19 { say((left * 100 + right) * 100, unit) }
        } else if Self.englishTeens.contains(reader.word(first.start) ?? ""), (1...9).contains(right),
            unit?.isCurrency == true || reader.closes(second.end, or: ["before"])
        {
            // "seventeen nine": seventeen thousand nine hundred. English only.
            say((left * 1000 + right * 100) * 100, unit)
        }
    }
}
