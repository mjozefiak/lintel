import LintelKit
import Testing

@testable import MeetingsPlugin

/// The error examples of the detection spike (§4.1–4.8, `.ai/specs/research/2026-11-26-actions-detection-spike.md`) as
/// fixtures: each one is the synthetic meeting, the model's wrong answer and the outcome the guard or merger owes.
@Suite struct ActionSpikeFixturesTests {
    private func day(_ year: Int, _ month: Int, _ day: Int) -> ActionDay {
        ActionTestFixtures.day(year, month, day)
    }

    private func meeting(
        day value: ActionDay, selfLabel: String = "Marta", others: [String] = ["Tomek"],
        utterances: [(String, String)]
    ) -> ActionGuard.Meeting {
        var speakers = [
            ActionGuard.Speaker(id: selfLabel.lowercased(), label: selfLabel, isSelf: true, channel: .mic)
        ]
        speakers.append(
            contentsOf: others.map {
                ActionGuard.Speaker(id: $0.lowercased(), label: $0, isSelf: false, channel: .system)
            })
        return ActionGuard.Meeting(
            date: value, speakerMode: .diarized, speakers: speakers,
            utterances: utterances.enumerated().map { index, line in
                ActionGuard.Utterance(
                    id: index + 1, speakerID: line.0.lowercased(), speaker: line.0, text: line.1)
            })
    }

    /// §4.1: a weekday the model got wrong is corrected when there is one reading and removed when there are two.
    @Test func weekdayArithmetic() {
        let retro = meeting(
            day: day(2026, 11, 18),
            utterances: [
                ("Marta", "Zrobię nam retro w przyszły wtorek o czternastej")
            ])
        let ambiguous = ActionGuard(meeting: retro).check([
            ActionGuard.Proposal(
                kind: .event, quote: "Zrobię nam retro w przyszły wtorek o czternastej", speaker: "Marta",
                title: "Retro", date: day(2026, 11, 23), datePhrase: "w przyszły wtorek")
        ])
        #expect(ambiguous.kept.first?.proposal.date == nil)
        #expect(ambiguous.report.dateRemoved == 1)
        // Spec rule 6: one of the two readings is no better, also when the model picked it.
        for picked in [day(2026, 11, 24), day(2026, 12, 1)] {
            let guessed = ActionGuard(meeting: retro).check([
                ActionGuard.Proposal(
                    kind: .event, quote: "Zrobię nam retro w przyszły wtorek o czternastej", speaker: "Marta",
                    title: "Retro", date: picked, datePhrase: "w przyszły wtorek")
            ])
            #expect(guessed.kept.first?.proposal.date == nil)
        }

        let report = meeting(
            day: day(2026, 11, 25),
            utterances: [
                ("Marta", "wyślę zarządowi raport w piątek")
            ])
        let corrected = ActionGuard(meeting: report).check([
            ActionGuard.Proposal(
                kind: .mail, quote: "wyślę zarządowi raport w piątek", speaker: "Marta", title: "Raport",
                date: day(2026, 11, 29), datePhrase: "w piątek")
        ])
        #expect(corrected.kept.first?.proposal.date == day(2026, 11, 27))
        #expect(corrected.report.dateFixed == 1)
    }

    /// §4.2: "za dwa tygodnie w poniedziałek" has more than one reading, so the wrong date is removed, never guessed.
    @Test func aPromptRuleThatHurt() {
        let budget = meeting(
            day: day(2026, 11, 24),
            utterances: [
                ("Marta", "wpiszę nam przegląd budżetu za dwa tygodnie w poniedziałek o dziesiątej dla całej czwórki")
            ])
        let result = ActionGuard(meeting: budget).check([
            ActionGuard.Proposal(
                kind: .event,
                quote: "wpiszę nam przegląd budżetu za dwa tygodnie w poniedziałek o dziesiątej dla całej czwórki",
                speaker: "Marta", title: "Przegląd budżetu", date: day(2026, 12, 14),
                datePhrase: "za dwa tygodnie w poniedziałek")
        ])
        #expect(result.kept.first?.proposal.date == nil)
        #expect(result.report.dateRemoved == 1)
    }

    /// §4.3: a conditional promise is kept, and its condition must be quoted from the transcript.
    @Test func conditionalPromises() {
        let agency = ActionTestFixtures.longAgency()
        let result = ActionGuard(meeting: agency).check([
            ActionGuard.Proposal(
                kind: .task, quote: "jeśli testy w piątek nie przejdą to założę ticket na poprawki dla Weroniki",
                speaker: "Ja", title: "Poprawki", condition: "jeśli testy w piątek nie przejdą")
        ])
        #expect(result.kept.count == 1)
        #expect(!result.findings[0].contains(.conditionUnquoted))
    }

    /// pl11-long-roadmap, the lines of §4.4 and §4.5.
    private var roadmap: ActionGuard.Meeting {
        meeting(
            day: day(2026, 11, 20), selfLabel: "Marek", others: ["Ula", "Kuba"],
            utterances: [
                ("Marek", "ankietę wyślę do wszystkich klientów w przyszłym tygodniu"),
                ("Marek", "dobra wyślę Beacie roadmapę w poniedziałek"),
                ("Marek", "okej to zakładam ticket na podniesienie limitu eksportu i daję go Kubie"),
                ("Ula", "ankietę wysyła u nas dział obsługi"),
                ("Marek", "to ankietę jednak wyśle dział obsługi nie ja skreślam to u siebie"),
                ("Marek", "aha to wyślę jej roadmapę we wtorek jak wróci"),
                ("Marek", "aha no to w takim razie ticket na eksport dam Uli"),
            ])
    }

    /// §4.4: a promise taken back later is removed, on the words that took it back.
    @Test func aWithdrawnPromise() throws {
        let guardInstance = ActionGuard(meeting: roadmap)
        let promise = guardInstance.check([
            ActionGuard.Proposal(
                kind: .mail, quote: "ankietę wyślę do wszystkich klientów w przyszłym tygodniu", speaker: "Marek",
                title: "Ankieta")
        ]).kept
        #expect(promise.count == 1)
        let withdrawal = try #require(
            guardInstance.withdrawal(
                kind: .mail, title: "Ankieta", quote: "to ankietę jednak wyśle dział obsługi nie ja"))
        #expect(ActionMerger.merge(promise, withdrawing: [withdrawal]).isEmpty)
    }

    /// §4.5: a detail changed later. No word of these two says it corrects ("aha", "no to w takim razie"), so each
    /// leaves two cards that ask (decision of 2026-12-28); before it was one card with the later detail.
    @Test func aDetailChangedLater() {
        let kept = ActionGuard(meeting: roadmap).check([
            ActionGuard.Proposal(
                kind: .mail, quote: "dobra wyślę Beacie roadmapę w poniedziałek", speaker: "Marek", title: "Roadmapa",
                datePhrase: "w poniedziałek"),
            ActionGuard.Proposal(
                kind: .task, quote: "zakładam ticket na podniesienie limitu eksportu i daję go Kubie", speaker: "Marek",
                title: "Limit eksportu", assignee: ActionPerson(name: "Kuba")),
            ActionGuard.Proposal(
                kind: .mail, quote: "aha to wyślę jej roadmapę we wtorek", speaker: "Marek", title: "Roadmapa",
                datePhrase: "we wtorek"),
            ActionGuard.Proposal(
                kind: .task, quote: "ticket na eksport dam Uli", speaker: "Marek", title: "Limit eksportu",
                assignee: ActionPerson(name: "Ula")),
        ]).kept
        #expect(kept.count == 4)
        let merged = ActionMerger.merge(kept)
        #expect(merged.map(\.proposal.date) == [day(2026, 11, 23), nil, day(2026, 11, 24), nil])
        #expect(merged.map(\.proposal.assignee?.name) == [nil, "Kuba", nil, "Ula"])
        #expect(merged.allSatisfy { $0.proposal.question == .withdrawalReported })
    }

    /// §4.6: another speaker's own promise is their task, assigned to them.
    @Test func anotherSpeakersOwnPromise() {
        let pl05 = meeting(
            day: day(2026, 11, 18), others: ["Natalia"],
            utterances: [
                ("Marta", "Dobra, zaczynamy."),
                ("Natalia", "I ja przy okazji założę ticket na uzupełnienie dokumentacji tego endpointu"),
            ])
        let result = ActionGuard(meeting: pl05).check([
            ActionGuard.Proposal(
                kind: .task, quote: "I ja przy okazji założę ticket na uzupełnienie dokumentacji tego endpointu",
                speaker: "Marta", title: "Uzupełnienie dokumentacji", assignee: ActionPerson(name: "Marta"))
        ])
        #expect(result.kept.first?.speaker.role == .other)
        // The writer says Marta does what Natalia promised: the card asks.
        #expect(result.kept.first?.proposal.assignee == nil && result.kept.first?.asksWhoDoesIt == true)
    }

    /// §4.7: the model invited only the colleague and left the candidate out. Code cannot know who is missing: it keeps
    /// the named people, removes the ones nobody named, and adds nobody.
    @Test func participants() {
        let interview = meeting(
            day: day(2026, 11, 17), selfLabel: "Ewa", others: ["Piotr"],
            utterances: [
                ("Ewa", "To umówię rozmowę z panem Kowalem na piątek o jedenastej. Ty też będziesz, prawda?"),
                ("Piotr", "Tak, wpisz mnie. Jego mail to adam.kowal@przyklad.example, jakbyś potrzebowała."),
            ])
        func names(_ proposed: [String]) -> [String]? {
            ActionGuard(meeting: interview).check([
                ActionGuard.Proposal(
                    kind: .event, quote: "umówię rozmowę z panem Kowalem na piątek", speaker: "Ewa", title: "Rozmowa",
                    participants: proposed.map { ActionPerson(name: $0) })
            ]).kept.first?.proposal.participants.map(\.name)
        }
        #expect(names(["Piotr"]) == ["Piotr"])
        #expect(names(["Kowal", "Piotr", "Zbigniew"]) == ["Kowal", "Piotr"])
    }

    /// §4.8: in the padded meeting a paraphrased quote, or one merged from two lines, is dropped rather than repaired,
    /// and the words as they were said are found among the neutral lines.
    @Test func lengthAndParaphrase() {
        let filler = [
            ("Natalia", "Ja bym tylko zwrócił uwagę, że część osób jest przeciążona."), ("Igor", "No tak, to prawda."),
        ]
        let padding = Array(repeating: filler, count: 4).flatMap { $0 }
        let padded = meeting(
            day: day(2026, 11, 20), selfLabel: "Marek", others: ["Natalia", "Igor"],
            utterances: padding + [("Natalia", "możesz założyć na to ticket")] + padding + [
                ("Marek", "okej to zakładam ticket na podniesienie limitu eksportu")
            ] + padding)
        let guardInstance = ActionGuard(meeting: padded)
        #expect(guardInstance.locateQuote("okej to zakładam ticket na podniesienie limitu")?.id == 18)
        #expect(guardInstance.locateQuote("za zakładam ticket na podniesienie limitu") == nil)
        #expect(guardInstance.locateQuote("możesz założyć na to ticket okej to zakładam ticket") == nil)
        #expect(guardInstance.locateQuote("okej to zakładam ... limitu eksportu") == nil)
    }
}
