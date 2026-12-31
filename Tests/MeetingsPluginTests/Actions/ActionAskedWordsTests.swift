import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// The second quote of a card that asks whether its promise still holds: the words that took it back, or its
/// condition. Only words the guard found in the transcript, and only where it is clear which they are.
@Suite struct ActionAskedWordsTests {
    private typealias Fixture = PipelineFixtures

    private static let promise = "Wyślę ofertę w piątek."
    private static let back = "Jednak nie wyślę tej oferty."

    private func said(
        _ lines: [(Int64?, String)], _ actions: [[String: Any]], withdrawals: [[String: Any]] = []
    ) throws -> [ActionFlags.Said?] {
        try Fixture.pipeline(lines).detect([Fixture.answer(actions, withdrawals: withdrawals)])
            .actions.map(\.content.flags.said)
    }

    private func offer(_ more: [String: Any] = [:]) -> [String: Any] {
        Fixture.action("mail", "google", Self.promise, title: "Oferta", more)
    }

    @Test func aWithdrawalIsShownInTheTranscriptsOwnWords() throws {
        let cards = try said(
            [(Fixture.marta, Self.promise), (Fixture.marta, Self.back)], [offer()],
            // The writer's copy differs in its capitals; the card shows the transcript's.
            withdrawals: [Fixture.withdrawal("mail", "Oferta", "jednak nie wyślę tej oferty")])
        // Whether the guard takes the card back is its own rule: a card that stays has the words.
        for card in cards {
            #expect(card == ActionFlags.Said(words: "Jednak nie wyślę tej oferty", startMs: 10_000, speakerID: 1))
        }
    }

    @Test func wordsTheTranscriptDoesNotHaveAreNotShown() throws {
        let cards = try said(
            [(Fixture.marta, Self.promise), (Fixture.tomek, "Dobrze.")], [offer()],
            withdrawals: [Fixture.withdrawal("mail", "Oferta", "Tego nie będzie.")])
        #expect(cards == [nil])
    }

    @Test func ofTwoWithdrawalsOnlyTheOneThatNamesTheCardIsShown() throws {
        let lines: [(Int64?, String)] = [
            (Fixture.marta, Self.promise), (Fixture.tomek, "Z raportem też poczekajmy."),
            (Fixture.ola, "A to może nie teraz."),
        ]
        let neither = try said(
            lines, [offer()],
            withdrawals: [
                Fixture.withdrawal("task", "Raport", "Z raportem też poczekajmy."),
                Fixture.withdrawal("task", "Budżet", "A to może nie teraz."),
            ])
        #expect(neither == [nil], "nobody can tell which of the two it is")

        let named = try said(
            lines, [offer()],
            withdrawals: [
                Fixture.withdrawal("task", "Raport", "Z raportem też poczekajmy."),
                Fixture.withdrawal("task", "Oferta", "A to może nie teraz."),
            ])
        #expect(named == [ActionFlags.Said(words: "A to może nie teraz.", startMs: 20_000, speakerID: 3)])
    }

    @Test func aConditionIsShownWhereItWasSaid() throws {
        let cards = try said(
            [(Fixture.marta, "Wyślę ofertę w piątek, jeśli wszyscy będą.")],
            [offer(["condition": "jeśli wszyscy będą"])])
        #expect(cards == [ActionFlags.Said(words: "jeśli wszyscy będą", startMs: 0, speakerID: 1)])
    }

    @Test func aConditionSaidOnAnotherLineIsShownOnlyWhereThereIsOneSuchLine() throws {
        let once = try said(
            [(Fixture.marta, Self.promise), (Fixture.tomek, "Jeśli budżet przejdzie.")],
            [offer(["condition": "jeśli budżet przejdzie"])])
        #expect(once == [ActionFlags.Said(words: "Jeśli budżet przejdzie", startMs: 10_000, speakerID: 2)])

        let twice = try said(
            [
                (Fixture.marta, Self.promise), (Fixture.tomek, "Jeśli budżet przejdzie."),
                (Fixture.ola, "No, jeśli budżet przejdzie."),
            ],
            [offer(["condition": "jeśli budżet przejdzie"])])
        #expect(twice == [nil], "nobody can tell which of the two it is")
    }

    @Test func aConditionInTheWritersOwnWordsIsNotShown() throws {
        let cards = try said(
            [(Fixture.marta, Self.promise)], [offer(["condition": "gdy klient zapłaci zaliczkę"])])
        #expect(cards == [nil])
    }

    @Test func aCardThatAsksNothingHasNoSecondQuote() throws {
        #expect(try said([(Fixture.marta, Self.promise)], [offer()]) == [nil])
    }

    @Test func aRowStoredBeforeHasNone() throws {
        let flags = try JSONDecoder().decode(ActionFlags.self, from: Data(#"{"withdrawalReported":true}"#.utf8))
        #expect(flags.said == nil && flags.withdrawalReported)
    }
}

/// Whom a card leaves out is named by the words of their name the meeting has, and by no other.
@Suite struct ActionLeftOutNameTests {
    private typealias Fixture = PipelineFixtures

    private func leftOut(_ line: String, to: [String]) throws -> [[String]?] {
        try Fixture.pipeline([(Fixture.marta, line)])
            .detect([Fixture.answer([Fixture.action("mail", "google", line, title: "Oferta", ["to": to])])])
            .actions.map(\.content.flags.leftOut)
    }

    @Test func aNameSaidInPartIsGivenByThatPart() throws {
        #expect(try leftOut("Wyślę Kasi ofertę.", to: ["Kasia Zmyślona"]) == [["Kasia"]])
    }

    @Test func aNameNobodySaidIsNotShown() throws {
        #expect(try leftOut("Wyślę ofertę w piątek.", to: ["Zdzisław Zmyślony"]) == [nil])
    }

    @Test func whoIsOnTheCardIsNotNamedAsLeftOut() throws {
        #expect(try leftOut("Wyślę Tomkowi ofertę.", to: ["Tomek", "Tomek Zmyślony"]) == [nil])
    }

    @Test func aCardThatLeftNobodyOutNamesNobody() throws {
        #expect(try leftOut("Wyślę Tomkowi ofertę.", to: ["Tomek"]) == [nil])
    }
}
