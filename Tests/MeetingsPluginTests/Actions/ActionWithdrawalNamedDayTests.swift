import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// Two matters under one title, taken back by a day and no person: the day says which card is meant, and where it
/// cannot, no card goes and each asks whether it still holds. A card promised for another day than the words say stays
/// and asks. The meeting is on Wednesday 2026-12-09. Every name and sentence is made up.
@Suite(.ownThread) struct ActionWithdrawalNamedDayTests {
    private typealias Fixture = PipelineFixtures

    private static let speakers: [MeetingDocument.Speaker] = ["Marta", "Bartek", "Zosia", "Ben", "Lucy"]
        .enumerated().map { index, name in
            .init(id: Int64(index + 1), label: name, isSelf: index == 0, channel: index == 0 ? .mic : .system)
        }

    /// A promise, and the action the writer makes of it.
    struct Promise: Sendable {
        var text: String
        var type: String
        var title: String
        var person: String
        var date: String?
        var phrase: String?
        var time: String?
        /// The writer's quote; the whole line without its end if `nil`.
        var quote: String?

        var action: [String: Any] {
            var more: [String: Any] = [:]
            switch type {
            case "event":
                more["participants"] = person.isEmpty ? [] : [person]
                more["date"] = date
                more["time"] = time
                more["time_phrase"] = time.map { "o \($0)" }
                more["duration_min"] = 30
            case "task":
                more["assignee"] = person
                more["due"] = date
            default:
                more["to"] = [person]
                more["due"] = date
            }
            more["date_phrase"] = phrase
            return Fixture.action(
                type, type == "task" ? "jira" : "google", quote ?? String(text.dropLast()), title: title, more)
        }
    }

    /// What is said to take something back; `quote` is what the writer copies, the whole line without its end if `nil`.
    struct Back: Sendable, CustomTestStringConvertible {
        var text: String
        var quote: String?

        init(_ text: String, quote: String? = nil) { (self.text, self.quote) = (text, quote) }

        var testDescription: String { text }
    }

    struct Card: Equatable {
        var person: [String]
        var asks: Bool

        static func asking(_ person: String) -> Card { Card(person: [person], asks: true) }
    }

    /// `then`: a second withdrawal. `later`: what is promised after the words that take something back.
    private static func cards(
        _ promises: [Promise], _ back: Back, then: Back? = nil, later: [Promise] = []
    ) throws -> [Card] {
        let backs = [back] + (then.map { [$0] } ?? [])
        let said = promises.map(\.text) + backs.map(\.text) + later.map(\.text)
        let lines = said.map { (Fixture.marta, $0) }
        let document = Fixture.document(lines, speakers: speakers)
        let withdrawals = backs.map {
            Fixture.withdrawal(promises[0].type, promises[0].title, $0.quote ?? String($0.text.dropLast()))
        }
        let outcome = try Fixture.pipeline(document).detect([
            Fixture.answer((promises + later).map(\.action), withdrawals: withdrawals)
        ])
        // A withdrawal the guard does not believe would leave every card for a reason these cases are not about.
        #expect(outcome.counts.refusedWithdrawals == 0, "\(back.text)")
        return outcome.actions.map { action in
            let kind = action.content.kind
            let field = kind == .event ? "guests" : kind == .task ? "assignee" : "to"
            return Card(person: action.names(field), asks: action.content.flags.withdrawalReported)
        }
    }

    // MARK: The promises

    private static func demo(
        _ text: String, _ person: String, _ date: String? = nil, _ phrase: String? = nil, time: String? = nil
    ) -> Promise {
        Promise(text: text, type: "event", title: "Demo", person: person, date: date, phrase: phrase, time: time)
    }

    private static let demoFriday = demo("Umówię demo z Bartkiem w piątek.", "Bartek", "2026-12-11", "w piątek")
    private static let demoMonday = demo(
        "Umówię demo z Zosią w poniedziałek.", "Zosia", "2026-12-14", "w poniedziałek")
    private static let enDemoFriday = demo("I will set up a demo with Ben on Friday.", "Ben", "2026-12-11", "on Friday")
    private static let enDemoMonday = demo(
        "I will set up a demo with Lucy on Monday.", "Lucy", "2026-12-14", "on Monday")

    private static let offers = [
        Promise(
            text: "Wyślę ofertę Bartkowi w piątek.", type: "mail", title: "Oferta", person: "Bartek",
            date: "2026-12-11", phrase: "w piątek"),
        Promise(
            text: "Wyślę ofertę Zosi w poniedziałek.", type: "mail", title: "Oferta", person: "Zosia",
            date: "2026-12-14", phrase: "w poniedziałek"),
    ]
    private static let enOffers = [
        Promise(
            text: "I will send the offer to Ben on Friday.", type: "mail", title: "Offer", person: "Ben",
            date: "2026-12-11", phrase: "on Friday"),
        Promise(
            text: "I will send the offer to Lucy on Monday.", type: "mail", title: "Offer", person: "Lucy",
            date: "2026-12-14", phrase: "on Monday"),
    ]
    private static let exports = [
        Promise(
            text: "Przypiszę eksport Bartkowi na piątek.", type: "task", title: "Eksport", person: "Bartek",
            date: "2026-12-11", phrase: "na piątek"),
        Promise(
            text: "Przypiszę eksport Zosi na poniedziałek.", type: "task", title: "Eksport", person: "Zosia",
            date: "2026-12-14", phrase: "na poniedziałek"),
    ]
    private static let enExports = [
        Promise(
            text: "I will assign the export to Ben on Friday.", type: "task", title: "Export", person: "Ben",
            date: "2026-12-11", phrase: "on Friday"),
        Promise(
            text: "I will assign the export to Lucy on Monday.", type: "task", title: "Export", person: "Lucy",
            date: "2026-12-14", phrase: "on Monday"),
    ]

    /// Its day is said in another sentence than the promise, so the card only suggests it.
    private static let dayBeside = Promise(
        text: "Umówię demo z Bartkiem. Widzimy się w piątek.", type: "event", title: "Demo", person: "Bartek",
        date: "2026-12-11", phrase: "w piątek", quote: "Umówię demo z Bartkiem")
    /// "By the end of the week": Lintel suggests the Friday, nobody said it.
    private static let exportThisWeek = Promise(
        text: "Przypiszę eksport Bartkowi do końca tygodnia.", type: "task", title: "Eksport", person: "Bartek",
        date: "2026-12-11", phrase: "do końca tygodnia")

    // MARK: The day picks the card

    @Test(arguments: [
        Back("Odwołuję piątkowe demo."),
        Back("Odwołuję demo w piątek."),
        Back("Demo odwołuję, to w piątek.", quote: "Demo odwołuję"),
        Back("Rezygnuję z demo z piątku."),
        Back("Jednak nie umówię demo w piątek."),
        Back("Skreślam demo piątkowe."),
        Back("Odwołuję demo, to piątkowe.", quote: "Odwołuję demo"),
        Back("Anuluję piątkową prezentację demo."),
        Back("Odwołuję to demo, które miało być w piątek.", quote: "Odwołuję to demo"),
        Back("Demo z 11 grudnia odwołuję."),
    ])
    func theNamedDayTakesOnlyItsCard(_ back: Back) throws {
        #expect(try Self.cards([Self.demoFriday, Self.demoMonday], back) == [.asking("Zosia")])
    }

    @Test(arguments: [
        Back("Cancel Friday's demo."),
        Back("Cancel the Friday demo."),
        Back("Cancel the demo on Friday."),
        Back("Scrap the demo, the one on Friday.", quote: "Scrap the demo"),
        Back("Forget Friday's demo."),
        Back("Let's cancel the demo, I mean the one on Friday.", quote: "Let's cancel the demo"),
        Back("I will not set up the demo on Friday."),
        Back("Scrap the demo planned for Friday."),
    ])
    func theNamedDayTakesOnlyItsCardInEnglish(_ back: Back) throws {
        #expect(try Self.cards([Self.enDemoFriday, Self.enDemoMonday], back) == [.asking("Lucy")])
    }

    @Test func theSecondCardsDayTakesTheSecond() throws {
        let back = Back("Odwołuję poniedziałkowe demo.")
        #expect(try Self.cards([Self.demoFriday, Self.demoMonday], back) == [.asking("Bartek")])
    }

    @Test(arguments: [
        (offers, Back("Piątkową ofertę jednak anuluję.")),
        (offers, Back("Anuluję ofertę na piątek.")),
        (enOffers, Back("Cancel Friday's offer.")),
        (enOffers, Back("Scrap the offer, the one on Friday.", quote: "Scrap the offer")),
        (exports, Back("Odwołuję piątkowy eksport.")),
        (exports, Back("Eksport odwołuję, ten z piątku.", quote: "Eksport odwołuję")),
        (enExports, Back("Cancel Friday's export.")),
        (enExports, Back("Forget the export on Friday.")),
    ])
    func aMailAndATaskGoByTheirDayToo(_ promises: [Promise], _ back: Back) throws {
        #expect(try Self.cards(promises, back) == [.asking(promises[1].person)])
    }

    // MARK: "After all"

    @Test(arguments: [
        ([enDemoFriday, enDemoMonday], Back("I will not set up the demo on Friday after all.")),
        (enOffers, Back("I won't send the offer on Friday after all.")),
        (enOffers, Back("Forget the offer on Friday after all.")),
        (enExports, Back("Cancel the export on Friday after all.")),
    ])
    func afterAllLeavesTheDayItsOwn(_ promises: [Promise], _ back: Back) throws {
        // Of two cards only Friday's goes; Monday's alone, when the writer left the other out, stays.
        #expect(try Self.cards(promises, back) == [.asking(promises[1].person)])
        #expect(try Self.cards([promises[1]], back) == [.asking(promises[1].person)])
        #expect(try Self.cards([promises[0]], back) == [])
    }

    // MARK: Every day's adjective

    @Test(arguments: [
        ("Anuluję wtorkową prezentację demo.", "2026-12-15", "we wtorek"),
        ("Anuluję środową prezentację demo.", "2026-12-16", "w środę"),
        ("Anuluję czwartkową prezentację demo.", "2026-12-10", "w czwartek"),
        ("Rezygnuję z sobotniej prezentacji demo.", "2026-12-12", "w sobotę"),
        ("Anuluję niedzielną prezentację demo.", "2026-12-13", "w niedzielę"),
        ("Anuluję jutrzejszą prezentację demo.", "2026-12-10", "jutro"),
    ])
    func theAdjectiveOfADayPicksItsCard(_ said: String, _ date: String, _ phrase: String) throws {
        let promises = [
            Self.demo("Umówię demo z Bartkiem \(phrase).", "Bartek", date, phrase), Self.demoMonday,
        ]
        #expect(try Self.cards(promises, Back(said)) == [.asking("Zosia")])
    }

    @Test func theAdjectiveOfMondayPicksItsCard() throws {
        let back = Back("Anuluję poniedziałkową prezentację demo.")
        #expect(try Self.cards([Self.demoFriday, Self.demoMonday], back) == [.asking("Bartek")])
    }

    // MARK: What counts as a card, a name and a day

    /// A card an earlier withdrawal took is not one the next is about.
    @Test func aCardAlreadyTakenIsNotCounted() throws {
        let cards = try Self.cards(
            [Self.demoFriday, Self.demoMonday], Back("Odwołuję piątkowe demo."),
            then: Back("Odwołuję poniedziałkowe demo."))
        #expect(cards == [])
    }

    /// Somebody on a card who is not of the meeting is somebody named.
    @Test func aPersonOnlyOnACardIsNamed() throws {
        let promises = [
            Promise(text: "Wyślę ofertę Kubie.", type: "mail", title: "Oferta", person: "Kuba"),
            Promise(text: "Osobno wyślę ofertę Bartkowi.", type: "mail", title: "Oferta", person: "Bartek"),
        ]
        let back = Back("Odwołuję piątkową ofertę dla Kuby.")
        #expect(try Self.cards(promises, back) == [.asking("Bartek")])
    }

    /// So is somebody of the meeting who is on no card: the rule for cards nothing tells apart does not run, and the
    /// card without a day goes as before, while the one of another day stays.
    @Test func aPersonOfTheMeetingOnNoCardIsNamed() throws {
        let promises = [
            Self.demo("Umówię demo w poniedziałek.", "", "2026-12-14", "w poniedziałek"),
            Self.demo("Umówię jeszcze jedno demo.", ""),
        ]
        // Without the name both stay; with it only the Monday one does.
        let both = [Card(person: [], asks: true), Card(person: [], asks: true)]
        #expect(try Self.cards(promises, Back("Odwołuję piątkowe demo.")) == both)
        #expect(try Self.cards(promises, Back("Odwołuję piątkowe demo z Benem.")) == [both[0]])
    }

    /// The latest word of a day is refused, so the card's earlier day is no longer certain.
    @Test func aRefusedDayLeavesTheCardInDoubt() throws {
        let again = Promise(
            text: "Tak, wyślę Zosi tę ofertę.", type: "mail", title: "Oferta", person: "Zosia", date: "2026-12-15")
        let cards = try Self.cards(Self.offers + [again], Back("Anuluję piątkową ofertę."))
        #expect(cards == [.asking("Bartek"), .asking("Zosia")])
    }

    /// The card's day is the one said last.
    @Test func aCorrectedDayIsTheCardsDay() throws {
        let toFriday = Self.demo("Przełóżmy to, umówię demo z Zosią w piątek.", "Zosia", "2026-12-11", "w piątek")
        let toMonday = Self.demo(
            "Przełóżmy to, umówię demo z Bartkiem w poniedziałek.", "Bartek", "2026-12-14", "w poniedziałek")
        let back = Back("Odwołuję piątkowe demo.")
        #expect(try Self.cards([Self.demoMonday, toFriday], back) == [])
        #expect(try Self.cards([Self.demoFriday, toMonday], back) == [.asking("Bartek")])
    }

    // MARK: Nobody can say which

    @Test(arguments: [
        // No day on the cards.
        [demo("Umówię demo z Bartkiem.", "Bartek"), demo("Osobno umówię demo z Zosią.", "Zosia")],
        // A day on one of them only.
        [demoFriday, demo("Osobno umówię demo z Zosią.", "Zosia")],
        // The writer's day that nobody said.
        [demoFriday, demo("Osobno umówię demo z Zosią.", "Zosia", "2026-12-14")],
        // One day on both.
        [
            demo("Umówię demo z Bartkiem w piątek o 10.", "Bartek", "2026-12-11", "w piątek", time: "10:00"),
            demo("Umówię drugie demo z Zosią w piątek o 12.", "Zosia", "2026-12-11", "w piątek", time: "12:00"),
        ],
        // Neither is promised for the day said.
        [
            demo("Umówię demo z Bartkiem we wtorek.", "Bartek", "2026-12-15", "we wtorek"),
            demoMonday,
        ],
    ])
    func whereTheDayCannotSayEveryCardStaysAndAsks(_ promises: [Promise]) throws {
        let cards = try Self.cards(promises, Back("Odwołuję piątkowe demo."))
        #expect(cards == promises.map { .asking($0.person) })
    }

    /// A day the card only suggests is in doubt.
    @Test(arguments: [
        ([demoMonday, dayBeside], Back("Odwołuję piątkowe demo.")),
        ([exports[1], exportThisWeek], Back("Odwołuję piątkowy eksport.")),
    ])
    func aSuggestedDayPicksNoCard(_ promises: [Promise], _ back: Back) throws {
        #expect(try Self.cards(promises, back) == promises.map { .asking($0.person) })
    }

    /// A day promised after the words is no day of the card they are about.
    @Test func aDayPromisedLaterDoesNotCount() throws {
        let again = Self.demo("Jednak umówię demo z Zosią w piątek.", "Zosia", "2026-12-11", "w piątek")
        let cards = try Self.cards(
            [Self.demoFriday, Self.demoMonday], Back("Odwołuję piątkowe demo."), later: [again])
        #expect(cards == [.asking("Zosia")])
    }

    /// The person named says which card, as before: a day the cards do not have holds nothing then.
    @Test func somebodyNamedDecidesWhereTheCardsHaveNoDay() throws {
        let promises = [
            Self.demo("Umówię demo z Bartkiem.", "Bartek"), Self.demo("Osobno umówię demo z Zosią.", "Zosia"),
        ]
        #expect(try Self.cards(promises, Back("Odwołuję piątkowe demo z Zosią.")) == [.asking("Bartek")])
    }

    /// Also where nothing else says that the card asks: no reported title and no place of the withdrawal.
    @Test func aCardHeldForItsDayAsks() throws {
        let speakers = [
            ActionTestFixtures.speaker("marta", "Marta", isSelf: true, channel: .mic),
            ActionTestFixtures.speaker("zosia", "Zosia"),
        ]
        let lines = ["Umówię demo z Zosią w poniedziałek.", "Odwołuję piątkowe demo."]
        let checker = ActionGuard(
            meeting: ActionGuard.Meeting(
                date: ActionTestFixtures.day(2026, 12, 9), speakers: speakers,
                utterances: lines.enumerated().map {
                    ActionGuard.Utterance(id: $0.offset + 1, speakerID: "marta", speaker: "Marta", text: $0.element)
                }))
        let kept = checker.check([
            ActionGuard.Proposal(
                kind: .event, quote: "Umówię demo z Zosią w poniedziałek", speaker: "Marta", title: "Demo",
                participants: [ActionPerson(name: "Zosia")], datePhrase: "w poniedziałek")
        ]).kept
        let withdrawal = try #require(
            checker.withdrawal(kind: .event, title: "Demo", quote: "Odwołuję piątkowe demo"))
        let outcome = ActionMerger.outcome(of: kept, withdrawing: [withdrawal])
        #expect(outcome.actions.map(\.proposal.question) == [.withdrawalReported])
        #expect(outcome.takenBack == 0 && outcome.idleWithdrawals == 1)
    }

    @Test(arguments: [
        Back("Odwołuję demo, nie w piątek."),
        Back("Odwołuję piątkowe demo, poniedziałkowe zostaje."),
        Back("Cancel the demo on Friday after all the meetings.", quote: "Cancel the demo"),
    ])
    func aSentenceThatLeavesTheDayOpenTakesNeither(_ back: Back) throws {
        let cards = try Self.cards([Self.demoFriday, Self.demoMonday], back)
        #expect(cards == [.asking("Bartek"), .asking("Zosia")])
    }

    // MARK: One card

    /// Also when the writer left out the card the words are about.
    @Test(arguments: [
        ([demoMonday], Back("Odwołuję piątkowe demo.")),
        ([enDemoMonday], Back("Cancel Friday's demo.")),
        ([offers[1]], Back("Anuluję ofertę na piątek.")),
        ([enOffers[1]], Back("Cancel Friday's offer.")),
        ([exports[1]], Back("Odwołuję piątkowy eksport.")),
        ([enExports[1]], Back("Cancel Friday's export.")),
        // Somebody named does not make another day theirs.
        ([demoMonday], Back("Odwołuję piątkowe demo z Zosią.")),
        // The other day is named beside the card's own.
        ([demoMonday], Back("Odwołuję piątkowe demo, w poniedziałek o tym pogadamy.")),
    ])
    func aCardOfAnotherDayStaysAndAsks(_ promises: [Promise], _ back: Back) throws {
        #expect(try Self.cards(promises, back) == [.asking(promises[0].person)])
    }

    /// What goes without this rule still goes: the card's own day, no day on the card, no day said.
    @Test(arguments: [
        ([demoFriday], Back("Odwołuję piątkowe demo.")),
        ([enDemoFriday], Back("Cancel Friday's demo.")),
        ([demo("Umówię demo z Zosią.", "Zosia")], Back("Odwołuję piątkowe demo.")),
        ([demoMonday], Back("Odwołuję demo.")),
        ([demoMonday], Back("Odwołuję demo z Zosią.")),
        ([demoFriday, demoMonday], Back("Odwołuję demo.")),
        ([dayBeside], Back("Odwołuję poniedziałkowe demo.")),
        ([demoFriday], Back("Odwołuję demo, nie w piątek.")),
        ([offers[0]], Back("Piątkową ofertę jednak anuluję.")),
    ])
    func whatTheDayDoesNotQuestionStillGoes(_ promises: [Promise], _ back: Back) throws {
        #expect(try Self.cards(promises, back) == [])
    }
}
