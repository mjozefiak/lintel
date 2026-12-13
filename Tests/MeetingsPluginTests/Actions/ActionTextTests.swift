import Testing

@testable import MeetingsPlugin

/// The text tables of `scripts/actions-eval/test_actions_eval.py` (`TextTests`), ported one test per Python case.
/// Names in the comments keep each Swift test traceable to the Python one.
@Suite struct ActionTextTests {
    /// Python `TextTests.test_fold`.
    @Test func fold() {
        #expect(ActionText.fold("Łukasz, PŁATNOŚCI!") == "lukasz platnosci")
        #expect(ActionText.fold("o 10:30, wersja 17.4.") == "o 10:30 wersja 17.4")
    }

    /// Python `TextTests.test_names_in_other_cases`.
    @Test func namesInOtherCases() {
        let heard = ActionText.Vocabulary(
            ActionText.tokens("przypiszę Oli i Tomkowi, wyślij Halinie, pana Kowala"))
        for name in ["Ola", "Tomek", "Halina", "Kowal"] {
            #expect(ActionText.nameSupported(name, in: heard), "\(name)")
        }
        #expect(!ActionText.nameSupported("Zbigniew", in: heard))
        #expect(ActionText.namesMatch("Natalii", "Natalia"))
        #expect(!ActionText.namesMatch("Robert", "Zosia"))
    }

    /// Python `TextTests.test_spoken_numbers`.
    @Test func spokenNumbers() {
        #expect(ActionText.spokenNumbers("rabat dwanaście procent").contains(12))
        #expect(ActionText.spokenNumbers("na czterdzieści pięć stanowisk").contains(45))
        #expect(ActionText.spokenNumbers("osiemnaście tysięcy czterysta złotych").contains(18_400))
        #expect(ActionText.spokenNumbers("seven thousand two hundred fifty dollars").contains(7_250))
        #expect(ActionText.spokenNumbers("zero point four percent").contains(0.4))
        #expect(ActionText.spokenNumbers("iOS w wersji 17.4").contains(17.4))
        #expect(ActionText.spokenNumbers("numer 88231").contains(88_231))
        #expect(ActionText.digitNumbers("koszt 18 400 zł, iOS 17.4") == [18_400, 17.4])
        #expect(ActionText.digitNumbers("od 9:00 do 10:30") == [9, 10, 30])
        #expect(ActionText.spokenNumbers("na piątek o jedenastej").contains(11))
        #expect(ActionText.spokenNumbers("od dziewiątej do dwunastej").contains(9))
    }

    /// Reference values computed with Python's `textnorm.fold` (compatibility forms, case folding, marks, digits).
    static let pythonFolds: [(String, String)] = [
        ("Straße ﬁ Ａ", "strasse fi a"), ("STRASSE ẞ", "strasse ss"), ("Ł\u{0301}ukasz", "lukasz"),
        ("z\u{0307}o\u{0301}ł\u{0323}ć", "zolc"), ("ΟΔΟΣ ὁδός", "οδοσ οδοσ"), ("İstanbul ısı", "istanbul ısı"),
        ("①② Ⅷ ½", "12 viii 1 2"), ("ＡＢＣ．ｐｌ", "abc pl"), ("１０：３０ １７．４", "10:30 17.4"), ("3…5 a_b", "3 5 a_b"),
        ("e\u{0301}te\u{0301} café", "ete cafe"), ("ola@firma.pl", "ola@firma pl"), ("\u{FB03}x ǅ", "ffix dz"),
        ("한글 ไทย", "\u{1112}\u{1161}\u{11AB}\u{1100}\u{1173}\u{11AF} ไทย"), ("1.\n2:", "1 2"),
    ]

    @Test(arguments: pythonFolds)
    func foldIsPythons(_ text: String, _ expected: String) {
        #expect(Array(ActionText.fold(text).unicodeScalars) == Array(expected.unicodeScalars))
    }

    /// The deliberate differences from Python: digits of every script, and `Đ`/`Ø` like `đ`/`ø`.
    @Test func foldGoesBeyondPythonForDigitsAndStrokes() {
        #expect(ActionText.fold("٣٠٠ ३००") == "300 300")
        #expect(ActionText.fold("Øre Đorđe") == "ore dorde")
    }

    @Test func aFoldedWordKnowsItsPlaceInTheText() {
        let text = "„Z\u{0307}ółw” — o 10:30."
        let folded = ActionText.folded(text)
        #expect(folded.tokens == ["zolw", "o", "10:30"])
        #expect(folded.ranges.map { String(text[$0]) } == ["Z\u{0307}ółw", "o", "10:30"])
    }

    /// A name's other cases, and not another name that begins the same way.
    @Test func formsOfAName() {
        for (heard, name) in [
            ("oli", "ola"), ("tomkowi", "tomek"), ("kowalskiej", "kowalska"), ("kowalskiemu", "kowalski"),
            ("marcie", "marta"), ("agnieszce", "agnieszka"), ("oldze", "olga"), ("magdzie", "magda"),
            ("nowaka", "nowak"),
            ("michalowi", "michal"), ("barbarze", "barbara"),
        ] {
            #expect(ActionText.isForm(heard, of: name), "\(heard) \(name)")
        }
        for (heard, name) in [
            ("kowalski", "kowalska"), ("kowalskiego", "kowalska"), ("kowalska", "kowalski"), ("adam", "ada"),
            ("marek", "marta"), ("markowi", "marta"), ("olek", "ola"), ("ala", "ola"),
        ] {
            #expect(!ActionText.isForm(heard, of: name), "\(heard) \(name)")
        }
    }

    /// The speech recognition can repeat a word without end; the sum is left out, the app does not stop.
    @Test func aRepeatedNumberWordDoesNotOverflow() {
        for word in ["hundred", "thousand", "million", "dziewięćset", "tysięcy", "one", "point"] {
            let text = "one " + String(repeating: word + " ", count: 2_000)
            #expect(ActionText.spokenNumbers(text).allSatisfy { $0 <= 9_007_199_254_740_992 })
            #expect(ActionText.saidNumbers(text, isEnglish: true).allSatisfy { $0 <= 9_007_199_254_740_992 })
        }
        #expect(
            ActionText.spokenNumbers("one hundred hundred hundred hundred hundred hundred hundred hundred").count == 1)
        #expect(ActionText.spokenNumbers("one point " + String(repeating: "two ", count: 500)).contains(1))
        let digits = String(repeating: "9", count: 400)
        #expect(ActionText.spokenNumbers(digits).isEmpty)
        #expect(
            ActionText.saidNumbers("\(digits) tysięcy 9223372036854775807 thousand inf thousand", isEnglish: false)
                .allSatisfy { $0 <= 9_007_199_254_740_992 })
        #expect(ActionText.digitNumbers(digits) == [.infinity])
    }

    @Test func digitsOfEveryScriptAreNumbers() {
        #expect(ActionText.digitNumbers("３００ klientów") == [300])
        #expect(ActionText.digitNumbers("٣٠٠") == [300])
        #expect(ActionText.digitNumbers("³⁰⁰ i 40 m²") == [300, 40])
        #expect(ActionText.digitNumbers("18\u{202F}400") == [18_400])
        #expect(ActionText.spokenNumbers("３００").contains(300))
        #expect(ActionText.digitNumbers("5\u{0301}0") == [5, 0])
    }

    @Test func numbersInWordsAreClaimsToo() {
        #expect(ActionText.claimedNumbers("three hundred customers", isEnglish: true).contains(300))
        #expect(ActionText.claimedNumbers("trzystu klientów", isEnglish: false).contains(300))
        #expect(ActionText.claimedNumbers("28 tysięcy", isEnglish: false).contains(28_000))
        #expect(ActionText.claimedNumbers("ten ticket", isEnglish: false) == [])
        #expect(ActionText.claimedNumbers("one more ticket", isEnglish: true) == [])
        #expect(!ActionText.saidNumbers("ten ticket one zrobią", isEnglish: false).contains(10))
        #expect(ActionText.saidNumbers("dwadzieścia osiem tysięcy", isEnglish: false).isSuperset(of: [28, 28_000]))
    }

    /// Number words make one number only the way a number is said; an enumeration is several numbers.
    static let saidValues: [(String, Set<Double>)] = [
        ("two and three", [2, 3]), ("two, three", [2, 3]), ("two three", [2, 3]), ("dwa trzy", [2, 3]),
        ("dwa i trzy", [2, 3]), ("twenty and five", [20, 5]), ("twenty, five", [20, 5]), ("twenty. Five", [20, 5]),
        ("dwadzieścia, pięć", [20, 5]), ("twenty\nfive", [20, 5]), ("twenty - five", [20, 5]),
        ("one hundred and two hundred", [100, 200]), ("two hundred three hundred", [200, 300]),
        ("sto dwieście", [100, 200]), ("ten twenty", [10, 20]), ("twelve five", [12, 5]),
        ("two thousand three thousand", [2, 3, 2_000, 3_000]), ("dwa tysiące trzy tysiące", [2, 3, 2_000, 3_000]),
        ("the second hundred", [2, 100]),
        // And what is one number.
        ("twenty-five", [25]), ("one hundred and five", [105]), ("two hundred and fifty thousand", [250, 250_000]),
        ("two thousand, five hundred", [2, 2_500]), ("twenty two hundred", [2_200]), ("fifteen hundred", [1_500]),
        ("dwieście trzydzieści pięć", [235]), ("tysiąc sto", [1_100]), ("two point five million", [2, 2.5, 2_500_000]),
        ("trzy miliony dwieście tysięcy", [3, 200, 3_200_000]), ("dwudziestego pierwszego", [21]),
        ("półtora tysiąca", [1.5, 1_500]), ("dwa miliardy", [2, 2_000_000_000]),
    ]

    @Test(arguments: saidValues)
    func numberWordsAreReadAsTheyAreSaid(_ text: String, _ expected: Set<Double>) {
        #expect(ActionText.saidNumbers(text, isEnglish: true) == expected, "\(text)")
    }

    @Test func claimsAreReadTheSameWay() {
        #expect(ActionText.claimedNumbers("one hundred and five customers", isEnglish: true) == [105])
        #expect(ActionText.claimedNumbers("zero point four", isEnglish: true) == [0.4])
        #expect(ActionText.claimedNumbers("two and three", isEnglish: true) == [2, 3])
        #expect(ActionText.claimedNumbers("dwadzieścia osiem tysięcy", isEnglish: false) == [28_000])
        #expect(ActionText.claimedNumbers("28 tysięcy", isEnglish: false) == [28, 28_000])
    }

    @Test func aWholeMatchEndsAtTheVeryEnd() {
        #expect(ActionRegex.fullMatch("\\d{2}", "12") != nil)
        #expect(ActionRegex.fullMatch("\\d{2}", "12\n") == nil)
        #expect(ActionDateResolver.minutes("14:30") == 870)
        #expect(ActionDateResolver.minutes("25:00") == nil)
        #expect(ActionDateResolver.minutes("14:60") == nil)
    }
}
