import Foundation
import GRDB
import LintelKit
import LintelTestSupport
import Testing

@testable import MeetingsPlugin

private let subject = ActionFieldID(rawValue: "subject")
private let recipients = ActionFieldID(rawValue: "to")
private let origin = Date(timeIntervalSince1970: 10_000)

/// A connected app the test steers: how long it holds, where its connection stands and how each call ends.
private final class ActingConnectors: ActionConnectors {
    let holdLength = Shared<Duration?>(.seconds(6))
    let connection = Shared(ConnectionStatusSummary.State.connected)
    let accounts = Shared<[ActionAccount]>([])
    /// How the calls end, the first one first; with none left a call is `done`.
    let ends = Shared<[ActionExecution]>([])
    let calls = Shared<[ActionDraft]>([])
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
    let removalFailure = Shared<ActionFailure?>(nil)
    let holdAsked = Shared<[ActionDraft]>([])

    func fieldSpecs(kind: ActionKind, connector: ConnectorID) async -> [ActionFieldSpec] {
        [
            ActionFieldSpec(id: recipients, label: .verbatim("To"), type: .people),
            ActionFieldSpec(id: subject, label: .verbatim("Subject"), type: .text, isRequired: true),
        ]
    }
    func status(of connector: ConnectorID) async -> ConnectionStatusSummary {
        if let gate = statusGate.get() {
            statusEntered.increment()
            await gate.wait()
        }
        return ConnectionStatusSummary(state: connection.get(), appName: "Google", account: accounts.get().first)
    }
    func preferredMailAccount() async -> ActionAccount? { accounts.get().last }
    func hold(for draft: ActionDraft, automation: String?) async -> Duration? {
        holdAsked.update { $0.append(draft) }
        return holdLength.get()
    }
    func execute(_ draft: ActionDraft, context: ActionExecutionContext) async -> ActionExecution {
        calls.update { $0.append(draft) }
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
    let pasteboard = RecordingPasteboard()
    /// What the wall clock reads besides the time that passes on `clock`, and a wall clock that stands still.
    let drift = Shared<TimeInterval>(0)
    let frozen = Shared<Date?>(nil)
    let source: MeetingActionSource
    let meeting: Int64
    let anna: Int64
    let segment: Int64

    var store: MeetingsStore { rig.store }
    var note: NoteKey { NoteKey(pluginID: "meetings", id: "m-1") }
    var calls: [ActionDraft] { connectors.calls.get() }

    init() throws {
        rig = try ActionsRig(settings: ProviderFixtures.chosen)
        let store = rig.library.store!
        meeting = try store.insertMeeting(
            uuid: "m-1", startedAt: Date(timeIntervalSince1970: 1000), speechModelID: "m", status: .ready)
        anna = try store.insertSpeaker(meetingID: meeting, label: "Anna Testowa", isSelf: false, channel: .system)
        segment = try store.insertSegment(
            meetingID: meeting, channel: .system, startMs: 4200, endMs: 6000, text: "I will send it", speakerID: anna)
        let bell = bell
        let service = rig.service
        let (date, drift, frozen) = (clock.date(origin: origin), drift, frozen)
        let now: @Sendable () -> Date = { frozen.get() ?? date().addingTimeInterval(drift.get()) }
        source = MeetingActionSource(
            library: rig.library, settings: rig.settings, connectors: connectors, board: service.board,
            hub: NoteChangeHub(), retry: { await service.retry($0) }, changed: { bell.ring() },
            now: now, pasteboard: pasteboard,
            runs: ActionRuns(
                library: rig.library, connectors: connectors, clock: clock, now: now,
                changed: { bell.ring() }, logger: rig.harness.context.logger))
    }

    @discardableResult
    func detect(
        kind: ActionKind = .mail, readiness: ActionReadiness = .ready, fields: [StoredActionField]? = nil
    ) throws -> ActionKey {
        _ = try store.beginDetection(meeting)
        let action = DetectedAction(
            content: NewActionContent(
                kind: kind, connector: ConnectorID(rawValue: "google"), title: "Send the offer",
                fields: fields ?? [StoredActionField(id: subject, type: .text, value: .text("Offer"))],
                readiness: readiness),
            evidence: ActionEvidence(
                quote: "I will send it", segmentID: segment, speakerID: anna, speakerName: "Speaker 1",
                speakerRole: .other),
            taskRef: nil)
        let uuids = try #require(
            try store.finishDetection(
                meeting, actions: [action], writer: "w", promptVersion: "p", at: Date(timeIntervalSince1970: 2000)))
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
        #expect(after.state == .ready && after.revision == before.revision)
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
        // The user tries again, and that try fails for certain.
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

    @Test func aHeldCardCannotBeDismissed() async throws {
        let rig = try RunRig()
        let key = try rig.detect()
        try await rig.approve(key)
        await #expect(throws: MeetingActionSourceError.notEditable) { try await rig.source.dismiss(key) }
        await rig.finishHold(key)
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
        _ = try await plugin.actionSource.approve(key, revision: revision, shownAccountID: nil)
        #expect(try reopened.action(uuid: uuid)?.state == .holding)
        await plugin.deactivate()
        #expect(connectors.calls.get().isEmpty)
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
        try await rig.source.chooseAccount(key, "b")
        rig.connectors.accounts.update { $0 = [accounts[0]] }
        #expect(try await rig.approve(key) == .notConnected)
        #expect(rig.calls.isEmpty)
        rig.connectors.accounts.update { $0 = accounts }
        // A screen that names none still sends from the one the user picked.
        try await rig.approve(key)
        await rig.wait(key, .done)
        #expect(rig.calls.first?.account == accounts[1])
    }

    // MARK: Undo of a finished card

    @Test func undoOfAFinishedCardRemovesWhatItCreated() async throws {
        let rig = try RunRig()
        rig.connectors.holdLength.update { $0 = nil }
        let key = try rig.detect(kind: .task)
        try await rig.approve(key)
        await rig.wait(key, .done)
        rig.connectors.removalFailure.update { $0 = .offline }
        await #expect(throws: MeetingActionSourceError.unavailable) { try await rig.source.undo(key) }
        #expect(try rig.store.action(uuid: key.id)?.state == .done)
        rig.connectors.removalFailure.update { $0 = nil }
        try await rig.source.undo(key)
        #expect(try await rig.card(key).state == .ready)
        #expect(rig.connectors.removals.get() == ["made-1", "made-1"])
        await #expect(throws: MeetingActionSourceError.unavailable) { try await rig.source.undo(key) }
        #expect(rig.connectors.removals.get().count == 2)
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
