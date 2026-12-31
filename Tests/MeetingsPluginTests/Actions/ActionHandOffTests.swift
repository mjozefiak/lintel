import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// Who does a task whose words give it away (spec "Detection guard", rule 4; LIN-54): the one person the words are sure
/// of, or nobody and the card asks. The speaker is never written in for them.
@Suite struct ActionHandOffTests {
    /// The one who does it, or the question the card asks.
    enum Answer: Equatable, Sendable {
        case person(String)
        case asks
    }

    struct Case: Sendable, CustomTestStringConvertible {
        var line: String
        var people: People
        var proposed: String?
        var expected: Answer

        var testDescription: String { "\(line) [\(people), model: \(proposed ?? "-")]" }

        init(_ line: String, _ people: People, _ expected: Answer, proposed: String? = nil) {
            (self.line, self.people, self.expected, self.proposed) = (line, people, expected, proposed)
        }
    }

    /// Who is in the meeting. The first one says the line.
    enum People: Sendable {
        /// Bogna (the user) and Witek; Bogna, Witek and Jagna.
        case two, three
        /// Nell (the user) and Oskar; Nell, Oskar and Priya.
        case pair, trio
        /// Nobody is marked as the user, so the speaker is not certain.
        case room
        /// Two voices, without diarization.
        case channels
        /// Two voices and an invited guest who was not heard.
        case invited

        var speakers: [ActionGuard.Speaker] {
            func speaker(_ label: String, isSelf: Bool = false) -> ActionGuard.Speaker {
                ActionTestFixtures.speaker(label.lowercased(), label, isSelf: isSelf, channel: isSelf ? .mic : .system)
            }
            return switch self {
            case .two, .channels: [speaker("Bogna", isSelf: true), speaker("Witek")]
            case .three: [speaker("Bogna", isSelf: true), speaker("Witek"), speaker("Jagna")]
            case .pair, .invited: [speaker("Nell", isSelf: true), speaker("Oskar")]
            case .trio: [speaker("Nell", isSelf: true), speaker("Oskar"), speaker("Priya")]
            case .room: [speaker("Bogna"), speaker("Witek")]
            }
        }
    }

    static let polish: [Case] = [
        // Spoken to "you", in a meeting of two.
        Case("Otworzę zadanie o fakturach i przypiszę je tobie do środy.", .two, .person("Witek"), proposed: "Witek"),
        Case("Otworzę zadanie o fakturach i przypiszę je tobie do środy.", .two, .person("Witek")),
        Case("Otworzę zadanie o fakturach i przypiszę je Tobie.", .two, .person("Witek"), proposed: "Bogna"),
        Case("Ten ticket o wydruku weźmiesz ty.", .two, .person("Witek")),
        Case("Załóż zgłoszenie o drukarce.", .two, .person("Witek")),
        Case("To zadanie o regałach zrobisz ty, dobrze.", .two, .person("Witek")),
        // With three, "you" is nobody until the sentence calls them.
        Case("Otworzę zadanie o fakturach i przypiszę je tobie.", .three, .asks, proposed: "Witek"),
        Case("Ten ticket o wydruku weźmiesz ty.", .three, .asks),
        Case("To zadanie z inwentaryzacją jest twoje.", .three, .asks),
        Case("Przekazuję ci to zadanie o regałach.", .three, .asks),
        Case("Tobie przypiszę zadanie o cenniku.", .three, .asks),
        Case("Jagna, otworzę zadanie o fakturach i przypiszę je tobie.", .three, .person("Jagna")),
        Case("Otworzę zadanie o fakturach i przypiszę je tobie, Witku.", .three, .person("Witek")),
        Case("Witku, zrobisz ten raport z magazynu?", .three, .person("Witek")),
        Case("Dobra, Jagna, przypiszę ci to zadanie.", .three, .person("Jagna")),
        // The model names somebody else than the one called.
        Case("Jagna, przypiszę ci to zadanie.", .three, .asks, proposed: "Witek"),
        // A question nobody answered proves nothing without a name.
        Case("Zrobisz ten raport z magazynu?", .two, .asks, proposed: "Witek"),
        Case("Możesz to wpisać do Jiry?", .two, .asks),
        // The speaker is not certain.
        Case("Przypiszę to zadanie tobie.", .room, .asks, proposed: "Witek"),
        Case("Przypiszę to zadanie tobie.", .channels, .asks),
        // Several, or somebody.
        Case("Zrobicie to zadanie razem.", .two, .asks),
        Case("Ktoś to musi wpisać do Jiry.", .three, .asks),
        Case("Przypiszę to zadanie komuś z zespołu.", .three, .asks),
        Case("Przypiszę to zadanie Kazikowi.", .three, .asks),
        Case("Przypiszę to zadanie Kazikowi.", .three, .asks, proposed: "Kazik"),
        Case("Założę zadanie o paletach, a Jagna je zrobi.", .three, .asks),
        Case("Wezmę frontend, a tobie przypiszę backend.", .three, .asks),
        // A name, also in another case, and behind the verb.
        Case("Daję to zadanie Jagnie.", .three, .person("Jagna"), proposed: "Jagnie"),
        Case("Daję to zadanie Jagnie.", .three, .person("Jagna")),
        Case("Daję to zadanie Jagnie.", .three, .asks, proposed: "Witek"),
        Case("Zakładam zadanie na cennik i zostawiam je Witkowi.", .three, .person("Witek")),
        Case("Zrobi to Jagna.", .three, .person("Jagna")),
        Case("Zajmie się tym Witek.", .three, .person("Witek"), proposed: "Bogna"),
        // "Ci" is whom a thing goes to, "znać" is news, and "jak zrobisz" is a case.
        Case("Wyślę ci cennik jutro rano.", .two, .person("Bogna")),
        Case("Wyślę ci cennik jutro rano.", .three, .asks, proposed: "Witek"),
        Case("Dam ci znać, kiedy wpiszę to zadanie.", .two, .person("Bogna")),
        Case("Jak zrobisz inwentaryzację, to wpiszę zadanie o brakach.", .three, .person("Bogna")),
        Case("Nie przypiszę ci tego, wezmę zadanie sama.", .three, .person("Bogna")),
        Case("Wpiszę sobie zadanie o etykietach.", .two, .person("Bogna")),
        Case("Wyślę to jutro.", .three, .asks, proposed: "Witek"),
        // Beside the speaker's own promise, somebody else's doing of the same thing is a question.
        Case("Założę zadanie o paletach, a zrobi je Jagna.", .three, .asks),
        Case("Jagna założy ticket, a ja wyślę cennik.", .three, .asks, proposed: "Jagna"),
        // Whom it is given to before the verb, behind it, and in other words.
        Case("Jagnie przypiszę to zadanie o regałach.", .three, .person("Jagna")),
        Case("Witkowi dam to zadanie.", .three, .person("Witek"), proposed: "Witek"),
        Case("To zadanie bierze na siebie Witek.", .three, .person("Witek")),
        Case("To spada na Witka.", .three, .person("Witek")),
        Case("Zadanie o regałach idzie do Witka.", .three, .person("Witek")),
        Case("Któreś z was to wpisze.", .three, .asks),
        Case("Dopilnujesz tego?", .two, .asks),
        Case("Dopilnuj tego zadania.", .two, .person("Witek")),
        Case("Przypisz to sobie.", .three, .asks),
        Case("Witkowi dam znać o zadaniu.", .three, .person("Bogna")),
        Case("Wyślę to Witkowi.", .three, .person("Bogna")),
        Case("Witek wziął to zadanie na siebie.", .three, .person("Witek")),
        Case("Dostanie to Jagna.", .three, .person("Jagna")),
        // What somebody got is not the task, and beside the speaker's promise a loose form only asks.
        Case("Założę zadanie, bo Witek dostał maila.", .three, .person("Bogna")),
        Case("Witek wziął urlop, więc ja założę zadanie.", .three, .person("Bogna")),
        Case("Założę zadanie, a Witek je wziął.", .three, .asks),
        // "Would" gives nobody anything.
        Case("Jagna założyłaby to zadanie lepiej.", .three, .person("Bogna")),
        Case("Jagna założyłaby to zadanie lepiej.", .three, .asks, proposed: "Jagna"),
    ]

    static let english: [Case] = [
        Case("I'll open a task for the invoices and assign it to you.", .pair, .person("Oskar"), proposed: "Oskar"),
        Case("I'll open a task for the invoices and assign it to you.", .pair, .person("Oskar")),
        Case("You take the shelving ticket.", .pair, .person("Oskar")),
        Case("Please log the broken scanner in the tracker.", .pair, .person("Oskar")),
        Case("File it under the warehouse board.", .pair, .person("Oskar")),
        Case("That stock count is yours.", .pair, .person("Oskar")),
        Case("I'll open a task for the invoices and assign it to you.", .trio, .asks, proposed: "Oskar"),
        Case("The stock count task is yours.", .trio, .asks),
        Case("I'll put you down for it.", .trio, .asks),
        Case("I'll leave it with you.", .trio, .asks),
        Case("You'll file the pallet ticket.", .trio, .asks),
        Case("Priya, I'll open a task for the invoices and assign it to you.", .trio, .person("Priya")),
        Case("I'll open a task for the invoices and assign it to you, Oskar.", .trio, .person("Oskar")),
        Case("Oskar, can you file the printer bug?", .trio, .person("Oskar")),
        Case("Can you file the printer bug?", .pair, .asks, proposed: "Oskar"),
        Case("I'll assign it to you.", .invited, .asks),
        Case("I'll assign it to you.", .room, .asks),
        Case("Oskar, Priya, can you file the printer bug?", .trio, .asks),
        Case("Can you both check the pallet labels?", .trio, .asks),
        Case("Someone should file it.", .trio, .asks),
        Case("They'll fix it after the move.", .trio, .asks),
        Case("I'll assign the label task to Devon.", .trio, .asks),
        Case("I'll file the pallet ticket and Priya can fix it.", .trio, .asks),
        Case("Priya is on it.", .trio, .person("Priya")),
        Case("That one is Priya's job.", .trio, .person("Priya")),
        Case("I'll send you the price list tomorrow.", .pair, .person("Nell")),
        Case("You know, I'll file the ticket myself.", .trio, .person("Nell")),
        Case("When you file a ticket it takes ages, so I'll file this one.", .trio, .person("Nell")),
        Case("I'll let you know once I file the label task.", .pair, .person("Nell")),
        Case("I'll give you a heads up when I file it.", .pair, .person("Nell")),
        Case("I'll log it tomorrow.", .trio, .asks, proposed: "Oskar"),
        Case("Priya would file it, but the form is closed.", .trio, .asks, proposed: "Priya"),
        Case("Priya will file the ticket, and I'll send the list.", .trio, .asks, proposed: "Priya"),
        Case("Oskar's got it.", .trio, .person("Oskar")),
        Case("I'd like Oskar to file it.", .trio, .person("Oskar")),
        Case("That one goes to Oskar.", .trio, .person("Oskar")),
        Case("Over to Oskar.", .trio, .person("Oskar")),
        Case("It's on Oskar.", .trio, .person("Oskar")),
        Case("Your turn to file it.", .trio, .asks),
        Case("You are filing it this time.", .pair, .person("Oskar")),
        Case("Could one of you file it?", .trio, .asks),
        Case("Oskar takes that one.", .trio, .person("Oskar")),
        Case("Oskar is filing it.", .trio, .person("Oskar")),
        Case("That sits with Oskar.", .trio, .person("Oskar")),
        Case("Oskar got the email, so I'll file a ticket.", .trio, .person("Nell")),
        Case("I'll open the ticket, Oskar's got it.", .trio, .asks),
        Case("I'll file the ticket, then it goes to Oskar.", .trio, .asks),
        // A call counts in the sentence that says "you", also when the quote has two.
        Case("I'll open a task for the invoices. Priya, I'll assign it to you.", .trio, .person("Priya")),
        Case("Priya, the invoices came in. I'll open a task and assign it to you.", .trio, .asks),
    ]

    private func guarded(_ one: Case) throws -> ActionGuard.Guarded {
        let speakers = one.people.speakers
        let meeting = ActionGuard.Meeting(
            date: ActionTestFixtures.day(2026, 11, 18),
            speakerMode: one.people == .channels ? .channels : .diarized, speakers: speakers,
            utterances: [
                ActionGuard.Utterance(id: 1, speakerID: speakers[0].id, speaker: speakers[0].label, text: one.line)
            ],
            inviteGuests: one.people == .invited
                ? [ActionGuard.Guest(name: "Devon Park", address: "devon@example.com")] : [])
        // A writer that names nobody always makes the card ask, so here it names whom the words do, else the speaker.
        let named = if case .person(let name) = one.expected { name } else { speakers[0].label }
        let proposal = ActionGuard.Proposal(
            kind: .task, quote: String(one.line.dropLast()), speaker: speakers[0].label, title: "Zadanie",
            assignee: ActionPerson(name: one.proposed ?? named), target: .init(rawValue: "jira"))
        return try #require(ActionGuard(meeting: meeting).check([proposal]).kept.first, "\(one.line)")
    }

    @Test(arguments: polish + english)
    func theWordsSayWhoDoesItOrTheCardAsks(_ one: Case) throws {
        let action = try guarded(one)
        let asks = action.proposal.unreadable.contains(.assignee)
        let card = try #require(ActionCardContent.content(of: action, timeZone: PipelineFixtures.warsaw))
        switch one.expected {
        case .asks:
            #expect(asks, "\(one)")
            #expect(action.proposal.assignee == nil, "\(one)")
            #expect(action.refused.contains(.assignee) && action.asksWhoDoesIt, "\(one)")
            #expect(card.readiness == .needsYou, "\(one)")
        case .person(let name):
            #expect(!asks, "\(one)")
            #expect(action.proposal.assignee?.name == name, "\(one)")
        }
    }

    /// The words give it away also when the model quotes only the promise before them: then nobody is written in.
    @Test func aHandOffBehindTheQuoteAsks() throws {
        func assignee(_ line: String, quote: String) throws -> ActionGuard.Guarded {
            let speakers = People.three.speakers
            let meeting = ActionGuard.Meeting(
                date: ActionTestFixtures.day(2026, 11, 18), speakers: speakers,
                utterances: [ActionGuard.Utterance(id: 1, speakerID: "bogna", speaker: "Bogna", text: line)])
            let proposal = ActionGuard.Proposal(
                kind: .task, quote: quote, speaker: "Bogna", title: "Zadanie", assignee: ActionPerson(name: "Bogna"))
            return try #require(ActionGuard(meeting: meeting).check([proposal]).kept.first)
        }
        for line in [
            "Założę zadanie o regałach i przypiszę je tobie.", "Założę zadanie o regałach i przypiszę je Witkowi.",
            "Założę zadanie o regałach, a to jest twoje.",
        ] {
            let asked = try assignee(line, quote: "Założę zadanie o regałach")
            #expect(asked.proposal.assignee == nil && asked.asksWhoDoesIt, "\(line)")
        }
        // Another task of the sentence is not this one's.
        let own = try assignee(
            "Założę zadanie o regałach, a Witkowi przypiszę cennik.", quote: "Założę zadanie o regałach")
        #expect(own.proposal.assignee?.name == "Bogna")
    }

    /// Two people one name can mean: neither gets it.
    @Test func aNameOfTwoPeopleAsks() throws {
        let speakers = [
            ActionTestFixtures.speaker("bogna", "Bogna", isSelf: true, channel: .mic),
            ActionTestFixtures.speaker("ola1", "Ola Kwiat"), ActionTestFixtures.speaker("ola2", "Ola Bąk"),
        ]
        let line = "Zakładam zadanie na cennik i daję je Oli"
        let meeting = ActionGuard.Meeting(
            date: ActionTestFixtures.day(2026, 11, 18), speakers: speakers,
            utterances: [ActionGuard.Utterance(id: 1, speakerID: "bogna", speaker: "Bogna", text: line + ".")])
        for proposed in ["Oli", "Ola Kwiat", nil] {
            let proposal = ActionGuard.Proposal(
                kind: .task, quote: line, speaker: "Bogna", title: "Cennik",
                assignee: proposed.map { ActionPerson(name: $0) })
            let action = try #require(ActionGuard(meeting: meeting).check([proposal]).kept.first)
            #expect(action.proposal.assignee == nil && action.asksWhoDoesIt, "\(proposed ?? "-")")
        }
    }

    /// Only a task has somebody who does it: the same words leave a mail as it was.
    @Test func otherKindsAreNotAsked() throws {
        let line = "Napiszę maila do Witka i przypiszę ci zadanie"
        let meeting = ActionGuard.Meeting(
            date: ActionTestFixtures.day(2026, 11, 18), speakers: People.three.speakers,
            utterances: [ActionGuard.Utterance(id: 1, speakerID: "bogna", speaker: "Bogna", text: line + ".")])
        let proposal = ActionGuard.Proposal(
            kind: .mail, quote: line, speaker: "Bogna", title: "Mail", to: [ActionPerson(name: "Witek")])
        let action = try #require(ActionGuard(meeting: meeting).check([proposal]).kept.first)
        #expect(!action.proposal.unreadable.contains(.assignee) && !action.asksWhoDoesIt)
    }

    /// A promise given away and then taken back is never a ready card.
    @Test func aWithdrawnHandOffIsNeverReady() throws {
        typealias Fixture = PipelineFixtures
        for (first, back) in [
            ("Założę zadanie na eksport i przypiszę je tobie.", "Jednak nie przypiszę ci tego eksportu."),
            ("Założę zadanie na eksport i przypiszę je Tomkowi.", "Nie, nie założę zadania na eksport."),
            ("Tomek, zrobisz eksport.", "Dobra, skreśl ten eksport."),
            ("Założę zadanie na eksport i daję je Oli.", "Ola jednak nie zrobi eksportu, anuluj eksport."),
        ] {
            let lines: [(Int64?, String)] = [(Fixture.marta, first), (Fixture.marta, back)]
            let ticket = Fixture.action("task", "jira", String(first.dropLast()), title: "Eksport")
            let answer = Fixture.answer(
                [ticket], withdrawals: [Fixture.withdrawal("task", "Eksport", String(back.dropLast()))])
            for action in try Fixture.pipeline(lines).detect([answer]).actions {
                #expect(action.content.readiness == .needsYou, "\(first) \(back)")
            }
        }
    }
}
