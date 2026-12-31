import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// A mail has no field for a day, so its card says the day of the promise beside the form. Only a day the guard would
/// put on a task: any doubt and there is none. It changes neither the mail nor what the card asks.
@Suite struct ActionSpokenDayTests {
    private typealias Fixture = PipelineFixtures

    private func mail(
        _ quote: String, _ more: [String: Any], lines: [(Int64?, String)]? = nil,
        withdrawals: [[String: Any]] = []
    ) throws -> ActionsPipeline.Outcome {
        let action = Fixture.action(
            "mail", "google", quote, title: "Oferta", ["to": ["Tomek"]].merging(more) { $1 })
        return try Fixture.pipeline(lines ?? [(Fixture.marta, quote + ".")])
            .detect([Fixture.answer([action], withdrawals: withdrawals)])
    }

    private func day(_ outcome: ActionsPipeline.Outcome) -> ActionFlags.SpokenDay? {
        outcome.actions.first?.content.flags.spokenDay
    }

    /// The meeting is on Wednesday 2026-12-09, so Friday is the 11th.
    private static let friday = ActionFlags.SpokenDay(year: 2026, month: 12, day: 11)

    @Test func aDaySaidInThePromiseIsNamed() throws {
        let outcome = try mail("Wyślę Tomkowi ofertę w piątek", ["date_phrase": "w piątek", "due": "2026-12-11"])
        #expect(day(outcome) == Self.friday)
    }

    @Test func withoutADayThereIsNone() throws {
        #expect(try day(mail("Wyślę Tomkowi ofertę", [:])) == nil)
        // A day the writer gives and nobody said.
        #expect(try day(mail("Wyślę Tomkowi ofertę", ["due": "2026-12-11"])) == nil)
        #expect(try day(mail("Wyślę Tomkowi ofertę", ["date_phrase": "w piątek", "due": "2026-12-11"])) == nil)
    }

    @Test func aSuggestedDayIsNotNamed() throws {
        let outcome = try mail(
            "Wyślę Tomkowi ofertę do końca tygodnia", ["date_phrase": "do końca tygodnia", "due": "2026-12-11"])
        #expect(day(outcome) == nil)
    }

    @Test func aDayOfAnotherSentenceOrAnotherLineIsNotNamed() throws {
        let quote = "Wyślę Tomkowi ofertę"
        let phrase: [String: Any] = ["date_phrase": "w piątek", "due": "2026-12-11"]
        let sameLine = try mail(quote, phrase, lines: [(Fixture.marta, "\(quote). Ankietę zrobię w piątek.")])
        #expect(day(sameLine) == nil)
        let otherLine = try mail(
            quote, phrase, lines: [(Fixture.marta, "\(quote)."), (Fixture.marta, "Ankietę zrobię w piątek.")])
        #expect(day(otherLine) == nil)
    }

    @Test func aConditionAndATakenBackPromiseNameNone() throws {
        let quote = "Wyślę Tomkowi ofertę w piątek"
        let phrase: [String: Any] = ["date_phrase": "w piątek", "due": "2026-12-11"]
        let conditional = try mail(
            quote, phrase.merging(["condition": "jeśli przyjdzie cennik"]) { $1 },
            lines: [(Fixture.marta, "\(quote), jeśli przyjdzie cennik.")])
        #expect(conditional.actions.first?.content.flags.conditional == true)
        #expect(day(conditional) == nil)

        let taken = "Jednak nie wyślę tej oferty"
        let withdrawn = try mail(
            quote, phrase, lines: [(Fixture.marta, "\(quote)."), (Fixture.marta, "\(taken).")],
            withdrawals: [Fixture.withdrawal("mail", "Oferta", taken)])
        #expect(day(withdrawn) == nil)
    }

    /// Why the card does not show the day yet (`MeetingActionMapping.showsSpokenDay`): where the writer misreads the
    /// words, the guard finds the day in the quote and has nothing against it. Read right, the first two have none and
    /// the third has the later day or none.
    @Test func aDayTheWriterMisreadIsNamedAllTheSame() throws {
        let misread: [String: Any] = ["date_phrase": "piątku", "due": "2026-12-11"]
        #expect(try day(mail("Wyślę Tomkowi ofertę z piątku", misread)) == Self.friday)
        #expect(try day(mail("Wyślę Tomkowi ofertę z piątku", [:])) == nil)

        let negated: [String: Any] = ["date_phrase": "w piątek", "due": "2026-12-11"]
        #expect(try day(mail("Nie wyślę Tomkowi oferty w piątek", negated)) == Self.friday)

        let quote = "Wyślę Tomkowi ofertę w piątek"
        let lines: [(Int64?, String)] = [(Fixture.marta, "\(quote)."), (Fixture.marta, "Jednak w poniedziałek.")]
        #expect(try day(mail(quote, negated, lines: lines)) == Self.friday)
    }

    /// The day is beside the card: the fields, the readiness and the question are what they were without it.
    @Test func theCardIsTheSameButForTheDay() throws {
        let dated = try mail("Wyślę Tomkowi ofertę w piątek", ["date_phrase": "w piątek", "due": "2026-12-11"])
        let plain = try mail("Wyślę Tomkowi ofertę w piątek", [:])
        var content = try #require(dated.actions.first?.content)
        #expect(content.flags.spokenDay != nil)
        content.flags.spokenDay = nil
        #expect(content == plain.actions.first?.content)
    }

    @Test func otherKindsKeepTheirDayInTheirFieldOnly() throws {
        let line = "Zrobię raport w piątek"
        let task = Fixture.action(
            "task", "jira", line, title: "Raport", ["date_phrase": "w piątek", "assignee": "ja", "due": "2026-12-11"])
        let outcome = try Fixture.pipeline([(Fixture.marta, line + ".")]).detect([Fixture.answer([task])])
        #expect(outcome.actions.first?.due == .date(.day(year: 2026, month: 12, day: 11)))
        #expect(day(outcome) == nil)
    }

    @Test func theFlagIsStoredAndAnOlderRowReadsNone() throws {
        var flags = ActionFlags()
        flags.spokenDay = Self.friday
        let data = try JSONEncoder().encode(flags)
        #expect(try JSONDecoder().decode(ActionFlags.self, from: data) == flags)
        #expect(try JSONDecoder().decode(ActionFlags.self, from: Data("{}".utf8)).spokenDay == nil)
    }
}
