import Foundation
import GRDB
import LintelKit
import LintelTestSupport
import LintelUI
import Synchronization
import Testing

@testable import MeetingsPlugin

/// Connected apps that answer what a card is drawn from and count everything else: reading and editing must never
/// ask it.
private final class DrawOnlyConnectors: ActionConnectors {
    let forbidden = Shared<[String]>([])
    /// What was handed to the mail app.
    let drafts = Shared<[ActionDraft]>([])
    let specs: [ActionFieldSpec]
    /// The account of the card's own app, and the one "Send emails from" gives.
    let own: Shared<ActionAccount?>
    let preferred: Shared<ActionAccount?>
    /// Runs once, during the call of that number that asks for a card's fields.
    let interruption = Shared<(call: Int, body: @Sendable () async -> Void)?>(nil)
    private let calls = CountLatch()
    /// How often a card's fields were asked for, so far.
    var specCalls: Int { calls.count }
    /// The countdown of an approval; `nil` sends at once.
    let countdown: Duration?

    init(specs: [ActionFieldSpec] = [], accounts: [ActionAccount] = [], countdown: Duration? = nil) {
        self.countdown = countdown
        self.specs = specs
        own = Shared(accounts.first)
        preferred = Shared(accounts.last)
    }

    private func count(_ name: String) { forbidden.update { $0.append(name) } }

    func fieldSpecs(kind: ActionKind, connector: ConnectorID) async -> [ActionFieldSpec] {
        let call = calls.increment()
        if let interruption = interruption.get(), interruption.call == call {
            self.interruption.update { $0 = nil }
            await interruption.body()
        }
        return specs
    }
    func status(of connector: ConnectorID) async -> ConnectionStatusSummary {
        ConnectionStatusSummary(state: .connected, appName: "Google", account: own.get())
    }
    func preferredMailAccount() async -> ActionAccount? { preferred.get() }

    func targets() async -> [ActionTarget] {
        count("targets")
        return []
    }
    func choices(_ request: ActionChoiceRequest) async throws(ActionFailure) -> [ActionChoice] {
        count("choices")
        return []
    }
    func hold(for draft: ActionDraft, automation: String?) async -> Duration? {
        count("hold")
        return countdown
    }
    func execute(_ draft: ActionDraft, context: ActionExecutionContext) async -> ActionExecution {
        count("execute")
        return .failed(.notConnected)
    }
    func changes() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
    func openDraft(_ draft: ActionDraft) async -> ActionExecution {
        count("openDraft")
        drafts.update { $0.append(draft) }
        return .failed(.notConnected)
    }
    func automations() async -> [ActionAutomation] {
        count("automations")
        return []
    }
    func sendToAutomation(
        _ draft: ActionDraft, context: ActionAutomationContext, automation: String
    ) async -> ActionExecution {
        count("sendToAutomation")
        return .failed(.notConnected)
    }
    func prepareSuggestion(_ proposal: ActionSuggestionProposal) async -> ActionSuggestionPreparation {
        count("prepareSuggestion")
        return .drop(.notConnected)
    }
}

private let subject = ActionFieldID(rawValue: "subject")
private let body = ActionFieldID(rawValue: "body")
private let to = ActionFieldID(rawValue: "to")

/// One meeting with two speakers; Anna says the sentence.
@MainActor
private final class SourceRig {
    let rig: ActionsRig
    let source: MeetingActionSource
    let runs: ActionRuns
    let connectors: DrawOnlyConnectors
    let changes = Shared(0)
    let hub = NoteChangeHub()
    let meeting: Int64
    let anna: Int64
    let marek: Int64
    let segment: Int64

    var store: MeetingsStore { rig.store }
    var note: NoteKey { NoteKey(pluginID: "meetings", id: "m-1") }

    init(
        _ connectors: DrawOnlyConnectors = DrawOnlyConnectors(),
        settings: [String: SettingValue] = ProviderFixtures.chosen, readiesFileMail: Bool = false
    ) throws {
        rig = try ActionsRig(settings: settings)
        self.connectors = connectors
        let store = rig.library.store!
        meeting = try store.insertMeeting(
            uuid: "m-1", startedAt: Date(timeIntervalSince1970: 1000), speechModelID: "m", status: .ready)
        anna = try store.insertSpeaker(meetingID: meeting, label: "Anna Testowa", isSelf: false, channel: .system)
        marek = try store.insertSpeaker(meetingID: meeting, label: "Marek Testowy", isSelf: false, channel: .system)
        segment = try store.insertSegment(
            meetingID: meeting, channel: .system, startMs: 4200, endMs: 6000, text: "I will send it", speakerID: anna)
        let changes = changes
        let hub = hub
        let service = rig.service
        runs = ActionRuns(
            library: rig.library, connectors: connectors, clock: LintelTestSupport.TestClock(),
            changed: { hub.notify() }, logger: rig.harness.context.logger)
        source = MeetingActionSource(
            library: rig.library, settings: rig.settings, connectors: connectors, board: service.board, hub: hub,
            retry: { await service.retry($0) },
            changed: {
                changes.update { $0 += 1 }
                hub.notify()
            },
            pasteboard: InertPasteboard(), runs: runs,
            notesConsent: .everyChoiceCoversActions, readiesFileMail: readiesFileMail)
    }

    func detected(
        role: ActionSpeaker.Role = .other, kind: ActionKind = .mail, readiness: ActionReadiness = .ready,
        fields: [StoredActionField]? = nil, flags: ActionFlags = ActionFlags(), connector: String = "google",
        quote: String = "I will send it"
    ) -> DetectedAction {
        DetectedAction(
            content: NewActionContent(
                kind: kind, connector: ConnectorID(rawValue: connector), title: "Send the offer",
                fields: fields ?? [StoredActionField(id: subject, type: .text, value: .text("Offer"))],
                flags: flags, readiness: readiness),
            evidence: ActionEvidence(
                quote: quote, segmentID: segment, speakerID: anna, speakerName: "Speaker 1",
                speakerRole: role),
            taskRef: ActionTaskRef(ordinal: 1, textHash: "hash"))
    }

    @discardableResult
    func detect(_ actions: [DetectedAction], writer: String = ActionsFixtureSet.claudeMark) throws -> [ActionKey] {
        _ = try store.beginDetection(meeting)
        let uuids = try #require(
            try store.finishDetection(
                meeting, actions: actions, writer: writer, promptVersion: "p",
                at: Date(timeIntervalSince1970: 2000)))
        return uuids.map { ActionKey(pluginID: "meetings", id: $0) }
    }

    func card(_ key: ActionKey) async throws -> ActionItem {
        try #require(try await source.actions(for: note).first { $0.key == key })
    }

    func force(_ key: ActionKey, _ assignment: String) throws {
        try store.write {
            try $0.execute(sql: "UPDATE meeting_action SET \(assignment) WHERE uuid = ?", arguments: [key.id])
        }
    }
}

extension MeetingActionSourceTests {
    // MARK: The question whether these are two things (decision of 2026-12-29)

    /// A card with the question about two things and a model to check; with `condition`, also one about a condition and
    /// a withdrawal.
    private func twoMatters(
        writer: String = "thisMac:qwen", condition: Bool = true
    ) throws -> (SourceRig, ActionKey) {
        let rig = try SourceRig()
        var flags = ActionFlags()
        flags.mergedPeople = ["Marek", "Anna"]
        (flags.withdrawalReported, flags.asksForCondition) = (condition, condition)
        let person = ActionPerson(name: "Marek Testowy", address: "m@example.com", speakerID: String(rig.marek))
        let fields = [
            StoredActionField(id: to, type: .people, value: .people([person])),
            StoredActionField(id: subject, type: .text, value: .text("Offer")),
            StoredActionField(id: body, type: .longText, value: .longText("Hello")),
        ]
        let key = try #require(try rig.detect([rig.detected(fields: fields, flags: flags)], writer: writer).first)
        return (rig, key)
    }

    private func asked(_ rig: SourceRig, _ key: ActionKey) async throws -> Set<ActionQuestion.Kind> {
        Set(try await rig.card(key).questions.map(\.kind))
    }

    @Test func theQuestionNamesEverybodyAndOnlyItsAnswerTakesItOff() async throws {
        let (rig, key) = try twoMatters()
        let found = try await rig.card(key)
        #expect(found.questions.first { $0.kind == .maybeTwoMatters }?.names == ["Marek", "Anna"])
        #expect(found.state == .needsYou)
        #expect(try await rig.source.approve(key, revision: found.revision, shownAccountID: nil) == .needsYou)
        #expect(try await rig.source.openAsDraft(key, revision: found.revision, shownAccountID: nil) == .needsYou)
        #expect(try rig.store.action(uuid: key.id)?.startedAt == nil)

        let answered = try await rig.source.confirmMergedPeople(key)
        #expect(!answered.questions.contains { $0.kind == .maybeTwoMatters })
        #expect(answered.revision != found.revision)
        await #expect(throws: MeetingActionSourceError.unavailable) {
            try await rig.source.confirmMergedPeople(key)
        }
    }

    @Test func checkedForTheModelDoesNotAnswerItAndItDoesNotAnswerThat() async throws {
        let (rig, key) = try twoMatters()
        _ = try await rig.source.confirmChecked(key)
        #expect(try await asked(rig, key).contains(.maybeTwoMatters))

        let (other, second) = try twoMatters()
        _ = try await other.source.confirmMergedPeople(second)
        #expect(try await asked(other, second).contains(.modelOnThisMac))
        #expect(try await other.card(second).state == .needsYou)
    }

    @Test(arguments: [false, true])
    func theConditionAndTheWithdrawalAreOtherQuestions(condition: Bool) async throws {
        let (rig, key) = try twoMatters(writer: ActionsFixtureSet.claudeMark)
        let other: ActionQuestion.Kind = condition ? .unconfirmedCondition : .withdrawnPromise
        if !condition { try rig.force(key, "flags_json = json_remove(flags_json, '$.asksForCondition')") }
        _ = try await rig.source.confirmPromise(key)
        #expect(try await asked(rig, key).contains(.maybeTwoMatters))
        #expect(!(try await asked(rig, key).contains(other)))

        let (again, second) = try twoMatters(writer: ActionsFixtureSet.claudeMark)
        if !condition { try again.force(second, "flags_json = json_remove(flags_json, '$.asksForCondition')") }
        _ = try await again.source.confirmMergedPeople(second)
        #expect(try await asked(again, second).contains(other))
        #expect(try await again.card(second).state == .needsYou)
    }

    @Test func aChangeOfThePeopleDoesNotAnswerIt() async throws {
        let (rig, key) = try twoMatters(writer: ActionsFixtureSet.claudeMark)
        let anna = ActionPerson(name: "Anna Testowa", address: "a@example.com", speakerID: String(rig.anna))
        try await rig.source.edit(key, field: to, value: .people([anna]))
        #expect(try await asked(rig, key).contains(.maybeTwoMatters))
        #expect(try await rig.card(key).state == .needsYou)
    }

    @Test func theQuestionStaysThroughARestartAndADismissal() async throws {
        let (rig, key) = try twoMatters(writer: ActionsFixtureSet.claudeMark, condition: false)
        func stillAsks(_ after: Comment) async throws {
            let now = try await rig.card(key)
            #expect(now.questions.map(\.kind) == [.maybeTwoMatters], after)
            #expect(now.questions.first?.names == ["Marek", "Anna"], after)
            #expect(now.state == .needsYou, after)
            #expect(try await rig.source.approve(key, revision: now.revision, shownAccountID: nil) == .needsYou, after)
            #expect(sends(rig).isEmpty, after)
        }
        rig.rig.library.close()
        rig.rig.library.open()
        try await stillAsks("the next start")
        try await rig.source.dismiss(key)
        try await rig.source.restore(key)
        try await stillAsks("a dismissal taken back")
        _ = try await rig.source.confirmMergedPeople(key)
        rig.rig.library.close()
        rig.rig.library.open()
        let answered = try await rig.card(key)
        #expect(answered.questions.isEmpty && answered.state == .ready)
    }

    /// Two mentions with nobody in common, as the pipeline makes them, leave the field empty. "Checked" answers its own
    /// question only: a mail and a task go on asking for the person; an event asks who it is with, and "No Guests" is
    /// an answer to that.
    @Test(arguments: [ActionKind.mail, .task, .event])
    func checkedLeavesAnEmptyFieldToBeAskedFor(kind: ActionKind) async throws {
        typealias Said = ActionTwoListsTests.Said
        let said: [Said] =
            switch kind {
            case .task:
                [
                    Said(text: "Tomek przygotuje eksport.", people: ["Tomek"], body: "Eksport."),
                    Said(text: "Jednak Ola przygotuje eksport.", people: ["Ola"], body: "Eksport."),
                ]
            case .event:
                [
                    ("Umówię przegląd z Olą w piątek o 10 na 30 minut.", "Ola"),
                    ("Jednak umówię przegląd z Igą w piątek o 10 na 30 minut.", "Iga"),
                ]
                .map { line, person in
                    Said(
                        text: line, people: [person], body: "Przegląd.", date: "2026-12-11", phrase: "w piątek",
                        time: "10:00", hourPhrase: "o 10")
                }
            default:
                [
                    Said(text: "Wyślę ofertę Oli.", people: ["Ola"], body: "Oferta."),
                    Said(text: "Nie Oli, tylko Tomkowi ją wyślę.", people: ["Tomek"], body: "Oferta."),
                ]
            }
        let made = try ActionTwoListsTests.actions(kind.rawValue, said)
        let content = try #require(made.first).content
        #expect(made.count == 1 && content.flags.mergedPeople?.count == 2)

        let required = ActionFieldSpec(id: to, label: .verbatim("To"), type: .people, isRequired: true)
        let specs =
            switch kind {
            case .task: Self.taskSpecs
            case .event: Self.spokenEventSpecs
            default: [required] + Self.specs.dropFirst()
            }
        let rig = try SourceRig(DrawOnlyConnectors(specs: specs))
        let stored = rig.detected()
        let key = try #require(
            try rig.detect([DetectedAction(content: content, evidence: stored.evidence, taskRef: stored.taskRef)])
                .first)

        let checked = try await rig.source.confirmMergedPeople(key)
        var left = checked
        // The words that correct the list also ask whether the card still holds.
        if left.questions.contains(where: { $0.kind == .withdrawnPromise }) {
            left = try await rig.source.confirmPromise(key)
        }
        #expect(!left.questions.contains { $0.kind == .maybeTwoMatters })
        #expect(try await rig.source.approve(key, revision: left.revision, shownAccountID: nil) == .needsYou)
        #expect(sends(rig).isEmpty)
        switch kind {
        case .task:
            #expect(left.questions.map(\.kind) == [.owner])
        case .event:
            #expect(left.questions.map(\.kind) == [.emptyGuestList])
            let answered = try await rig.source.answerNoGuests(key, true)
            #expect(answered.questions.isEmpty && answered.state == .ready)
        default:
            // The empty "To" is required: the card shows it as missing.
            #expect(left.state == .needsYou)
            #expect(left.fields.first { $0.id == to }?.value == .empty)
            #expect(left.fields.first { $0.id == to }?.isRequired == true)
        }
    }
}

extension MeetingActionSourceTests {
    // MARK: A rename under a card of two lists

    /// Two namesakes, each on another list; the one in the field is named otherwise after the card was found. The
    /// question about two things and the questions about the name each wait for their own answer.
    @Test(arguments: [false, true])
    func aRenameUnderACardOfTwoListsKeepsBothKindsOfQuestion(mattersFirst: Bool) async throws {
        let rig = try SourceRig()
        let namesake = try rig.store.insertSpeaker(
            meetingID: rig.meeting, label: "Marek Nowak", isSelf: false, channel: .system)
        let notes = MeetingNoteSource(
            library: rig.rig.library, board: NotesBoard(), hub: rig.hub, regenerate: { _ in }, openNotesModel: {},
            changed: {})
        func rename(_ speaker: Int64, to name: String) async throws {
            try await notes.renameSpeaker(rig.note, speakerID: String(speaker), to: name)
        }
        var flags = ActionFlags()
        flags.mergedPeople = ["Marek Testowy", "Marek Nowak"]
        let marek = ActionPerson(name: "Marek Testowy", address: "m@example.com", speakerID: String(rig.marek))
        let fields = [
            StoredActionField(id: to, type: .people, value: .people([marek])),
            StoredActionField(id: subject, type: .text, value: .text("Offer")),
            StoredActionField(id: body, type: .longText, value: .longText("Cześć Marku, czy cena pasuje?")),
        ]
        let found = rig.detected(fields: fields, flags: flags, quote: "Marek, wyślij im ofertę.")
        let key = try #require(try rig.detect([found]).first)
        func kinds() async throws -> Set<ActionQuestion.Kind> {
            Set(try await rig.card(key).questions.map(\.kind))
        }
        func sendsNothing(_ after: Comment) async throws {
            let now = try await rig.card(key)
            #expect(now.state == .needsYou, after)
            _ = try await rig.source.approve(key, revision: now.revision, shownAccountID: nil)
            _ = try await rig.source.openAsDraft(key, revision: now.revision, shownAccountID: nil)
            #expect(sends(rig).isEmpty, after)
        }
        #expect(try await kinds() == [.maybeTwoMatters])

        // The other Marek is not in the field: a new name for him asks nothing about this one.
        try await rename(namesake, to: "Ola Nowak")
        #expect(try await kinds() == [.maybeTwoMatters])
        try await rename(namesake, to: "Marek Nowak")

        try await rename(rig.marek, to: "Tomek")
        rig.rig.library.close()
        rig.rig.library.open()
        #expect(try await kinds() == [.maybeTwoMatters, .missingAddress, .outdatedName])
        // A known limit: the stored names of the question carry no voice, so they stay as the mentions said them.
        let asked = try await rig.card(key).questions.first { $0.kind == .maybeTwoMatters }
        #expect(asked?.names == ["Marek Testowy", "Marek Nowak"])
        try await sendsNothing("renamed")

        let tomek = ActionPerson(name: "Tomek", address: "t@example.com", speakerID: String(rig.marek))
        if mattersFirst {
            _ = try await rig.source.confirmMergedPeople(key)
            #expect(try await kinds() == [.missingAddress, .outdatedName])
            try await sendsNothing("checked, the name still open")
            _ = try await rig.source.edit(key, field: to, value: .people([tomek]))
            #expect(try await kinds() == [.outdatedName])
        } else {
            _ = try await rig.source.edit(key, field: to, value: .people([tomek]))
            #expect(try await kinds() == [.maybeTwoMatters, .outdatedName])
            try await sendsNothing("addressed, both still open")
        }
        try await sendsNothing("the old greeting")
        _ = try await rig.source.edit(key, field: body, value: .longText("Cześć Tomku, czy cena pasuje?"))
        if !mattersFirst {
            #expect(try await kinds() == [.maybeTwoMatters])
            try await sendsNothing("only two matters left")
            _ = try await rig.source.confirmMergedPeople(key)
        }
        let done = try await rig.card(key)
        #expect(done.state == .ready && done.questions.isEmpty)
    }
}

/// The calls that would send, open or hand over something, of all the rig's connectors took.
@MainActor
private func sends(_ rig: SourceRig) -> [String] {
    rig.connectors.forbidden.get().filter { ["hold", "execute", "openDraft", "sendToAutomation"].contains($0) }
}

@MainActor
@Suite struct MeetingActionSourceTests {
    private static let specs = [
        ActionFieldSpec(id: to, label: .verbatim("To"), type: .people),
        ActionFieldSpec(
            id: subject, label: .verbatim("Subject"), type: .text, isRequired: true,
            constraints: ActionFieldConstraints(maxLength: 10)),
        ActionFieldSpec(id: body, label: .verbatim("Message"), type: .longText, isEditable: false),
    ]

    /// From a transcript and a model's answer to a task card for Linear that can be approved: another person's own
    /// task stays because Linear is a task tracker, and the card shows the team it goes to.
    @Test func anAnswerAboutATaskGivesAReadyLinearCardWithItsTeam() async throws {
        let team = ActionFieldID(rawValue: "team")
        let title = ActionFieldID(rawValue: "title")
        let rig = try SourceRig(
            DrawOnlyConnectors(specs: [
                ActionFieldSpec(
                    id: team, label: .verbatim("Team"), type: .choice,
                    defaultValue: .choice(ActionChoice(id: "team-a", title: "Lintel próba (PRO)")), isRequired: true),
                ActionFieldSpec(id: title, label: .verbatim("Title"), type: .text, isRequired: true),
            ]))
        try rig.store.insertSpeaker(meetingID: rig.meeting, label: "Ja", isSelf: true, channel: .mic)
        try rig.store.write {
            try $0.execute(
                sql: "UPDATE meeting_segment SET text = ? WHERE id = ?",
                arguments: ["I will file a ticket about the export", rig.segment])
        }
        let document = try #require(try rig.store.loadDocument(id: rig.meeting))
        let linear = ActionTarget(
            connectorID: ConnectorID(rawValue: "linear"), appName: "Linear", content: .native(.task))
        let outcome = try PipelineFixtures.pipeline(document, targets: [linear]).detect([
            PipelineFixtures.answer([
                PipelineFixtures.action(
                    "task", "linear", "I will file a ticket about the export", speaker: "Anna Testowa",
                    title: "Export drops the last row",
                    ["assignee": "Anna Testowa", "text": "The last row is missing."])
            ])
        ])
        _ = try rig.store.beginDetection(rig.meeting)
        let stored = try #require(
            try rig.store.finishDetection(
                rig.meeting, actions: outcome.actions, writer: ActionsFixtureSet.claudeMark,
                promptVersion: ActionsPrompt.version,
                at: Date(timeIntervalSince1970: 2000)))
        let card = try await rig.card(ActionKey(pluginID: "meetings", id: try #require(stored.first)))
        #expect(card.kind == .task && card.connectorID == ConnectorID(rawValue: "linear"))
        #expect(card.speaker?.role == .other && card.state == .ready)
        #expect(card.fields.first?.id == team && card.fields.first?.isEditable == false)
        #expect(card.fields.first { $0.id == title }?.value == .text("Export drops the last row"))
    }

    /// Only a required field with a value of its own is added to a card: one without a value still asks.
    @Test func onlyARequiredFieldWithItsOwnValueIsAddedToACard() async throws {
        let team = ActionFieldID(rawValue: "team")
        let size = ActionFieldID(rawValue: "size")
        let own = ActionValue.choice(ActionChoice(id: "team-a", title: "Team A"))
        func card(_ specs: [ActionFieldSpec]) async throws -> ActionItem {
            let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs + specs))
            let key = try #require(try rig.detect([rig.detected()]).first)
            return try await rig.card(key)
        }
        let required = ActionFieldSpec(
            id: team, label: .verbatim("Team"), type: .choice, defaultValue: own, isRequired: true)
        let optional = ActionFieldSpec(id: size, label: .verbatim("Size"), type: .choice, defaultValue: own)
        let added = try await card([required, optional])
        #expect(added.fields.map(\.id) == [team, subject] && added.state == .ready)

        let empty = ActionFieldSpec(id: team, label: .verbatim("Team"), type: .choice, isRequired: true)
        let asked = try await card([empty])
        #expect(asked.fields.map(\.id) == [subject] && asked.state == .needsYou)
    }

    /// Mail and event apps give no value of their own, so their cards have their stored fields and no other.
    @Test(arguments: [ActionKind.mail, .event])
    func aMailAndAnEventCardKeepTheirFields(_ kind: ActionKind) async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let fields = [
            StoredActionField(id: subject, type: .text, value: .text("Offer")),
            StoredActionField(id: body, type: .longText, value: .longText("Hello")),
        ]
        let key = try #require(try rig.detect([rig.detected(kind: kind, fields: fields)]).first)
        #expect(try await rig.card(key).fields.map(\.id) == [subject, body])
    }

    @Test func aDetectedActionIsDrawnWithItsQuoteAndItsFields() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let key = try #require(try rig.detect([rig.detected()]).first)
        let card = try await rig.card(key)
        #expect(card.noteKey == rig.note && card.kind == .mail && card.origin == .detected)
        // The fragment's name is the one the transcript layer gives it, so Show in Transcript finds that line.
        #expect(
            card.quote == ActionQuote(text: "I will send it", startMs: 4200, segmentRef: String(rig.segment)))
        #expect(card.speaker == ActionSpeaker(name: "Anna Testowa", role: .other))
        #expect(card.fields.map(\.label) == [.verbatim("Subject")])
        #expect(card.fields.first?.isRequired == true)
        #expect(card.layout == .native(.mail) && card.state == .ready)
        #expect(card.taskRef == ActionTaskRef(ordinal: 1, textHash: "hash"))
        #expect(String(localized: card.viaLine) == "Google")
        #expect(try await rig.source.inbox(after: nil, limit: 10) == [card])
        #expect(try await rig.source.inbox(after: key, limit: 10).isEmpty)
        #expect(await rig.source.waitingCount() == 1)
        #expect(rig.source.detectorName == "Claude")
        #expect(rig.connectors.forbidden.get().isEmpty)
    }

    @Test func aCardThatAsksAboutAPromiseCarriesTheOtherWordsUnderTheSpeakersName() async throws {
        let rig = try SourceRig()
        var flags = ActionFlags(withdrawalReported: true)
        flags.said = ActionFlags.Said(words: "Jednak nie.", startMs: 9000, speakerID: rig.marek)
        let key = try #require(try rig.detect([rig.detected(flags: flags)]).first)
        let card = try await rig.card(key)
        let question = try #require(card.questions.first { $0.kind == .withdrawnPromise })
        #expect(
            question.said
                == ActionSaid(speaker: "Marek Testowy", quote: ActionQuote(text: "Jednak nie.", startMs: 9000)))

        try rig.store.renameSpeaker(rig.marek, label: "Marek Zmieniony")
        let renamed = try await rig.card(key)
        #expect(renamed.questions.first { $0.kind == .withdrawnPromise }?.said?.speaker == "Marek Zmieniony")
        #expect(renamed.revision != card.revision, "a click on the card before the new name sends nothing")
    }

    @Test func theQuestionAboutPeopleNamesWhoWasLeftOut() async throws {
        let rig = try SourceRig()
        var flags = ActionFlags(personUnconfirmed: true)
        flags.leftOut = ["Kasia"]
        let key = try #require(try rig.detect([rig.detected(flags: flags)]).first)
        let card = try await rig.card(key)
        #expect(card.questions.first { $0.kind == .unconfirmedPerson }?.leftOut == ["Kasia"])
    }

    /// The switch in Settings stops the search in new meetings; the actions found before stay.
    @Test func theSourceTellsWhetherNewMeetingsAreSearched() async throws {
        let rig = try SourceRig()
        try rig.detect([rig.detected()])
        #expect(rig.source.looksForActions)
        rig.rig.harness.context.settings.set(false, for: "actionsEnabled")
        #expect(!rig.source.looksForActions)
        // The search starts from the finished notes: without notes nobody looks either.
        rig.rig.harness.context.settings.set(true, for: "actionsEnabled")
        rig.rig.harness.context.settings.set(false, for: "notesEnabled")
        #expect(!rig.source.looksForActions)
        #expect(try await rig.source.inbox(after: nil, limit: 10).count == 1)
    }

    /// "Do końca tygodnia": the card marks the suggested day until the user changes that field, and no other field.
    @Test func aSuggestedDayIsMarkedUntilTheUserChangesIt() async throws {
        let due = ActionFieldID(rawValue: "due")
        let specs = [
            ActionFieldSpec(id: subject, label: .verbatim("Subject"), type: .text),
            ActionFieldSpec(id: due, label: .verbatim("Due"), type: .date),
        ]
        let rig = try SourceRig(DrawOnlyConnectors(specs: specs))
        let fields = [
            StoredActionField(id: subject, type: .text, value: .text("Offer")),
            StoredActionField(id: due, type: .date, value: .date(.day(year: 2026, month: 12, day: 11))),
        ]
        let key = try #require(
            try rig.detect([rig.detected(kind: .task, fields: fields, flags: ActionFlags(suggestedDate: true))]).first)
        #expect(try await rig.card(key).fields.map(\.isSuggested) == [false, true])
        let other = try await rig.source.edit(key, field: subject, value: .text("New"))
        #expect(other.fields.map(\.isSuggested) == [false, true])
        let edited = try await rig.source.edit(key, field: due, value: .date(.day(year: 2026, month: 12, day: 14)))
        #expect(edited.fields.map(\.isSuggested) == [false, false])
    }

    /// "Who will do it?" is another question than "who said it": the answer names its own person and changes neither
    /// the speaker nor the quote, and a later merge or second plan keeps the two apart.
    @Test func theOwnerMayBeSomebodyElseThanTheQuotedSpeaker() async throws {
        let rig = try SourceRig()
        let key = try #require(try rig.detect([rig.detected(role: .unsure)]).first)
        let asked = try await rig.card(key)
        #expect(asked.state == .needsYou)
        #expect(asked.speaker?.candidates.map(\.id) == ["self", String(rig.anna), String(rig.marek)])
        let answered = try await rig.source.chooseOwner(key, String(rig.marek))
        #expect(answered.speaker?.name == "Anna Testowa")
        #expect(answered.speaker?.chosenCandidateID == String(rig.marek))
        #expect(answered.state == .ready && answered.revision != asked.revision)

        try rig.store.renameSpeaker(rig.anna, label: "Anna Nowa")
        try rig.store.renameSpeaker(rig.marek, label: "Marek Nowy")
        let other = try rig.store.insertSegment(
            meetingID: rig.meeting, channel: .system, startMs: 7000, endMs: 8000, text: "Zielony",
            speakerID: rig.marek)
        try rig.store.applySpeakerPlan(
            SpeakerPlan(
                mode: .diarized,
                speakers: ["Mówca 1", "Mówca 2"].map { .init(label: $0, isSelf: false, channel: .system) },
                assignments: [rig.segment: 0, other: 1]),
            meetingID: rig.meeting, diarizationModelID: "d")
        let speakers = try rig.store.speakers(meetingID: rig.meeting)
        let later = try await rig.card(key)
        #expect(later.speaker?.name == "Anna Nowa")
        #expect(later.speaker?.chosenCandidateID == speakers.first { $0.label == "Marek Nowy" }.map { String($0.id) })
        #expect(later.state == .ready)
    }

    /// The candidates are the guard's (`ActionGuard.owners`): the user, then at most two named speakers of the track the
    /// sentence was heard on, never a default label.
    @Test(arguments: [true, false])
    func theCandidatesFollowTheRuleOfTheGuard(knownSpeaker: Bool) async throws {
        let rig = try SourceRig()
        for label in ["Mówca 3", "Iwona Testowa"] {
            try rig.store.insertSpeaker(meetingID: rig.meeting, label: label, isSelf: false, channel: .system)
        }
        try rig.store.insertSpeaker(meetingID: rig.meeting, label: "Zenon Testowy", isSelf: false, channel: .mic)
        let me = try rig.store.insertSpeaker(meetingID: rig.meeting, label: "Ja", isSelf: true, channel: .mic)
        var action = rig.detected(role: .unsure)
        if !knownSpeaker { action.evidence.speakerID = nil }
        let key = try #require(try rig.detect([action]).first)
        let card = try await rig.card(key)
        #expect(card.speaker?.candidates.map(\.name) == ["Ja", "Anna Testowa", "Marek Testowy"])
        #expect(card.speaker?.candidates.first == .init(id: String(me), name: "Ja", isSelf: true))
        // The default label of somebody who was Marek is nobody to choose.
        try rig.store.renameSpeaker(rig.marek, label: "Mówca 2")
        #expect(
            try await rig.card(key).speaker?.candidates.map(\.name) == ["Ja", "Anna Testowa", "Iwona Testowa"])
        await #expect(throws: MeetingActionSourceError.invalidArgument) {
            try await rig.source.chooseOwner(key, String(rig.marek))
        }
    }

    /// Codex C5: three named speakers on a track and nobody marked as the user; the third one promised it. The whole
    /// pipeline stores the unsure card without its speaker id (`ActionsPipeline.record`), and the question still offers
    /// the one the quoted segment gives the words to, not the first two by id.
    @Test func theQuestionOffersTheOneWhoSaidIt() async throws {
        let rig = try SourceRig()
        let iwona = try rig.store.insertSpeaker(
            meetingID: rig.meeting, label: "Iwona Testowa", isSelf: false, channel: .system)
        try rig.store.write {
            try $0.execute(
                sql: "UPDATE meeting_segment SET speaker_id = ? WHERE id = ?", arguments: [iwona, rig.segment])
        }
        let document = try #require(try rig.store.loadDocument(id: rig.meeting))
        let pipeline = PipelineFixtures.pipeline(document, targets: PipelineFixtures.google)
        let answer = PipelineFixtures.answer([
            PipelineFixtures.action(
                "mail", "google", "I will send it", speaker: "Iwona Testowa", title: "Send the offer",
                ["text": "Sending the offer."])
        ])
        let outcome = try pipeline.detect([answer])
        #expect(outcome.actions.count == 1)
        let detected = try #require(outcome.actions.first)
        #expect(detected.evidence.speakerRole == .unsure && detected.evidence.speakerID == nil)
        _ = try rig.store.beginDetection(rig.meeting)
        let stored = try #require(
            try rig.store.finishDetection(
                rig.meeting, actions: outcome.actions, writer: ActionsFixtureSet.claudeMark,
                promptVersion: ActionsPrompt.version,
                at: Date(timeIntervalSince1970: 2000)))
        let key = ActionKey(pluginID: "meetings", id: try #require(stored.first))
        let card = try await rig.card(key)
        #expect(card.speaker?.name == "Iwona Testowa")
        #expect(
            card.speaker?.candidates.map(\.id) == ["self", String(iwona), String(rig.anna)],
            "candidates: \(card.speaker?.candidates.map(\.id) ?? [])")
        #expect(card.state == .needsYou)
        let answered = try await rig.source.chooseOwner(key, String(iwona))
        #expect(answered.speaker?.chosenCandidateID == String(iwona))
    }

    /// The detection asked because of something no field shows (a person or a day it could not read):
    /// with the app's fields known and the required ones filled, the card still asks, also when it is read again, until
    /// the user changes it.
    @Test func aCardTheDetectionAskedAboutAsksUntilTheUserChangesIt() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let key = try #require(try rig.detect([rig.detected(readiness: .needsYou)]).first)
        let card = try await rig.card(key)
        #expect(card.state == .needsYou)
        #expect(try await rig.source.inbox(after: nil, limit: 10).map(\.state) == [.needsYou])
        #expect(try await rig.source.approve(key, revision: card.revision, shownAccountID: nil) == .needsYou)
        #expect(try rig.store.action(uuid: key.id)?.state == .needsYou)
        let edited = try await rig.source.edit(key, field: subject, value: .text("New"))
        #expect(edited.state == .ready)
        #expect(try rig.store.action(uuid: key.id)?.state == .ready)
    }

    /// The user's answer stays while its speaker has a name and is on that track, also when the two names the question
    /// offers are others by now: it is one more entry after them.
    @Test func aChosenOwnerStaysWhenAnotherSpeakerIsNamed() async throws {
        let rig = try SourceRig()
        let iwona = try rig.store.insertSpeaker(
            meetingID: rig.meeting, label: "Iwona Testowa", isSelf: false, channel: .system)
        let key = try #require(try rig.detect([rig.detected(role: .unsure)]).first)
        try rig.store.renameSpeaker(rig.marek, label: "Mówca 2")
        let answered = try await rig.source.chooseOwner(key, String(iwona))
        #expect(answered.speaker?.candidates.map(\.id) == ["self", String(rig.anna), String(iwona)])
        try rig.store.renameSpeaker(rig.marek, label: "Marek Testowy")
        let card = try await rig.card(key)
        #expect(card.speaker?.candidates.map(\.id) == ["self", String(rig.anna), String(rig.marek), String(iwona)])
        #expect(card.speaker?.chosenCandidateID == String(iwona))
        #expect(card.state == .ready)
        // Without a name the answer names nobody to choose.
        try rig.store.renameSpeaker(iwona, label: "Mówca 3")
        let unnamed = try await rig.card(key)
        #expect(unnamed.speaker?.candidates.map(\.id) == ["self", String(rig.anna), String(rig.marek)])
        #expect(unnamed.speaker?.chosenCandidateID == nil && unnamed.state == .needsYou)
    }

    /// A chosen speaker of the other track is no candidate for this card's question.
    @Test func aChosenOwnerOfAnotherTrackIsNotKept() async throws {
        let rig = try SourceRig()
        let key = try #require(try rig.detect([rig.detected(role: .unsure)]).first)
        try await rig.source.chooseOwner(key, String(rig.marek))
        try rig.store.write {
            try $0.execute(
                sql: "UPDATE meeting_speaker SET source_channel = 'mic' WHERE id = ?", arguments: [rig.marek])
        }
        let card = try await rig.card(key)
        #expect(card.speaker?.candidates.map(\.id) == ["self", String(rig.anna)])
        #expect(card.speaker?.chosenCandidateID == nil && card.state == .needsYou)
    }

    /// The track of the speaker the card names counts, also when the quoted sentence was heard on the other one.
    @Test func theCandidatesAreOfTheTrackOfTheCardsSpeaker() async throws {
        let rig = try SourceRig()
        let zenon = try rig.store.insertSpeaker(
            meetingID: rig.meeting, label: "Zenon Testowy", isSelf: false, channel: .mic)
        var action = rig.detected(role: .unsure)
        action.evidence.speakerID = zenon
        let key = try #require(try rig.detect([action]).first)
        #expect(try await rig.card(key).speaker?.candidates.filter { !$0.isSelf }.map(\.name) == ["Zenon Testowy"])
    }

    /// An answer that names a speaker who is gone is no answer: the card asks again.
    @Test func anOwnerWhoIsGoneIsAskedForAgain() async throws {
        let rig = try SourceRig()
        let key = try #require(try rig.detect([rig.detected(role: .unsure)]).first)
        try await rig.source.chooseOwner(key, String(rig.marek))
        try rig.store.write { try $0.execute(sql: "DELETE FROM meeting_speaker WHERE id = ?", arguments: [rig.marek]) }
        let card = try await rig.card(key)
        #expect(card.speaker?.chosenCandidateID == nil && card.state == .needsYou)
        #expect(try await rig.source.approve(key, revision: card.revision, shownAccountID: nil) == .needsYou)
    }

    @Test func theUserIsOneCandidateUnderTheirOwnName() async throws {
        var settings = ProviderFixtures.chosen
        settings["plugins.meetings.selfName"] = .string("Ewa Testowa")
        let rig = try SourceRig(settings: settings)
        let key = try #require(try rig.detect([rig.detected(role: .unsure)]).first)
        let answered = try await rig.source.chooseOwner(key, "self")
        let me = answered.speaker?.candidates.filter(\.isSelf)
        #expect(me == [.init(id: "self", name: "Ewa Testowa", isSelf: true)])
        #expect(answered.speaker?.chosenCandidateID == "self")
        // "To ja" later: the answer is that speaker, and there is still one candidate for the user.
        _ = try rig.store.markSelf(speakerID: rig.marek)
        let later = try await rig.card(key)
        #expect(later.speaker?.candidates.filter(\.isSelf).map(\.id) == [String(rig.marek)])
        #expect(later.speaker?.chosenCandidateID == String(rig.marek))
    }

    @Test func aPersonInAFieldHasTheNameTheSpeakerHasNow() async throws {
        let rig = try SourceRig()
        let field = StoredActionField(
            id: to, type: .people,
            value: .people([
                ActionPerson(name: "Speaker 2", speakerID: String(rig.marek)),
                ActionPerson(name: "Ola", address: "ola@example.com"),
            ]))
        let key = try #require(try rig.detect([rig.detected(fields: [field])]).first)
        let before = try await rig.card(key)
        try rig.store.renameSpeaker(rig.marek, label: "Marek Nowy")
        let renamed = try await rig.card(key)
        #expect(
            renamed.fields.first?.value
                == .people([
                    ActionPerson(name: "Marek Nowy", speakerID: String(rig.marek)),
                    ActionPerson(name: "Ola", address: "ola@example.com"),
                ]))
        #expect(renamed.revision != before.revision)
        try rig.store.write { try $0.execute(sql: "DELETE FROM meeting_speaker WHERE id = ?", arguments: [rig.marek]) }
        let gone = try await rig.card(key)
        #expect(
            gone.fields.first?.value
                == .people([ActionPerson(name: "Speaker 2"), ActionPerson(name: "Ola", address: "ola@example.com")]))
    }

    @Test func anEditIsStoredAnsweredAndAnnounced() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let key = try #require(try rig.detect([rig.detected()]).first)
        let before = try await rig.card(key)
        var changes = rig.source.changes().makeAsyncIterator()
        let edited = try await rig.source.edit(key, field: subject, value: .text("New"))
        #expect(edited.isEdited && edited.fields.first?.value == .text("New"))
        #expect(edited.revision != before.revision)
        // Required, so that an edit nobody announces fails here and does not wait for the stream.
        try #require(rig.changes.get() == 1)
        #expect(await changes.next() != nil)
        #expect(try await rig.card(key) == edited)
        // Emptying a required field asks the user, in the database too; filling it in again ends that.
        #expect(try await rig.source.edit(key, field: subject, value: .empty).state == .needsYou)
        #expect(try rig.store.action(uuid: key.id)?.state == .needsYou)
        #expect(try await rig.source.edit(key, field: subject, value: .text("Again")).state == .ready)
        #expect(try rig.store.action(uuid: key.id)?.state == .ready)
        #expect(rig.connectors.forbidden.get().isEmpty)
    }

    /// The contract: a method that throws changed nothing. Here the readiness that follows from the edit cannot be
    /// written.
    @Test func anEditWhoseReadinessCannotBeStoredChangesNothing() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let key = try #require(try rig.detect([rig.detected()]).first)
        try rig.store.write {
            try $0.execute(
                sql: """
                    CREATE TRIGGER refuse BEFORE UPDATE OF state ON meeting_action
                    BEGIN SELECT RAISE(ABORT, 'no'); END
                    """)
        }
        let before = try ActionsRig.dump(rig.store)
        await #expect(throws: MeetingActionSourceError.storeUnavailable) {
            try await rig.source.edit(key, field: subject, value: .empty)
        }
        #expect(try ActionsRig.dump(rig.store) == before)
        #expect(rig.changes.get() == 0)
    }

    /// Two windows edit the same field. Whichever comes second, the row says what the stored value needs.
    @Test(arguments: [2, 3])
    func theReadinessIsAlwaysTheOneOfTheStoredValue(call: Int) async throws {
        let connectors = DrawOnlyConnectors(specs: Self.specs)
        let rig = try SourceRig(connectors)
        let key = try #require(try rig.detect([rig.detected()]).first)
        _ = try await rig.card(key)
        let source = rig.source
        let other = CountLatch()
        connectors.interruption.update {
            $0 = (
                call,
                {
                    _ = try? await source.edit(key, field: subject, value: .text("Filled"))
                    other.increment()
                }
            )
        }
        try await rig.source.edit(key, field: subject, value: .empty)
        _ = try await rig.card(key)
        #expect(other.count == 1)
        let stored = try #require(try rig.store.action(uuid: key.id))
        let isEmpty = stored.fields.first { $0.id == subject }?.value == .empty
        #expect((stored.state == .needsYou) == isEmpty)
    }

    /// A value or a type a newer build stored can only be lost here: it is shown and nothing changes it, also when the
    /// app offers an editor for the field. Another field can be edited, and the JSON of this one stays as it was.
    @Test(
        arguments: [
            #"{"id":"to","type":"text","value":{"mesh":[1.50],"type":"hologram"}}"#,
            #"{"id":"to","type":"map","value":{"text":"52.2,21.0","type":"text"}}"#,
            #"{"id":"to","type":"unsupported","value":{"type":"empty"}}"#,
        ], [true, false])
    func whatThisBuildDoesNotKnowIsReadOnly(field: String, connected: Bool) async throws {
        let specs = [
            ActionFieldSpec(id: to, label: .verbatim("To"), type: .text),
            ActionFieldSpec(id: subject, label: .verbatim("Subject"), type: .text, isRequired: true),
        ]
        let rig = try SourceRig(DrawOnlyConnectors(specs: connected ? specs : []))
        let key = try #require(try rig.detect([rig.detected()]).first)
        let json = #"{"v":1,"fields":["# + field + #",{"id":"subject","type":"text","value":{"type":"empty"}}]}"#
        try rig.force(key, "proposed_json = '\(json)'")
        let card = try await rig.card(key)
        #expect(card.fields.map(\.isEditable) == [false, true])
        // Reported as `unsupported` (the contract of `ActionValue`), never as the value it seems to carry.
        #expect(card.fields.first?.value.isUnsupported == true)
        let before = try ActionsRig.dump(rig.store)
        for value in [ActionValue.text("x"), .empty] {
            await #expect(throws: MeetingActionSourceError.invalidArgument) {
                try await rig.source.edit(key, field: to, value: value)
            }
            #expect(try rig.store.editActionField(key.id, field: to, value: value) == false)
        }
        #expect(try ActionsRig.dump(rig.store) == before)
        try await rig.source.edit(key, field: subject, value: .text("New"))
        let stored = try rig.store.read {
            try String.fetchAll($0, sql: "SELECT proposed_json || edited_json FROM meeting_action")
        }
        #expect(stored == [json + #"{"v":1,"values":[{"id":"subject","value":{"text":"New","type":"text"}}]}"#])
    }

    /// A known field for which the app asks with a type this build has no editor for.
    @Test func aTypeOfTheAppThisBuildDoesNotKnowIsReadOnly() async throws {
        let rig = try SourceRig(
            DrawOnlyConnectors(specs: [
                ActionFieldSpec(id: subject, label: .verbatim("Subject"), type: ActionFieldType(rawValue: "map"))
            ]))
        let key = try #require(try rig.detect([rig.detected()]).first)
        let card = try await rig.card(key)
        #expect(card.fields.map(\.isEditable) == [false])
        #expect(card.fields.first?.value == .unsupported(reason: "map"))
        await #expect(throws: MeetingActionSourceError.invalidArgument) {
            try await rig.source.edit(key, field: subject, value: .empty)
        }
    }

    /// A required field of a type this build does not know cannot be sent, whatever text its JSON carries: the card
    /// asks, and approving is refused.
    @Test func aRequiredFieldOfAnUnknownTypeKeepsTheCardAsking() async throws {
        let rig = try SourceRig(
            DrawOnlyConnectors(specs: [
                ActionFieldSpec(id: subject, label: .verbatim("Subject"), type: .text, isRequired: true)
            ]))
        let key = try #require(try rig.detect([rig.detected()]).first)
        let json = #"{"v":1,"fields":[{"id":"subject","type":"map","value":{"text":"52.2,21.0","type":"text"}}]}"#
        try rig.force(key, "proposed_json = '\(json)'")
        let card = try await rig.card(key)
        #expect(card.fields.first?.value == .unsupported(reason: "map"))
        #expect(card.state == .needsYou)
        #expect(try await rig.source.approve(key, revision: card.revision, shownAccountID: nil) == .needsYou)
    }

    /// The same for a value that came with an edit of a newer build.
    @Test func anEditOfANewerBuildIsNotReplaced() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let key = try #require(try rig.detect([rig.detected()]).first)
        try rig.force(
            key, #"edited_json = '{"v":1,"values":[{"id":"subject","value":{"type":"hologram","mesh":[1]}}]}'"#)
        let before = try ActionsRig.dump(rig.store)
        await #expect(throws: MeetingActionSourceError.invalidArgument) {
            try await rig.source.edit(key, field: subject, value: .text("x"))
        }
        #expect(try ActionsRig.dump(rig.store) == before)
    }

    /// An event whose length was not said is stored with its day or its start (`ActionDate`), and calendars take a start
    /// and an end: the time is shown and counts as missing, whatever the row says and also where it may stay empty.
    @Test(arguments: [ActionReadiness.ready, .needsYou], [true, false])
    func aTimeWithoutItsEndIsStillMissing(readiness: ActionReadiness, isRequired: Bool) async throws {
        let when = ActionFieldID(rawValue: "when")
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let range = ActionValue.timeRange(ActionTimeRange(start: start, end: start.addingTimeInterval(1800)))
        let rig = try SourceRig(
            DrawOnlyConnectors(specs: [
                ActionFieldSpec(id: when, label: .verbatim("When"), type: .timeRange, isRequired: isRequired),
                ActionFieldSpec(id: subject, label: .verbatim("Subject"), type: .text),
            ]))
        let unfinished: [(ActionFieldType, ActionValue)] = [
            (.date, .date(.day(year: 2026, month: 12, day: 18))), (.dateTime, .date(.dateTime(start))),
        ]
        let title = StoredActionField(id: subject, type: .text, value: .text("Demo"))
        let keys = try rig.detect(
            unfinished.map { type, value in
                rig.detected(
                    kind: .event, readiness: readiness,
                    fields: [StoredActionField(id: when, type: type, value: value), title])
            })
        for (key, (_, value)) in zip(keys, unfinished) {
            let card = try await rig.card(key)
            #expect(card.state == .needsYou)
            #expect(
                card.fields.first?.type == .timeRange && card.fields.first?.value == value, "what is known is shown")
            #expect(try await rig.card(key).revision == card.revision)
            #expect(try await rig.source.approve(key, revision: card.revision, shownAccountID: nil) == .needsYou)
            // Another field does not finish it, and the same value is refused.
            #expect(try await rig.source.edit(key, field: subject, value: .text("New")).state == .needsYou)
            #expect(try rig.store.action(uuid: key.id)?.state == .needsYou)
            await #expect(throws: MeetingActionSourceError.invalidArgument) {
                try await rig.source.edit(key, field: when, value: value)
            }
            #expect(try await rig.source.edit(key, field: when, value: range).state == .ready)
            #expect(try rig.store.action(uuid: key.id)?.state == .ready)
            let emptied = try await rig.source.edit(key, field: when, value: .empty)
            #expect(emptied.state == (isRequired ? .needsYou : .ready))
        }
    }

    /// The stored type alone says that the end is missing, so nothing has to be connected for the card to ask.
    @Test func aTimeWithoutItsEndIsMissingWithoutTheAppsFieldsToo() async throws {
        let rig = try SourceRig()
        let when = StoredActionField(
            id: ActionFieldID(rawValue: "when"), type: .timeRange,
            value: .date(.day(year: 2026, month: 12, day: 18)))
        let key = try #require(try rig.detect([rig.detected(kind: .event, fields: [when])]).first)
        let card = try await rig.card(key)
        #expect(card.state == .needsYou)
        #expect(try await rig.source.approve(key, revision: card.revision, shownAccountID: nil) == .needsYou)
    }

    /// A day is not yet a day with an hour; a whole value of the field's type is enough.
    @Test func onlyATimeWithLessThanItsFieldTakesIsUnfinished() {
        let day = ActionValue.date(.day(year: 2026, month: 12, day: 18))
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let moment = ActionValue.date(.dateTime(start))
        let range = ActionValue.timeRange(ActionTimeRange(start: start, end: start))
        let cases: [(ActionFieldType, ActionValue, Bool)] = [
            (.timeRange, day, true), (.timeRange, moment, true), (.timeRange, range, false), (.dateTime, day, true),
            (.dateTime, moment, false), (.date, day, false), (.timeRange, .empty, false),
        ]
        for (type, value, expected) in cases {
            let field = ActionField(id: subject, label: .verbatim("When"), type: type, value: value)
            #expect(field.isUnfinishedTime == expected, "\(type.rawValue)")
        }
    }

    /// Nobody can say what is missing without the app's fields, so a card that asks goes on asking.
    @Test func aCardThatAsksStaysSoWhileItsAppIsUnknown() async throws {
        let rig = try SourceRig()
        let key = try #require(try rig.detect([rig.detected(readiness: .needsYou)]).first)
        #expect(try await rig.source.edit(key, field: subject, value: .text("New")).state == .needsYou)
        #expect(try rig.store.action(uuid: key.id)?.state == .needsYou)
    }

    @Test func aValueTheFieldDoesNotTakeChangesNothing() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let fields = [
            StoredActionField(id: subject, type: .text, value: .text("Offer")),
            StoredActionField(id: body, type: .longText, value: .longText("Hi")),
        ]
        let key = try #require(try rig.detect([rig.detected(fields: fields)]).first)
        let before = try ActionsRig.dump(rig.store)
        let refused: [(ActionFieldID, ActionValue)] = [
            (subject, .toggle(true)), (subject, .text("longer than ten")), (subject, .unsupported(reason: "x")),
            (body, .longText("fixed by the app")), (ActionFieldID(rawValue: "cc"), .text("x")),
        ]
        for (field, value) in refused {
            await #expect(throws: MeetingActionSourceError.invalidArgument) {
                try await rig.source.edit(key, field: field, value: value)
            }
        }
        await #expect(throws: MeetingActionSourceError.invalidArgument) {
            try await rig.source.chooseOwner(key, String(rig.marek))
        }
        #expect(try ActionsRig.dump(rig.store) == before)
        #expect(rig.changes.get() == 0)
    }

    @Test func onlyAnAccountTheCardOffersCanBeChosen() async throws {
        let google = ConnectorID(rawValue: "google")
        let accounts = ["a", "b"].map {
            ActionAccount(id: $0, connectorID: google, appName: "Google", address: "\($0)@example.com")
        }
        let rig = try SourceRig(DrawOnlyConnectors(accounts: accounts))
        let key = try #require(try rig.detect([rig.detected()]).first)
        let before = try await rig.card(key)
        #expect(before.accountChoices == accounts && before.chosenAccountID == nil)
        let chosen = try await rig.source.chooseAccount(key, "b")
        #expect(chosen.chosenAccountID == "b" && !chosen.isEdited && chosen.revision != before.revision)
        await #expect(throws: MeetingActionSourceError.invalidArgument) {
            try await rig.source.chooseAccount(key, "c")
        }
    }

    /// "Send emails from" decides only for cards without a choice. `ActionConnectors` names two accounts at most (the
    /// card's app and the preferred one), so a chosen one it does not name now stays chosen and no other is shown as
    /// the choice; with no mail account connected at all the card says that it is not connected.
    @Test func theChosenAccountOutlivesThePreference() async throws {
        let accounts = ["google", "microsoft"].map {
            ActionAccount(
                id: $0, connectorID: ConnectorID(rawValue: $0), appName: $0, address: "ola@\($0).example.com")
        }
        let connectors = DrawOnlyConnectors(specs: Self.specs, accounts: accounts)
        let rig = try SourceRig(connectors)
        let keys = try rig.detect([rig.detected(), rig.detected()])
        let chosen = try await rig.source.chooseAccount(keys[0], "microsoft")
        connectors.preferred.update { $0 = accounts[0] }
        let later = try await rig.card(keys[0])
        #expect(later.chosenAccountID == "microsoft" && later.revision == chosen.revision)
        #expect(later.state == .ready)
        #expect(try await rig.card(keys[1]).chosenAccountID == nil)

        connectors.preferred.update { $0 = nil }
        connectors.own.update { $0 = nil }
        let gone = try await rig.card(keys[0])
        #expect(gone.chosenAccountID == "microsoft" && gone.accountChoices.isEmpty)
        #expect(gone.state == .notConnected)
        #expect(
            try await rig.source.approve(keys[0], revision: gone.revision, shownAccountID: "microsoft")
                == .notConnected)
        #expect(try await rig.card(keys[1]).state == .ready, "a card without a choice is as before")
        #expect(try rig.store.action(uuid: keys[0].id)?.state == .ready)
        // Another edit neither forgets the choice nor stores the connection as a state.
        try await rig.source.edit(keys[0], field: subject, value: .text("New"))
        #expect(try rig.store.action(uuid: keys[0].id)?.edits.account == "microsoft")
        connectors.preferred.update { $0 = accounts[1] }
        #expect(try await rig.card(keys[0]).state == .ready)
        #expect(connectors.forbidden.get().isEmpty)
    }

    @Test func webhooksAndCRMCardsAreNotThereYet() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let key = try #require(try rig.detect([rig.detected()]).first)
        let card = try await rig.card(key)
        let before = try ActionsRig.dump(rig.store)
        #expect(try await rig.source.sendToAutomation(key, webhook: "w", revision: card.revision) == .notConnected)
        await #expect(throws: MeetingActionSourceError.unavailable) {
            _ = try await rig.source.crmLogCard(for: rig.note, connector: ConnectorID(rawValue: "hubspot"))
        }
        #expect(try ActionsRig.dump(rig.store) == before)
        #expect(rig.connectors.forbidden.get().isEmpty)
    }

    /// A click names the card the user saw. After a change in another window the old revision answers where the card
    /// is, and nothing is asked of the app.
    @Test func aStaleRevisionIsRefused() async throws {
        let rig = try SourceRig()
        let key = try #require(try rig.detect([rig.detected()]).first)
        let seen = try await rig.card(key)
        let now = try await rig.source.edit(key, field: subject, value: .text("New"))
        #expect(seen.revision != now.revision)
        let before = try ActionsRig.dump(rig.store)
        #expect(try await rig.source.approve(key, revision: seen.revision, shownAccountID: nil) == .ready)
        #expect(try await rig.source.sendToAutomation(key, webhook: "w", revision: seen.revision) == .ready)
        #expect(try await rig.source.openAsDraft(key, revision: seen.revision, shownAccountID: nil) == .ready)
        #expect(try ActionsRig.dump(rig.store) == before)
        #expect(rig.connectors.forbidden.get().isEmpty)
    }

    @Test func theRevisionFollowsEverythingTheCardShowsAndSends() async throws {
        let rig = try SourceRig()
        let key = try #require(try rig.detect([rig.detected()]).first)
        var seen = [try await rig.card(key).revision]
        #expect(try await rig.card(key).revision == seen[0], "the same card, the same revision")
        let changes: [(String, () throws -> Void)] = [
            ("the speaker's name", { try rig.store.renameSpeaker(rig.anna, label: "Anna Nowa") }),
            ("the meeting's title", { try rig.store.setTitle(rig.meeting, title: "Plan") }),
            (
                "the meeting's date",
                { try rig.store.write { try $0.execute(sql: "UPDATE meeting SET started_at = 1001") } }
            ),
            ("the title", { try rig.force(key, "title = 'Other'") }),
            ("the quote", { try rig.force(key, "quote = 'I will'") }),
            ("the connector", { try rig.force(key, "connector = 'microsoft'") }),
            ("the tool", { try rig.force(key, "tool_name = 'send'") }),
            ("the schema", { try rig.force(key, "schema_fingerprint = 'abc'") }),
            ("the layout", { try rig.force(key, #"flags_json = '{"fallbackLayout":true}'"#) }),
        ]
        for (name, change) in changes {
            try change()
            let revision = try await rig.card(key).revision
            #expect(!seen.contains(revision), "\(name)")
            seen.append(revision)
        }
    }

    @Test(arguments: [
        ("state = 'holding', hold_until = 3010", ActionState.holding(until: Date(timeIntervalSince1970: 3010))),
        ("state = 'running'", .running), ("state = 'dismissed'", .dismissed),
        ("state = 'unknownOutcome', failure = 'unknownOutcome'", .unknownOutcome),
        ("state = 'failed', failure = 'notConnected'", .ready),
        ("state = 'failed', failure = 'signInExpired'", .ready),
        ("state = 'failed', failure = 'offline'", .failed(.offline)),
        ("state = 'failed', failure = 'aCodeOfANewerBuild'", .unknownOutcome),
    ])
    func everyStoredStateHasItsCardState(assignment: String, state: ActionState) async throws {
        let rig = try SourceRig()
        let key = try #require(try rig.detect([rig.detected()]).first)
        try rig.force(key, assignment)
        let card = try await rig.card(key)
        #expect(card.state == state)
        let moving = [.holding(until: Date(timeIntervalSince1970: 3010)), .running, .dismissed].contains(state)
        if moving {
            #expect(try await rig.source.approve(key, revision: card.revision, shownAccountID: nil) == state)
            await #expect(throws: MeetingActionSourceError.notEditable) {
                try await rig.source.edit(key, field: subject, value: .text("x"))
            }
        }
    }

    @Test func aManualCardHasNoQuoteAndNoSpeaker() async throws {
        let rig = try SourceRig()
        let uuid = try #require(
            try rig.store.insertManualAction(
                rig.meeting,
                content: NewActionContent(
                    kind: .record, connector: ConnectorID(rawValue: "hubspot"), title: "Save", fields: []),
                at: .now))
        let card = try await rig.card(ActionKey(pluginID: "meetings", id: uuid))
        #expect(card.origin == .manual && card.quote == nil && card.speaker == nil)
    }

    @Test func listedChoicesAreSearchedHereAndNothingIsLookedUp() async throws {
        let team = ActionFieldID(rawValue: "team")
        let listed = [ActionChoice(id: "1", title: "Sales"), ActionChoice(id: "2", title: "Support")]
        let connectors = DrawOnlyConnectors(specs: [
            ActionFieldSpec(id: team, label: .verbatim("Team"), type: .choice, listedChoices: listed),
            ActionFieldSpec(id: to, label: .verbatim("To"), type: .people),
        ])
        let rig = try SourceRig(connectors)
        let key = try #require(
            try rig.detect([rig.detected(fields: [StoredActionField(id: team, type: .choice, value: .empty)])]).first)
        #expect(try await rig.source.choices(key, field: team, query: " ") == listed)
        #expect(try await rig.source.choices(key, field: team, query: "sal").map(\.id) == ["1"])
        await #expect(throws: MeetingActionSourceError.unavailable) {
            _ = try await rig.source.choices(key, field: to, query: "Ewa")
        }
        #expect(connectors.forbidden.get().isEmpty)
    }

    @Test func aFailedDetectionIsTriedAgainAndAnythingElseIsRefused() async throws {
        let rig = try SourceRig()
        await rig.rig.service.start()
        let id = try await rig.rig.meeting()
        let note = NoteKey(pluginID: "meetings", id: try rig.rig.uuid(id))
        #expect(rig.source.detectionStatus(for: note) == .none)
        await #expect(throws: MeetingActionSourceError.unavailable) { try await rig.source.retryDetection(for: note) }
        _ = try rig.store.beginDetection(id)
        try rig.store.settleDetection(id, as: .failed)
        try await rig.source.retryDetection(for: note)
        await rig.rig.settle()
        #expect(rig.source.detectionStatus(for: note) == .ready(count: 1))
        await #expect(throws: MeetingActionSourceError.notFound) {
            try await rig.source.retryDetection(for: NoteKey(pluginID: "meetings", id: "none"))
        }
        await #expect(throws: MeetingActionSourceError.invalidArgument) {
            try await rig.source.retryDetection(for: NoteKey(pluginID: "notes", id: "m-1"))
        }
    }

    @Test func seeingTheActionsIsStoredAndAnnounced() async throws {
        let rig = try SourceRig()
        await rig.source.markSeen(rig.note)
        #expect(try rig.store.actionsSeenAt(of: rig.meeting) != nil)
        #expect(rig.changes.get() == 1)
    }

    @Test func aClosedLibraryAndANewerSchemaSayNoWithoutContent() async throws {
        let rig = try SourceRig()
        let key = try #require(try rig.detect([rig.detected()]).first)
        try rig.store.write {
            try $0.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v99-synthetic-later')")
        }
        let before = try ActionsRig.dump(rig.store)
        #expect(try await rig.source.actions(for: rig.note).count == 1)
        await #expect(throws: MeetingActionSourceError.readOnly) {
            try await rig.source.edit(key, field: subject, value: .text("New"))
        }
        await rig.source.markSeen(rig.note)
        #expect(try ActionsRig.dump(rig.store) == before && rig.changes.get() == 0)
        rig.rig.library.close()
        await #expect(throws: MeetingActionSourceError.storeUnavailable) {
            _ = try await rig.source.actions(for: rig.note)
        }
        #expect(await rig.source.waitingCount() == 0)
    }

    /// A card whose column SQLite cannot convert is left out, and what fails underneath never names its text.
    @Test func aDatabaseErrorBecomesAContentFreeOne() async throws {
        let rig = try SourceRig()
        try rig.detect([rig.detected()])
        try rig.store.write { try $0.execute(sql: "DROP TABLE meeting_action") }
        await #expect(throws: MeetingActionSourceError.storeUnavailable) {
            _ = try await rig.source.actions(for: rig.note)
        }
    }
}

// MARK: A reported withdrawal (`ActionFlags.withdrawalReported`, PR #418)

extension MeetingActionSourceTests {
    private static let reported = ActionFlags(conditional: true, withdrawalReported: true)
    /// Flags as a detection by Claude stores them: they also say who wrote the card.
    private static func byClaude(_ flags: ActionFlags) -> ActionFlags {
        var flags = flags
        flags.writtenBy = "claude"
        return flags
    }

    /// The reason the card asks is in the model after every read, from the stored flag alone: also for a row that says
    /// `ready`, and in the inbox, and approving it does not answer the question.
    @Test func aCardWithAReportedWithdrawalAsksWithItsReasonAfterEveryRead() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let key = try #require(try rig.detect([rig.detected(flags: Self.reported)]).first)
        let card = try await rig.card(key)
        #expect(card.state == .needsYou)
        #expect(try await rig.source.askReason(of: key) == .withdrawalReported)
        // Whatever the row says: the flag decides.
        try rig.force(key, "state = 'ready'")
        let read = try await rig.card(key)
        #expect(read.state == .needsYou && read.revision == card.revision)
        #expect(try await rig.source.inbox(after: nil, limit: 10).map(\.state) == [.needsYou])
        #expect(try await rig.source.askReason(of: key) == .withdrawalReported)
        #expect(try await rig.source.approve(key, revision: read.revision, shownAccountID: nil) == .needsYou)
        // Reading changes nothing in the row: the flag stays, and so does what the row says.
        #expect(try rig.store.action(uuid: key.id)?.flags == Self.byClaude(Self.reported))
        let row = try rig.store.write {
            try String.fetchOne($0, sql: "SELECT state FROM meeting_action WHERE uuid = ?", arguments: [key.id])
        }
        #expect(row == "ready")
    }

    /// Without the app's fields nobody can say nothing is missing: the card keeps asking, with its reason.
    @Test func aCardWithAReportedWithdrawalAsksWhileNoAppIsConnected() async throws {
        let rig = try SourceRig()
        let key = try #require(try rig.detect([rig.detected(flags: Self.reported)]).first)
        #expect(try await rig.card(key).state == .needsYou)
        #expect(try await rig.source.askReason(of: key) == .withdrawalReported)
        let edited = try await rig.source.edit(key, field: subject, value: .text("New"))
        #expect(edited.state == .needsYou)
        #expect(try await rig.source.askReason(of: key) == .withdrawalReported)
    }

    /// An event takes a start with an end: the day alone that Lintel suggests is shown and not saved as it is, and the
    /// day with an hour answers both.
    @Test func anEventsSuggestedDayIsTakenWithAnHour() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let when = ActionFieldID(rawValue: "when")
        let day = ActionDate.day(year: 2027, month: 1, day: 8)
        let fields = [
            StoredActionField(id: subject, type: .text, value: .text("Offer")),
            StoredActionField(id: when, type: .timeRange, value: .date(day)),
        ]
        let key = try #require(
            try rig.detect([
                rig.detected(
                    role: .self, kind: .event, readiness: .needsYou, fields: fields,
                    flags: ActionFlags(suggestedDate: true, unconfirmedDate: true))
            ]).first)
        let asked = try await rig.card(key)
        #expect(asked.state == .needsYou && asked.fields.first { $0.id == when }?.value == .date(day))
        await #expect(throws: MeetingActionSourceError.invalidArgument) {
            try await rig.source.edit(key, field: when, value: .date(day))
        }
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        try await rig.source.edit(
            key, field: when, value: .timeRange(ActionTimeRange(start: start, end: start.addingTimeInterval(3600))))
        let card = try await rig.card(key)
        #expect(card.state == .ready && card.questions.isEmpty)
    }

    /// The promise still holds, and the day Lintel only suggests is still asked about (LIN-124).
    @Test func confirmingAPromiseLeavesTheSuggestedDayAsked() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let when = ActionFieldID(rawValue: "when")
        let fields = [
            StoredActionField(id: subject, type: .text, value: .text("Offer")),
            StoredActionField(id: when, type: .timeRange, value: .date(.day(year: 2027, month: 1, day: 8))),
        ]
        let flags = ActionFlags(withdrawalReported: true, suggestedDate: true, unconfirmedDate: true)
        let detected = rig.detected(role: .self, kind: .event, readiness: .needsYou, fields: fields, flags: flags)
        let key = try #require(try rig.detect([detected]).first)
        #expect(try await rig.card(key).questions.map(\.kind).contains(.withdrawnPromise))
        let confirmed = try await rig.source.confirmReportedWithdrawal(key)
        #expect(confirmed.state == .needsYou)
        #expect(confirmed.questions.map(\.kind) == [.unconfirmedDate])
        #expect(confirmed.fields.first { $0.id == when }?.isSuggested == true)
    }

    /// A title taken from the quote is asked about until the user changes it or sends it back as right: no other change
    /// of the card does (LIN-54).
    @Test func aTitleFromTheQuoteIsAskedUntilItIsChangedOrConfirmed() async throws {
        let rig = try SourceRig(
            DrawOnlyConnectors(specs: [
                ActionFieldSpec(id: subject, label: .verbatim("Subject"), type: .text, isRequired: true),
                ActionFieldSpec(id: body, label: .verbatim("Message"), type: .longText),
            ]))
        var flags = ActionFlags()
        flags.titleFromQuote = true
        let fields = [
            StoredActionField(id: subject, type: .text, value: .text("I will send it")),
            StoredActionField(id: body, type: .longText, value: .longText("Text.")),
        ]
        let detected = rig.detected(
            role: .self, kind: .mail, readiness: .needsYou, fields: fields, flags: flags)
        let key = try #require(try rig.detect([detected]).first)
        let asked = try await rig.card(key)
        #expect(asked.state == .needsYou)
        #expect(asked.questions.map(\.kind) == [.titleFromQuote])
        #expect(asked.questions.first?.field == subject)
        await #expect(throws: MeetingActionSourceError.self) {
            try await rig.source.confirmReportedWithdrawal(key)
        }
        let other = try await rig.source.edit(key, field: body, value: .longText("Another text."))
        #expect(other.state == .needsYou && other.questions.map(\.kind) == [.titleFromQuote])
        let shown = try #require(other.fields.first { $0.id == subject }?.value)
        let confirmed = try await rig.source.edit(key, field: subject, value: shown)
        #expect(confirmed.state == .ready && confirmed.questions.isEmpty)
    }

    /// Nothing of a card with a number nobody said goes out until the user changes its text or sends it back as right.
    @Test func aNumberOfTheTextIsAskedUntilTheTextIsChangedOrConfirmed() async throws {
        let rig = try SourceRig(
            DrawOnlyConnectors(specs: [
                ActionFieldSpec(id: subject, label: .verbatim("Subject"), type: .text, isRequired: true),
                ActionFieldSpec(id: body, label: .verbatim("Message"), type: .longText),
            ]))
        var flags = ActionFlags()
        flags.uncheckedNumbers = ["640"]
        let fields = [
            StoredActionField(id: subject, type: .text, value: .text("Offer")),
            StoredActionField(id: body, type: .longText, value: .longText("It is 640.")),
        ]
        let detected = rig.detected(
            role: .self, kind: .mail, readiness: .needsYou, fields: fields, flags: flags)
        let key = try #require(try rig.detect([detected]).first)
        let asked = try await rig.card(key)
        #expect(asked.state == .needsYou && asked.questions.map(\.kind) == [.uncheckedNumber])
        #expect(asked.questions.first?.field == body && asked.questions.first?.names == ["640"])
        let approved = try await rig.source.approve(key, revision: asked.revision, shownAccountID: nil)
        #expect(approved == .needsYou)
        let other = try await rig.source.edit(key, field: subject, value: .text("New"))
        #expect(other.state == .needsYou && other.questions.map(\.kind) == [.uncheckedNumber])
        let confirmed = try await rig.source.edit(key, field: body, value: .longText("It is 640."))
        #expect(confirmed.state == .ready && confirmed.questions.isEmpty)
    }

    /// No change of the card answers the question, on purpose as it is (decision of 2026-12-24, narrows PR #418): a day
    /// taken, a person picked or a title mended says nothing of the promise. Only "Still Holds" does.
    @Test func noChangeOfTheCardAnswersAReportedWithdrawal() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let key = try #require(try rig.detect([rig.detected(role: .unsure, flags: Self.reported)]).first)
        for value in [ActionValue.empty, .text("New")] {
            let edited = try await rig.source.edit(key, field: subject, value: value)
            #expect(edited.state == .needsYou)
        }
        #expect(try await rig.source.chooseOwner(key, String(rig.marek)).state == .needsYou)
        #expect(try await rig.source.askReason(of: key) == .withdrawalReported)
        #expect(try rig.store.action(uuid: key.id)?.flags.withdrawalReported == true)
        #expect(try await rig.source.confirmPromise(key).state == .ready)
        #expect(try await rig.card(key).state == .ready)
    }

    /// A card that asks only for its condition says so, one click answers it, and a reported withdrawal keeps its words.
    @Test(arguments: [true, false])
    func aConditionAsksWithItsOwnQuestion(isOnlyTheCondition: Bool) async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let flags = ActionFlags(conditional: true, withdrawalReported: true, asksForCondition: isOnlyTheCondition)
        let key = try #require(try rig.detect([rig.detected(flags: flags)]).first)
        let kind: ActionQuestion.Kind = isOnlyTheCondition ? .unconfirmedCondition : .withdrawnPromise
        #expect(try await rig.card(key).questions == [ActionQuestion(kind: kind)])
        #expect(try await rig.source.confirmPromise(key).state == .ready)
        let card = try await rig.card(key)
        #expect(card.state == .ready && card.questions.isEmpty)
    }

    /// Whatever else the card asks, both answers in either order make it `ready`, also when it is read again; between
    /// them it never waits without saying what for.
    @Test(arguments: OtherQuestion.allCases, [false, true])
    func theOtherAnswerAndTheConfirmationInEitherOrder(_ other: OtherQuestion, isConfirmedFirst: Bool) async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let day = ActionDate.day(year: 2027, month: 1, day: 8)
        let due = ActionFieldID(rawValue: "due")
        var flags = Self.reported
        var fields = [StoredActionField(id: subject, type: .text, value: .text("Offer"))]
        switch other {
        case .day, .noDay:
            flags.unconfirmedDate = true
            // The day could not be read either: something was asked about beside the withdrawal.
            flags.asksBesides = true
            fields.append(StoredActionField(id: due, type: .date, value: .date(day)))
        case .title: flags.asksBesides = true
        case .file: flags.needsFile = true
        case .owner: break
        }
        let key = try #require(
            try rig.detect([
                rig.detected(
                    role: other == .owner ? .unsure : .self, kind: fields.count > 1 ? .task : .mail,
                    readiness: .needsYou, fields: fields, flags: flags)
            ]).first)
        func answerTheOther() async throws {
            switch other {
            case .day: try await rig.source.edit(key, field: due, value: .date(day))
            case .noDay: try await rig.source.edit(key, field: due, value: .empty)
            case .title: try await rig.source.edit(key, field: subject, value: .text("For May"))
            case .file: try await rig.source.confirmNeededFile(key)
            case .owner: try await rig.source.chooseOwner(key, String(rig.marek))
            }
        }
        if isConfirmedFirst { try await rig.source.confirmPromise(key) } else { try await answerTheOther() }
        let between = try await rig.card(key)
        #expect(between.state == .needsYou)
        // A doubt no field shows is answered by any change of the card, as on a card with no withdrawal.
        if !(other == .title && isConfirmedFirst) { #expect(!between.questions.isEmpty) }
        if isConfirmedFirst { try await answerTheOther() } else { try await rig.source.confirmPromise(key) }
        let card = try await rig.card(key)
        #expect(card.state == .ready && card.questions.isEmpty)
        #expect(try await rig.source.askReason(of: key) == nil)
    }

    /// The sender says nothing of the promise: the choice leaves the question, and the flag.
    @Test func theSendersAccountDoesNotAnswerAReportedWithdrawal() async throws {
        let accounts = ["a", "b"].map {
            ActionAccount(
                id: $0, connectorID: ConnectorID(rawValue: "google"), appName: "Google", address: "\($0)@example.com")
        }
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs, accounts: accounts))
        let key = try #require(try rig.detect([rig.detected(flags: Self.reported)]).first)
        let chosen = try await rig.source.chooseAccount(key, "b")
        #expect(chosen.chosenAccountID == "b" && chosen.state == .needsYou)
        #expect(try await rig.source.askReason(of: key) == .withdrawalReported)
        #expect(try rig.store.action(uuid: key.id)?.flags == Self.byClaude(Self.reported))
    }

    /// The user confirms the promise without changing the card: the question goes and nothing else does.
    @Test func confirmingAnswersAReportedWithdrawalWithoutChangingTheCard() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let key = try #require(try rig.detect([rig.detected(flags: Self.reported)]).first)
        let asked = try await rig.card(key)
        let confirmed = try await rig.source.confirmReportedWithdrawal(key)
        #expect(confirmed.state == .ready && !confirmed.isEdited && confirmed.fields == asked.fields)
        #expect(try await rig.source.askReason(of: key) == nil)
        let stored = try #require(try rig.store.action(uuid: key.id))
        #expect(stored.flags == Self.byClaude(ActionFlags(conditional: true)) && stored.state == .ready)
        #expect(stored.edits.values.isEmpty)
        #expect(rig.changes.get() == 1)
        // The question is answered once: another confirmation has nothing to answer.
        await #expect(throws: MeetingActionSourceError.unavailable) {
            try await rig.source.confirmReportedWithdrawal(key)
        }
    }

    /// The confirmation answers the promise and nothing else the card asked about.
    @Test func confirmingKeepsTheCardsOtherQuestion() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let flags = ActionFlags(withdrawalReported: true, asksBesides: true)
        let key = try #require(try rig.detect([rig.detected(readiness: .needsYou, flags: flags)]).first)
        let confirmed = try await rig.source.confirmReportedWithdrawal(key)
        #expect(confirmed.state == .needsYou)
        #expect(try await rig.source.askReason(of: key) == nil)
        #expect(try await rig.card(key).state == .needsYou)
        // The user's own change of the card answers it, as for any card that asks.
        #expect(try await rig.source.edit(key, field: subject, value: .text("Offer")).state == .ready)
    }

    /// "Approve" is not an answer to the question: it starts nothing and clears nothing. The contract's own "I confirm
    /// the promise" does, and sends nothing either.
    @Test func approvingDoesNotConfirmAPromiseAndConfirmingDoesNotSend() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let key = try #require(try rig.detect([rig.detected(flags: Self.reported)]).first)
        let source: any ActionSource = rig.source
        let asked = try await rig.card(key)
        let before = try ActionsRig.dump(rig.store)
        #expect(try await source.approve(key, revision: asked.revision, shownAccountID: nil) == .needsYou)
        #expect(try ActionsRig.dump(rig.store) == before)
        #expect(try await source.confirmPromise(key).state == .ready)
        #expect(try rig.store.action(uuid: key.id)?.flags.withdrawalReported == false)
        #expect(rig.connectors.forbidden.get().isEmpty)
    }

    /// Without the app's fields the confirmation cannot make the card `ready`; the question is answered all the same.
    @Test func aConfirmationWithoutTheAppsFieldsKeepsTheCardAsking() async throws {
        let rig = try SourceRig()
        let key = try #require(try rig.detect([rig.detected(flags: Self.reported)]).first)
        let confirmed = try await rig.source.confirmReportedWithdrawal(key)
        #expect(confirmed.state == .needsYou)
        #expect(try await rig.source.askReason(of: key) == nil)
        #expect(try rig.store.action(uuid: key.id)?.flags.withdrawalReported == false)
    }

    /// Nothing to confirm on a card that does not ask, or that is past asking, and nothing is written.
    @Test func thereIsNothingToConfirmWithoutAReportedWithdrawal() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let keys = try rig.detect([rig.detected(), rig.detected(flags: Self.reported)])
        try rig.force(keys[1], "state = 'holding'")
        let before = try ActionsRig.dump(rig.store)
        await #expect(throws: MeetingActionSourceError.unavailable) {
            try await rig.source.confirmReportedWithdrawal(keys[0])
        }
        // What was approved stays as it is.
        await #expect(throws: MeetingActionSourceError.notEditable) {
            try await rig.source.confirmReportedWithdrawal(keys[1])
        }
        for key in keys { #expect(try await rig.source.askReason(of: key) == nil) }
        #expect(try ActionsRig.dump(rig.store) == before && rig.changes.get() == 0)
    }

    /// A change the card refuses leaves the question where it was.
    @Test func aRefusedChangeKeepsTheQuestion() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let key = try #require(try rig.detect([rig.detected(flags: Self.reported)]).first)
        let before = try ActionsRig.dump(rig.store)
        await #expect(throws: MeetingActionSourceError.invalidArgument) {
            try await rig.source.edit(key, field: subject, value: .text("A subject that is far too long"))
        }
        await #expect(throws: MeetingActionSourceError.invalidArgument) {
            try await rig.source.edit(key, field: body, value: .longText("Not editable"))
        }
        await #expect(throws: MeetingActionSourceError.invalidArgument) {
            try await rig.source.chooseOwner(key, String(rig.marek))
        }
        #expect(try ActionsRig.dump(rig.store) == before && rig.changes.get() == 0)
        #expect(try await rig.source.askReason(of: key) == .withdrawalReported)
    }

    /// What an older build stored has no such key, and what a newer one adds is ignored: only a plain yes asks.
    @Test(arguments: [
        (#"{}"#, false), (#"{"conditional":true}"#, false), (#"{"withdrawalReported":false}"#, false),
        (#"{"somethingNewer":{"a":[1]}}"#, false), (#"{"withdrawalReported":true}"#, true),
        (#"{"somethingNewer":"a","withdrawalReported":true}"#, true),
    ])
    func theReasonComesFromTheStoredFlagAlone(json: String, asks: Bool) async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let key = try #require(try rig.detect([rig.detected()]).first)
        try rig.force(key, "flags_json = '\(json)'")
        #expect(try await rig.source.askReason(of: key) == (asks ? .withdrawalReported : nil))
        #expect(try await rig.card(key).state == (asks ? .needsYou : .ready))
    }
}

// MARK: A file Lintel cannot add (`ActionFlags.needsFile`; assumption of 2026-12-23)

extension MeetingActionSourceTests {
    private static let needsFile = ActionFlags(needsFile: true, fileName: "cennik")

    @Test func aCardThatNeedsAFileAsksBeforeItCanBeApproved() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let key = try #require(try rig.detect([rig.detected(flags: Self.needsFile)]).first)
        let card = try await rig.card(key)
        #expect(card.state == .needsYou)
        #expect(try await rig.source.inbox(after: nil, limit: 10).map(\.state) == [.needsYou])
        #expect(try await rig.source.approve(key, revision: card.revision, shownAccountID: nil) == .needsYou)
        // Nothing of a card that asks goes to the mail app either.
        #expect(try await rig.source.openAsDraft(key, revision: card.revision, shownAccountID: nil) == .needsYou)
        // Another change does not answer it.
        #expect(try await rig.source.edit(key, field: subject, value: .text("New")).state == .needsYou)
        #expect(try await rig.source.askReason(of: key) == .fileNeeded)
        // The question is not written into the row, or its answer could not give the card back.
        #expect(try rig.store.action(uuid: key.id)?.state == .ready)
    }

    @Test func confirmingTheFileMakesACompleteCardReady() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let key = try #require(try rig.detect([rig.detected(flags: Self.needsFile)]).first)
        try await rig.source.edit(key, field: subject, value: .text("New"))
        let confirmed = try await rig.source.confirmNeededFile(key)
        #expect(confirmed.state == .ready)
        #expect(try await rig.source.askReason(of: key) == nil)
        #expect(try await rig.card(key).state == .ready)
        // The note about the file stays on the card.
        let flags = try #require(try rig.store.action(uuid: key.id)).flags
        #expect(flags == Self.byClaude(ActionFlags(needsFile: true, fileName: "cennik", fileConfirmed: true)))
        await #expect(throws: MeetingActionSourceError.unavailable) { try await rig.source.confirmNeededFile(key) }
    }

    @Test func aConfirmationOfTheFileLeavesWhatElseTheCardAsks() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let keys = try rig.detect([
            rig.detected(readiness: .needsYou, flags: Self.needsFile), rig.detected(flags: Self.needsFile),
        ])
        // What the detection could not read stays asked until the user changes the card.
        #expect(try await rig.source.confirmNeededFile(keys[0]).state == .needsYou)
        #expect(try await rig.source.edit(keys[0], field: subject, value: .text("New")).state == .ready)
        // A required field that is empty stays asked.
        try await rig.source.edit(keys[1], field: subject, value: .empty)
        #expect(try await rig.source.confirmNeededFile(keys[1]).state == .needsYou)
    }

    /// The card shows both questions with their buttons, so either may be pressed first; neither answers for the other.
    @Test(arguments: [true, false])
    func aReportedWithdrawalAndAFileAreAnsweredOneByOne(isFileFirst: Bool) async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let flags = ActionFlags(withdrawalReported: true, needsFile: true)
        let key = try #require(try rig.detect([rig.detected(flags: flags)]).first)
        #expect(try await rig.source.askReason(of: key) == .withdrawalReported)
        func answer(file: Bool) async throws -> ActionItem {
            file ? try await rig.source.confirmNeededFile(key) : try await rig.source.confirmReportedWithdrawal(key)
        }
        #expect(try await answer(file: isFileFirst).state == .needsYou)
        #expect(try await rig.source.askReason(of: key) == (isFileFirst ? .withdrawalReported : .fileNeeded))
        #expect(try await answer(file: !isFileFirst).state == .ready)
        #expect(try await rig.card(key).state == .ready)
    }

    /// What was approved stays as it is.
    @Test func aCardThatIsPastAskingTakesNoConfirmationOfAFile() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let key = try #require(try rig.detect([rig.detected(flags: Self.needsFile)]).first)
        try rig.force(key, "state = 'holding'")
        let before = try ActionsRig.dump(rig.store)
        await #expect(throws: MeetingActionSourceError.notEditable) { try await rig.source.confirmNeededFile(key) }
        #expect(try ActionsRig.dump(rig.store) == before && rig.changes.get() == 0)
    }
}

// MARK: A text that claims a file or a done action (`ActionTextClaim`; assumption of 2026-12-23)

extension MeetingActionSourceTests {
    private static let editable = [
        ActionFieldSpec(id: subject, label: .verbatim("Subject"), type: .text),
        ActionFieldSpec(id: body, label: .verbatim("Message"), type: .longText),
    ]

    private static func mail(_ text: String) -> [StoredActionField] {
        [
            StoredActionField(id: subject, type: .text, value: .text("Offer")),
            StoredActionField(id: body, type: .longText, value: .longText(text)),
        ]
    }

    @Test func aCardAsksAsLongAsItsTextClaimsSomething() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.editable))
        let claiming = rig.detected(readiness: .needsYou, fields: Self.mail("See the attachment."))
        let key = try #require(try rig.detect([claiming]).first)
        #expect(try await rig.card(key).state == .needsYou)
        // A change of another field does not take the claim out of the text.
        let renamed = try await rig.source.edit(key, field: subject, value: .text("New"))
        #expect(renamed.state == .needsYou)
        #expect(try await rig.source.askReason(of: key) == .textClaim)
        #expect(try await rig.source.approve(key, revision: renamed.revision, shownAccountID: nil) == .needsYou)
        let corrected = try await rig.source.edit(key, field: body, value: .longText("The list follows."))
        #expect(corrected.state == .ready)
        #expect(try await rig.source.askReason(of: key) == nil)
        #expect(try rig.store.action(uuid: key.id)?.state == .ready)
        // Also a claim the user types.
        let typed = try await rig.source.edit(key, field: body, value: .longText("I sent the invite."))
        #expect(typed.state == .needsYou)
    }

    /// Whatever the row says, and in every list.
    @Test func aStoredReadyCardWithAClaimAsks() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.editable))
        let key = try #require(try rig.detect([rig.detected(fields: Self.mail("Oferta jest już wysłana."))]).first)
        #expect(try await rig.card(key).state == .needsYou)
        #expect(try await rig.source.inbox(after: nil, limit: 10).map(\.state) == [.needsYou])
    }

    /// No app requires a subject or a text, and Lintel does for a detected mail: a change of the one does not answer
    /// for the other.
    @Test(arguments: [true, false])
    func aDetectedMailWithoutATextStaysAsking(knowsTheFields: Bool) async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: knowsTheFields ? Self.editable : []))
        let empty = rig.detected(readiness: .needsYou, fields: Self.mail(""))
        let key = try #require(try rig.detect([empty]).first)
        let card = try await rig.card(key)
        #expect(card.state == .needsYou)
        #expect(card.fields.filter(\.isRequired).map(\.id) == [subject, body])
        let renamed = try await rig.source.edit(key, field: subject, value: .text("New"))
        #expect(renamed.state == .needsYou)
        #expect(try await rig.source.approve(key, revision: renamed.revision, shownAccountID: nil) == .needsYou)
        guard knowsTheFields else { return }
        let written = try await rig.source.edit(key, field: body, value: .longText("The list follows."))
        #expect(written.state == .ready)
        let cleared = try await rig.source.edit(key, field: subject, value: .empty)
        #expect(cleared.state == .needsYou)
    }

    /// Also a row that says `ready`, stored before the rule.
    @Test func aStoredReadyMailWithoutATextAsks() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.editable))
        let key = try #require(try rig.detect([rig.detected(fields: Self.mail(""))]).first)
        #expect(try await rig.card(key).state == .needsYou)
    }

    @Test func aManualMailMayGoWithoutAText() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.editable))
        let uuid = try #require(
            try rig.store.insertManualAction(
                rig.meeting,
                content: NewActionContent(
                    kind: .mail, connector: ConnectorID(rawValue: "google"), title: "Offer", fields: Self.mail("")),
                at: .now))
        let card = try await rig.card(ActionKey(pluginID: "meetings", id: uuid))
        #expect(card.state == .ready && card.fields.allSatisfy { !$0.isRequired })
    }

    /// A manual card holds the user's own words ("sent the offer on Monday" in a record).
    @Test func aManualCardIsNotReadForClaims() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.editable))
        let uuid = try #require(
            try rig.store.insertManualAction(
                rig.meeting,
                content: NewActionContent(
                    kind: .record, connector: ConnectorID(rawValue: "hubspot"), title: "Save",
                    fields: Self.mail("I sent the offer.")),
                at: .now))
        #expect(try await rig.card(ActionKey(pluginID: "meetings", id: uuid)).state == .ready)
    }
}

extension ActionValue {
    fileprivate var isUnsupported: Bool {
        if case .unsupported = self { return true }
        return false
    }
}

// MARK: Why a card asks (`ActionItem.questions`; block 3)

private let assignee = ActionCardContent.assignee

extension MeetingActionSourceTests {
    private static let taskSpecs = [
        ActionFieldSpec(id: subject, label: .verbatim("Title"), type: .text, isRequired: true),
        ActionFieldSpec(id: assignee, label: .verbatim("Person"), type: .people),
    ]

    private func unownedTask(_ rig: SourceRig, flags: ActionFlags = ActionFlags(ownerUnknown: true)) throws
        -> ActionKey
    {
        let fields = [
            StoredActionField(id: subject, type: .text, value: .text("Offer")),
            StoredActionField(id: assignee, type: .people, value: .empty),
        ]
        let card = rig.detected(kind: .task, readiness: .needsYou, fields: fields, flags: flags)
        return try #require(try rig.detect([card]).first)
    }

    private func force(_ rig: SourceRig, _ state: String) throws {
        try rig.store.write { try $0.execute(sql: "UPDATE meeting_action SET state = ?", arguments: [state]) }
    }

    @Test(arguments: [
        (ActionFlags(withdrawalReported: true), [ActionQuestion(kind: .withdrawnPromise)]),
        (ActionFlags(needsFile: true, fileName: "cennik"), [ActionQuestion(kind: .missingFile, names: ["cennik"])]),
        (ActionFlags(needsFile: true), [ActionQuestion(kind: .missingFile)]),
        (ActionFlags(needsFile: true, fileConfirmed: true), []),
        (ActionFlags(), []),
    ])
    func eachFlagGivesItsQuestionOnEveryRead(_ flags: ActionFlags, _ questions: [ActionQuestion]) async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let key = try #require(try rig.detect([rig.detected(flags: flags)]).first)
        for _ in 0..<2 {
            #expect(try await rig.card(key).questions == questions)
            #expect(try await rig.source.inbox(after: nil, limit: 10).first?.questions == questions)
        }
    }

    @Test func aTextThatClaimsSomethingAndAnUnsureSpeakerAsk() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let claim = [StoredActionField(id: subject, type: .text, value: .text("W załączeniu oferta"))]
        let keys = try rig.detect([rig.detected(fields: claim), rig.detected(role: .unsure)])
        #expect(try await rig.card(keys[0]).questions == [ActionQuestion(kind: .textClaim)])
        let unsure = try await rig.card(keys[1])
        #expect(unsure.questions == [ActionQuestion(kind: .owner, candidates: unsure.speaker?.candidates ?? [])])
        #expect(unsure.questions.first?.candidates.isEmpty == false)
        let answered = try await rig.source.chooseOwner(keys[1], String(rig.marek))
        #expect(answered.questions.isEmpty && answered.state == .ready)
    }

    /// A suggested day is asked about until the user changes the day itself: another change does not take it for them,
    /// and taking the suggestion as it stands does.
    @Test func aSuggestedDayIsAskedUntilTheDayIsChanged() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let day = ActionValue.date(.day(year: 2026, month: 12, day: 14))
        let due = ActionCardContent.due
        let fields = [
            StoredActionField(id: subject, type: .text, value: .text("Offer")),
            StoredActionField(id: due, type: .date, value: day),
        ]
        let flags = ActionFlags(suggestedDate: true, unconfirmedDate: true)
        let card = rig.detected(kind: .task, readiness: .needsYou, fields: fields, flags: flags)
        let key = try #require(try rig.detect([card]).first)
        let asked = try await rig.card(key)
        #expect(asked.state == .needsYou && asked.fields.first { $0.id == due }?.isSuggested == true)
        let renamed = try await rig.source.edit(key, field: subject, value: .text("Oferta"))
        #expect(renamed.state == .needsYou)
        // A card that asks is neither run nor opened as a draft.
        #expect(try await rig.source.approve(key, revision: renamed.revision, shownAccountID: nil) == .needsYou)
        _ = try? await rig.source.openAsDraft(key, revision: renamed.revision, shownAccountID: nil)
        #expect(try await rig.card(key).state == .needsYou)
        #expect(!rig.connectors.forbidden.get().contains { ["hold", "execute", "openDraft"].contains($0) })
        let taken = try await rig.source.edit(key, field: due, value: day)
        #expect(taken.state == .ready && taken.fields.first { $0.id == due }?.isSuggested == false)
    }

    @Test func anAnsweredQuestionGoesAndTheOthersStay() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let flags = ActionFlags(withdrawalReported: true, needsFile: true, fileName: "cennik")
        let key = try #require(try rig.detect([rig.detected(flags: flags)]).first)
        let asked = try await rig.card(key)
        #expect(asked.questions.map(\.kind) == [.withdrawnPromise, .missingFile])
        let confirmed = try await rig.source.confirmPromise(key)
        #expect(confirmed.questions.map(\.kind) == [.missingFile] && confirmed.state == .needsYou)
        // Another question, another card.
        #expect(confirmed.revision != asked.revision)
        let filed = try await rig.source.confirmNeededFile(key)
        #expect(filed.questions.isEmpty && filed.state == .ready && filed.revision != confirmed.revision)
    }

    @Test(arguments: ["done", "dismissed", "holding", "running"])
    func aCardPastAskingAsksNothing(_ state: String) async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let flags = ActionFlags(withdrawalReported: true, needsFile: true, ownerUnknown: true)
        let key = try #require(try rig.detect([rig.detected(flags: flags)]).first)
        try force(rig, state)
        #expect(try await rig.card(key).questions == [])
    }

    /// The card shows how its last try ended and can ask all the same.
    @Test func aFailedCardThatAsksSaysWhy() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let key = try #require(try rig.detect([rig.detected(flags: ActionFlags(needsFile: true))]).first)
        // Failed with no failure this build can read: the mail may be out, so the card asks about that too.
        try force(rig, "failed")
        #expect(try await rig.card(key).questions.map(\.kind) == [.missingFile, .unconfirmedSend])
    }

    /// A change of another field must not turn a card with nobody on it into a ready one.
    @Test func whoseTaskItIsStaysAskedUntilThePersonIsChanged() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.taskSpecs))
        let key = try unownedTask(rig)
        let asked = try await rig.card(key).questions
        #expect(asked.map(\.kind) == [.owner] && asked.first?.field == assignee)
        let retitled = try await rig.source.edit(key, field: subject, value: .text("New"))
        #expect(retitled.state == .needsYou && retitled.questions == asked)
        #expect(try await rig.source.approve(key, revision: retitled.revision, shownAccountID: nil) == .needsYou)
        let given = try await rig.source.edit(key, field: assignee, value: .people([ActionPerson(name: "Marek")]))
        #expect(given.state == .ready && given.questions.isEmpty)
    }

    /// The card that asks whose task it is offers the meeting's people: who said it, then whom the quote names, then
    /// the rest. Nobody from outside the meeting, and no voice without a name.
    @Test func whoseTaskItIsOffersThePeopleOfTheMeeting() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.taskSpecs))
        func speaker(_ label: String, isSelf: Bool = false) throws -> String {
            let channel: AudioChannel = isSelf ? .mic : .system
            return String(
                try rig.store.insertSpeaker(meetingID: rig.meeting, label: label, isSelf: isSelf, channel: channel))
        }
        let me = try speaker("Jan Testowy", isSelf: true)
        _ = try speaker("Speaker 3")
        let ola = try speaker("Ola Testowa")
        let fields = [
            StoredActionField(id: subject, type: .text, value: .text("Offer")),
            StoredActionField(id: assignee, type: .people, value: .empty),
        ]
        let card = rig.detected(
            kind: .task, readiness: .needsYou, fields: fields, flags: ActionFlags(ownerUnknown: true),
            quote: "Trzeba to wysłać Oli i Zenonowi")
        let key = try #require(try rig.detect([card]).first)
        let asked = try await rig.card(key)
        let question = try #require(asked.questions.first)
        #expect(question.kind == .owner && question.field == assignee)
        #expect(question.candidates.map(\.name) == ["Anna Testowa", "Ola Testowa", "Marek Testowy", "Jan Testowy"])
        #expect(question.candidates.map(\.id) == [String(rig.anna), ola, String(rig.marek), me])
        #expect(question.candidates.map(\.isSelf) == [false, false, false, true])
        // Picked like any change of the field; the card then follows the speaker's name.
        let picked = question.candidates[1]
        let given = try await rig.source.edit(
            key, field: assignee, value: .people([ActionPerson(name: picked.name, speakerID: picked.id)]))
        #expect(given.state == .ready && given.questions.isEmpty && given.isEdited)
        try rig.store.write {
            try $0.execute(sql: "UPDATE meeting_speaker SET label = 'Ola Nowa' WHERE id = ?", arguments: [picked.id])
        }
        #expect(
            try await rig.card(key).fields.last?.value
                == .people([ActionPerson(name: "Ola Nowa", speakerID: picked.id)]))
    }

    /// Whom the writer named for a task left open is offered first, so under the digit 1 (LIN-54).
    @Test func theSuggestedPersonIsTheFirstToPick() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.taskSpecs))
        let flags = ActionFlags(ownerUnknown: true, suggestedOwnerID: String(rig.marek))
        let key = try unownedTask(rig, flags: flags)
        let question = try #require(try await rig.card(key).questions.first)
        #expect(question.kind == .owner && question.candidates.first?.id == String(rig.marek))
    }

    /// A tracker ticket needs no person (`assignee` is not required there), so only the question keeps the card from
    /// being sent to nobody: through a change of another field, an approval and the next start.
    @Test func aTicketWithNobodyStaysAskedUntilThePersonIsAnswered() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.taskSpecs))
        let fields = [
            StoredActionField(id: subject, type: .text, value: .text("Offer")),
            StoredActionField(id: assignee, type: .people, value: .empty),
        ]
        let card = rig.detected(
            kind: .task, readiness: .needsYou, fields: fields, flags: ActionFlags(ownerUnknown: true),
            connector: "linear")
        let key = try #require(try rig.detect([card]).first)
        let retitled = try await rig.source.edit(key, field: subject, value: .text("New"))
        #expect(retitled.state == .needsYou && retitled.questions.map(\.kind) == [.owner])
        rig.rig.library.close()
        rig.rig.library.open()
        let reopened = try await rig.card(key)
        #expect(reopened.state == .needsYou && reopened.questions.map(\.field) == [assignee])
        #expect(try await rig.source.approve(key, revision: reopened.revision, shownAccountID: nil) == .needsYou)
        let nobody = try await rig.source.edit(key, field: assignee, value: .empty)
        #expect(nobody.state == .ready && nobody.questions.isEmpty)
        rig.rig.library.close()
        rig.rig.library.open()
        let answered = try await rig.card(key)
        #expect(answered.state == .ready && answered.questions.isEmpty)
    }

    /// Of two people with one name neither is meant by it, also when one of them is the user: the pick stays the name,
    /// whoever is renamed later.
    @Test(arguments: [false, true])
    func aNameTwoPeopleHaveIsPickedAsAName(_ isOneTheUser: Bool) async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.taskSpecs))
        let channel: AudioChannel = isOneTheUser ? .mic : .system
        let first = try rig.store.insertSpeaker(
            meetingID: rig.meeting, label: "Ola", isSelf: isOneTheUser, channel: channel)
        _ = try rig.store.insertSpeaker(meetingID: rig.meeting, label: "Ola", isSelf: false, channel: .system)
        let fields = [
            StoredActionField(id: subject, type: .text, value: .text("Offer")),
            StoredActionField(id: assignee, type: .people, value: .empty),
        ]
        let card = rig.detected(
            kind: .task, readiness: .needsYou, fields: fields, flags: ActionFlags(ownerUnknown: true))
        let key = try #require(try rig.detect([card]).first)
        let offered = try #require(try await rig.card(key).questions.first?.candidates)
        let ola = try #require(offered.first { $0.name == "Ola" })
        #expect(offered.filter { $0.name == "Ola" }.count == 1 && ola.id == "name:Ola" && !ola.isSelf)
        let person = ActionPerson(name: ola.name, speakerID: ola.id)
        _ = try await rig.source.edit(key, field: assignee, value: .people([person]))
        try rig.store.write {
            try $0.execute(sql: "UPDATE meeting_speaker SET label = 'Ola Kowalska' WHERE id = ?", arguments: [first])
        }
        let picked = try await rig.card(key)
        #expect(picked.state == .ready)
        guard case .people(let people) = picked.fields.last?.value else {
            Issue.record("the person field holds people")
            return
        }
        #expect(people.map(\.name) == ["Ola"])
    }

    /// A ticket that asks whose it is does not also ask who said the words: the one answer makes it ready, and it
    /// stays so after the next start. A task of another app asks both, as before.
    @Test(arguments: ["linear", "jira", "hubspot"])
    func aTicketAsksWhoseItIsAndNotWhoSaidIt(_ connector: String) async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.taskSpecs))
        let fields = [
            StoredActionField(id: subject, type: .text, value: .text("Offer")),
            StoredActionField(id: assignee, type: .people, value: .empty),
        ]
        let card = rig.detected(
            role: .unsure, kind: .task, readiness: .needsYou, fields: fields,
            flags: ActionFlags(ownerUnknown: true), connector: connector)
        let key = try #require(try rig.detect([card]).first)
        let asked = try await rig.card(key)
        let isTicket = connector != "hubspot"
        #expect(asked.speaker?.role == .unsure && asked.speaker?.awaitsChoice == !isTicket)
        #expect(asked.questions.map(\.field) == (isTicket ? [assignee] : [nil, assignee]))
        #expect(asked.questions.map(\.mayBeNobody) == (isTicket ? [true] : [false, false]))
        let answered = try await rig.source.edit(key, field: assignee, value: .empty)
        #expect(answered.state == (isTicket ? .ready : .needsYou))
        #expect(answered.questions.map(\.field) == (isTicket ? [] : [nil]))
        rig.rig.library.close()
        rig.rig.library.open()
        let reopened = try await rig.card(key)
        #expect(reopened.state == answered.state && reopened.questions == answered.questions)
    }

    /// "Nobody" is an answer too, when the user gives it.
    @Test func nobodyIsAnAnswerToWhoseTaskItIs() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.taskSpecs))
        let key = try unownedTask(rig)
        let answered = try await rig.source.edit(key, field: assignee, value: .empty)
        #expect(answered.state == .ready && answered.questions.isEmpty)
    }

    /// What an earlier build stored has no such key and reads as it did.
    @Test func aCardStoredWithoutTheNewFlagAsksNothingNew() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let key = try #require(try rig.detect([rig.detected()]).first)
        try rig.store.write { try $0.execute(sql: "UPDATE meeting_action SET flags_json = '{}'") }
        let card = try await rig.card(key)
        #expect(card.questions.isEmpty && card.state == .ready)
    }

    @Test func theSuggestedLengthIsMarkedUntilTheTimeIsChanged() async throws {
        let when = ActionCardContent.when
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let specs = [
            ActionFieldSpec(id: subject, label: .verbatim("Title"), type: .text, isRequired: true),
            ActionFieldSpec(id: when, label: .verbatim("When"), type: .timeRange, isRequired: true),
        ]
        let rig = try SourceRig(DrawOnlyConnectors(specs: specs))
        let range = ActionValue.timeRange(ActionTimeRange(start: start, end: start + 1_800))
        let fields = [
            StoredActionField(id: subject, type: .text, value: .text("Offer")),
            StoredActionField(id: when, type: .timeRange, value: range),
        ]
        let flags = ActionFlags(suggestedLength: true)
        let detected = rig.detected(kind: .event, fields: fields, flags: flags)
        let key = try #require(try rig.detect([detected]).first)
        func marked(_ card: ActionItem) -> [ActionFieldID] { card.fields.filter(\.isSuggested).map(\.id) }
        let card = try await rig.card(key)
        #expect(marked(card) == [when] && card.state == .ready && card.questions.isEmpty)
        #expect(marked(try await rig.source.edit(key, field: subject, value: .text("New"))) == [when])
        #expect(marked(try await rig.source.edit(key, field: when, value: range)) == [])
    }

    @Test func aGuestLeftOutStaysAskedUntilTheGuestsAreChanged() async throws {
        let guests = ActionCardContent.guests
        let specs = [
            ActionFieldSpec(id: subject, label: .verbatim("Title"), type: .text, isRequired: true),
            ActionFieldSpec(id: guests, label: .verbatim("Guests"), type: .people),
        ]
        let rig = try SourceRig(DrawOnlyConnectors(specs: specs))
        let fields = [
            StoredActionField(id: subject, type: .text, value: .text("Offer")),
            StoredActionField(id: guests, type: .people, value: .empty),
        ]
        let flags = ActionFlags(personUnconfirmed: true)
        let detected = rig.detected(kind: .event, readiness: .needsYou, fields: fields, flags: flags)
        let key = try #require(try rig.detect([detected]).first)
        let asked = [ActionQuestion(kind: .unconfirmedPerson, field: guests)]
        #expect(try await rig.card(key).questions == asked)
        let retitled = try await rig.source.edit(key, field: subject, value: .text("New"))
        #expect(retitled.state == .needsYou && retitled.questions == asked)
        let answered = try await rig.source.edit(key, field: guests, value: .empty)
        #expect(answered.state == .ready && answered.questions.isEmpty)
    }

    @Test func aRecipientLeftOutStaysAskedUntilTheRecipientsAreChanged() async throws {
        let to = ActionCardContent.to
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let marek = ActionPerson(name: "Marek", address: "marek@example.com")
        let fields = [
            StoredActionField(id: subject, type: .text, value: .text("Offer")),
            StoredActionField(id: to, type: .people, value: .people([marek])),
        ]
        let flags = ActionFlags(personUnconfirmed: true)
        let detected = rig.detected(readiness: .needsYou, fields: fields, flags: flags)
        let key = try #require(try rig.detect([detected]).first)
        let asked = [ActionQuestion(kind: .unconfirmedPerson, field: to)]
        #expect(try await rig.card(key).questions == asked)
        let retitled = try await rig.source.edit(key, field: subject, value: .text("New"))
        #expect(retitled.state == .needsYou && retitled.questions == asked)
        let answered = try await rig.source.edit(key, field: to, value: .people([marek]))
        #expect(answered.state == .ready && answered.questions.isEmpty)
    }

    /// The card says it asks about the day, and the suggested one is taken by the same value (LIN-54).
    @Test(arguments: [(ActionKind.task, "due"), (.event, "when")])
    func aDayNobodyBoreOutIsAskedAboutUntilItIsTakenOrChanged(_ kind: ActionKind, _ id: String) async throws {
        let field = ActionFieldID(rawValue: id)
        let type: ActionFieldType = kind == .task ? .date : .timeRange
        let start = Date(timeIntervalSince1970: 1_826_000_000)
        let value: ActionValue =
            kind == .task
            ? .date(.day(year: 2027, month: 11, day: 19))
            : .timeRange(ActionTimeRange(start: start, end: start.addingTimeInterval(1800)))
        let rig = try SourceRig(
            DrawOnlyConnectors(specs: [ActionFieldSpec(id: field, label: .verbatim(id), type: type)]))
        let fields = [StoredActionField(id: field, type: type, value: value)]
        let flags = ActionFlags(suggestedDate: true, unconfirmedDate: true)
        let detected = rig.detected(kind: kind, readiness: .needsYou, fields: fields, flags: flags)
        let key = try #require(try rig.detect([detected]).first)
        let card = try await rig.card(key)
        #expect(card.state == .needsYou)
        #expect(card.questions == [ActionQuestion(kind: .unconfirmedDate, field: field)])
        #expect(try await rig.source.approve(key, revision: card.revision, shownAccountID: nil) == .needsYou)
        let taken = try await rig.source.edit(key, field: field, value: value)
        #expect(taken.state == .ready && taken.questions.isEmpty)
        #expect(taken.fields.first?.value == value && taken.fields.first?.isSuggested == false)
        let again = try await rig.card(key)
        #expect(again.state == .ready && again.questions.isEmpty)
    }

    /// A task may have no day: saying so answers the question, also on a field that was empty, and it stays so.
    @Test func aTaskWithNoDayToSuggestTakesNone() async throws {
        let field = ActionCardContent.due
        let rig = try SourceRig(
            DrawOnlyConnectors(specs: [ActionFieldSpec(id: field, label: .verbatim("Due"), type: .date)]))
        let fields = [StoredActionField(id: field, type: .date, value: .empty)]
        let detected = rig.detected(
            kind: .task, readiness: .needsYou, fields: fields, flags: ActionFlags(unconfirmedDate: true))
        let key = try #require(try rig.detect([detected]).first)
        #expect(try await rig.card(key).questions == [ActionQuestion(kind: .unconfirmedDate, field: field)])
        let none = try await rig.source.edit(key, field: field, value: .empty)
        #expect(none.state == .ready && none.questions.isEmpty && none.fields.first?.value == .empty)
        let again = try await rig.card(key)
        #expect(again.state == .ready && again.questions.isEmpty)
    }

    /// A mail and an invitation are sent to addresses: a person without one would drop out without a word.
    @Test(arguments: [(ActionKind.mail, "to"), (.mail, "cc"), (.event, "guests")])
    func aPersonWithoutAnAddressIsAskedAbout(_ kind: ActionKind, _ id: String) async throws {
        let field = ActionFieldID(rawValue: id)
        let rig = try SourceRig(
            DrawOnlyConnectors(specs: [ActionFieldSpec(id: field, label: .verbatim(id), type: .people)]))
        let ola = ActionPerson(name: "Ola", address: "ola@example.com")
        let fields = [
            StoredActionField(
                id: field, type: .people,
                value: .people([ola, ActionPerson(name: "Marek"), ActionPerson(name: "Jan", address: " ")]))
        ]
        let key = try #require(try rig.detect([rig.detected(kind: kind, fields: fields)]).first)
        let card = try await rig.card(key)
        #expect(card.state == .needsYou)
        #expect(card.questions == [ActionQuestion(kind: .missingAddress, field: field, names: ["Marek", "Jan"])])
        #expect(try await rig.source.approve(key, revision: card.revision, shownAccountID: nil) == .needsYou)
        #expect(try await rig.source.openAsDraft(key, revision: card.revision, shownAccountID: nil) == .needsYou)
        let filled = try await rig.source.edit(key, field: field, value: .people([ola]))
        #expect(filled.state == .ready && filled.questions.isEmpty && filled.revision != card.revision)
    }

    /// Nothing is sent to an address for a task or a chat message.
    @Test(arguments: [(ActionKind.task, "assignee"), (.message, "to")])
    func aPersonNobodyWritesToNeedsNoAddress(_ kind: ActionKind, _ id: String) async throws {
        let field = ActionFieldID(rawValue: id)
        let rig = try SourceRig(
            DrawOnlyConnectors(specs: [ActionFieldSpec(id: field, label: .verbatim(id), type: .people)]))
        let fields = [StoredActionField(id: field, type: .people, value: .people([ActionPerson(name: "Marek")]))]
        let key = try #require(try rig.detect([rig.detected(kind: kind, fields: fields)]).first)
        let card = try await rig.card(key)
        #expect(card.state == .ready && card.questions.isEmpty)
    }

    /// A draft in the mail app of this Mac sends nothing: the user picks the address there, so it is no question. A
    /// person the card could not take is asked about all the same.
    @Test(arguments: [false, true])
    func aMailDraftOfThisMacNeedsNoAddress(_ isSomebodyMissing: Bool) async throws {
        let to = ActionCardContent.to
        let rig = try SourceRig(
            DrawOnlyConnectors(specs: [ActionFieldSpec(id: to, label: .verbatim("To"), type: .people)]))
        let people = [ActionPerson(name: "Ola", address: "ola@example.com"), ActionPerson(name: "Marek")]
        let fields = [StoredActionField(id: to, type: .people, value: .people(people))]
        let detected = rig.detected(
            readiness: isSomebodyMissing ? .needsYou : .ready, fields: fields,
            flags: ActionFlags(personUnconfirmed: isSomebodyMissing), connector: "mail.draft")
        let key = try #require(try rig.detect([detected]).first)
        let card = try await rig.card(key)
        #expect(card.state == (isSomebodyMissing ? .needsYou : .ready))
        #expect(card.questions.map(\.kind) == (isSomebodyMissing ? [.unconfirmedPerson] : []))
        // The card can still say who has none: the field has its people as they are.
        #expect(card.fields.first?.value == .people(people))
    }

    /// An address of somebody else stands beside the person and answers nothing for them (LIN-59): an account goes on
    /// asking, and a draft of this Mac has the one address there is.
    @Test(arguments: ["google", "mail.draft"])
    func anAddressBesideAPersonDoesNotAnswerForThem(_ connector: String) async throws {
        let to = ActionCardContent.to
        let rig = try SourceRig(
            DrawOnlyConnectors(specs: [ActionFieldSpec(id: to, label: .verbatim("To"), type: .people)]))
        let anna = ActionPerson(name: "Anna Testowa", speakerID: String(rig.anna))
        let jan = ActionPerson(name: "jan.nowak@example.com", address: "jan.nowak@example.com")
        let fields = [StoredActionField(id: to, type: .people, value: .people([anna]))]
        let key = try #require(try rig.detect([rig.detected(fields: fields, connector: connector)]).first)
        let card = try await rig.source.edit(key, field: to, value: .people([anna, jan]))
        #expect(card.fields.first?.value == .people([anna, jan]))
        if connector == "google" {
            #expect(card.state == .needsYou)
            #expect(card.questions == [ActionQuestion(kind: .missingAddress, field: to, names: ["Anna Testowa"])])
            #expect(try await rig.source.approve(key, revision: card.revision, shownAccountID: nil) == .needsYou)
            #expect(sends(rig).isEmpty)
        } else {
            #expect(card.state == .ready && card.questions.isEmpty)
            _ = try await rig.source.openAsDraft(key, revision: card.revision, shownAccountID: nil)
            let draft = try #require(rig.connectors.drafts.get().first)
            // Both are on the card that goes to the mail app, and only one of them has an address to be written in.
            guard case .people(let sent)? = draft.values.first(where: { $0.id == to })?.value else {
                Issue.record("The draft has no recipients")
                return
            }
            #expect(sent.map(\.name) == [anna.name, jan.name])
            #expect(sent.compactMap(\.address) == ["jan.nowak@example.com"])
        }
    }
}

/// Naming a speaker or "This is me" in Notes changes nothing of a card that was approved (LIN-144): one counting
/// down, one under way and one done keep their rows byte for byte.
@MainActor
@Suite struct ApprovedCardsSurviveNamingTests {
    @Test func theRowsOfApprovedCardsDoNotChange() async throws {
        let rig = try SourceRig()
        let notes = MeetingNoteSource(
            library: rig.rig.library, board: NotesBoard(), hub: rig.hub, regenerate: { _ in }, openNotesModel: {},
            changed: {})
        let people = StoredActionField(
            id: to, type: .people,
            value: .people([ActionPerson(name: "Marek Testowy", speakerID: String(rig.marek))]))
        let keys = try rig.detect([rig.detected(), rig.detected(fields: [people]), rig.detected(fields: [people])])
        try #require(keys.count == 3)
        let now = Date(timeIntervalSince1970: 3000)
        _ = try #require(try rig.store.holdAction(keys[0].id, until: now.addingTimeInterval(10), at: now))
        #expect(try rig.store.startAction(keys[1].id, at: now))
        #expect(try rig.store.startAction(keys[2].id, at: now))
        #expect(try rig.store.completeAction(keys[2].id, receipt: ActionReceipt(remoteID: "r-1", completedAt: now)))
        func rows() throws -> [String] {
            try rig.store.read { db in
                try Row.fetchAll(db, sql: "SELECT * FROM meeting_action ORDER BY id").map(\.description)
            }
        }
        let before = try rows()
        try await notes.renameSpeaker(rig.note, speakerID: String(rig.marek), to: "Tomek")
        #expect(try rows() == before)
        let mark = try #require(try await notes.markSelfUndoably(rig.note, speakerID: String(rig.marek)))
        #expect(try rows() == before)
        try await notes.undoMarkSelf(rig.note, mark)
        #expect(try rows() == before)
        try await notes.markSelf(rig.note, speakerID: String(rig.anna))
        #expect(try rows() == before)
    }
}

/// What a card says after a speaker is named or marked as the user in Notes (LIN-144). The naming is in Notes; the
/// cards are changed separately, so a red test here is a finding about the cards, not a failure of the naming.
@MainActor
@Suite struct ActionCardsAfterNamingTests {
    private func notes(_ rig: SourceRig) -> MeetingNoteSource {
        MeetingNoteSource(
            library: rig.rig.library, board: NotesBoard(), hub: rig.hub, regenerate: { _ in }, openNotesModel: {},
            changed: {})
    }

    private func recipient(_ rig: SourceRig) -> StoredActionField {
        StoredActionField(
            id: to, type: .people,
            value: .people([
                ActionPerson(name: "Anna Testowa", address: "anna@example.com", speakerID: String(rig.anna))
            ]))
    }

    private func recipients(_ card: ActionItem) -> [String] {
        card.fields.flatMap { field -> [String] in
            if case .people(let people) = field.value { people.map(\.name) } else { [] }
        }
    }

    /// A card that still asks takes the new name, in its question and in its field.
    @Test func anOpenCardTakesTheNewName() async throws {
        let rig = try SourceRig()
        let card = rig.detected(role: .unsure, readiness: .needsYou, fields: [recipient(rig)])
        let key = try #require(try rig.detect([card]).first)
        let before = try await rig.card(key).speaker?.candidates.map(\.name) ?? []
        #expect(before.contains("Anna Testowa"))
        try await notes(rig).renameSpeaker(rig.note, speakerID: String(rig.anna), to: "Tomek")
        let after = try await rig.card(key)
        let names = after.speaker?.candidates.map(\.name) ?? []
        #expect(names.contains("Tomek") && !names.contains("Anna Testowa"))
        #expect(recipients(after) == ["Tomek"])
    }

    /// A finished card says whom it went to; a later name does not change that.
    @Test func aFinishedCardKeepsTheNameItWasSentWith() async throws {
        let rig = try SourceRig()
        let key = try #require(try rig.detect([rig.detected(fields: [recipient(rig)])]).first)
        let now = Date(timeIntervalSince1970: 3000)
        #expect(try rig.store.startAction(key.id, at: now))
        #expect(try rig.store.completeAction(key.id, receipt: ActionReceipt(remoteID: "r-1", completedAt: now)))
        try await notes(rig).renameSpeaker(rig.note, speakerID: String(rig.anna), to: "Tomek")
        #expect(recipients(try await rig.card(key)) == ["Anna Testowa"])
    }

    /// The role was stored when the card was found: the one who said it is now the user, and the card still asks.
    @Test func thisIsMeAnswersWhoseTaskItIs() async throws {
        let rig = try SourceRig()
        var flags = ActionFlags()
        flags.askedOnlyWho = true
        let card = rig.detected(role: .unsure, readiness: .needsYou, flags: flags)
        let key = try #require(try rig.detect([card]).first)
        try await notes(rig).markSelf(rig.note, speakerID: String(rig.anna))
        let after = try await rig.card(key)
        #expect(after.speaker?.role == .`self` || after.speaker?.chosenCandidateID != nil)
    }

    /// Found as somebody else's, then that somebody turns out to be the user.
    @Test func thisIsMeMakesTheirCardMine() async throws {
        let rig = try SourceRig()
        let key = try #require(try rig.detect([rig.detected(role: .other)]).first)
        try await notes(rig).markSelf(rig.note, speakerID: String(rig.anna))
        #expect(try await rig.card(key).speaker?.role == .`self`)
    }
}

/// An address was taken for a name. When the speaker is called something else, an open card does not keep that address
/// beside the new name: it asks whom it is for (LIN-144, LIN-54).
@MainActor
@Suite struct ActionCardsRenamedAddressTests {
    struct Case: Sendable, CustomTestStringConvertible {
        var kind: ActionKind
        var field: String
        var testDescription: String { "\(kind) \(field)" }
    }

    nonisolated static let cases = [
        Case(kind: .mail, field: "to"), Case(kind: .mail, field: "cc"), Case(kind: .event, field: "guests"),
        Case(kind: .message, field: "to"), Case(kind: .task, field: "assignee"),
    ]

    private func notes(_ rig: SourceRig) -> MeetingNoteSource {
        MeetingNoteSource(
            library: rig.rig.library, board: NotesBoard(), hub: rig.hub, regenerate: { _ in }, openNotesModel: {},
            changed: {})
    }

    private func rig(_ field: ActionFieldID) throws -> SourceRig {
        try SourceRig(DrawOnlyConnectors(specs: [ActionFieldSpec(id: field, label: .verbatim("Who"), type: .people)]))
    }

    private func detect(
        _ rig: SourceRig, _ kind: ActionKind, _ field: ActionFieldID, _ people: [ActionPerson]
    ) throws -> ActionKey {
        let fields = [StoredActionField(id: field, type: .people, value: .people(people))]
        return try #require(try rig.detect([rig.detected(kind: kind, fields: fields)]).first)
    }

    private func anna(_ rig: SourceRig) -> ActionPerson {
        ActionPerson(name: "Anna Testowa", address: "anna@example.com", speakerID: String(rig.anna))
    }

    private func people(_ card: ActionItem) -> [ActionPerson] {
        card.fields.flatMap { field -> [ActionPerson] in
            if case .people(let people) = field.value { people } else { [] }
        }
    }

    private func rename(_ rig: SourceRig, to name: String) async throws {
        try await notes(rig).renameSpeaker(rig.note, speakerID: String(rig.anna), to: name)
    }

    @Test(arguments: cases) func anOpenCardAsksInsteadOfKeepingTheAddress(_ item: Case) async throws {
        let field = ActionFieldID(rawValue: item.field)
        let rig = try rig(field)
        let key = try detect(rig, item.kind, field, [anna(rig)])
        let before = try await rig.card(key)
        #expect(before.state == .ready)
        try await rename(rig, to: "Tomek")
        let after = try await rig.card(key)
        #expect(people(after).map(\.name) == ["Tomek"])
        #expect(people(after).map(\.address) == [nil])
        #expect(after.state == .needsYou)
        #expect(after.questions == [ActionQuestion(kind: .missingAddress, field: field, names: ["Tomek"])])
        // Neither the card as it was read before nor as it is now sends anything.
        for revision in [before.revision, after.revision] {
            _ = try await rig.source.approve(key, revision: revision, shownAccountID: nil)
            #expect(try rig.store.action(uuid: key.id)?.state == .ready)
        }
        // The question is on no row: the old name brings the address and the ready card back.
        try await rename(rig, to: "Anna Testowa")
        let back = try await rig.card(key)
        #expect(back.state == .ready && people(back).map(\.address) == ["anna@example.com"])
    }

    /// The same words in another case or order are the same name.
    @Test(arguments: ["anna testowa", "Testowa Anna"]) func theSameNameKeepsTheAddress(_ name: String) async throws {
        let field = ActionCardContent.to
        let rig = try rig(field)
        let key = try detect(rig, .mail, field, [anna(rig)])
        try await rename(rig, to: name)
        let card = try await rig.card(key)
        #expect(card.state == .ready && card.questions.isEmpty)
        #expect(people(card).map(\.address) == ["anna@example.com"])
    }

    /// Only the renamed speaker's person: an address typed for nobody of the meeting stays.
    @Test func anybodyElsesAddressStays() async throws {
        let field = ActionCardContent.to
        let rig = try rig(field)
        let typed = ActionPerson(name: "ola@example.com", address: "ola@example.com")
        let key = try detect(rig, .mail, field, [anna(rig), typed])
        try await rename(rig, to: "Tomek")
        let card = try await rig.card(key)
        #expect(people(card).map(\.address) == [nil, "ola@example.com"])
        #expect(card.questions == [ActionQuestion(kind: .missingAddress, field: field, names: ["Tomek"])])
    }

    /// The user's answer is for the name as it is now; another rename asks again.
    @Test func anAddressGivenForTheNewNameStaysUntilTheNextRename() async throws {
        let field = ActionCardContent.to
        let rig = try rig(field)
        let key = try detect(rig, .mail, field, [anna(rig)])
        try await rename(rig, to: "Tomek")
        let tomek = ActionPerson(name: "Tomek", address: "tomek@example.com", speakerID: String(rig.anna))
        let answered = try await rig.source.edit(key, field: field, value: .people([tomek]))
        #expect(answered.state == .ready && answered.questions.isEmpty)
        try await rename(rig, to: "Ola")
        let again = try await rig.card(key)
        #expect(again.state == .needsYou && people(again).map(\.address) == [nil])
    }

    /// A card past asking keeps what went with it.
    @Test func aFinishedCardKeepsItsAddress() async throws {
        let field = ActionCardContent.to
        let rig = try rig(field)
        let key = try detect(rig, .mail, field, [anna(rig)])
        let now = Date(timeIntervalSince1970: 3000)
        #expect(try rig.store.startAction(key.id, at: now))
        #expect(try rig.store.completeAction(key.id, receipt: ActionReceipt(remoteID: "r-1", completedAt: now)))
        try await rename(rig, to: "Tomek")
        #expect(people(try await rig.card(key)).map(\.address) == ["anna@example.com"])
    }
}

/// A card's text still has the name its speaker no longer has: it asks, and the user corrects the text or says it is
/// right (LIN-144, LIN-54).
@MainActor
@Suite struct ActionCardsOldNameInTextTests {
    nonisolated static let vocatives = [
        "Anna Anno", "Kasia Kasiu", "Ania Aniu", "Ola Olu", "Zosia Zosiu", "Marta Marto", "Marek Marku",
        "Tomek Tomku", "Wojtek Wojtku", "Paweł Pawle", "Michał Michale", "Jan Janie", "Adam Adamie", "Jakub Jakubie",
        "Krzysztof Krzysztofie", "Piotr Piotrze", "Łukasz Łukaszu", "Grzegorz Grzegorzu", "Andrzej Andrzeju",
        "Anna Annie", "Anna Anny", "Marta Marcie", "Marek Markowi",
    ]

    /// Frequent Polish names, each with the forms it is called by and spoken to.
    nonisolated static let declined = [
        "Robert Robercie Robertowi", "Dawid Dawidzie Dawidowi", "Konrad Konradzie Konradowi",
        "Albert Albercie Albertowi", "Hubert Hubercie", "Norbert Norbercie", "Ryszard Ryszardzie Ryszardowi",
        "Edward Edwardzie", "Witold Witoldzie", "Zygmunt Zygmuncie", "Piotr Piotrze Piotrowi",
        "Krzysztof Krzysztofie Krzysztofowi", "Andrzej Andrzeju Andrzejowi", "Tomasz Tomaszu Tomaszowi",
        "Paweł Pawle Pawłowi", "Michał Michale Michałowi", "Marcin Marcinie Marcinowi", "Jakub Jakubie",
        "Adam Adamie Adamowi", "Łukasz Łukaszu", "Mateusz Mateuszu", "Wojciech Wojciechu", "Maciej Macieju",
        "Grzegorz Grzegorzu", "Rafał Rafale Rafałowi", "Kamil Kamilu", "Szymon Szymonie", "Filip Filipie",
        "Jan Janie Janowi", "Karol Karolu", "Artur Arturze", "Stanisław Stanisławie", "Antoni Antoniemu Antonim",
        "Jerzy Jerzemu Jerzego Jerzym", "Józef Józefie", "Marek Marku Markowi", "Tomek Tomku Tomkowi",
        "Cezary Cezarym", "Kacper Kacprze Kacpra Kacprowi Kacprem",
        "Aleksander Aleksandra Aleksandrze Aleksandrowi Aleksandrem",
        "Sylwester Sylwestra Sylwestrowi Sylwestrem Sylwestrze", "Maja Mai Maję Mają",
        "Maciek Maćku Maćkowi Maćka Maćkiem", "Krzysiek Krzyśku Krzyśkowi", "Jasiek Jaśku Jaśkowi",
        "Rysiek Ryśku", "Heniek Heńku Heńkowi", "Kaziek Kaźka", "Kuba Kubo Kubie", "Marta Marto Marcie",
        "Agata Agato Agacie", "Magda Magdo Magdzie",
        "Anna Anno Annie", "Maria Mario Marii", "Katarzyna Katarzyno Katarzynie", "Małgorzata Małgorzacie",
        "Agnieszka Agnieszko Agnieszce", "Barbara Barbaro Barbarze", "Ewa Ewo Ewie", "Elżbieta Elżbiecie",
        "Joanna Joannie", "Magdalena Magdalenie", "Monika Moniko Monice", "Aleksandra Aleksandrze",
        "Karolina Karolinie", "Natalia Natalii", "Julia Julii", "Zofia Zofii", "Olga Oldze", "Dorota Dorocie",
        "Beata Beacie", "Jolanta Jolancie", "Edyta Edycie", "Jadwiga Jadwidze", "Weronika Weronice",
        "Kasia Kasiu Kasi", "Basia Basiu Basi", "Gosia Gosiu Gosi", "Ola Olu Oli", "Ela Elu Eli",
        "Zosia Zosiu Zosi", "Iwona Iwonie", "Sylwia Sylwii",
    ]

    /// Words a sentence opens with, so written with a capital like a name.
    nonisolated static let openers = [
        "Ale", "Ani", "Potem", "Można", "Może", "Mamy", "Mam", "Tak", "Nie", "Teraz", "Jutro", "Dzisiaj", "Super",
        "Dobrze", "Dziękuję", "Proszę", "Cześć", "Dobra", "Jasne", "Czyli", "Raport", "Oferta", "Spotkanie",
        "Termin", "Klient", "Faktura", "Dział", "Projekt", "Trzeba", "Będzie", "Macie", "Chcecie", "Wiecie",
        "Idzie", "Dacie", "Przecież", "Robimy", "Zrobię", "Warto", "Później", "Macki", "Jeszcze",
    ]

    private func isSaid(_ heard: String, of name: String) -> Bool {
        ActionOldNames.isSaid(ActionText.tokens(heard)[0], of: ActionText.tokens(name)[0])
    }

    @Test(arguments: declined) func aFrequentNameIsKnownInItsForms(_ forms: String) {
        let words = forms.split(separator: " ").map(String.init)
        #expect(words.dropFirst().filter { !isSaid($0, of: words[0]) } == [])
    }

    @Test(arguments: openers) func aWordThatOpensASentenceIsNoneOfThoseNames(_ word: String) {
        let names = Self.declined.map { String($0.prefix { $0 != " " }) }
        #expect(names.filter { isSaid(word, of: $0) } == [])
    }

    @Test(arguments: vocatives) func aGreetingIsTheName(_ pair: String) {
        let words = pair.split(separator: " ").map(String.init)
        #expect(isSaid(words[1], of: words[0]))
    }

    @Test(arguments: ["Jan Janusz", "Ola Olaf", "Marek Marketing", "Marta Martin"])
    func thoseAreNotThisName(_ pair: String) {
        let words = pair.split(separator: " ").map(String.init)
        #expect(!isSaid(words[1], of: words[0]))
    }

    private func notes(_ rig: SourceRig) -> MeetingNoteSource {
        MeetingNoteSource(
            library: rig.rig.library, board: NotesBoard(), hub: rig.hub, regenerate: { _ in }, openNotesModel: {},
            changed: {})
    }

    private func rig() throws -> SourceRig {
        try SourceRig(
            DrawOnlyConnectors(specs: [
                ActionFieldSpec(id: ActionCardContent.to, label: .verbatim("To"), type: .people),
                ActionFieldSpec(id: ActionCardContent.body, label: .verbatim("Text"), type: .longText),
            ]))
    }

    private func detect(
        _ rig: SourceRig, _ text: String, for name: String = "Anna Testowa"
    ) throws -> ActionKey {
        let anna = ActionPerson(name: name, address: "anna@example.com", speakerID: String(rig.anna))
        let fields = [
            StoredActionField(id: ActionCardContent.to, type: .people, value: .people([anna])),
            StoredActionField(id: ActionCardContent.body, type: .longText, value: .longText(text)),
        ]
        return try #require(try rig.detect([rig.detected(kind: .mail, fields: fields)]).first)
    }

    private func rename(_ rig: SourceRig, to name: String) async throws {
        try await notes(rig).renameSpeaker(rig.note, speakerID: String(rig.anna), to: name)
    }

    private func asked(_ card: ActionItem) -> [[String]] {
        card.questions.filter { $0.kind == .outdatedName }.map(\.names)
    }

    private func address(_ rig: SourceRig, _ key: ActionKey, _ name: String) async throws -> ActionItem {
        let person = ActionPerson(name: name, address: "other@example.com", speakerID: String(rig.anna))
        return try await rig.source.edit(key, field: ActionCardContent.to, value: .people([person]))
    }

    @Test func theNewAddressDoesNotSendTheOldGreeting() async throws {
        let rig = try rig()
        let key = try detect(rig, "Cześć Anno, przekaż to dalej.")
        #expect(asked(try await rig.card(key)).isEmpty)
        try await rename(rig, to: "Tomek")
        #expect(asked(try await rig.card(key)) == [["Anno"]])
        let addressed = try await address(rig, key, "Tomek")
        #expect(asked(addressed) == [["Anno"]] && addressed.state == .needsYou)
        _ = try await rig.source.approve(key, revision: addressed.revision, shownAccountID: nil)
        #expect(try rig.store.action(uuid: key.id)?.state == .ready)
        // Correcting the text answers it.
        let edited = try await rig.source.edit(
            key, field: ActionCardContent.body, value: .longText("Cześć Tomku, przekaż to dalej."))
        #expect(asked(edited).isEmpty && edited.state == .ready)
    }

    @Test func theUserMaySayTheTextIsRightUntilTheNameOrTextChanges() async throws {
        let rig = try rig()
        let text = "Cześć, przekaż to Annie."
        let key = try detect(rig, text)
        try await rename(rig, to: "Tomek")
        _ = try await address(rig, key, "Tomek")
        let confirmed = try await rig.source.edit(key, field: ActionCardContent.body, value: .longText(text))
        #expect(asked(confirmed).isEmpty && confirmed.state == .ready)
        // Nothing of the card was edited by saying so.
        #expect(try rig.store.action(uuid: key.id)?.edits.values.contains { $0.id == ActionCardContent.body } == false)
        try await rename(rig, to: "Ola")
        #expect(asked(try await rig.card(key)) == [["Annie"]])
        try await rename(rig, to: "Tomek")
        _ = try await rig.source.edit(key, field: ActionCardContent.body, value: .longText(text + " Pozdrawiam, Anna"))
        #expect(asked(try await rig.card(key)) == [["Annie", "Anna"]])
    }

    /// A number is part of a generic label: "Mówca 9" while nobody is called that.
    @Test func aGenericLabelNobodyHasIsAskedAbout() async throws {
        let rig = try rig()
        let key = try detect(rig, "Mówca 9 prosi o raport, a ja i inni czekamy.")
        #expect(asked(try await rig.card(key)) == [["Mówca 9"]])
        try await rename(rig, to: "Mówca 9")
        #expect(asked(try await rig.card(key)).isEmpty)
    }

    @Test(arguments: ["anna testowa", "Anna Testowa Nowak"]) func aNameThatKeepsTheOldWordsAsksNothing(
        _ name: String
    ) async throws {
        let rig = try rig()
        let key = try detect(rig, "Cześć Anno, pozdrów panią Testową.")
        try await rename(rig, to: name)
        #expect(asked(try await rig.card(key)).isEmpty)
    }

    /// The common start and a known ending take everyday words too; a name is written with a capital.
    @Test(arguments: ["Ala ale", "Ania ani", "Ida idę", "Lena len"]) func anEverydayWordAsksNothing(
        _ pair: String
    ) async throws {
        let words = pair.split(separator: " ").map(String.init)
        let rig = try rig()
        try await rename(rig, to: words[0])
        let key = try detect(rig, "Raport jest gotowy, \(words[1]) nic więcej.", for: words[0])
        try await rename(rig, to: "Tomek")
        #expect(asked(try await rig.card(key)).isEmpty)
        // At the start of a sentence it cannot be told from the name: one click.
        let capital = words[1].capitalized
        let edited = try await rig.source.edit(
            key, field: ActionCardContent.body, value: .longText("\(capital) nic więcej."))
        #expect(asked(edited) == [[capital]])
    }

    @Test func aFinishedCardAsksNothing() async throws {
        let rig = try rig()
        let key = try detect(rig, "Cześć Anno.")
        let now = Date(timeIntervalSince1970: 3000)
        #expect(try rig.store.startAction(key.id, at: now))
        #expect(try rig.store.completeAction(key.id, receipt: ActionReceipt(remoteID: "r-1", completedAt: now)))
        try await rename(rig, to: "Tomek")
        #expect(asked(try await rig.card(key)).isEmpty)
    }
}

/// A card that went keeps the names it went with, "To ja" answers whose the open cards are, and its undo gives back
/// what was (LIN-144, LIN-54).
@MainActor
@Suite struct ActionCardsSpeakerChangesTests {
    private func notes(_ rig: SourceRig) -> MeetingNoteSource {
        let hub = rig.hub
        return MeetingNoteSource(
            library: rig.rig.library, board: NotesBoard(), hub: hub, regenerate: { _ in }, openNotesModel: {},
            changed: { hub.notify() })
    }

    private func rig(countdown: Duration? = nil) throws -> SourceRig {
        let to = ActionFieldSpec(id: ActionCardContent.to, label: .verbatim("To"), type: .people)
        return try SourceRig(DrawOnlyConnectors(specs: [to], countdown: countdown))
    }

    /// The click on Approve, as the screen makes it; the state it answers with.
    private func approve(_ rig: SourceRig, _ key: ActionKey) async throws -> ActionState {
        let card = try await rig.card(key)
        return try await rig.source.approve(key, revision: card.revision, shownAccountID: nil)
    }

    private func isCounting(_ state: ActionState) -> Bool {
        if case .holding = state { true } else { false }
    }

    /// The address says whom it was taken for, so a card can be checked against the name beside it.
    private func person(_ name: String, _ speaker: Int64) -> ActionPerson {
        let address = ActionText.tokens(name).joined(separator: ".") + "@example.com"
        return ActionPerson(name: name, address: address, speakerID: String(speaker))
    }

    private func mail(
        _ rig: SourceRig, role: ActionSpeaker.Role = .other, readiness: ActionReadiness = .ready,
        flags: ActionFlags = ActionFlags()
    ) throws -> ActionKey {
        let fields = [
            StoredActionField(
                id: ActionCardContent.to, type: .people, value: .people([person("Anna Testowa", rig.anna)]))
        ]
        let found = rig.detected(role: role, readiness: readiness, fields: fields, flags: flags)
        return try #require(try rig.detect([found]).first)
    }

    private func rename(_ rig: SourceRig, _ speaker: Int64, to name: String) async throws {
        try await notes(rig).renameSpeaker(rig.note, speakerID: String(speaker), to: name)
    }

    private func people(_ card: ActionItem) -> [ActionPerson] {
        card.fields.flatMap { field -> [ActionPerson] in
            if case .people(let people) = field.value { people } else { [] }
        }
    }

    private let now = Date(timeIntervalSince1970: 3000)

    // MARK: A card that went

    @Test func aCardInItsCountdownKeepsNameAndAddressAndGivesThemUpWhenItIsStopped() async throws {
        let rig = try rig()
        let key = try mail(rig)
        #expect(try rig.store.holdAction(key.id, until: now.addingTimeInterval(8), at: now) != nil)
        let approved = try #require(try rig.store.action(uuid: key.id))
        try await rename(rig, rig.anna, to: "Tomek")
        let held = try await rig.card(key)
        #expect(people(held) == [person("Anna Testowa", rig.anna)])
        #expect(try rig.store.action(uuid: key.id)?.flags == approved.flags)
        #expect(try rig.store.cancelHeldAction(key.id))
        let open = try await rig.card(key)
        #expect(people(open).map(\.name) == ["Tomek"] && people(open).map(\.address) == [nil])
        #expect(open.state == .needsYou)
    }

    @Test func aTryNobodyKnowsTheOutcomeOfKeepsItsNames() async throws {
        let rig = try rig()
        let key = try mail(rig)
        #expect(try rig.store.startAction(key.id, at: now))
        #expect(try rig.store.failAction(key.id, failure: .unknownOutcome))
        try await rename(rig, rig.anna, to: "Tomek")
        #expect(people(try await rig.card(key)) == [person("Anna Testowa", rig.anna)])
        // Trying again sends the same, and keeps the same names.
        #expect(try rig.store.startAction(key.id, at: now))
        #expect(people(try await rig.card(key)) == [person("Anna Testowa", rig.anna)])
    }

    /// A row approved before the names were kept shows what it did: the names of now.
    @Test func anOldFinishedRowShowsTheNamesOfNow() async throws {
        let rig = try rig()
        let key = try mail(rig)
        #expect(try rig.store.startAction(key.id, at: now))
        #expect(try rig.store.completeAction(key.id, receipt: ActionReceipt(remoteID: "r-1", completedAt: now)))
        try rig.store.write {
            try $0.execute(sql: "UPDATE meeting_action SET flags_json = json_remove(flags_json, '$.sent')")
        }
        try await rename(rig, rig.anna, to: "Tomek")
        #expect(people(try await rig.card(key)).map(\.name) == ["Tomek"])
    }

    // MARK: "To ja"

    @Test func thisIsMeAnswersACardThatAskedOnlyWho() async throws {
        let rig = try rig()
        var flags = ActionFlags()
        flags.askedOnlyWho = true
        let key = try mail(rig, role: .unsure, readiness: .needsYou, flags: flags)
        let before = try await rig.card(key)
        #expect(before.state == .needsYou)
        let marks = notes(rig)
        let mark = try #require(try await marks.markSelfUndoably(rig.note, speakerID: String(rig.anna)))
        let after = try await rig.card(key)
        #expect(after.speaker?.role == .`self` && after.state == .ready)
        #expect(!after.questions.contains { $0.kind == .owner })
        // Undoing gives back the card as it was, and nothing was written.
        try await marks.undoMarkSelf(rig.note, mark)
        let back = try await rig.card(key)
        #expect(back.state == before.state && back.speaker == before.speaker && back.questions == before.questions)
        #expect(back.revision == before.revision)
    }

    /// A card that asked more than who, or one stored before that was kept, goes on asking: one click answers, as
    /// ever, and the card can be approved.
    @Test func aCardThatAskedMoreKeepsAskingWhoAndOneClickAnswers() async throws {
        let rig = try rig()
        let key = try mail(rig, role: .unsure, readiness: .needsYou)
        try await notes(rig).markSelf(rig.note, speakerID: String(rig.anna))
        let card = try await rig.card(key)
        #expect(card.speaker?.role == .unsure && card.state == .needsYou)
        #expect(card.questions.contains { $0.kind == .owner })
        let answered = try await rig.source.chooseOwner(key, String(rig.anna))
        #expect(answered.state == .ready)
        #expect(try await rig.card(key).state == .ready)
        #expect(try await approve(rig, key) == .running)
    }

    /// The row of a card "To ja" made ready still says `needsYou`: the click has to start from it all the same.
    @Test func aCardThisIsMeMadeReadyIsSentByApprove() async throws {
        let rig = try rig()
        var flags = ActionFlags()
        flags.askedOnlyWho = true
        let key = try mail(rig, role: .unsure, readiness: .needsYou, flags: flags)
        try await notes(rig).markSelf(rig.note, speakerID: String(rig.anna))
        #expect(try rig.store.action(uuid: key.id)?.state == .needsYou)
        #expect(try await approve(rig, key) == .running)
        #expect(try rig.store.action(uuid: key.id)?.startedAt != nil)
    }

    /// Approved, stopped, and "To ja" taken back: the card asks who again and nothing is sent.
    @Test func undoingThisIsMeAfterAStoppedApprovalAsksAgain() async throws {
        let rig = try rig(countdown: .seconds(8))
        var flags = ActionFlags()
        flags.askedOnlyWho = true
        let key = try mail(rig, role: .unsure, readiness: .needsYou, flags: flags)
        let marks = notes(rig)
        let mark = try #require(try await marks.markSelfUndoably(rig.note, speakerID: String(rig.anna)))
        #expect(isCounting(try await approve(rig, key)))
        try await rig.source.undo(key)
        try await marks.undoMarkSelf(rig.note, mark)
        let card = try await rig.card(key)
        #expect(card.speaker?.role == .unsure && card.state == .needsYou)
        #expect(try await approve(rig, key) == .needsYou)
        #expect(try rig.store.action(uuid: key.id)?.startedAt == nil)
    }

    @Test(arguments: [ActionKind.mail, .event, .task]) func aPromiseThatIsNoLongerTheUsersAsks(
        _ kind: ActionKind
    ) async throws {
        let rig = try rig()
        try await notes(rig).markSelf(rig.note, speakerID: String(rig.anna))
        let key = try #require(try rig.detect([rig.detected(role: .`self`, kind: kind)]).first)
        #expect(try await rig.card(key).state == .ready)
        try await notes(rig).markSelf(rig.note, speakerID: String(rig.marek))
        let card = try await rig.card(key)
        #expect(card.speaker?.role == .unsure && card.state == .needsYou)
        #expect(card.questions.contains { $0.kind == .owner })
        _ = try await rig.source.approve(key, revision: card.revision, shownAccountID: nil)
        #expect(try rig.store.action(uuid: key.id)?.state == .ready)
        let answered = try await rig.source.chooseOwner(key, String(rig.marek))
        #expect(answered.state == .ready && answered.speaker?.chosenCandidateID == String(rig.marek))
    }

    @Test func thePersonTheUserPickedStays() async throws {
        let rig = try rig()
        let key = try mail(rig, role: .unsure, readiness: .needsYou)
        let answered = try await rig.source.chooseOwner(key, String(rig.marek))
        try await notes(rig).markSelf(rig.note, speakerID: String(rig.anna))
        let card = try await rig.card(key)
        #expect(card.speaker?.role == .unsure)
        #expect(card.speaker?.chosenCandidateID == answered.speaker?.chosenCandidateID)
    }

    /// Detection: "To ja" may answer a card only when one voice said its words. Two unnamed voices of one track, or
    /// something else asked beside who, do not give that mark.
    @Test(arguments: [true, false], [true, false]) func onlyOneVoiceWithNothingElseAskedIsForThisIsMe(
        isNamed: Bool, isConditional: Bool
    ) throws {
        let speakers: [MeetingDocument.Speaker] = [
            .init(id: 1, label: isNamed ? "Marta" : "Mówca 1", isSelf: false, channel: .mic),
            .init(id: 2, label: isNamed ? "Tomek" : "Mówca 2", isSelf: false, channel: .mic),
        ]
        let quote = "Wyślę ofertę do Tomka"
        let document = PipelineFixtures.document([(1, quote), (2, "Dobrze, Tomek czeka")], speakers: speakers)
        var more: [String: Any] = ["to": ["Tomek"], "text": "Oferta."]
        if isConditional { more["condition"] = "jeśli zdążę" }
        let answer = PipelineFixtures.action(
            "mail", "google", quote, speaker: speakers[0].label, title: "Oferta", more)
        let outcome = try PipelineFixtures.pipeline(document).detect([PipelineFixtures.answer([answer])])
        let card = try #require(outcome.actions.first)
        #expect(card.evidence.speakerRole == .unsure)
        #expect((card.content.flags.askedOnlyWho == true) == (isNamed && !isConditional), "\(card.content)")
    }

    // MARK: An event for the calendar of this Mac

    /// It is added without any address (LIN-126); an account that sends the invitations asks for one.
    @Test(arguments: ["calendar.mac", "google"])
    func onlyAnAccountAsksForAGuestsAddress(_ connector: String) async throws {
        let spec = ActionFieldSpec(id: ActionCardContent.guests, label: .verbatim("Guests"), type: .people)
        let rig = try SourceRig(DrawOnlyConnectors(specs: [spec]))
        let field = StoredActionField(
            id: ActionCardContent.guests, type: .people, value: .people([ActionPerson(name: "Tomek")]))
        let key = try #require(
            try rig.detect([rig.detected(kind: .event, fields: [field], connector: connector)]).first)
        let card = try await rig.card(key)
        let asks = connector == "google"
        #expect(card.questions.contains { $0.kind == .missingAddress } == asks)
        #expect((card.state == .needsYou) == asks)
    }

    /// An address taken for another name, and a guest whose speaker is gone, are asked about as on any card.
    @Test(arguments: [true, false]) func aLocalEventStillAsksWhoAGuestIs(isGone: Bool) async throws {
        let spec = ActionFieldSpec(id: ActionCardContent.guests, label: .verbatim("Guests"), type: .people)
        let rig = try SourceRig(DrawOnlyConnectors(specs: [spec]))
        let guest = ActionPerson(name: "Anna Testowa", address: "anna@example.com", speakerID: String(rig.anna))
        let field = StoredActionField(id: ActionCardContent.guests, type: .people, value: .people([guest]))
        let key = try #require(
            try rig.detect([rig.detected(kind: .event, fields: [field], connector: "calendar.mac")]).first)
        #expect(try await rig.card(key).state == .ready)
        try await rename(rig, rig.anna, to: "Tomek")
        if isGone {
            try await notes(rig).mergeSpeakers(rig.note, speakerID: String(rig.anna), into: String(rig.marek))
        }
        let card = try await rig.card(key)
        #expect(card.state == .needsYou)
        #expect(card.questions.contains { $0.kind == (isGone ? .unconfirmedPerson : .missingAddress) })
    }

    // MARK: A speaker who is gone

    /// A rename and then a merge: the address of the first name does not come back.
    @Test func aMergedSpeakersAddressIsAskedFor() async throws {
        let rig = try rig()
        let key = try mail(rig)
        try await rename(rig, rig.anna, to: "Tomek")
        try await notes(rig).mergeSpeakers(rig.note, speakerID: String(rig.anna), into: String(rig.marek))
        let card = try await rig.card(key)
        #expect(people(card).map(\.address) == [nil])
        #expect(card.state == .needsYou && card.questions.contains { $0.kind == .missingAddress })
        #expect(try await approve(rig, key) == .needsYou)
        // The user's choice is stored without the id of the gone speaker, and the question goes.
        let chosen = ActionPerson(name: "Tomek", address: "tomek@example.com")
        let answered = try await rig.source.edit(key, field: ActionCardContent.to, value: .people([chosen]))
        #expect(answered.state == .ready && answered.questions.isEmpty)
    }

    /// A task needs no address and an app may take the name alone, so it asks as well, and one click answers.
    @Test func aMergedSpeakersTaskAsksWhomToo() async throws {
        let spec = ActionFieldSpec(id: ActionCardContent.assignee, label: .verbatim("Assignee"), type: .people)
        let rig = try SourceRig(DrawOnlyConnectors(specs: [spec]))
        let assignee = ActionPerson(name: "Anna Testowa", speakerID: String(rig.anna))
        let field = StoredActionField(id: ActionCardContent.assignee, type: .people, value: .people([assignee]))
        let key = try #require(try rig.detect([rig.detected(kind: .task, fields: [field])]).first)
        try await rename(rig, rig.anna, to: "Tomek")
        try await notes(rig).mergeSpeakers(rig.note, speakerID: String(rig.anna), into: String(rig.marek))
        let card = try await rig.card(key)
        #expect(card.state == .needsYou && card.questions.map(\.kind) == [.unconfirmedPerson])
        #expect(people(card) == [ActionPerson(name: "Anna Testowa")])
        #expect(try await approve(rig, key) == .needsYou)
        let shown = try #require(card.fields.first { $0.id == ActionCardContent.assignee })
        let confirmed = try await rig.source.edit(key, field: shown.id, value: shown.value)
        #expect(confirmed.state == .ready && confirmed.questions.isEmpty)
    }

    /// A card that went, or may have gone, knows its names whatever became of the speaker.
    @Test(arguments: [true, false]) func aSentCardOfAMergedSpeakerKeepsNameAndAddress(_ isFinished: Bool) async throws {
        let rig = try rig()
        let key = try mail(rig)
        #expect(try rig.store.startAction(key.id, at: now))
        if isFinished {
            #expect(try rig.store.completeAction(key.id, receipt: ActionReceipt(remoteID: "r-1", completedAt: now)))
        } else {
            #expect(try rig.store.failAction(key.id, failure: .unknownOutcome))
        }
        try await notes(rig).mergeSpeakers(rig.note, speakerID: String(rig.anna), into: String(rig.marek))
        let card = try await rig.card(key)
        #expect(people(card) == [person("Anna Testowa", rig.anna)])
        #expect(!card.questions.contains { $0.kind == .unconfirmedPerson || $0.kind == .missingAddress })
    }

    /// The merge question of Notes (LIN-144): it names the other speaker, and "Merge" changes no card that went.
    @Test func aMergeOfferedByNotesLeavesASentCardAsItWent() async throws {
        let rig = try rig()
        let key = try mail(rig)
        #expect(try rig.store.startAction(key.id, at: now))
        #expect(try rig.store.completeAction(key.id, receipt: ActionReceipt(remoteID: "r-1", completedAt: now)))
        let sent = try await rig.card(key)
        let held = try await notes(rig).speakerHolding(rig.note, name: "anna testowa", besides: String(rig.marek))
        #expect(held == String(rig.anna))
        try await notes(rig).mergeSpeakers(rig.note, speakerID: String(rig.marek), into: String(rig.anna))
        let card = try await rig.card(key)
        #expect(people(card) == people(sent) && card.state == sent.state && card.fields == sent.fields)
    }

    /// Renamed, merged away, then another recipient: the greeting is still to the first name. Left on the card, the
    /// first name is not asked about.
    @Test(arguments: [true, false]) func aGoneSpeakersNameInTheTextAsksUnlessTheyStay(_ isReplaced: Bool) async throws {
        let to = ActionFieldSpec(id: ActionCardContent.to, label: .verbatim("To"), type: .people)
        let text = ActionFieldSpec(id: ActionCardContent.body, label: .verbatim("Text"), type: .longText)
        let rig = try SourceRig(DrawOnlyConnectors(specs: [to, text]))
        let fields = [
            StoredActionField(
                id: ActionCardContent.to, type: .people, value: .people([person("Anna Testowa", rig.anna)])),
            StoredActionField(id: ActionCardContent.body, type: .longText, value: .longText("Cześć Anno.")),
        ]
        let key = try #require(try rig.detect([rig.detected(fields: fields)]).first)
        try await rename(rig, rig.anna, to: "Tomek")
        try await notes(rig).mergeSpeakers(rig.note, speakerID: String(rig.anna), into: String(rig.marek))
        let name = isReplaced ? "Tomek" : "Anna Testowa"
        let chosen = ActionPerson(name: name, address: "chosen@example.com")
        let answered = try await rig.source.edit(key, field: ActionCardContent.to, value: .people([chosen]))
        let asked = answered.questions.filter { $0.kind == .outdatedName }.map(\.names)
        #expect(asked == (isReplaced ? [["Anno"]] : []))
        #expect(answered.state == (isReplaced ? .needsYou : .ready))
    }

    /// Answers what the card asks, one question at a time, as the user would.
    private func isThereAWayOut(_ rig: SourceRig, _ key: ActionKey) async throws -> Bool {
        for _ in 0..<8 {
            let card = try await rig.card(key)
            if card.state == .ready { return true }
            let who = card.questions.first { $0.kind == .owner }
            if let first = who?.candidates.first {
                _ = try await rig.source.chooseOwner(key, first.id)
            } else if card.questions.contains(where: { $0.kind == .missingAddress }) {
                let other = ActionPerson(name: "Ewa", address: "ewa@example.com")
                _ = try await rig.source.edit(key, field: ActionCardContent.to, value: .people([other]))
            } else if let field = card.fields.first(where: { $0.id == ActionCardContent.to }) {
                // Nothing is asked in words: "Looks Right" sends a field back as it is.
                _ = try await rig.source.edit(key, field: field.id, value: field.value)
            }
        }
        return false
    }

    // MARK: Every view

    @Test func aChangeInNotesReachesTheTabTheInboxAndTheCount() async throws {
        let rig = try rig()
        _ = try mail(rig)
        var changes = rig.source.changes().makeAsyncIterator()
        try await rename(rig, rig.anna, to: "Tomek")
        _ = await changes.next()
        let tab = try await rig.source.actions(for: rig.note)
        let inbox = try await rig.source.inbox(after: nil, limit: 10)
        #expect(tab.map(\.state) == [.needsYou])
        #expect(inbox.map(\.revision) == tab.map(\.revision) && inbox.map(\.state) == tab.map(\.state))
        #expect(await rig.source.waitingCount() == 1)
    }

    // MARK: In any order

    private struct Random: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// Renames, merges, "To ja", its undo, edits and approvals in any order: no card is ready with an address taken
    /// for another name, nothing of an approved card changes, and every other card can still be made ready.
    @Test(arguments: 0..<20) func inAnyOrder(_ seed: Int) async throws {
        var random = Random(state: UInt64(seed))
        let rig = try rig(countdown: .seconds(8))
        var flags = ActionFlags()
        flags.askedOnlyWho = true
        let fields = [
            StoredActionField(
                id: ActionCardContent.to, type: .people, value: .people([person("Anna Testowa", rig.anna)]))
        ]
        let keys = try rig.detect([
            rig.detected(role: .other, fields: fields),
            rig.detected(role: .`self`, fields: fields),
            rig.detected(role: .unsure, readiness: .needsYou, fields: fields, flags: flags),
            rig.detected(role: .unsure, readiness: .needsYou, fields: fields),
        ])
        var approved: [String: (row: StoredAction, card: ActionItem)] = [:]
        var mark: NoteSelfMark?
        let marks = notes(rig)
        let names = ["Anna Testowa", "Tomek", "Ola", "anna testowa"]
        for step in 0..<30 {
            let key = keys.randomElement(using: &random) ?? keys[0]
            let speakers = try rig.store.speakers(meetingID: rig.meeting)
            let isAnnaThere = speakers.contains { $0.id == rig.anna }
            switch Int.random(in: 0..<7, using: &random) {
            case 0 where isAnnaThere:
                try await rename(rig, rig.anna, to: names.randomElement(using: &random) ?? "Tomek")
            case 1:
                if let speaker = speakers.randomElement(using: &random) {
                    mark = try await marks.markSelfUndoably(rig.note, speakerID: String(speaker.id)) ?? mark
                }
            case 2:
                if let last = mark {
                    mark = nil
                    try? await marks.undoMarkSelf(rig.note, last)
                }
            case 3 where approved[key.id] == nil:
                let anna = speakers.first { $0.id == rig.anna }
                let other = ActionPerson(name: "Ewa", address: "ewa@example.com")
                let value = anna.map { person($0.label, $0.id) } ?? other
                _ = try await rig.source.edit(key, field: ActionCardContent.to, value: .people([value]))
            case 4 where approved[key.id] == nil, 5 where approved[key.id] == nil:
                if try await rig.card(key).state == .ready {
                    #expect(isCounting(try await approve(rig, key)), "seed \(seed) step \(step)")
                }
            case 6 where isAnnaThere && step > 15:
                try await notes(rig).mergeSpeakers(rig.note, speakerID: String(rig.anna), into: String(rig.marek))
            default:
                break
            }
            for key in keys {
                let row = try #require(try rig.store.action(uuid: key.id))
                let card = try await rig.card(key)
                if let before = approved[key.id] {
                    // A merge moves the row's own reference to the speaker; the content never changes.
                    #expect(row.proposed == before.row.proposed, "seed \(seed) step \(step)")
                    #expect(row.edits == before.row.edits && row.flags == before.row.flags, "seed \(seed) step \(step)")
                    #expect(card.fields == before.card.fields, "seed \(seed) step \(step)")
                    // While both speakers are there, the whole row but the label joined to it, and who said it.
                    if try rig.store.speakers(meetingID: rig.meeting).contains(where: { $0.id == rig.anna }) {
                        var same = before.row
                        same.speakerName = row.speakerName
                        #expect(row == same, "seed \(seed) step \(step)")
                        #expect(card.speaker == before.card.speaker, "seed \(seed) step \(step)")
                    }
                    continue
                }
                if card.state == .ready {
                    for one in people(card) where one.address != nil && one.speakerID != nil {
                        #expect(one.address == person(one.name, rig.anna).address, "seed \(seed) step \(step)")
                    }
                }
                if isCounting(card.state) { approved[key.id] = (row, card) }
            }
        }
        for key in keys where approved[key.id] == nil {
            #expect(try await isThereAWayOut(rig, key), "seed \(seed)")
        }
    }
}

/// What a card with a reported withdrawal may ask beside it.
enum OtherQuestion: CaseIterable, Sendable {
    case day, noDay, title, file, owner
}

/// A card written by the model on this Mac or by the user's server is never ready after detection: it asks, and only
/// the user's own "Checked" answers that (decision of 2026-12-25, LIN-54).
@MainActor
@Suite struct ActionModelCardTests {
    nonisolated struct Writer: Sendable, CustomTestStringConvertible {
        var mark: String
        /// What its cards ask; `nil` for Claude's.
        var question: ActionQuestion.Kind?
        var testDescription: String { mark }
    }

    nonisolated static let writers = [
        Writer(mark: ActionsFixtureSet.claudeMark, question: nil),
        Writer(mark: "thisMac:qwen", question: .modelOnThisMac),
        Writer(mark: "server:llama", question: .modelOnServer),
    ]

    nonisolated static let kinds: [ActionKind] = [.mail, .event, .task, .message]

    private static let modelKinds: [ActionQuestion.Kind] = [.modelOnThisMac, .modelOnServer, .modelNotRecorded]

    private func rig(_ kind: ActionKind = .mail) throws -> SourceRig {
        try SourceRig(
            DrawOnlyConnectors(specs: [
                ActionFieldSpec(id: field(kind), label: .verbatim("Who"), type: .people),
                ActionFieldSpec(id: subject, label: .verbatim("Subject"), type: .text),
            ]))
    }

    private func field(_ kind: ActionKind) -> ActionFieldID {
        switch kind {
        case .event: ActionFieldID(rawValue: "guests")
        case .task: ActionFieldID(rawValue: "assignee")
        default: to
        }
    }

    /// A card that asks nothing of its own: the person has an address, and the text says nothing is done.
    private func card(
        _ rig: SourceRig, _ kind: ActionKind = .mail, role: ActionSpeaker.Role = .other,
        readiness: ActionReadiness = .ready, flags: ActionFlags = ActionFlags(), address: String? = "m@example.com",
        text: String = "Offer"
    ) -> DetectedAction {
        let person = ActionPerson(name: "Marek Testowy", address: address, speakerID: String(rig.marek))
        let fields = [
            StoredActionField(id: field(kind), type: .people, value: .people([person])),
            StoredActionField(id: subject, type: .text, value: .text(text)),
            StoredActionField(id: body, type: .longText, value: .longText("Hello")),
        ]
        return rig.detected(role: role, kind: kind, readiness: readiness, fields: fields, flags: flags)
    }

    /// Hidden until it is measured (`MeetingActionMapping.showsSpokenDay`): the row has the day, the card does not.
    @Test func noCardNamesTheSpokenDayYet() async throws {
        var flags = ActionFlags()
        flags.spokenDay = .init(year: 2026, month: 12, day: 11)
        let mail = try rig(.mail)
        let key = try #require(try mail.detect([card(mail, flags: flags)]).first)
        let found = try await mail.card(key)
        #expect(try mail.store.action(uuid: key.id)?.flags.spokenDay != nil)
        #expect(found.spokenDay == nil)
        #expect(found.state == .ready)
        #expect(found.questions.isEmpty)

        let event = try rig(.event)
        let other = try #require(try event.detect([card(event, .event, flags: flags)]).first)
        #expect(try await event.card(other).spokenDay == nil)
    }

    private func modelQuestions(_ card: ActionItem) -> [ActionQuestion.Kind] {
        card.questions.map(\.kind).filter(Self.modelKinds.contains)
    }

    @Test(arguments: kinds, writers)
    func aCardOfAnotherModelAsksUntilItIsChecked(kind: ActionKind, writer: Writer) async throws {
        let rig = try rig(kind)
        let key = try #require(try rig.detect([card(rig, kind)], writer: writer.mark).first)
        let found = try await rig.card(key)
        #expect(modelQuestions(found) == [writer.question].compactMap(\.self))
        #expect(found.state == (writer.question == nil ? .ready : .needsYou))
        // The row is what it would be for Claude: the question is asked on every read and never written.
        #expect(try rig.store.action(uuid: key.id)?.state == .ready)
        // It waits for the user like every card, and nothing reports it as ready.
        #expect(await rig.source.waitingCount() == 1)
        #expect(try rig.store.waitingActionCount(meetingID: rig.meeting) == 1)
        #expect(try await rig.source.inbox(after: nil, limit: 10).map(\.state) == [found.state])
        guard writer.question != nil else {
            await #expect(throws: MeetingActionSourceError.unavailable) { try await rig.source.confirmChecked(key) }
            return
        }
        #expect(try await rig.source.approve(key, revision: found.revision, shownAccountID: nil) == .needsYou)
        if kind == .mail {
            #expect(try await rig.source.openAsDraft(key, revision: found.revision, shownAccountID: nil) == .needsYou)
        }
        #expect(sends(rig).isEmpty)
        #expect(try rig.store.action(uuid: key.id)?.startedAt == nil)

        let checked = try await rig.source.confirmChecked(key)
        #expect(checked.state == .ready && checked.questions.isEmpty && checked.revision != found.revision)
        #expect(checked.fields == found.fields && !checked.isEdited)
        #expect(try await rig.card(key) == checked)
        // A click made on the card before it was checked sends nothing.
        #expect(try await rig.source.approve(key, revision: found.revision, shownAccountID: nil) == .ready)
        #expect(sends(rig).isEmpty)
    }

    /// Claude's card is the same, field for field, as before this rule.
    @Test func aCardOfClaudeHasNothingOfTheRule() async throws {
        let rig = try rig()
        let key = try #require(try rig.detect([card(rig)]).first)
        let stored = try #require(try rig.store.action(uuid: key.id))
        #expect(stored.flags.writtenBy == "claude" && stored.flags.writerChecked == nil)
        let found = try await rig.card(key)
        #expect(found.state == .ready && found.questions.isEmpty)
        // The same card stored without the note, in a meeting Claude looked at, has the same revision.
        try rig.force(key, "flags_json = json_remove(flags_json, '$.writtenBy')")
        #expect(try await rig.card(key) == found)
    }

    nonisolated enum Beside: CaseIterable {
        case owner, person, day, address, file, condition, withdrawal, whoSaid, oldName, claim

        var kind: ActionQuestion.Kind {
            switch self {
            case .owner: .owner
            case .person: .unconfirmedPerson
            case .day: .unconfirmedDate
            case .address: .missingAddress
            case .file: .missingFile
            case .condition: .unconfirmedCondition
            case .withdrawal: .withdrawnPromise
            case .whoSaid: .owner
            case .oldName: .outdatedName
            case .claim: .textClaim
            }
        }
    }

    /// A card of one writer with one other thing to ask about.
    private func card(_ kind: ActionKind, beside: Beside, writer: Writer) throws -> (SourceRig, ActionKey) {
        let rig = try rig(kind)
        var flags = ActionFlags()
        switch beside {
        case .owner: flags.ownerUnknown = true
        case .person: flags.personUnconfirmed = true
        case .day: flags.unconfirmedDate = true
        case .file: flags.needsFile = true
        case .condition: (flags.withdrawalReported, flags.asksForCondition) = (true, true)
        case .withdrawal: flags.withdrawalReported = true
        case .address, .whoSaid, .oldName, .claim: break
        }
        let detected = card(
            rig, kind, role: beside == .whoSaid ? .unsure : .other, flags: flags,
            address: beside == .address ? nil : "m@example.com",
            text: beside == .oldName ? "Hi Marek" : beside == .claim ? "I attached the report" : "Offer")
        let key = try #require(try rig.detect([detected], writer: writer.mark).first)
        if beside == .oldName { try rig.store.renameSpeaker(rig.marek, label: "Tomek Testowy") }
        return (rig, key)
    }

    /// "Checked" answers its own question only: what is left is what Claude's card of the same words asks, and
    /// nothing is sent while it asks.
    @Test(arguments: kinds, Beside.allCases)
    func checkedAnswersNoOtherQuestion(kind: ActionKind, beside: Beside) async throws {
        let (claude, claudeKey) = try card(kind, beside: beside, writer: Self.writers[0])
        let expected = try await claude.card(claudeKey)
        // Not every kind asks about everything (a task needs no address); a mail asks about each.
        if kind == .mail { #expect(expected.questions.contains { $0.kind == beside.kind }, "\(expected.questions)") }
        for writer in Self.writers.dropFirst() {
            let (rig, key) = try card(kind, beside: beside, writer: writer)
            let found = try await rig.card(key)
            #expect(modelQuestions(found) == [writer.question].compactMap(\.self))

            let checked = try await rig.source.confirmChecked(key)
            #expect(checked.questions.map(\.kind) == expected.questions.map(\.kind))
            #expect(checked.state == expected.state)
            guard !expected.questions.isEmpty else { continue }
            #expect(checked.state == .needsYou)
            #expect(try await rig.source.approve(key, revision: checked.revision, shownAccountID: nil) == .needsYou)
            #expect(sends(rig).isEmpty)
        }
    }

    /// The other way round: every other answer leaves the question about the model.
    @Test func noOtherActAnswersTheModelQuestion() async throws {
        let rig = try rig()
        let notes = MeetingNoteSource(
            library: rig.rig.library, board: NotesBoard(), hub: rig.hub, regenerate: { _ in }, openNotesModel: {},
            changed: {})
        var flags = ActionFlags()
        (flags.needsFile, flags.withdrawalReported) = (true, true)
        let detected = card(rig, role: .unsure, readiness: .needsYou, flags: flags)
        let key = try #require(try rig.detect([detected], writer: "thisMac:qwen").first)

        func stillAsks(_ after: Comment) async throws {
            let now = try await rig.card(key)
            #expect(modelQuestions(now) == [.modelOnThisMac], after)
            #expect(now.state == .needsYou, after)
            #expect(try await rig.source.approve(key, revision: now.revision, shownAccountID: nil) == .needsYou, after)
            #expect(try rig.store.action(uuid: key.id)?.flags.writerChecked == nil, after)
        }

        try await stillAsks("detection")
        try await rig.source.edit(key, field: subject, value: .text("New"))
        try await stillAsks("an edit of a field")
        let anna = ActionPerson(name: "Anna Testowa", address: "a@example.com", speakerID: String(rig.anna))
        try await rig.source.edit(key, field: to, value: .people([anna]))
        try await stillAsks("another person picked")
        try await rig.source.chooseOwner(key, String(rig.marek))
        try await stillAsks("who said it")
        try await rig.source.confirmPromise(key)
        try await stillAsks("the promise")
        try await rig.source.confirmNeededFile(key)
        try await stillAsks("the file")
        let mark = try #require(try await notes.markSelfUndoably(rig.note, speakerID: String(rig.anna)))
        try await stillAsks("This Is Me")
        try await notes.undoMarkSelf(rig.note, mark)
        try await stillAsks("This Is Me undone")
        try await rig.source.dismiss(key)
        try await rig.source.restore(key)
        try await stillAsks("Restore")
        try await notes.renameSpeaker(rig.note, speakerID: String(rig.marek), to: "Tomek Testowy")
        try await stillAsks("a speaker renamed")
        #expect(sends(rig).isEmpty)
        #expect(try await rig.source.confirmChecked(key).state == .ready)
        await #expect(throws: MeetingActionSourceError.unavailable) { try await rig.source.confirmChecked(key) }
    }

    /// No way out of the card opens before "Checked": not the next start, a draft or an automation.
    @Test(arguments: kinds)
    func nothingLeavesAModelCardBeforeItsCheck(kind: ActionKind) async throws {
        let rig = try rig(kind)
        let detected = card(rig, kind)
        let key = try #require(try rig.detect([detected], writer: Self.writers[1].mark).first)
        rig.rig.library.close()
        rig.rig.library.open()
        let now = try await rig.card(key)
        #expect(modelQuestions(now) == [.modelOnThisMac])
        #expect(now.state == .needsYou && now.oneClickField == nil)
        #expect(try await rig.source.approve(key, revision: now.revision, shownAccountID: nil) == .needsYou)
        #expect(try await rig.source.openAsDraft(key, revision: now.revision, shownAccountID: nil) == .needsYou)
        _ = try await rig.source.sendToAutomation(key, webhook: "w", revision: now.revision)
        #expect(sends(rig).isEmpty)
        #expect(try rig.store.action(uuid: key.id)?.flags.writerChecked == nil)
    }

    /// The card says who wrote it: not the settings of now, and not who looked at the meeting last.
    @Test func theQuestionGoesByWhoWroteThisCard() async throws {
        let rig = try rig()
        let first = try #require(try rig.detect([card(rig)], writer: "thisMac:qwen").first)
        rig.rig.harness.context.settings.set("claude", for: "actionsWriter")
        #expect(modelQuestions(try await rig.card(first)) == [.modelOnThisMac])
        try rig.store.write { try $0.execute(sql: "UPDATE meeting SET actions_status = 'none'") }
        let second = try #require(try rig.detect([card(rig)]).first)
        #expect(modelQuestions(try await rig.card(first)) == [.modelOnThisMac])
        #expect(try await rig.card(second).state == .ready)
    }

    nonisolated struct Old: Sendable {
        var writer: String?
        var asks: Bool
    }

    /// A card stored before who wrote it was noted: without the question only where the meeting says Claude.
    @Test(arguments: [
        Old(writer: ActionsFixtureSet.claudeMark, asks: false), Old(writer: "thisMac:qwen", asks: true),
        Old(writer: "server:llama", asks: true), Old(writer: "cli:other/model", asks: true),
        Old(writer: "claude", asks: true), Old(writer: nil, asks: true),
    ])
    func aCardThatDoesNotSayWhoWroteIt(old: Old) async throws {
        let rig = try rig()
        let key = try #require(try rig.detect([card(rig)]).first)
        try rig.force(key, "flags_json = json_remove(flags_json, '$.writtenBy')")
        try rig.store.write {
            try $0.execute(sql: "UPDATE meeting SET actions_writer = ?", arguments: [old.writer])
        }
        let found = try await rig.card(key)
        #expect(modelQuestions(found) == (old.asks ? [.modelNotRecorded] : []))
        #expect(found.state == (old.asks ? .needsYou : .ready))
        if old.asks { #expect(try await rig.source.confirmChecked(key).state == .ready) }
    }

    /// A writer Lintel cannot name is noted as that, so a later search by Claude in the meeting takes nothing off.
    @Test(arguments: ["cli:codex/x", ""])
    func aCardOfAWriterLintelCannotNameKeepsAsking(mark: String) async throws {
        let rig = try rig()
        let first = try #require(try rig.detect([card(rig)], writer: mark).first)
        #expect(try rig.store.action(uuid: first.id)?.flags.writtenBy == "unknown")
        try rig.store.write { try $0.execute(sql: "UPDATE meeting SET actions_status = 'none'") }
        let second = try #require(try rig.detect([card(rig)]).first)
        #expect(try rig.store.action(uuid: first.id)?.meetingWriter == ActionsFixtureSet.claudeMark)
        #expect(modelQuestions(try await rig.card(first)) == [.modelNotRecorded])
        #expect(try await rig.card(second).state == .ready)
    }

    /// What a newer build may note is not Claude.
    @Test func anUnknownWriterAsks() async throws {
        let rig = try rig()
        let key = try #require(try rig.detect([card(rig)]).first)
        try rig.force(key, "flags_json = json_set(flags_json, '$.writtenBy', 'newer')")
        #expect(modelQuestions(try await rig.card(key)) == [.modelNotRecorded])
    }

    /// A card the user made never asks, whoever looked for the meeting's actions.
    @Test func aCardMadeByHandNeverAsks() async throws {
        let rig = try rig()
        try rig.detect([], writer: "thisMac:qwen")
        let content = NewActionContent(
            kind: .task, connector: ConnectorID(rawValue: "linear"), title: "By hand",
            fields: [StoredActionField(id: subject, type: .text, value: .text("Own"))])
        let uuid = try #require(
            try rig.store.insertManualAction(rig.meeting, content: content, at: Date(timeIntervalSince1970: 3000)))
        let found = try await rig.card(ActionKey(pluginID: "meetings", id: uuid))
        #expect(found.state == .ready && found.questions.isEmpty)
    }
}

// MARK: One click for a card with one proposal (LIN-124)

extension MeetingActionSourceTests {
    private static let oneDay = ActionDate.day(year: 2027, month: 1, day: 8)
    private static let start = Date(timeIntervalSince1970: 1_800_000_000)
    private static let oneRange = ActionValue.timeRange(
        ActionTimeRange(start: start, end: start.addingTimeInterval(1800)))

    private static let daySpecs =
        specs + [ActionFieldSpec(id: ActionCardContent.due, label: .verbatim("Due"), type: .date)]
    private static let timeSpecs = [
        ActionFieldSpec(id: ActionCardContent.when, label: .verbatim("When"), type: .timeRange, isRequired: true),
        ActionFieldSpec(id: subject, label: .verbatim("Subject"), type: .text, isRequired: true),
    ]

    /// The fields an event of the pipeline has: its name is a title, not a subject.
    private static let spokenEventSpecs = [
        ActionFieldSpec(id: ActionCardContent.when, label: .verbatim("When"), type: .timeRange, isRequired: true),
        ActionFieldSpec(id: ActionFieldID(rawValue: "title"), label: .verbatim("Title"), type: .text, isRequired: true),
    ]

    private static func subjectField(_ text: String = "Offer") -> StoredActionField {
        StoredActionField(id: subject, type: .text, value: .text(text))
    }

    private static func dueField(_ value: ActionValue = .date(oneDay)) -> StoredActionField {
        StoredActionField(id: ActionCardContent.due, type: .date, value: value)
    }

    /// A task whose one question is its day.
    private func dayCard(_ rig: SourceRig, flags: ActionFlags = ActionFlags(unconfirmedDate: true)) throws -> ActionKey
    {
        try #require(
            try rig.detect([
                rig.detected(
                    role: .self, kind: .task, readiness: .needsYou, fields: [Self.subjectField(), Self.dueField()],
                    flags: flags)
            ]).first)
    }

    private func dayRig(countdown: Duration? = .seconds(5)) throws -> (SourceRig, DrawOnlyConnectors) {
        let connectors = DrawOnlyConnectors(specs: Self.daySpecs, countdown: countdown)
        return (try SourceRig(connectors), connectors)
    }

    /// Nothing was said right and nothing left: the card still asks, as it did, and nothing was asked of the app.
    private func expectUntouched(
        _ rig: SourceRig, _ key: ActionKey, _ connectors: DrawOnlyConnectors, like before: ActionItem
    ) async throws {
        let after = try await rig.card(key)
        #expect(after.revision == before.revision && after.state == before.state)
        #expect(after.questions == before.questions && !after.isEdited)
        #expect(try #require(try rig.store.action(uuid: key.id)).edits.values.isEmpty)
        #expect(!connectors.forbidden.get().contains { ["execute", "openDraft"].contains($0) })
    }

    @Test func oneClickConfirmsTheDayAndHoldsTheCard() async throws {
        let (rig, connectors) = try dayRig()
        let key = try dayCard(rig)
        let card = try await rig.card(key)
        #expect(card.state == .needsYou && card.oneClickField?.id == ActionCardContent.due)
        // Until a click, nothing is stored as confirmed, and the plain approval starts nothing.
        #expect(try await rig.source.approve(key, revision: card.revision, shownAccountID: nil) == .needsYou)
        try await expectUntouched(rig, key, connectors, like: card)

        let state = try await rig.source.approve(
            key, confirming: ActionCardContent.due, revision: card.revision, shownAccountID: nil)
        guard case .holding = state else {
            Issue.record("not held: \(state)")
            return
        }
        let after = try await rig.card(key)
        #expect(after.questions.isEmpty && after.fields.map(\.value) == card.fields.map(\.value))
        #expect(try #require(try rig.store.action(uuid: key.id)).edits.values.map(\.id) == [ActionCardContent.due])
        #expect(!connectors.forbidden.get().contains("execute"))
        // Undo is the ordinary one: the card is back with its day confirmed and nothing sent.
        try await rig.source.undo(key)
        #expect(try await rig.card(key).state == .ready)
        #expect(!connectors.forbidden.get().contains("execute"))
    }

    @Test func oneClickConfirmsTheTimeOfAnEvent() async throws {
        let connectors = DrawOnlyConnectors(specs: Self.timeSpecs, countdown: .seconds(5))
        let rig = try SourceRig(connectors)
        let when = StoredActionField(id: ActionCardContent.when, type: .timeRange, value: Self.oneRange)
        let key = try #require(
            try rig.detect([
                rig.detected(
                    kind: .event, readiness: .needsYou, fields: [when, Self.subjectField()],
                    flags: ActionFlags(unconfirmedDate: true))
            ]).first)
        let card = try await rig.card(key)
        #expect(card.oneClickField?.id == ActionCardContent.when)
        let state = try await rig.source.approve(
            key, confirming: ActionCardContent.when, revision: card.revision, shownAccountID: nil)
        guard case .holding = state else {
            Issue.record("not held: \(state)")
            return
        }
    }

    /// Every card that asks more than the one proposal, or has none in the field.
    enum NoShortcut: CaseIterable {
        case fileToo, withdrawal, condition, leftOut, claim, otherWriter, emptyRequired, noDay, hourMissing
        case noAddress
    }

    @Test(arguments: NoShortcut.allCases)
    func aCardThatAsksMoreTakesNoOneClick(_ item: NoShortcut) async throws {
        let guests = ActionCardContent.guests
        let eventSpecs = Self.timeSpecs + [ActionFieldSpec(id: guests, label: .verbatim("Guests"), type: .people)]
        let connectors = DrawOnlyConnectors(
            specs: [.hourMissing, .noAddress].contains(item) ? eventSpecs : Self.daySpecs, countdown: .seconds(5))
        let rig = try SourceRig(connectors)
        var flags = ActionFlags(unconfirmedDate: true)
        var fields = [Self.subjectField(), Self.dueField()]
        var kind = ActionKind.task
        var field = ActionCardContent.due
        var writer = ActionsFixtureSet.claudeMark
        switch item {
        case .fileToo: flags.needsFile = true
        case .withdrawal: flags.withdrawalReported = true
        case .condition:
            flags.withdrawalReported = true
            flags.asksForCondition = true
        case .leftOut: flags.personUnconfirmed = true
        case .claim: fields[0] = Self.subjectField("I attach the offer")
        case .otherWriter: writer = "thisMac:some-model"
        case .emptyRequired: fields[0] = Self.subjectField(" ")
        case .noDay: fields[1] = Self.dueField(.empty)
        case .hourMissing:
            kind = .event
            field = ActionCardContent.when
            fields[1] = StoredActionField(id: field, type: .timeRange, value: .date(Self.oneDay))
        case .noAddress:
            kind = .event
            field = guests
            flags.unconfirmedDate = false
            let person = ActionPerson(name: "Marek Testowy")
            fields[1] = StoredActionField(id: guests, type: .people, value: .people([person]))
            fields.append(StoredActionField(id: ActionCardContent.when, type: .timeRange, value: Self.oneRange))
        }
        let key = try #require(
            try rig.detect(
                [rig.detected(role: .self, kind: kind, readiness: .needsYou, fields: fields, flags: flags)],
                writer: writer
            ).first)
        let card = try await rig.card(key)
        #expect(card.state == .needsYou)
        #expect(card.oneClickField == nil)
        // The source refuses it too, whatever a screen offers.
        let state = try await rig.source.approve(
            key, confirming: field, revision: card.revision, shownAccountID: nil)
        #expect(state == .needsYou)
        try await expectUntouched(rig, key, connectors, like: card)
    }

    @Test func aCardChangedSinceItWasShownTakesNoOneClick() async throws {
        let (rig, connectors) = try dayRig()
        let key = try dayCard(rig)
        let shown = try await rig.card(key)
        let changed = try await rig.source.edit(key, field: subject, value: .text("New"))
        #expect(changed.state == .needsYou && changed.revision != shown.revision)
        let state = try await rig.source.approve(
            key, confirming: ActionCardContent.due, revision: shown.revision, shownAccountID: nil)
        #expect(state == .needsYou)
        let after = try await rig.card(key)
        #expect(after.revision == changed.revision && after.questions == changed.questions)
        #expect(try #require(try rig.store.action(uuid: key.id)).edits.values.map(\.id) == [subject])
        #expect(!connectors.forbidden.get().contains("execute"))
    }

    /// The change lands after the click read the card and before its transaction.
    @Test func aChangeWhileTheClickIsUnderWayKeepsNothingOfIt() async throws {
        let (rig, connectors) = try dayRig()
        let key = try dayCard(rig)
        let shown = try await rig.card(key)
        let other = ActionDate.day(year: 2027, month: 2, day: 3)
        let source = rig.source
        let edited = CountLatch()
        connectors.interruption.update {
            $0 = (
                connectors.specCalls + 1,
                {
                    _ = try? await source.edit(key, field: ActionCardContent.due, value: .date(other))
                    edited.increment()
                }
            )
        }
        _ = try await rig.source.approve(
            key, confirming: ActionCardContent.due, revision: shown.revision, shownAccountID: nil)
        #expect(edited.count == 1)
        let after = try await rig.card(key)
        #expect(after.fields.last?.value == .date(other), "the other change stays")
        #expect(after.state == .ready, "and nothing of the click started it")
        #expect(try rig.store.action(uuid: key.id)?.state == .ready)
        #expect(!connectors.forbidden.get().contains("execute"))
    }

    @Test(arguments: [Duration?.some(.seconds(5)), nil])
    func aDoubleClickStartsTheCardOnce(countdown: Duration?) async throws {
        let (rig, connectors) = try dayRig(countdown: countdown)
        let key = try dayCard(rig)
        let card = try await rig.card(key)
        let source = rig.source
        let click: @Sendable () async -> Void = {
            _ = try? await source.approve(
                key, confirming: ActionCardContent.due, revision: card.revision, shownAccountID: nil)
        }
        async let first: Void = click()
        async let second: Void = click()
        _ = await (first, second)
        await click()
        await rig.runs.settleCalls()
        #expect(connectors.forbidden.get().filter { $0 == "execute" }.count == (countdown == nil ? 1 : 0))
        let state = try #require(try rig.store.action(uuid: key.id)).state
        #expect(countdown == nil ? state != .needsYou && state != .ready : state == .holding)
        #expect(try #require(try rig.store.action(uuid: key.id)).edits.values.map(\.id) == [ActionCardContent.due])
    }

    /// A decision pressed after the click voids it: nothing is stored or sent.
    @Test func aLaterDecisionVoidsTheOneClick() async throws {
        let (rig, connectors) = try dayRig()
        let key = try dayCard(rig)
        let shown = try await rig.card(key)
        let source = rig.source
        connectors.interruption.update { $0 = (connectors.specCalls + 1, { _ = try? await source.dismiss(key) }) }
        _ = try await rig.source.approve(
            key, confirming: ActionCardContent.due, revision: shown.revision, shownAccountID: nil)
        #expect(try rig.store.action(uuid: key.id)?.state == .dismissed)
        #expect(try #require(try rig.store.action(uuid: key.id)).edits.values.isEmpty)
        #expect(!connectors.forbidden.get().contains("execute"))
    }

    /// With the second question about withdrawals off, a detected card that keeps its suggested day asks two things and
    /// has no one click; with it on and the withdrawal answered, the day is all it asks.
    @Test(arguments: [false, true])
    func aDetectedCardTakesOneClickOnceTheDayIsAllItAsks(isSecondQuestionOn: Bool) async throws {
        let when = ActionCardContent.when
        let connectors = DrawOnlyConnectors(
            specs: [ActionFieldSpec(id: when, label: .verbatim("When"), type: .timeRange, isRequired: true)],
            countdown: .seconds(5))
        let rig = try SourceRig(connectors)
        let outcome = try ActionWithdrawalDayTests.detect(
            ActionWithdrawalDayTests.dayElsewhere,
            [ActionWithdrawalDayTests.event(ActionWithdrawalDayTests.quote, date: "2026-12-11", phrase: "w piątek")])
        var action = try #require(
            (isSecondQuestionOn ? ActionWithdrawalWiringTests.allCleared(outcome) : outcome).actions.first)
        action.evidence = rig.detected(role: .self, kind: .event).evidence
        let key = try #require(try rig.detect([action]).first)
        // Nobody is on the event, which is a question of its own.
        let card = try await rig.source.answerNoGuests(key, true)
        #expect(card.state == .needsYou)
        #expect((card.oneClickField?.id == when) == isSecondQuestionOn)
        let state = try await rig.source.approve(key, confirming: when, revision: card.revision, shownAccountID: nil)
        #expect((state != .needsYou) == isSecondQuestionOn)
    }
}

// MARK: A ready mail with a file (question 88, `ActionFileReady`)

extension MeetingActionSourceTests {
    private static let withFile = ActionFlags(needsFile: true, fileName: "cennik")

    private func fileRig(accounts: [ActionAccount] = []) throws -> (SourceRig, DrawOnlyConnectors, ActionKey) {
        let connectors = DrawOnlyConnectors(specs: Self.specs, accounts: accounts, countdown: .seconds(5))
        let rig = try SourceRig(connectors, readiesFileMail: true)
        let key = try #require(try rig.detect([rig.detected(flags: Self.withFile)]).first)
        return (rig, connectors, key)
    }

    @Test func theSwitchForAReadyMailWithAFileIsOnInTheTrial() {
        #expect(ActionFileReady.isEnabled)
    }

    /// Also with a connected account that could send it: nothing of the card is sent, and a place that does not answer
    /// the file opens nothing.
    @Test func aReadyMailWithAFileOnlyEverOpensAsADraft() async throws {
        let account = ActionAccount(
            id: "a", connectorID: ConnectorID(rawValue: "google"), appName: "Google", address: "a@example.com")
        let (rig, connectors, key) = try fileRig(accounts: [account])
        let card = try await rig.card(key)
        #expect(card.state == .ready && card.questions.map(\.kind) == [.missingFile])
        #expect(card.oneClickField == nil)
        #expect(try await rig.source.approve(key, revision: card.revision, shownAccountID: "a") == .needsYou)
        #expect(try await rig.source.openAsDraft(key, revision: card.revision, shownAccountID: "a") == .needsYou)
        #expect(!connectors.forbidden.get().contains { ["execute", "hold", "openDraft"].contains($0) })

        let answered = try await rig.source.confirmNeededFile(key)
        #expect(answered.state == .ready && answered.questions.map(\.kind) == [.missingFile], "the note stays")
        #expect(try await rig.source.approve(key, revision: answered.revision, shownAccountID: "a") == .needsYou)
        #expect(!connectors.forbidden.get().contains { ["execute", "hold", "openDraft"].contains($0) })
        _ = try await rig.source.openAsDraft(key, revision: answered.revision, shownAccountID: "a")
        #expect(connectors.forbidden.get().filter { $0 == "openDraft" }.count == 1)
        // The draft did not open (the double refuses): the next click answers the file again and tries again.
        let again = try await rig.source.confirmNeededFile(key)
        _ = try await rig.source.openAsDraft(key, revision: again.revision, shownAccountID: "a")
        #expect(connectors.forbidden.get().filter { $0 == "openDraft" }.count == 2)
        #expect(!connectors.forbidden.get().contains("execute"))
    }

    @Test func aReadyMailWithAFileNeedsNoConnectedApp() async throws {
        let rig = try SourceRig(
            DrawOnlyConnectors(specs: Self.specs, countdown: .seconds(5)), readiesFileMail: true)
        let key = try #require(try rig.detect([rig.detected(flags: Self.withFile, connector: "mail.draft")]).first)
        #expect(try await rig.card(key).state == .ready)
    }

    /// A number or a title nobody said keeps the mail from being ready, before and after the file is answered, also when
    /// its row says `ready` because the user changed something else: only a change of that very text answers it.
    @Test(arguments: [false, true])
    func aFileMailWithAnUnsaidNumberOrTitleOpensNoDraft(isTitle: Bool) async throws {
        let connectors = DrawOnlyConnectors(
            specs: [
                ActionFieldSpec(id: subject, label: .verbatim("Subject"), type: .text, isRequired: true),
                ActionFieldSpec(id: body, label: .verbatim("Message"), type: .longText),
            ], countdown: .seconds(5))
        let rig = try SourceRig(connectors, readiesFileMail: true)
        var flags = Self.withFile
        if isTitle { flags.titleFromQuote = true } else { flags.uncheckedNumbers = ["640"] }
        let fields = [
            Self.subjectField(), StoredActionField(id: body, type: .longText, value: .longText("It is 640.")),
        ]
        let key = try #require(
            try rig.detect([rig.detected(readiness: .needsYou, fields: fields, flags: flags)]).first)
        func expectAsks() async throws {
            let card = try await rig.card(key)
            #expect(card.state == .needsYou && card.questions.count == 2)
            #expect(try await rig.source.openAsDraft(key, revision: card.revision, shownAccountID: nil) == .needsYou)
            #expect(!connectors.forbidden.get().contains { ["execute", "hold", "openDraft"].contains($0) })
        }
        try await expectAsks()
        _ = try await rig.source.confirmNeededFile(key)
        try await expectAsks()

        // The row says `ready` after a change of the other text, and the question alone holds the card.
        let (asked, other) = isTitle ? (subject, body) : (body, subject)
        func words(_ field: ActionFieldID) -> ActionValue { field == subject ? .text("New") : .longText("New") }
        _ = try await rig.source.edit(key, field: other, value: words(other))
        #expect(try rig.store.action(uuid: key.id)?.state == .ready)
        _ = try await rig.source.confirmNeededFile(key)
        try await expectAsks()

        let answered = try await rig.source.edit(key, field: asked, value: words(asked))
        #expect(answered.state == .ready && answered.questions.map(\.kind) == [.missingFile])
    }

    /// Only a mail, and only when the file is all it asks: the second question about withdrawals changes which cards
    /// are detected with one, and both kinds read as they should.
    @Test(arguments: [false, true])
    func aFileBesideAnotherQuestionStillAsks(isWithdrawalKept: Bool) async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs), readiesFileMail: true)
        var flags = Self.withFile
        flags.withdrawalReported = isWithdrawalKept
        let keys = try rig.detect([
            rig.detected(flags: flags),
            rig.detected(fields: [Self.subjectField("I attach the offer")], flags: Self.withFile),
            rig.detected(kind: .message, flags: Self.withFile),
        ])
        var states: [ActionState] = []
        for key in keys { states.append(try await rig.card(key).state) }
        #expect(states == [isWithdrawalKept ? .needsYou : .ready, .needsYou, .needsYou])
    }
}

// MARK: A person Lintel only suggests (LIN-124)

extension MeetingActionSourceTests {
    private static let suggestedName = "Jerzy Wrona"

    private static func suggestionRig(
        _ kind: ActionKind = .mail, address: String? = "jerzy@example.com", speakerID: String? = nil,
        others: [ActionPerson] = [], leftOut: [String]? = nil
    ) throws -> (SourceRig, DrawOnlyConnectors, ActionKey) {
        let field = kind == .task ? ActionCardContent.assignee : to
        let title = kind == .task ? ActionCardContent.title : subject
        let connectors = DrawOnlyConnectors(
            specs: [
                ActionFieldSpec(id: field, label: .verbatim("People"), type: .people),
                ActionFieldSpec(id: title, label: .verbatim("Title"), type: .text, isRequired: true),
            ],
            accounts: [
                ActionAccount(
                    id: "a", connectorID: ConnectorID(rawValue: "google"), appName: "Google",
                    address: "me@example.com")
            ], countdown: .seconds(5))
        let rig = try SourceRig(connectors)
        let person = ActionPerson(name: suggestedName, address: address, speakerID: speakerID)
        var flags = ActionFlags(
            ownerUnknown: kind == .task, personUnconfirmed: kind != .task)
        flags.suggestedPeople = [suggestedName]
        flags.leftOut = leftOut
        let key = try #require(
            try rig.detect([
                rig.detected(
                    role: .self, kind: kind, readiness: .needsYou,
                    fields: [
                        StoredActionField(id: field, type: .people, value: .people(others + [person])),
                        StoredActionField(id: title, type: .text, value: .text("Offer")),
                    ], flags: flags, connector: kind == .task ? "linear" : "google")
            ]).first)
        return (rig, connectors, key)
    }

    private func expectNothingSent(_ connectors: DrawOnlyConnectors) {
        #expect(!connectors.forbidden.get().contains { ["execute", "hold", "openDraft"].contains($0) })
    }

    @Test(arguments: [ActionKind.mail, .task])
    func aSuggestedPersonIsAskedAboutAndNothingGoesWithoutAClick(_ kind: ActionKind) async throws {
        let (rig, connectors, key) = try Self.suggestionRig(kind)
        let card = try await rig.card(key)
        let field = kind == .task ? ActionCardContent.assignee : to
        #expect(card.state == .needsYou)
        let question = try #require(card.questions.first)
        #expect(card.questions.count == 1 && question.isSuggestion && question.field == field)
        #expect(question.kind == (kind == .task ? .owner : .unconfirmedPerson))
        #expect(question.names == [Self.suggestedName])
        #expect(card.fields.first { $0.id == field }?.isSuggested == true)
        #expect(try await rig.source.approve(key, revision: card.revision, shownAccountID: nil) == .needsYou)
        #expect(try await rig.source.openAsDraft(key, revision: card.revision, shownAccountID: nil) == .needsYou)
        expectNothingSent(connectors)

        // A change of something else answers nothing.
        let title = kind == .task ? ActionCardContent.title : subject
        let edited = try await rig.source.edit(key, field: title, value: .text("Offer two"))
        #expect(edited.state == .needsYou && edited.questions.map(\.isSuggestion) == [true])
        #expect(try await rig.source.approve(key, revision: edited.revision, shownAccountID: nil) == .needsYou)
        expectNothingSent(connectors)

        // The same value sent back confirms the person.
        let value = try #require(edited.fields.first { $0.id == field }).value
        let confirmed = try await rig.source.edit(key, field: field, value: value)
        #expect(confirmed.state == .ready && confirmed.questions.isEmpty)
        #expect(confirmed.fields.first { $0.id == field }?.isSuggested == false)
    }

    @Test func oneClickConfirmsASuggestedPersonWithOneAddressOfTheirOwn() async throws {
        let (rig, connectors, key) = try Self.suggestionRig()
        let card = try await rig.card(key)
        #expect(card.oneClickField?.id == to)
        let state = try await rig.source.approve(key, confirming: to, revision: card.revision, shownAccountID: "a")
        guard case .holding = state else {
            Issue.record("not held: \(state)")
            return
        }
        #expect(try await rig.card(key).questions.isEmpty)
        #expect(!connectors.forbidden.get().contains("execute"))
        try await rig.source.undo(key)
    }

    enum NoPersonClick: CaseIterable {
        case noAddress, anotherPerson, leftOut, task
    }

    @Test(arguments: NoPersonClick.allCases)
    func aSuggestionThatAsksMoreTakesNoOneClick(_ item: NoPersonClick) async throws {
        let (rig, _, key) = try Self.suggestionRig(
            item == .task ? .task : .mail, address: item == .noAddress ? nil : "jerzy@example.com",
            others: item == .anotherPerson ? [ActionPerson(name: "Ola", address: "ola@example.com")] : [],
            leftOut: item == .leftOut ? ["Zenon"] : nil)
        #expect(try await rig.card(key).oneClickField == nil)
    }

    /// A suggestion of a speaker who was joined into another is offered no more, and the card goes on asking.
    @Test func aSuggestionOfASpeakerWhoIsGoneIsNotOffered() async throws {
        let rig = try SourceRig(
            DrawOnlyConnectors(specs: [ActionFieldSpec(id: to, label: .verbatim("To"), type: .people)]))
        let gone = try #require(
            try rig.detect([
                rig.detected(
                    role: .self, readiness: .needsYou,
                    fields: [
                        StoredActionField(
                            id: to, type: .people,
                            value: .people([
                                ActionPerson(name: "Marek Testowy", speakerID: String(rig.marek))
                            ])),
                        StoredActionField(id: subject, type: .text, value: .text("Offer")),
                    ],
                    flags: {
                        var flags = ActionFlags(personUnconfirmed: true)
                        flags.suggestedPeople = ["Marek Testowy"]
                        return flags
                    }())
            ]).first)
        let notes = MeetingNoteSource(
            library: rig.rig.library, board: NotesBoard(), hub: rig.hub, regenerate: { _ in }, openNotesModel: {},
            changed: {})
        try await notes.mergeSpeakers(rig.note, speakerID: String(rig.marek), into: String(rig.anna))
        let card = try await rig.card(gone)
        #expect(card.fields.first { $0.id == to }?.value == .empty)
        #expect(card.state == .needsYou)
        #expect(card.questions.allSatisfy { !$0.isSuggestion && $0.names.isEmpty })
    }
}

// MARK: An hour Lintel only suggests (LIN-124)

extension MeetingActionSourceTests {
    /// The card the pipeline makes of an hour its clock did not read: one click takes the day and the hour at once.
    @Test func oneClickConfirmsASuggestedHourWithItsDay() async throws {
        let quote = "Wpisuję przegląd regału w piątek 11 30"
        let pipeline = PipelineFixtures.pipeline([(PipelineFixtures.marta, quote)])
        let answer = PipelineFixtures.answer([
            PipelineFixtures.action(
                "event", "google", quote, title: "Offer",
                ["date": "2026-12-11", "date_phrase": "w piątek", "time": "11:30", "time_phrase": "11 30"])
        ])
        let found = try #require(try pipeline.detect([answer]).actions.first)
        #expect(found.content.flags.suggestedTime == true)
        let connectors = DrawOnlyConnectors(specs: Self.timeSpecs, countdown: .seconds(5))
        let rig = try SourceRig(connectors)
        let when = ActionCardContent.when
        let fields = try [#require(found.content.fields.first { $0.id == when }), Self.subjectField()]
        let key = try #require(
            try rig.detect([
                rig.detected(
                    kind: .event, readiness: found.content.readiness, fields: fields, flags: found.content.flags)
            ]).first)

        let card = try await rig.card(key)
        let question = try #require(card.questions.first)
        #expect(card.questions.count == 1 && question.kind == .unconfirmedDate && question.isSuggestion)
        #expect(card.fields.first { $0.id == when }?.isSuggested == true)
        #expect(card.oneClickField?.id == when)
        #expect(try await rig.source.approve(key, revision: card.revision, shownAccountID: nil) == .needsYou)
        #expect(!connectors.forbidden.get().contains { ["execute", "hold", "openDraft"].contains($0) })

        let state = try await rig.source.approve(key, confirming: when, revision: card.revision, shownAccountID: nil)
        guard case .holding = state else {
            Issue.record("not held: \(state)")
            return
        }
        let after = try await rig.card(key)
        #expect(after.questions.isEmpty && after.fields.map(\.value) == card.fields.map(\.value))
        try await rig.source.undo(key)
    }
}

// MARK: - An event with nobody on it (LIN-124)

extension MeetingActionSourceTests {
    private static let guestSpecs =
        timeSpecs + [ActionFieldSpec(id: ActionCardContent.guests, label: .verbatim("Guests"), type: .people)]
    private static let olek = ActionPerson(name: "Olek Testowy", address: "olek@example.com")

    private func guestRig() throws -> SourceRig {
        try SourceRig(DrawOnlyConnectors(specs: Self.guestSpecs, countdown: .seconds(5)))
    }

    /// An event of the user's own; `found`: stored by a build that asks with whom.
    private func event(
        _ rig: SourceRig, guests: [ActionPerson] = [], asksDay: Bool = false, found: Bool = true,
        readiness: ActionReadiness = .ready, missedGuest: Bool = false
    ) throws -> ActionKey {
        var flags = ActionFlags(personUnconfirmed: missedGuest, unconfirmedDate: asksDay)
        flags.asksForGuests = found ? true : nil
        let hour = ActionTimeRange(
            start: Date(timeIntervalSince1970: 1_796_806_800), end: Date(timeIntervalSince1970: 1_796_810_400))
        let fields = [
            StoredActionField(id: ActionCardContent.when, type: .timeRange, value: .timeRange(hour)),
            Self.subjectField(),
            StoredActionField(id: ActionCardContent.guests, type: .people, value: .people(guests)),
        ]
        let action = rig.detected(
            role: .self, kind: .event, readiness: asksDay ? .needsYou : readiness, fields: fields, flags: flags)
        return try #require(try rig.detect([action]).first)
    }

    private static let whom = ActionQuestion(kind: .emptyGuestList, field: ActionCardContent.guests)

    @Test func anEventWithNobodyOnItAsksWhoItIsWith() async throws {
        let rig = try guestRig()
        let key = try event(rig)
        let card = try await rig.card(key)
        #expect(card.state == .needsYou)
        #expect(card.questions == [Self.whom])
        #expect(!card.hasNoGuestsAnswer && card.oneClickField == nil)
        // Asked on every read and never written, and it waits like every card that asks.
        #expect(try rig.store.action(uuid: key.id)?.state == .ready)
        #expect(await rig.source.waitingCount() == 1)
        #expect(try await rig.source.inbox(after: nil, limit: 10).map(\.state) == [.needsYou])
    }

    @Test(arguments: [false, true])
    func noWayOfApprovingAnswersWhoItIsWith(asksDay: Bool) async throws {
        let rig = try guestRig()
        let key = try event(rig, asksDay: asksDay)
        let card = try await rig.card(key)
        #expect(card.oneClickField == nil)
        let (source, revision) = (rig.source, card.revision)
        #expect(try await source.approve(key, revision: revision, shownAccountID: nil) == .needsYou)
        #expect(try await source.openAsDraft(key, revision: revision, shownAccountID: nil) == .needsYou)
        for field in [ActionCardContent.guests, ActionCardContent.when] {
            let state = try await source.approve(key, confirming: field, revision: revision, shownAccountID: nil)
            #expect(state == .needsYou)
        }
        #expect(try await source.sendToAutomation(key, webhook: "w", revision: revision) == .needsYou)
        #expect(sends(rig).isEmpty)
        #expect(try rig.store.action(uuid: key.id)?.startedAt == nil)
    }

    @Test func noGuestsAnswersThatQuestionOnly() async throws {
        let rig = try guestRig()
        let key = try event(rig, asksDay: true)
        let asked = try await rig.card(key)
        #expect(asked.questions.map(\.kind) == [.emptyGuestList, .unconfirmedDate])

        let answered = try await rig.source.answerNoGuests(key, true)
        #expect(answered.questions.map(\.kind) == [.unconfirmedDate])
        #expect(answered.hasNoGuestsAnswer && answered.state == .needsYou && !answered.isEdited)
        #expect(answered.fields == asked.fields && answered.revision != asked.revision)
        #expect(sends(rig).isEmpty)

        let when = try #require(answered.fields.first { $0.id == ActionCardContent.when })
        let ready = try await rig.source.edit(key, field: when.id, value: when.value)
        #expect(ready.state == .ready && ready.questions.isEmpty && ready.hasNoGuestsAnswer)
    }

    /// A row may wait for something no field shows. The answer takes that off only where it was a person.
    @Test(arguments: [false, true])
    func noGuestsTakesOffNoOtherDoubt(missedGuest: Bool) async throws {
        let rig = try guestRig()
        let key = try event(rig, readiness: .needsYou, missedGuest: missedGuest)
        #expect(try await rig.card(key).questions.map(\.kind) == [.emptyGuestList])
        let answered = try await rig.source.answerNoGuests(key, true)
        #expect(answered.questions.isEmpty && answered.hasNoGuestsAnswer)
        #expect(answered.state == (missedGuest ? .ready : .needsYou))
        #expect(try rig.store.action(uuid: key.id)?.state == (missedGuest ? .ready : .needsYou))
    }

    @Test func theAnswerOfNoGuestsIsKeptOnTheCard() async throws {
        let rig = try guestRig()
        let key = try event(rig)
        let asked = try await rig.card(key)
        let answered = try await rig.source.answerNoGuests(key, true)
        #expect(answered.state == .ready && answered.questions.isEmpty)
        #expect(try rig.store.action(uuid: key.id)?.flags.noGuests == true)
        #expect(try await rig.card(key) == answered)
        // A click made on the card while it asked sends nothing; one made after goes like any other.
        #expect(try await rig.source.approve(key, revision: asked.revision, shownAccountID: nil) == .ready)
        #expect(sends(rig).isEmpty)
        let state = try await rig.source.approve(key, revision: answered.revision, shownAccountID: nil)
        guard case .holding = state else {
            Issue.record("not held: \(state)")
            return
        }
        // Past asking: nothing is asked and nothing offers to take the answer back.
        let held = try await rig.card(key)
        #expect(held.questions.isEmpty && !held.hasNoGuestsAnswer)
        try await rig.source.undo(key)
    }

    @Test func takingTheAnswerBackAsksAgain() async throws {
        let rig = try guestRig()
        let key = try event(rig)
        await #expect(throws: MeetingActionSourceError.unavailable) {
            try await rig.source.answerNoGuests(key, false)
        }
        try await rig.source.answerNoGuests(key, true)
        let again = try await rig.source.answerNoGuests(key, false)
        #expect(again.questions == [Self.whom] && again.state == .needsYou && !again.hasNoGuestsAnswer)
        #expect(try rig.store.action(uuid: key.id)?.flags.noGuests == nil)
    }

    @Test(arguments: [false, true])
    func aGuestStandsAndRemovingTheLastOneAsksAgain(afterNoGuests: Bool) async throws {
        let rig = try guestRig()
        let key = try event(rig)
        if afterNoGuests { try await rig.source.answerNoGuests(key, true) }
        let guests = ActionCardContent.guests
        let invited = try await rig.source.edit(key, field: guests, value: .people([Self.olek]))
        #expect(invited.questions.isEmpty && invited.state == .ready && !invited.hasNoGuestsAnswer)
        #expect(try rig.store.action(uuid: key.id)?.flags.noGuests == nil)

        let emptied = try await rig.source.edit(key, field: guests, value: .people([]))
        #expect(emptied.questions == [Self.whom] && emptied.state == .needsYou && !emptied.hasNoGuestsAnswer)
        let state = try await rig.source.approve(key, revision: emptied.revision, shownAccountID: nil)
        #expect(state == .needsYou)
        #expect(sends(rig).isEmpty)
    }

    /// Only a card found by a build that asks: one stored before, and one with a guest, ask nothing and take no answer.
    @Test(arguments: [false, true])
    func otherEventsDoNotAsk(found: Bool) async throws {
        let rig = try guestRig()
        let key = try event(rig, guests: found ? [Self.olek] : [], found: found)
        let card = try await rig.card(key)
        #expect(card.questions.isEmpty && card.state == .ready && !card.hasNoGuestsAnswer)
        await #expect(throws: MeetingActionSourceError.unavailable) {
            try await rig.source.answerNoGuests(key, true)
        }
    }
}

/// A voice is called otherwise after its card was found, while the card's quote still has the old name ("Marek,
/// weźmiesz to?" on a card that is now for Tomek): the card asks whether the list is right.
@MainActor
@Suite struct ActionCardsRenamedInQuoteTests {
    struct Case: Sendable, CustomTestStringConvertible {
        var kind: ActionKind
        var field: String
        var connector: String
        /// The app sends to addresses, so a person without one is asked about for that too.
        var sends = false
        var testDescription: String { "\(kind) \(field) \(connector)" }
    }

    nonisolated static let cases = [
        Case(kind: .task, field: "assignee", connector: "linear"),
        Case(kind: .event, field: "guests", connector: "calendar.mac"),
        Case(kind: .event, field: "guests", connector: "google", sends: true),
        Case(kind: .mail, field: "to", connector: "mail.draft"),
        Case(kind: .mail, field: "to", connector: "google", sends: true),
        Case(kind: .mail, field: "cc", connector: "google", sends: true),
        Case(kind: .message, field: "to", connector: "slack"),
    ]

    struct Names: Sendable, CustomTestStringConvertible {
        var old: String
        var quote: String
        var new: String
        var testDescription: String { "\(quote) → \(new)" }
    }

    nonisolated static let names = [
        Names(old: "Marek Testowy", quote: "Marek, weźmiesz to?", new: "Tomek"),
        Names(old: "Marek Testowy", quote: "Wyślij to Markowi.", new: "Tomek"),
        Names(old: "Marek Testowy", quote: "Poproś o to Marka.", new: "Tomek Nowak"),
        Names(old: "Mark Testing", quote: "Mark, can you take this?", new: "Tom"),
        Names(old: "Mark Testing", quote: "Let's send it to Mark's team.", new: "Tom"),
        Names(old: "Marek Testowy", quote: "Marek, weźmiesz to?", new: "Mówca 2"),
        Names(old: "Marek Testowy", quote: "Marek, weźmiesz to?", new: "Ja"),
        Names(old: "Kacper Testowy", quote: "Kacprze, weźmiesz to?", new: "Tomek"),
        Names(old: "Aleksander Testowy", quote: "Wyślij to do Aleksandra.", new: "Tomek"),
    ]

    private func notes(_ rig: SourceRig) -> MeetingNoteSource {
        MeetingNoteSource(
            library: rig.rig.library, board: NotesBoard(), hub: rig.hub, regenerate: { _ in }, openNotesModel: {},
            changed: {})
    }

    private func rig(countdown: Duration? = nil) throws -> SourceRig {
        let specs = ["assignee", "guests", "to", "cc"].map {
            ActionFieldSpec(id: ActionFieldID(rawValue: $0), label: .verbatim($0), type: .people)
        }
        return try SourceRig(DrawOnlyConnectors(specs: specs, countdown: countdown))
    }

    private func rename(_ rig: SourceRig, _ speaker: Int64, to name: String) async throws {
        try await notes(rig).renameSpeaker(rig.note, speakerID: String(speaker), to: name)
    }

    private func person(_ name: String, _ speaker: Int64, address: String? = nil) -> ActionPerson {
        ActionPerson(name: name, address: address, speakerID: String(speaker))
    }

    private let quote = "Marek, weźmiesz to?"

    private func detect(
        _ rig: SourceRig, _ item: Case, _ people: [ActionPerson], quote: String? = nil,
        flags: ActionFlags = ActionFlags(), readiness: ActionReadiness = .ready, role: ActionSpeaker.Role = .other
    ) throws -> ActionKey {
        let field = StoredActionField(id: ActionFieldID(rawValue: item.field), type: .people, value: .people(people))
        let found = rig.detected(
            role: role, kind: item.kind, readiness: readiness, fields: [field], flags: flags,
            connector: item.connector, quote: quote ?? self.quote)
        return try #require(try rig.detect([found]).first)
    }

    /// The card for the voice "Marek Testowy", whose quote calls that voice by name.
    private func marek(_ rig: SourceRig, _ item: Case) throws -> ActionKey {
        try detect(rig, item, [person("Marek Testowy", rig.marek)])
    }

    private func people(_ card: ActionItem) -> [ActionPerson] {
        card.fields.flatMap { field -> [ActionPerson] in
            if case .people(let people) = field.value { people } else { [] }
        }
    }

    private func asks(_ field: String, _ names: [String]) -> ActionQuestion {
        ActionQuestion(
            kind: .unconfirmedPerson, field: ActionFieldID(rawValue: field), names: names, isSuggestion: true)
    }

    private func lacks(_ field: String, _ names: [String]) -> ActionQuestion {
        ActionQuestion(kind: .missingAddress, field: ActionFieldID(rawValue: field), names: names)
    }

    private func asksName(_ card: ActionItem) -> Bool {
        card.questions.contains { $0.kind == .unconfirmedPerson && $0.isSuggestion }
    }

    /// "Looks Right": the list goes back as the card shows it.
    @discardableResult
    private func looksRight(_ rig: SourceRig, _ key: ActionKey, _ field: String) async throws -> ActionItem {
        let id = ActionFieldID(rawValue: field)
        let shown = try #require(try await rig.card(key).fields.first { $0.id == id })
        return try await rig.source.edit(key, field: id, value: shown.value)
    }

    private func set(_ rig: SourceRig, _ key: ActionKey, _ field: String, _ people: [ActionPerson]) async throws
        -> ActionItem
    {
        try await rig.source.edit(key, field: ActionFieldID(rawValue: field), value: .people(people))
    }

    private func restart(_ rig: SourceRig) {
        rig.rig.library.close()
        rig.rig.library.open()
    }

    // MARK: It asks

    @Test(arguments: cases, names) func aNewNameOfAVoiceTheQuoteCallsAsks(_ item: Case, _ names: Names) async throws {
        let rig = try rig()
        let speaker = try rig.store.insertSpeaker(
            meetingID: rig.meeting, label: names.old, isSelf: false, channel: .system)
        let key = try detect(rig, item, [person(names.old, speaker)], quote: names.quote)
        let before = try await rig.card(key)
        #expect(before.questions == (item.sends ? [lacks(item.field, [names.old])] : []))
        try await rename(rig, speaker, to: names.new)
        let after = try await rig.card(key)
        #expect(after.state == .needsYou && people(after).map(\.name) == [names.new])
        #expect(
            after.questions
                == [asks(item.field, [names.new])] + (item.sends ? [lacks(item.field, [names.new])] : []))
        #expect(after.revision != before.revision)
        // The tab, the list and Start read the same card, and no click made before or after sends anything.
        let inbox = try await rig.source.inbox(after: nil, limit: 10)
        #expect(inbox.map(\.state) == [.needsYou] && inbox.first?.questions == after.questions)
        for revision in [before.revision, after.revision] {
            _ = try await rig.source.approve(key, revision: revision, shownAccountID: nil)
            _ = try? await rig.source.openAsDraft(key, revision: revision, shownAccountID: nil)
        }
        #expect(sends(rig).isEmpty)
        // Nothing of the question is on the row, and the old name takes it away.
        #expect(try rig.store.action(uuid: key.id)?.state == .ready)
        restart(rig)
        #expect(try await rig.card(key).questions == after.questions)
        try await rename(rig, speaker, to: names.old)
        let back = try await rig.card(key)
        #expect(back.questions == before.questions && back.state == before.state && back.revision == before.revision)
    }

    /// Recognizing the names again ("Regenerate") renames a voice without the user.
    @Test(arguments: cases) func aNameRecognizedAgainAsksToo(_ item: Case) async throws {
        let rig = try rig()
        let speaker = try rig.store.insertSpeaker(
            meetingID: rig.meeting, label: "Mówca 3", isSelf: false, channel: .system)
        func recognize(_ name: String) throws {
            let update = MeetingsStore.SpeakerNameUpdate(
                speakerID: speaker, label: name, source: .transcript, status: .applied)
            #expect(try rig.store.saveSpeakerNames([update], evidence: [], meetingID: rig.meeting) == [speaker])
        }
        try recognize("Marek")
        let key = try detect(rig, item, [person("Marek", speaker)])
        #expect(!asksName(try await rig.card(key)))
        try recognize("Tomek")
        let card = try await rig.card(key)
        #expect(card.state == .needsYou && card.questions.first == asks(item.field, ["Tomek"]))
        // The answer was about Tomek: the next name asks again, the name answered for and the quote's do not.
        #expect(!asksName(try await looksRight(rig, key, item.field)))
        try recognize("Anna")
        restart(rig)
        let again = try await rig.card(key)
        #expect(again.state == .needsYou && again.questions.first == asks(item.field, ["Anna"]))
        for name in ["Tomek", "Marek"] {
            try recognize(name)
            #expect(!asksName(try await rig.card(key)))
        }
    }

    /// The user's own voice under a name, like any other; only "Ja", found under "Your name", is left alone.
    @Test func theUsersNamedVoiceAsksWhenItIsRenamed() async throws {
        let rig = try rig()
        let me = try rig.store.insertSpeaker(meetingID: rig.meeting, label: "Marek", isSelf: true, channel: .mic)
        let key = try detect(rig, Self.cases[1], [person("Marek", me)])
        try await rename(rig, me, to: "Tomek")
        #expect(try await rig.card(key).questions == [asks("guests", ["Tomek"])])
    }

    @Test func theUsersVoiceFoundUnderYourNameAsksNothing() async throws {
        let rig = try rig()
        let me = try rig.store.insertSpeaker(meetingID: rig.meeting, label: "Ja", isSelf: true, channel: .mic)
        let key = try detect(rig, Self.cases[1], [person("Marek Testowy", me)])
        let card = try await rig.card(key)
        #expect(card.state == .ready && card.questions.isEmpty)
    }

    // MARK: It does not ask

    nonisolated static let unasked = [
        Names(old: "Mówca 3", quote: "Mówca 3, weźmiesz to?", new: "Tomek"),
        Names(old: "Mówca 3", quote: "Ja to zrobię.", new: "Marek"),
        Names(old: "Marek Testowy", quote: "Marek, weźmiesz to?", new: "marek testowy"),
        Names(old: "Marek Testowy", quote: "Marek, weźmiesz to?", new: "Testowy Marek"),
        Names(old: "Marek", quote: "Marku, weźmiesz to?", new: "Marek Nowak"),
        Names(old: "Marek Testowy", quote: "Ja to zrobię.", new: "Tomek"),
        Names(old: "Ala", quote: "Dobrze, ale to zrobię.", new: "Tomek"),
        Names(old: "Anna Testowa", quote: "Ann, can you take this?", new: "Ann"),
        Names(old: "Antoni Testowy", quote: "To jest antonim tego słowa.", new: "Tomek"),
    ]

    /// Her name reads like a case of "Aleksander": a voice that was never renamed is asked nothing about it, also when
    /// another voice is.
    @Test func aVoiceCalledAleksandraAndNeverRenamedIsAskedNothing() async throws {
        let rig = try rig()
        let speaker = try rig.store.insertSpeaker(
            meetingID: rig.meeting, label: "Aleksandra", isSelf: false, channel: .system)
        let key = try detect(
            rig, Self.cases[0], [person("Aleksandra", speaker)], quote: "Aleksandra, weźmiesz to?")
        try await rename(rig, rig.anna, to: "Ola")
        let card = try await rig.card(key)
        #expect(card.state == .ready && card.questions.isEmpty)
    }

    @Test(arguments: unasked) func thoseNamesAskNothing(_ names: Names) async throws {
        let rig = try rig()
        let speaker = try rig.store.insertSpeaker(
            meetingID: rig.meeting, label: names.old, isSelf: false, channel: .system)
        let key = try detect(rig, Self.cases[0], [person(names.old, speaker)], quote: names.quote)
        try await rename(rig, speaker, to: names.new)
        let card = try await rig.card(key)
        #expect(card.state == .ready && card.questions.isEmpty)
    }

    /// Only the voice that was renamed is asked about, by its own old name.
    @Test func anotherPersonsNameInTheQuoteAsksNothingAboutTheRenamedOne() async throws {
        let rig = try rig()
        let item = Self.cases[6]
        let key = try detect(
            rig, item, [person("Marek Testowy", rig.marek), person("Anna Testowa", rig.anna)],
            quote: "Marku, wyślij to.")
        try await rename(rig, rig.anna, to: "Ola")
        #expect(try await rig.card(key).questions.isEmpty)
        try await rename(rig, rig.marek, to: "Tomek")
        #expect(try await rig.card(key).questions == [asks("to", ["Tomek"])])
    }

    // MARK: What the user chose or confirmed

    /// Nobody was found under a name for the person the user picked: the name they picked is the one the quote has.
    @Test func aPersonTheUserPickedIsAskedAboutUnderANewNameOnly() async throws {
        let rig = try rig()
        let item = Self.cases[0]
        let key = try detect(rig, item, [], flags: ActionFlags(ownerUnknown: true), readiness: .needsYou)
        _ = try await set(rig, key, "assignee", [person("Marek Testowy", rig.marek)])
        for name in ["marek testowy", "Marek Testowy Nowak"] {
            try await rename(rig, rig.marek, to: name)
            #expect(try await rig.card(key).questions.isEmpty)
        }
        try await rename(rig, rig.marek, to: "Tomek")
        let card = try await rig.card(key)
        #expect(card.state == .needsYou && card.questions == [asks("assignee", ["Tomek"])])
        try await rename(rig, rig.marek, to: "Marek Testowy")
        #expect(try await rig.card(key).state == .ready)
    }

    /// Taken off and put on again, the person is the user's own choice.
    @Test func aPersonTheUserPutBackIsAskedAboutUnderANewName() async throws {
        let rig = try rig()
        let key = try marek(rig, Self.cases[0])
        _ = try await set(rig, key, "assignee", [])
        _ = try await set(rig, key, "assignee", [person("Marek Testowy", rig.marek)])
        #expect(
            try rig.store.action(uuid: key.id)?.flags.confirmedVoices == ["assignee/\(rig.marek)/marek testowy"])
        try await rename(rig, rig.marek, to: "Tomek")
        #expect(try await rig.card(key).questions == [asks("assignee", ["Tomek"])])
    }

    @Test func aListConfirmedUnderTheOldNameAsksAboutANewOne() async throws {
        let rig = try rig()
        let key = try detect(
            rig, Self.cases[6], [person("Marek Testowy", rig.marek)],
            flags: ActionFlags(personUnconfirmed: true), readiness: .needsYou)
        try await looksRight(rig, key, "to")
        #expect(try await rig.card(key).questions.isEmpty)
        try await rename(rig, rig.marek, to: "Tomek")
        #expect(try await rig.card(key).questions == [asks("to", ["Tomek"])])
    }

    @Test(arguments: cases) func looksRightAnswersForTheNameItShowed(_ item: Case) async throws {
        let rig = try rig()
        let key = try marek(rig, item)
        try await rename(rig, rig.marek, to: "Tomek")
        let answered = try await looksRight(rig, key, item.field)
        #expect(!asksName(answered))
        #expect(answered.state == (item.sends ? .needsYou : .ready))
        for name in ["tomek", "Tomek Nowak", "Nowak Tomek", "Marek Testowy", "Tomek"] {
            try await rename(rig, rig.marek, to: name)
            #expect(!asksName(try await rig.card(key)))
        }
        restart(rig)
        #expect(!asksName(try await rig.card(key)))
        // Answered again, the voice is kept once.
        try await looksRight(rig, key, item.field)
        #expect(
            try rig.store.action(uuid: key.id)?.flags.confirmedVoices == ["\(item.field)/\(rig.marek)/tomek"])
        // Another search of the same meeting stores its own cards and leaves this one and its answer.
        try rig.store.write {
            try $0.execute(sql: "UPDATE meeting SET actions_status = 'failed' WHERE id = ?", arguments: [rig.meeting])
        }
        _ = try marek(rig, item)
        #expect(!asksName(try await rig.card(key)))
        // Another name was never answered for, and the next answer leaves the first one standing.
        try await rename(rig, rig.marek, to: "Anna")
        restart(rig)
        let anna = try await rig.card(key)
        #expect(anna.state == .needsYou && anna.questions.first == asks(item.field, ["Anna"]))
        _ = try await rig.source.approve(key, revision: anna.revision, shownAccountID: nil)
        #expect(sends(rig).isEmpty)
        try await looksRight(rig, key, item.field)
        for name in ["Tomek", "Anna"] {
            try await rename(rig, rig.marek, to: name)
            #expect(!asksName(try await rig.card(key)))
        }
    }

    /// A surname added since the answer is the same name; one taken off is not, and a name of no words is its own.
    @Test func theNameAnsweredForIsComparedByItsWords() async throws {
        let rig = try rig()
        let key = try marek(rig, Self.cases[0])
        for (name, then) in [("Tomek Nowak", "Tomek"), ("Pani", "Anna")] {
            try await rename(rig, rig.marek, to: name)
            #expect(!asksName(try await looksRight(rig, key, "assignee")))
            try await rename(rig, rig.marek, to: then)
            #expect(try await rig.card(key).questions == [asks("assignee", [then])])
        }
        try await rename(rig, rig.marek, to: "Pani")
        #expect(try await rig.card(key).questions.isEmpty)
    }

    @Test(arguments: cases) func anotherPersonEndsTheQuestion(_ item: Case) async throws {
        let rig = try rig()
        let key = try marek(rig, item)
        try await rename(rig, rig.marek, to: "Tomek")
        let changed = try await set(rig, key, item.field, [person("Anna Testowa", rig.anna)])
        #expect(!asksName(changed))
        restart(rig)
        try await rename(rig, rig.marek, to: "Marek Testowy")
        try await rename(rig, rig.marek, to: "Tomek")
        #expect(!asksName(try await rig.card(key)))
    }

    /// A voice the user put on a second list is asked about there by the name they put; on a card changed before
    /// answers were kept, only the list it was found on asks.
    @Test func aListIsAskedAboutByWhatWasFoundOrPutThere() async throws {
        let rig = try rig()
        let marek = person("Marek Testowy", rig.marek)
        let fields = ["to", "cc"].map {
            StoredActionField(
                id: ActionFieldID(rawValue: $0), type: .people, value: .people($0 == "to" ? [marek] : []))
        }
        let found = rig.detected(kind: .message, fields: fields, connector: "slack", quote: quote)
        let key = try #require(try rig.detect([found]).first)
        _ = try await set(rig, key, "cc", [marek])
        try await rename(rig, rig.marek, to: "Tomek")
        #expect(try await rig.card(key).questions == [asks("to", ["Tomek"]), asks("cc", ["Tomek"])])
        try await rename(rig, rig.marek, to: "Marek Testowy")
        try rig.force(key, "flags_json = json_remove(flags_json, '$.confirmedVoices')")
        try await rename(rig, rig.marek, to: "Tomek")
        #expect(try await rig.card(key).questions == [asks("to", ["Tomek"])])
    }

    // MARK: A rename between the card on screen and the click

    /// Renames the voice while the next change of a card is being made: after the card was on screen, before the write.
    private func renameBeforeTheWrite(_ rig: SourceRig, _ speaker: Int64, to name: String) {
        let source = notes(rig)
        let note = rig.note
        let call = rig.connectors.specCalls + 1
        rig.connectors.interruption.update {
            $0 = (call, { _ = try? await source.renameSpeaker(note, speakerID: String(speaker), to: name) })
        }
    }

    @Test func aPickIsKeptForTheNameOnScreen() async throws {
        let rig = try rig()
        let key = try detect(rig, Self.cases[0], [], flags: ActionFlags(ownerUnknown: true), readiness: .needsYou)
        let shown = try await rig.card(key)
        let picked = try #require(shown.questions.first?.candidates.first { $0.id == String(rig.marek) })
        #expect(picked.name == "Marek Testowy")
        renameBeforeTheWrite(rig, rig.marek, to: "Tomek")
        let after = try await set(rig, key, "assignee", [ActionPerson(name: picked.name, speakerID: picked.id)])
        #expect(after.state == .needsYou && after.questions == [asks("assignee", ["Tomek"])])
        #expect(
            try rig.store.action(uuid: key.id)?.flags.confirmedVoices == ["assignee/\(rig.marek)/marek testowy"])
    }

    @Test func aTypedAddressIsKeptForTheNameOnScreen() async throws {
        let rig = try rig()
        let key = try detect(
            rig, Self.cases[4], [person("Marek Testowy", rig.marek, address: "marek@example.com")])
        try await rename(rig, rig.marek, to: "Tomek")
        #expect(try await rig.card(key).questions == [lacks("to", ["Tomek"])])
        renameBeforeTheWrite(rig, rig.marek, to: "Anna")
        let after = try await set(rig, key, "to", [person("Tomek", rig.marek, address: "tomek@example.com")])
        #expect(after.state == .needsYou && after.questions == [lacks("to", ["Anna"])])
        #expect(try rig.store.action(uuid: key.id)?.flags.confirmedVoices == ["to/\(rig.marek)/tomek"])
        // The answer was about Tomek.
        try await rename(rig, rig.marek, to: "Tomek")
        let back = try await rig.card(key)
        #expect(back.state == .ready && back.questions.isEmpty)
    }

    @Test func aListSaidRightIsNotKeptForANameNobodySaw() async throws {
        let rig = try rig()
        let key = try marek(rig, Self.cases[6])
        try await rename(rig, rig.marek, to: "Tomek")
        renameBeforeTheWrite(rig, rig.marek, to: "Anna")
        let after = try await looksRight(rig, key, "to")
        #expect(after.state == .needsYou && after.questions == [asks("to", ["Anna"])])
        #expect(try rig.store.action(uuid: key.id)?.flags.confirmedVoices == nil)
    }

    // MARK: The text beside the list

    @Test func aConfirmedListLeavesTheTextAskedAbout() async throws {
        let rig = try rig()
        let body = "Marek przygotuje raport."
        let fields = [
            StoredActionField(id: ActionCardContent.assignee, type: .people, value: .people([])),
            StoredActionField(id: ActionCardContent.description, type: .longText, value: .longText(body)),
        ]
        let found = rig.detected(
            kind: .task, readiness: .needsYou, fields: fields, flags: ActionFlags(ownerUnknown: true),
            connector: "linear", quote: quote)
        let key = try #require(try rig.detect([found]).first)
        _ = try await set(rig, key, "assignee", [person("Marek Testowy", rig.marek)])
        try await rename(rig, rig.marek, to: "Tomek")
        let text = ActionQuestion(kind: .outdatedName, field: ActionCardContent.description, names: ["Marek"])
        #expect(try await rig.card(key).questions == [asks("assignee", ["Tomek"]), text])
        let listed = try await looksRight(rig, key, "assignee")
        #expect(listed.state == .needsYou && listed.questions == [text])
        restart(rig)
        #expect(try await rig.card(key).questions == [text])
        let right = try await rig.source.edit(key, field: ActionCardContent.description, value: .longText(body))
        #expect(right.state == .ready && right.questions.isEmpty)
        // The voice no longer on the card was still called so.
        try await rename(rig, rig.marek, to: "Ola")
        #expect(try await rig.card(key).questions.contains(text))
        _ = try await set(rig, key, "assignee", [person("Anna Testowa", rig.anna)])
        #expect(try await rig.card(key).questions == [text])
    }

    // MARK: A suggestion whose speaker is gone

    @Test func oneClickAnswersAListWithASuggestionWhoIsGone() async throws {
        let rig = try rig()
        let ola = try rig.store.insertSpeaker(meetingID: rig.meeting, label: "Ola", isSelf: false, channel: .system)
        var flags = ActionFlags(personUnconfirmed: true)
        flags.suggestedPeople = ["Ola"]
        let key = try detect(
            rig, Self.cases[6], [person("Marek Testowy", rig.marek), person("Ola", ola)], flags: flags,
            readiness: .needsYou)
        try await notes(rig).mergeSpeakers(rig.note, speakerID: String(ola), into: String(rig.anna))
        try await rename(rig, rig.marek, to: "Tomek")
        #expect(people(try await rig.card(key)).map(\.name) == ["Tomek"])
        let answered = try await looksRight(rig, key, "to")
        #expect(answered.state == .ready && answered.questions.isEmpty)
    }

    // MARK: It does not go by itself

    @Test func nothingElseTheUserDoesTakesTheQuestionAway() async throws {
        let rig = try rig()
        let item = Self.cases[6]
        let key = try detect(
            rig, item, [person("Marek Testowy", rig.marek)], readiness: .needsYou, role: .unsure)
        try await rename(rig, rig.marek, to: "Tomek")
        let tomek = asks("to", ["Tomek"])
        let asked = try await rig.card(key)
        #expect(asked.questions.contains(tomek))
        // Who said the words is another question.
        let owner = try #require(asked.speaker?.candidates.first?.id)
        #expect(try await rig.source.chooseOwner(key, owner).questions.contains(tomek))
        // Somebody else added to the list, and taken off again.
        let both = [person("Tomek", rig.marek), person("Anna Testowa", rig.anna)]
        #expect(try await set(rig, key, "to", both).questions.contains(tomek))
        let one = try await set(rig, key, "to", [person("Tomek", rig.marek)])
        #expect(one.questions == [tomek] && one.state == .needsYou)
        try await rename(rig, rig.anna, to: "Ola")
        restart(rig)
        #expect(try await rig.card(key).questions == [tomek])
        let answered = try await looksRight(rig, key, "to")
        #expect(answered.state == .ready && answered.questions.isEmpty)
    }

    @Test func theCheckOfTheModelLeavesTheQuestion() async throws {
        let rig = try rig()
        let field = StoredActionField(
            id: ActionCardContent.to, type: .people, value: .people([person("Marek Testowy", rig.marek)]))
        let found = rig.detected(kind: .message, fields: [field], connector: "slack", quote: quote)
        let key = try #require(try rig.detect([found], writer: "thisMac:m").first)
        try await rename(rig, rig.marek, to: "Tomek")
        let checked = try await rig.source.confirmChecked(key)
        #expect(checked.questions == [asks("to", ["Tomek"])] && checked.state == .needsYou)
    }

    // MARK: A mail asks for the person and for the address

    @Test(arguments: ["to", "cc"]) func anAddressDoesNotAnswerWhoThePersonIs(_ field: String) async throws {
        let rig = try rig()
        let item = Case(kind: .mail, field: field, connector: "google", sends: true)
        let ola = ActionPerson(name: "Ola")
        let key = try detect(rig, item, [person("Marek Testowy", rig.marek), ola])
        try await rename(rig, rig.marek, to: "Tomek")
        let typedOla = ActionPerson(name: "Ola", address: "ola@example.com")
        let first = try await set(rig, key, field, [person("Tomek", rig.marek), typedOla])
        #expect(first.questions == [asks(field, ["Tomek"]), lacks(field, ["Tomek"])])
        let typedTomek = person("Tomek", rig.marek, address: "tomek@example.com")
        let second = try await set(rig, key, field, [typedTomek, typedOla])
        #expect(second.questions == [asks(field, ["Tomek"])] && second.state == .needsYou)
        _ = try await rig.source.approve(key, revision: second.revision, shownAccountID: nil)
        #expect(sends(rig).isEmpty)
        let answered = try await looksRight(rig, key, field)
        #expect(answered.state == .ready && answered.questions.isEmpty)
        #expect(people(answered).map(\.address) == ["tomek@example.com", "ola@example.com"])
    }

    @Test func looksRightLeavesTheAddressAskedFor() async throws {
        let rig = try rig()
        let key = try marek(rig, Self.cases[4])
        try await rename(rig, rig.marek, to: "Tomek")
        let answered = try await looksRight(rig, key, "to")
        #expect(answered.questions == [lacks("to", ["Tomek"])] && answered.state == .needsYou)
    }

    /// A card whose one question is about the person is confirmed by the button that sends it.
    @Test func theOneClickOfTheCardAnswersAndSends() async throws {
        let rig = try rig()
        let key = try marek(rig, Self.cases[4])
        try await rename(rig, rig.marek, to: "Tomek")
        let typed = person("Tomek", rig.marek, address: "tomek@example.com")
        let card = try await set(rig, key, "to", [typed])
        #expect(card.oneClickField?.id == ActionCardContent.to)
        let state = try await rig.source.approve(
            key, confirming: ActionCardContent.to, revision: card.revision, shownAccountID: nil)
        await rig.runs.settleCalls()
        #expect(state != .needsYou && sends(rig).contains("execute"))
    }

    // MARK: A person with an address

    /// The address was taken for the old name: that question stands alone, and the new address answers it.
    @Test(arguments: [Self.cases[1], Self.cases[4]]) func aNewAddressForTheNewNameEndsIt(_ item: Case) async throws {
        let rig = try rig()
        let key = try detect(rig, item, [person("Marek Testowy", rig.marek, address: "marek@example.com")])
        try await rename(rig, rig.marek, to: "Tomek")
        let card = try await rig.card(key)
        #expect(card.questions == [lacks(item.field, ["Tomek"])])
        let typed = person("Tomek", rig.marek, address: "tomek@example.com")
        let answered = try await set(rig, key, item.field, [typed])
        #expect(answered.state == .ready && answered.questions.isEmpty)
        restart(rig)
        #expect(try await rig.card(key).questions.isEmpty)
    }

    /// Somebody else added to the list gives the renamed person no address: the card goes on asking who it is.
    @Test func aChangeThatGivesNoAddressLeavesThePersonAskedAbout() async throws {
        let rig = try rig()
        let key = try detect(
            rig, Self.cases[0], [person("Marek Testowy", rig.marek, address: "marek@example.com")])
        try await rename(rig, rig.marek, to: "Tomek")
        let changed = try await set(
            rig, key, "assignee", [person("Tomek", rig.marek), person("Anna Testowa", rig.anna)])
        #expect(changed.state == .needsYou && changed.questions == [asks("assignee", ["Tomek"])])
    }

    // MARK: Beside other questions about the same list

    @Test func aListThatAlreadyAsksToBeCheckedSaysItOnce() async throws {
        let rig = try rig()
        var flags = ActionFlags(personUnconfirmed: true)
        flags.suggestedPeople = ["Anna Testowa"]
        let key = try detect(
            rig, Self.cases[6], [person("Marek Testowy", rig.marek), person("Anna Testowa", rig.anna)],
            flags: flags, readiness: .needsYou)
        try await rename(rig, rig.marek, to: "Tomek")
        #expect(try await rig.card(key).questions == [asks("to", ["Anna Testowa", "Tomek"])])
    }

    @Test func whatWasLeftOutAndWhoIsGoneStayTheirOwnQuestions() async throws {
        let rig = try rig()
        let ola = try rig.store.insertSpeaker(meetingID: rig.meeting, label: "Ola", isSelf: false, channel: .system)
        let key = try detect(
            rig, Self.cases[6], [person("Marek Testowy", rig.marek), person("Ola", ola)],
            flags: ActionFlags(personUnconfirmed: true), readiness: .needsYou)
        try await rename(rig, rig.marek, to: "Tomek")
        try await notes(rig).mergeSpeakers(rig.note, speakerID: String(ola), into: String(rig.anna))
        let questions = try await rig.card(key).questions
        #expect(questions.map(\.kind) == [.unconfirmedPerson, .unconfirmedPerson, .unconfirmedPerson])
        #expect(questions.map(\.names) == [[], ["Ola"], ["Tomek"]])
    }

    // MARK: A card past approval

    @Test func aFailedCardAsksAndOneThatWentDoesNot() async throws {
        let rig = try rig(countdown: .seconds(8))
        let item = Self.cases[6]
        let failed = try marek(rig, item)
        try rig.force(failed, "state = 'failed', failure = 'offline'")
        try await rename(rig, rig.marek, to: "Tomek")
        let card = try await rig.card(failed)
        #expect(card.questions == [asks("to", ["Tomek"])])
        #expect(try await rig.source.approve(failed, revision: card.revision, shownAccountID: nil) == .needsYou)

        try await rename(rig, rig.marek, to: "Marek Testowy")
        for state in ["holding", "running", "done", "dismissed"] {
            try rig.force(failed, "state = '\(state)', failure = NULL")
            try await rename(rig, rig.marek, to: "Tomek")
            #expect(try await rig.card(failed).questions.isEmpty, "\(state)")
            let row = try #require(try rig.store.action(uuid: failed.id))
            let speakers = try rig.store.speakers(meetingID: rig.meeting)
            #expect(ActionRenamedVoices.asked(row, speakers: speakers).isEmpty, "\(state)")
            try await rename(rig, rig.marek, to: "Marek Testowy")
        }
        try await rename(rig, rig.marek, to: "Tomek")
        try await rig.source.restore(failed)
        #expect(try await rig.card(failed).questions == [asks("to", ["Tomek"])])
    }

    /// A card with a try nobody knows the outcome of shows the names of its approval, and is answered by them.
    @Test func aCardOfAnUnknownOutcomeIsAnsweredByTheNamesItShows() async throws {
        let rig = try rig()
        let key = try marek(rig, Self.cases[6])
        try await rename(rig, rig.marek, to: "Tomek")
        try rig.force(
            key,
            "state = 'unknownOutcome', flags_json = json_set(flags_json, '$.sent', "
                + "json('{\"names\":{\"\(rig.marek)\":\"Tomek\"}}'))")
        try await rename(rig, rig.marek, to: "Ola")
        #expect(try await rig.card(key).questions.contains(asks("to", ["Tomek"])))
        #expect(!asksName(try await looksRight(rig, key, "to")))
    }

    // MARK: It only adds

    /// The same cards with and without the old name in the quote, through the same renames and changes: the name in the
    /// quote adds a question and never makes a card ready, on screen or in its row.
    @Test(arguments: ["Tomek", "marek testowy", "Marek Testowy Nowak", "Mówca 2"]) func itOnlyEverAdds(
        _ name: String
    ) async throws {
        let rig = try rig()
        let flags = [
            ActionFlags(), ActionFlags(personUnconfirmed: true), ActionFlags(ownerUnknown: true),
            ActionFlags(needsFile: true),
        ]
        var found: [DetectedAction] = []
        for item in Self.cases {
            for flag in flags {
                for address in [nil, "marek@example.com"] {
                    for readiness in [ActionReadiness.ready, .needsYou] {
                        for said in [quote, "I will send it"] {
                            let field = StoredActionField(
                                id: ActionFieldID(rawValue: item.field), type: .people,
                                value: .people([person("Marek Testowy", rig.marek, address: address)]))
                            found.append(
                                rig.detected(
                                    kind: item.kind, readiness: readiness, fields: [field], flags: flag,
                                    connector: item.connector, quote: said))
                        }
                    }
                }
            }
        }
        let keys = try rig.detect(found)
        let pairs = stride(from: 0, to: keys.count, by: 2).map { (keys[$0], keys[$0 + 1]) }
        var added = 0
        func cards() async throws -> [ActionKey: ActionItem] {
            Dictionary(
                try await rig.source.actions(for: rig.note).map { ($0.key, $0) },
                uniquingKeysWith: { first, _ in first }
            )
        }
        func compare(_ step: String) async throws {
            let now = try await cards()
            for (index, pair) in pairs.enumerated() {
                let with = try #require(now[pair.0])
                let without = try #require(now[pair.1])
                let context: Comment = "\(step), pair \(index): \(found[index * 2].content.kind)"
                #expect(with.state != .ready || without.state == .ready, context)
                let asked = with.questions.map { "\($0.kind.rawValue) \($0.field?.rawValue ?? "")" }
                for question in without.questions {
                    #expect(asked.contains("\(question.kind.rawValue) \(question.field?.rawValue ?? "")"), context)
                }
                #expect(
                    try rig.store.action(uuid: pair.0.id)?.state == rig.store.action(uuid: pair.1.id)?.state,
                    context)
                if with.questions != without.questions { added += 1 }
            }
        }
        try await compare("as found")
        try await rename(rig, rig.marek, to: name)
        try await compare("renamed")
        let field = { (index: Int) in found[index * 2].content.fields[0].id }
        var shown = try await cards()
        for (index, pair) in pairs.enumerated() {
            for key in [pair.0, pair.1] {
                let value = try #require(shown[key]?.fields.first { $0.id == field(index) }).value
                guard case .people(let list) = value else { continue }
                let other = ActionPerson(name: "Ola", address: "ola@example.com")
                _ = try await rig.source.edit(key, field: field(index), value: .people(list + [other]))
            }
        }
        try await compare("somebody added")
        shown = try await cards()
        for (index, pair) in pairs.enumerated() {
            for key in [pair.0, pair.1] {
                let value = try #require(shown[key]?.fields.first { $0.id == field(index) }).value
                _ = try await rig.source.edit(key, field: field(index), value: value)
            }
        }
        try await compare("looks right")
        #expect((added > 0) == ["Tomek", "Mówca 2"].contains(name))
    }
}
