import LintelKit
import Testing

@testable import MeetingsPlugin

/// "Założę ticket dla Marka" (an assumption of 2026-12-23, spec "Detection guard", rule 4): the person the ticket is
/// for does it. When the words do not say who that is, the card asks. Marta is the user; no name is real.
struct ActionTicketForTests {
    enum Expected: Equatable, Sendable {
        case person(String)
        /// Nobody is on the card, and it asks.
        case asks
    }

    struct Row: Sendable, CustomTestStringConvertible {
        var line: String
        var expected: Expected
        var testDescription: String { line }

        init(_ line: String, _ expected: Expected) {
            self.line = line
            self.expected = expected
        }
    }

    private static let speakers = [
        ActionTestFixtures.speaker("marta", "Marta", isSelf: true, channel: .mic),
        ActionTestFixtures.speaker("marek", "Marek"),
        ActionTestFixtures.speaker("ania", "Ania"),
    ]

    private func kept(
        _ line: String, speaker: String = "Marta", proposed: String? = nil,
        speakers: [ActionGuard.Speaker] = speakers, guests: [ActionGuard.Guest] = []
    ) throws -> ActionGuard.Guarded {
        let meeting = ActionGuard.Meeting(
            date: ActionTestFixtures.day(2026, 12, 9), speakerMode: .diarized, speakers: speakers,
            utterances: [
                ActionGuard.Utterance(
                    id: 1, speakerID: speakers.first { $0.label == speaker }?.id, speaker: speaker, text: line)
            ], inviteGuests: guests)
        return try #require(
            ActionGuard(meeting: meeting).check([
                ActionGuard.Proposal(
                    kind: .task, quote: line, speaker: speaker, title: "Ticket",
                    assignee: proposed.map { ActionPerson(name: $0) })
            ]).kept.first)
    }

    private func answer(_ guarded: ActionGuard.Guarded) -> Expected {
        if guarded.proposal.unreadable.contains(.assignee) {
            #expect(guarded.proposal.assignee == nil)
            #expect(guarded.refused.contains(.assignee))
            return .asks
        }
        return .person(guarded.proposal.assignee?.name ?? "")
    }

    static let named: [Row] = [
        Row("Założę ticket dla Marka na eksport.", .person("Marek")),
        Row("Dla Marka założę ticket na eksport.", .person("Marek")),
        Row("Założę ticket na poprawki dla Marka, termin piątek.", .person("Marek")),
        Row("Jeśli testy nie przejdą, to założę ticket na poprawki dla Marka.", .person("Marek")),
        Row("Zakładam zadanie dla Ani.", .person("Ania")),
        Row("Zgłoszę błąd dla pani Ani.", .person("Ania")),
        Row("Dodam ticket dla naszego Marka.", .person("Marek")),
        Row("Założę ticket na iOS 17.4 dla Marka.", .person("Marek")),
        Row("I'll file a ticket for Marek.", .person("Marek")),
        Row("I will open a bug for Marek, due Friday.", .person("Marek")),
        Row("Let me create a task for Ania.", .person("Ania")),
        Row("I'm going to file a ticket about the export for Marek.", .person("Marek")),
        Row("I'll file a ticket for you, Marek.", .person("Marek")),
    ]

    @Test(arguments: named)
    func theTicketIsForThePersonNamed(_ row: Row) throws {
        // Whether the model named them, somebody else, the speaker or nobody.
        for proposed in [nil, "Marek", "Ania", "Marta"] {
            let guarded = try kept(row.line, proposed: proposed)
            #expect(answer(guarded) == row.expected, "\(proposed ?? "-")")
            #expect(guarded.isAssigneeNamed)
        }
    }

    static let unclear: [Row] = [
        Row("Założę ticket dla niego.", .asks),
        Row("Założę dla niej ticket na eksport.", .asks),
        Row("Założę ticket dla kogoś od frontu.", .asks),
        Row("Założę ticket dla Kuby.", .asks),
        Row("Założę ticket dla Marka i Ani.", .asks),
        Row("Założę ticket dla Marka albo Ani.", .asks),
        Row("Założę ticket dla Marka i dla Kuby.", .asks),
        Row("Założę ticket dla Marka, bo Ania o to prosiła.", .asks),
        Row("Założę ticket dla Marka, a zrobi go Ania.", .asks),
        Row("Założę ticket dla Marka i przypiszę komuś z zespołu.", .asks),
        Row("Założę ticket dla Marka i dam go komuś innemu.", .asks),
        Row("I'll file a ticket for them.", .asks),
        Row("I'll file a ticket for him tomorrow.", .asks),
        Row("I'll file a ticket for you.", .asks),
        Row("I'll file a ticket for Kuba.", .asks),
        Row("I'll file a ticket for Marek and Ania.", .asks),
    ]

    @Test(arguments: unclear)
    func theCardAsksWhoWhenTheWordsDoNotSay(_ row: Row) throws {
        for proposed in [nil, "Marek", "Marta"] {
            let guarded = try kept(row.line, proposed: proposed)
            #expect(answer(guarded) == .asks, "\(proposed ?? "-")")
            #expect(!guarded.isAssigneeNamed)
        }
    }

    /// The words say nothing about who does it, so it stays the speaker's own.
    static let own: [String] = [
        "Założę ticket dla klienta.",
        "Założę ticket dla siebie.",
        "Założę ticket na raport dla mnie.",
        "Założę ticket, żeby przygotować raport dla Marka.",
        "Założę ticket żeby przygotować raport dla Marka.",
        "Założę ticket na to, co przygotować dla Marka.",
        "Założę ticket. Marek o to prosił.",
        "Nie założę ticketu dla Marka.",
        "Marek założyłby ticket dla Ani.",
        "Wyślę ofertę dla Marka.",
        "Założę ticket na eksport do PDF.",
        "Założę ticket na raport dla Marty.",
        "I'll file a ticket for the inverter firmware.",
        "I'll file a ticket for Friday.",
        "I'll file a ticket for Marek's review.",
        "I'll file a ticket to prepare the slides for Marek.",
        "I'll file a ticket for QA.",
        "I'll send the slides for Marek.",
        "I won't file a ticket for Marek.",
    ]

    @Test(arguments: own)
    func wordsThatNameNobodyWhoWouldDoItLeaveItWithTheSpeaker(_ line: String) throws {
        let guarded = try kept(line)
        #expect(answer(guarded) == .person("Marta"))
    }

    @Test func twoPeopleOfOneNameAreAskedAbout() throws {
        let twoMareks = [
            Self.speakers[0],
            ActionTestFixtures.speaker("nowak", "Marek Nowak"), ActionTestFixtures.speaker("lis", "Marek Lis"),
        ]
        #expect(try answer(kept("Założę ticket dla Marka.", speakers: twoMareks)) == .asks)
        #expect(try answer(kept("Założę ticket dla Marka Lisa.", speakers: twoMareks)) == .person("Marek Lis"))
        // A surname nobody carries: it may be another Marek.
        #expect(try answer(kept("Założę ticket dla Marka Kota.")) == .asks)
    }

    @Test func aGuestOfTheInviteCanBeNamed() throws {
        let kuba = ActionGuard.Guest(name: "Kuba Wilk", address: "kuba@firma.example")
        let guarded = try kept("Założę ticket dla Kuby.", guests: [kuba])
        // The surname nobody said stays off the card; the address says who it is.
        #expect(guarded.proposal.assignee == ActionPerson(name: "Kuba", address: "kuba@firma.example"))
        #expect(
            try kept("Założę ticket dla Kuby Wilka.", guests: [kuba]).proposal.assignee
                == ActionPerson(name: "Kuba Wilk", address: "kuba@firma.example"))
        // Two guests of one first name are two people.
        let other = ActionGuard.Guest(name: "Kuba Sowa", address: "sowa@firma.example")
        #expect(try answer(kept("Założę ticket dla Kuby.", guests: [kuba, other])) == .asks)
        // The one guest whose name holds a speaker's is that speaker.
        let marek = ActionGuard.Guest(name: "Marek Lis", address: "marek@firma.example")
        let speaker = try kept("Założę ticket dla Marka.", guests: [marek])
        #expect(speaker.proposal.assignee?.name == "Marek")
        #expect(speaker.proposal.assignee?.speakerID == "marek")
    }

    /// Words that give the task or take it over are said about who does it; "dla" is read only without them.
    @Test func anAssignmentOrATakeoverComesFirst() throws {
        #expect(
            try answer(kept("Założę ticket dla Marka i przypiszę go Ani.", proposed: "Ania")) == .person("Ania"))
        #expect(try answer(kept("Założę ticket dla Marka i przypiszę go sobie.")) == .person("Marta"))
    }

    // MARK: Through the pipeline

    private typealias Fixture = PipelineFixtures

    private func detect(
        _ lines: [(Int64?, String)], _ actions: [[String: Any]]
    ) throws -> ActionsPipeline.Outcome {
        try Fixture.pipeline(lines).detect([Fixture.answer(actions)])
    }

    @Test func theCardOfAnOpenQuestionNeedsTheUser() throws {
        let asked = "Założę ticket na eksport dla niego."
        let named = "Założę ticket na eksport dla Tomka."
        for (line, state, people) in [
            (asked, ActionReadiness.needsYou, [String]()), (named, ActionReadiness.ready, ["Tomek"]),
        ] {
            let ticket = Fixture.action("task", "jira", String(line.dropLast()), title: "Eksport")
            let action = try #require(try detect([(Fixture.marta, line)], [ticket]).actions.first)
            #expect(action.content.readiness == state, "\(line)")
            #expect(action.names("assignee") == people, "\(line)")
        }
    }

    /// "Dla niego" stays a question when the ticket is promised again without a name, and a later name answers it.
    @Test func aLaterMentionWithoutANameDoesNotAnswerTheQuestion() throws {
        func people(_ last: String) throws -> [[String]] {
            let lines: [(Int64?, String)] = [
                (Fixture.marta, "Założę ticket na eksport dla niego."), (Fixture.marta, last),
            ]
            let tickets = [
                Fixture.action("task", "jira", "Założę ticket na eksport dla niego", title: "Eksport"),
                Fixture.action("task", "jira", String(last.dropLast()), title: "Eksport"),
            ]
            return try detect(lines, tickets).actions.map { $0.names("assignee") }
        }
        #expect(try people("Dobra, założę ticket na eksport.") == [[]])
        #expect(try people("Dobra, założę ticket na eksport dla Oli.") == [["Ola"]])
    }

    /// Another person's ticket stays theirs only when it is their own work (spec, edge cases).
    @Test func aTicketAnotherSpeakerFilesForSomebodyElseIsNotKeptAsTheirs() throws {
        func cards(_ line: String) throws -> Int {
            let ticket = Fixture.action(
                "task", "jira", String(line.dropLast()), speaker: "Tomek", title: "Eksport")
            return try detect([(Fixture.tomek, line)], [ticket]).actions.count
        }
        #expect(try cards("Założę ticket na eksport.") == 1)
        #expect(try cards("Założę ticket na eksport dla Oli.") == 0)
        #expect(try cards("Założę ticket na eksport dla niego.") == 1)
    }
}
