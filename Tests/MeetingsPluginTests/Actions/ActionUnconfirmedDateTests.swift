import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// A day that was given and is not borne out never goes silently: the card asks and suggests it (LIN-54). No name or
/// sentence is real.
@Suite(.ownThread) struct ActionUnconfirmedDateTests {
    private typealias Fixture = PipelineFixtures
    /// Monday 2027-11-08, 10:00 in Warsaw.
    private static let monday = Date(timeIntervalSince1970: 1_825_664_400)

    private func cards(
        _ lines: [String], _ actions: [[String: Any]], startedAt: Date = monday
    ) throws -> [DetectedAction] {
        let document = Fixture.document(lines.map { (Fixture.marta, $0 + ".") }, startedAt: startedAt)
        return try Fixture.pipeline(document).detect([Fixture.answer(actions)]).actions
    }

    private func task(_ quote: String, phrase: String? = nil, due: String? = nil) -> [String: Any] {
        var more: [String: Any] = ["assignee": "Marta"]
        more["date_phrase"] = phrase
        more["due"] = due
        return Fixture.action("task", "jira", quote, title: "Ankieta", more)
    }

    private func day(_ card: DetectedAction) -> String? {
        if case .date(let day)? = card.due { "\(day)" } else { nil }
    }

    @Test(arguments: ["za tydzień jakoś w piątek", "za dwa tygodnie w środę", "w piontek"])
    func aPhraseThatIsNotReadAsks(_ phrase: String) throws {
        let quote = "Wyślę ankietę \(phrase)"
        for model in [nil, "2027-11-19"] {
            let card = try #require(try cards([quote], [task(quote, phrase: phrase, due: model)]).first)
            // "za tydzień jakoś w piątek" may be read; then the day is the one said, and nothing else.
            if card.content.readiness == .ready {
                #expect(phrase == "za tydzień jakoś w piątek")
                #expect(!card.content.flags.unconfirmedDate)
                #expect(day(card) != nil)
                continue
            }
            #expect(card.content.flags.unconfirmedDate, "\(model ?? "none")")
            #expect(card.content.flags.suggestedDate == (model != nil))
            #expect((day(card) != nil) == (model != nil))
        }
    }

    @Test func noTalkOfADayLeavesTheTaskReady() throws {
        let quote = "Wyślę ankietę do klienta"
        let card = try #require(try cards([quote], [task(quote)]).first)
        #expect(card.content.readiness == .ready)
        #expect(!card.content.flags.unconfirmedDate)
        #expect(card.due == .empty)
    }

    @Test func aDayTheModelAloneGaveIsOnlySuggested() throws {
        let quote = "Wyślę ankietę do klienta"
        let card = try #require(try cards([quote], [task(quote, due: "2027-11-19")]).first)
        #expect(card.content.readiness == .needsYou)
        #expect(card.content.flags.suggestedDate)
        #expect(day(card)?.contains("19") == true)
    }

    @Test func aDayOfTheQuotesSentenceIsTaken() throws {
        let line = "W środę, jak obiecałam, wyślę ankietę"
        let card = try #require(
            try cards([line], [task("wyślę ankietę", phrase: "w środę", due: "2027-11-10")]).first)
        #expect(card.content.readiness == .ready)
        #expect(!card.content.flags.suggestedDate)
    }

    /// Even the line's only deadline is asked about: it may be about something else. No name or sentence is real.
    @Test(arguments: [
        ("Założę ticket na eksport i przypiszę Oli. Termin do piątku", "Założę ticket na eksport", "do piątku"),
        ("Wyślę ankietę. Fakturę dam do środy", "Wyślę ankietę", "do środy"),
        ("Wyślę ankietę. Faktura do piątku, ankieta do 15 grudnia", "Wyślę ankietę", "do piątku"),
    ])
    func aTaskAsksAboutADeadlineOfAnotherSentence(_ line: String, _ quote: String, _ phrase: String) throws {
        let card = try #require(try cards([line], [task(quote, phrase: phrase)]).first)
        #expect(card.content.readiness == .needsYou)
        #expect(card.content.flags.unconfirmedDate && card.content.flags.suggestedDate)
        #expect(card.due != .empty)
    }

    @Test(arguments: [
        ("Umówię przegląd z Olą o 10. Fakturę dam do środy", "o 10", "do środy"),
        ("Umówię przegląd z Olą o dziesiątej. Termin do piątku", "o dziesiątej", "do piątku"),
    ])
    func anEventAsksAboutADayOfAnotherSentence(_ line: String, _ time: String, _ phrase: String) throws {
        let quote = "Umówię przegląd z Olą"
        let event = Fixture.action(
            "event", "google", quote, title: "Przegląd",
            ["date_phrase": phrase, "time": "10:00", "time_phrase": time])
        let card = try #require(try cards([line], [event]).first)
        #expect(card.content.readiness == .needsYou)
        #expect(card.content.flags.unconfirmedDate && card.content.flags.suggestedDate)
        #expect(card.value("when") != .empty)
    }

    /// A day of the quote's own sentence is the event's.
    @Test func anEventTakesTheDayOfItsSentence() throws {
        let line = "Umówię retro w środę o dziesiątej"
        let event = Fixture.action(
            "event", "google", "Umówię retro", title: "Retro",
            ["date_phrase": "w środę", "time": "10:00", "time_phrase": "o dziesiątej"])
        let card = try #require(try cards([line], [event]).first)
        #expect(!card.content.flags.unconfirmedDate && !card.content.flags.suggestedDate)
        #expect(card.value("when") != .empty)
    }

    /// Two things with two days on one line: nobody can say which is whose.
    @Test(arguments: [
        ("Wyślę ofertę. Przegląd umówię na sobotę, a fakturę dam w piątek", "na sobotę"),
        ("Wyślę ofertę. Termin do piątku, a fakturę do środy", "do piątku"),
    ])
    func twoDaysOfTwoThingsAsk(_ line: String, _ phrase: String) throws {
        let card = try #require(try cards([line], [task("Wyślę ofertę", phrase: phrase)]).first)
        #expect(card.content.readiness == .needsYou)
        #expect(card.content.flags.unconfirmedDate)
    }

    /// The day of another thing, four lines before: "before the race" gives the task no day of its own.
    @Test(arguments: [
        (
            "Przegląd całego sprzętu przed zawodami umówię na sobotę o dziewiątej",
            "Dopiszę ci naprawę tej pompy do zadań, żeby była przed przeglądem", "na sobotę"
        ),
        (
            "I'll book the check of all the gear before the race on Saturday at nine",
            "I'll add the pump repair to your tasks so it's done before the check", "on Saturday"
        ),
    ])
    func aDaySaidAboutSomethingElseIsOnlySuggested(_ check: String, _ promise: String, _ phrase: String) throws {
        let found = try cards(
            [check, "Dobrze", "Jasne", "Dalej", promise], [task(promise, phrase: phrase, due: "2027-11-13")])
        let card = try #require(found.first)
        #expect(card.content.readiness == .needsYou)
        #expect(card.content.flags.unconfirmedDate)
        #expect(card.content.flags.suggestedDate)
        #expect(day(card)?.contains("13") == true)
    }

    /// The day taken from an earlier mention brings with it that it was said in another sentence.
    @Test func aDayOfAnotherSentenceIsAskedAlsoFromAnEarlierMention() throws {
        let first = "Wyślę ankietę. Termin do piątku"
        let second = "Tak, wyślę tę ankietę"
        let found = try cards(
            [first, "Dobrze", second], [task("Wyślę ankietę", phrase: "do piątku"), task(second)])
        #expect(found.count == 1)
        #expect(found.first?.content.readiness == .needsYou)
        #expect(found.first?.content.flags.unconfirmedDate == true)
        #expect(found.first?.content.flags.suggestedDate == true)
    }

    @Test func aLaterMentionThatSaysNoDayKeepsTheQuestion() throws {
        let first = "Wyślę ankietę za dwa tygodnie w środę"
        let second = "Tak, wyślę tę ankietę"
        let found = try cards(
            [first, "Dobrze", second],
            [task(first, phrase: "za dwa tygodnie w środę", due: "2027-11-24"), task(second)])
        #expect(found.count == 1)
        #expect(found.first?.content.readiness == .needsYou)
        #expect(found.first?.content.flags.suggestedDate == true)
    }

    /// A later mention with a day nobody said does not lose the day an earlier one could only suggest.
    @Test func aLaterDayNobodySaidKeepsTheEarlierSuggestion() throws {
        let first = "Wyślę ankietę za tydzień w piontek"
        let second = "Tak, wyślę tę ankietę"
        let found = try cards(
            [first, "Dobrze", second],
            [task(first, phrase: "za tydzień w piontek", due: "2027-11-24"), task(second, phrase: "w piątek")])
        #expect(found.count == 1)
        #expect(found.first?.content.readiness == .needsYou)
        #expect(found.first?.content.flags.suggestedDate == true)
        #expect(found.first.flatMap(day)?.contains("24") == true)
    }

    /// A day said only on another line is taken off the card there and counted as removed; the card suggests it.
    @Test func aDayOfAnotherLineIsCountedAsRemoved() throws {
        let document = Fixture.document(
            ["Spotkajmy się w piątek", "Wyślę ankietę"].map { (Fixture.marta, $0 + ".") }, startedAt: Self.monday)
        let outcome = try Fixture.pipeline(document).detect(
            [Fixture.answer([task("Wyślę ankietę", phrase: "w piątek")])])
        #expect(outcome.counts.report.dateRemoved == 1)
        #expect(outcome.actions.first?.content.flags.suggestedDate == true)
    }

    @Test func theModelsPersonIsKeptForTheQuestion() throws {
        let quote = "Trzeba wysłać ankietę"
        let card = try #require(
            try cards([quote], [Fixture.action("task", "jira", quote, title: "Ankieta", ["assignee": "Ola"])]).first)
        #expect(card.content.readiness == .needsYou)
        #expect(card.content.flags.suggestedOwnerID == String(Fixture.ola))
    }

    /// A mail and a message have no field for a day, so none of the doubts about one makes them ask.
    @Test(arguments: [("mail", "google"), ("message", "slack")])
    func aCardWithoutADayFieldNeverAsksAboutADay(_ type: String, _ target: String) throws {
        func send(_ quote: String, phrase: String, due: String? = nil) -> [String: Any] {
            var more: [String: Any] = ["to": ["Ola"], "text": "Oferta", "date_phrase": phrase]
            more["date"] = due
            return Fixture.action(type, target, quote, title: "Oferta", more)
        }
        let promise = "Wyślę Oli ofertę"
        let week = "Wyślę Oli ofertę za tydzień"
        let named = "Wyślę Oli ofertę w czwartek"
        let end = "Wyślę Oli ofertę do końca tygodnia"
        let cases: [([String], [[String: Any]])] = [
            (["Dasz radę do piątku", promise], [send(promise, phrase: "do piątku", due: "2026-11-13")]),
            ([week], [send(week, phrase: "za tydzień", due: "2027-11-30")]),
            (["Wyślę Oli ofertę w piontek"], [send("Wyślę Oli ofertę w piontek", phrase: "w piontek")]),
            ([promise], [send(promise, phrase: "w piątek", due: "2026-11-13")]),
            ([named, end], [send(named, phrase: "w czwartek"), send(end, phrase: "do końca tygodnia")]),
        ]
        for (lines, actions) in cases {
            let made = try cards(lines, actions)
            #expect(made.count == 1, "\(lines)")
            let card = try #require(made.first)
            #expect(card.content.readiness == (actions.count > 1 && type == "mail" ? .needsYou : .ready), "\(lines)")
            #expect(!card.content.flags.unconfirmedDate && !card.content.flags.suggestedDate, "\(lines)")
        }
    }

    /// A day of another sentence that sets no deadline may be about something else: it is only suggested.
    @Test(arguments: [
        (
            "Przegląd sprzętu umówię na sobotę. Dopiszę naprawę pompy, żeby była przed przeglądem",
            "Dopiszę naprawę pompy", "na sobotę"
        ),
        (
            "I'll book the equipment check for Saturday. I'll add the pump repair so it's done before the check",
            "I'll add the pump repair", "for Saturday"
        ),
        ("Wyślę ankietę. Termin w środę", "Wyślę ankietę", "w środę"),
    ])
    func aDayOfAnotherSentenceAsks(_ line: String, _ quote: String, _ phrase: String) throws {
        let card = try #require(try cards([line], [task(quote, phrase: phrase)]).first)
        #expect(card.content.readiness == .needsYou)
        #expect(card.content.flags.unconfirmedDate && card.content.flags.suggestedDate)
    }

    /// The mentions join as before: the end of a week does not replace a deadline of another sentence, and the card asks.
    @Test func aLaterEndOfWeekDoesNotAnswerATasksDay() throws {
        let first = "Wyślę ankietę. Termin do czwartku"
        let later = "Wyślę ankietę do końca tygodnia"
        let made = try cards(
            [first, later],
            [task("Wyślę ankietę. Termin", phrase: "do czwartku"), task(later, phrase: "do końca tygodnia")])
        #expect(made.count == 1)
        #expect(made.first?.content.readiness == .needsYou)
    }
}
