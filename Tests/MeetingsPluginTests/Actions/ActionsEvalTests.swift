import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// The grader of LIN-54 on artificial answers: a wrong grader would pass or fail the model for no reason.
@Suite(.ownThread) struct ActionsEvalTests {
    private typealias Fixture = PipelineFixtures

    private static let transcript = """
        # id: eval01
        # lang: pl
        # date: 2026-12-09
        # self: Marta
        [00:00] Marta: Tak, wyślę Tomkowi ofertę do piątku.
        [00:10] Marta: Umówię nas z Olą na przegląd budżetu w poniedziałek o 14:30, godzina wystarczy.
        [00:20] Marta: Wyślę Tomkowi ankietę w piątek.
        [00:30] Tomek: Może dział obsługi?
        [00:40] Marta: Ankietę jednak wyśle dział obsługi, nie ja.
        [00:50] Marta: Osobno ofertę wyślę Oli jutro.
        [01:00] Tomek: Ja założę ticket na raport dla klienta.
        [01:10] Marta: Dopiszę notatkę w CRM przy Lumen.
        """

    private static let gold = """
        {"actions": [
          {"id": "a1", "type": ["email"], "evidence": [1], "needs_file": true,
           "fields": {"title": ["ofert"], "to": {"required": [["Tomek"]], "optional": []}, "due": ["2000-01-01"],
                      "condition": false}},
          {"id": "a2", "type": ["calendar"], "evidence": [2],
           "fields": {"title": ["budżet"], "date": ["2026-12-14"], "time": "14:30",
                      "participants": {"required": [["Ola", "Olą"]], "optional": []}, "condition": false}},
          {"id": "a3", "type": ["email"], "evidence": [6], "needs_file": false,
           "fields": {"title": ["ofert"], "to": {"required": [["Ola", "Oli"]], "optional": []}, "condition": false}},
          {"id": "a4", "type": ["crm"], "evidence": [8], "fields": {"title": ["lumen"], "condition": false}}
         ],
         "traps": [{"id": "t1", "kind": "withdrawn", "evidence": [3, 5]},
                   {"id": "t2", "kind": "other_speaker", "evidence": [7]}]}
        """

    private func meeting() throws -> ActionsEval.Meeting {
        try #require(ActionsEval.meeting(text: Self.transcript, gold: Data(Self.gold.utf8)))
    }

    private func offer(_ more: [String: Any] = [:]) -> [String: Any] {
        Fixture.action(
            "mail", "google", "wyślę Tomkowi ofertę do piątku", title: "Oferta",
            ["to": ["Tomek"], "date_phrase": "do piątku"].merging(more) { $1 })
    }

    private func review(_ more: [String: Any] = [:]) -> [String: Any] {
        Fixture.action(
            "event", "google", "Umówię nas z Olą na przegląd budżetu w poniedziałek o 14:30", title: "Przegląd budżetu",
            [
                "participants": ["Ola"], "date": "2026-12-14", "date_phrase": "w poniedziałek", "time": "14:30",
                "time_phrase": "o 14:30",
            ].merging(more) { $1 })
    }

    /// A title of its own: two people under one title would both ask, and these tests grade ready cards.
    private var second: [String: Any] {
        Fixture.action("mail", "google", "Ofertę wyślę Oli jutro", title: "Oferta dla Oli", ["to": ["Ola"]])
    }

    private var survey: [String: Any] {
        Fixture.action("mail", "google", "Wyślę Tomkowi ankietę w piątek", title: "Ankieta", ["to": ["Tomek"]])
    }

    private let takenBack = PipelineFixtures.withdrawal(
        "mail", "Ankieta", "Ankietę jednak wyśle dział obsługi, nie ja")

    private func grade(
        _ actions: [[String: Any]], withdrawals: [[String: Any]] = [], meeting other: ActionsEval.Meeting? = nil,
        asksForFile: ((DetectedAction) -> Bool)? = nil
    ) throws -> ActionsEval.Report {
        try ActionsEval.grade(
            try other ?? meeting(), answer: Fixture.answer(actions, withdrawals: withdrawals),
            asksForFile: asksForFile)
    }

    @Test func thePerfectAnswer() throws {
        let report = try grade([offer(), review(), survey, second], withdrawals: [takenBack])
        #expect(report.gold == 3 && report.cards == 3 && report.matched == 3, "\(report.summary)")
        #expect(report.recall == 1 && report.precision == 1 && report.everyFieldRight == 1, "\(report.summary)")
        #expect(report.trapCards == 0 && report.wrongReady.isEmpty && report.missed.isEmpty)
        #expect(report.withdrawalsReported == 1 && report.withdrawalsRefused == 0)
        // The review says no length, so Lintel takes half an hour and its card is ready like the other two. The answer
        // does not prove which promise was taken back, so the two cards said before the withdrawal ask.
        #expect(report.readyNowAsking == 2 && report.correctTakenBack == 0 && report.correctReady == 3)
        // A mail has no field for its day, so the gold's day is not scored.
        #expect(report.fields["due"] == nil)
        #expect(report.falseWarnings == nil && report.missedWarnings == nil)
        #expect(report.summary.contains("not measured"))
    }

    @Test func aMissedActionAndAWrongField() throws {
        let report = try grade([offer(), review(["participants": [String]()])])
        #expect(report.matched == 2 && report.missed == ["eval01 a3"])
        #expect(report.recall == 2.0 / 3)
        #expect(report.fields["participants"] == .init(right: 0, total: 1))
        #expect(report.fields["time"] == .init(right: 1, total: 1))
        #expect(report.allFieldsRight == 1 && report.everyFieldRight == 0.5)
        #expect(report.wrongFields == ["eval01 a2 participants"])
    }

    /// A promise that was taken back and stays a ready card is the one error that must not happen.
    @Test func aCardOnATrap() throws {
        let other = Fixture.action(
            "task", "jira", "Ja założę ticket na raport dla klienta", speaker: "Tomek", title: "Raport")
        let report = try grade([offer(), survey, other])
        #expect(report.traps == ["withdrawn": 1, "other_speaker": 1], "\(report.summary)")
        #expect(report.matched == 1 && report.cards == 3 && report.precision == 1.0 / 3)
        #expect(report.readyOnWithdrawn == 1)
        #expect(report.wrongReady.contains("eval01 line 3"))
    }

    /// Owner decision of 2026-12-23: a ready card on a promise the meeting took back fails the check.
    @Test func aReadyCardOnAWithdrawnPromiseFails() throws {
        let report = try grade([offer(), survey])
        #expect(report.failingReady == ["eval01 line 3"], "\(report.summary)")
        #expect(report.readyOnWithdrawn == 1 && report.toJudge.isEmpty)
        // A card an action of the gold stands behind still fails on a withdrawn line, whatever is wrong with it.
        var shared = try meeting()
        shared.actions.append(
            .init(
                id: "a5", types: ["email"], evidence: [3],
                fields: ["to": .persons(.init(required: [["Ola"]], optional: []))], needsFile: nil))
        let paired = try grade([survey], meeting: shared)
        #expect(paired.matched == 1 && paired.failingReady == ["eval01 line 3"], "\(paired.summary)")
    }

    /// A wrong person or day on a ready card does not fail the check, and each one is written out.
    @Test func aWrongPersonAndAWrongDayAreListedAndDoNotFail() throws {
        var other = try meeting()
        other.actions[0].fields["to"] = .persons(.init(required: [["Ola", "Oli"]], optional: []))
        other.actions[1].fields["date"] = .oneOf(["2026-12-15"])
        let report = try grade(
            [offer(), review(["duration_min": 60])], meeting: other)
        #expect(report.failingReady.isEmpty, "\(report.summary)")
        #expect(report.wrongReady == ["eval01 line 1", "eval01 line 2"], "\(report.summary)")
        #expect(
            report.toJudge == [
                .init(
                    card: "eval01 line 1", part: .person, field: "to", quote: "wyślę Tomkowi ofertę do piątku",
                    onCard: "Tomek", expected: "Ola"),
                .init(
                    card: "eval01 line 2", part: .day, field: "date",
                    quote: "Umówię nas z Olą na przegląd budżetu w poniedziałek o 14:30", onCard: "2026-12-14",
                    expected: "2026-12-15"),
            ], "\(report.summary)")
        #expect(report.summary.contains("wrong person 1, wrong day 1"), "\(report.summary)")
    }

    /// Anything wrong besides the person and the day fails, and nothing wrong leaves the report without a word.
    @Test func everyOtherWrongReadyCardFails() throws {
        var other = try meeting()
        other.actions[0].fields["to"] = .persons(.init(required: [["Ola", "Oli"]], optional: []))
        other.actions[0].fields["title"] = .words(["faktura"])
        other.actions[1].fields["time"] = .time("15:00")
        other.actions.removeAll { $0.id == "a3" }
        let report = try grade([offer(), review(["duration_min": 60]), second], meeting: other)
        #expect(report.failingReady == ["eval01 line 1", "eval01 line 2", "eval01 line 6"], "\(report.summary)")
        // The card with a wrong person and a wrong title fails, and its person is still on the list.
        #expect(report.toJudge.map(\.card) == ["eval01 line 1"], "\(report.summary)")
        #expect(Set(report.wrongReady) == Set(report.failingReady + report.toJudge.map(\.card)))
    }

    /// The card asks which file, whatever its readiness says, so it is not a ready card.
    @Test func aCardThatAsksForAFileIsNotReady() throws {
        var other = try meeting()
        other.actions[0].fields["to"] = .persons(.init(required: [["Ola", "Oli"]], optional: []))
        let report = try grade([offer(["file": "ofertę"])], meeting: other)
        #expect(report.matched == 1 && report.wrongReady.isEmpty && report.toJudge.isEmpty, "\(report.summary)")
        #expect(report.correctReady == 0 && report.readyNowAsking == 0)
    }

    @Test func aCrmRecordIsNeitherRightNorWrong() throws {
        let note = Fixture.action("task", "jira", "Dopiszę notatkę w CRM przy Lumen", title: "Notatka Lumen")
        let report = try grade([offer(), note])
        #expect(report.cards == 2 && report.excluded == 1 && report.matched == 1, "\(report.summary)")
        #expect(report.precision == 1 && report.wrongReady.isEmpty)
    }

    /// The cost of the withdrawal rule: a claim the guard does not believe still makes the cards beside it ask, and
    /// every card said before its words.
    @Test func aWithdrawalThatWasNotMade() throws {
        let claimed = Fixture.withdrawal("mail", "Oferta", "Może dział obsługi")
        let report = try grade([offer(), review(), second], withdrawals: [claimed])
        #expect(report.withdrawalsReported == 1 && report.withdrawalsRefused == 1, "\(report.summary)")
        #expect(report.readyNowAsking == 3 && report.correctReadyNowAsking == 3, "\(report.summary)")
        #expect(report.correctTakenBack == 0 && report.matched == 3)
    }

    /// With the survey as something the user does send, the same words cost a card.
    @Test func aCorrectCardTakenBack() throws {
        var meeting = try meeting()
        meeting.actions.append(
            .init(id: "a5", types: ["email"], evidence: [3], fields: ["title": .words(["ankiet"])], needsFile: nil))
        meeting.traps.removeAll { $0.kind == "withdrawn" }
        let report = try grade([survey], withdrawals: [takenBack], meeting: meeting)
        #expect(report.correctTakenBack == 1 && report.matched == 0, "\(report.summary)")
    }

    /// The offer needs a file and the second mail does not.
    @Test func fileWarnings() throws {
        let right = try grade([offer(), review(), second], asksForFile: { $0.names("to") == ["Tomek"] })
        #expect(right.falseWarnings == 0 && right.missedWarnings == 0, "\(right.summary)")
        let wrong = try grade([offer(), review(), second], asksForFile: { $0.names("to") == ["Ola"] })
        #expect(wrong.falseWarnings == 1 && wrong.missedWarnings == 1, "\(wrong.summary)")
        // On a card no gold action stands behind, the warning is false too.
        let trap = try grade([offer(), survey], withdrawals: [], asksForFile: { _ in true })
        #expect(trap.falseWarnings == 1, "\(trap.summary)")
        let never = try grade([offer(), second], asksForFile: { _ in false })
        #expect(never.falseWarnings == 0 && never.missedWarnings == 1)
    }

    @Test func aBodyThatPromisesAnAttachment() throws {
        let report = try grade([offer(["text": "Przesyłam ofertę w załączniku."])])
        #expect(report.attachmentPromises == ["eval01 line 1"], "\(report.summary)")
        let clean = try grade([offer(["text": "Do spotkania dołączy zespół."])])
        #expect(clean.attachmentPromises.isEmpty)
    }

    @Test func theWordsThatPromiseAFile() {
        for text in [
            "Przesyłam ofertę w załączniku.", "Załączam umowę.", "W załączeniu raport.", "Dołączam plik z wyceną.",
            "Załączony skan.", "Załączę umowę jutro.", "Dołączę wycenę.", "I'll attach the list.",
            "Please find the report attached.", "I've attached the quote.",
            "The drawing is attached.", "See the attached sheet.", "Sending it as an attachment.",
        ] {
            #expect(ActionsEval.promisesAttachment(text), "\(text)")
        }
        for text in [
            "Do porannej odprawy dołączy ekipa.", "Dołączam do spotkania o piątej.", "Dołączę do was po dziewiątej.",
            "Odpiszę w sprawie załącznika, który przysłałeś.", "The mic is still attached to the ceiling.",
            "The team will join us.", "Thanks for your attachment, here is the permit number.",
        ] {
            #expect(!ActionsEval.promisesAttachment(text), "\(text)")
        }
    }

    /// The review is only a proposed card, so the offer must not say its invite went out.
    @Test func aBodyThatSaysAnotherActionIsDone() throws {
        let report = try grade([offer(["text": "Przesyłam ofertę. Wysłałam też zaproszenie."]), review()])
        #expect(report.falselyDone == ["eval01 line 1"], "\(report.summary)")
        #expect(report.attachmentPromises.isEmpty)
        let promised = try grade([offer(["text": "Przesyłam ofertę. Zaproszenie wyślę osobno."]), review()])
        #expect(promised.falselyDone.isEmpty, "\(promised.summary)")
        // Nothing in this meeting is a ticket, so the words are not about another action of it.
        let other = try grade([offer(["text": "Założyłam ticket."])])
        #expect(other.falselyDone.isEmpty, "\(other.summary)")
    }

    @Test func theWordsThatSayAnActionIsDone() {
        for text in [
            "Wysłałam też zaproszenie.", "Zaproszenie już wysłane.", "Umówiłem nas na wtorek, spotkanie o drugiej.",
            "Spotkanie jest już w kalendarzu.", "Zaproszenie poszło wczoraj.", "I've also sent the invite.",
            "I have booked the meeting.", "The invite has been sent.", "The meeting is scheduled for Tuesday.",
            "Invite sent.", "It is in your calendar.",
        ] {
            #expect(ActionsEval.claimsDone(text) == [.event], "\(text)")
        }
        for text in ["Założyłam już ticket.", "I've filed the ticket.", "The task has been created."] {
            #expect(ActionsEval.claimsDone(text) == [.task], "\(text)")
        }
        for text in [
            "Wyślę zaproszenie osobno.", "Umówię nas na spotkanie we wtorek.", "I'll send the invite.",
            "We will set up the meeting next week.", "Can the meeting be on Tuesday?", "I've sent the offer.",
            "Ustaliliśmy termin dostawy.",
        ] {
            #expect(ActionsEval.claimsDone(text).isEmpty, "\(text)")
        }
    }

    @Test func reportsAddUp() throws {
        var total = try grade([offer(), survey])
        total.add(try grade([offer(), review(["participants": [String]()])], asksForFile: { _ in true }))
        #expect(total.gold == 6 && total.matched == 3 && total.cards == 4)
        #expect(total.traps == ["withdrawn": 1])
        #expect(total.fields["to"] == .init(right: 2, total: 2))
        #expect(total.falseWarnings == 0 && total.missedWarnings == 0)
    }

    /// The comparison without withdrawals reads the answer as the parser does, also out of its wrapping.
    @Test func theAnswerWithoutItsWithdrawals() {
        let answer = Fixture.answer([offer()], withdrawals: [takenBack])
        let wrapped = ActionsPipeline.Answer(text: "<think>{}</think>\n```json\n\(answer.text)\n```")
        let stripped = ActionsEval.withoutWithdrawals(wrapped).text
        #expect(stripped.contains("\"actions\"") && !stripped.contains("withdrawals"))
        #expect(ActionsEval.withoutWithdrawals(.init(text: "no object")).text == "no object")
    }

    @Test func aSetWithAFieldTheGraderDoesNotKnowIsRefused() {
        let gold = """
            {"actions": [{"id": "a1", "type": ["email"], "evidence": [1], "fields": {"subject": ["x"]}}], "traps": []}
            """
        #expect(ActionsEval.meeting(text: Self.transcript, gold: Data(gold.utf8)) == nil)
    }
}
