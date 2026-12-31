import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// Conditions of `ActionMatters` that each need a case of their own: without the condition a second thing vanishes,
/// a card takes the day of another one, or a card is ready over a difference. Every sentence is made up.
struct ActionMattersEdgeTests {
    private typealias Line = ActionMattersTests.Line
    private typealias Card = ActionMattersTests.Card

    private static let friday = ("2026-12-11", "w piątek")
    private static let monday = ("2026-12-14", "w poniedziałek")

    private static func cards(_ lines: [Line]) throws -> [Card] { try ActionMattersTests.cards(lines) }

    @Test func alsoAfterAThingWithADayAndNobodyIsAnotherCard() throws {
        let found = try Self.cards([
            .demo("Umówię demo w piątek.", [], day: Self.friday), .demo("Umówię też demo z Olą.", ["Ola"]),
        ])
        #expect(found.map(\.people) == [[], ["Ola"]], "\(found)")
        #expect(found.map(\.when.isEmpty) == [false, true], "\(found)")
        #expect(found.allSatisfy { !$0.isReady }, "\(found)")
    }

    /// The same number in the morning and in the evening, with the second hour only in the words.
    @Test func nineAndTwentyOneAreNotOneHour() throws {
        let found = try Self.cards([
            Line(
                text: "Umówię demo z Olą w piątek o 9.", type: "event", title: "Demo", people: ["Ola"],
                date: Self.friday.0, phrase: Self.friday.1, time: "09:00", hourPhrase: "o 9"),
            .demo("Demo z Olą w piątek o 21 potwierdzę.", ["Ola"], day: Self.friday),
        ])
        #expect(found.count == 1 && found.allSatisfy { !$0.isReady && $0.asks }, "\(found)")
    }

    @Test func oneMoreWithNobodyAndNoDayIsStillAnotherCard() throws {
        let found = try Self.cards([
            .demo("Umówię demo z Olą w piątek.", ["Ola"], day: Self.friday), .demo("Umówię jeszcze jedno demo.", []),
        ])
        #expect(found.count == 2 && found.allSatisfy { !$0.isReady }, "\(found)")
    }

    @Test func somebodyElseOnANewDayTakesNobodysPlace() throws {
        let found = try Self.cards([
            .demo("Umówię demo z Olą w piątek.", ["Ola"], day: Self.friday),
            .demo("Demo z Kubą umówię w poniedziałek, nie w piątek.", ["Kuba"], day: Self.monday),
        ])
        #expect(found.map(\.people) == [["Ola"], ["Kuba"]], "\(found)")
    }

    /// The model gave no day and the words name two.
    @Test func twoDaysInTheWordsContradictTheDayBefore() throws {
        let found = try Self.cards([
            .demo("Umówię demo z Olą w piątek.", ["Ola"], day: Self.friday),
            .demo("Demo z Olą w poniedziałek albo we wtorek.", ["Ola"]),
        ])
        #expect(found.count == 1 && found.allSatisfy { !$0.isReady }, "\(found)")
    }

    /// The day of one matter is put aside and everything said is that of another: it is that other one.
    @Test func aDayPutAsideDoesNotMoveWhatAnotherMatterSaysAlready() throws {
        let found = try Self.cards([
            .demo("Umówię demo z Olą w poniedziałek.", ["Ola"], day: Self.monday),
            .demo("Umówię demo z Olą w piątek.", ["Ola"], day: Self.friday),
            .demo("Demo z Olą w poniedziałek, nie w piątek.", ["Ola"], day: Self.monday),
        ])
        #expect(found.count == 2 && Set(found.map(\.when)).count == 2, "\(found)")
    }

    /// A list shortened to one person, and then a separate thing for them.
    @Test func aSeparateThingAfterAShortenedListIsItsOwnCard() throws {
        let found = try Self.cards([
            .mail("Wyślę ofertę Tomkowi i Oli.", ["Tomek", "Ola"]),
            .mail("Wyślę ofertę tylko Tomkowi.", ["Tomek"]),
            .mail("Osobno wyślę ofertę Tomkowi.", ["Tomek"]),
        ])
        #expect(found.map(\.people) == [["Tomek"], ["Tomek"]], "\(found)")
    }

    /// The model gives the same words twice and there is no first one.
    @Test func theSameWordsAboutASecondThingTwiceAreOneCard() throws {
        let line = "Wyślę Oli drugą ofertę."
        let document = PipelineFixtures.document(
            [(PipelineFixtures.marta, line)], speakers: ActionMattersTests.speakers)
        let actions = ["Pierwsza treść.", "Druga treść."].map { body in
            PipelineFixtures.action(
                "mail", "google", String(line.dropLast()), title: "Oferta", ["to": ["Ola"], "text": body])
        }
        let outcome = try PipelineFixtures.pipeline(document).detect([PipelineFixtures.answer(actions)])
        #expect(outcome.actions.count == 1)
    }

    @Test func aSeparateThingWithNothingNewIsOneCardThatAsks() throws {
        let found = try Self.cards([
            .mail("Wyślę ofertę Tomkowi.", ["Tomek"]), .mail("Osobno wyślę ofertę Tomkowi.", ["Tomek"]),
        ])
        #expect(found == [.asking(["Tomek"])], "\(found)")
    }

    /// The thing after "one more" is in the sentence of the counting word, not in the next one.
    @Test func theCountingEndsWithItsSentence() throws {
        let found = try Self.cards([
            .mail("Wyślę ofertę Tomkowi.", ["Tomek"]),
            .mail("Poprawka została jeszcze jedna. Ofertę wyślę Tomkowi.", ["Tomek"]),
        ])
        #expect(found == [.ready(["Tomek"])], "\(found)")
    }

    /// "11.12" is a day, not the hour 11:12.
    @Test func aDayInDigitsIsNoHour() throws {
        let day = ("2026-12-11", "11.12")
        let found = try Self.cards([
            Line(
                text: "Umówię demo z Olą 11.12 o 10.", type: "event", title: "Demo", people: ["Ola"], date: day.0,
                phrase: day.1, time: "10:00", hourPhrase: "o 10"),
            .demo("Demo z Olą 11.12 potwierdzę.", ["Ola"], day: day),
        ])
        // The day written in digits is only suggested, so the card asks about it, and about nothing else.
        #expect(found.count == 1 && found.allSatisfy { !$0.asks }, "\(found)")
    }

    @Test(arguments: [false, true]) func aNumberOfTimesIsNoSecondThing(_ isEnglish: Bool) throws {
        let lines: [Line] =
            isEnglish
            ? [
                .demo("I'll set up the demo with Tom on Friday.", ["Tom"], day: ("2026-12-11", "on Friday")),
                .demo("With Tom I'll go over it another few times, demo and all.", ["Tom"]),
            ]
            : [
                .demo("Umówię demo z Olą w piątek.", ["Ola"], day: Self.friday),
                .demo("Kolejne dwa razy, demo z Olą, przećwiczę.", ["Ola"]),
            ]
        let found = try Self.cards(lines)
        #expect(found.count == 1, "\(found)")
    }

    /// Only after "second" does an article end the counting.
    @Test func anArticleAfterAnotherStillCountsTheThing() throws {
        let found = try Self.cards([
            .demo("I'll set up the demo with Tom on Friday.", ["Tom"], day: ("2026-12-11", "on Friday")),
            .demo("I'll set up another, the shorter demo, with Tom.", ["Tom"]),
        ])
        #expect(found.count == 2, "\(found)")
    }
}
