import LintelKit
import Testing

@testable import MeetingsPlugin

/// The merger cases of the spike (§4.4–4.5) and the rules of spec "Detection guard" rule 7: one action per
/// (kind, owner, normalised title), the latest phrase wins, and a later withdrawal removes it.
@Suite struct ActionMergerTests {
    private func day(_ year: Int, _ month: Int, _ day: Int) -> ActionDay {
        ActionDay(year: year, month: month, day: day)
    }

    private func guarded(
        _ quote: String, speaker: String = "Marta", title: String, line: Int, kind: ActionKind = .mail,
        date: ActionDay? = nil, assignee: String? = nil, to: [ActionPerson] = []
    ) -> ActionGuard.Guarded {
        ActionGuard.Guarded(
            proposal: ActionGuard.Proposal(
                kind: kind, quote: quote, speaker: speaker, title: title,
                assignee: assignee.map { ActionPerson(name: $0) }, to: to, date: date, sourceIndex: line),
            speaker: ActionSpeaker(name: speaker, role: .self), utterance: line)
    }

    /// Spike §4.4: a promise taken back two minutes later is removed.
    @Test func aWithdrawnPromiseIsRemoved() {
        let promise = guarded(
            "ankietę wyślę do wszystkich klientów w przyszłym tygodniu", title: "Ankieta", line: 10,
            date: day(2026, 11, 27))
        let withdrawal = ActionMerger.Withdrawal(kind: .mail, owner: "Marta", title: "Ankieta", sourceIndex: 14)
        #expect(ActionMerger.merge([promise], withdrawing: [withdrawal]).isEmpty)
    }

    /// A withdrawal older than the latest promise does not remove it: the promise was made again afterwards.
    @Test func anOlderWithdrawalDoesNotRemoveALaterPromise() {
        let promise = guarded(
            "wyślę ankietę w przyszłym tygodniu", title: "Ankieta", line: 10, date: day(2026, 11, 27))
        let oldWithdrawal = ActionMerger.Withdrawal(kind: .mail, owner: "Marta", title: "Ankieta", sourceIndex: 4)
        #expect(ActionMerger.merge([promise], withdrawing: [oldWithdrawal]).count == 1)
    }

    /// Spike §4.5: the same promise with a later day keeps one card with the later day.
    @Test func aLaterDayReplacesTheEarlierOne() {
        let monday = guarded(
            "dobra wyślę Beacie roadmapę w poniedziałek", title: "Roadmapa", line: 5, date: day(2026, 11, 23))
        let tuesday = guarded(
            "aha to wyślę jej roadmapę we wtorek jak wróci", title: "Roadmapa", line: 12, date: day(2026, 11, 24))
        let merged = ActionMerger.merge([monday, tuesday])
        #expect(merged.count == 1)
        #expect(merged.first?.proposal.date == day(2026, 11, 24))
        #expect(merged.first?.proposal.quote == "aha to wyślę jej roadmapę we wtorek jak wróci")
        #expect(merged.first?.utterance == 12)
    }

    /// Spike §4.5: a reassignment keeps one ticket and the latest assignee.
    @Test func aReassignmentKeepsTheLatestAssignee() {
        let first = guarded(
            "ticket na eksport dam Kubie", title: "Eksport", line: 4, kind: .task, assignee: "Kuba")
        let second = guarded(
            "ticket na eksport dam Uli", title: "Eksport", line: 9, kind: .task, assignee: "Ula")
        let merged = ActionMerger.merge([first, second])
        #expect(merged.count == 1)
        #expect(merged.first?.proposal.assignee?.name == "Ula")
    }

    /// A later mention without a date keeps the deadline an earlier one named.
    @Test func aLaterMentionKeepsAnEarlierDeadline() {
        let dated = guarded(
            "wyślę roadmapę do piątku", title: "Roadmapa", line: 5, date: day(2026, 11, 20))
        let restated = guarded("wyślę roadmapę do biura", title: "Roadmapa", line: 12)
        let merged = ActionMerger.merge([dated, restated])
        #expect(merged.count == 1)
        #expect(merged.first?.proposal.date == day(2026, 11, 20))
        #expect(merged.first?.utterance == 12)
    }

    /// Different titles, kinds or owners are different actions.
    @Test func differentTasksStayApart() {
        let first = guarded("wyślę roadmapę", title: "Roadmapa", line: 5)
        let second = guarded("wyślę podsumowanie", title: "Podsumowanie", line: 9)
        let third = guarded("wyślę roadmapę", speaker: "Ola", title: "Roadmapa", line: 12)
        #expect(ActionMerger.merge([first, second, third]).count == 3)
    }
}
