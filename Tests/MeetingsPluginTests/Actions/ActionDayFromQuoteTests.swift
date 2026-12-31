import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// A day said in the promise's own sentence that the card used to ask about (LIN-124): a counted day said beside its
/// date, and "half 10". Where the count and the date give two days the card asks, also when it was ready before. A
/// wrong day or hour goes unnoticed, so most cases here are the neighbours that keep asking. No name or sentence is
/// real.
@Suite(.ownThread) struct ActionDayFromQuoteTests {
    private typealias Fixture = PipelineFixtures

    /// Wednesday 2027-06-30, Friday 2027-08-27 and Monday 2027-01-11, each at 10:00 in Warsaw.
    private static let wednesday = at(2027, 6, 30)
    private static let friday = at(2027, 8, 27)
    private static let monday = at(2027, 1, 11)

    static func at(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Fixture.warsaw
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 10)) ?? .distantPast
    }

    private func card(
        _ line: String, on startedAt: Date, more: [String: Any], withdrawals: [[String: Any]] = [],
        quote: String? = nil
    ) throws -> DetectedAction {
        let document = Fixture.document([(Fixture.marta, line + ".")], startedAt: startedAt)
        let action = Fixture.action("event", "google", quote ?? line, title: "Przegląd", more)
        let answer = Fixture.answer([action], withdrawals: withdrawals)
        return try #require(try Fixture.pipeline(document).detect([answer]).actions.first)
    }

    /// The card's "when" as `yyyy-MM-dd HH:mm` in Warsaw, only the day when it has no time.
    private func when(_ card: DetectedAction) -> String {
        switch card.value("when") {
        case .timeRange(let range):
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = Fixture.warsaw
            formatter.dateFormat = "yyyy-MM-dd HH:mm"
            return formatter.string(from: range.start)
        case .date(.day(let year, let month, let day)):
            return String(format: "%04d-%02d-%02d", year, month, day)
        default:
            return ""
        }
    }

    /// Ready, or asking only about something that is not the day or the hour.
    private func isDayAndHourFilled(_ card: DetectedAction, _ expected: String) -> Bool {
        when(card) == expected && !card.content.flags.unconfirmedDate && !card.content.flags.suggestedDate
    }

    private func isAskedAboutDayOrHour(_ card: DetectedAction) -> Bool {
        let hasHour = if case .timeRange? = card.value("when") { true } else { false }
        return card.content.readiness == .needsYou && (card.content.flags.unconfirmedDate || !hasHour)
    }

    // MARK: A count of weeks said again as its date

    private static let restated =
        "I'd say two weeks from tomorrow, that's Thursday the 15th at two I'll put it in the calendar"

    private func restatedCard(_ line: String, phrase: String, more: [String: Any] = [:]) throws -> DetectedAction {
        let given: [String: Any] = [
            "date": "2027-07-15", "date_phrase": phrase, "time": "14:00", "time_phrase": "at two",
        ]
        return try card(line, on: Self.wednesday, more: given.merging(more) { $1 })
    }

    @Test(arguments: [
        "Thursday the 15th", "two weeks from tomorrow, that's Thursday the 15th",
    ])
    func aCountSaidAgainAsItsDateIsADay(_ phrase: String) throws {
        let card = try restatedCard(Self.restated, phrase: phrase)
        #expect(isDayAndHourFilled(card, "2027-07-15 14:00"))
        #expect(card.content.readiness == .ready)
    }

    @Test(arguments: [
        "I'll put it in for two weeks from tomorrow, that's Thursday the 15th at two",
        "I'll be on leave two weeks from tomorrow, that's Thursday the 15th at two",
        "I'd say two weeks from tomorrow, that's Thursday the 22nd at two I'll put it in",
        "I'd say two weeks from tomorrow, that's Friday the 15th at two I'll put it in",
        "I'd say two weeks from tomorrow, that's Thursday the 15th of August at two I'll put it in",
        "I'd say two weeks from tomorrow, that's Thursday the 15th, actually Friday at two I'll put it in",
        "I'd say two weeks from tomorrow, that's Thursday the 15th, no, Friday the 16th at two I'll put it in",
        "I'd say two weeks from tomorrow, that's Thursday the 15th or Friday at two I'll put it in",
        "I'd say two weeks from tomorrow, that's not Thursday the 15th at two I'll put it in",
    ])
    func aCountThatIsNotPlainlyItsDateStillAsks(_ line: String) throws {
        for phrase in ["Thursday the 15th", "two weeks from tomorrow"] {
            let card = try restatedCard(line, phrase: phrase)
            #expect(isAskedAboutDayOrHour(card), "\(phrase): \(when(card))")
        }
    }

    // MARK: A date beside "za 2 tygodnie"

    private func countedCard(_ line: String, phrase: String, more: [String: Any] = [:]) throws -> DetectedAction {
        let given: [String: Any] = [
            "date": "2027-09-08", "date_phrase": phrase, "time": "10:30", "time_phrase": "o wpół do 11",
        ]
        return try card(line, on: Self.friday, more: given.merging(more) { $1 })
    }

    @Test(arguments: [
        ("Wstawię przegląd za 2 tygodnie w środę 8 września o wpół do 11", "w środę 8 września"),
        ("Wstawię przegląd za 2 tygodnie w środę 8 września o wpół do 11", "za 2 tygodnie w środę 8 września"),
        ("Wstawię przegląd za dwa tygodnie w środę, ósmego września o wpół do 11", "za dwa tygodnie w środę"),
        ("Za 2 tygodnie w środę 8.09 wstawię przegląd o wpół do 11", "za 2 tygodnie w środę 8.09"),
    ])
    func theDateOfTheCountedWeekWins(_ line: String, _ phrase: String) throws {
        let card = try countedCard(line, phrase: phrase)
        #expect(isDayAndHourFilled(card, "2027-09-08 10:30"), "\(when(card))")
        #expect(card.content.readiness == .ready)
    }

    @Test(arguments: [
        // The 9th is a Thursday.
        "Wstawię przegląd za 2 tygodnie w środę 9 września o wpół do 11",
        // Wednesdays of the week after and of the week before the counted one.
        "Wstawię przegląd za 2 tygodnie w środę 15 września o wpół do 11",
        "Wstawię przegląd za 2 tygodnie w środę 1 września o wpół do 11",
        // No date, and no weekday to check the date by.
        "Wstawię przegląd za 2 tygodnie w środę o wpół do 11",
        "Wstawię przegląd za 2 tygodnie 8 września o wpół do 11",
        // Taken back, denied, or one of two.
        "Wstawię przegląd za 2 tygodnie w środę 8 września, a właściwie w czwartek o wpół do 11",
        "Wstawię przegląd nie za 2 tygodnie w środę 8 września o wpół do 11",
        "Wstawię przegląd za 2 tygodnie w środę 8 września albo w piątek o wpół do 11",
        "Wstawię przegląd za 2 tygodnie w środę 8 września, nie w piątek, o wpół do 11",
    ])
    func aDateTheCountDoesNotBearOutStillAsks(_ line: String) throws {
        for phrase in ["za 2 tygodnie w środę", "za 2 tygodnie"] {
            let card = try countedCard(line, phrase: phrase)
            #expect(isAskedAboutDayOrHour(card), "\(phrase): \(when(card))")
        }
    }

    /// The date stands by another matter, in another sentence.
    @Test func aDateByAnotherMatterIsOnlySuggested() throws {
        let line = "Wstawię przegląd o wpół do 11. Demo mamy za 2 tygodnie w środę 8 września"
        let first = "Wstawię przegląd o wpół do 11"
        let given: [String: Any] = [
            "date": "2027-09-08", "date_phrase": "za 2 tygodnie w środę 8 września", "time": "10:30",
            "time_phrase": "o wpół do 11",
        ]
        let card = try card(line, on: Self.friday, more: given, quote: first)
        #expect(card.content.flags.unconfirmedDate || card.content.flags.suggestedDate)
        #expect(card.content.readiness == .needsYou)
    }

    // MARK: A count and a date that give two days

    private func dated(
        _ line: String, on startedAt: Date, _ day: String, phrase: String, time: String = "14:00",
        timePhrase: String = "at two"
    ) throws -> DetectedAction {
        let given: [String: Any] = ["date": day, "date_phrase": phrase, "time": time, "time_phrase": timePhrase]
        return try card(line, on: startedAt, more: given)
    }

    /// A fortnight from Monday the 11th is the 25th.
    @Test(arguments: [
        "I'll write the access statement a fortnight today, so that's Tuesday the 26th, at two",
        "I'll write the access statement on Tuesday the 26th, a fortnight today, at two",
        "I'll write the access statement on Tuesday the 26th at two. That's a fortnight today",
        "I'll write the access statement in two weeks, on Tuesday the 26th, at two",
    ])
    func aFortnightAndAnotherDateAsk(_ line: String) throws {
        for phrase in ["Tuesday the 26th", "the 26th"] {
            let card = try dated(line, on: Self.monday, "2027-01-26", phrase: phrase)
            #expect(isAskedAboutDayOrHour(card), "\(phrase): \(when(card))")
            #expect(card.content.flags.unconfirmedDate, "\(phrase)")
        }
    }

    /// Two readings one day or a week apart.
    @Test(arguments: [
        (
            "Grafik wyślę za dwa tygodnie w piątek dwudziestego pierwszego maja o wpół do 11", "2027-05-21",
            "dwudziestego pierwszego maja"
        ),
        ("Przegląd robię za 3 tygodnie w piątek czyli piątego czerwca o wpół do 11", "2027-06-05", "piątego czerwca"),
        ("Przegląd robię jutro, czyli siedemnastego maja, o wpół do 11", "2027-05-17", "siedemnastego maja"),
        ("Siedemnastego maja, czyli za tydzień, robię przegląd o wpół do 11", "2027-05-17", "Siedemnastego maja"),
    ])
    func aPolishCountAndAnotherDateAsk(_ line: String, _ day: String, _ phrase: String) throws {
        let card = try dated(
            line, on: Self.at(2027, 5, 15), day, phrase: phrase, time: "10:30", timePhrase: "o wpół do 11")
        #expect(isAskedAboutDayOrHour(card), "\(when(card))")
        #expect(card.content.flags.unconfirmedDate)
    }

    /// "A fortnight today" is not today.
    @Test(arguments: [
        ("a fortnight today", "2027-01-25"), ("a week today", "2027-01-18"), ("two weeks tomorrow", "2027-01-26"),
    ])
    func aCountNobodyComputesIsNotItsBase(_ phrase: String, _ day: String) throws {
        let card = try dated(
            "I'll write the access statement \(phrase) at two", on: Self.monday, day, phrase: phrase)
        #expect(isAskedAboutDayOrHour(card), "\(when(card))")
        #expect(card.content.flags.unconfirmedDate, "\(when(card))")
    }

    // MARK: A count and a date that give one day

    /// Saturday the 30th of January: a week on Thursday is the 11th.
    @Test(arguments: ["a week on Thursday, the 11th", "the 11th"])
    func aWeekOnAWeekdayAndItsDateIsADay(_ phrase: String) throws {
        let line = "I'll book the tech rehearsal a week on Thursday, the 11th, at two"
        let card = try dated(line, on: Self.at(2027, 1, 30), "2027-02-11", phrase: phrase)
        #expect(isDayAndHourFilled(card, "2027-02-11 14:00"), "\(when(card))")
        #expect(card.content.readiness == .ready)
    }

    @Test(arguments: [
        "I'll book the tech rehearsal a week on Thursday, the 12th, at two",
        "I'll book the tech rehearsal a week on Friday, the 11th, at two",
        "I'll book the tech rehearsal a week on Thursday or the 11th at two",
    ])
    func aWeekOnAWeekdayBesideAnotherDateAsks(_ line: String) throws {
        let card = try dated(line, on: Self.at(2027, 1, 30), "2027-02-11", phrase: "the 11th")
        #expect(isAskedAboutDayOrHour(card), "\(when(card))")
    }

    @Test(arguments: [
        (
            at(2027, 5, 15), "Przegląd robię za 3 tygodnie w piątek czyli czwartego czerwca o wpół do 11",
            "za 3 tygodnie w piątek czyli czwartego czerwca", "2027-06-04"
        ),
        (
            at(2027, 5, 15), "Przegląd robię za 3 tygodnie w piątek czyli czwartego czerwca o wpół do 11",
            "czwartego czerwca", "2027-06-04"
        ),
        (
            at(2027, 2, 24), "Zwołam ich za 2 tygodnie w czwartek 11 marca o wpół do 11",
            "za 2 tygodnie w czwartek 11 marca", "2027-03-11"
        ),
    ])
    func aPolishCountBesideItsDateIsADay(_ startedAt: Date, _ line: String, _ phrase: String, _ day: String) throws {
        let card = try dated(line, on: startedAt, day, phrase: phrase, time: "10:30", timePhrase: "o wpół do 11")
        #expect(isDayAndHourFilled(card, day + " 10:30"), "\(when(card))")
        #expect(card.content.readiness == .ready)
    }

    /// The pairs that were ready and stay so: a weekday of next week beside its date.
    @Test(arguments: [
        (
            at(2027, 1, 12), "Wstawię omówienie w przyszłym tygodniu we wtorek 19 o dziesiątej",
            "w przyszłym tygodniu we wtorek 19", "2027-01-19 10:00", "o dziesiątej"
        ),
        (
            at(2027, 5, 31),
            "Czwartek w przyszłym tygodniu? Czyli dziesiątego. Dobra, przestawiam wizję na czwartek o jedenastej",
            "Czwartek w przyszłym tygodniu", "2027-06-10 11:00", "o jedenastej"
        ),
    ])
    func aDayOfNextWeekBesideItsDateStaysADay(
        _ startedAt: Date, _ line: String, _ phrase: String, _ expected: String, _ hour: String
    ) throws {
        let card = try dated(
            line, on: startedAt, String(expected.prefix(10)), phrase: phrase, time: String(expected.suffix(5)),
            timePhrase: hour)
        #expect(isDayAndHourFilled(card, expected), "\(when(card))")
        #expect(card.content.readiness == .ready)
    }

    /// "Do czwartego" is the fourth floor, said before the sentence of the count: no date beside it.
    @Test func aNumberInAnotherSentenceIsNoDateBesideTheCount() throws {
        let line = "Domofony od parteru do czwartego. Wpuszczę elektryka w przyszłym tygodniu w środę o dziesiątej"
        let card = try dated(
            line, on: Self.at(2027, 3, 31), "2027-04-07", phrase: "w przyszłym tygodniu w środę", time: "10:00",
            timePhrase: "o dziesiątej")
        #expect(isDayAndHourFilled(card, "2027-04-07 10:00"), "\(when(card))")
        #expect(card.content.readiness == .ready)
    }

    /// The next sentence belongs to the count when it opens with the date or with a word that joins them.
    @Test(arguments: [
        "Grafik wyślę za dwa tygodnie w piątek o wpół do 11. Czyli dwudziestego pierwszego maja",
        "Grafik wyślę za dwa tygodnie w piątek o wpół do 11. Dwudziestego pierwszego maja",
    ])
    func aDateInTheNextSentenceStillDisagrees(_ line: String) throws {
        let card = try dated(
            line, on: Self.at(2027, 5, 15), "2027-05-28", phrase: "za dwa tygodnie w piątek", time: "10:30",
            timePhrase: "o wpół do 11")
        #expect(isAskedAboutDayOrHour(card), "\(when(card))")
    }

    // MARK: "Half 10"

    private func halfCard(
        _ line: String, phrase: String = "half 10", time: String = "10:30", day: String = "this Friday",
        more: [String: Any] = [:]
    ) throws -> DetectedAction {
        let given: [String: Any] = ["date": "2027-01-15", "date_phrase": day, "time": time, "time_phrase": phrase]
        return try card(line, on: Self.monday, more: given.merging(more) { $1 })
    }

    @Test(arguments: [
        ("I'll put a half hour walk through on the calendar for you this Friday at half 10", "half 10"),
        ("I'll put a half hour walk through on the calendar for you this Friday at half 10", "at half 10"),
        ("I'll put the walk through on the calendar this Friday at half ten", "half ten"),
        ("I'll put the walk through on the calendar this Friday half 10", "half 10"),
        ("I'll put the walk through on the calendar this Friday, half 10", "half 10"),
        ("I'll book the room for half 10 this Friday", "half 10"),
        ("I'll book the room this Friday at half 10 for 30 minutes", "half 10"),
        ("I'll book the room this Friday at half 10, and you bring the notes", "half 10"),
        ("I'll book the room this Friday at half 10 in the morning", "half 10"),
    ])
    func halfAnHourAfterTheHourInEnglish(_ line: String, _ phrase: String) throws {
        let card = try halfCard(line, phrase: phrase)
        #expect(isDayAndHourFilled(card, "2027-01-15 10:30"), "\(when(card))")
        #expect(card.content.readiness == .ready)
    }

    @Test(arguments: [
        // It counts something.
        "I'll book lunch this Friday at half 10 people",
        "I'll book the review this Friday for half 10 percent of the team",
        "I'll book the review this Friday at half 10% off",
        "I'll book the review this Friday at half 10k over budget",
        "I'll book the review this Friday for half 10 minutes",
        "I'll book the review this Friday at half 10 times the cost",
        // Two hours, or one taken back or denied.
        "I'll book the room this Friday at half 10 or 11",
        "I'll book the room this Friday at half 10, 11 at the latest",
        "I'll book the room this Friday at half 10, actually 11",
        "I'll book the room this Friday, not at half 10",
        "I can't do the room this Friday at half 10",
        // Nothing announces an hour.
        "I'll book the room this Friday, the half 10 one",
        // Not English: German "halb 10" and Dutch "half 10" are 9:30.
        "Ich buche den Raum am Freitag um halb 10",
        "Ik boek de kamer vrijdag om half 10",
        "Ik zet de call Friday half 10 in de agenda",
        "Zarezerwuję room na this Friday at half 10",
    ])
    func halfAndANumberThatIsNoHourStillAsks(_ line: String) throws {
        let card = try halfCard(line)
        #expect(isAskedAboutDayOrHour(card), "\(when(card))")
    }

    /// Half past nine is never what "half 10" says.
    @Test func halfTenIsNeverHalfPastNine() throws {
        let card = try halfCard("I'll book the room this Friday at half 10", time: "09:30")
        #expect(isAskedAboutDayOrHour(card), "\(when(card))")
    }

    @Test(arguments: [
        ("I'll move the call this Friday at half 10 to 3 pm", "half 10"),
        ("I'll move the call this Friday from half 10 to 11", "half 10"),
        ("I'll postpone the call at half 10 this Friday", "at half 10"),
    ])
    func theOldHourOfAMovedCallIsNotTaken(_ line: String, _ phrase: String) throws {
        let card = try halfCard(line, phrase: phrase)
        #expect(!when(card).hasSuffix("10:30"), "\(when(card))")
    }

    /// "Next Friday" is two days, whatever the hour says.
    @Test func anOpenDayStaysOpenBesideHalfTen() throws {
        let card = try halfCard("I'll book the room next Friday at half 10", day: "next Friday")
        #expect(card.content.flags.unconfirmedDate)
        #expect(card.content.readiness == .needsYou)
    }

    // MARK: The card's other questions stay

    @Test func everyOtherQuestionStaysOnACardWithItsDayAndHour() throws {
        let half = "I'll book the room this Friday at half 10"
        let counted = "Wstawię przegląd za 2 tygodnie w środę 8 września o wpół do 11"
        // A file is asked about only on a mail or a message, and they have no day or hour to read.
        for more: [String: Any] in [["condition": "the client agrees"], ["participants": ["Bernard"]]] {
            let first = try halfCard(half, more: more)
            #expect(first.content.readiness == .needsYou, "\(more)")
            let second = try countedCard(counted, phrase: "w środę 8 września", more: more)
            #expect(second.content.readiness == .needsYou, "\(more)")
            let third = try restatedCard(Self.restated, phrase: "Thursday the 15th", more: more)
            #expect(third.content.readiness == .needsYou, "\(more)")
        }
        let taken = [Fixture.withdrawal("event", "Przegląd", half)]
        let withdrawn = try card(
            half, on: Self.monday,
            more: ["date_phrase": "this Friday", "time": "10:30", "time_phrase": "half 10"], withdrawals: taken)
        #expect(withdrawn.content.readiness == .needsYou)
    }

    /// "Jeśli do piątku…": a condition asks, with or without the new readings.
    @Test func aConditionSaidInTheSentenceStillAsks() throws {
        let line = "Jeśli klient potwierdzi do piątku, wstawię przegląd za 2 tygodnie w środę 8 września o wpół do 11"
        let card = try countedCard(line, phrase: "w środę 8 września", more: ["condition": "klient potwierdzi"])
        #expect(card.content.readiness == .needsYou)
    }
}
