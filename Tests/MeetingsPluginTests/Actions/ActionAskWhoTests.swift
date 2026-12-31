import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// A ticket of Linear or Jira with nobody in its person field asks who it is for, always, and then never also who said
/// the words (LIN-54). Marta is the user; two voices on the other side have no name, so nobody knows which of them
/// spoke. No name or sentence is real.
@Suite(.ownThread) struct ActionAskWhoTests {
    private typealias Fixture = PipelineFixtures

    private static let speakers: [MeetingDocument.Speaker] = [
        .init(id: Fixture.marta, label: "Marta", isSelf: true, channel: .mic),
        .init(id: 2, label: "Mówca 1", isSelf: false, channel: .system),
        .init(id: 3, label: "Mówca 2", isSelf: false, channel: .system),
        .init(id: 4, label: "Tomek", isSelf: false, channel: .system),
    ]
    private static let withSurname = speakers.map {
        MeetingDocument.Speaker(
            id: $0.id, label: $0.id == 4 ? "Tomek Lis" : $0.label, isSelf: $0.isSelf, channel: $0.channel)
    }
    private static let targets =
        [ActionTarget(connectorID: ConnectorID(rawValue: "linear"), appName: "Linear", content: .native(.task))]
        + Fixture.google + [Fixture.jira, Fixture.hubspot]
    private static let specs = [
        ActionFieldSpec(id: ActionCardContent.title, label: .verbatim("Title"), type: .text, isRequired: true),
        ActionFieldSpec(id: ActionCardContent.assignee, label: .verbatim("Person"), type: .people),
    ]

    private func detected(
        _ line: String, to target: String, assignee: String?, isTrusted: Bool = true,
        speakers: [MeetingDocument.Speaker] = speakers, after: String = "Dobrze."
    ) throws -> DetectedAction {
        let task = Fixture.action(
            "task", target, line, speaker: "Mówca 1", title: "Zadanie", assignee.map { ["assignee": $0] } ?? [:])
        let document = Fixture.document([(2, line), (3, after)], speakers: speakers)
        let pipeline = Fixture.pipeline(document, targets: Self.targets, trustsNameInQuote: isTrusted)
        return try #require(pipeline.detect([Fixture.answer([task])]).actions.first, "\(line)")
    }

    /// One card of the same ticket promised twice by Marta, the writer naming somebody else each time.
    private func joined(_ mentions: [(line: String, assignee: String)]) throws -> DetectedAction {
        let tasks = mentions.map { mention in
            Fixture.action("task", "linear", mention.line, title: "Ankieta", ["assignee": mention.assignee])
        }
        let document = Fixture.document(mentions.map { (Fixture.marta, $0.line) }, speakers: Self.speakers)
        let pipeline = Fixture.pipeline(document, targets: Self.targets, trustsNameInQuote: true)
        let cards = try pipeline.detect([Fixture.answer(tasks)]).actions
        #expect(cards.count == 1)
        return try #require(cards.first)
    }

    /// The card as a screen gets it, after the given answer of the person field, if any.
    private func shown(
        _ detected: DetectedAction, answer: ActionValue? = nil, speakers meeting: [MeetingDocument.Speaker] = speakers
    ) -> ActionItem {
        let speakers = meeting.map {
            MeetingsStore.SpeakerRow(id: $0.id, label: $0.label, isSelf: $0.isSelf, channel: $0.channel)
        }
        var edits = ActionEdits()
        if let answer { edits.values = [.init(id: ActionCardContent.assignee, value: answer)] }
        var flags = detected.content.flags
        flags.writtenBy = "claude"
        let stored = StoredAction(
            id: 1, uuid: "u", meetingID: 1, meetingUUID: "m", meetingTitle: nil, meetingStartedAt: Fixture.started,
            ordinal: 0, kind: detected.content.kind, connector: detected.content.connector, toolName: nil,
            schemaFingerprint: nil, origin: .detected, state: detected.content.readiness.state, failure: nil,
            title: detected.content.title, quote: detected.evidence.quote,
            quoteSegmentID: detected.evidence.segmentID, quoteStartMs: 0, quoteChannel: .system, quoteSpeakerID: 2,
            speakerID: detected.evidence.speakerID, speakerName: detected.evidence.speakerName,
            speakerRole: detected.evidence.speakerRole, chosenOwner: nil, taskRef: nil,
            proposed: detected.content.fields, edits: edits, flags: flags, receipt: nil, holdUntil: nil,
            startedAt: nil, decidedAt: nil, doneAt: nil, createdAt: Fixture.started, meetingWriter: nil)
        var context = ActionCardContext()
        context.specs = Self.specs
        context.connection = .connected
        return MeetingActionMapping.item(
            stored, speakers: speakers, context: context, selfName: nil, pluginID: PluginID(rawValue: "meetings"),
            changedByUser: answer != nil)
    }

    private func whoQuestions(_ item: ActionItem) -> [ActionQuestion] {
        item.questions.filter { $0.kind == .owner }
    }

    private static let unnamed: [(String, String?)] = [
        ("Ja sobie założę zadanie na ten grafik.", "Mówca 1"),
        ("I'll open a ticket for it and sort it out myself.", "Mówca 1"),
        ("Trzeba to założyć.", nil),
    ]

    @Test(arguments: ["linear", "jira"], unnamed.indices)
    func anEmptyPersonAsksWhoAndNotWhoSaidIt(_ target: String, _ place: Int) throws {
        let (line, assignee) = Self.unnamed[place]
        let card = try detected(line, to: target, assignee: assignee)
        #expect(card.names("assignee") == [], "\(line)")
        #expect(card.content.readiness == .needsYou, "\(line)")
        #expect(card.content.flags.ownerUnknown, "\(line)")
        // "To ja" answers who said it, never whom a ticket is for.
        #expect(card.content.flags.askedOnlyWho != true, "\(line)")
        let item = shown(card)
        #expect(item.state == .needsYou, "\(line)")
        #expect(whoQuestions(item).map(\.field) == [ActionCardContent.assignee], "\(line)")
        #expect(item.speaker?.awaitsChoice == false, "\(line)")
        // Whose words they are stays as unsure as it was.
        #expect(item.speaker?.role == .unsure, "\(line)")
    }

    @Test(arguments: [ActionValue.empty, .people([ActionPerson(name: "Tomek", speakerID: "4")])])
    func theAnswerAboutThePersonIsEnough(_ answer: ActionValue) throws {
        let card = try detected("Ja sobie założę zadanie na ten grafik.", to: "linear", assignee: "Mówca 1")
        let item = shown(card, answer: answer)
        #expect(item.state == .ready)
        #expect(item.questions.isEmpty)
    }

    /// A person on the card: who said the words is asked as before.
    @Test func aCardWithAPersonStillAsksWhoSaidIt() throws {
        // Claude gives the surname and somebody says it, so the name is nobody else's.
        let card = try detected(
            "Tomek założy zadanie na raport.", to: "linear", assignee: "Tomek Lis", speakers: Self.withSurname,
            after: "Tomek Lis też to zobaczy.")
        #expect(card.names("assignee") == ["Tomek Lis"])
        let item = shown(card, speakers: Self.withSurname)
        #expect(item.speaker?.awaitsChoice == true)
        #expect(whoQuestions(item).map(\.field) == [nil])
        #expect(item.state == .needsYou)
    }

    /// A name that only stands in the field as a suggestion (LIN-124) leaves the card asking, as before.
    @Test func aSuggestedPersonStillWaitsForTheClick() throws {
        let card = try detected("Ankietą zajmie się Bogu sław.", to: "linear", assignee: "Bogusław")
        #expect(card.names("assignee") == ["Bogusław"])
        #expect(card.content.flags.suggestedPeople == ["Bogusław"])
        #expect(card.content.readiness == .needsYou)
        let item = shown(card)
        #expect(item.state == .needsYou)
        #expect(whoQuestions(item).map(\.field) == [ActionCardContent.assignee])
        #expect(whoQuestions(item).first?.isSuggestion == true)
        #expect(item.speaker?.awaitsChoice == false)
    }

    /// Only tickets of Linear and Jira: a task of another app and a mail ask as they did.
    @Test func otherCardsAskWhoSaidItAsBefore() throws {
        let task = try detected("Ja sobie założę zadanie na ten grafik.", to: "hubspot", assignee: "Mówca 1")
        #expect(!task.content.flags.ownerUnknown)
        #expect(shown(task).speaker?.awaitsChoice == true)
        let line = "Jutro wyślę ofertę do Tomka."
        let mail = Fixture.action("mail", "google", line, speaker: "Mówca 1", title: "Oferta", ["to": ["Tomek"]])
        let document = Fixture.document([(2, line), (3, "Dobrze.")], speakers: Self.speakers)
        let outcome = try Fixture.pipeline(document, targets: Self.targets).detect([Fixture.answer([mail])])
        let sent = try #require(outcome.actions.first)
        #expect(!sent.content.flags.ownerUnknown)
        #expect(shown(sent).speaker?.awaitsChoice == true)
    }

    private static let grafik = "Ja sobie założę zadanie na ten grafik."

    private func offered(_ item: ActionItem) -> [String] {
        guard let question = whoQuestions(item).first else { return [] }
        return question.candidates.prefix(question.suggestedCandidates).map(\.name)
    }

    /// "Mówca 1" from Claude, one voice: offered under the question, never written in, and shown by the name the voice
    /// is given later.
    @Test(arguments: ["linear", "jira"]) func aVoiceTheWriterNamesIsOfferedUnderTheQuestion(_ target: String) throws {
        let card = try detected(Self.grafik, to: target, assignee: "Mówca 1")
        #expect(card.names("assignee") == [])
        #expect(card.content.flags.suggestedPeople == nil)
        let item = shown(card)
        #expect(item.state == .needsYou)
        let question = try #require(whoQuestions(item).first)
        #expect(!question.isSuggestion && question.suggestedCandidates == 1 && question.names == ["Mówca 1"])
        #expect(offered(item) == ["Mówca 1"])
        #expect(question.candidates.first?.id == "2")
        // Offered once: not again among the others.
        #expect(question.candidates.count { $0.id == "2" } == 1)
        var named = Self.speakers
        named[1].label = "Kofi"
        let later = shown(card, speakers: named)
        #expect(offered(later) == ["Kofi"] && whoQuestions(later).first?.names == ["Kofi"])
        // A voice that is gone is offered no more.
        #expect(offered(shown(card, speakers: named.filter { $0.id != 2 })) == [])
    }

    @Test(arguments: [
        ("Ja sobie założę zadanie na ten grafik.", "Mówca 7"),
        // A name is no voice label.
        ("Ja sobie założę zadanie na ten grafik.", "Tomek"),
        // The speaker takes it over, and the writer names another voice.
        ("Wezmę to na siebie i założę zadanie.", "Mówca 2"),
    ])
    func noVoiceIsOffered(_ line: String, _ assignee: String) throws {
        let card = try detected(line, to: "linear", assignee: assignee)
        #expect(card.content.flags.offeredPeople == nil, "\(line) \(assignee)")
        #expect(offered(shown(card)) == [])
    }

    @Test func onlyClaudesLabelOfOneVoiceOfATicketIsOffered() throws {
        let other = try detected(Self.grafik, to: "linear", assignee: "Mówca 1", isTrusted: false)
        #expect(other.content.flags.offeredPeople == nil)
        var twice = Self.speakers
        twice[2].label = "Mówca 1"
        let ofTwo = try detected(Self.grafik, to: "linear", assignee: "Mówca 1", speakers: twice)
        #expect(ofTwo.content.flags.offeredPeople == nil)
        let task = try detected(Self.grafik, to: "hubspot", assignee: "Mówca 1")
        #expect(task.content.flags.offeredPeople == nil)
    }

    /// The field has a suggestion of its own (LIN-124) and another mention means a voice: two possible people, both
    /// under the question, none in the field.
    @Test func aSuggestionInTheFieldAndAnotherPersonAreTwo() throws {
        let card = try joined([
            ("Ankietą zajmie się Bogu sław.", "Bogusław"), ("Ticket na ankietę jest potrzebny.", "Mówca 1"),
        ])
        #expect(card.names("assignee") == [])
        #expect(card.content.flags.suggestedPeople == nil)
        let item = shown(card)
        #expect(item.state == .needsYou)
        #expect(offered(item) == ["Bogusław", "Mówca 1"])
        #expect(whoQuestions(item).first?.isSuggestion == false)
    }

    private func voiceNumbers(_ item: ActionItem) -> [Int?] {
        whoQuestions(item).first?.candidates.map(\.unnamedVoice) ?? []
    }

    /// The one voice known to have taken the task carries its number while nobody has named it, so a screen can ask who
    /// it is. Nobody else does: not once it has a name, not the other voices of the meeting, not one of two offered.
    @Test func theOneVoiceWithNoNameThatTookTheTaskCarriesItsNumber() throws {
        let card = try detected(Self.grafik, to: "linear", assignee: "Mówca 1")
        let item = shown(card)
        #expect(voiceNumbers(item).first == 1)
        #expect(voiceNumbers(item).dropFirst().allSatisfy { $0 == nil } && voiceNumbers(item).count > 1)
        var named = Self.speakers
        named[1].label = "Kofi"
        #expect(voiceNumbers(shown(card, speakers: named)).allSatisfy { $0 == nil })
        let nobody = try detected("Trzeba to założyć.", to: "linear", assignee: nil)
        #expect(voiceNumbers(shown(nobody)).allSatisfy { $0 == nil })
        let two = try joined([
            ("Ankietą zajmie się Bogu sław.", "Bogusław"), ("Ticket na ankietę jest potrzebny.", "Mówca 1"),
        ])
        #expect(offered(shown(two)) == ["Bogusław", "Mówca 1"])
        #expect(voiceNumbers(shown(two)).allSatisfy { $0 == nil })
    }

    /// A voice suggested beside a name, once it is called by that name, is that person: one suggestion, not two.
    @Test func aVoiceNamedLikeTheNameBesideItIsSuggestedOnce() throws {
        let card = try joined([
            ("Ankietą zajmie się Bogu sław.", "Bogusław"), ("Ticket na ankietę jest potrzebny.", "Mówca 1"),
        ])
        var named = Self.speakers
        #expect(offered(shown(card, speakers: named)) == ["Bogusław", "Mówca 1"])
        named[1].label = "Bogusław"
        let item = shown(card, speakers: named)
        #expect(offered(item) == ["Bogusław"])
        #expect(whoQuestions(item).first?.candidates.first?.id == "2")
        #expect(whoQuestions(item).first?.candidates.count { $0.name == "Bogusław" } == 1)
        #expect(item.state == .needsYou && item.fields.first { $0.id == ActionCardContent.assignee }?.value == .empty)
        named[1].label = "Kofi"
        #expect(offered(shown(card, speakers: named)) == ["Bogusław", "Kofi"])
    }

    @Test func mentionsThatOfferOneVoiceOfferItOnce() throws {
        let card = try joined([
            ("Ticket na ankietę jest potrzebny.", "Mówca 1"), ("Ta ankieta musi być w Linearze.", "Mówca 1"),
        ])
        #expect(offered(shown(card)) == ["Mówca 1"])
    }

    @Test func aMentionThatNamesSomebodyElseLeavesNoVoiceOffered() throws {
        let card = try joined([
            ("Ticket na ankietę jest potrzebny.", "Mówca 1"), ("Ta ankieta musi być w Linearze.", "Ola"),
        ])
        #expect(card.content.flags.offeredPeople == nil)
        #expect(offered(shown(card)) == [])
    }

    /// "No Person" stands by the question of a ticket, with a suggestion or without one, and writes nobody.
    @Test(arguments: ["linear", "jira"]) func aTicketThatAsksMayBeLeftWithNobody(_ target: String) throws {
        let cards = [
            try detected(Self.grafik, to: target, assignee: "Mówca 1"),
            try detected("Trzeba to założyć.", to: target, assignee: nil),
            try detected("Ankietą zajmie się Bogu sław.", to: target, assignee: "Bogusław"),
        ]
        for card in cards {
            #expect(whoQuestions(shown(card)).map(\.mayBeNobody) == [true])
            let answered = shown(card, answer: .empty)
            #expect(answered.state == .ready && answered.questions.isEmpty)
            #expect(answered.fields.first { $0.id == ActionCardContent.assignee }?.value == .empty)
        }
    }

    /// Who said the words is not a question a card may leave open.
    @Test func noOtherQuestionMayBeAnsweredWithNobody() throws {
        let card = try detected(
            "Tomek założy zadanie na raport.", to: "linear", assignee: "Tomek Lis", speakers: Self.withSurname,
            after: "Tomek Lis też to zobaczy.")
        #expect(shown(card, speakers: Self.withSurname).questions.map(\.mayBeNobody) == [false])
    }

    @Test func twoVoicesAreEqualsAndNoneIsLeftAlone() throws {
        let card = try joined([
            ("Ticket na ankietę jest potrzebny.", "Mówca 1"), ("Ta ankieta musi być w Linearze.", "Mówca 2"),
        ])
        #expect(offered(shown(card)) == ["Mówca 1", "Mówca 2"])
        // One of two that is gone takes the offer with it.
        #expect(offered(shown(card, speakers: Self.speakers.filter { $0.id != 3 })) == [])
    }

    @Test func threePeopleAreNoChoiceToPutForward() throws {
        let card = try joined([
            ("Ankietą zajmie się Bogu sław.", "Bogusław"), ("Ticket na ankietę jest potrzebny.", "Mówca 1"),
            ("Ta ankieta musi być w Linearze.", "Mówca 2"),
        ])
        #expect(card.content.flags.offeredPeople == nil && card.content.flags.suggestedPeople == nil)
        #expect(card.names("assignee") == [])
        #expect(shown(card).state == .needsYou)
    }

    /// The speaker's own promise in the quote does not take the name away that was said before it.
    @Test func aPromiseInTheQuoteKeepsTheNameSaidBesideIt() throws {
        let promise = "Założę ticket na ankietę."
        #expect(
            try nearby(["Kofi ma dostęp do panelu.", promise], assignee: "Kofi", quoted: promise) == ["Kofi"])
    }

    private static let needed = "Ticket na ankietę jest potrzebny."

    /// Whom a ticket suggests when Claude names `assignee` for the quote and the voices say these lines around it.
    private func nearby(
        _ lines: [String], assignee: String, quoted: String = needed, isTrusted: Bool = true,
        speakers: [MeetingDocument.Speaker] = speakers
    ) throws -> [String] {
        let task = Fixture.action(
            "task", "linear", quoted, speaker: "Mówca 1", title: "Ankieta", ["assignee": assignee])
        let document = Fixture.document(lines.map { (2, $0) }, speakers: speakers)
        let pipeline = Fixture.pipeline(document, targets: Self.targets, trustsNameInQuote: isTrusted)
        let card = try #require(pipeline.detect([Fixture.answer([task])]).actions.first)
        // A suggestion is never in the field, and the card waits for the click.
        #expect(card.names("assignee") == [] || card.content.flags.suggestedPeople != nil)
        #expect(shown(card, speakers: speakers).state == .needsYou)
        return card.content.flags.offeredPeople?.map(\.name) ?? []
    }

    private static let filler = "Panel działa już od rana."

    @Test func aNameSaidAtTheQuoteIsOfferedWhileAVoiceHasNoName() throws {
        let said = "Kofi ma dostęp do panelu."
        let needed = Self.needed
        #expect(try nearby([said, needed], assignee: "Kofi") == ["Kofi"])
        #expect(try nearby([said, Self.filler, Self.filler, needed], assignee: "Kofi") == ["Kofi"])
        #expect(try nearby([said, Self.filler, Self.filler, Self.filler, needed], assignee: "Kofi") == [])
        #expect(try nearby([needed, said], assignee: "Kofi") == ["Kofi"])
        #expect(try nearby([needed, Self.filler, said], assignee: "Kofi") == [])
        #expect(try nearby([said, needed], assignee: "Kofi", isTrusted: false) == [])
        let named = [
            MeetingDocument.Speaker(id: 1, label: "Marta", isSelf: true, channel: .mic),
            MeetingDocument.Speaker(id: 2, label: "Ewa", isSelf: false, channel: .system),
        ]
        let task = Fixture.action("task", "linear", needed, speaker: "Ewa", title: "Ankieta", ["assignee": "Kofi"])
        let pipeline = Fixture.pipeline(
            Fixture.document([(2, said), (2, needed)], speakers: named), targets: Self.targets,
            trustsNameInQuote: true)
        let card = try #require(pipeline.detect([Fixture.answer([task])]).actions.first)
        #expect(card.content.flags.offeredPeople == nil)
    }

    /// The other the words could mean stands beside the writer's name, in the order the conversation says them.
    @Test(arguments: [
        (["Kofi ma dostęp.", "Pytałam o to Kofi Mensah."], "Kofi", ["Kofi", "Kofi Mensah"]),
        (["Pytałam o to Kofi Mensah.", "Kofi ma dostęp."], "Kofi", ["Kofi Mensah", "Kofi"]),
        (["Olek ma dostęp.", "Pytałam o to Ola wczoraj."], "Olek", ["Olek", "Ola"]),
        // Two names in a row are two names, not a first name and a surname.
        (["Olek ma dostęp.", "Pytałam o to, Olek Ola wczoraj."], "Olek", ["Olek", "Ola"]),
        // A name speech recognition cut in two is nobody else.
        (["Joelle ma dostęp.", "Pytałam o to Joel Elle wczoraj."], "Joelle", ["Joelle"]),
    ])
    func anotherThatCouldBeMeantStandsBesideTheName(_ lines: [String], _ assignee: String, _ offered: [String]) throws {
        #expect(try nearby(lines + [Self.needed], assignee: assignee) == offered, "\(lines)")
    }

    @Test(arguments: [
        // Two carry the name.
        (["Kofi ma dostęp.", "Obaj Kofis są dziś w biurze."], "Kofi"),
        // Two others.
        (["Kofi ma dostęp.", "Pytałam o to Kofi Mensah.", "A także Kofi Boateng."], "Kofi"),
        // A case of a name.
        (["Olek ma dostęp.", "Zapytam jeszcze Olę o to."], "Olek"),
        // A man's name in another case that reads like a woman's.
        (["Ola ma dostęp.", "Olek to wie.", "Widziałam wczoraj Olka przy tym."], "Ola"),
        // The same name spelled another way.
        (["Femi ma dostęp.", "Pytałam o to Femmy wczoraj."], "Femi"),
        (["Wit ma dostęp.", "Pytałam o to Witt wczoraj."], "Wit"),
        // A surname beside a case of the first name is in that case too.
        (["Kasia ma dostęp.", "Widziałam wczoraj Kasię Dudek."], "Kasia"),
        // A word written with a capital.
        (["Casimir ma dostęp.", "Pytałam, czy Can to zrobić."], "Casimir"),
        // The writer's own name is a case of another.
        (["Nikoś ma dostęp.", "To jest kolejka Nikosia."], "Nikosia"),
        (["Marek ma dostęp.", "To jest kolejka Marka."], "Marka"),
    ])
    func nothingIsSuggestedWhereTheOtherCannotBeGivenAsAName(_ lines: [String], _ assignee: String) throws {
        #expect(try nearby(lines + [Self.needed], assignee: assignee) == [], "\(lines)")
    }

    private static let namesakes: [MeetingDocument.Speaker] = [
        .init(id: Fixture.marta, label: "Marta", isSelf: true, channel: .mic),
        .init(id: 2, label: "Mówca 1", isSelf: false, channel: .system),
        .init(id: 4, label: "Marek N.", isSelf: false, channel: .system),
    ]

    private struct Named {
        var field: [String]
        var offered: [String]
        var state: ActionState
        var questions: [ActionQuestion]
    }

    /// The card of a ticket Claude gives to `assignee`, quoted from `voice`, with these lines said before it.
    private func named(
        _ quoted: String, assignee: String = "Marek", voice: Int64 = 2, before: [String] = [],
        target: String = "linear", speakers: [MeetingDocument.Speaker] = namesakes, isTrusted: Bool = true
    ) throws -> Named {
        let label = speakers.first { $0.id == voice }?.label ?? ""
        let task = Fixture.action(
            "task", target, quoted, speaker: label, title: "Ankieta", ["assignee": assignee, "promised_by": label])
        let lines: [(Int64?, String)] = before.map { (2, $0) } + [(voice, quoted)]
        let document = Fixture.document(lines, speakers: speakers)
        let pipeline = Fixture.pipeline(document, targets: Self.targets, trustsNameInQuote: isTrusted)
        let cards = try pipeline.detect([Fixture.answer([task])]).actions
        let card = try #require(cards.first, "\(quoted) \(assignee) \(target) \(speakers.map(\.label)) \(voice)")
        let item = shown(card, speakers: speakers)
        return Named(
            field: card.names("assignee"), offered: offered(item), state: item.state, questions: item.questions)
    }

    private static func withVoice(_ label: String) -> [MeetingDocument.Speaker] {
        [
            .init(id: Fixture.marta, label: "Marta", isSelf: true, channel: .mic),
            .init(id: 2, label: "Ewa", isSelf: false, channel: .system),
            .init(id: 4, label: label, isSelf: false, channel: .system),
        ]
    }

    @Test(arguments: [("Mirek", "Mirka"), ("Mirka", "Mirek"), ("Alexa", "Alex")])
    func aVoiceThatDiffersByAFinalAIsNotBound(_ written: String, _ voice: String) throws {
        let line = "\(written) założy ticket na ankietę."
        let card = try named(line, assignee: written, voice: 1, speakers: Self.withVoice(voice))
        #expect(card.field == [] && card.state == .needsYou, "\(written) \(voice)")
        let same = try named(
            "\(voice) założy ticket na ankietę.", assignee: voice, voice: 1, speakers: Self.withVoice(voice))
        #expect(same.field == [voice], "\(voice)")
    }

    private static let forMarek = "Marek założy ticket na ankietę."

    /// A bare first name fits one named voice and another voice has no name: it may be theirs too, so nothing is put
    /// forward and the people stand in their ordinary order.
    @Test(arguments: ["linear", "jira"]) func aBareFirstNameAsksWhileAVoiceHasNoName(_ target: String) throws {
        let card = try named(Self.forMarek, target: target)
        #expect(card.field == [] && card.offered == [] && card.state == .needsYou)
        let question = try #require(card.questions.first)
        #expect(card.questions.count == 1 && question.field == ActionCardContent.assignee)
        #expect(question.names == [] && !question.isSuggestion && question.suggestedCandidates == 0)
        // The list's ordinary order: who says the quote, then whom it names, then the rest. The one who says it here has
        // no name, so nobody stands before the name in the quote; said by the user, the user does.
        #expect(question.candidates.map(\.name) == ["Marek N.", "Marta"])
        let fromTheUser = try named(Self.forMarek, voice: 1, target: target)
        #expect(fromTheUser.questions.first?.candidates.map(\.name) == ["Marta", "Marek N."])
    }

    @Test func theNameStandsWhereNothingIsInDoubt() throws {
        // Every voice has a name.
        let all = Self.namesakes.map {
            MeetingDocument.Speaker(
                id: $0.id, label: $0.id == 2 ? "Ewa" : $0.label, isSelf: $0.isSelf, channel: $0.channel)
        }
        #expect(try named(Self.forMarek, voice: 1, speakers: all).field == ["Marek N."])
        #expect(try named(Self.forMarek, voice: 1).field == [])
        // Claude gave the surname, and somebody says it.
        let surname = ["Marek N. też to widział."]
        #expect(
            try named(Self.forMarek, assignee: "Marek N.", voice: 1, before: surname).field == ["Marek N."])
        // Another app.
        #expect(try named(Self.forMarek, target: "hubspot").field == ["Marek N."])
    }

    /// "I'll ask Nick to write it" is a promise of the one who says it, and still about another Nick. A transcript long
    /// enough for its language to be read.
    @Test(arguments: [
        "Poproszę Marka o raport.", "Zapytam Marka o raport.", "Powiem Markowi, żeby zrobił raport.",
        "Przypomnę Markowi o raporcie.", "Dopilnuję, żeby Marek zrobił raport.", "Sprawdzę, czy Marek zrobi raport.",
        "Umówię się z Markiem na raport.", "Wyślę Markowi dane do raportu.", "Pogadam z Markiem o raporcie.",
        "Przekażę raport Markowi.", "Wezmę Marka do raportu.", "Zrobię raport z Markiem.",
        "Pomogę Markowi z raportem.", "Ustalę z Markiem, kto zrobi raport.", "Ja, Marek, zrobię raport.",
        "Zrobię raport razem z Mareczkiem.",
        // The recognition did not write it as a name.
        "Zrobię raport razem z markiem.",
    ])
    func aPromiseThatNamesTheNameAsks(_ line: String) throws {
        let before = [
            "Cześć, dzięki, że jesteście.", "W biurze było dziś spokojnie, a kawa dobra.",
            "Mamy kilka spraw przed obiadem.", "Pasuje, plan wygląda na krótki.",
        ]
        let card = try named(line, voice: 4, before: before)
        #expect(card.field == [] && card.offered == [] && card.state == .needsYou, "\(line)")
    }

    @Test(arguments: [
        "I'll ask Nick to write the report.", "I'll tell Nick to write the report.",
        "I'll remind Nick about the report.", "I'll make sure Nick writes the report.",
        "I'll check whether Nick writes the report.", "I'll send Nick the data for the report.",
        "I'll talk to Nick about the report.", "I'll hand the report to Nick.", "I'll help Nick with the report.",
        "I'll write the report with Nick.", "I'll get Nick to write the report.",
        "I'll write the report with Nicky.",
    ])
    func anEnglishPromiseThatNamesTheNameAsks(_ line: String) throws {
        let speakers = [
            Self.namesakes[0], Self.namesakes[1],
            MeetingDocument.Speaker(id: 4, label: "Nick F.", isSelf: false, channel: .system),
        ]
        let before = [
            "Hi there, thanks for joining the call.", "The office was quiet this morning and the coffee was fine.",
            "We have a few things to go through before lunch.", "That works for me, the agenda looks short.",
        ]
        let card = try named(line, assignee: "Nick", voice: 4, before: before, speakers: speakers)
        #expect(card.field == [] && card.offered == [] && card.state == .needsYou, "\(line)")
    }

    /// The exception itself holds in such a transcript: a promise that names nobody keeps the name.
    @Test func anEnglishPromiseThatNamesNobodyKeepsTheName() throws {
        let speakers = [
            Self.namesakes[0], Self.namesakes[1],
            MeetingDocument.Speaker(id: 4, label: "Nick F.", isSelf: false, channel: .system),
        ]
        let before = [
            "Hi there, thanks for joining the call.", "The office was quiet this morning and the coffee was fine.",
            "We have a few things to go through before lunch.", "That works for me, the agenda looks short.",
        ]
        let line = "I'll write the report by Friday."
        let card = try named(line, assignee: "Nick", voice: 4, before: before, speakers: speakers)
        #expect(card.field == ["Nick F."] && card.state == .ready)
    }

    @Test(arguments: ["Zrobię to sam.", "Wezmę to na siebie.", "Przygotuję ankietę do piątku."])
    func theNamedVoiceThatTakesItKeepsIt(_ line: String) throws {
        let card = try named(line, voice: 4)
        #expect(card.field == ["Marek N."] && card.state == .ready, "\(line)")
    }

    @Test(arguments: [
        // Said by the named voice, about somebody of that name: no promise of their own.
        ("Marek założy ticket na ankietę.", 4),
        // A promise to file it is none to do it.
        ("Założę ticket na ankietę dla Marka.", 4),
        // A promise of another voice.
        ("Przygotuję to Markowi do piątku.", 2),
        ("Przygotuję ankietę do piątku.", 2),
        // A promise to file it that says no name.
        ("Założę ticket na ankietę.", 4),
    ])
    func theExceptionIsOnlyTheNamedVoicesOwnPromise(_ line: String, _ voice: Int64) throws {
        let card = try named(line, voice: voice)
        #expect(card.field == [] && card.state == .needsYou, "\(line)")
    }

    /// The name stands in the quote only as speech recognition cut it, so the writer's name could be the field's own
    /// suggestion (LIN-124). A namesake is not written in that way either.
    @Test func aNamesakeIsNeverWrittenInAsASuggestionEither() throws {
        let card = try named("Ma rek założy ticket na ankietę.", voice: 4)
        #expect(card.field == [] && card.offered == [] && card.state == .needsYou)
    }

    @Test func anotherMentionFillsInNoNamesake() throws {
        let lines = [Self.forMarek, "Tę ankietę w Linearze też założy Marek."]
        let tasks = lines.map { Fixture.action("task", "linear", $0, title: "Ankieta", ["assignee": "Marek"]) }
        let document = Fixture.document(lines.map { (Fixture.marta, $0) }, speakers: Self.namesakes)
        let pipeline = Fixture.pipeline(document, targets: Self.targets, trustsNameInQuote: true)
        let cards = try pipeline.detect([Fixture.answer(tasks)]).actions
        #expect(cards.count == 1)
        let card = try #require(cards.first)
        #expect(card.names("assignee") == [])
        #expect(offered(shown(card, speakers: Self.namesakes)) == [])
    }
}
