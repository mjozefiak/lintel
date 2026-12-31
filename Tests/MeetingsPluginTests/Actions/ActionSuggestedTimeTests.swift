import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// An hour the writer named and the clock of the guard did not take for said stands beside the day as a suggestion
/// (LIN-124): only an hour the words name, never one the conversation calls off, and the card goes on asking about the
/// day and the hour at once. No sentence is real.
@Suite(.ownThread) struct ActionSuggestedTimeTests {
    private typealias Fixture = PipelineFixtures

    private func event(_ quote: String, _ time: String, _ phrase: String, day: String? = "w piątek") -> [String: Any] {
        var more: [String: Any] = ["time": time, "time_phrase": phrase]
        // The meeting is on Wednesday, 9 December 2026.
        if let day { more.merge(["date": "2026-12-11", "date_phrase": day]) { $1 } }
        return Fixture.action("event", "google", quote, title: "Przegląd regału", more)
    }

    private func card(_ lines: [String], _ action: [String: Any]) throws -> DetectedAction {
        let pipeline = Fixture.pipeline(lines.map { (Fixture.marta, $0) })
        return try #require(try pipeline.detect([Fixture.answer([action])]).actions.first)
    }

    /// The hour and minute of the card's "when", on the clock of the meeting.
    private func hour(_ card: DetectedAction) -> String? {
        let start: Date? =
            switch card.value("when") {
            case .timeRange(let range)?: range.start
            case .date(.dateTime(let date))?: date
            default: nil
            }
        guard let start else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Fixture.warsaw
        let parts = calendar.dateComponents([.hour, .minute], from: start)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    private func expectSuggested(
        _ card: DetectedAction, _ time: String, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(hour(card) == time, sourceLocation: sourceLocation)
        #expect(card.content.flags.suggestedTime == true, sourceLocation: sourceLocation)
        #expect(card.content.flags.unconfirmedDate, sourceLocation: sourceLocation)
        #expect(card.content.flags.suggestedDate, sourceLocation: sourceLocation)
        #expect(card.content.readiness == .needsYou, sourceLocation: sourceLocation)
    }

    private func expectNoHour(_ card: DetectedAction, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(hour(card) == nil, sourceLocation: sourceLocation)
        #expect(card.content.flags.suggestedTime == nil, sourceLocation: sourceLocation)
        #expect(card.content.readiness == .needsYou, sourceLocation: sourceLocation)
    }

    /// The meeting was moved: the sentence names the new hour, in words the guard's clock does not read.
    @Test(arguments: [
        ("Przekładam przegląd regału z czwartku na w piątek 11 30 zamiast o dziesiątej", "11:30", "11 30", "w piątek"),
        (
            "I will move the shelf review to Friday thirteen thirty instead of Thursday morning", "13:30",
            "thirteen thirty", "Friday"
        ),
        ("Instead I will book the shelf review on Friday at 1400", "14:00", "at 1400", "Friday"),
    ])
    func theNewHourOfAMovedEventIsSuggested(_ quote: String, _ time: String, _ phrase: String, _ day: String) throws {
        expectSuggested(try card([quote], event(quote, time, phrase, day: day)), time)
    }

    /// Nothing is moved: the guard's clock just does not read these words.
    @Test(arguments: [
        ("I will book the shelf review on Friday, half seven at the gate", "07:30", "half seven", "Friday"),
        ("I will book the shelf review on Friday, half passed nine", "09:30", "half passed nine", "Friday"),
        ("Wpisuję przegląd regału w piątek 16", "16:00", "16", "w piątek"),
        ("I will book the shelf review on Friday, sixteen hundred", "16:00", "sixteen hundred", "Friday"),
    ])
    func anHourSaidInOtherWordsIsSuggested(_ quote: String, _ time: String, _ phrase: String, _ day: String) throws {
        expectSuggested(try card([quote], event(quote, time, phrase, day: day)), time)
    }

    @Test func oneOfTwoHoursInTheSentenceIsSuggested() throws {
        let quote = "Wpisuję przegląd regału w piątek, 9 30 albo 10 30"
        expectSuggested(try card([quote], event(quote, "10:30", "10 30")), "10:30")
    }

    @Test func theRefusedHourIsNotSuggested() throws {
        let quote = "Wpisuję przegląd regału w piątek, nie o dziesiątej, tylko o jedenastej"
        expectNoHour(try card([quote], event(quote, "10:00", "o dziesiątej")))
        let other = try card([quote], event(quote, "11:00", "nie o dziesiątej, tylko o jedenastej"))
        expectSuggested(other, "11:00")
    }

    /// An hour nobody said, words nobody said, a limit, the end of a range, and words that are part of another hour.
    @Test(arguments: [
        ("Wpisuję przegląd regału w piątek 11 30", "15:00", "11 30"),
        ("Wpisuję przegląd regału w piątek 11 30", "15:00", "o piętnastej"),
        ("Wpisuję przegląd regału w piątek po trzeciej", "15:00", "po trzeciej"),
        ("Wpisuję przegląd regału w piątek od 14 do 15", "15:00", "od 14 do 15"),
        ("Wpisuję przegląd regału w piątek od 14 do 15", "15:00", "15"),
        ("Wpisuję przegląd regału w piątek about half past seven", "07:00", "seven"),
    ])
    func anHourTheWordsDoNotNameIsNotSuggested(_ quote: String, _ time: String, _ phrase: String) throws {
        let card = try card([quote], event(quote, time, phrase))
        #expect(card.content.flags.suggestedTime == nil)
        #expect(hour(card) != time)
    }

    @Test(arguments: [
        ("w piątek 11 30", "Jednak 11 30 odpada", "11 30"),
        ("on Friday, half seven", "No, cancel half seven", "half seven"),
        ("w piątek 16", "O 16 nie mogę", "16"),
    ])
    func anHourCalledOffLaterIsNotSuggested(_ said: String, _ later: String, _ phrase: String) throws {
        let quote = "Wpisuję przegląd regału " + said
        let time = ["11 30": "11:30", "half seven": "07:30", "16": "16:00"][phrase] ?? ""
        let day = said.contains("Friday") ? "Friday" : "w piątek"
        expectNoHour(try card([quote, later], event(quote, time, phrase, day: day)))
    }

    /// Said no to, or moved away from, in a line after the promise.
    @Test(arguments: [
        ("w piątek 10 30", "Nie 10 30, wtedy mam przymiarkę", "10 30", "10:30"),
        ("w piątek 10 30", "Zamiast 10 30 zróbmy dwunastą", "10 30", "10:30"),
        ("w piątek 10 30", "To przesuńmy z 10 30 na 12", "10 30", "10:30"),
        ("on Friday, half seven", "Let's move it from half seven to nine", "half seven", "07:30"),
        ("on Friday, half seven", "Not half seven, please", "half seven", "07:30"),
    ])
    func anHourRefusedLaterIsNotSuggested(
        _ said: String, _ later: String, _ phrase: String, _ time: String
    ) throws {
        let quote = "Wpisuję przegląd regału " + said
        let day = said.contains("Friday") ? "Friday" : "w piątek"
        expectNoHour(try card([quote, later], event(quote, time, phrase, day: day)))
    }

    /// The hour it was moved to stays, and so does one a later line repeats.
    @Test(arguments: ["To przesuńmy z 9 15 na 10 30", "Nie o dziewiątej, tylko 10 30", "Dobrze, 10 30 mi pasuje"])
    func anHourKeptLaterIsSuggested(_ later: String) throws {
        let quote = "Wpisuję przegląd regału w piątek 10 30"
        expectSuggested(try card([quote, later], event(quote, "10:30", "10 30")), "10:30")
    }

    /// A later mention that says no hour keeps the one offered by the earlier mention.
    @Test func aLaterMentionWithoutAnHourKeepsTheSuggestion() throws {
        let quote = "Wpisuję przegląd regału w piątek 10 30"
        let later = "Tak, przegląd regału wpisuję"
        let more = Fixture.action("event", "google", later, title: "Przegląd regału")
        let found = try Fixture.pipeline([quote, later].map { (Fixture.marta, $0) })
            .detect([Fixture.answer([event(quote, "10:30", "10 30"), more])]).actions
        #expect(found.count == 1)
        expectSuggested(try #require(found.first), "10:30")
    }

    /// Without a day the hour has no place.
    @Test func anHourWithoutADayIsNotSuggested() throws {
        let quote = "Wpisuję przegląd regału na 11 30"
        let card = try card([quote], event(quote, "11:30", "11 30", day: nil))
        #expect(card.value("when") == .empty)
        #expect(card.content.flags.suggestedTime == nil && card.content.readiness == .needsYou)
    }

    @Test func theClockOfTheSuggestionReadsOnlyWhatTheWordsName() {
        #expect(ActionTimeHint.times(in: "half seven").contains(450))
        #expect(!ActionTimeHint.times(in: "half seven").contains(420))
        #expect(ActionTimeHint.times(in: "fourteen thirty") == [870])
        #expect(ActionTimeHint.times(in: "twenty two hundred") == [1320])
        #expect(ActionTimeHint.times(in: "after three").isEmpty)
        #expect(ActionTimeHint.times(in: "a day and a half").isEmpty)
        #expect(ActionTimeHint.isNegated(600, in: "Nie o dziesiątej, tylko o jedenastej"))
        #expect(!ActionTimeHint.isNegated(660, in: "Nie o dziesiątej, tylko o jedenastej"))
        #expect(ActionTimeHint.isNegated(660, in: "Jedenasta? O jedenastej nie mogę"))
        #expect(!ActionTimeHint.isNegated(840, in: "Instead I will call at 14"))
        #expect(ActionTimeHint.isCalledOff(900, in: "Cancel the three o'clock"))
    }
}
