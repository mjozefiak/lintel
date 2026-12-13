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
        let heard = ActionText.tokens("przypiszę Oli i Tomkowi, wyślij Halinie, pana Kowala")
        for name in ["Ola", "Tomek", "Halina", "Kowal"] {
            #expect(ActionText.nameSupported(name, haystack: heard), "\(name)")
        }
        #expect(!ActionText.nameSupported("Zbigniew", haystack: heard))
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
}
