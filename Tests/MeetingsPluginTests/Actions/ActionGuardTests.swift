import LintelKit
import Testing

@testable import MeetingsPlugin

/// The guard tables of `scripts/actions-eval/test_actions_eval.py` (`GuardTests`), ported one test per Python case,
/// plus the rules step 1.3 adds: D1 (addresses only from the invite or typing), V5 (links only from the user's lines)
/// and the speaker role.
@Suite struct ActionGuardTests {
    private let meeting = ActionTestFixtures.sprint()

    private func day(_ year: Int, _ month: Int, _ day: Int) -> ActionDay {
        ActionDay(year: year, month: month, day: day)
    }

    private func action(
        quote: String = "założę ticket na eksport CSV z polskimi znakami", speaker: String = "Marta",
        title: String = "Eksport CSV z polskimi znakami", kind: ActionKind = .task, description: String = "",
        assignee: ActionPerson? = ActionPerson(name: "Ola"), to: [ActionPerson] = [],
        participants: [ActionPerson] = [], toEmails: [String] = [],
        date: ActionDay? = ActionDay(year: 2026, month: 11, day: 20), datePhrase: String? = "do piątku",
        time: String? = nil, condition: String? = nil, links: [String] = []
    ) -> ActionGuard.Proposal {
        ActionGuard.Proposal(
            kind: kind, quote: quote, speaker: speaker, title: title, description: description, assignee: assignee,
            to: to, participants: participants, toEmails: toEmails, date: date, datePhrase: datePhrase, time: time,
            condition: condition, links: links)
    }

    /// Python `GuardTests.test_a_correct_action_passes_unchanged`.
    @Test func aCorrectActionPassesUnchanged() {
        let (kept, report, findings) = ActionGuard(meeting: meeting).check([action()])
        #expect(kept.count == 1)
        #expect(findings == [[]])
        #expect(kept.first?.proposal.date == day(2026, 11, 20))
        #expect(report.kept == 1)
    }

    /// Python `GuardTests.test_a_quote_not_in_the_transcript_drops_the_action`.
    @Test func aQuoteNotInTheTranscriptDropsTheAction() {
        let (kept, report, _) = ActionGuard(meeting: meeting).check([
            action(quote: "założę ticket na migrację bazy")
        ])
        #expect(kept.isEmpty)
        #expect(report.droppedQuote == 1)
    }

    /// Python `GuardTests.test_quote_is_case_and_punctuation_blind_but_word_bounded`.
    @Test func quoteIsCaseAndPunctuationBlindButWordBounded() {
        let guardInstance = ActionGuard(meeting: meeting)
        #expect(guardInstance.locateQuote("Jasne, założę ticket na eksport CSV...") != nil)
        #expect(guardInstance.locateQuote("Marta: Zrobię nam retro ... o czternastej") != nil)
        #expect(guardInstance.locateQuote("asne, założę") == nil)
    }

    /// Python `GuardTests.test_speaker_is_taken_from_the_line`.
    @Test func speakerIsTakenFromTheLine() {
        let (kept, report, _) = ActionGuard(meeting: meeting).check([action(speaker: "Tomek")])
        #expect(kept.first?.proposal.speaker == "Marta")
        #expect(kept.first?.speaker.role == .self)
        #expect(report.speakerFixed == 1)
    }

    /// Python `GuardTests.test_invented_person_email_and_number`.
    @Test func inventedPersonEmailAndNumber() {
        let (kept, report, _) = ActionGuard(meeting: meeting).check([
            action(
                description: "Dotyczy 300 klientów.", assignee: ActionPerson(name: "Zbigniew"),
                toEmails: ["ola@firma.pl"])
        ])
        #expect(kept.first?.proposal.assignee == nil)
        #expect(kept.first?.proposal.description == "")
        #expect(kept.first?.proposal.toEmails == [])
        #expect((report.personRemoved, report.descriptionNumber, report.emailRemoved) == (1, 1, 1))
        let (dropped, droppedReport, _) = ActionGuard(meeting: meeting).check([
            action(title: "Eksport CSV dla 300 klientów")
        ])
        #expect(dropped.isEmpty)
        #expect(droppedReport.droppedTitleNumber == 1)
    }

    /// Python `GuardTests.test_dates`.
    @Test func dates() {
        let guardInstance = ActionGuard(meeting: meeting)
        let fixed = guardInstance.check([action(date: day(2026, 11, 21))])
        #expect(fixed.kept.first?.proposal.date == day(2026, 11, 20))
        #expect(fixed.report.dateFixed == 1)
        // Without a phrase the line says "do piątku" and "w poniedziałek": two readings, neither given, removed.
        let removed = guardInstance.check([action(date: day(2026, 11, 21), datePhrase: nil)])
        #expect(removed.kept.first?.proposal.date == nil)
        #expect(removed.report.dateRemoved == 1)
        let kept = guardInstance.check([action(datePhrase: nil)])
        #expect(kept.kept.first?.proposal.date == day(2026, 11, 20))
        let oneOnOne = ActionGuard(meeting: ActionTestFixtures.oneOnOne())
        let refactor = oneOnOne.check([
            ActionGuard.Proposal(
                kind: .task, quote: "Założę ticket na refaktor modułu płatności", speaker: "Ewa", title: "Refaktor",
                date: day(2026, 11, 30))
        ])
        #expect(refactor.kept.first?.proposal.date == nil)
        #expect(refactor.report.dateRemoved == 1)
    }

    /// Python `GuardTests.test_time`.
    @Test func time() {
        var retro = ActionGuard.Proposal(
            kind: .event, quote: "Zrobię nam retro w przyszły wtorek o czternastej", speaker: "Marta", title: "Retro",
            participants: [ActionPerson(name: "Tomek"), ActionPerson(name: "Ola")],
            date: day(2026, 11, 24), datePhrase: "w przyszły wtorek", time: "14:00")
        let guardInstance = ActionGuard(meeting: meeting)
        let kept = guardInstance.check([retro])
        #expect(kept.kept.first?.proposal.time == "14:00")
        #expect(kept.report.timeRemoved == 0)
        let agency = ActionGuard(meeting: ActionTestFixtures.longAgency())
        var pitch = ActionGuard.Proposal(
            kind: .event, quote: "umówię nas na prezentację dla Lavendo w czwartek o wpół do trzeciej",
            speaker: "Ja", title: "Prezentacja", date: day(2026, 11, 26), time: "14:30")
        #expect(agency.check([pitch]).kept.first?.proposal.time == "14:30")
        pitch.time = "15:30"
        #expect(agency.check([pitch]).kept.first?.proposal.time == nil)
        retro.time = "15:00"
        let missed = guardInstance.check([retro])
        #expect(missed.kept.first?.proposal.time == nil)
        #expect(missed.report.timeRemoved == 1)
    }

    /// D1: an address is kept only when it is the invite's guest; an address said in the meeting, by the user too,
    /// is never filled in.
    @Test func anAddressSaidByTheUserIsNotFilledIn() {
        var invited = meeting
        invited.inviteGuests = [ActionGuard.Guest(name: "Ola", address: "ola@firma.pl")]
        let fromInvite = ActionGuard(meeting: invited).check([action(toEmails: ["ola@firma.pl"])])
        #expect(fromInvite.kept.first?.proposal.toEmails == ["ola@firma.pl"])
        let spoken = ActionGuard(meeting: invited).check([action(toEmails: ["biuro@firma.pl"])])
        #expect(spoken.kept.first?.proposal.toEmails == [])
        #expect(spoken.report.emailRemoved == 1)
    }

    /// A person named in the transcript gets the guest's address when exactly one guest matches (D1).
    @Test func aGuestAddressIsMatchedByNameOnlyOnce() {
        var invited = meeting
        invited.inviteGuests = [
            ActionGuard.Guest(name: "Ola Kowalska", address: "ola@firma.pl"),
            ActionGuard.Guest(name: "Tomek", address: "tomek@firma.pl"),
        ]
        let unique = ActionGuard(meeting: invited).check([action(to: [ActionPerson(name: "Ola")])])
        #expect(unique.kept.first?.proposal.to.first?.address == "ola@firma.pl")
        let ambiguous = ActionGuard(meeting: invited).check([
            action(to: [ActionPerson(name: "Kowalska")])
        ])
        #expect(ambiguous.kept.first?.proposal.to.first?.address == nil)
    }

    /// V5: a link comes only from the user's own line, not from another speaker's words.
    @Test func aLinkSaidByAnotherSpeakerIsNotFilledIn() {
        let linksMeeting = ActionGuard.Meeting(
            date: day(2026, 11, 18),
            speakers: [
                ActionTestFixtures.speaker("marta", "Marta", isSelf: true, channel: .mic),
                ActionTestFixtures.speaker("ola", "Ola"),
            ],
            utterances: [
                ActionTestFixtures.utterance(1, "Marta", "wyślę raport, link https://firma.pl/raport"),
                ActionTestFixtures.utterance(2, "Ola", "to jest https://tajne.pl/dokument"),
            ])
        let result = ActionGuard(meeting: linksMeeting).check([
            ActionGuard.Proposal(
                kind: .mail, quote: "wyślę raport, link https://firma.pl/raport", speaker: "Marta", title: "Raport",
                links: ["https://firma.pl/raport", "https://tajne.pl/dokument"])
        ])
        #expect(result.kept.first?.proposal.links == ["https://firma.pl/raport"])
        #expect(result.report.linkRemoved == 1)
    }

    /// The speaker role: the user's own line, another resolved speaker, and an unsure line with its candidates.
    @Test func theSpeakerRoleFollowsTheLineAndTheChannel() {
        let own = ActionGuard(meeting: meeting).check([action()])
        #expect(own.kept.first?.speaker.role == .self)

        let other = ActionGuard(meeting: meeting).check([
            action(
                quote: "Ja wyślę mu maila z podsumowaniem po spotkaniu", speaker: "Marta", title: "Podsumowanie",
                kind: .mail, assignee: nil, date: nil, datePhrase: nil)
        ])
        #expect(other.kept.first?.speaker.role == .other)

        // channels mode: "Mówca 2" is a track that may hold several people, so the card must ask.
        let unsure = ActionGuard(meeting: ActionTestFixtures.longAgency()).check([
            ActionGuard.Proposal(
                kind: .task, quote: "ja wpiszę spotkanie z drukarnią na przyszły tydzień", speaker: "Mówca 4",
                title: "Spotkanie z drukarnią")
        ])
        #expect(unsure.kept.first?.speaker.role == .unsure)
        #expect(unsure.kept.first?.speaker.candidates.contains(where: \.isSelf) == true)
    }

    /// Spike §4.6: another speaker's own promise is their task, assigned to them, role `other`.
    @Test func anotherSpeakersOwnPromiseIsTheirTask() {
        let promised = ActionGuard.Meeting(
            date: day(2026, 11, 18),
            speakers: [
                ActionTestFixtures.speaker("marta", "Marta", isSelf: true, channel: .mic),
                ActionTestFixtures.speaker("natalia", "Natalia"),
            ],
            utterances: [
                ActionTestFixtures.utterance(1, "Marta", "Dobra, zaczynamy."),
                ActionTestFixtures.utterance(
                    2, "Natalia", "I ja przy okazji założę ticket na uzupełnienie dokumentacji tego endpointu."),
            ])
        let result = ActionGuard(meeting: promised).check([
            ActionGuard.Proposal(
                kind: .task, quote: "I ja przy okazji założę ticket na uzupełnienie dokumentacji tego endpointu",
                speaker: "Marta", title: "Uzupełnienie dokumentacji", assignee: ActionPerson(name: "Marta"))
        ])
        #expect(result.kept.first?.speaker.role == .other)
        #expect(result.kept.first?.proposal.assignee?.name == "Natalia")
    }

    /// Spike §4.7: a participant nobody named is removed; one who was named stays.
    @Test func aParticipantNobodyNamedIsRemoved() {
        let planning = ActionGuard.Meeting(
            date: day(2026, 11, 18),
            speakers: [ActionTestFixtures.speaker("marta", "Marta", isSelf: true, channel: .mic)],
            utterances: [
                ActionTestFixtures.utterance(1, "Marta", "Umówię spotkanie z Piotrem w przyszłym tygodniu."),
                ActionTestFixtures.utterance(2, "Marta", "Piotr potwierdzi termin."),
            ])
        let result = ActionGuard(meeting: planning).check([
            ActionGuard.Proposal(
                kind: .event, quote: "Umówię spotkanie z Piotrem w przyszłym tygodniu", speaker: "Marta",
                title: "Spotkanie", participants: [ActionPerson(name: "Piotr"), ActionPerson(name: "Adam")])
        ])
        #expect(result.kept.first?.proposal.participants.map(\.name) == ["Piotr"])
        #expect(result.report.personRemoved == 1)
    }

    /// Spike §4.8: a paraphrased quote and one merged from two lines are dropped, never repaired.
    @Test func paraphrasedQuotesAreDropped() {
        let guardInstance = ActionGuard(meeting: meeting)
        #expect(guardInstance.locateQuote("okej to zakładam ticket") == nil)
        #expect(guardInstance.locateQuote("za zakładam ticket") == nil)
        #expect(guardInstance.check([action(quote: "okej to zakładam ticket")]).kept.isEmpty)
    }

    /// Spike §4.3: a condition whose words are in the transcript stays; an invented one is flagged.
    @Test func aConditionMustBeQuoted() {
        let agency = ActionGuard(meeting: ActionTestFixtures.longAgency())
        let quoted = agency.check([
            ActionGuard.Proposal(
                kind: .task, quote: "jeśli testy w piątek nie przejdą to założę ticket na poprawki dla Weroniki",
                speaker: "Ja", title: "Poprawki", condition: "jeśli testy w piątek nie przejdą")
        ])
        #expect(quoted.kept.first?.proposal.condition == "jeśli testy w piątek nie przejdą")
        #expect(!quoted.findings[0].contains(.conditionUnquoted))
        let invented = agency.check([
            ActionGuard.Proposal(
                kind: .task, quote: "jeśli testy w piątek nie przejdą to założę ticket na poprawki dla Weroniki",
                speaker: "Ja", title: "Poprawki", condition: "jeśli zarząd zatwierdzi budżet")
        ])
        #expect(invented.findings[0].contains(.conditionUnquoted))
    }
}
