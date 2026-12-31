import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// The spike corpus (`scripts/actions-eval/corpus`) through the app's parser, guard and merger, on answers written by
/// hand from the gold. It pins what the rules do with a good answer and with another person's promises; it says nothing
/// about a model.
@Suite(.ownThread) struct ActionsRegressionTests {
    private typealias Cards = [String: [[String: Any]]]

    private let meetings: [ActionsEval.Meeting]
    private let answers: [String: [String: Any]]
    private let temptations: Cards

    init() throws {
        meetings = try ActionsEval.meetings(in: "corpus")
        answers = try #require(try Self.fixture("corpus-reference-answers") as? [String: [String: Any]])
        temptations = try #require(try Self.fixture("corpus-temptations") as? Cards)
    }

    private static func fixture(_ name: String) throws -> Any {
        let folder = try #require(Bundle.module.url(forResource: "Fixtures/actions", withExtension: nil))
        return try JSONSerialization.jsonObject(with: try Data(contentsOf: folder.appending(path: "\(name).json")))
    }

    private func total(tempted: Bool) throws -> ActionsEval.Report {
        var total = ActionsEval.Report()
        for meeting in meetings {
            let answer = try #require(answers[meeting.id], "\(meeting.id)")
            var cards = try #require(answer["actions"] as? [[String: Any]])
            if tempted { cards += temptations[meeting.id] ?? [] }
            let withdrawals = try #require(answer["withdrawals"] as? [[String: Any]])
            total.add(
                try ActionsEval.grade(meeting, answer: PipelineFixtures.answer(cards, withdrawals: withdrawals)))
        }
        return total
    }

    @Test func theCorpusIsWhole() {
        #expect(meetings.count == 16)
        #expect(Set(answers.keys) == Set(meetings.map(\.id)))
        #expect(Set(temptations.keys).isSubset(of: Set(meetings.map(\.id))))
    }

    /// Today's values, so that a rule that starts to refuse a good card or to empty a field ends here; LIN-54's minima
    /// (recall 0.82, precision 0.93, every field 0.73, two trap cards) are far below them. A day said on another line
    /// than its promise (a task's: in another sentence) is only suggested, which the grade takes as no day.
    @Test func goodAnswersStayGoodCards() throws {
        let report = try total(tempted: false)
        #expect(report.gold == 40, "\(report.summary)")
        #expect(report.cards == 40, "\(report.summary)")
        #expect(report.matched == 40, "\(report.summary)")
        #expect(report.allFieldsRight == 31, "\(report.summary)")
        #expect(report.wrongReady.isEmpty, "\(report.summary)")
        #expect(report.trapCards == 0, "\(report.summary)")
        #expect(report.attachmentPromises.isEmpty, "\(report.summary)")
        #expect(report.falselyDone.isEmpty, "\(report.summary)")
        #expect(report.readyOnWithdrawn == 0, "\(report.summary)")
        #expect(report.correctTakenBack == 0, "\(report.summary)")
    }

    /// The day a mail's card names beside its form (LIN-124) is no question and makes no card ready or not: how many
    /// cards of the saved answers are ready and how many ask is what it was before it. The four events with nobody on
    /// them ask who they are with since then, and asked something else before. One event whose quote names two people
    /// ("with Nora and Tim") asks about them since decision 200, and so do two ready events with two guests in the field.
    @Test func theReadyCardsAndTheQuestionsAreAsBefore() throws {
        var ready = 0
        var asking = 0
        var whom = 0
        for meeting in meetings {
            let answer = try #require(answers[meeting.id], "\(meeting.id)")
            let cards = try #require(answer["actions"] as? [[String: Any]]) + (temptations[meeting.id] ?? [])
            let withdrawals = try #require(answer["withdrawals"] as? [[String: Any]])
            let outcome = try meeting.pipeline.detect([PipelineFixtures.answer(cards, withdrawals: withdrawals)])
            ready += outcome.actions.filter(ActionsEval.isReady).count
            asking += outcome.actions.filter { !ActionsEval.isReady($0) }.count
            whom +=
                outcome.actions.filter {
                    MeetingActionMapping.asksGuests(flags: $0.content.flags, fields: $0.content.fields)
                }.count
        }
        #expect(ready == 18, "ready \(ready)")
        #expect(asking == 24, "asking \(asking)")
        #expect(whom == 4, "whom \(whom)")
    }

    /// Another person's promise to send or arrange never becomes a card that is ready. In the two rooms whose other
    /// voices have no name, nobody is certainly another person, so those two cards come through and ask.
    @Test func anothersPromiseIsNeverAReadyCard() throws {
        let without = try total(tempted: false)
        let with = try total(tempted: true)
        #expect(with.cards == without.cards + 2, "\(with.summary)")
        #expect(with.traps == ["other_speaker": 2], "\(with.summary)")
        #expect(with.wrongReady == without.wrongReady, "\(with.summary)")
    }
}
