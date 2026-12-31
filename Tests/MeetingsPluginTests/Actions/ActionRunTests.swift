import AppKit
import Foundation
import GRDB
import LintelKit
import LintelTestSupport
import LintelUI
import Testing

@testable import MeetingsPlugin

private let subject = ActionFieldID(rawValue: "subject")
private let recipients = ActionFieldID(rawValue: "to")
private let origin = Date(timeIntervalSince1970: 10_000)
private let team = ActionFieldID(rawValue: "team")

/// A field the app fills in itself, as a tracker's team.
private func teamSpec(_ id: String) -> ActionFieldSpec {
    ActionFieldSpec(
        id: team, label: .verbatim("Team"), type: .choice,
        defaultValue: .choice(ActionChoice(id: id, title: id)), isRequired: true)
}

/// A tracker's target, with the sentence an app gives while none is picked.
private func pickSpec(_ id: ActionFieldID, _ value: ActionValue) -> ActionFieldSpec {
    ActionFieldSpec(
        id: id, label: .verbatim("Target"), type: .choice, defaultValue: value, isRequired: true,
        hint: value == .empty ? "Pick it in the settings." : nil)
}

/// A connected app the test steers: how long it holds, where its connection stands and how each call ends.
private final class ActingConnectors: ActionConnectors {
    let holdLength = Shared<Duration?>(.seconds(6))
    let connection = Shared(ConnectionStatusSummary.State.connected)
    let accounts = Shared<[ActionAccount]>([])
    let isDenied = Shared(false)
    let appURL = Shared<URL?>(nil)
    /// How the calls end, the first one first; with none left a call is `done`.
    let ends = Shared<[ActionExecution]>([])
    let calls = Shared<[ActionDraft]>([])
    /// The card each call said it was for.
    let actionIDs = Shared<[String?]>([])
    /// Whether each call said the user had looked and found nothing.
    let looked = Shared<[Bool]>([])
    let entered = CountLatch()
    /// While set, a call does not answer before it opens.
    let gate = Shared<Latch?>(nil)
    let checkpoints = Shared<[Bool]>([])
    let reports = Shared<ActionCheckpoint?>(nil)

    /// While set, the app does not say where it stands before it opens.
    let statusGate = Shared<Latch?>(nil)
    let statusEntered = CountLatch()

    let drafts = Shared<[ActionDraft]>([])
    let draftEntered = CountLatch()
    let draftGate = Shared<Latch?>(nil)
    let draftEnd = Shared(ActionExecution.done(ActionReceipt(completedAt: origin)))

    let removals = Shared<[String]>([])
    let removalAccounts = Shared<[String?]>([])
    let removalFailure = Shared<ActionFailure?>(nil)
    /// While set, the app says the thing changed since it was made.
    let changedSince = Shared(false)
    let holdAsked = Shared<[ActionDraft]>([])
    /// What the app asks for besides the card's own fields.
    let appSpecs = Shared<[ActionFieldSpec]>([])

    func fieldSpecs(kind: ActionKind, connector: ConnectorID) async -> [ActionFieldSpec] {
        appSpecs.get() + [
            ActionFieldSpec(id: recipients, label: .verbatim("To"), type: .people),
            ActionFieldSpec(id: subject, label: .verbatim("Subject"), type: .text, isRequired: true),
        ]
    }
    func status(of connector: ConnectorID) async -> ConnectionStatusSummary {
        if let gate = statusGate.get() {
            statusEntered.increment()
            await gate.wait()
        }
        return ConnectionStatusSummary(
            state: connection.get(), appName: "Google", account: accounts.get().first,
            needsSystemSettings: isDenied.get(), appURL: appURL.get())
    }
    func preferredMailAccount() async -> ActionAccount? { accounts.get().last }
    func hold(for draft: ActionDraft, automation: String?) async -> Duration? {
        holdAsked.update { $0.append(draft) }
        return holdLength.get()
    }
    func execute(_ draft: ActionDraft, context: ActionExecutionContext) async -> ActionExecution {
        calls.update { $0.append(draft) }
        actionIDs.update { $0.append(context.actionID) }
        looked.update { $0.append(context.notThereConfirmed) }
        entered.increment()
        if let checkpoint = reports.get() {
            let stored = await context.reached(checkpoint)
            checkpoints.update { $0.append(stored) }
        }
        if let gate = gate.get() { await gate.wait() }
        var end = ActionExecution.done(ActionReceipt(remoteID: "made-1", completedAt: origin))
        ends.update { if !$0.isEmpty { end = $0.removeFirst() } }
        return end
    }
    func openDraft(_ draft: ActionDraft) async -> ActionExecution {
        drafts.update { $0.append(draft) }
        draftEntered.increment()
        if let gate = draftGate.get() { await gate.wait() }
        return draftEnd.get()
    }
    func revert(kind: ActionKind, connector: ConnectorID, remoteID: String) async throws(ActionFailure) {
        removals.update { $0.append(remoteID) }
        if let failure = removalFailure.get() { throw failure }
    }
    func revert(
        kind: ActionKind, connector: ConnectorID, remoteID: String, account: String?
    ) async throws(ActionFailure) {
        removalAccounts.update { $0.append(account) }
        try await revert(kind: kind, connector: connector, remoteID: remoteID)
    }
    func removeUnlessChanged(
        kind: ActionKind, connector: ConnectorID, remoteID: String, account: String?
    ) async -> ActionRemoval {
        if changedSince.get() { return .changedSince }
        do throws(ActionFailure) {
            try await revert(kind: kind, connector: connector, remoteID: remoteID, account: account)
            return .removed
        } catch {
            return .failed(error)
        }
    }

    func targets() async -> [ActionTarget] { [] }
    func choices(_ request: ActionChoiceRequest) async throws(ActionFailure) -> [ActionChoice] { [] }
    func changes() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
    func automations() async -> [ActionAutomation] { [] }
    func sendToAutomation(
        _ draft: ActionDraft, context: ActionAutomationContext, automation: String
    ) async -> ActionExecution {
        .failed(.notConnected)
    }
    func prepareSuggestion(_ proposal: ActionSuggestionProposal) async -> ActionSuggestionPreparation {
        .drop(.notConnected)
    }
}

/// A source over one meeting, on manual time.
@MainActor
private final class RunRig {
    let rig: ActionsRig
    let connectors = ActingConnectors()
    let clock = LintelTestSupport.TestClock()
    let bell = ChangeBell()
    /// How many times the source and the runs announced a change.
    private let announced = Shared(0)
    var changes: Int { announced.get() }
    let pasteboard = RecordingPasteboard()
    /// The seconds the test has let pass on `clock`.
    var elapsed: TimeInterval = 0
    /// What the wall clock reads besides the time that passes on `clock`, and a wall clock that stands still.
    let drift = Shared<TimeInterval>(0)
    let frozen = Shared<Date?>(nil)
    let source: MeetingActionSource
    let runs: ActionRuns
    let meeting: Int64
    let anna: Int64
    let segment: Int64

    var store: MeetingsStore { rig.store }
    var note: NoteKey { NoteKey(pluginID: "meetings", id: "m-1") }
    var calls: [ActionDraft] { connectors.calls.get() }

    init(
        firstVoice: String = "Anna Testowa", channel: AudioChannel = .system,
        notesConsent: ClaudeNotesConsent = .everyChoiceCoversActions, readiesFileMail: Bool = false
    ) throws {
        rig = try ActionsRig(settings: ProviderFixtures.chosen)
        let store = rig.library.store!
        meeting = try store.insertMeeting(
            uuid: "m-1", startedAt: Date(timeIntervalSince1970: 1000), speechModelID: "m", status: .ready)
        anna = try store.insertSpeaker(meetingID: meeting, label: firstVoice, isSelf: false, channel: channel)
        segment = try store.insertSegment(
            meetingID: meeting, channel: channel, startMs: 4200, endMs: 6000, text: "I will send it", speakerID: anna)
        let (bell, announced) = (bell, announced)
        let service = rig.service
        let (date, drift, frozen) = (clock.date(origin: origin), drift, frozen)
        let now: @Sendable () -> Date = { frozen.get() ?? date().addingTimeInterval(drift.get()) }
        runs = ActionRuns(
            library: rig.library, connectors: connectors, clock: clock, now: now,
            changed: { bell.ring() }, logger: rig.harness.context.logger)
        source = MeetingActionSource(
            library: rig.library, settings: rig.settings, connectors: connectors, board: service.board,
            hub: NoteChangeHub(), retry: { await service.retry($0) },
            changed: {
                announced.update { $0 += 1 }
                bell.ring()
            },
            now: now, pasteboard: pasteboard, runs: runs, notesConsent: notesConsent,
            readiesFileMail: readiesFileMail)
    }

    @discardableResult
    func detect(
        kind: ActionKind = .mail, connector: String = "google", readiness: ActionReadiness = .ready,
        fields: [StoredActionField]? = nil,
        flags: ActionFlags = ActionFlags(), role: ActionSpeaker.Role = .other
    ) throws -> ActionKey {
        _ = try store.beginDetection(meeting)
        let action = DetectedAction(
            content: NewActionContent(
                kind: kind, connector: ConnectorID(rawValue: connector), title: "Send the offer",
                fields: fields ?? [StoredActionField(id: subject, type: .text, value: .text("Offer"))],
                flags: flags, readiness: readiness),
            evidence: ActionEvidence(
                quote: "I will send it", segmentID: segment, speakerID: anna, speakerName: "Speaker 1",
                speakerRole: role),
            taskRef: nil)
        let uuids = try #require(
            try store.finishDetection(
                meeting, actions: [action], writer: ActionsFixtureSet.claudeMark, promptVersion: "p",
                at: Date(timeIntervalSince1970: 2000)))
        return ActionKey(pluginID: "meetings", id: try #require(uuids.first))
    }

    func card(_ key: ActionKey) async throws -> ActionItem {
        try #require(try await source.actions(for: note).first { $0.key == key })
    }

    @discardableResult
    func approve(_ key: ActionKey) async throws -> ActionState {
        try await source.approve(key, revision: try await card(key).revision, shownAccountID: nil)
    }

    /// Waits for the row, which the source writes off the main actor.
    func wait(_ key: ActionKey, _ state: StoredActionState, sourceLocation: SourceLocation = #_sourceLocation) async {
        await bell.wait("the row to be \(state)", sourceLocation: sourceLocation) {
            (try? self.store.action(uuid: key.id))??.state == state
        }
    }

    /// Lets the countdown end and waits until the call answered.
    func finishHold(_ key: ActionKey, seconds: Int = 6) async {
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(seconds))
        await wait(key, .done)
    }
}

/// Approve, the countdown, Undo, dismiss and restore (LIN-59), on a `TestClock`: nothing here waits in real time for
/// a hold.
@MainActor
@Suite struct ActionRunTests {
    // MARK: A mail of an unanswered try

    private static let offer = [
        StoredActionField(
            id: recipients, type: .people,
            value: .people([ActionPerson(name: "Anna Testowa", address: "anna@example.com")])),
        StoredActionField(id: subject, type: .text, value: .text("Offer")),
    ]

    /// Approves and lets the countdown end; the call answers as the next of `ends` says.
    private static func send(_ key: ActionKey, over rig: RunRig, until state: StoredActionState) async throws {
        #expect(try await rig.approve(key) == .holding(until: origin.addingTimeInterval(rig.elapsed + 6)))
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: .seconds(6))
        rig.elapsed += 6
        await rig.wait(key, state)
    }

    /// The mail may be in the Sent folder: no way of the card sends it or opens it until the user says it is not there,
    /// whether the answer was lost or the app quit during the call. Then one ordinary approval, with its countdown, and
    /// another unanswered try asks again.
    @Test(arguments: [false, true])
    func aMailOfAnUnansweredTryWaitsForTheSentFolder(interrupted: Bool) async throws {
        let rig = try RunRig()
        rig.connectors.ends.update { $0 = [.failed(.unknownOutcome), .failed(.unknownOutcome)] }
        let key = try rig.detect(fields: Self.offer)
        if interrupted {
            let gate = Latch()
            rig.connectors.gate.update { $0 = gate }
            try await Self.send(key, over: rig, until: .running)
            await rig.connectors.entered.wait(atLeast: 1)
            _ = try rig.store.recoverInterruptedActions()
            rig.connectors.gate.update { $0 = nil }
            gate.open()
            await rig.runs.shutDown()
        } else {
            try await Self.send(key, over: rig, until: .unknownOutcome)
        }

        let asked = try await rig.card(key)
        #expect(asked.state == .unknownOutcome && asked.questions.map(\.kind) == [.unconfirmedSend])
        #expect(try await rig.source.approve(key, revision: asked.revision, shownAccountID: nil) == .needsYou)
        #expect(try await rig.source.openAsDraft(key, revision: asked.revision, shownAccountID: nil) == .needsYou)
        #expect(rig.calls.count == 1 && rig.connectors.drafts.get().isEmpty)
        #expect(try rig.store.action(uuid: key.id)?.state == .unknownOutcome)
        guard !interrupted else { return }

        let checked = try await rig.source.confirmNotSent(key)
        #expect(checked.state == .ready && checked.questions.isEmpty && checked.unconfirmedEarlierTry)
        #expect(rig.calls.count == 1, "the answer sends nothing")
        // A click made before the answer sends nothing either.
        _ = try await rig.source.approve(key, revision: asked.revision, shownAccountID: nil)
        #expect(rig.calls.count == 1)
        await #expect(throws: MeetingActionSourceError.unavailable) { try await rig.source.confirmNotSent(key) }

        try await Self.send(key, over: rig, until: .unknownOutcome)
        #expect(rig.calls.count == 2)
        #expect(try await rig.card(key).questions.map(\.kind) == [.unconfirmedSend])
        #expect(try await rig.approve(key) == .needsYou)
        #expect(rig.calls.count == 2)
    }

    /// Dismiss and Restore do not answer for the user.
    @Test func aRestoredMailOfAnUnansweredTryStillWaits() async throws {
        let rig = try RunRig()
        rig.connectors.ends.update { $0 = [.failed(.unknownOutcome)] }
        let key = try rig.detect(fields: Self.offer)
        try await Self.send(key, over: rig, until: .unknownOutcome)
        try await rig.source.dismiss(key)
        try await rig.source.restore(key)
        let restored = try await rig.card(key)
        #expect(restored.questions.map(\.kind) == [.unconfirmedSend])
        #expect(try await rig.approve(key) == .needsYou)
        #expect(rig.calls.count == 1)
        #expect(try await rig.source.confirmNotSent(key).state == .ready)
    }

    /// A Jira issue may be there and Jira's search can show it late: the card is tried again as before, and only after
    /// the user's look does a call say that the issue is not there. A new try with no answer takes that back, and so
    /// does a quit during the call. With the countdown and without it.
    @Test(arguments: [true, false], [false, true])
    func anIssueOfAnUnansweredTryIsToldItIsNotThereOnlyAfterTheUsersLook(held: Bool, interrupted: Bool) async throws {
        let rig = try RunRig()
        if !held { rig.connectors.holdLength.update { $0 = nil } }
        rig.connectors.ends.update { $0 = [.failed(.unknownOutcome), .failed(.unknownOutcome)] }
        let key = try rig.detect(kind: .task, connector: "jira")
        func approve(until state: StoredActionState) async throws {
            if held {
                try await Self.send(key, over: rig, until: state)
            } else {
                try await rig.approve(key)
                await rig.wait(key, state)
            }
        }
        try await approve(until: .unknownOutcome)
        let asked = try await rig.card(key)
        #expect(asked.questions.map(\.kind) == [.unconfirmedIssue])
        // Trying again is not held: the connector only looks.
        rig.connectors.ends.update { $0 = [.failed(.unknownOutcome)] }
        try await approve(until: .unknownOutcome)
        #expect(rig.connectors.looked.get() == [false, false])

        let checked = try await rig.source.confirmNotSent(key)
        #expect(checked.state == .ready && checked.questions.isEmpty && checked.unconfirmedEarlierTry)
        #expect(rig.calls.count == 2, "the answer sends nothing")
        await #expect(throws: MeetingActionSourceError.unavailable) { try await rig.source.confirmNotSent(key) }

        rig.connectors.ends.update { $0 = [.failed(.unknownOutcome)] }
        if interrupted {
            let gate = Latch()
            rig.connectors.gate.update { $0 = gate }
            try await approve(until: .running)
            await rig.connectors.entered.wait(atLeast: 3)
            _ = try rig.store.recoverInterruptedActions()
            rig.connectors.gate.update { $0 = nil }
            gate.open()
            await rig.runs.shutDown()
        } else {
            try await approve(until: .unknownOutcome)
        }
        #expect(rig.connectors.looked.get() == [false, false, true])
        #expect(try await rig.card(key).questions.map(\.kind) == [.unconfirmedIssue])
    }

    /// Undo removed the issue of the unanswered try, so nothing is left to look for: the card promises no search and
    /// goes by the ordinary approval. Another app's card keeps its warning as before.
    @Test(arguments: ["jira", "linear"]) func anIssueFoundAfterAnUnansweredTryAndUndoneAsksNothing(
        connector: String
    ) async throws {
        let rig = try RunRig()
        rig.connectors.ends.update { $0 = [.failed(.unknownOutcome)] }
        let key = try rig.detect(kind: .task, connector: connector)
        try await Self.send(key, over: rig, until: .unknownOutcome)
        try await Self.send(key, over: rig, until: .done)
        try await rig.source.undo(key)
        let undone = try await rig.card(key)
        #expect(undone.questions.isEmpty)
        #expect(undone.state == (connector == "jira" ? .ready : .unknownOutcome))
        #expect(rig.calls.count == 2, "Undo makes nothing")
    }

    /// The mail's own question and the issue's: a task of another app asks neither.
    @Test func aTaskOfAnUnansweredTryOfAnotherAppAsksNothing() async throws {
        let rig = try RunRig()
        rig.connectors.ends.update { $0 = [.failed(.unknownOutcome)] }
        let key = try rig.detect(kind: .task)
        try await Self.send(key, over: rig, until: .unknownOutcome)
        #expect(try await rig.card(key).questions.isEmpty)
        try await Self.send(key, over: rig, until: .done)
        #expect(rig.calls.count == 2)
    }

    /// The click was made on a card that showed one team: another one picked since sends nothing.
    @Test func anotherTeamSinceTheCardWasReadSendsNothing() async throws {
        let rig = try RunRig()
        rig.connectors.appSpecs.update { $0 = [teamSpec("team-a")] }
        let key = try rig.detect()
        let shown = try await rig.card(key)
        #expect(shown.state == .ready && shown.fields.map(\.id) == [team, subject])
        #expect(shown.fields.first?.value == .choice(ActionChoice(id: "team-a", title: "team-a")))
        #expect(shown.fields.first?.isEditable == false)

        rig.connectors.appSpecs.update { $0 = [teamSpec("team-b")] }
        #expect(try await rig.source.approve(key, revision: shown.revision, shownAccountID: nil) == .ready)
        #expect(rig.calls.isEmpty && rig.connectors.holdAsked.get().isEmpty)

        // A click on the card as it is now sends what it shows, and the finished card claims no team.
        #expect(try await rig.card(key).revision != shown.revision)
        try await rig.approve(key)
        await rig.finishHold(key)
        let sent = rig.calls.first?.values.first { $0.id == team }?.value
        #expect(sent == .choice(ActionChoice(id: "team-b", title: "team-b")))
        #expect(try await rig.card(key).fields.map(\.id) == [subject])
    }

    /// Jira with no project picked, Linear with no team: the card shows the empty field with where to pick, sends
    /// nothing, and once the target is picked is ready by itself, also after the user's own change in between.
    @Test(arguments: ["project", "team"])
    func aCardWithoutItsTargetAsksAndGoesOnceItIsPicked(field: String) async throws {
        let rig = try RunRig()
        let target = ActionFieldID(rawValue: field)
        rig.connectors.appSpecs.update { $0 = [pickSpec(target, .empty)] }
        let key = try rig.detect(kind: .task)
        let asked = try await rig.card(key)
        #expect(asked.state == .needsYou)
        let empty = try #require(asked.fields.first { $0.id == target })
        #expect(empty.value == .empty && empty.isRequired && !empty.isEditable && empty.hint != nil)
        #expect(try await rig.approve(key) == .needsYou)

        let edited = try await rig.source.edit(key, field: subject, value: .text("Offer, second version"))
        #expect(edited.state == .needsYou)
        #expect(try await rig.approve(key) == .needsYou)
        #expect(rig.calls.isEmpty && rig.connectors.holdAsked.get().isEmpty)

        let picked = ActionValue.choice(ActionChoice(id: "picked", title: "Picked"))
        rig.connectors.appSpecs.update { $0 = [pickSpec(target, picked)] }
        #expect(try await rig.card(key).state == .ready)
        try await rig.approve(key)
        await rig.finishHold(key)
        #expect(rig.calls.count == 1)
        #expect(rig.calls.first?.values.first { $0.id == target }?.value == picked)
    }

    /// Dismiss and Restore while nothing is picked write no wait into the row: the pick makes the card ready.
    @Test(arguments: ["project", "team"])
    func aRestoredCardWithoutItsTargetIsReadyOncePicked(field: String) async throws {
        let rig = try RunRig()
        let target = ActionFieldID(rawValue: field)
        rig.connectors.appSpecs.update { $0 = [pickSpec(target, .empty)] }
        let key = try rig.detect(kind: .task)
        try await rig.source.dismiss(key)
        try await rig.source.restore(key)
        #expect(try await rig.card(key).state == .needsYou)
        #expect(try rig.store.action(uuid: key.id)?.state == .ready)

        rig.connectors.appSpecs.update {
            $0 = [pickSpec(target, .choice(ActionChoice(id: "picked", title: "Picked")))]
        }
        #expect(try await rig.card(key).state == .ready)
    }

    /// What only the row says the card waits for (a time or a name the detection could not read) outlives Dismiss and
    /// Restore, whether the target is picked by then or not.
    @Test func aRestoredCardKeepsTheWaitThatOnlyItsRowHolds() async throws {
        let rig = try RunRig()
        rig.connectors.appSpecs.update { $0 = [pickSpec(team, .empty)] }
        let key = try rig.detect(kind: .task, readiness: .needsYou)
        try await rig.source.dismiss(key)
        try await rig.source.restore(key)
        rig.connectors.appSpecs.update {
            $0 = [pickSpec(team, .choice(ActionChoice(id: "picked", title: "Picked")))]
        }
        #expect(try await rig.card(key).state == .needsYou)
        #expect(try await rig.approve(key) == .needsYou)
        #expect(rig.calls.isEmpty)
    }

    /// One microphone, nobody named, the default of a room: the card asks, "You" answers and the card goes out.
    @Test(arguments: [1, 2], [ActionKind.mail, .event, .task])
    func inARoomWithNobodyNamedYouAnswersAndTheCardGoes(voices: Int, kind: ActionKind) async throws {
        let rig = try RunRig(firstVoice: "Mówca 1", channel: .mic)
        if voices == 2 {
            _ = try rig.store.insertSpeaker(meetingID: rig.meeting, label: "Mówca 2", isSelf: false, channel: .mic)
        }
        let key = try rig.detect(kind: kind, readiness: .needsYou, role: .unsure)
        let asked = try await rig.card(key)
        #expect(asked.state == .needsYou)
        let speaker = try #require(asked.speaker)
        #expect(speaker.role == .unsure && speaker.chosenCandidateID == nil)
        #expect(speaker.candidates.map(\.isSelf) == [true])
        #expect(try await rig.approve(key) == .needsYou)
        #expect(rig.calls.isEmpty)

        let answered = try await rig.source.chooseOwner(key, try #require(speaker.candidates.first).id)
        #expect(answered.state == .ready)
        if kind == .mail {
            _ = try await rig.source.openAsDraft(key, revision: answered.revision, shownAccountID: nil)
            #expect(rig.connectors.drafts.get().count == 1)
        } else {
            try await rig.approve(key)
            await rig.finishHold(key)
            #expect(rig.calls.count == 1)
        }
    }

    @Test(arguments: [6, 10, 42])
    func anApprovalWaitsAsLongAsTheHostSaysAndSendsOnce(seconds: Int) async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = .seconds(seconds) }
        let key = try rig.detect()
        let until = origin.addingTimeInterval(TimeInterval(seconds))
        #expect(try await rig.approve(key) == .holding(until: until))
        #expect(try await rig.card(key).state == .holding(until: until))
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: .seconds(seconds) - .milliseconds(1))
        #expect(rig.clock.sleeperCount == 1, "not before the hold ends")
        #expect(rig.calls.isEmpty)
        rig.clock.advance(by: .milliseconds(1))
        await rig.wait(key, .done)
        #expect(rig.calls.count == 1)
        #expect(rig.calls.first?.values.map(\.id) == [subject])
        #expect(rig.calls.first?.target == .native(.mail))
        #expect(rig.connectors.holdAsked.get() == rig.calls)
    }

    @Test func withoutAHoldTheCardRunsAtOnce() async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        let key = try rig.detect()
        #expect(try await rig.approve(key) == .running)
        await rig.wait(key, .done)
        #expect(rig.calls.count == 1 && rig.clock.sleepCalls == 0)
    }

    @Test func undoDuringTheHoldSendsNothingAndTheCardIsBack() async throws {
        let rig = try RunRig()
        let key = try rig.detect()
        let before = try await rig.card(key)
        try await rig.approve(key)
        await rig.clock.waitForSleepers(1)
        try await rig.source.undo(key)
        await rig.clock.waitForCancelledSleeps(1)
        rig.clock.advance(by: .seconds(60))
        let after = try await rig.card(key)
        // As it looked, so a window that was not redrawn shows the card as it is.
        #expect(after.state == .ready && after.fields == before.fields && after.revision == before.revision)
        #expect(rig.calls.isEmpty)
        await #expect(throws: MeetingActionSourceError.unavailable) { try await rig.source.undo(key) }
    }

    /// The timer of the approval that was undone ends nothing of the next one, and neither ends early.
    @Test func anEarlierTimerStartsNothing() async throws {
        let rig = try RunRig()
        let key = try rig.detect()
        try await rig.approve(key)
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: .seconds(3))
        try await rig.source.undo(key)
        try await rig.approve(key)
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: .seconds(3))
        #expect(rig.calls.isEmpty, "the first deadline has passed")
        rig.clock.advance(by: .seconds(3))
        await rig.wait(key, .done)
        #expect(rig.calls.count == 1)
    }

    /// Undo at the moment the countdown ends: either nothing is sent and the card is back, or it is sent once and Undo
    /// says it could not.
    @Test func undoAgainstTheEndOfTheCountdownIsAllOrNothing() async throws {
        let rig = try RunRig()
        // As an app that removes nothing (the calendar), so an Undo that succeeds can only have cancelled the hold.
        rig.connectors.removalFailure.update { $0 = .unsupported }
        for round in 0..<60 {
            let key = try rig.detect()
            let sent = rig.calls.count
            try await rig.approve(key)
            await rig.clock.waitForSleepers(1)
            let source = rig.source
            let undo = Task { () -> Bool in
                do {
                    try await source.undo(key)
                    return true
                } catch {
                    return false
                }
            }
            // Some rounds give Undo a head start, so both orders happen.
            for _ in 0..<(round % 6) { await Task.yield() }
            rig.clock.advance(by: .seconds(6))
            if await undo.value {
                #expect(try rig.store.action(uuid: key.id)?.state == .ready, "round \(round)")
                #expect(rig.calls.count == sent, "round \(round)")
            } else {
                await rig.wait(key, .done)
                #expect(rig.calls.count == sent + 1, "round \(round)")
            }
            // `detect` begins the next round on a meeting that has no actions.
            try rig.store.write {
                try $0.execute(sql: "DELETE FROM meeting_action")
                try $0.execute(sql: "UPDATE meeting SET actions_status = 'none'")
            }
        }
    }

    @Test func switchingThePluginOffDuringTheCountdownSendsNothing() async throws {
        let rig = try RunRig()
        let key = try rig.detect()
        let before = try await rig.card(key)
        try await rig.approve(key)
        await rig.clock.waitForSleepers(1)
        await rig.source.shutDown()
        await rig.clock.waitForCancelledSleeps(1)
        rig.clock.advance(by: .seconds(60))
        #expect(try rig.store.action(uuid: key.id)?.state == .ready)
        #expect(try await rig.card(key).revision == before.revision)
        #expect(rig.calls.isEmpty)
        // Off: no click starts anything. On again: it does.
        await #expect(throws: MeetingActionSourceError.unavailable) { try await rig.approve(key) }
        #expect(try rig.store.action(uuid: key.id)?.state == .ready && rig.calls.isEmpty)
        await rig.source.start()
        try await rig.approve(key)
        await rig.finishHold(key)
        #expect(rig.calls.count == 1)
    }

    /// The app is gone without a word to the source: the next launch puts the held card back and nothing was sent.
    @Test func aQuitDuringTheCountdownSendsNothing() async throws {
        let rig = try RunRig()
        let key = try rig.detect()
        try await rig.approve(key)
        await rig.clock.waitForSleepers(1)
        rig.rig.library.close()
        rig.rig.library.open()
        #expect(try await rig.card(key).state == .ready)
        // The timer that survived here (a quit would take it) finds its hold gone.
        rig.clock.advance(by: .seconds(60))
        await rig.source.shutDown()
        #expect(rig.calls.isEmpty)
        #expect(try rig.store.action(uuid: key.id)?.state == .ready)
    }

    @Test func aHoldOfAMeetingPutInTheTrashSendsNothing() async throws {
        let rig = try RunRig()
        let key = try rig.detect()
        try await rig.approve(key)
        await rig.clock.waitForSleepers(1)
        _ = try rig.store.trash(uuid: "m-1", at: Date(timeIntervalSince1970: 5000))
        rig.clock.advance(by: .seconds(60))
        await rig.source.shutDown()
        #expect(rig.calls.isEmpty)
    }

    /// Found `running` at launch: it may have gone through. It is named, and never sent again by itself.
    @Test func aCallCutByAQuitIsUnknownAndIsNotRepeated() async throws {
        let rig = try RunRig()
        let gate = Latch()
        rig.connectors.gate.update { $0 = gate }
        let key = try rig.detect()
        try await rig.approve(key)
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: .seconds(6))
        await rig.connectors.entered.wait(atLeast: 1)
        rig.rig.library.close()
        rig.rig.library.open()
        let card = try await rig.card(key)
        #expect(card.state == .unknownOutcome && card.unconfirmedEarlierTry)
        rig.clock.advance(by: .seconds(600))
        #expect(rig.calls.count == 1)
        gate.open()
    }

    @Test func theWarningOfAnUnansweredTryStays() async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        rig.connectors.ends.update { $0 = [.failed(.unknownOutcome), .failed(.offline)] }
        let key = try rig.detect()
        try await rig.approve(key)
        await rig.wait(key, .unknownOutcome)
        #expect(try await rig.card(key).unconfirmedEarlierTry)
        // Dismissed and restored, the outcome is as unknown as before.
        try await rig.source.dismiss(key)
        try await rig.source.restore(key)
        #expect(try await rig.card(key).state == .unknownOutcome)
        // The user looks in the Sent folder, tries again, and that try fails for certain.
        try await rig.source.confirmNotSent(key)
        try await rig.approve(key)
        await rig.wait(key, .failed)
        let failed = try await rig.card(key)
        #expect(failed.state == .failed(.offline) && failed.unconfirmedEarlierTry)
        try await rig.source.dismiss(key)
        try await rig.source.restore(key)
        let restored = try await rig.card(key)
        #expect(restored.state == .ready && restored.unconfirmedEarlierTry)
        #expect(rig.calls.count == 2)
    }

    @Test func aFirstTryThatFailsForCertainCarriesNoWarning() async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        rig.connectors.ends.update { $0 = [.failed(.offline)] }
        let key = try rig.detect()
        try await rig.approve(key)
        await rig.wait(key, .failed)
        #expect(try await rig.card(key).unconfirmedEarlierTry == false)
    }

    @Test func aDismissedCardComesBackAsItWas() async throws {
        let rig = try RunRig()
        let key = try rig.detect()
        try await rig.source.dismiss(key)
        #expect(try await rig.card(key).state == .dismissed)
        #expect(try await rig.approve(key) == .dismissed)
        try await rig.source.restore(key)
        #expect(try await rig.card(key).state == .ready)
        await #expect(throws: MeetingActionSourceError.notEditable) { try await rig.source.restore(key) }

        // A question no field shows is not lost on the way (the detection asked, the fields are filled).
        try rig.store.write { try $0.execute(sql: "UPDATE meeting_action SET state = 'needsYou'") }
        try await rig.source.dismiss(key)
        try await rig.source.restore(key)
        #expect(try await rig.card(key).state == .needsYou)
        #expect(rig.calls.isEmpty)
    }

    /// Dismiss of a counting card is refused, and is the user's decision all the same: the countdown ends.
    @Test func aDismissOfAHeldCardIsRefusedAndEndsItsCountdown() async throws {
        let rig = try RunRig()
        let key = try rig.detect()
        try await rig.approve(key)
        await rig.clock.waitForSleepers(1)
        await #expect(throws: MeetingActionSourceError.notEditable) { try await rig.source.dismiss(key) }
        #expect(try rig.store.action(uuid: key.id)?.state == .ready)
        await expectNothingSent(rig)
    }

    /// Two windows show the same card and both click: one countdown, one call.
    @Test(arguments: [true, false])
    func twoClicksSendAtMostOnce(held: Bool) async throws {
        for round in 0..<20 {
            let rig = try RunRig()
            if !held { rig.connectors.holdLength.update { $0 = nil } }
            let key = try rig.detect()
            let revision = try await rig.card(key).revision
            let source = rig.source
            async let first = source.approve(key, revision: revision, shownAccountID: nil)
            async let second = source.approve(key, revision: revision, shownAccountID: nil)
            _ = try await (first, second)
            if held {
                #expect(rig.clock.sleepCalls <= 1, "round \(round)")
                await rig.clock.waitForSleepers(1)
                #expect(rig.clock.sleeperCount == 1)
                rig.clock.advance(by: .seconds(6))
            }
            await rig.wait(key, .done)
            await rig.source.shutDown()
            #expect(rig.calls.count == 1, "round \(round)")
        }
    }

    /// The click in the second window comes after the first try has already failed: it is a click on the card as it was.
    @Test func aClickMadeBeforeAFailureSendsNothingMore() async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        rig.connectors.ends.update { $0 = [.failed(.offline)] }
        let key = try rig.detect()
        let seen = try await rig.card(key).revision
        _ = try await rig.source.approve(key, revision: seen, shownAccountID: nil)
        await rig.wait(key, .failed)
        #expect(try await rig.source.approve(key, revision: seen, shownAccountID: nil) == .failed(.offline))
        #expect(try await rig.source.openAsDraft(key, revision: seen, shownAccountID: nil) == .failed(.offline))
        #expect(rig.calls.count == 1 && rig.connectors.drafts.get().isEmpty)
        // "Try Again" is a click on the card as it is now.
        try await rig.approve(key)
        await rig.wait(key, .done)
        #expect(rig.calls.count == 2)
    }

    @Test func theShownAccountIsTheOneThatSends() async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        let accounts = ["a", "b"].map {
            ActionAccount(
                id: $0, connectorID: ConnectorID(rawValue: "google"), appName: "Google", address: "\($0)@example.com")
        }
        rig.connectors.accounts.update { $0 = accounts }
        let key = try rig.detect()
        let revision = try await rig.card(key).revision
        // One that is no longer there: the card's normal failure, never another account, nothing written.
        let before = try ActionsRig.dump(rig.store)
        #expect(try await rig.source.approve(key, revision: revision, shownAccountID: "gone") == .notConnected)
        #expect(try ActionsRig.dump(rig.store) == before && rig.calls.isEmpty)
        _ = try await rig.source.approve(key, revision: revision, shownAccountID: "b")
        await rig.wait(key, .done)
        #expect(rig.calls.first?.account == accounts[1])
    }

    @Test(arguments: [
        (ConnectionStatusSummary.State.notConnected, ActionState.notConnected),
        (.needsUpdate, .notConnected), (.expired, .signInExpired),
    ])
    func anAppThatIsNotConnectedGetsNothing(status: ConnectionStatusSummary.State, state: ActionState) async throws {
        let rig = try RunRig()
        let key = try rig.detect()
        let shown = try await rig.card(key).revision
        rig.connectors.connection.update { $0 = status }
        #expect(try await rig.card(key).state == state, "the card says it (D16)")
        let before = try ActionsRig.dump(rig.store)
        #expect(try await rig.source.approve(key, revision: shown, shownAccountID: nil) == state)
        #expect(try ActionsRig.dump(rig.store) == before && rig.calls.isEmpty && rig.clock.sleepCalls == 0)
    }

    @Test(arguments: [
        ("state = 'failed', failure = 'notFound'", ActionState.failed(.notFound)),
        ("state = 'failed', failure = 'schemaChanged'", .failed(.schemaChanged)),
        ("state = 'failed', failure = 'unsupportedField:Secret'", .failed(.unsupportedField("Secret"))),
    ])
    func aFailureThatBlocksApprovalStays(assignment: String, state: ActionState) async throws {
        let rig = try RunRig()
        let key = try rig.detect()
        try rig.store.write { try $0.execute(sql: "UPDATE meeting_action SET \(assignment)") }
        #expect(try await rig.approve(key) == state)
        #expect(rig.clock.sleepCalls == 0 && rig.calls.isEmpty)
    }

    /// A retry is checked like the first click.
    @Test func aFailedCardThatLacksSomethingAsks() async throws {
        let rig = try RunRig()
        let key = try rig.detect(fields: [StoredActionField(id: subject, type: .text, value: .empty)])
        try rig.store.write {
            try $0.execute(sql: "UPDATE meeting_action SET state = 'failed', failure = 'offline'")
        }
        #expect(try await rig.approve(key) == .needsYou)
        #expect(rig.clock.sleepCalls == 0 && rig.calls.isEmpty)
    }

    @Test func whatTheCallReportsOnTheWayIsStored() async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        rig.connectors.reports.update { $0 = .enabledInZapier }
        let key = try rig.detect()
        try await rig.approve(key)
        await rig.wait(key, .done)
        #expect(rig.connectors.checkpoints.get() == [true])
        #expect(try rig.store.action(uuid: key.id)?.flags.enabledInZapier == true)
    }

    @Test func switchingOffWaitsForACallUnderWayButNotForGood() async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        let gate = Latch()
        rig.connectors.gate.update { $0 = gate }
        let key = try rig.detect()
        try await rig.approve(key)
        await rig.connectors.entered.wait(atLeast: 1)
        let source = rig.source
        let off = Task { await source.shutDown() }
        await rig.clock.waitForSleepers(1)
        gate.open()
        await off.value
        #expect(try rig.store.action(uuid: key.id)?.state == .done, "the answer was stored before it returned")

        await rig.source.start()
        let stuck = Latch()
        rig.connectors.gate.update { $0 = stuck }
        try rig.store.write {
            try $0.execute(sql: "UPDATE meeting_action SET state = 'ready', receipt_json = NULL, started_at = NULL")
        }
        try await rig.approve(key)
        await rig.connectors.entered.wait(atLeast: 2)
        let offAgain = Task { await source.shutDown() }
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: ActionRuns.shutdownLimit)
        await offAgain.value
        #expect(try rig.store.action(uuid: key.id)?.state == .running)
        stuck.open()
        await rig.wait(key, .done)
    }

    /// The plugin's own wiring: switching it off (a quit does the same) puts a held card back, and switching it on
    /// lets clicks start again.
    @Test func deactivatingThePluginEndsItsCountdowns() async throws {
        let connectors = ActingConnectors()
        // On the real clock of the plugin: long enough never to end here.
        connectors.holdLength.update { $0 = .seconds(600) }
        let harness = try MeetingsHarness(connectors: connectors)
        let plugin = MeetingsPlugin(context: harness.context)
        try await plugin.activate()
        let store = try #require(plugin.library.store)
        // Of today: an old meeting is deleted by age when the plugin comes on.
        let meeting = try store.insertMeeting(uuid: "m-1", startedAt: .now, speechModelID: "m", status: .ready)
        let uuid = try #require(
            try store.insertManualAction(
                meeting,
                content: NewActionContent(
                    kind: .task, connector: ConnectorID(rawValue: "google"), title: "Send",
                    fields: [StoredActionField(id: subject, type: .text, value: .text("Offer"))]),
                at: .now))
        let key = ActionKey(pluginID: "meetings", id: uuid)
        let note = NoteKey(pluginID: "meetings", id: "m-1")
        let revision = try #require(try await plugin.actionSource.actions(for: note).first).revision
        _ = try await plugin.actionSource.approve(key, revision: revision, shownAccountID: nil)
        #expect(try store.action(uuid: uuid)?.state == .holding)

        await plugin.deactivate()
        try await plugin.activate()
        let reopened = try #require(plugin.library.store)
        #expect(try reopened.action(uuid: uuid)?.state == .ready)
        // The card is as it was before, so a click made now counts, also from a window that was not redrawn.
        #expect(try await plugin.actionSource.actions(for: note).first?.revision == revision)
        _ = try await plugin.actionSource.approve(key, revision: revision, shownAccountID: nil)
        #expect(try reopened.action(uuid: uuid)?.state == .holding)
        await plugin.deactivate()
        #expect(connectors.calls.get().isEmpty)
    }

    // MARK: A click holds only until the next decision

    /// An Approve whose answer from the app is slow: it has read the card and waits. Later calls are answered.
    private func clickThatWaits(
        _ rig: RunRig, _ key: ActionKey, account: String? = nil, draft: Bool = false
    ) async throws -> (task: Task<ActionState, any Error>, answer: Latch) {
        let revision = try await rig.card(key).revision
        let gate = Latch()
        rig.connectors.statusGate.update { $0 = gate }
        let (source, waiting) = (rig.source, rig.connectors.statusEntered.count)
        let task = Task {
            if draft { return try await source.openAsDraft(key, revision: revision, shownAccountID: account) }
            return try await source.approve(key, revision: revision, shownAccountID: account)
        }
        await rig.connectors.statusEntered.wait(atLeast: waiting + 1)
        rig.connectors.statusGate.update { $0 = nil }
        return (task, gate)
    }

    private func expectNothingSent(_ rig: RunRig, sourceLocation: SourceLocation = #_sourceLocation) async {
        await rig.runs.settleCalls()
        #expect(await rig.runs.holdCount == 0, sourceLocation: sourceLocation)
        #expect(rig.calls.isEmpty && rig.connectors.drafts.get().isEmpty, sourceLocation: sourceLocation)
    }

    /// Two windows. One click waits for the app; a second one holds the card; Undo. The first was made before the
    /// Undo, so it holds nothing.
    @Test func undoBetweenTwoClicksLeavesNothingForTheOther() async throws {
        let rig = try RunRig()
        let key = try rig.detect()
        let waiting = try await clickThatWaits(rig, key)
        try await rig.approve(key)
        await rig.clock.waitForSleepers(1)
        try await rig.source.undo(key)
        waiting.answer.open()
        #expect(try await waiting.task.value == .ready)
        await expectNothingSent(rig)
    }

    /// Undo with nothing to undo (the countdown of another window just ended without a call) is a decision too.
    @Test(arguments: [false, true])
    func undoWithNothingHeldVoidsAClickThatWaits(draft: Bool) async throws {
        let rig = try RunRig()
        let key = try rig.detect()
        let click = try await clickThatWaits(rig, key, draft: draft)
        await #expect(throws: MeetingActionSourceError.unavailable) { try await rig.source.undo(key) }
        click.answer.open()
        #expect(try await click.task.value == .ready)
        await expectNothingSent(rig)
    }

    /// The write of the decision fails: the older click is void all the same.
    @Test(arguments: ["undo", "dismiss", "edit"])
    func aDecisionThatCannotBeWrittenVoidsAClickThatWaits(decision: String) async throws {
        let rig = try RunRig()
        let key = try rig.detect()
        let click = try await clickThatWaits(rig, key)
        try rig.store.write {
            try $0.execute(
                sql: """
                    CREATE TRIGGER broken BEFORE UPDATE ON meeting_action
                    BEGIN SELECT RAISE(ABORT, 'synthetic'); END
                    """)
        }
        await #expect(throws: MeetingActionSourceError.self) {
            switch decision {
            case "undo": try await rig.source.undo(key)
            case "dismiss": try await rig.source.dismiss(key)
            default: try await rig.source.edit(key, field: subject, value: .text("Another"))
            }
        }
        try rig.store.write { try $0.execute(sql: "DROP TRIGGER broken") }
        click.answer.open()
        #expect(try await click.task.value == .ready)
        await expectNothingSent(rig)
    }

    @Test(arguments: [false, true])
    func switchingOffAndOnDuringAClickSendsNothing(draft: Bool) async throws {
        let rig = try RunRig()
        let key = try rig.detect()
        let click = try await clickThatWaits(rig, key, draft: draft)
        await rig.source.shutDown()
        await rig.source.start()
        click.answer.open()
        #expect(try await click.task.value == .ready)
        await expectNothingSent(rig)
        // A click made now holds the card.
        try await rig.approve(key)
        #expect(await rig.runs.holdCount == 1)
    }

    @Test(arguments: [false, true])
    func dismissAndRestoreDuringAClickSendNothing(draft: Bool) async throws {
        let rig = try RunRig()
        let key = try rig.detect()
        let click = try await clickThatWaits(rig, key, draft: draft)
        try await rig.source.dismiss(key)
        try await rig.source.restore(key)
        click.answer.open()
        #expect(try await click.task.value == .ready)
        await expectNothingSent(rig)
    }

    /// Another window changes the card while Approve waits for the app: the transaction that would hold it sees
    /// another card than the one clicked.
    @Test func anEditWhileAClickWaitsSendsNothing() async throws {
        let rig = try RunRig()
        let key = try rig.detect()
        let click = try await clickThatWaits(rig, key)
        try await rig.source.edit(key, field: subject, value: .text("Another"))
        click.answer.open()
        #expect(try await click.task.value == .ready)
        await expectNothingSent(rig)
    }

    /// Of two clicks that wait on one card the later one counts, whichever answer comes first: it may name another
    /// account.
    @Test(arguments: [false, true])
    func theLaterOfTwoClicksSends(earlierAnswersFirst: Bool) async throws {
        let rig = try RunRig()
        let accounts = ["a", "b"].map {
            ActionAccount(
                id: $0, connectorID: ConnectorID(rawValue: "google"), appName: "Google", address: "\($0)@example.com")
        }
        rig.connectors.accounts.update { $0 = accounts }
        let key = try rig.detect()
        let first = try await clickThatWaits(rig, key, account: "a")
        let second = try await clickThatWaits(rig, key, account: "b")
        for click in earlierAnswersFirst ? [first, second] : [second, first] {
            click.answer.open()
            _ = try await click.task.value
        }
        await rig.finishHold(key)
        #expect(rig.calls.map(\.account) == [accounts[1]])
    }

    /// A draft is a click in the same order: the later click on the card is the draft, so nothing is held.
    @Test func aLaterDraftTakesTheTurnOfAWaitingApprove() async throws {
        let rig = try RunRig()
        let key = try rig.detect()
        let approve = try await clickThatWaits(rig, key)
        let draft = try await clickThatWaits(rig, key, draft: true)
        approve.answer.open()
        #expect(try await approve.task.value == .ready)
        await expectNothingSent(rig)
        draft.answer.open()
        _ = try await draft.task.value
        #expect(rig.connectors.drafts.get().count == 1 && rig.calls.isEmpty)
    }

    /// A window that was not redrawn shows another card: a click there takes nothing from one that is current.
    @Test func aClickOnAStaleCardDoesNotDisplaceACurrentOne() async throws {
        let rig = try RunRig()
        let key = try rig.detect()
        let stale = try await rig.card(key).revision
        try await rig.source.edit(key, field: subject, value: .text("Another"))
        let current = try await clickThatWaits(rig, key)
        #expect(try await rig.source.approve(key, revision: stale, shownAccountID: nil) == .ready)
        current.answer.open()
        guard case .holding = try await current.task.value else {
            Issue.record("the current click holds the card")
            return
        }
        await rig.finishHold(key)
        #expect(rig.calls.count == 1)
    }

    /// Clicks on a card that counts down change nothing and take nothing from it: a second Approve and a draft are no
    /// decisions.
    @Test func clicksOnACountingCardLeaveItsCountdown() async throws {
        let rig = try RunRig()
        let key = try rig.detect()
        try await rig.approve(key)
        await rig.clock.waitForSleepers(1)
        let revision = try await rig.card(key).revision
        _ = try await rig.source.approve(key, revision: revision, shownAccountID: nil)
        _ = try await rig.source.openAsDraft(key, revision: revision, shownAccountID: nil)
        await rig.finishHold(key)
        #expect(rig.calls.count == 1 && rig.connectors.drafts.get().isEmpty)
    }

    /// The countdown asks about Undo itself, so one that ends before `cancel` has run sends nothing.
    @Test func aCountdownThatEndsAfterUndoWasPressedSendsNothing() async throws {
        let rig = try RunRig()
        let key = try rig.detect()
        try await rig.approve(key)
        await rig.clock.waitForSleepers(1)
        rig.rig.library.actionGate.pressUndo(key.id)
        rig.clock.advance(by: .seconds(6))
        await rig.source.settleTimers()
        #expect(rig.calls.isEmpty)
        // The card is still Undo's to put back.
        try await rig.source.undo(key)
        #expect(try rig.store.action(uuid: key.id)?.state == .ready && rig.calls.isEmpty)
    }

    @Test(arguments: [false, true])
    func sleepVoidsAClickThatWaits(draft: Bool) async throws {
        let rig = try RunRig()
        let key = try rig.detect()
        let click = try await clickThatWaits(rig, key, draft: draft)
        await rig.source.willSleep().value
        click.answer.open()
        #expect(try await click.task.value == .ready)
        await expectNothingSent(rig)
    }

    /// Sleep puts a held card back at once. A countdown that ends on time all the same sends nothing.
    @Test(arguments: [true, false])
    func sleepEndsACountdownWithNothingSent(putBackFirst: Bool) async throws {
        let rig = try RunRig()
        let key = try rig.detect()
        try await rig.approve(key)
        await rig.clock.waitForSleepers(1)
        let back = rig.source.willSleep()
        if !putBackFirst { rig.clock.advance(by: .seconds(6)) }
        await back.value
        #expect(await rig.runs.holdCount == 0)
        // Whatever still counts would end here.
        rig.clock.advance(by: .seconds(6))
        await rig.source.settleTimers()
        await expectNothingSent(rig)
        #expect(try rig.store.action(uuid: key.id)?.state == .ready)
    }

    // MARK: A card that asks

    @Test(arguments: ["file", "claim"])
    func aCardThatAsksIsNeitherSentNorHandedOver(question: String) async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        let key =
            question == "file"
            ? try rig.detect(flags: ActionFlags(needsFile: true))
            : try rig.detect(fields: [
                StoredActionField(id: subject, type: .text, value: .text("W załączeniu oferta"))
            ])
        #expect(try await rig.card(key).state == .needsYou)
        #expect(try await rig.approve(key) == .needsYou)
        let revision = try await rig.card(key).revision
        #expect(try await rig.source.openAsDraft(key, revision: revision, shownAccountID: nil) == .needsYou)
        await expectNothingSent(rig)
        #expect(try rig.store.action(uuid: key.id)?.state == .ready, "the question is not written into the row")
    }

    /// The question is asked again by the transaction that starts the card: it appears while the click waits, on a
    /// card whose revision stays.
    @Test(arguments: [false, true])
    func aQuestionThatAppearsWhileAClickWaitsStopsIt(draft: Bool) async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        let key = try rig.detect()
        let click = try await clickThatWaits(rig, key, draft: draft)
        try rig.store.write {
            try $0.execute(
                sql: "UPDATE meeting_action SET flags_json = json_set(flags_json, '$.needsFile', json('true'))")
        }
        click.answer.open()
        #expect(try await click.task.value == .needsYou)
        await expectNothingSent(rig)
    }

    /// The same with `ActionFileReady` on, where a mail with a file stands ready: the file that appears while a click
    /// waits still stops that click, for it would send the mail or open it with nothing said about the file.
    @Test(arguments: [false, true])
    func aFileThatAppearsWhileAClickWaitsStopsItWhenSuchMailsAreReady(draft: Bool) async throws {
        let rig = try RunRig(readiesFileMail: true)
        rig.connectors.holdLength.update { $0 = nil }
        let key = try rig.detect()
        let click = try await clickThatWaits(rig, key, draft: draft)
        try rig.store.write {
            try $0.execute(
                sql: "UPDATE meeting_action SET flags_json = json_set(flags_json, '$.needsFile', json('true'))")
        }
        click.answer.open()
        _ = try await click.task.value
        await expectNothingSent(rig)
        #expect(try await rig.card(key).state == .ready)
    }

    /// A failed card whose text now says a file is attached asks before it is tried again.
    @Test func aFailedCardThatCameToClaimAFileIsNotRetried() async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        rig.connectors.ends.update { $0 = [.failed(.offline)] }
        let key = try rig.detect()
        try await rig.approve(key)
        await rig.wait(key, .failed)
        try await rig.source.edit(key, field: subject, value: .text("W załączeniu oferta"))
        rig.clock.advance(by: .seconds(1))
        #expect(try await rig.approve(key) == .needsYou)
        let revision = try await rig.card(key).revision
        #expect(try await rig.source.openAsDraft(key, revision: revision, shownAccountID: nil) == .needsYou)
        await rig.runs.settleCalls()
        #expect(rig.calls.count == 1 && rig.connectors.drafts.get().isEmpty)
    }

    // MARK: Sleep and the wall clock

    /// The Mac slept through the end of the countdown: there was no time left to press Undo, so nothing is sent.
    @Test func aCountdownThatEndsLongAfterItsDeadlineSendsNothing() async throws {
        let rig = try RunRig()
        let key = try rig.detect()
        try await rig.approve(key)
        await rig.clock.waitForSleepers(1)
        rig.drift.update { $0 = 60 }
        rig.clock.advance(by: .seconds(6))
        await rig.wait(key, .ready)
        #expect(rig.calls.isEmpty)
    }

    @Test func aCountdownThatEndsAFewMomentsLateStillSends() async throws {
        let rig = try RunRig()
        let key = try rig.detect()
        try await rig.approve(key)
        await rig.clock.waitForSleepers(1)
        rig.drift.update { $0 = 1.5 }
        await rig.finishHold(key)
        #expect(rig.calls.count == 1)
    }

    /// The hold is measured by the sleep: a wall clock set back meanwhile does not leave the card counting for good.
    @Test func aWallClockSetBackStillEndsTheCountdown() async throws {
        let rig = try RunRig()
        let key = try rig.detect()
        try await rig.approve(key)
        await rig.clock.waitForSleepers(1)
        rig.drift.update { $0 = -3600 }
        await rig.finishHold(key)
        #expect(rig.calls.count == 1)
    }

    /// Two failures with the same code are two cards to a click: the one made before the second try sends nothing.
    @Test func aClickMadeBeforeTheSecondOfTwoEqualFailuresSendsNothing() async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        rig.connectors.ends.update { $0 = [.failed(.offline), .failed(.offline)] }
        let key = try rig.detect()
        try await rig.approve(key)
        await rig.wait(key, .failed)
        let afterTheFirst = try await rig.card(key).revision
        rig.clock.advance(by: .seconds(1))
        _ = try await rig.source.approve(key, revision: afterTheFirst, shownAccountID: nil)
        await rig.connectors.entered.wait(atLeast: 2)
        await rig.wait(key, .failed)
        #expect(try await rig.source.approve(key, revision: afterTheFirst, shownAccountID: nil) == .failed(.offline))
        #expect(rig.calls.count == 2)
    }

    /// The app is quitting: the countdown ends before the plugin is stopped, and nothing is sent.
    @Test func nothingIsSentOnceTheAppIsQuitting() async throws {
        let rig = try RunRig()
        let key = try rig.detect()
        try await rig.approve(key)
        await rig.clock.waitForSleepers(1)
        rig.source.prepareForQuit()
        rig.clock.advance(by: .seconds(6))
        await rig.source.settleTimers()
        await rig.source.shutDown()
        #expect(rig.calls.isEmpty)
        #expect(try rig.store.action(uuid: key.id)?.state == .ready)
    }

    @Test func nothingStartsAfterQuit() async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        let key = try rig.detect()
        rig.source.prepareForQuit()
        #expect(try await rig.approve(key) == .ready)
        let revision = try await rig.card(key).revision
        #expect(try await rig.source.openAsDraft(key, revision: revision, shownAccountID: nil) == .ready)
        await rig.source.shutDown()
        #expect(rig.calls.isEmpty && rig.connectors.drafts.get().isEmpty)
    }

    /// A draft asked for just before "Quit" does not open after it.
    @Test func aDraftStillBeingPreparedDoesNotOpenAfterQuit() async throws {
        let rig = try RunRig()
        let key = try rig.detect()
        let revision = try await rig.card(key).revision
        let gate = Latch()
        rig.connectors.statusGate.update { $0 = gate }
        let source = rig.source
        let draft = Task { try await source.openAsDraft(key, revision: revision, shownAccountID: nil) }
        await rig.connectors.statusEntered.wait(atLeast: 1)
        rig.source.prepareForQuit()
        rig.connectors.statusGate.update { $0 = nil }
        gate.open()
        #expect(try await draft.value == .ready)
        #expect(rig.connectors.drafts.get().isEmpty)
    }

    /// The invitation of a finished event is a draft too.
    @Test func anInvitationStillBeingPreparedDoesNotOpenAfterQuit() async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        rig.connectors.ends.update {
            $0 = [.done(ActionReceipt(remoteID: "evt", completedAt: origin, invitationMissing: true))]
        }
        let key = try rig.detect(kind: .event)
        try await rig.approve(key)
        await rig.wait(key, .done)
        let click = try await clickThatWaits(rig, key, draft: true)
        rig.source.prepareForQuit()
        click.answer.open()
        _ = try await click.task.value
        #expect(rig.connectors.drafts.get().isEmpty)
    }

    /// Sleep is heard through the plugin while actions are released, from its own centre, and not once it is off.
    @Test(arguments: [true, false])
    func thePluginHearsSleepOnlyWithActionsOn(released: Bool) async throws {
        let connectors = ActingConnectors()
        // On the real clock of the plugin: long enough never to end here.
        connectors.holdLength.update { $0 = .seconds(600) }
        let harness = try MeetingsHarness(connectors: connectors)
        let center = NotificationCenter()
        var system = MeetingsSystem.standard
        system.makeSleepCenter = { center }
        let plugin = MeetingsPlugin(
            context: harness.context, authorizer: FakeAuthorizer(.granted), system: system,
            adjustActionsDependencies: { $0.isReleased = released })
        try await plugin.activate()
        let store = try #require(plugin.library.store)
        let meeting = try store.insertMeeting(uuid: "m-1", startedAt: .now, speechModelID: "m", status: .ready)
        let uuid = try #require(
            try store.insertManualAction(
                meeting,
                content: NewActionContent(
                    kind: .task, connector: ConnectorID(rawValue: "google"), title: "Send",
                    fields: [StoredActionField(id: subject, type: .text, value: .text("Offer"))]),
                at: .now))
        let key = ActionKey(pluginID: "meetings", id: uuid)
        let note = NoteKey(pluginID: "meetings", id: "m-1")
        let revision = try #require(try await plugin.actionSource.actions(for: note).first).revision
        _ = try await plugin.actionSource.approve(key, revision: revision, shownAccountID: nil)

        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        if released {
            await pollUntil("the card to be back") { (try? store.action(uuid: uuid))??.state == .ready }
        }
        #expect(await plugin.actionSource.holdCount() == (released ? 0 : 1))
        await plugin.deactivate()
        #expect(connectors.calls.get().isEmpty)
    }

    /// The shell tells the plugin, not its source.
    @Test func quittingThroughThePluginStartsNothing() async throws {
        let connectors = ActingConnectors()
        connectors.holdLength.update { $0 = nil }
        let harness = try MeetingsHarness(connectors: connectors)
        let plugin = MeetingsPlugin(context: harness.context)
        try await plugin.activate()
        let store = try #require(plugin.library.store)
        let meeting = try store.insertMeeting(uuid: "m-1", startedAt: .now, speechModelID: "m", status: .ready)
        let uuid = try #require(
            try store.insertManualAction(
                meeting,
                content: NewActionContent(
                    kind: .task, connector: ConnectorID(rawValue: "google"), title: "Send",
                    fields: [StoredActionField(id: subject, type: .text, value: .text("Offer"))]),
                at: .now))
        let note = NoteKey(pluginID: "meetings", id: "m-1")
        let revision = try #require(try await plugin.actionSource.actions(for: note).first).revision

        plugin.prepareForQuit()
        let key = ActionKey(pluginID: "meetings", id: uuid)
        #expect(try await plugin.actionSource.approve(key, revision: revision, shownAccountID: nil) == .ready)
        await plugin.deactivate()
        #expect(connectors.calls.get().isEmpty)
    }

    // MARK: Undo that cannot be written

    /// Whatever the database does, nothing is sent after Undo.
    @Test func anUndoThatCannotBeWrittenStillSendsNothing() async throws {
        let rig = try RunRig()
        let key = try rig.detect()
        try await rig.approve(key)
        await rig.clock.waitForSleepers(1)
        try rig.store.write {
            try $0.execute(
                sql: """
                    CREATE TRIGGER no_way_back BEFORE UPDATE ON meeting_action WHEN NEW.state = 'ready'
                    BEGIN SELECT RAISE(ABORT, 'synthetic'); END
                    """)
        }
        await #expect(throws: MeetingActionSourceError.storeUnavailable) { try await rig.source.undo(key) }
        await rig.clock.waitForCancelledSleeps(1)
        rig.clock.advance(by: .seconds(6))
        #expect(rig.calls.isEmpty)
        try rig.store.write { try $0.execute(sql: "DROP TRIGGER no_way_back") }
        try await rig.source.undo(key)
        #expect(try rig.store.action(uuid: key.id)?.state == .ready && rig.calls.isEmpty)
    }

    // MARK: A sign-in that came back

    @Test(arguments: [
        (ActionFailure.signInExpired, ConnectionStatusSummary.State.expired, ActionState.signInExpired),
        (.notConnected, .notConnected, .notConnected),
    ])
    func aSignInFailureEndsWithTheNextConnection(
        failure: ActionFailure, status: ConnectionStatusSummary.State, shown: ActionState
    ) async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        rig.connectors.ends.update { $0 = [.failed(failure)] }
        let key = try rig.detect()
        try await rig.approve(key)
        await rig.wait(key, .failed)
        rig.connectors.connection.update { $0 = status }
        #expect(try await rig.card(key).state == shown)
        rig.connectors.connection.update { $0 = .connected }
        #expect(try await rig.card(key).state == .ready)
        rig.clock.advance(by: .seconds(1))
        try await rig.approve(key)
        await rig.wait(key, .done)
        #expect(rig.calls.count == 2)
    }

    // MARK: An answer that comes late

    /// The plugin went off and on while the call was out: what the app then says it made is made.
    @Test(arguments: [false, true])
    func aSuccessThatComesAfterAReopenIsStored(dismissed: Bool) async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        let gate = Latch()
        rig.connectors.gate.update { $0 = gate }
        let key = try rig.detect(kind: .task)
        try await rig.approve(key)
        await rig.connectors.entered.wait(atLeast: 1)
        rig.rig.library.close()
        rig.rig.library.open()
        #expect(try await rig.card(key).state == .unknownOutcome)
        // What is out stays as it left: the card cannot be changed under it.
        await #expect(throws: MeetingActionSourceError.notEditable) {
            try await rig.source.edit(key, field: subject, value: .text("Another"))
        }
        // Meanwhile Try Again does nothing: the call is still out.
        _ = try await rig.approve(key)
        if dismissed { try await rig.source.dismiss(key) }
        gate.open()
        await rig.wait(key, .done)
        let card = try await rig.card(key)
        #expect(!card.unconfirmedEarlierTry, "the only try went through")
        #expect(rig.calls.count == 1)
    }

    @Test func aSuccessThatComesWhileThePluginIsOffIsStoredWhenItComesBack() async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        let gate = Latch()
        rig.connectors.gate.update { $0 = gate }
        let key = try rig.detect(kind: .task)
        try await rig.approve(key)
        await rig.connectors.entered.wait(atLeast: 1)
        let source = rig.source
        let off = Task { await source.shutDown() }
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: ActionRuns.shutdownLimit)
        await off.value
        rig.rig.library.close()
        gate.open()
        // Waits for the call, which now finds no library.
        await source.shutDown()
        rig.rig.library.open()
        await #expect(throws: MeetingActionSourceError.notEditable) {
            try await source.edit(key, field: subject, value: .text("Another"))
        }
        await source.start()
        #expect(try rig.store.action(uuid: key.id)?.state == .done)
    }

    /// An earlier try that nobody confirmed may still have made a second one: its warning stays.
    @Test func aLateSuccessKeepsTheWarningOfAnEarlierTry() async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        rig.connectors.ends.update { $0 = [.failed(.unknownOutcome)] }
        let key = try rig.detect(kind: .task)
        try await rig.approve(key)
        await rig.wait(key, .unknownOutcome)
        let gate = Latch()
        rig.connectors.gate.update { $0 = gate }
        rig.clock.advance(by: .seconds(1))
        try await rig.approve(key)
        await rig.connectors.entered.wait(atLeast: 2)
        rig.rig.library.close()
        rig.rig.library.open()
        gate.open()
        await rig.wait(key, .done)
        #expect(try await rig.card(key).unconfirmedEarlierTry)
        // The first try may still have made one of its own, so Undo does not call the card ready.
        try await rig.source.undo(key)
        #expect(try await rig.card(key).state == .unknownOutcome)
    }

    /// The same after a countdown, which starts the call by another path.
    @Test func aLateSuccessAfterACountdownKeepsTheWarningOfAnEarlierTry() async throws {
        let rig = try RunRig()
        rig.connectors.ends.update { $0 = [.failed(.unknownOutcome)] }
        let key = try rig.detect(kind: .task)
        try await rig.approve(key)
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: .seconds(6))
        await rig.wait(key, .unknownOutcome)
        let gate = Latch()
        rig.connectors.gate.update { $0 = gate }
        try await rig.approve(key)
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: .seconds(6))
        await rig.connectors.entered.wait(atLeast: 2)
        rig.rig.library.close()
        rig.rig.library.open()
        gate.open()
        await rig.wait(key, .done)
        #expect(try await rig.card(key).unconfirmedEarlierTry)
        try await rig.source.undo(key)
        #expect(try await rig.card(key).state == .unknownOutcome)
    }

    /// Two writes of a success fail in a row: the answer is still not asked for a second time.
    @Test func aSuccessThatCannotBeWrittenIsNotSentAgain() async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        let gate = Latch()
        rig.connectors.gate.update { $0 = gate }
        let key = try rig.detect(kind: .task)
        try await rig.approve(key)
        await rig.connectors.entered.wait(atLeast: 1)
        try rig.store.write {
            try $0.execute(
                sql: """
                    CREATE TRIGGER no_done BEFORE UPDATE ON meeting_action WHEN NEW.state = 'done'
                    BEGIN SELECT RAISE(ABORT, 'synthetic'); END
                    """)
        }
        gate.open()
        await rig.source.shutDown()
        rig.rig.library.close()
        rig.rig.library.open()
        await rig.source.start()
        #expect(try await rig.card(key).state == .unknownOutcome)
        #expect(try await rig.approve(key) == .unknownOutcome)
        await #expect(throws: MeetingActionSourceError.notEditable) {
            try await rig.source.edit(key, field: subject, value: .text("Another"))
        }
        #expect(rig.calls.count == 1)
        try rig.store.write { try $0.execute(sql: "DROP TRIGGER no_done") }
        await rig.source.shutDown()
        await rig.source.start()
        #expect(try rig.store.action(uuid: key.id)?.state == .done)
    }

    // MARK: A draft under way, and an account that is gone

    @Test func aCardCannotBeChangedWhileItsDraftOpens() async throws {
        let rig = try RunRig()
        let gate = Latch()
        rig.connectors.draftGate.update { $0 = gate }
        let key = try rig.detect()
        let revision = try await rig.card(key).revision
        let source = rig.source
        let draft = Task { try await source.openAsDraft(key, revision: revision, shownAccountID: nil) }
        await rig.connectors.draftEntered.wait(atLeast: 1)
        await #expect(throws: MeetingActionSourceError.notEditable) {
            try await rig.source.edit(key, field: subject, value: .text("Another"))
        }
        gate.open()
        _ = try await draft.value
        let sent = try #require(rig.connectors.drafts.get().first?.values.first { $0.id == subject })
        #expect(try await rig.card(key).fields.first { $0.id == subject }?.value == sent.value)
    }

    /// The account the user picked is gone: nothing is sent, and never without an account.
    @Test func aChosenAccountThatIsGoneSendsNothing() async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        let accounts = ["a", "b"].map {
            ActionAccount(
                id: $0, connectorID: ConnectorID(rawValue: "google"), appName: "Google", address: "\($0)@example.com")
        }
        rig.connectors.accounts.update { $0 = accounts }
        let key = try rig.detect()
        #expect(try await rig.source.chooseAccount(key, "b").notice == nil)
        #expect(try await rig.card(key).notice == nil)
        rig.connectors.accounts.update { $0 = [accounts[0]] }
        #expect(try await rig.approve(key) == .notConnected)
        #expect(rig.calls.isEmpty)
        rig.connectors.accounts.update { $0 = accounts }
        // A screen that names none still sends from the one the user picked.
        try await rig.approve(key)
        await rig.wait(key, .done)
        #expect(rig.calls.first?.account == accounts[1])
    }

    @Test(arguments: [true, false])
    func whatAnEarlierTryMadeIsSaidOnTheFinishedCard(_ isEarlier: Bool) async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        rig.connectors.ends.update {
            $0 = [.done(ActionReceipt(remoteID: "made-1", completedAt: origin, holdsEarlierContent: isEarlier))]
        }
        let key = try rig.detect(kind: .task)
        try await rig.approve(key)
        await rig.wait(key, .done)
        // Read from the store again, as after a restart.
        rig.rig.library.close()
        rig.rig.library.open()
        guard case .done(let receipt) = try await rig.card(key).state else {
            Issue.record("not done")
            return
        }
        let note = receipt.note.map { String(localized: $0) }
        #expect((note != nil) == isEarlier)
        if isEarlier { #expect(note?.contains("Google") == true) }
    }

    // MARK: Undo of a finished card

    /// What somebody changed in the app since stays there: the card stays done and the screen is told why.
    @Test func whatChangedSinceItWasMadeKeepsTheCardDone() async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        let key = try rig.detect(kind: .task)
        try await rig.approve(key)
        await rig.wait(key, .done)
        rig.connectors.changedSince.update { $0 = true }
        await #expect(throws: ActionChangedSinceMade.self) { try await rig.source.undo(key) }
        #expect(try rig.store.action(uuid: key.id)?.state == .done)
        #expect(rig.connectors.removals.get().isEmpty)
        #expect(try await rig.card(key).canUndo)
    }

    @Test func undoOfAFinishedCardRemovesWhatItCreated() async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        let key = try rig.detect(kind: .task)
        #expect(try await !rig.card(key).canUndo)
        try await rig.approve(key)
        await rig.wait(key, .done)
        #expect(try await rig.card(key).canUndo)
        rig.connectors.removalFailure.update { $0 = .offline }
        await #expect(throws: MeetingActionSourceError.unavailable) { try await rig.source.undo(key) }
        #expect(try rig.store.action(uuid: key.id)?.state == .done)
        rig.connectors.removalFailure.update { $0 = nil }
        try await rig.source.undo(key)
        #expect(try await rig.card(key).state == .ready)
        #expect(try await !rig.card(key).canUndo)
        #expect(rig.connectors.removals.get() == ["made-1", "made-1"])
        await #expect(throws: MeetingActionSourceError.unavailable) { try await rig.source.undo(key) }
        #expect(rig.connectors.removals.get().count == 2)
    }

    /// Another account since the card was shown: nothing is sent, the card says so and waits for a new approval.
    @Test(arguments: [false, true])
    func anAccountChangedSinceIsSaidOnTheCard(_ duringTheCountdown: Bool) async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = duringTheCountdown ? .seconds(6) : nil }
        func account(_ id: String, _ address: String) -> ActionAccount {
            ActionAccount(id: id, connectorID: ConnectorID(rawValue: "google"), appName: "G", address: address)
        }
        let (first, second) = (account("1", "a@x.example"), account("2", "b@x.example"))
        rig.connectors.accounts.update { $0 = [first] }
        let key = try rig.detect(kind: .task)
        let seen = try await rig.card(key)
        #expect(seen.notice == nil)
        if duringTheCountdown {
            // The app refuses a draft of the former account.
            rig.connectors.ends.update { $0 = [.failed(.notConnected)] }
            try await rig.source.approve(key, revision: seen.revision, shownAccountID: nil)
            rig.connectors.accounts.update { $0 = [second] }
            await rig.clock.waitForSleepers(1)
            rig.clock.advance(by: .seconds(6))
            await rig.wait(key, .failed)
            #expect(rig.calls.map(\.account) == [first])
        } else {
            rig.connectors.accounts.update { $0 = [second] }
            let before = rig.changes
            #expect(try await rig.source.approve(key, revision: seen.revision, shownAccountID: nil) == .ready)
            #expect(rig.calls.isEmpty && rig.changes > before)
        }
        let waiting = try await rig.card(key)
        #expect(waiting.state == .ready && waiting.notice != nil)
        #expect(waiting.revision != seen.revision)
        rig.connectors.holdLength.update { $0 = nil }
        try await rig.approve(key)
        await rig.wait(key, .done)
        #expect(rig.calls.last?.account == second)
        #expect(try await rig.card(key).notice == nil)
    }

    /// A card whose last try did not go through can be approved again, so it says it too.
    @Test(arguments: [ActionFailure.rejected, .unknownOutcome])
    func aFailedCardSaysItsAccountChanged(_ failure: ActionFailure) async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        func account(_ address: String) -> ActionAccount {
            ActionAccount(id: address, connectorID: ConnectorID(rawValue: "google"), appName: "G", address: address)
        }
        rig.connectors.accounts.update { $0 = [account("a@x.example")] }
        rig.connectors.ends.update { $0 = [.failed(failure)] }
        let key = try rig.detect(kind: .task)
        try await rig.approve(key)
        await rig.wait(key, failure == .unknownOutcome ? .unknownOutcome : .failed)
        #expect(try await rig.card(key).notice == nil)
        rig.connectors.accounts.update { $0 = [account("b@x.example")] }
        #expect(try await rig.card(key).notice != nil)
    }

    /// The footer names who looks for actions, which is not always who writes the notes.
    @Test(arguments: [ClaudeNotesConsent.notesOnly, .everyChoiceCoversActions])
    func theDetectorIsNamedByTheChoiceForActions(consent: ClaudeNotesConsent) throws {
        let rig = try RunRig(notesConsent: consent)
        let named = { (choice: ActionsWriterPolicy.UserChoice) -> String in
            rig.rig.settings.setActionsWriterChoice(choice)
            return rig.source.detectorName
        }
        // The notes of this rig are Claude's: their choice names the actions' writer only where it covers them.
        #expect(named(.none) == (consent == .notesOnly ? "This Mac" : "Claude"))
        #expect(named(.thisMac) == "This Mac")
        #expect(named(.server) == "My server")
        rig.rig.settings.clearNotesProvider()
        #expect(named(.none) == "This Mac")
        #expect(named(.claude) == "Claude")
    }

    /// A card that shows no account goes with the one of its app, and its Undo is held to that one.
    @Test func aCardWithoutAnAccountLineKeepsTheAccountItWentWith() async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        let first = ActionAccount(
            id: "1", connectorID: ConnectorID(rawValue: "google"), appName: "Google", address: "a@x.example")
        let second = ActionAccount(
            id: "2", connectorID: ConnectorID(rawValue: "google"), appName: "Google", address: "b@x.example")
        rig.connectors.accounts.update { $0 = [first] }
        let key = try rig.detect(kind: .task)
        let seen = try await rig.card(key).revision
        // Another account is connected between the card and the click: nothing is sent.
        rig.connectors.accounts.update { $0 = [second] }
        #expect(try await rig.source.approve(key, revision: seen, shownAccountID: nil) == .ready)
        #expect(rig.calls.isEmpty)
        rig.connectors.accounts.update { $0 = [first] }
        try await rig.approve(key)
        await rig.wait(key, .done)
        #expect(rig.calls.first?.account == first)
        #expect(try rig.store.action(uuid: key.id)?.receipt?.account == first.address)
        // Whatever is connected by now, the removal names the account that made it.
        rig.connectors.accounts.update { $0 = [second] }
        try await rig.source.undo(key)
        #expect(rig.connectors.removalAccounts.get() == [first.address])
    }

    /// A card says that macOS refused access, which "Connect" cannot change, and where its app opens.
    @Test func aRefusedAppSaysSoAndACardHasItsAppsLink() async throws {
        let rig = try RunRig()
        let key = try rig.detect(kind: .event)
        let plain = try await rig.card(key)
        #expect(!plain.needsSystemSettings && plain.appLink == nil)
        let url = try #require(URL(string: "ical://"))
        rig.connectors.appURL.update { $0 = url }
        rig.connectors.connection.update { $0 = .notConnected }
        let apart = try await rig.card(key)
        #expect(apart.state == .notConnected && !apart.needsSystemSettings)
        #expect(apart.appLink?.url == url)
        rig.connectors.isDenied.update { $0 = true }
        #expect(try await rig.card(key).needsSystemSettings)
        // A card that still asks keeps asking, and says it once it lacks nothing else.
        let other = try RunRig()
        other.connectors.connection.update { $0 = .notConnected }
        other.connectors.isDenied.update { $0 = true }
        let asking = try await other.card(try other.detect(kind: .event, readiness: .needsYou))
        #expect(asking.state == .needsYou && !asking.needsSystemSettings)
    }

    /// Undo is offered only where something can be removed: never for a mail or a draft, nor without the app's id.
    @Test(arguments: [(ActionKind.mail, "made-1"), (.task, nil), (.event, nil)] as [(ActionKind, String?)])
    func noUndoIsOfferedWhereThereIsNothingToRemove(_ kind: ActionKind, _ remoteID: String?) async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        rig.connectors.ends.update { $0 = [.done(ActionReceipt(remoteID: remoteID, completedAt: origin))] }
        let key = try rig.detect(kind: kind)
        try await rig.approve(key)
        await rig.wait(key, .done)
        #expect(try await !rig.card(key).canUndo)
    }

    /// Offered only while the account that made the thing is the one connected.
    @Test func undoIsOfferedOnlyWithTheAccountThatMadeIt() async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        func account(_ address: String) -> ActionAccount {
            ActionAccount(id: address, connectorID: ConnectorID(rawValue: "google"), appName: "G", address: address)
        }
        rig.connectors.accounts.update { $0 = [account("a@x.example")] }
        let key = try rig.detect(kind: .task)
        try await rig.approve(key)
        await rig.wait(key, .done)
        #expect(try await rig.card(key).canUndo)
        rig.connectors.accounts.update { $0 = [account("b@x.example")] }
        #expect(try await !rig.card(key).canUndo)
        rig.connectors.accounts.update { $0 = [account("a@x.example")] }
        rig.connectors.connection.update { $0 = .expired }
        #expect(try await !rig.card(key).canUndo)
        rig.connectors.connection.update { $0 = .connected }
        #expect(try await rig.card(key).canUndo)
    }

    /// What a connector knows an earlier try by when the title no longer matches: the same id for every try of a card,
    /// after a change and after the next start, and another card's is another.
    @Test func everyTryOfACardSaysWhichCardItIs() async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        rig.connectors.ends.update { $0 = [.failed(.unknownOutcome), .failed(.rejected)] }
        _ = try rig.store.beginDetection(rig.meeting)
        let cards = ["Offer", "Recap"].map { title in
            DetectedAction(
                content: NewActionContent(
                    kind: .task, connector: ConnectorID(rawValue: "google"), title: title,
                    fields: [StoredActionField(id: subject, type: .text, value: .text(title))],
                    flags: ActionFlags(), readiness: .ready),
                evidence: ActionEvidence(
                    quote: "I will send it", segmentID: rig.segment, speakerID: rig.anna, speakerName: "Speaker 1",
                    speakerRole: .other),
                taskRef: nil)
        }
        let uuids = try #require(
            try rig.store.finishDetection(
                rig.meeting, actions: cards, writer: ActionsFixtureSet.claudeMark, promptVersion: "p",
                at: Date(timeIntervalSince1970: 2000)))
        let first = ActionKey(pluginID: "meetings", id: uuids[0])
        let second = ActionKey(pluginID: "meetings", id: uuids[1])
        try await rig.approve(first)
        await rig.wait(first, .unknownOutcome)
        try await rig.source.edit(first, field: subject, value: .text("Offer, corrected"))
        try await rig.approve(first)
        await rig.wait(first, .failed)
        rig.rig.library.close()
        rig.rig.library.open()
        try await rig.approve(first)
        await rig.wait(first, .done)
        try await rig.approve(second)
        await rig.wait(second, .done)
        #expect(rig.connectors.actionIDs.get() == [first.id, first.id, first.id, second.id])
        #expect(first.id != second.id)
    }

    /// A receipt stored before the calendar on this Mac stopped naming its events still has an id nothing can use.
    @Test func anOldReceiptOfThisMacsCalendarOffersNoUndo() async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        let key = try rig.detect(kind: .event)
        try await rig.approve(key)
        await rig.wait(key, .done)
        #expect(try await rig.card(key).canUndo)
        try rig.store.write { try $0.execute(sql: "UPDATE meeting_action SET connector = 'calendar.mac'") }
        #expect(try await !rig.card(key).canUndo)
    }

    /// An app that offers no removal (Calendar on this Mac) is left alone: the default answers `unsupported`.
    @Test func anAppWithoutUndoKeepsItsCardDone() async throws {
        let none = NoConnectors()
        await #expect(throws: ActionFailure.notConnected) {
            try await none.revert(kind: .event, connector: ConnectorID(rawValue: "calendar.mac"), remoteID: "e")
        }
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        rig.connectors.removalFailure.update { $0 = .unsupported }
        let key = try rig.detect(kind: .event)
        try await rig.approve(key)
        await rig.wait(key, .done)
        await #expect(throws: MeetingActionSourceError.unavailable) { try await rig.source.undo(key) }
        #expect(try rig.store.action(uuid: key.id)?.state == .done)
    }

    /// A removal the database could not record would leave a card that says it is done.
    @Test func undoOnANewerLibraryRemovesNothing() async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        let key = try rig.detect(kind: .task)
        try await rig.approve(key)
        await rig.wait(key, .done)
        try rig.store.write {
            try $0.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v99-synthetic-later')")
        }
        await #expect(throws: MeetingActionSourceError.readOnly) { try await rig.source.undo(key) }
        #expect(rig.connectors.removals.get().isEmpty)
    }

    /// A draft that could not be recorded would leave the card open, and every click would open one more.
    @Test(arguments: [false, true])
    func aDraftIsNotOpenedOnANewerLibrary(invitation: Bool) async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        rig.connectors.ends.update {
            $0 = [.done(ActionReceipt(remoteID: "evt", completedAt: origin, invitationMissing: true))]
        }
        let key = try rig.detect(kind: invitation ? .event : .mail)
        if invitation {
            try await rig.approve(key)
            await rig.wait(key, .done)
        }
        let revision = try await rig.card(key).revision
        try rig.store.write {
            try $0.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v99-synthetic-later')")
        }
        await #expect(throws: MeetingActionSourceError.readOnly) {
            try await rig.source.openAsDraft(key, revision: revision, shownAccountID: nil)
        }
        #expect(rig.connectors.drafts.get().isEmpty)
    }

    /// The card of an app that is not connected lacks nothing any more, and its row says so.
    @Test func anAnsweredCardOfADisconnectedAppIsStoredReady() async throws {
        let rig = try RunRig()
        let key = try rig.detect(
            readiness: .needsYou, fields: [StoredActionField(id: subject, type: .text, value: .empty)])
        rig.connectors.connection.update { $0 = .notConnected }
        let card = try await rig.source.edit(key, field: subject, value: .text("Offer"))
        #expect(card.state == .notConnected)
        #expect(try rig.store.action(uuid: key.id)?.state == .ready)
    }

    // MARK: Open as Draft and Copy Text

    @Test func openingAsADraftHandsTheCardOverOnce() async throws {
        let rig = try RunRig()
        let gate = Latch()
        rig.connectors.draftGate.update { $0 = gate }
        let key = try rig.detect()
        let revision = try await rig.card(key).revision
        let source = rig.source
        let first = Task { try await source.openAsDraft(key, revision: revision, shownAccountID: nil) }
        await rig.connectors.draftEntered.wait(atLeast: 1)
        // A second window meanwhile: neither a draft nor a countdown.
        #expect(try await rig.source.openAsDraft(key, revision: revision, shownAccountID: nil) == .ready)
        #expect(try await rig.source.approve(key, revision: revision, shownAccountID: nil) == .ready)
        gate.open()
        guard case .done(let summary) = try await first.value else {
            Issue.record("the card is done")
            return
        }
        #expect(String(localized: summary.line) == "Opened as a draft")
        #expect(rig.connectors.drafts.get().count == 1 && rig.calls.isEmpty && rig.clock.sleepCalls == 0)
        await #expect(throws: MeetingActionSourceError.unavailable) { try await rig.source.undo(key) }
        #expect(rig.connectors.removals.get().isEmpty)
    }

    /// "Sent" is said only of an email that a connected account really sent: a draft says it is one, and an answer
    /// that does not say leaves no result line.
    @Test func onlyAMailThatReallyWentSaysItWasSent() async throws {
        let sent = try RunRig()
        sent.connectors.holdLength.update { $0 = nil }
        sent.connectors.ends.update { $0 = [.done(ActionReceipt(completedAt: origin))] }
        let key = try sent.detect()
        try await sent.approve(key)
        await sent.wait(key, .done)
        guard case .done(let summary) = try await sent.card(key).state else {
            Issue.record("the card is done")
            return
        }
        #expect(String(localized: summary.line) == "Sent through Google")

        let lost = try RunRig()
        lost.connectors.holdLength.update { $0 = nil }
        lost.connectors.ends.update { $0 = [.failed(.unknownOutcome)] }
        let other = try lost.detect()
        try await lost.approve(other)
        await lost.wait(other, .unknownOutcome)
        #expect(try await lost.card(other).state == .unknownOutcome)
    }

    @Test func aDraftNeedsNoConnectedAccountAndAFailedOneChangesNothing() async throws {
        let rig = try RunRig()
        let key = try rig.detect()
        rig.connectors.connection.update { $0 = .notConnected }
        rig.connectors.draftEnd.update { $0 = .failed(.unsupported) }
        let revision = try await rig.card(key).revision
        let before = try ActionsRig.dump(rig.store)
        #expect(
            try await rig.source.openAsDraft(key, revision: revision, shownAccountID: "gone") == .failed(.unsupported))
        #expect(try ActionsRig.dump(rig.store) == before)
        rig.connectors.draftEnd.update { $0 = .done(ActionReceipt(completedAt: origin)) }
        _ = try await rig.source.openAsDraft(key, revision: revision, shownAccountID: "gone")
        #expect(try rig.store.action(uuid: key.id)?.state == .done)
        #expect(rig.connectors.drafts.get().map(\.account) == [nil, nil])
    }

    @Test func onlyAnEmailOpensAsADraft() async throws {
        let rig = try RunRig()
        let key = try rig.detect(kind: .task)
        let revision = try await rig.card(key).revision
        await #expect(throws: MeetingActionSourceError.unavailable) {
            _ = try await rig.source.openAsDraft(key, revision: revision, shownAccountID: nil)
        }
        #expect(rig.connectors.drafts.get().isEmpty)
    }

    @Test func copyTextWritesTheCardsFieldsMarkedAsPrivate() async throws {
        let rig = try RunRig()
        let key = try rig.detect(fields: [
            StoredActionField(
                id: recipients, type: .people,
                value: .people([ActionPerson(name: "Ola", address: "ola@example.com"), ActionPerson(name: "Jan")])),
            StoredActionField(id: subject, type: .text, value: .text("Offer")),
        ])
        try await rig.source.copyText(key)
        #expect(rig.pasteboard.string() == "To: Ola <ola@example.com>, Jan\nSubject: Offer")
        let types = rig.pasteboard.written.first?.first?.representations.map(\.type) ?? []
        #expect(types.contains(PasteboardRepresentation.concealedMarkerType))
        #expect(rig.calls.isEmpty && rig.connectors.drafts.get().isEmpty)
        #expect(try rig.store.action(uuid: key.id)?.state == .ready)
    }

    /// The card announces the line with the guests' names, the draft carries the same one and changes no field, and a
    /// finished card names the guests only when its event was made with them.
    @Test(arguments: [true, false])
    func theGuestsOfThisMacsEventGoWithTheApproval(_ isWritten: Bool) async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        rig.connectors.ends.update {
            $0 = [.done(ActionReceipt(completedAt: origin, wroteDescriptionLine: isWritten))]
        }
        let guests = [ActionPerson(name: "Kofi Mensah"), ActionPerson(name: "Anna Lis")]
        let fields = [
            StoredActionField(id: subject, type: .text, value: .text("Offer")),
            StoredActionField(id: ActionCardContent.guests, type: .people, value: .people(guests)),
        ]
        let key = try rig.detect(kind: .event, connector: "calendar.mac", fields: fields)
        let card = try await rig.card(key)
        #expect(card.guestsInDescription?.line == "Guests: Kofi Mensah and Anna Lis")
        try await rig.approve(key)
        await rig.wait(key, .done)
        let sent = try #require(rig.calls.first)
        #expect(sent.descriptionLine == card.guestsInDescription?.line)
        #expect(sent.values.map(\.value) == card.fields.map(\.value), "no field is changed")
        #expect(try rig.store.action(uuid: key.id)?.receipt?.guestsNamed == (isWritten ? true : nil))
        let done = try await rig.card(key)
        #expect(done.guestsInDescription == (isWritten ? card.guestsInDescription : nil))
        #expect(done.fields.map(\.value) == card.fields.map(\.value))
    }

    /// Somebody taken off the card before the approval is not in the line either.
    @Test func aGuestTakenOffTheCardIsNotInTheDescription() async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        rig.connectors.ends.update {
            $0 = [.done(ActionReceipt(completedAt: origin, wroteDescriptionLine: true))]
        }
        let anna = ActionPerson(name: "Anna Lis")
        let fields = [
            StoredActionField(id: subject, type: .text, value: .text("Offer")),
            StoredActionField(
                id: ActionCardContent.guests, type: .people, value: .people([ActionPerson(name: "Kofi Mensah"), anna])),
        ]
        let key = try rig.detect(kind: .event, connector: "calendar.mac", fields: fields)
        let changed = try await rig.source.edit(key, field: ActionCardContent.guests, value: .people([anna]))
        #expect(changed.guestsInDescription?.line == "Guest: Anna Lis")
        try await rig.approve(key)
        await rig.wait(key, .done)
        #expect(rig.calls.map(\.descriptionLine) == ["Guest: Anna Lis"])
    }

    /// The event is there and the invitation is not: the card says so, and opens the draft again without a second
    /// event.
    @Test func aMissingInvitationDraftIsSaidAndOpenedAgain() async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        rig.connectors.ends.update {
            $0 = [.done(ActionReceipt(remoteID: "evt", completedAt: origin, invitationMissing: true))]
        }
        let key = try rig.detect(kind: .event)
        try await rig.approve(key)
        await rig.wait(key, .done)
        func summary() async throws -> ActionReceiptSummary? {
            guard case .done(let summary) = try await rig.card(key).state else { return nil }
            return summary
        }
        let missing = try #require(try await summary())
        #expect(String(localized: missing.line) == "Added to Calendar, but the invitation draft didn’t open")
        #expect(missing.draftButton.map { String(localized: $0) } == "Open Draft")
        #expect(try rig.store.action(uuid: key.id)?.receipt?.invitationMissing == true)

        rig.connectors.draftEnd.update { $0 = .failed(.unsupported) }
        let revision = try await rig.card(key).revision
        _ = try await rig.source.openAsDraft(key, revision: revision, shownAccountID: nil)
        #expect(try await summary()?.draftButton != nil, "still no draft")

        rig.connectors.draftEnd.update { $0 = .done(ActionReceipt(completedAt: origin)) }
        _ = try await rig.source.openAsDraft(key, revision: revision, shownAccountID: nil)
        let opened = try #require(try await summary())
        #expect(opened.draftButton == nil && String(localized: opened.line) == "Added to Google")
        #expect(rig.connectors.drafts.get().map(\.kind) == [.event, .event])
        #expect(rig.calls.count == 1, "no second event")

        _ = try await rig.source.openAsDraft(key, revision: try await rig.card(key).revision, shownAccountID: nil)
        #expect(rig.connectors.drafts.get().count == 2, "the draft that opened is not opened again")
    }

    @Test func theResultOfAnEventSaysWhereItWentAndLinksThere() async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        let link = try #require(URL(string: "ical://"))
        rig.connectors.ends.update {
            $0 = [.done(ActionReceipt(remoteID: "evt", link: link, completedAt: origin))]
        }
        let key = try rig.detect(kind: .event)
        try await rig.approve(key)
        await rig.wait(key, .done)
        guard case .done(let summary) = try await rig.card(key).state else {
            Issue.record("the card is done")
            return
        }
        #expect(String(localized: summary.line) == "Added to Google")
        #expect(summary.link?.url == link)
        #expect(summary.link.map { String(localized: $0.title) } == "Open in Calendar")
    }
}

// MARK: - One rule for Approve: a decision voids what was clicked before it (LIN-59, #547)

/// Every way the app has to decide about a card or its meeting.
enum DecisionEntry: CaseIterable, Sendable {
    case edit, account, owner, confirmPromise, confirmFile, dismiss, restore, undo
    case trash, trashAll, restoreMeeting, restoreBatch, deleteNote, deleteInLibrary, deleteInWindow, clearLibrary
    case sleep, switchOff, shutDown, quit
}

extension ActionRunTests {
    private func noteSource(_ rig: RunRig) -> MeetingNoteSource {
        MeetingNoteSource(
            library: rig.rig.library, board: nil, hub: NoteChangeHub(), regenerate: nil, openNotesModel: {})
    }

    private func make(_ decision: DecisionEntry, _ rig: RunRig, _ key: ActionKey) async throws {
        let (source, notes, library) = (rig.source, noteSource(rig), rig.rig.library)
        switch decision {
        case .edit: _ = try? await source.edit(key, field: subject, value: .text("Another"))
        case .account: _ = try? await source.chooseAccount(key, "none")
        case .owner: _ = try? await source.chooseOwner(key, "none")
        case .confirmPromise: _ = try? await source.confirmPromise(key)
        case .confirmFile: _ = try? await source.confirmNeededFile(key)
        case .dismiss: try? await source.dismiss(key)
        case .restore: try? await source.restore(key)
        case .undo: try? await source.undo(key)
        case .trash: _ = try? await notes.trash(rig.note)
        case .trashAll: _ = try? await notes.trashAll(at: origin)
        case .restoreMeeting: _ = try? await notes.restore([rig.note])
        case .restoreBatch: _ = try? await notes.restoreBatch(deletedAt: origin)
        case .deleteNote: try? await notes.delete(rig.note)
        case .deleteInLibrary:
            let actions = MeetingsLibraryActions(library: library, pasteboard: rig.pasteboard)
            try? await actions.delete(rig.meeting)
        case .deleteInWindow:
            let window = MeetingWindowModel(
                meetingID: rig.meeting, store: rig.store, spool: NoSpoolMaintenance(),
                actionGate: library.actionGate, pasteboard: rig.pasteboard)
            await window.confirmDelete()
        case .clearLibrary:
            let privacy = MeetingsPrivacyActions(library: library, spool: library.spoolStorage, changed: {})
            _ = try? privacy.clearLibrary()
        case .sleep: await source.willSleep().value
        case .switchOff: source.switchOff()
        case .shutDown: await source.shutDown()
        case .quit: source.prepareForQuit()
        }
    }

    /// Whether or not it succeeds: several of these are refused here, and void the click all the same.
    @Test(arguments: DecisionEntry.allCases)
    func everyDecisionVoidsAnEarlierClickAndNoLaterOne(_ decision: DecisionEntry) async throws {
        let rig = try RunRig()
        let key = try rig.detect()
        let gate = rig.rig.library.actionGate
        let meeting = ActionGate.Meeting(id: rig.meeting, uuid: "m-1")
        let revision = try await rig.card(key).revision
        let before = gate.click(key.id, revision: revision)
        #expect(gate.current.holds(before, in: meeting))
        try await make(decision, rig, key)
        #expect(!gate.current.holds(before, in: meeting))
        // An older decision takes nothing from a newer click, except where nothing starts at all.
        let after = gate.click(key.id, revision: revision)
        #expect(gate.current.holds(after, in: meeting) == ![.switchOff, .shutDown, .quit].contains(decision))
    }

    /// Approve waits for the app; then the user changes the card and that change waits for the app too. The click's
    /// answer comes first. The click is older than the last thing the user did.
    @Test(arguments: ["edit", "account"], [false, true])
    func aChangePressedAfterAClickStopsItWhileItStillWaits(change: String, holds: Bool) async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = holds ? .seconds(6) : nil }
        let accounts = ["a", "b"].map {
            ActionAccount(
                id: $0, connectorID: ConnectorID(rawValue: "google"), appName: "Google", address: "\($0)@example.com")
        }
        rig.connectors.accounts.update { $0 = accounts }
        let key = try rig.detect()
        let click = try await clickThatWaits(rig, key, account: "a")
        let changeGate = Latch()
        rig.connectors.statusGate.update { $0 = changeGate }
        let (source, entered) = (rig.source, rig.connectors.statusEntered.count)
        let task = Task {
            if change == "edit" {
                _ = try await source.edit(key, field: subject, value: .text("Another"))
            } else {
                _ = try await source.chooseAccount(key, "b")
            }
        }
        await rig.connectors.statusEntered.wait(atLeast: entered + 1)
        rig.connectors.statusGate.update { $0 = nil }
        click.answer.open()
        _ = try await click.task.value
        changeGate.open()
        _ = await task.result
        await expectNothingSent(rig)
    }

    /// The other order: a change pressed before a click and refused after it takes nothing from the click.
    @Test func aChangeRefusedAfterANewerClickLeavesThatClick() async throws {
        let rig = try RunRig()
        let key = try rig.detect()
        let changeGate = Latch()
        rig.connectors.statusGate.update { $0 = changeGate }
        let (source, entered) = (rig.source, rig.connectors.statusEntered.count)
        // Refused by its check: the card has no such field.
        let task = Task { try await source.edit(key, field: ActionFieldID(rawValue: "none"), value: .text("x")) }
        await rig.connectors.statusEntered.wait(atLeast: entered + 1)
        rig.connectors.statusGate.update { $0 = nil }
        let click = try await clickThatWaits(rig, key)
        changeGate.open()
        _ = await task.result
        click.answer.open()
        _ = try await click.task.value
        #expect(await rig.runs.holdCount == 1)
        await rig.finishHold(key)
        #expect(rig.calls.count == 1)
    }

    /// The meeting's move to Recently deleted, or its delete, fails while a click waits or a card counts down.
    @Test(arguments: [DecisionEntry.trash, .trashAll, .deleteNote, .deleteInLibrary], [false, true])
    func aRemovalOfTheMeetingThatFailsStillVoids(_ removal: DecisionEntry, counting: Bool) async throws {
        let rig = try RunRig()
        let key = try rig.detect()
        var click: (task: Task<ActionState, any Error>, answer: Latch)?
        if counting {
            try await rig.approve(key)
            await rig.clock.waitForSleepers(1)
        } else {
            click = try await clickThatWaits(rig, key)
        }
        let isDelete = removal == .deleteNote || removal == .deleteInLibrary
        try rig.store.write {
            try $0.execute(
                sql: """
                    CREATE TRIGGER stays \(isDelete ? "BEFORE DELETE" : "BEFORE UPDATE OF deleted_at") ON meeting
                    BEGIN SELECT RAISE(ABORT, 'synthetic'); END
                    """)
        }
        try await make(removal, rig, key)
        try rig.store.write { try $0.execute(sql: "DROP TRIGGER stays") }
        #expect(try rig.store.action(uuid: key.id) != nil, "the meeting stayed")
        if let click {
            click.answer.open()
            _ = try await click.task.value
        } else {
            rig.clock.advance(by: .seconds(6))
            await rig.source.settleTimers()
        }
        await expectNothingSent(rig)
        #expect(try rig.store.action(uuid: key.id)?.state == .ready)
    }

    /// Any decision about a counting card ends its countdown; the change itself is still refused.
    @Test(arguments: [DecisionEntry.edit, .account, .dismiss, .restore])
    func aDecisionAboutACountingCardEndsItsCountdown(_ decision: DecisionEntry) async throws {
        let rig = try RunRig()
        let key = try rig.detect()
        try await rig.approve(key)
        await rig.clock.waitForSleepers(1)
        await #expect(throws: MeetingActionSourceError.notEditable) {
            switch decision {
            case .edit: _ = try await rig.source.edit(key, field: subject, value: .text("Another"))
            case .account: _ = try await rig.source.chooseAccount(key, "a")
            case .dismiss: try await rig.source.dismiss(key)
            default: try await rig.source.restore(key)
            }
        }
        #expect(try rig.store.action(uuid: key.id)?.state == .ready)
        await expectNothingSent(rig)
    }

    /// The end of a countdown asks the gate itself: it sends nothing also before the card is put back.
    @Test(arguments: [ActionGate.Scope.sleep, .off, .quit, .everyMeeting, .meeting(uuid: "m-1")])
    func aCountdownThatEndsBeforeItsCardIsPutBackSendsNothing(_ scope: ActionGate.Scope) async throws {
        let rig = try RunRig()
        let key = try rig.detect()
        try await rig.approve(key)
        await rig.clock.waitForSleepers(1)
        rig.rig.library.actionGate.press(scope)
        rig.clock.advance(by: .seconds(6))
        await rig.source.settleTimers()
        await expectNothingSent(rig)
        #expect(try rig.store.action(uuid: key.id)?.state == .ready)
    }

    /// Two clicks on the card as both saw it: the later one counts, also when the older one is a draft that is
    /// answered first.
    @Test func anOlderDraftTakesNothingFromANewerApprove() async throws {
        let rig = try RunRig()
        let key = try rig.detect()
        let draft = try await clickThatWaits(rig, key, draft: true)
        let approve = try await clickThatWaits(rig, key)
        draft.answer.open()
        _ = try await draft.task.value
        #expect(rig.connectors.drafts.get().isEmpty)
        approve.answer.open()
        _ = try await approve.task.value
        await rig.finishHold(key)
        #expect(rig.calls.count == 1 && rig.connectors.drafts.get().isEmpty)
    }

    private func sourceThatWaits(_ rig: RunRig, reached: CountLatch, go: Latch) -> MeetingActionSource {
        MeetingActionSource(
            library: rig.rig.library, settings: rig.rig.settings, connectors: rig.connectors,
            board: rig.rig.service.board, hub: NoteChangeHub(), retry: { _ in false }, changed: {},
            pasteboard: rig.pasteboard, runs: rig.runs,
            beforeAppCall: {
                reached.increment()
                await go.wait()
            })
    }

    /// A draft that has read its card and not reached the mail app yet: a decision stops it.
    @Test(arguments: [DecisionEntry.dismiss, .trash, .sleep, .quit])
    func aDecisionBeforeTheDraftReachesTheAppStopsIt(_ decision: DecisionEntry) async throws {
        let rig = try RunRig()
        let key = try rig.detect()
        let (reached, go) = (CountLatch(), Latch())
        let source = sourceThatWaits(rig, reached: reached, go: go)
        let revision = try await rig.card(key).revision
        let task = Task { try await source.openAsDraft(key, revision: revision, shownAccountID: nil) }
        await reached.wait(atLeast: 1)
        try await make(decision, rig, key)
        go.open()
        _ = await task.result
        #expect(rig.connectors.drafts.get().isEmpty)
    }

    /// Undo of a finished card asks the app to remove what it made. Quit, switching off or sleep comes after the press
    /// and before that call: nothing leaves. A later decision about the card alone does not stop it.
    @Test(arguments: [DecisionEntry?.none, .quit, .sleep, .switchOff, .shutDown, .dismiss])
    func aRemovalDoesNotLeaveAfterAStop(_ decision: DecisionEntry?) async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        let key = try rig.detect()
        try await rig.approve(key)
        await rig.wait(key, .done)
        let (reached, go) = (CountLatch(), Latch())
        let source = sourceThatWaits(rig, reached: reached, go: go)
        let task = Task { try await source.undo(key) }
        await reached.wait(atLeast: 1)
        if let decision { try await make(decision, rig, key) }
        // Switched off and on again before the call: the Undo is older than that.
        if decision == .switchOff { await rig.source.start() }
        go.open()
        let result = await task.result
        if decision == nil || decision == .dismiss {
            #expect(throws: Never.self) { try result.get() }
            #expect(rig.connectors.removals.get().count == 1)
            #expect(try rig.store.action(uuid: key.id)?.state == .ready)
        } else {
            #expect(throws: MeetingActionSourceError.unavailable) { try result.get() }
            #expect(rig.connectors.removals.get().isEmpty)
            #expect(try rig.store.action(uuid: key.id)?.state == .done)
        }
    }

    /// A window that was not redrawn after Dismiss and Restore, or after the meeting went to Recently deleted and
    /// back: the click is newer than both, on the card as it is again, and sends once.
    @Test(arguments: [[DecisionEntry.dismiss, .restore], [.trash, .restoreMeeting], [.trashAll, .restoreBatch]])
    func aWindowThatWasNotRedrawnSendsWhatItShows(_ decisions: [DecisionEntry]) async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        let key = try rig.detect()
        let shown = try await rig.card(key).revision
        for decision in decisions { try await make(decision, rig, key) }
        #expect(try await rig.card(key).revision == shown)
        _ = try await rig.source.approve(key, revision: shown, shownAccountID: nil)
        await rig.wait(key, .done)
        #expect(rig.calls.count == 1)
    }
}

extension ActionRunTests {
    /// Naming in Notes during a countdown: what was approved leaves, with the name it was approved with (LIN-144).
    @Test func namingDuringACountdownSendsWhatWasApproved() async throws {
        let rig = try RunRig()
        let approved = ActionPerson(name: "Anna Testowa", address: "anna@example.com", speakerID: String(rig.anna))
        let key = try rig.detect(fields: [
            StoredActionField(id: subject, type: .text, value: .text("Offer")),
            StoredActionField(id: recipients, type: .people, value: .people([approved])),
        ])
        try await rig.approve(key)
        let notes = MeetingNoteSource(
            library: rig.rig.library, board: NotesBoard(), hub: NoteChangeHub(), regenerate: { _ in },
            openNotesModel: {}, changed: {})
        try await notes.renameSpeaker(rig.note, speakerID: String(rig.anna), to: "Tomek")
        try await notes.markSelf(rig.note, speakerID: String(rig.anna))
        await rig.finishHold(key)
        #expect(rig.calls.count == 1)
        guard case .people(let sent) = rig.calls.first?.values.first(where: { $0.id == recipients })?.value else {
            Issue.record("no recipients were sent")
            return
        }
        #expect(sent.map(\.name) == ["Anna Testowa"])
        #expect(sent.map(\.address) == ["anna@example.com"])
    }
}

// MARK: One click on a card that lacks what its app requires (LIN-124)

extension ActionRunTests {
    private static let due = ActionCardContent.due

    /// Its one question is the day, and the app requires a field the card has no place for.
    private func cardLackingAField(_ kind: ActionKind, _ connector: String) async throws -> (
        rig: RunRig, key: ActionKey, card: ActionItem
    ) {
        let rig = try RunRig()
        rig.connectors.appSpecs.update {
            $0 = [
                ActionFieldSpec(id: Self.due, label: .verbatim("Due"), type: .date),
                ActionFieldSpec(
                    id: ActionFieldID(rawValue: "component"), label: .verbatim("Component"), type: .choice,
                    isRequired: true),
            ]
        }
        let key = try rig.detect(
            kind: kind, connector: connector, readiness: .needsYou,
            fields: [
                StoredActionField(id: subject, type: .text, value: .text("Offer")),
                StoredActionField(id: Self.due, type: .date, value: .date(.day(year: 2027, month: 1, day: 8))),
            ],
            flags: ActionFlags(unconfirmedDate: true), role: .`self`)
        let card = try await rig.card(key)
        try #require(card.oneClickField?.id == Self.due)
        return (rig, key, card)
    }

    /// The day was the only question, and the card still lacks a field: the click starts nothing.
    @Test func aOneClickStartsNoCardThatStillLacksAField() async throws {
        let (rig, key, card) = try await cardLackingAField(.task, "jira")
        let state = try await rig.source.approve(
            key, confirming: Self.due, revision: card.revision, shownAccountID: nil)
        #expect(state == .needsYou)
        #expect(await rig.runs.holdCount == 0)
        #expect(try rig.store.action(uuid: key.id)?.state == .needsYou)
        #expect(rig.calls.isEmpty)
    }

    /// A click that started nothing keeps nothing: the day it named is not stored as confirmed.
    @Test func aOneClickThatStartsNothingConfirmsNothing() async throws {
        let (rig, key, card) = try await cardLackingAField(.task, "jira")
        _ = try await rig.source.approve(key, confirming: Self.due, revision: card.revision, shownAccountID: nil)
        #expect(try #require(try rig.store.action(uuid: key.id)).edits.values.isEmpty)
        let after = try await rig.card(key)
        #expect(after.revision == card.revision && after.questions == card.questions)
    }

    /// The same for the draft of a mail: none is opened, and the day still asks.
    @Test func aOneClickDraftThatDoesNotOpenConfirmsNothing() async throws {
        let (rig, key, card) = try await cardLackingAField(.mail, "google")
        let state = try await rig.source.openAsDraft(
            key, confirming: Self.due, revision: card.revision, shownAccountID: nil)
        #expect(state == .needsYou)
        #expect(rig.connectors.drafts.get().isEmpty)
        #expect(try #require(try rig.store.action(uuid: key.id)).edits.values.isEmpty)
        let after = try await rig.card(key)
        #expect(after.revision == card.revision && after.questions == card.questions)
    }
}
