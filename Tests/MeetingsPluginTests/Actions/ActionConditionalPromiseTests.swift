import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// A card of a promise with a condition asks whether it still holds, wherever the condition was said (LIN-54). No name
/// or sentence is real.
@Suite(.ownThread) struct ActionConditionalPromiseTests {
    private typealias Fixture = PipelineFixtures

    private func detect(_ lines: [String], _ actions: [[String: Any]], withdrawals: [[String: Any]] = []) throws
        -> ActionsPipeline.Outcome
    {
        try Fixture.pipeline(lines.map { (Fixture.marta, $0 + ".") })
            .detect([Fixture.answer(actions, withdrawals: withdrawals)])
    }

    private func task(_ quote: String, condition: String? = nil) -> [String: Any] {
        var more: [String: Any] = ["assignee": "Marta"]
        more["condition"] = condition
        return Fixture.action("task", "jira", quote, title: "Oferta", more)
    }

    private func expectAsks(_ outcome: ActionsPipeline.Outcome) throws {
        let card = try #require(outcome.actions.first)
        #expect(outcome.actions.count == 1)
        #expect(card.content.readiness == .needsYou)
        #expect(card.content.flags.conditional)
        #expect(card.content.flags.withdrawalReported)
        #expect(card.content.flags.asksForCondition)
        #expect(!card.content.flags.asksBesides)
    }

    @Test(arguments: [
        ("Jeśli budżet przejdzie, wyślę ofertę", "Jeśli budżet przejdzie"),
        ("If the budget passes, I'll send the offer", "If the budget passes"),
        ("Wyślę ofertę, ale poczekam, aż dział prawny odpisze", "poczekam, aż dział prawny odpisze"),
        ("I'll send the offer, but I'll wait until legal writes back", "I'll wait until legal writes back"),
    ])
    func aConditionOfTheQuoteAsks(_ promise: String, _ words: String) throws {
        try expectAsks(try detect([promise], [task(promise, condition: words)]))
    }

    @Test(arguments: [
        ("Jeśli zarząd się zgodzi, to działamy", "Wyślę ofertę do klienta", "Jeśli zarząd się zgodzi"),
        ("If the board agrees, we go ahead", "I'll send the offer to the client", "If the board agrees"),
    ])
    func aConditionOnTheLineBeforeOrAfterAsks(_ condition: String, _ promise: String, _ words: String) throws {
        try expectAsks(try detect([condition, promise], [task(promise, condition: words)]))
        try expectAsks(try detect([promise, condition], [task(promise, condition: words)]))
    }

    /// The words are not in the transcript.
    @Test(arguments: [
        ("Wyślę ofertę do klienta", "po głosowaniu rady"), ("I'll send the offer to the client", "after the vote"),
    ])
    func aConditionWhoseWordsAreNotFoundAsks(_ promise: String, _ words: String) throws {
        try expectAsks(try detect([promise], [task(promise, condition: words)]))
    }

    @Test(arguments: [
        ("Jeśli budżet przejdzie, wyślę ofertę", "Tak, wyślę tę ofertę", "Jeśli budżet przejdzie"),
        ("If the budget passes, I'll send the offer", "Yes, I'll send that offer", "If the budget passes"),
    ])
    func aConditionOfAnEarlierMentionAsks(_ first: String, _ second: String, _ words: String) throws {
        try expectAsks(try detect([first, "Dobrze", second], [task(first, condition: words), task(second)]))
    }

    @Test func aPromiseWithoutAConditionStaysReady() throws {
        let promise = "Wyślę ofertę do klienta"
        let card = try #require(try detect([promise], [task(promise)]).actions.first)
        #expect(card.content.readiness == .ready)
        #expect(!card.content.flags.withdrawalReported && !card.content.flags.asksForCondition)
    }

    /// Beside a reported withdrawal the reason is the withdrawal: a card that spoke of the condition would hide it.
    @Test func aReportedWithdrawalWinsAsTheReason() throws {
        let promise = "Jeśli budżet przejdzie, wyślę ofertę"
        let outcome = try detect(
            [promise], [task(promise, condition: "Jeśli budżet przejdzie")],
            withdrawals: [Fixture.withdrawal("task", "Oferta", "tego nikt nie powiedział")])
        let card = try #require(outcome.actions.first)
        #expect(card.content.flags.conditional && card.content.flags.withdrawalReported)
        #expect(!card.content.flags.asksForCondition)
        #expect(outcome.questions[0] == .withdrawalReported)
    }

    /// What takes a withdrawal's question off a card leaves the condition's: it is read from the card.
    @Test func takingTheWithdrawalsQuestionOffLeavesTheConditions() throws {
        let quote = "If the budget passes, I'll send the offer."
        let meeting = ActionGuard.Meeting(
            date: try #require(ActionDay(year: 2026, month: 11, day: 9)),
            speakers: [ActionTestFixtures.speaker("freya", "Freya", isSelf: true, channel: .mic)],
            utterances: [ActionTestFixtures.utterance(1, "Freya", quote)])
        var proposal = ActionGuard.Proposal(kind: .task, quote: quote, speaker: "Freya", title: "Offer")
        proposal.condition = "If the budget passes"
        proposal.assignee = ActionPerson(name: "Freya")
        proposal.target = ConnectorID(rawValue: "jira")
        var card = try #require(ActionGuard(meeting: meeting).check([proposal]).kept.first)
        card.proposal.question = nil
        var content = try #require(ActionCardContent.content(of: card, timeZone: .gmt))
        #expect(content.readiness == .needsYou)
        #expect(content.flags.withdrawalReported && content.flags.asksForCondition && !content.flags.asksBesides)
        // Something else that could not be read is not answered by "Still Holds".
        card.proposal.unreadable.insert(.title)
        content = try #require(ActionCardContent.content(of: card, timeZone: .gmt))
        #expect(content.flags.asksBesides)
    }
}
