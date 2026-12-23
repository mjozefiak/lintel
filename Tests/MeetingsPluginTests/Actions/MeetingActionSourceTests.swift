import Foundation
import GRDB
import LintelKit
import LintelTestSupport
import Synchronization
import Testing

@testable import MeetingsPlugin

/// Connected apps that answer what a card is drawn from and count everything else: the source must never ask it.
private final class DrawOnlyConnectors: ActionConnectors {
    let forbidden = Shared<[String]>([])
    let specs: [ActionFieldSpec]
    /// The account of the card's own app, and the one "Send emails from" gives.
    let own: Shared<ActionAccount?>
    let preferred: Shared<ActionAccount?>
    /// Runs once, during the call of that number that asks for a card's fields.
    let interruption = Shared<(call: Int, body: @Sendable () async -> Void)?>(nil)
    private let calls = CountLatch()

    init(specs: [ActionFieldSpec] = [], accounts: [ActionAccount] = []) {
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
        return nil
    }
    func execute(_ draft: ActionDraft, context: ActionExecutionContext) async -> ActionExecution {
        count("execute")
        return .failed(.notConnected)
    }
    func changes() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
    func openDraft(_ draft: ActionDraft) async -> ActionExecution {
        count("openDraft")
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
        settings: [String: SettingValue] = ProviderFixtures.chosen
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
        source = MeetingActionSource(
            library: rig.library, settings: rig.settings, connectors: connectors, board: service.board, hub: hub,
            retry: { await service.retry($0) },
            changed: {
                changes.update { $0 += 1 }
                hub.notify()
            })
    }

    func detected(
        role: ActionSpeaker.Role = .other, kind: ActionKind = .mail, readiness: ActionReadiness = .ready,
        fields: [StoredActionField]? = nil, flags: ActionFlags = ActionFlags()
    ) -> DetectedAction {
        DetectedAction(
            content: NewActionContent(
                kind: kind, connector: ConnectorID(rawValue: "google"), title: "Send the offer",
                fields: fields ?? [StoredActionField(id: subject, type: .text, value: .text("Offer"))],
                flags: flags, readiness: readiness),
            evidence: ActionEvidence(
                quote: "I will send it", segmentID: segment, speakerID: anna, speakerName: "Speaker 1",
                speakerRole: role),
            taskRef: ActionTaskRef(ordinal: 1, textHash: "hash"))
    }

    @discardableResult
    func detect(_ actions: [DetectedAction]) throws -> [ActionKey] {
        _ = try store.beginDetection(meeting)
        let uuids = try #require(
            try store.finishDetection(
                meeting, actions: actions, writer: "w", promptVersion: "p", at: Date(timeIntervalSince1970: 2000)))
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

@MainActor
@Suite struct MeetingActionSourceTests {
    private static let specs = [
        ActionFieldSpec(id: to, label: .verbatim("To"), type: .people),
        ActionFieldSpec(
            id: subject, label: .verbatim("Subject"), type: .text, isRequired: true,
            constraints: ActionFieldConstraints(maxLength: 10)),
        ActionFieldSpec(id: body, label: .verbatim("Message"), type: .longText, isEditable: false),
    ]

    @Test func aDetectedActionIsDrawnWithItsQuoteAndItsFields() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let key = try #require(try rig.detect([rig.detected()]).first)
        let card = try await rig.card(key)
        #expect(card.noteKey == rig.note && card.kind == .mail && card.origin == .detected)
        #expect(card.quote == ActionQuote(text: "I will send it", startMs: 4200))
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
                rig.meeting, actions: outcome.actions, writer: "w", promptVersion: ActionsPrompt.version,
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

    @Test func approvingAnswersNotConnectedAndChangesNothing() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let key = try #require(try rig.detect([rig.detected()]).first)
        let card = try await rig.card(key)
        let before = try ActionsRig.dump(rig.store)
        #expect(try await rig.source.approve(key, revision: card.revision, shownAccountID: nil) == .notConnected)
        #expect(try await rig.source.sendToAutomation(key, webhook: "w", revision: card.revision) == .notConnected)
        #expect(try await rig.source.openAsDraft(key, revision: card.revision, shownAccountID: nil) == .ready)
        for call in [rig.source.undo, rig.source.dismiss, rig.source.restore, rig.source.copyText] {
            await #expect(throws: MeetingActionSourceError.unavailable) { try await call(key) }
        }
        await #expect(throws: MeetingActionSourceError.unavailable) {
            _ = try await rig.source.crmLogCard(for: rig.note, connector: ConnectorID(rawValue: "hubspot"))
        }
        #expect(try ActionsRig.dump(rig.store) == before)
        #expect(rig.connectors.forbidden.get().isEmpty)
    }

    /// A click names the card the user saw. After a change in another window the old revision answers where the card
    /// is, not `notConnected`.
    @Test func aStaleRevisionIsRefused() async throws {
        let rig = try SourceRig()
        let key = try #require(try rig.detect([rig.detected()]).first)
        let seen = try await rig.card(key)
        let now = try await rig.source.edit(key, field: subject, value: .text("New"))
        #expect(try await rig.source.approve(key, revision: seen.revision, shownAccountID: nil) == .ready)
        #expect(try await rig.source.sendToAutomation(key, webhook: "w", revision: seen.revision) == .ready)
        #expect(try await rig.source.approve(key, revision: now.revision, shownAccountID: nil) == .notConnected)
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
        ("state = 'failed', failure = 'notConnected'", .notConnected),
        ("state = 'failed', failure = 'signInExpired'", .signInExpired),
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
        #expect(try rig.store.action(uuid: key.id)?.flags == Self.reported)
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
        #expect(try await rig.source.askReason(of: key) == nil)
    }

    /// An edit of a field, on purpose, answers the question: the flag goes, in the same transaction, and the card may be
    /// `ready` (row and card).
    @Test func anEditAnswersAReportedWithdrawalAndTheCardMayBeReady() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let key = try #require(try rig.detect([rig.detected(flags: Self.reported)]).first)
        let edited = try await rig.source.edit(key, field: subject, value: .text("New"))
        #expect(edited.state == .ready && edited.isEdited)
        #expect(try await rig.source.askReason(of: key) == nil)
        let stored = try #require(try rig.store.action(uuid: key.id))
        #expect(stored.flags == ActionFlags(conditional: true) && stored.state == .ready)
        #expect(try await rig.card(key).state == .ready)
    }

    /// The answer is not the readiness: a card that still misses something after the answer asks about that, without the
    /// reason of the withdrawal.
    @Test func aCardThatStillMissesSomethingAsksAfterTheAnswer() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let key = try #require(try rig.detect([rig.detected(flags: Self.reported)]).first)
        let edited = try await rig.source.edit(key, field: subject, value: .empty)
        #expect(edited.state == .needsYou)
        #expect(try await rig.source.askReason(of: key) == nil)
        #expect(try rig.store.action(uuid: key.id)?.flags.withdrawalReported == false)
        let filled = try await rig.source.edit(key, field: subject, value: .text("New"))
        #expect(filled.state == .ready)
    }

    /// The owner answer is a deliberate one too.
    @Test func theOwnerAnswerAnswersAReportedWithdrawal() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let key = try #require(try rig.detect([rig.detected(role: .unsure, flags: Self.reported)]).first)
        #expect(try await rig.card(key).state == .needsYou)
        let answered = try await rig.source.chooseOwner(key, String(rig.marek))
        #expect(answered.state == .ready)
        #expect(try await rig.source.askReason(of: key) == nil)
        #expect(try rig.store.action(uuid: key.id)?.flags.withdrawalReported == false)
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
        #expect(try rig.store.action(uuid: key.id)?.flags == Self.reported)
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
        #expect(stored.flags == ActionFlags(conditional: true) && stored.state == .ready && stored.edits.values.isEmpty)
        #expect(rig.changes.get() == 1)
        // The question is answered once: another confirmation has nothing to answer.
        await #expect(throws: MeetingActionSourceError.unavailable) {
            try await rig.source.confirmReportedWithdrawal(key)
        }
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
        // "Open as Draft" stays: the file can be attached in the mail app.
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
        #expect(flags == ActionFlags(needsFile: true, fileName: "cennik", fileConfirmed: true))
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

    /// One question at a time: the promise first, and its answer does not answer for the file.
    @Test func aReportedWithdrawalAndAFileAreAnsweredOneByOne() async throws {
        let rig = try SourceRig(DrawOnlyConnectors(specs: Self.specs))
        let flags = ActionFlags(withdrawalReported: true, needsFile: true)
        let key = try #require(try rig.detect([rig.detected(flags: flags)]).first)
        #expect(try await rig.source.askReason(of: key) == .withdrawalReported)
        await #expect(throws: MeetingActionSourceError.unavailable) { try await rig.source.confirmNeededFile(key) }
        #expect(try await rig.source.confirmReportedWithdrawal(key).state == .needsYou)
        #expect(try await rig.source.askReason(of: key) == .fileNeeded)
        #expect(try await rig.source.confirmNeededFile(key).state == .ready)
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
