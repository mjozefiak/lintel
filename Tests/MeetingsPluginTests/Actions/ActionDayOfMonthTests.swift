import Foundation
import Testing

@testable import MeetingsPlugin

/// A day of the month said without the month: it is the next such day on or after the meeting day, and never another
/// day. The first sentences are synthetic ones of the second local-model round (PR #411), where "the twenty-eighth"
/// became the 21st.
@Suite struct ActionDayOfMonthTests {
    /// A Wednesday; the 28th is the Thursday of the week after.
    private let meetingDay = ActionTestFixtures.day(2027, 1, 20)

    private func resolve(_ phrase: String, from day: ActionDay? = nil) -> Set<ActionDay> {
        ActionDateResolver(meetingDay: day ?? meetingDay).resolve(phrase)
    }

    private func day(_ year: Int, _ month: Int, _ day: Int) -> ActionDay {
        ActionTestFixtures.day(year, month, day)
    }

    @Test(arguments: [
        "the 28th", "the twenty-eighth", "twenty eighth", "on the 28th at six", "Thursday the twenty-eighth",
        "Thursday, 28", "on Thursday the 28th", "next Thursday the twenty-eighth", "the 28th of the month",
        "the 28th of this month", "by the 28th", "dwudziestego ósmego", "do dwudziestego ósmego", "28-go", "do 28-ego",
        "do 28", "w czwartek dwudziestego ósmego", "w czwartek 28", "w czwartek, dwudziesty ósmy",
        "dwudziestego ósmego tego miesiąca", "w czwartek dwudziestego ósmego o szóstej",
        "do dwudziestego ósmego włącznie", "the 28th at the latest",
    ])
    func aDayOfTheMonth(_ phrase: String) {
        #expect(resolve(phrase) == [day(2027, 1, 28)], "\(phrase)")
    }

    @Test func theNextSuchDayOnOrAfterTheMeeting() {
        #expect(resolve("the twentieth") == [meetingDay])
        #expect(resolve("do piętnastego") == [day(2027, 2, 15)])
        #expect(resolve("the 3rd") == [day(2027, 2, 3)])
        #expect(resolve("piątego") == [day(2027, 2, 5)])
        #expect(resolve("siedemnastego", from: day(2026, 12, 9)) == [day(2026, 12, 17)])
        #expect(resolve("drugiego", from: day(2026, 12, 9)) == [day(2027, 1, 2)])
        // A month without such a day is passed over.
        #expect(resolve("the 31st", from: day(2026, 11, 2)) == [day(2026, 12, 31)])
        #expect(resolve("the 29th", from: day(2027, 2, 1)) == [day(2027, 3, 29)])
    }

    /// Words that move or deny the day, name another month or year, or a weekday of another date.
    @Test(arguments: [
        "after the 28th", "before the twenty-eighth", "not on the 28th", "nie dwudziestego ósmego",
        "przed dwudziestym, po piętnastego", "co pierwszego", "każdego piętnastego", "every first", "last 28th",
        "the 28th of next month", "the 28th of the following month", "dwudziestego ósmego przyszłego miesiąca",
        "the 5th next month", "the 3rd of this month", "w grudniu piątego", "in December on the 5th",
        "3 December or the 5th", "the 28th next year", "Friday the 28th", "w piątek dwudziestego ósmego",
        "Thursday or the 28th", "w czwartek 17", "Thursday 3", "Thursday the third", "do 28/11", "do 28 11",
        "the 28th of Feb", "w czwartek 28 XI", "Thursday the 28th of Feb",
    ])
    func anUncertainDayStaysOpen(_ phrase: String) {
        #expect(resolve(phrase) == [], "\(phrase)")
    }

    /// Two days are two readings, which the guard leaves to the user.
    @Test func twoDaysAreTwoReadings() {
        #expect(resolve("the 28th or the 29th") == [day(2027, 1, 28), day(2027, 1, 29)])
        #expect(resolve("od dwudziestego ósmego do trzydziestego") == [day(2027, 1, 28), day(2027, 1, 30)])
        #expect(resolve("tomorrow or the 28th") == [day(2027, 1, 21), day(2027, 1, 28)])
    }

    /// An hour, a count, an ordinal of something else and a year are no days of a month.
    @Test func otherNumbersAreNoDays() {
        // Thursday of this week, which is also tomorrow.
        let thursday = day(2027, 1, 21)
        let friday = day(2027, 1, 22)
        for phrase in [
            "Thursday at 3", "w czwartek o 28", "w czwartek 10 rano", "first thing tomorrow",
            "the first thing tomorrow", "give me a second, tomorrow",
        ] {
            #expect(resolve(phrase) == [thursday], "\(phrase)")
        }
        #expect(resolve("w piątek do 15") == [friday])
        #expect(resolve("Friday 3 pm") == [friday])
        #expect(resolve("drugi etap") == [])
        for phrase in [
            "do drugiego etapu", "the 2nd floor", "the second half", "the first week", "do 30 osób",
            "do piątego etapu", "the 25th anniversary", "na 40 sztuk",
        ] {
            #expect(resolve(phrase) == [], "\(phrase)")
        }
        #expect(resolve("do 15") == [])
        #expect(resolve("trzeciego grudnia dwa tysiące dwudziestego siódmego") == [day(2027, 12, 3)])
    }

    /// A month beside the day keeps its own rules, with "the" between them too.
    @Test func aDayWithItsMonth() {
        #expect(resolve("December the 3rd", from: day(2026, 11, 18)) == [day(2026, 12, 3)])
        #expect(resolve("the 3rd of December", from: day(2026, 11, 18)) == [day(2026, 12, 3)])
    }

    // MARK: Through the guard

    private func date(_ line: String, quote: String, phrase: String, model: ActionDay?, on day: ActionDay)
        -> ActionDay?
    { proposal(line, quote: quote, phrase: phrase, model: model, on: day)?.date }

    private func proposal(_ line: String, quote: String, phrase: String, model: ActionDay?, on day: ActionDay)
        -> ActionGuard.Proposal?
    {
        let meeting = ActionGuard.Meeting(
            date: day,
            speakers: [ActionTestFixtures.speaker("freya", "Freya", isSelf: true, channel: .mic)],
            utterances: [ActionTestFixtures.utterance(1, "Freya", line)])
        return ActionGuard(meeting: meeting).check([
            ActionGuard.Proposal(
                kind: .event, quote: quote, speaker: "Freya", title: "Trip", date: model, datePhrase: phrase)
        ]).kept.first?.proposal
    }

    @Test func theCardNeverShowsTheWeekdayOfAnotherWeek() {
        let english = "The tide is right on Thursday the twenty-eighth. I'll book the trip in the group calendar."
        for phrase in ["Thursday the twenty-eighth", "the twenty-eighth", "Thursday"] {
            let found = proposal(
                english, quote: "I'll book the trip", phrase: phrase, model: day(2027, 1, 21), on: meetingDay)
            // The words read the 28th and the model gave the 21st: the card asks and has neither.
            #expect(found?.date == nil && found?.unconfirmedDate == nil, "\(phrase)")
            #expect(found?.disputedDays == [day(2027, 1, 28), day(2027, 1, 21)], "\(phrase)")
        }
        let polish = "W takim razie rada będzie w czwartek siedemnastego, o wpół do czwartej."
        for phrase in ["w czwartek siedemnastego", "w czwartek", "siedemnastego"] {
            let found = date(
                polish, quote: "rada będzie w czwartek", phrase: phrase, model: nil, on: day(2026, 12, 9))
            #expect(found == day(2026, 12, 17), "\(phrase)")
        }
    }

    /// The model's phrase is only the weekday, and the day follows after a word that names it again.
    @Test(arguments: [
        "I'll book the trip for Thursday, which is the 28th.", "I'll book the trip for Thursday, that's the 28th.",
        "I'll book the trip for Thursday, that is the twenty-eighth.",
    ])
    func aDayNamedAgainIsReadWithItsWeekday(_ line: String) {
        let found = date(line, quote: "I'll book the trip", phrase: "Thursday", model: nil, on: meetingDay)
        #expect(found == day(2027, 1, 28))
    }

    @Test(arguments: ["czyli dwudziestego ósmego", "to jest dwudziestego ósmego", "to znaczy 28-go"])
    func aPolishDayNamedAgainIsReadWithItsWeekday(_ rest: String) {
        let found = date(
            "Umówię wyjazd na czwartek, \(rest).", quote: "Umówię wyjazd", phrase: "na czwartek", model: nil,
            on: meetingDay)
        #expect(found == day(2027, 1, 28))
    }

    /// Words between the weekday and the day that the phrase is not read through: the date is not the weekday's then.
    @Test(arguments: [
        ("I'll do it Thursday, I mean the 28th.", "Thursday"),
        ("Zrobię to w czwartek, a konkretnie dwudziestego ósmego.", "w czwartek"),
        ("Zrobię to jutro, a najlepiej jednak 28-go.", "jutro"),
        ("I'll do it Thursday, I mean the 28th, okay?", "Thursday"),
    ])
    func aDayElsewhereInTheSentenceLeavesTheDateEmpty(_ line: String, _ phrase: String) {
        let found = date(line, quote: line, phrase: phrase, model: day(2027, 1, 21), on: meetingDay)
        #expect(found == nil)
    }

    /// A month the resolver does not read stays with the day, though the context of the phrase would end before it.
    @Test(arguments: [
        ("I'll send it on the 28th of Jan.", "the 28th"), ("I'll send it on the 28th Feb.", "on the 28th"),
        ("Wyślę to do 28 XI.", "do 28"), ("Wyślę to w czwartek 28 sty.", "w czwartek"),
    ])
    func aMonthCutShortLeavesTheDateEmpty(_ line: String, _ phrase: String) {
        let found = date(line, quote: line, phrase: phrase, model: day(2027, 1, 28), on: meetingDay)
        #expect(found == nil)
    }

    /// The word after the day is read with it, and most words change nothing.
    @Test(arguments: [
        ("I'll send it on the 28th for the board.", "the 28th"),
        ("I'll send it on the 28th so you have it.", "on the 28th"),
        ("I'll send it on the 28th, Marek.", "the 28th"),
        ("Do dwudziestego ósmego wyślę raport.", "Do dwudziestego ósmego"),
        ("Wyślę to dwudziestego ósmego klientowi.", "dwudziestego ósmego"),
    ])
    func aDayInTheMiddleOfASentence(_ line: String, _ phrase: String) {
        let found = date(line, quote: line, phrase: phrase, model: day(2027, 1, 28), on: meetingDay)
        #expect(found == day(2027, 1, 28))
    }

    /// "May" as a verb and "Maja" as a name are no month, and the day they stand beside is not certain then.
    @Test(arguments: [
        ("The 28th may work for me.", "The 28th"), ("On the 28th may I call you?", "the 28th"),
        ("Wyślę to do piętnastego, Maja.", "do piętnastego"), ("Maja, piętnastego wyślij raport.", "piętnastego"),
    ])
    func aVerbOrANameIsNoMonth(_ line: String, _ phrase: String) {
        let found = date(line, quote: line, phrase: phrase, model: day(2027, 5, 28), on: meetingDay)
        #expect(found == nil)
    }

    @Test(arguments: [
        ("I'll send it on the 28th of May.", "the 28th of May"), ("I'll send it on May 28th.", "May 28th"),
        ("I'll send it on 28 May, 3 pm works.", "on 28 May"), ("Wyślę to do 28 maja, tego nie zmieniam.", "do 28 maja"),
    ])
    func theMonthMayStaysAMonth(_ line: String, _ phrase: String) {
        let found = date(line, quote: line, phrase: phrase, model: day(2027, 5, 28), on: meetingDay)
        #expect(found == day(2027, 5, 28))
    }

    /// An ordinal of something else, the same day, and a day of another sentence change nothing.
    @Test(arguments: [
        "I'll send it tomorrow, after the 2nd draft.", "Wyślę to jutro, po raporcie z drugiego sprintu.",
        "Wyślę to jutro, czyli dwudziestego pierwszego.", "I'll send it tomorrow. We meet on the 28th.",
        "I'll send it tomorrow, the report of 3 December.", "I'll send it tomorrow to both, may that be fine.",
        "Wyślę to jutro, nie ruszam tego, Maja.",
    ])
    func otherNumbersInTheSentenceKeepTheDate(_ line: String) {
        let phrase = line.hasPrefix("W") ? "jutro" : "tomorrow"
        let found = date(line, quote: line, phrase: phrase, model: day(2027, 1, 21), on: meetingDay)
        #expect(found == day(2027, 1, 21))
    }

    @Test func aWeekdayThatContradictsTheDayLeavesTheDateEmpty() {
        let found = date(
            "I'll book the trip for Friday the twenty-eighth.", quote: "I'll book the trip", phrase: "Friday",
            model: day(2027, 1, 22), on: meetingDay)
        #expect(found == nil)
    }
}
