import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// Spec "Detection guard", rule 4 (LIN-54): whom the writer names for a task stands on the card, or the card asks; the
/// speaker is never written in for them. Marta is the user, Tomek and Ola are on the other side; no name is real.
struct ActionAssigneeRuleTests {
    private typealias Fixture = PipelineFixtures

    /// The card of the one task, said by `speaker`, for which the writer named `proposed`.
    private func card(_ line: String, proposed: String?, speaker: Int64 = Fixture.marta) throws -> DetectedAction {
        let label = Fixture.speakers.first { $0.id == speaker }?.label ?? ""
        let other = speaker == Fixture.marta ? Fixture.tomek : Fixture.marta
        let task = Fixture.action(
            "task", "jira", String(line.dropLast()), speaker: label, title: "Zadanie",
            proposed.map { ["assignee": $0] } ?? [:])
        let outcome = try Fixture.pipeline([(speaker, line), (other, "Dobrze, to tyle na dziś.")])
            .detect([Fixture.answer([task])])
        return try #require(outcome.actions.first, "\(line)")
    }

    private func expectAsks(_ card: DetectedAction, _ line: String) {
        #expect(card.names("assignee") == [], "\(line)")
        #expect(card.content.readiness == .needsYou, "\(line)")
    }

    struct Given: Sendable, CustomTestStringConvertible {
        var line: String
        var to: String
        var testDescription: String { line }

        init(_ line: String, _ to: String) {
            (self.line, self.to) = (line, to)
        }
    }

    /// Tasks the speaker gives away, the writer naming the right person.
    static let handed: [Given] = [
        Given("Olu, wrzucam ci na listę zadanie z fakturami korygującymi.", "Ola"),
        Given("Zrobię ticket na powiadomienia i podepnę go pod Tomka.", "Tomek"),
        Given("Założę zadanie na testy wydajności, właścicielem będzie Ola.", "Ola"),
        Given("Tworzę ticket o eksporcie, Tomek się tym zajmie w przyszłym tygodniu.", "Tomek"),
        Given("Dodam do Jiry zadanie z regulaminem i wrzucę je na Olę.", "Ola"),
        Given("I'll open a ticket for the billing bug and Tomek will pick it up.", "Tomek"),
        Given("I'll create the task and put Ola as the owner.", "Ola"),
        Given("Let me file that one under your name, Tomek.", "Tomek"),
        Given("I'll write up the ticket, but it's going to be Ola's.", "Ola"),
        Given("I'll raise a ticket for the search lag and have Tomek look at it.", "Tomek"),
        // Neither a name nor "you" in the sentence.
        Given("Założę na to zadanie i niech on je weźmie.", "Tomek"),
        Given("I'll file it and she can have it.", "Ola"),
    ]

    @Test(arguments: handed)
    func aTaskGivenAwayIsTheirsOrAsks(_ given: Given) throws {
        let card = try card(given.line, proposed: given.to)
        if card.names("assignee") != [given.to] { expectAsks(card, given.line) }
    }

    /// The speaker's own tasks: a writer that names the speaker leaves them there, whatever else they say.
    static let own: [String] = [
        "Ola, ja się zajmę tą migracją bazy, ty masz już dość na głowie.",
        "Tomek prosił o nowy szablon, więc zrobię na to zadanie i do czwartku to ogarnę.",
        "Dobra, biorę na siebie ticket z logowaniem, a wy skupcie się na wersji.",
        "Wrzucę do Jiry zadanie o tych duplikatach, bo Ola je wczoraj znalazła.",
        "Zapiszę sobie zadanie, żeby dopytać Tomka o limity.",
        "I'll create a task to chase the vendor, since Tomek is out next week.",
        "Let me open a ticket for the login timeout, and I'll ping you when it's done.",
        "I told Ola I'd update the onboarding doc, so I'll add a task for that.",
        "Yeah, I can pick up the flaky test ticket, you've got enough going on.",
        "I'll log the crash Tomek showed us and look into it on Monday.",
        // A name with a role beside it that is not the task's.
        "Ola prosiła o ticket, więc go założę.",
        "Założę zadanie z raportem i wyślę to Oli.",
        "Czekam na Tomka z danymi, ale zadanie założę już dziś.",
        "Założę to zadanie na prośbę Oli.",
        "Zadanie o uprawnieniach założę po rozmowie z Olą.",
        "Zapiszę ticket, że liczymy na Tomka przy wdrożeniu.",
        "I'll update Ola's ticket with the logs.",
        "I'll file the ticket and send it to Ola.",
        "I'll file a ticket, because the release depends on Tomek.",
        "Let me file the bug Ola reported.",
    ]

    @Test(arguments: own)
    func theSpeakersOwnTaskStaysTheirs(_ line: String) throws {
        #expect(try card(line, proposed: "Marta").names("assignee") == ["Marta"], "\(line)")
    }

    /// Also where the words say the speaker takes it: the writer names somebody else, so nobody is sure.
    @Test(arguments: [
        ("Wezmę to sama i założę ticket.", "Tomek"), ("Założę ticket na eksport.", "Ola"),
        // Somebody who is not in the meeting, said or not.
        ("Założę ticket na eksport, zrobi go Kuba z finansów.", "Kuba"), ("Założę ticket na eksport.", "Kuba"),
        ("Założę ticket na eksport i przypiszę go Kubie.", "Kuba"),
        // Two people, or nothing that can be read as one.
        ("Założę ticket na eksport.", "Tomek i Ola"),
    ])
    func somebodyTheWordsDoNotBearOutIsAskedAbout(_ line: String, _ proposed: String) throws {
        expectAsks(try card(line, proposed: proposed), line)
    }

    /// Words that give the task to the person the writer named ask nothing.
    @Test(arguments: [
        ("Zakładam zadanie na cennik i daję je Oli.", "Ola"), ("Zrobi to Tomek.", "Tomek"),
        ("I'll open a ticket and assign it to Ola.", "Ola"), ("Założę ticket dla Tomka.", "Tomek"),
    ])
    func aPersonTheWordsBearOutStaysOnTheCard(_ line: String, _ proposed: String) throws {
        #expect(try card(line, proposed: proposed).names("assignee") == [proposed], "\(line)")
    }

    /// Somebody else's words that give the user the task: the card stays and asks.
    @Test(arguments: [
        "Marta, założę ticket na eksport i przypiszę ci go.",
        "Założę ticket na eksport i przypiszę go Marcie.",
        "Marta, I'll file a ticket for the export and assign it to you.",
    ])
    func aTaskSomebodyElseGivesTheUserIsNotLost(_ line: String) throws {
        for proposed in ["Marta", nil] {
            expectAsks(try card(line, proposed: proposed, speaker: Fixture.tomek), line)
        }
    }

    /// With no name from the writer a task is nobody's, also in the speaker's plainest promise.
    @Test(arguments: [
        "Założę ticket.", "Ja to zrobię.", "I'll create a task for it.", "To trzeba założyć.", "Ticket na to.",
        "Someone should file it.", "Zrobię ticket na powiadomienia i podepnę go pod Tomka.",
    ])
    func aTaskNobodyWasNamedForAsks(_ line: String) throws {
        expectAsks(try card(line, proposed: nil), line)
    }

    /// A writer's "ja" or "me" names the speaker.
    @Test(arguments: ["Marta", "ja", "me"])
    func theWriterNamingTheSpeakerIsEnough(_ proposed: String) throws {
        #expect(try card("Ticket na to.", proposed: proposed).names("assignee") == ["Marta"], "\(proposed)")
    }

    /// Mails are as they were: nobody "does" one but the one who promised it.
    @Test func aMailWithoutANameIsNotAsked() throws {
        let mail = Fixture.action("mail", "google", "Trzeba wysłać ofertę", title: "Oferta", ["to": ["Ola"]])
        let outcome = try Fixture.pipeline([(Fixture.marta, "Trzeba wysłać ofertę do Oli.")])
            .detect([Fixture.answer([mail])])
        let action = try #require(outcome.actions.first)
        #expect(action.names("to") == ["Ola"])
    }

    private func people(_ lines: [(String, String?)]) throws -> [[String]] {
        let tasks = lines.map { line, assignee in
            Fixture.action(
                "task", "jira", String(line.dropLast()), title: "Eksport", assignee.map { ["assignee": $0] } ?? [:])
        }
        let outcome = try Fixture.pipeline(lines.map { (Fixture.marta, $0.0) }).detect([Fixture.answer(tasks)])
        return outcome.actions.map { $0.names("assignee") }
    }

    /// Of two mentions of one task, the one the writer named somebody for answers the one it did not.
    @Test func aMentionThatSaysWhoAnswersTheOther() throws {
        let promise = "Założę ticket na eksport."
        let nobody = "To trzeba założyć, ten eksport."
        #expect(try people([(promise, "ja"), (nobody, nil)]) == [["Marta"]])
        #expect(try people([(nobody, nil), (promise, "Marta")]) == [["Marta"]])
        #expect(try people([("Ola założy ticket na eksport.", "Ola"), (nobody, nil)]) == [["Ola"]])
        #expect(try people([(promise, nil), (nobody, nil)]) == [[]])
    }

    /// Words that give the task to somebody are not answered by an earlier person, though the writer named nobody.
    @Test func anEarlierPersonDoesNotFillWordsThatNameAnother() throws {
        #expect(
            try people([("Założę ticket na eksport.", "ja"), ("Przypiszę eksport Tomkowi.", nil)]) == [[]])
    }

    /// A card for a line of Marta, the user, with the given people in the meeting, as a writer's name is taken.
    private func trustedCard(
        _ line: String, assignee: String, trusted: Bool, people: [String] = ["Tomek", "Ola"]
    ) throws -> ActionGuard.Guarded {
        let speakers =
            [ActionTestFixtures.speaker("marta", "Marta", isSelf: true, channel: .mic)]
            + people.map { ActionTestFixtures.speaker($0.lowercased(), $0, channel: .system) }
        let meeting = ActionGuard.Meeting(
            date: ActionTestFixtures.day(2026, 11, 18), speakers: speakers,
            utterances: [ActionGuard.Utterance(id: 1, speakerID: "marta", speaker: "Marta", text: line)],
            trustsNameInQuote: trusted)
        let proposal = ActionGuard.Proposal(
            kind: .task, quote: String(line.dropLast()), speaker: "Marta", title: "Ticket",
            assignee: ActionPerson(name: assignee))
        return try #require(ActionGuard(meeting: meeting).check([proposal]).kept.first)
    }

    @Test(arguments: [
        ("Założę zadanie na testy wydajności, właścicielem będzie Ola.", "Ola"),
        ("Zrobię ticket na powiadomienia i podepnę go pod Tomka.", "Tomek"),
        ("Ten ticket o integracji zapisuję na Olę, ona zna temat.", "Ola"),
        ("Założę zadanie z aktualizacją cennika, ale robi je Tomek.", "Tomek"),
        ("I'll create the task and put Ola as the owner.", "Ola"),
        ("I'll raise a ticket for the search lag and have Tomek look at it.", "Tomek"),
        ("Założę zadanie z fakturami, zajmie się tym Tomek.", "Tomek"),
        ("Tomek, dopiszę ci zadanie z mapą strony.", "Tomek"),
        ("Zrobię ticket dla Oli na nowe ikony.", "Ola"),
        ("Utworzę zadanie na szkolenie, prowadzi je Ola.", "Ola"),
        ("I'll put a card on the board for the audit, that's Ola's area.", "Ola"),
        ("Ola will take the pricing task, I'll file it today.", "Ola"),
    ])
    func aTrustedNameTheQuoteSaysIsEnough(_ line: String, _ who: String) throws {
        let trusted = try trustedCard(line, assignee: who, trusted: true)
        #expect(trusted.proposal.assignee?.name == who && !trusted.asksWhoDoesIt, "\(line)")
        let other = try trustedCard(line, assignee: who, trusted: false)
        #expect(other.proposal.assignee == nil && other.asksWhoDoesIt, "\(line)")
    }

    @Test(arguments: [
        ("Założę zadanie, właścicielem będzie Julia.", "Julia", ["Julia", "Julian"]),
        ("Założę zadanie, właścicielem będzie Ola.", "Ola", ["Ola", "Olek"]),
        ("Założę zadanie, właścicielem będzie Ola.", "Ola", ["Ola Kwiat", "Ola Bąk"]),
        ("Założę ticket na eksport, zrobi go Kuba z finansów.", "Kuba", ["Tomek", "Ola"]),
        ("Założę zadanie, właścicielem będzie Marek.", "Marek", ["Tomek", "Ola", "Mara"]),
        ("Założę ticket, niech ona to domknie.", "Ola", ["Tomek", "Ola"]),
        ("Założę zadanie dla Tomka i Oli.", "Tomek i Ola", ["Tomek", "Ola"]),
        // A second person in the quote, or the name in a question.
        ("Założę ticket, zrobi go Ola albo Tomek.", "Ola", ["Tomek", "Ola"]),
        ("Założę ticket, zrobi go Ola albo Tomek.", "Tomek", ["Tomek", "Ola"]),
        ("Założę ticket i przypiszę go Oli i Tomkowi.", "Ola", ["Tomek", "Ola"]),
        ("Zapytam Tomka, czy weźmie ten ticket.", "Tomek", ["Tomek", "Ola"]),
        // Two people of one name, which the writer gave in another case.
        ("Założę zadanie i przypiszę je Agnieszce.", "Agnieszce", ["Agnieszka Kwiat", "Agnieszka Bąk"]),
        // The words name somebody else than the name in the quote.
        ("Ola prosiła o ticket, ale wezmę to sama.", "Ola", ["Tomek", "Ola"]),
    ])
    func anUnclearNameIsAskedAboutWhoeverWroteIt(_ line: String, _ who: String, _ people: [String]) throws {
        for trusted in [true, false] {
            let card = try trustedCard(line, assignee: who, trusted: trusted, people: people)
            #expect(card.proposal.assignee == nil && card.asksWhoDoesIt, "\(line) \(trusted)")
        }
    }

    /// The known cost of trusting a name: the words do not say what the person is to the task. A writer that names the
    /// one who asked for it puts them on the card.
    @Test func aTrustedNameOfTheOneWhoAskedStandsOnTheCard() throws {
        let line = "Tomek prosił, żebym założyła ticket na eksport."
        #expect(try trustedCard(line, assignee: "Tomek", trusted: true).proposal.assignee?.name == "Tomek")
        #expect(try trustedCard(line, assignee: "Tomek", trusted: false).asksWhoDoesIt)
    }

    /// Also a trusted name does not give the user a task from somebody else's words without a question.
    @Test func aTrustedNameOfTheUserSaidByAnotherAsks() throws {
        let speakers = [
            ActionTestFixtures.speaker("marta", "Marta", isSelf: true, channel: .mic),
            ActionTestFixtures.speaker("tomek", "Tomek", channel: .system),
        ]
        let meeting = ActionGuard.Meeting(
            date: ActionTestFixtures.day(2026, 11, 18), speakers: speakers,
            utterances: [
                ActionGuard.Utterance(id: 1, speakerID: "tomek", speaker: "Tomek", text: "Właścicielem będzie Marta.")
            ], trustsNameInQuote: true)
        let proposal = ActionGuard.Proposal(
            kind: .task, quote: "Właścicielem będzie Marta", speaker: "Tomek", title: "Ticket",
            assignee: ActionPerson(name: "Marta"))
        let kept = try #require(ActionGuard(meeting: meeting).check([proposal]).kept.first)
        #expect(kept.proposal.assignee == nil && kept.asksWhoDoesIt)
    }

    /// A name like the speaker's own is nobody's in particular.
    @Test func aNameAlikeTheSpeakersIsAskedAbout() throws {
        let speakers = [
            ActionTestFixtures.speaker("olek", "Olek", isSelf: true, channel: .mic),
            ActionTestFixtures.speaker("ola", "Ola", channel: .system),
        ]
        let meeting = ActionGuard.Meeting(
            date: ActionTestFixtures.day(2026, 11, 18), speakers: speakers,
            utterances: [
                ActionGuard.Utterance(id: 1, speakerID: "olek", speaker: "Olek", text: "Właścicielem będzie Ola.")
            ], trustsNameInQuote: true)
        let proposal = ActionGuard.Proposal(
            kind: .task, quote: "Właścicielem będzie Ola", speaker: "Olek", title: "Ticket",
            assignee: ActionPerson(name: "Ola"))
        let kept = try #require(ActionGuard(meeting: meeting).check([proposal]).kept.first)
        #expect(kept.proposal.assignee == nil && kept.asksWhoDoesIt)
    }

    /// "Ola" of a speaker "Ola Kwiat" is that speaker, unless another Ola is in the meeting.
    @Test func theSpeakersFirstNameIsTheSpeaker() throws {
        func assignee(_ others: [String]) throws -> String? {
            let speakers =
                (["Ola Kwiat"] + others).map { ActionTestFixtures.speaker($0.lowercased(), $0, channel: .system) }
                + [ActionTestFixtures.speaker("marta", "Marta", isSelf: true, channel: .mic)]
            let meeting = ActionGuard.Meeting(
                date: ActionTestFixtures.day(2026, 11, 18), speakers: speakers,
                utterances: [
                    ActionGuard.Utterance(
                        id: 1, speakerID: speakers[0].id, speaker: speakers[0].label, text: "Założę ticket.")
                ])
            let proposal = ActionGuard.Proposal(
                kind: .task, quote: "Założę ticket", speaker: "Ola Kwiat", title: "Ticket",
                assignee: ActionPerson(name: "Ola"))
            return try #require(ActionGuard(meeting: meeting).check([proposal]).kept.first).proposal.assignee?.name
        }
        #expect(try assignee(["Tomek"]) == "Ola Kwiat")
        #expect(try assignee(["Ola Bąk"]) == nil)
    }

    /// "Przypiszę go Oli", said by an "Ola Kwiat", is another Ola, one who is not in the meeting.
    @Test(arguments: [
        "Założę ticket na mapę i przypiszę go Oli.", "Założę ticket na mapę i dam go Oli z finansów.",
    ])
    func aTaskGivenToTheSpeakersOwnFirstNameAsks(_ line: String) throws {
        let speakers = [
            ActionTestFixtures.speaker("ola", "Ola Kwiat", isSelf: true, channel: .mic),
            ActionTestFixtures.speaker("tomek", "Tomek", channel: .system),
        ]
        let meeting = ActionGuard.Meeting(
            date: ActionTestFixtures.day(2026, 11, 18), speakers: speakers,
            utterances: [ActionGuard.Utterance(id: 1, speakerID: "ola", speaker: "Ola Kwiat", text: line)])
        let proposal = ActionGuard.Proposal(
            kind: .task, quote: String(line.dropLast()), speaker: "Ola Kwiat", title: "Ticket",
            assignee: ActionPerson(name: "Ola"))
        let kept = try #require(ActionGuard(meeting: meeting).check([proposal]).kept.first)
        #expect(kept.proposal.assignee == nil && kept.asksWhoDoesIt, "\(line)")
    }
}
