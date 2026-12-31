import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// The ways the wrong person could get onto a task (LIN-124). Marta is the user; the writer is Claude, whose name for
/// a person the quote says is trusted. No name is real.
struct ActionWrongPersonTests {
    private typealias Fixture = PipelineFixtures

    /// The card of the one task `line`, said by the user in a meeting with `others`, the writer naming `proposed`.
    private func card(
        _ line: String, proposed: String?, others: [String] = ["Tomek"], said speaker: String = "Marta",
        english: Bool = false, target: String = "jira"
    ) throws -> DetectedAction {
        let speakers =
            [MeetingDocument.Speaker(id: 1, label: "Marta", isSelf: true, channel: .mic)]
            + others.enumerated().map {
                MeetingDocument.Speaker(id: Int64($0.offset + 2), label: $0.element, isSelf: false, channel: .system)
            }
        let filler =
            english
            ? "Right, let us go through the open points for this week."
            : "Dobrze, to przejdźmy przez listę otwartych spraw na ten tydzień."
        let id = try #require(speakers.first { $0.label == speaker }?.id)
        let lines: [(Int64?, String)] = speakers.map { ($0.id, filler) } + [(id, line)]
        let task = Fixture.action(
            "task", target, String(line.dropLast()), speaker: speaker, title: "Zadanie",
            proposed.map { ["assignee": $0] } ?? [:])
        let document = Fixture.document(lines, speakers: speakers)
        let pipeline = Fixture.pipeline(
            document, targets: [Fixture.jira, Fixture.hubspot], trustsNameInQuote: true)
        let outcome = try pipeline.detect([Fixture.answer([task])])
        return try #require(outcome.actions.first, "\(line)")
    }

    private func expectAsks(_ card: DetectedAction, _ line: String) {
        #expect(card.names("assignee") == [], "\(line)")
        #expect(card.content.readiness == .needsYou, "\(line)")
    }

    /// A name that is only like theirs is not offered as theirs either.
    private func expectNobodySuggested(_ card: DetectedAction, _ line: String) {
        #expect(card.content.flags.suggestedOwnerID != "2", "\(line)")
        #expect(card.content.flags.suggestedPeople?.isEmpty ?? true, "\(line)")
    }

    // MARK: Somebody who is not in the meeting does it

    @Test(arguments: [
        "Kasia założy ticket do piątku.", "Ticket założy Kasia.", "Kasia ma to zrobić do piątku.",
        "Kasia się tym zajmie w piątek.", "Założę ticket, a Kasia go zrobi.", "Kasi to przypiszę.",
        "To jest po stronie Kasi.", "Kubie dam to zadanie.", "Kasia, załóż na to ticket.",
    ])
    func anAbsentPersonWhoDoesItIsAskedAbout(_ line: String) throws {
        for proposed in ["Marta", "ja"] {
            expectAsks(try card(line, proposed: proposed), line)
        }
    }

    @Test(arguments: [
        "Kate will file the ticket by Friday.", "Kate files the ticket today.", "Kate takes it.",
        "Kate is on it.", "Kate's going to file it.", "I'll open a ticket and Kate will pick it up.",
        "Over to Kate on the export ticket.",
    ])
    func anAbsentPersonWhoDoesItIsAskedAboutInEnglish(_ line: String) throws {
        for proposed in ["Marta", "me"] {
            expectAsks(try card(line, proposed: proposed, english: true), line)
        }
    }

    /// A word that only begins the sentence, or a name that does not do the task, asks nothing.
    @Test(arguments: [
        "Potem założę ticket na eksport.", "Jutro zrobię ticket na powiadomienia.", "Dobra, założę ticket.",
        "Ticket założę jeszcze dziś.", "Zadanie o eksporcie założę jutro.", "Kasia o to prosiła, więc założę ticket.",
        "Teraz założę ticket, bo Kasia czeka.", "Czekam na Kasię z danymi, ale ticket założę dziś.",
        "Widzę zgłoszenie od klienta, założę ticket.", "Ubezpieczenie biorę ja wpisuje sobie jako zadanie.",
        "Parter zrobiony, założę ticket na piętro.", "Wiesz co daj to mnie, założę ticket.",
        "Bardzo proszę, założę ticket.",
        "Kadry proszę, a ticket założę dziś.",
        "Ha no proszę, założę ticket.",
    ])
    func aWordThatDoesNothingAsksNothing(_ line: String) throws {
        #expect(try card(line, proposed: "Marta").names("assignee") == ["Marta"], "\(line)")
    }

    @Test(arguments: [
        "Sure, I'll file the ticket.", "This will take a while, so I'll file the ticket.",
        "Kate asked for it, so I'll file the ticket.", "Later I'll add the task.", "Trust me I'll file the ticket.",
    ])
    func aWordThatDoesNothingAsksNothingInEnglish(_ line: String) throws {
        #expect(try card(line, proposed: "Marta", english: true).names("assignee") == ["Marta"], "\(line)")
    }

    /// The words hold no promise the guard reads, and in Jira that alone asks (`ActionUntakenTaskTests`): these are
    /// read for a task of another app, where only the rule about somebody outside the meeting could ask.
    @Test(arguments: [
        "Sure will do it.", "We will file the ticket.", "Ticket will be filed by me today.",
        "Tell you what I'll file a ticket myself.",
    ])
    func aWordThatDoesNothingIsNoOutsiderInEnglish(_ line: String) throws {
        let card = try card(line, proposed: "Marta", english: true, target: "hubspot")
        #expect(card.names("assignee") == ["Marta"], "\(line)")
    }

    /// The participant the words give it to stays, also after a word that is no name.
    @Test(arguments: [
        "Zadanie założy Tomek.", "Potem Tomek założy ticket.", "Ticket zrobi Tomek.",
        "Ticket w systemie Jira dam Tomkowi.",
    ])
    func aParticipantAfterAnOrdinaryWordStays(_ line: String) throws {
        #expect(try card(line, proposed: "Tomek").names("assignee") == ["Tomek"], "\(line)")
    }

    // MARK: Somebody who is not in the meeting does it, with a verb on no list

    @Test(arguments: [
        "wymieni czujnik", "zamówi części", "zadzwoni do klienta", "ustali termin", "wdroży poprawkę", "kupi śruby",
        "przelutuje płytkę", "obdzwoni serwisy", "zarchiwizuje faktury", "w piątek odkurzy magazyn",
        "powinna to odkręcić", "ma wymienić czujnik", "będzie pilnować dostawy", "się nad tym pochyli",
    ])
    func anAbsentSubjectAsksWhateverTheVerbIs(_ verb: String) throws {
        for line in ["Kasia \(verb).", "Kasia \(verb), Tomek o to prosił."] {
            for proposed in ["Marta", "Tomek"] {
                expectAsks(try card(line, proposed: proposed), "\(line) \(proposed)")
            }
        }
    }

    @Test(arguments: [
        "swap the sensor", "order the parts", "deploy the patch", "re-solder the board", "chase the vendor",
        "babysit the rollout", "sort it out",
    ])
    func anAbsentSubjectAsksWhateverTheVerbIsInEnglish(_ verb: String) throws {
        let lines = [
            "Kate will \(verb).", "Kate has to \(verb), Tom asked for it.", "Kate should \(verb), Tom asked for it.",
            "Kate is going to \(verb), Tom asked for it.", "Kate'll \(verb), Tom asked for it.",
        ]
        for line in lines {
            for proposed in ["Marta", "Tom"] {
                let card = try card(line, proposed: proposed, others: ["Tom"], english: true)
                expectAsks(card, "\(line) \(proposed)")
            }
        }
    }

    @Test(arguments: [
        "Kate deploys the patch, Tom asked for it.", "Kate's auditing the logs, Tom asked for it.",
        "I asked Kate to swap the sensor.", "I asked Kate to re-solder the board, Tom is waiting.",
        "Let's have Kate swap the sensor.", "I'll get Kate to babysit the rollout.",
        "Tom suggested that Kate orders the part.", "Tom said that Kate will babysit the rollout.",
        "Kate probably swaps the sensor, Tom asked for it.",
    ])
    func anAbsentPersonWhoIsAskedOrDoesItIsAskedAboutInEnglish(_ line: String) throws {
        for proposed in ["Marta", "Tom"] {
            expectAsks(try card(line, proposed: proposed, others: ["Tom"], english: true), "\(line) \(proposed)")
        }
    }

    @Test(arguments: [
        "Powiem Kasi, żeby wymieniła czujnik.", "Dam znać Kasi, żeby obdzwoniła serwisy.",
        "Tomek chciał, żeby Kasia obdzwoniła serwisy.", "Czujnik wymieni Kasia, Tomek o to prosił.",
        "Kasia Wróbel wymieni czujnik, Tomek o to prosił.",
        // "Że" is no preposition "ze", and "to" and "a" are no English words here.
        "Tomek mówił, że Kasia wymieni czujnik.", "Tomek zaproponował, że Kasia przygotuje raport.",
        "Tomek nalega, że to Kasia odkurzy magazyn.", "Tomek chce, żeby to Kasia wdrożyła poprawkę.",
        "A Kasia przelutuje płytkę, Tomek czeka.", "Czujnik wymieni Kasia, Tomek tylko za niego zapłaci.",
        "Ja zapłacę, a czujnik wymieni Kasia.", "Wymieni to Kasia, ja podam numer.",
    ])
    func anAbsentPersonWhoIsToDoItIsAskedAbout(_ line: String) throws {
        for proposed in ["Marta", "Tomek"] {
            expectAsks(try card(line, proposed: proposed), "\(line) \(proposed)")
        }
    }

    /// Something else that the writer's person does, or a name in the middle of a sentence, is no thing that was
    /// taken up.
    @Test(arguments: [
        "Kasia wymieni czujnik, Tomek sprawdzi rachunki.", "Słuchaj, Kasia wymieni czujnik, Tomek to sprawdzi.",
    ])
    func anotherTaskOfTheWritersPersonLeavesTheAbsentOneAskedAbout(_ line: String) throws {
        expectAsks(try card(line, proposed: "Tomek"), line)
    }

    /// The absent one does not do the task, or the subject is a thing and the writer's person does something.
    @Test(arguments: [
        ("Tomek wymieni czujnik, Kasia o to prosiła.", "Tomek"),
        ("Tomek zamówi część, bo Kasia nie zdążyła.", "Tomek"), ("Tomek zamówi część dla Kasi.", "Tomek"),
        ("Tomek zapyta Kasię o numer części.", "Tomek"), ("Serwer pada, Tomek to sprawdzi.", "Tomek"),
        ("Eksport się wysypuje, naprawię to.", "Marta"), ("Potem przelutuję płytkę.", "Marta"),
        // A past form, a preposition and letters in capitals are no names.
        ("Dostałam zapytanie o kalendarze.", "Marta"), ("Przy okazji zadzwonię do klienta.", "Marta"),
        ("API zwraca błąd, zadzwonię tam.", "Marta"),
        ("Tomek zamówi część, Kasia nie prowadzi magazynu.", "Tomek"),
        ("Od Marka przyjdzie paczka, odbiorę ją.", "Marta"),
    ])
    func aWordThatIsNoOutsiderDoingItAsksNothing(_ line: String, _ proposed: String) throws {
        #expect(try card(line, proposed: proposed).names("assignee") == [proposed], "\(line)")
    }

    /// The words hold no promise the guard reads, and in Jira that alone asks (`ActionUntakenTaskTests`): these are
    /// read for a task of another app, where only the rule about somebody outside the meeting could ask.
    @Test(arguments: [
        ("Domofony w trzeciej klatce też nie działają.", false), ("Allergy cards are out of date.", true),
        // "Them" are the cards, and the card cannot know that.
        ("Stripe rejects the cards, I'll chase them.", true),
    ])
    func aThingThatReadsLikeANameIsNoOutsider(_ line: String, _ english: Bool) throws {
        let card = try card(line, proposed: "Marta", others: ["Tom"], english: english, target: "hubspot")
        #expect(card.names("assignee") == ["Marta"], "\(line)")
    }

    @Test(arguments: [
        ("Tom will order the part since Kate is away.", "Tom"), ("Tom will ask Kate for the part number.", "Tom"),
        ("I'll send the numbers to Kate.", "Marta"), ("I'll have the numbers ready for Kate.", "Marta"),
        ("Billing will be fixed by me.", "Marta"), ("Kate will not be there, I'll file the ticket.", "Marta"),
        ("I'll tidy up the Jira boards.", "Marta"),
    ])
    func aWordThatIsNoOutsiderDoingItAsksNothingInEnglish(_ line: String, _ proposed: String) throws {
        let card = try card(line, proposed: proposed, others: ["Tom"], english: true)
        #expect(card.names("assignee") == [proposed], "\(line)")
    }

    // MARK: A word stands first and a participant ends the clause

    /// "Paweł poprawi, Tomek" with its comma lost: a thing cannot be told from a name here, so the card asks.
    @Test(arguments: [
        "Paweł poprawi Tomek.", "Marek przejmuje Tomek.", "Eksport poprawi Tomek.", "Raport przygotuje Tomek.",
    ])
    func aFirstWordThatMayBeANameIsAskedAbout(_ line: String) throws {
        expectAsks(try card(line, proposed: "Tomek"), line)
    }

    // MARK: The writer names the one who only asked

    /// Somebody else does it; Tomek, whom the writer names, asked for it, reported it or waits for it.
    @Test(arguments: [
        "Kasia założy ticket, Tomek o to prosił.", "Tomek prosił, żeby Kasia założyła ticket.",
        "Tomek o to prosił, ale ticket założy Kasia.", "Ticket założy Kasia, Tomek czeka na wynik.",
        "Tomek zgłosił błąd, a Kasia go naprawi.", "Tomek poprosił Kasię o założenie ticketu.",
        "Poproś Kasię, żeby założyła ticket, Tomek czeka.", "Kasia się tym zajmie, Tomek o tym wspominał.",
        "Kasię poprosiłem o założenie ticketu, Tomek czeka.", "Kasię prosi o założenie ticketu Tomek.",
        "Tomek Kasię prosi o ticket.", "Teraz Kasię czeka założenie ticketu, Tomek o tym wie.",
        "Marka poprosiłem o założenie ticketu, Tomek czeka.",
    ])
    func theOneWhoAskedIsNotTheOneWhoDoes(_ line: String) throws {
        expectAsks(try card(line, proposed: "Tomek"), line)
    }

    @Test(arguments: [
        "Kate will file it, Tom asked for it.", "Tom asked Kate to file it.", "Tom is waiting, Kate takes it.",
        "Tom reported it and Kate will fix it.", "Tom told Kate to file the ticket.", "Tom wants Kate to file it.",
    ])
    func theOneWhoAskedIsNotTheOneWhoDoesInEnglish(_ line: String) throws {
        expectAsks(try card(line, proposed: "Tom", others: ["Tom"], english: true), line)
    }

    /// The participant who is asked is not replaced by the speaker the writer names.
    @Test(arguments: [
        ("Kate asked Tom to file it.", "Tom"), ("Kasia prosiła, żeby Tomek założył ticket.", "Tomek"),
        ("Kasia poprosiła Tomka o założenie ticketu.", "Tomek"), ("I asked Tom to check the export.", "Tom"),
        ("Kate told Tom to send the report.", "Tom"),
    ])
    func theAskedParticipantIsNotReplacedByTheSpeaker(_ line: String, _ asked: String) throws {
        let card = try card(line, proposed: "Marta", others: [asked], english: asked == "Tom")
        expectAsks(card, line)
    }

    /// Another participant does it: the card asked before and still does.
    @Test(arguments: ["Ola założy ticket, Tomek o to prosił.", "Tomek poprosił Olę o założenie ticketu."])
    func anotherParticipantDoesWhatWasAskedFor(_ line: String) throws {
        expectAsks(try card(line, proposed: "Tomek", others: ["Tomek", "Ola"]), line)
    }

    /// The writer's person does it; the absent one only asked, waits or is reported.
    @Test(arguments: [
        "Tomek założy ticket, Kasia o to prosiła.", "Kasia o to prosiła, więc Tomek założy ticket.",
        "Kasia prosiła, żeby Tomek założył ticket.", "Ticket założy Tomek, Kasia czeka.",
        "Kasia poprosiła Tomka o założenie ticketu.", "Kasia zgłosiła błąd, Tomek go naprawi.",
    ])
    func theOneWhoDoesStaysBesideTheOneWhoAsked(_ line: String) throws {
        #expect(try card(line, proposed: "Tomek").names("assignee") == ["Tomek"], "\(line)")
    }

    @Test(arguments: [
        "Tom will file it, Kate asked for it.", "Kate asked Tom to file it.", "Kate is waiting, Tom takes it.",
    ])
    func theOneWhoDoesStaysBesideTheOneWhoAskedInEnglish(_ line: String) throws {
        let card = try card(line, proposed: "Tom", others: ["Tom"], english: true)
        #expect(card.names("assignee") == ["Tom"], "\(line)")
    }

    // MARK: A name that is only like a participant's

    /// The words, the writer's name, and the one participant beside Marta whose name is only like it.
    @Test(arguments: [
        ("Simon założy ticket.", "Simon", "Simone"), ("Simon założy ticket.", "Marta", "Simone"),
        ("Paul założy ticket.", "Paula", "Paula"), ("Paul założy ticket.", "Paul", "Paula"),
        ("Paul założy ticket.", "Marta", "Paula"), ("Daniela założy ticket.", "Daniela", "Daniel"),
        ("Daniela założy ticket.", "Marta", "Daniel"), ("Daniel założy ticket.", "Daniel", "Daniela"),
        ("Daniel założy ticket.", "Marta", "Daniela"), ("Założę ticket dla Simona.", "Marta", "Simone"),
        ("Przypiszę to Danielowi.", "Daniela", "Daniel"), ("Zrobię to z Danielą.", "Daniel", "Daniel"),
    ])
    func aSimilarNameIsNotTheParticipant(_ line: String, _ proposed: String, _ participant: String) throws {
        let card = try card(line, proposed: proposed, others: [participant])
        expectAsks(card, line)
        if proposed != participant { expectNobodySuggested(card, line) }
    }

    @Test(arguments: [
        ("Simon will file the ticket.", "Simon", "Simone"), ("Daniela will file it.", "Daniela", "Daniel"),
        ("Daniel will file it.", "Daniel", "Daniela"), ("Kat will file it.", "Kat", "Kate"),
        ("Paul will file it.", "Paul", "Paula"), ("Ali will file it.", "Ali", "Alia"),
    ])
    func aSimilarNameIsNotTheParticipantInEnglish(_ line: String, _ proposed: String, _ participant: String) throws {
        let card = try card(line, proposed: proposed, others: [participant], english: true)
        expectAsks(card, line)
        if proposed != participant { expectNobodySuggested(card, line) }
    }

    /// The writer's name that is only like the speaker's own does not put the speaker on the card.
    @Test(arguments: [("Daniel", "Daniela"), ("Simone", "Simon"), ("Paula", "Paul")])
    func aSimilarNameIsNotTheSpeaker(_ said: String, _ proposed: String) throws {
        for (line, english) in [("Założę ticket na eksport.", false), ("I'll file the ticket.", true)] {
            expectAsks(
                try card(line, proposed: proposed, others: [said], said: said, english: english),
                "\(line) \(said)")
        }
    }

    @Test(arguments: [
        ("Przypiszę to Danielowi.", "Daniel", "Daniel"), ("Przypiszę to Danieli.", "Daniela", "Daniela"),
        ("Daniel założy ticket.", "Daniel", "Daniel"), ("Daniela założy ticket.", "Daniela", "Daniela"),
        ("Założę ticket dla Pauli, prosił o to Paul.", "Paula", "Paula"),
        ("Przypiszę to Tomkowi.", "Tomkowi", "Tomek"), ("Przypiszę to Kamili.", "Kamila", "Kamila"),
        ("Simone założy ticket.", "Simone", "Simone"), ("Przypiszę to na Daniela.", "Daniel", "Daniel"),
    ])
    func theParticipantsOwnNameInAnyCaseStays(_ line: String, _ proposed: String, _ participant: String) throws {
        let card = try card(line, proposed: proposed, others: [participant])
        #expect(card.names("assignee") == [participant], "\(line)")
    }

    /// "Paul założy ticket", said by Paula: somebody else does it, although Paula has a name like theirs.
    @Test func anAbsentPersonWithANameLikeTheSpeakersDoesIt() throws {
        let line = "Paul założy ticket."
        expectAsks(try card(line, proposed: "Paula", others: ["Paula"], said: "Paula"), line)
    }

    @Test func somebodyElsesMentionLeavesTheSpeakersOwnTask() throws {
        let line = "Paul o to prosił, więc założę ticket."
        let card = try card(line, proposed: "Paula", others: ["Paula"], said: "Paula")
        #expect(card.names("assignee") == ["Paula"])
    }

    // MARK: An earlier mention of another person

    /// The card of one task said twice by the user: each line with the writer's name for who does it.
    private func joined(
        _ mentions: [(line: String, proposed: String?)], english: Bool = false, target: String = "jira"
    ) throws -> DetectedAction {
        let speakers = [
            MeetingDocument.Speaker(id: 1, label: "Marta", isSelf: true, channel: .mic),
            MeetingDocument.Speaker(id: 2, label: "Kofi", isSelf: false, channel: .system),
        ]
        let filler =
            english
            ? "Right, let us go through the open points for this week."
            : "Dobrze, to przejdźmy przez listę otwartych spraw na ten tydzień."
        let lines: [(Int64?, String)] = speakers.map { ($0.id, filler) } + mentions.map { (1, $0.line) }
        let tasks = mentions.map { mention in
            Fixture.action(
                "task", target, String(mention.line.dropLast()), speaker: "Marta", title: "Regulator",
                mention.proposed.map { ["assignee": $0] } ?? [:])
        }
        let document = Fixture.document(lines, speakers: speakers)
        let pipeline = Fixture.pipeline(
            document, targets: [Fixture.jira, Fixture.hubspot], trustsNameInQuote: true)
        let outcome = try pipeline.detect([Fixture.answer(tasks)])
        #expect(outcome.actions.count == 1, "\(mentions.map(\.line))")
        return try #require(outcome.actions.first)
    }

    /// The card asks, or, where the words take the task over and the writer names the speaker, stands on the speaker.
    private func expectNotTheEarlierOne(_ card: DetectedAction, _ proposed: String?, _ own: String) {
        if proposed != nil, card.names("assignee") == ["Marta"] { return }
        expectAsks(card, "\(own) \(proposed ?? "-")")
    }

    @Test(arguments: [
        "Zrobię to do piątku.", "Ja to zrobię.", "To moje.", "Mam to.", "Ogarnę to.",
    ])
    func somebodyElsesEarlierNameDoesNotFillTheSpeakersPromise(_ own: String) throws {
        for proposed in [nil, "Marta", "ja"] {
            let card = try joined([("Kofi sprawdzi regulator.", "Kofi"), (own, proposed)])
            expectNotTheEarlierOne(card, proposed, own)
        }
    }

    @Test(arguments: [
        "I'll do it by Friday.", "I've got it.", "Leave it with me.", "I'm on it.", "That one's mine.",
    ])
    func somebodyElsesEarlierNameDoesNotFillTheSpeakersPromiseInEnglish(_ own: String) throws {
        for proposed in [nil, "Marta", "me"] {
            let card = try joined(
                [("Kofi will check the regulator.", "Kofi"), (own, proposed)], english: true)
            expectNotTheEarlierOne(card, proposed, own)
        }
    }

    /// The writer names the speaker for the later words, so the earlier person does not stand on the card, whatever the
    /// verb is: none of these is on a list of verbs.
    @Test(arguments: [
        "Zamówię go jutro.", "Wymienię to jutro.", "Jednak ja.", "Nie, to na mnie.", "Kupię go sama.",
        "Podjadę tam w piątek.", "Przelutuję to po południu.", "Dobra, to w piątek.",
    ])
    func somebodyElsesEarlierNameDoesNotStandOverTheWritersSpeaker(_ own: String) throws {
        for proposed in ["Marta", "ja"] {
            let card = try joined([("Kofi sprawdzi regulator.", "Kofi"), (own, proposed)])
            expectNotTheEarlierOne(card, proposed, own)
        }
    }

    @Test(arguments: [
        "I'd rather do it myself.", "Mine.", "Re-soldering it is on my list.", "Count me in for that.",
        "Friday, then.",
    ])
    func somebodyElsesEarlierNameDoesNotStandOverTheWritersSpeakerInEnglish(_ own: String) throws {
        for proposed in ["Marta", "me"] {
            let card = try joined([("Kofi will check the regulator.", "Kofi"), (own, proposed)], english: true)
            expectNotTheEarlierOne(card, proposed, own)
        }
    }

    /// The writer names nobody, and the later words speak of the one who says them.
    @Test(arguments: [
        "Zamówię go jutro.", "Jednak ja.", "Nie, to na mnie.", "Kupię go sama.", "Przelutuję to po południu.",
        "Obdzwoniłem już serwis.", "I'd rather do it myself.", "Mine.", "Count me in for that.",
    ])
    func wordsOfOneselfAreNotFilledByAnEarlierName(_ own: String) throws {
        let english = own.hasPrefix("I") || own.hasPrefix("Mine") || own.hasPrefix("Count")
        let first = english ? "Kofi will check the regulator." : "Kofi sprawdzi regulator."
        expectAsks(try joined([(first, "Kofi"), (own, nil)], english: english), own)
    }

    /// The later words only confirm the earlier person.
    @Test(arguments: ["Dobrze, Kofi to zrobi.", "Dobrze, Kofi to załatwi.", "Czyli Kofi, w piątek."])
    func aLaterConfirmationKeepsTheEarlierPerson(_ line: String) throws {
        let card = try joined([("Kofi sprawdzi regulator.", "Kofi"), (line, "Kofi")])
        #expect(card.names("assignee") == ["Kofi"], "\(line)")
    }

    /// Wishing for it or waiting for it is not taking it.
    @Test(arguments: ["Chcę to mieć na wtorek.", "Czekam z tym do wtorku.", "Proszę o to na wtorek."])
    func aWishOfTheSpeakersLeavesTheEarlierPerson(_ line: String) throws {
        let card = try joined([("Kofi sprawdzi regulator.", "Kofi"), (line, nil)])
        #expect(card.names("assignee") == ["Kofi"], "\(line)")
    }

    /// A mention after the speaker's one does not bring the earlier person back.
    @Test(arguments: ["Zamówię go jutro.", "Dobra, to w piątek."])
    func aLaterMentionKeepsTheQuestionTheWritersSpeakerRaised(_ own: String) throws {
        let card = try joined([
            ("Kofi sprawdzi regulator.", "Kofi"), (own, "Marta"), ("Regulator ma być do piątku.", nil),
        ])
        expectAsks(card, own)
    }

    /// The speaker who files the ticket, or has a look, does not take the task from the one named before.
    @Test(arguments: ["Założę na to ticket.", "Rzucę na to okiem.", "Wpiszę to jako zadanie."])
    func filingTheTicketLeavesTheEarlierPerson(_ own: String) throws {
        let card = try joined([("Kofi sprawdzi regulator.", "Kofi"), (own, nil)])
        #expect(card.names("assignee") == ["Kofi"], "\(own)")
    }

    /// The words that take the task over after somebody else was named.
    @Test func theSpeakerWhoTakesItOverStaysOnIt() throws {
        let card = try joined([("Kofi sprawdzi regulator.", "Kofi"), ("Wezmę to na siebie.", "Marta")])
        // The mentions name different people, so nobody is in the field and the card asks (decision of
        // 2026-12-29).
        #expect(card.names("assignee") == [])
    }

    /// A later mention that only says more about the task does not bring the earlier person back over the promise.
    @Test func aLaterMentionKeepsTheQuestionThePromiseRaised() throws {
        let card = try joined([
            ("Kofi sprawdzi regulator.", "Kofi"), ("Zrobię to do piątku.", nil),
            ("Regulator ma być do piątku.", nil),
        ])
        expectAsks(card, "three")
    }

    @Test func theOtherOrderAndAWordThatPromisesNothingAreAsBefore() throws {
        let reverse = try joined([("Zrobię to do piątku.", nil), ("Kofi sprawdzi regulator.", "Kofi")])
        #expect(reverse.names("assignee") == ["Kofi"])
        let neutral = try joined([("Kofi sprawdzi regulator.", "Kofi"), ("Regulator ma być do piątku.", nil)])
        #expect(neutral.names("assignee") == ["Kofi"])
        // In Jira a user's own name in the third person is no promise, and that alone asks.
        let same = try joined(
            [("Marta sprawdzi regulator.", "Marta"), ("Zrobię to do piątku.", nil)], target: "hubspot")
        #expect(same.names("assignee") == ["Marta"])
    }
}
