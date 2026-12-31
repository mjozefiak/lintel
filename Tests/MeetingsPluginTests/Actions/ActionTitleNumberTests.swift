import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// A title with a number nobody said keeps its card: the quote is the title and the card asks about it (LIN-54). No
/// name or sentence is real.
@Suite(.ownThread) struct ActionTitleNumberTests {
    private typealias Fixture = PipelineFixtures

    struct Case: CustomTestStringConvertible, Sendable {
        var line: String
        /// As the writer wrote it, with the number in digits.
        var title: String
        var testDescription: String { title }
    }

    /// Numbers said in a way the reader of numbers does not compose.
    static let unread = [
        Case(
            line: "I'll send Tomek the quote for the seven twenty metre fence.", title: "Quote for the 720 m fence"),
        // A code said figure by figure.
        Case(line: "I'll send Tomek the key list for locker five two sixteen.", title: "Key list, locker 5216"),
        Case(line: "I'll send Tomek the ticket prices for the over sixty-fives.", title: "Over 65s ticket prices"),
        Case(line: "Wyślę Tomkowi wycenę na płot siedem dwadzieścia.", title: "Wycena na płot 720"),
    ]

    private static func detect(_ line: String, _ action: [String: Any]) throws -> ActionsPipeline.Outcome {
        try Fixture.pipeline([(Fixture.marta, line)]).detect([Fixture.answer([action])])
    }

    private static func mail(_ line: String, title: String, text: String = "Treść.") -> [String: Any] {
        Fixture.action(
            "mail", "google", String(line.dropLast()), title: title, ["to": ["Tomek"], "text": text])
    }

    private static func title(of card: DetectedAction, field: String = "subject") -> String {
        guard case .text(let title) = card.value(field) else { return "" }
        return title
    }

    @Test(arguments: unread) func theCardStaysWithTheQuoteAndAsks(_ item: Case) throws {
        let outcome = try Self.detect(item.line, Self.mail(item.line, title: item.title))
        let card = try #require(outcome.actions.first)
        #expect(outcome.counts.report.quotedTitleNumber == 1)
        #expect(Self.title(of: card) == String(item.line.dropLast()))
        let digits = Self.title(of: card).filter(\.isNumber)
        #expect(digits.isEmpty)
        #expect(card.content.flags.titleFromQuote == true)
        #expect(card.content.readiness == .needsYou)
    }

    /// The same mail with no number in its title is ready: the number is the one thing each case above asks about.
    @Test(arguments: unread) func withoutTheNumberTheSameCardIsReady(_ item: Case) throws {
        let card = try #require(try Self.detect(item.line, Self.mail(item.line, title: "Oferta")).actions.first)
        #expect(card.content.readiness == .ready)
        #expect(card.content.flags.titleFromQuote == nil)
    }

    @Test func aNumberThatWasMadeUpIsNotOnTheCard() throws {
        let line = "I'll send Tomek the quote for the roof."
        let outcome = try Self.detect(line, Self.mail(line, title: "Quote for 9000 EUR", text: "It is 9000 EUR."))
        let card = try #require(outcome.actions.first)
        #expect(card.content.readiness == .needsYou && card.content.flags.titleFromQuote == true)
        #expect(!card.content.title.contains("9000"))
        // The text keeps it, and the card names it.
        #expect(card.value("body") == .longText("It is 9000 EUR."))
        #expect(card.content.flags.uncheckedNumbers == ["9000"])
    }

    /// Also a number that was said as another one: it never goes through without a question.
    @Test(arguments: [
        ("I'll send Tomek the price, it is 640 euros.", "The price is 650 euros.", ["650"]),
        ("I'll send Tomek the key list for locker five two sixteen.", "Locker 5216.", ["5216"]),
        ("Wyślę Tomkowi wycenę na płot siedem dwadzieścia.", "Płot ma 720 m, a koszt to 90 zł.", ["720", "90"]),
        ("I'll send Tomek the plan, we meet at 8:15.", "See you at 9:45.", ["9:45"]),
    ])
    func aNumberOfTheTextIsKeptAndAskedAbout(_ line: String, _ text: String, _ numbers: [String]) throws {
        let card = try #require(try Self.detect(line, Self.mail(line, title: "Oferta", text: text)).actions.first)
        #expect(card.value("body") == .longText(text))
        #expect(card.content.flags.uncheckedNumbers == numbers)
        #expect(card.content.readiness == .needsYou && card.content.flags.titleFromQuote == nil)
    }

    @Test func anEventAndATaskAskToo() throws {
        let event = "Umówię przegląd dachu sześć czterdzieści w piątek o 14:30."
        let task = "Sprawdzę liczby z programu pięć pięćdziesiąt."
        let made: [(String, [String: Any])] = [
            (
                event,
                Fixture.action(
                    "event", "google", String(event.dropLast()), title: "Przegląd dachu 640",
                    ["date": "2026-12-11", "date_phrase": "w piątek", "time": "14:30", "time_phrase": "o 14:30"])
            ),
            (
                task,
                Fixture.action(
                    "task", "jira", String(task.dropLast()), title: "Liczby z programu 550",
                    ["assignee": "Marta"])
            ),
        ]
        for (line, action) in made {
            let card = try #require(try Self.detect(line, action).actions.first, "\(line)")
            #expect(card.content.flags.titleFromQuote == true, "\(line)")
            #expect(card.content.readiness == .needsYou, "\(line)")
            #expect(Self.title(of: card, field: "title") == String(line.dropLast()), "\(line)")
            var clear = action
            clear["title"] = "Przegląd"
            #expect(try Self.detect(line, clear).actions.first?.content.readiness == .ready, "\(line)")
        }
    }

    /// A message has no title field: its text is where the card asks.
    @Test func aMessageAsksToo() throws {
        let line = "Napiszę Tomkowi o dachu sześć czterdzieści."
        let message = Fixture.action(
            "message", "slack", String(line.dropLast()), title: "Dach 640",
            ["to": ["Tomek"], "text": "Sprawa dachu."])
        let card = try #require(try Self.detect(line, message).actions.first)
        #expect(card.content.flags.titleFromQuote == true && card.content.readiness == .needsYou)
    }

    @Test func aNumberThatWasSaidChangesNothing() throws {
        let line = "I'll send Tomek the quote for the 640 kilowatt roof."
        let card = try #require(try Self.detect(line, Self.mail(line, title: "Quote, 640 kW")).actions.first)
        #expect(Self.title(of: card) == "Quote, 640 kW")
        #expect(card.content.readiness == .ready && card.content.flags.titleFromQuote == nil)
    }

    /// Both have the quote as their title, and the writer's titles say they are two.
    @Test func twoActionsOfOneSentenceStayTwo() throws {
        let line = "I'll send Tomek the seven twenty quote and the five two sixteen list."
        let outcome = try Fixture.pipeline([(Fixture.marta, line)]).detect([
            Fixture.answer([Self.mail(line, title: "Quote 720"), Self.mail(line, title: "List 5216")])
        ])
        #expect(outcome.actions.count == 2)
    }

    /// A promise said twice is one card: a text it takes from the earlier mention brings its question along, and a text
    /// of the later one has its own.
    @Test(arguments: [
        ("Ma 720 m.", "", ["720"]), ("", "Ma 720 m.", ["720"]), ("Ma 720 m.", "Ma 90 m.", ["90"]),
        ("Ma 720 m.", "Bez liczb.", nil),
    ])
    func aJoinedCardAsksAboutTheNumbersOfItsText(_ earlier: String, _ later: String, _ asked: [String]?) throws {
        func mail(_ quote: String, _ text: String) -> [String: Any] {
            Fixture.action("mail", "google", quote, title: "Oferta", ["to": ["Tomek"], "text": text])
        }
        let outcome = try Fixture.pipeline([
            (Fixture.marta, "Wyślę Tomkowi ofertę na płot."), (Fixture.marta, "Tak, ofertę na płot wyślę dzisiaj."),
        ]).detect([
            Fixture.answer([
                mail("Wyślę Tomkowi ofertę na płot", earlier), mail("ofertę na płot wyślę dzisiaj", later),
            ])
        ])
        #expect(outcome.actions.count == 1)
        let card = try #require(outcome.actions.first)
        #expect(card.value("body") == .longText(later.isEmpty ? earlier : later))
        #expect(card.content.flags.uncheckedNumbers == asked)
        #expect(card.content.readiness == (asked == nil ? .ready : .needsYou))
    }
}
