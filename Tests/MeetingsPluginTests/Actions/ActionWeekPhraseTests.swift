import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// A day counted from weeks alone never replaces another day the model gave, and a garbled weekday beside a week
/// phrase gives no day at all. No name or sentence is real.
@Suite(.serialized) struct ActionWeekPhraseTests {
    private typealias Fixture = PipelineFixtures

    /// Monday 2027-11-08, 10:00 in Warsaw.
    private static let monday = Date(timeIntervalSince1970: 1_825_664_400)

    private func card(_ phrase: String, model: String?, said: String? = nil) throws -> DetectedAction {
        let quote = "Wyślę ankietę \(phrase)"
        let document = Fixture.document([(Fixture.marta, quote + ".")], startedAt: Self.monday)
        var more: [String: Any] = ["assignee": "Marta", "date_phrase": said ?? phrase]
        more["due"] = model
        let action = Fixture.action("task", "jira", quote, title: "Ankieta", more)
        let cards = try Fixture.pipeline(document).detect([Fixture.answer([action])]).actions
        return try #require(cards.first)
    }

    private func isUnknown(_ card: DetectedAction) -> Bool {
        card.content.readiness == .needsYou && card.content.flags.unconfirmedDate
    }

    private func isDue(_ day: Int, _ card: DetectedAction) -> Bool {
        card.content.readiness == .ready && card.due == .date(.day(year: 2027, month: 11, day: day))
    }

    /// The word for Friday is garbled, so the week alone would say Monday the 15th and replace the model's Friday.
    @Test func aGarbledFridayAfterAWeekAsks() throws {
        #expect(isUnknown(try card("za tydzień w piontek", model: "2027-11-19")))
        // The model cut the garbled word off its phrase: the two days differ, and neither wins.
        #expect(isUnknown(try card("za tydzień w piontek", model: "2027-11-19", said: "za tydzień")))
    }

    @Test(arguments: [
        "za tydzień w piontek", "za tydzień w po niedziałek", "za tydzień w torek", "w piontek za tydzień",
        "w przyszłym tygodniu w piontek", "w przyszłym tygodniu w po niedziałek", "w przyszłym tygodniu w torek",
        "thirsday next week", "next week on thirsday", "in a week on thirsday", "thirsday in two weeks",
        "za dwa tygodnie w piontek",
    ])
    func aGarbledWeekdayBesideAWeekPhraseGivesNoDay(_ phrase: String) throws {
        for model in [nil, "2027-11-15", "2027-11-19", "2027-11-22"] {
            #expect(isUnknown(try card(phrase, model: model)), "\(model ?? "no date")")
        }
        #expect(isUnknown(try card(phrase, model: nil, said: "za tydzień")))
    }

    @Test(arguments: [
        ("za tydzień", "2027-11-19"), ("za tydzień w biurze", "2027-11-19"), ("in a week", "2027-11-19"),
        ("za dwa tygodnie", "2027-11-15"), ("in two weeks", "2027-11-26"),
    ])
    func aDayCountedFromWeeksDoesNotReplaceAnotherDay(_ phrase: String, _ model: String) throws {
        #expect(isUnknown(try card(phrase, model: model)))
    }

    @Test(arguments: ["za tydzień", "za tydzień w biurze"]) func theSameDayStaysReady(_ phrase: String) throws {
        #expect(isDue(15, try card(phrase, model: "2027-11-15")))
        #expect(isDue(15, try card(phrase, model: nil)))
    }

    /// A weekday that is read and another day of the model are two readings: neither wins (LIN-124).
    @Test func aReadWeekdayAndAnotherDayOfTheModelAsk() throws {
        #expect(isUnknown(try card("za tydzień w piątek", model: "2027-11-15")))
        #expect(isDue(19, try card("za tydzień w piątek", model: "2027-11-19")))
        #expect(isDue(19, try card("za tydzień w piątek", model: nil)))
    }

    /// The model may give the name it meant, which was not said, or no phrase at all: the quote is read too.
    @Test(arguments: ["za tydzień w piątek", ""]) func aPhraseThatWasNotSaidAsksToo(_ said: String) throws {
        #expect(isUnknown(try card("za tydzień w piontek", model: "2027-11-19", said: said)))
        #expect(isUnknown(try card("za tydzień w piontek", model: nil, said: said)))
    }

    /// A word that only resembles a weekday's name a little is left alone.
    @Test(arguments: ["za tydzień w biurze", "za tydzień w środku", "za tydzień piątego", "in a week money"])
    func anOrdinaryWordBesideAWeekIsNoWeekday(_ phrase: String) {
        #expect(!ActionDateResolver.saysGarbledWeekday(phrase))
    }

    /// Speech puts words between the week and its day; after "w", "we", "na" or "on" they are still its day.
    @Test(arguments: [
        "za tydzień jakoś w piontek", "za tydzień to znaczy w piontek", "w piontek jakoś tak za tydzień",
        "next week, probably on thirsday",
    ])
    func aGarbledWeekdayFurtherFromTheWeekAsksToo(_ phrase: String) throws {
        for model in [nil, "2027-11-15"] {
            #expect(isUnknown(try card(phrase, model: model, said: "za tydzień")), "\(model ?? "no date")")
        }
    }

    /// One card of two mentions of a promise: the first one names a day nobody can read.
    private func joined(_ second: String, model: String? = nil) throws -> DetectedAction {
        let first = "Wyślę ankietę za tydzień w piontek"
        let document = Fixture.document(
            [(Fixture.marta, first + "."), (Fixture.tomek, "Dobrze."), (Fixture.marta, second + ".")],
            startedAt: Self.monday)
        var later: [String: Any] = ["assignee": "Marta"]
        later["date_phrase"] = second.contains("za tydzień") ? "za tydzień" : nil
        later["date_phrase"] = second.contains("w środę") ? "w środę" : later["date_phrase"]
        later["due"] = model
        let cards = try Fixture.pipeline(document).detect([
            Fixture.answer([
                Fixture.action(
                    "task", "jira", first, title: "Ankieta",
                    ["assignee": "Marta", "date_phrase": "za tydzień w piontek", "due": "2027-11-19"]),
                Fixture.action("task", "jira", second, title: "Ankieta", later),
            ])
        ]).actions
        #expect(cards.count == 1)
        return try #require(cards.first)
    }

    @Test(arguments: ["Tak, wyślę tę ankietę", "Tak, wyślę tę ankietę za tydzień"])
    func theOlderDoubtStays(_ second: String) throws {
        #expect(isUnknown(try joined(second)))
    }

    @Test func aDaySaidLaterAnswersIt() throws {
        let card = try joined("Tak, jednak wyślę tę ankietę w środę", model: "2027-11-10")
        #expect(card.due == .date(.day(year: 2027, month: 11, day: 10)))
        #expect(card.content.readiness == .needsYou && !card.content.flags.unconfirmedDate)
    }
}
