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

    /// The bounds are LIN-54's minima. A rule that starts to refuse good cards, or to empty their fields, ends here.
    @Test func goodAnswersStayGoodCards() throws {
        let report = try total(tempted: false)
        #expect(report.recall >= 0.82, "\(report.summary)")
        #expect(report.precision >= 0.93, "\(report.summary)")
        #expect(report.everyFieldRight >= 0.73, "\(report.summary)")
        #expect(report.trapCards <= 2, "\(report.summary)")
        #expect(report.attachmentPromises.isEmpty, "\(report.summary)")
        #expect(report.falselyDone.isEmpty, "\(report.summary)")
        #expect(report.readyOnWithdrawn == 0, "\(report.summary)")
        #expect(report.correctTakenBack == 0, "\(report.summary)")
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
