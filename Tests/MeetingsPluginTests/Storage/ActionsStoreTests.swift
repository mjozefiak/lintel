import Foundation
import GRDB
import LintelKit
import Testing

@testable import MeetingsPlugin

/// `MeetingsStore+Actions` over an in-memory database. All names and sentences are synthetic.
/// Flags as a detection by Claude stores them: they also say who wrote the card.
private func byClaude(_ flags: ActionFlags = ActionFlags()) -> ActionFlags {
    var flags = flags
    flags.writtenBy = "claude"
    return flags
}

private struct Library {
    let queue: DatabaseQueue
    let store: MeetingsStore
    let meeting: Int64
    let speaker: Int64
    let segment: Int64

    init() throws {
        queue = try DatabaseQueue()
        try MeetingsStore.migrator.migrate(queue)
        store = MeetingsStore(database: queue)
        meeting = try store.insertMeeting(uuid: "m-1", startedAt: at(1000), speechModelID: "model", status: .ready)
        speaker = try store.insertSpeaker(meetingID: meeting, label: "Anna Testowa", isSelf: false, channel: .system)
        segment = try store.insertSegment(
            meetingID: meeting, channel: .system, startMs: 4200, endMs: 6000, text: "I will send it",
            speakerID: speaker)
    }

    /// A second meeting with one speaker.
    func otherMeeting(uuid: String, startedAt: TimeInterval) throws -> Int64 {
        try store.insertMeeting(uuid: uuid, startedAt: at(startedAt), speechModelID: "model", status: .ready)
    }

    func detected(_ title: String = "Send the offer", kind: ActionKind = .mail) -> DetectedAction {
        DetectedAction(
            content: NewActionContent(
                kind: kind, connector: ConnectorID(rawValue: "google"), title: title,
                fields: [StoredActionField(id: subject, type: .text, value: .text("Offer"))]),
            evidence: ActionEvidence(
                quote: "I will send it", segmentID: segment, speakerID: speaker, speakerName: "Speaker 1",
                speakerRole: .unsure),
            taskRef: ActionTaskRef(ordinal: 1, textHash: "hash"))
    }

    /// Runs a detection of `actions` for the meeting and returns their uuids.
    @discardableResult
    func detect(_ actions: [DetectedAction], in id: Int64? = nil) throws -> [String] {
        let id = id ?? meeting
        _ = try store.beginDetection(id)
        return try #require(
            try store.finishDetection(
                id, actions: actions, writer: ActionsFixtureSet.claudeMark, promptVersion: "actions1", at: at(2000)))
    }

    func add(_ action: DetectedAction? = nil) throws -> String {
        try #require(try detect([action ?? detected()]).first)
    }

    func force(_ uuid: String, state: StoredActionState, failure: String? = nil) throws {
        try queue.write {
            try $0.execute(
                sql: "UPDATE meeting_action SET state = ?, failure = ? WHERE uuid = ?",
                arguments: [state.rawValue, failure, uuid])
        }
    }

    func row(_ uuid: String) throws -> [String: DatabaseValue] {
        let row = try #require(
            try queue.read {
                try Row.fetchOne($0, sql: "SELECT * FROM meeting_action WHERE uuid = ?", arguments: [uuid])
            })
        return Dictionary(uniqueKeysWithValues: row.map { ($0.0, $0.1) })
    }

    func read(_ uuid: String) throws -> StoredAction {
        try #require(try store.action(uuid: uuid))
    }

    func count() throws -> Int {
        try queue.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM meeting_action") ?? -1 }
    }

    func trash() throws {
        _ = try store.trash(uuid: "m-1", at: at(5000))
    }

    /// A second finalization's speaker plan.
    func replan(_ labels: [String], assignments: [Int64: Int]) throws {
        try store.applySpeakerPlan(
            SpeakerPlan(
                mode: .diarized, speakers: labels.map { .init(label: $0, isSelf: false, channel: .system) },
                assignments: assignments),
            meetingID: meeting, diarizationModelID: "d")
    }
}

private func at(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: seconds) }

private let subject = ActionFieldID(rawValue: "subject")

/// The token of a hold a test writes into the row itself.
private let forcedToken = UUID()

/// One state transition: the states it may start from and the state it leaves (`nil`: the same one).
struct ActionTransition: Sendable, CustomTestStringConvertible {
    let name: String
    let sources: Set<StoredActionState>
    var target: StoredActionState?
    var needsLiveMeeting = true
    var kind = ActionKind.mail
    /// The transition needs a current hold on the row (`hold_token`, `hold_until`), not only its state.
    var needsHold = false
    /// The transition needs a receipt that names what was created (`StoredActionReceipt.revertibleID`).
    var needsRemoteID = false
    /// The transition needs a reported withdrawal nobody has answered (`ActionFlags.withdrawalReported`).
    var needsReportedWithdrawal = false
    let perform: @Sendable (MeetingsStore, String) throws -> Bool

    var testDescription: String { name }

    /// Gives the forced row what the transition needs beyond its state. The `before` row is captured after this.
    fileprivate func prepare(_ uuid: String, in library: Library) throws {
        var assignments: [String] = []
        var values: [(any DatabaseValueConvertible)?] = []
        if needsHold {
            assignments += ["decided_at = 3000", "hold_until = 3010", "hold_token = ?"]
            values.append(forcedToken.uuidString)
        }
        if needsRemoteID {
            assignments.append("receipt_json = ?")
            values.append(try ActionJSON.encode(StoredActionReceipt(remoteID: "r-1", completedAt: at(3000))))
        }
        if needsReportedWithdrawal {
            assignments.append("flags_json = ?")
            values.append(try ActionJSON.encode(ActionFlags(withdrawalReported: true)))
        }
        guard !assignments.isEmpty else { return }
        values.append(uuid)
        try library.queue.write {
            try $0.execute(
                sql: "UPDATE meeting_action SET \(assignments.joined(separator: ", ")) WHERE uuid = ?",
                arguments: StatementArguments(values))
        }
    }

    private static let editable: Set<StoredActionState> = [.ready, .needsYou, .failed, .unknownOutcome]

    static let all: [ActionTransition] = [
        ActionTransition(name: "editActionField", sources: editable) {
            try $0.editActionField($1, field: ActionFieldID(rawValue: "subject"), value: .text("New"))
        },
        ActionTransition(name: "chooseActionAccount", sources: editable) {
            try $0.chooseActionAccount($1, accountID: "a")
        },
        ActionTransition(name: "chooseActionOwner", sources: editable) { try $0.chooseActionOwner($1, owner: "self") },
        ActionTransition(name: "setActionReadiness", sources: [.ready, .needsYou, .failed], target: .needsYou) {
            try $0.setActionReadiness($1, .needsYou)
        },
        ActionTransition(name: "answerReportedWithdrawal", sources: editable, needsReportedWithdrawal: true) {
            try $0.answerReportedWithdrawal($1)
        },
        ActionTransition(name: "holdAction", sources: [.ready, .failed, .unknownOutcome], target: .holding) {
            try $0.holdAction($1, until: at(3010), at: at(3000)) != nil
        },
        ActionTransition(name: "cancelHeldAction", sources: [.holding], target: .ready, needsLiveMeeting: false) {
            try $0.cancelHeldAction($1)
        },
        ActionTransition(name: "startAction", sources: [.ready, .failed, .unknownOutcome], target: .running) {
            try $0.startAction($1, at: at(3000))
        },
        ActionTransition(
            name: "startHeldAction", sources: [.holding], target: .running, needsHold: true
        ) {
            try $0.startHeldAction($1, token: forcedToken, at: at(3010))
        },
        ActionTransition(name: "recordActionCheckpoint", sources: [.running], needsLiveMeeting: false) {
            try $0.recordActionCheckpoint($1, .enabledInZapier)
        },
        ActionTransition(name: "completeAction", sources: [.running], target: .done, needsLiveMeeting: false) {
            try $0.completeAction($1, receipt: ActionReceipt(completedAt: at(3000)))
        },
        ActionTransition(name: "failAction", sources: [.running], target: .failed, needsLiveMeeting: false) {
            try $0.failAction($1, failure: .offline)
        },
        ActionTransition(name: "finishActionAsDraft", sources: editable, target: .done) {
            try $0.finishActionAsDraft($1, at: at(3000))
        },
        ActionTransition(name: "reopenRevertedAction", sources: [.done], target: .ready, needsRemoteID: true) {
            try $0.reopenRevertedAction($1)
        },
        ActionTransition(name: "dismissAction", sources: editable, target: .dismissed) {
            try $0.dismissAction($1, at: at(3000))
        },
        ActionTransition(name: "restoreAction", sources: [.dismissed], target: .ready) {
            try $0.restoreAction($1, as: .ready)
        },
    ]
}

@Suite struct ActionTransitionTests {
    @Test(arguments: ActionTransition.all)
    func aTransitionStartsOnlyFromItsSourceStates(_ transition: ActionTransition) throws {
        for state in StoredActionState.allCases {
            let library = try Library()
            let uuid = try library.add(library.detected(kind: transition.kind))
            try library.force(uuid, state: state)
            try transition.prepare(uuid, in: library)
            let before = try library.row(uuid)
            let allowed = transition.sources.contains(state)
            #expect(try transition.perform(library.store, uuid) == allowed, "from \(state)")
            if allowed {
                #expect(try library.read(uuid).state == transition.target ?? state, "from \(state)")
            } else {
                #expect(try library.row(uuid) == before, "from \(state)")
            }
        }
    }

    @Test(arguments: ActionTransition.all)
    func onATrashedMeetingOnlyTheEndOfACallOrHoldGoesThrough(_ transition: ActionTransition) throws {
        for state in transition.sources {
            let library = try Library()
            let uuid = try library.add(library.detected(kind: transition.kind))
            try library.trash()
            try library.force(uuid, state: state)
            try transition.prepare(uuid, in: library)
            let before = try library.row(uuid)
            #expect(try transition.perform(library.store, uuid) == !transition.needsLiveMeeting, "from \(state)")
            if transition.needsLiveMeeting { #expect(try library.row(uuid) == before, "from \(state)") }
        }
    }

    @Test(arguments: ActionTransition.all)
    func anUnknownActionChangesNothing(_ transition: ActionTransition) throws {
        let library = try Library()
        try transition.prepare("missing", in: library)
        #expect(try transition.perform(library.store, "missing") == false)
    }

    @Test func aHoldStoresItsEndAndTheCallKeepsTheApprovalTime() throws {
        let library = try Library()
        let uuid = try library.add()
        let token = try #require(try library.store.holdAction(uuid, until: at(3010), at: at(3000)))
        var action = try library.read(uuid)
        #expect(action.holdUntil == at(3010))
        #expect(action.decidedAt == at(3000))
        #expect(try library.store.startHeldAction(uuid, token: token, at: at(3010)))
        action = try library.read(uuid)
        #expect(action.holdUntil == nil)
        #expect(action.startedAt == at(3010))
        #expect(action.decidedAt == at(3000))
    }

    @Test func aCallWithoutAHoldIsDecidedWhenItStartsAndForgetsTheEarlierTry() throws {
        let library = try Library()
        let uuid = try library.add()
        #expect(try library.store.startAction(uuid, at: at(3000)))
        #expect(try library.store.failAction(uuid, failure: .unknownOutcome, trace: .init(remoteID: "run-1")))
        #expect(try library.read(uuid).receipt?.executionID == "run-1")
        #expect(try library.store.startAction(uuid, at: at(4000)))
        let action = try library.read(uuid)
        #expect(action.decidedAt == at(4000))
        #expect(action.failure == nil)
        #expect(action.receipt == nil)
    }

    @Test func aHeldActionStartsOnlyThroughItsOwnHoldOnceTheDeadlineHasPassed() throws {
        let library = try Library()
        let uuid = try library.add()
        let token = try #require(try library.store.holdAction(uuid, until: at(3010), at: at(3000)))
        // An immediate start never consumes a hold.
        #expect(try library.store.startAction(uuid, at: at(3010)) == false)
        // Early: the deadline has not passed yet.
        #expect(try library.store.startHeldAction(uuid, token: token, at: at(3009)) == false)
        // Another token is not this hold.
        #expect(try library.store.startHeldAction(uuid, token: UUID(), at: at(3010)) == false)
        #expect(try library.read(uuid).state == .holding)

        #expect(try library.store.startHeldAction(uuid, token: token, at: at(3010)))
        let action = try library.read(uuid)
        #expect(action.state == .running)
        #expect(action.startedAt == at(3010))
        #expect(action.decidedAt == at(3000))
        #expect(action.holdUntil == nil)
    }

    @Test func anUndoneHoldCannotBeStartedByAStaleTimer() throws {
        let library = try Library()
        let uuid = try library.add()
        let token = try #require(try library.store.holdAction(uuid, until: at(3010), at: at(3000)))
        #expect(try library.store.cancelHeldAction(uuid))
        // Undo put the card back to `ready`; the timer of the cancelled hold must not start it.
        #expect(try library.store.startHeldAction(uuid, token: token, at: at(3010)) == false)
        let action = try library.read(uuid)
        #expect(action.state == .ready)
        #expect(action.startedAt == nil)
    }

    @Test func aStaleTimerCannotConsumeALaterHold() throws {
        let library = try Library()
        let uuid = try library.add()
        let first = try #require(try library.store.holdAction(uuid, until: at(3010), at: at(3000)))
        #expect(try library.store.cancelHeldAction(uuid))
        let second = try #require(try library.store.holdAction(uuid, until: at(3030), at: at(3020)))
        // The first approval's timer fires while the second hold is on: it must not start this approval.
        #expect(try library.store.startHeldAction(uuid, token: first, at: at(3030)) == false)
        #expect(try library.read(uuid).state == .holding)
        #expect(try library.store.startHeldAction(uuid, token: second, at: at(3030)))
        #expect(try library.read(uuid).state == .running)
    }

    @Test func anUndoneApprovalCannotStartAnApprovalOfTheSameInstant() throws {
        let library = try Library()
        let uuid = try library.add()
        let first = try #require(try library.store.holdAction(uuid, until: at(3010), at: at(3000)))
        #expect(try library.store.cancelHeldAction(uuid))
        #expect(try library.row(uuid)["hold_token"] == .null)
        let second = try #require(try library.store.holdAction(uuid, until: at(3010), at: at(3000)))
        #expect(first != second)
        #expect(try library.row(uuid)["hold_token"] == second.uuidString.databaseValue)
        #expect(try library.store.startHeldAction(uuid, token: first, at: at(3010)) == false)
        #expect(try library.read(uuid).state == .holding)
        #expect(try library.store.startHeldAction(uuid, token: second, at: at(3010)))
        #expect(try library.row(uuid)["hold_token"] == .null)
    }

    @Test func aCancelledHoldGoesBackToReadyAndARetryOfAnUnknownOutcomeStaysUnknown() throws {
        let library = try Library()
        let uuid = try library.add()
        try library.force(uuid, state: .failed, failure: "offline")
        #expect(try library.store.holdAction(uuid, until: at(3010), at: at(3000)) != nil)
        #expect(try library.store.cancelHeldAction(uuid))
        var action = try library.read(uuid)
        #expect(action.state == .ready)
        #expect(action.failure == nil)
        #expect(action.holdUntil == nil)
        #expect(action.decidedAt == nil)

        try library.force(uuid, state: .unknownOutcome, failure: "unknownOutcome")
        #expect(try library.store.holdAction(uuid, until: at(3010), at: at(3000)) != nil)
        #expect(try library.store.cancelHeldAction(uuid))
        action = try library.read(uuid)
        #expect(action.state == .unknownOutcome)
        #expect(action.failure == .unknownOutcome)
    }

    @Test func aFinishedCallStoresItsReceipt() throws {
        let library = try Library()
        let uuid = try library.add()
        #expect(try library.store.startAction(uuid, at: at(3000)))
        let link = try #require(URL(string: "https://example.com/browse/SALES-1"))
        #expect(
            try library.store.completeAction(
                uuid, receipt: ActionReceipt(remoteID: "SALES-1", link: link, completedAt: at(3001)),
                webhookID: "hook-1"))
        let action = try library.read(uuid)
        #expect(action.doneAt == at(3001))
        #expect(
            action.receipt
                == StoredActionReceipt(remoteID: "SALES-1", link: link, completedAt: at(3001), webhookID: "hook-1"))
    }

    @Test func aDraftIsDoneAndSaysSo() throws {
        let library = try Library()
        let uuid = try library.add()
        #expect(try library.store.finishActionAsDraft(uuid, at: at(3000)))
        let action = try library.read(uuid)
        #expect(action.state == .done)
        #expect(action.doneAt == at(3000))
        #expect(action.receipt == StoredActionReceipt(completedAt: at(3000), openedAsDraft: true))
    }

    @Test(arguments: [ActionKind.event, .task, .record, .message, .tool])
    func onlyMailCanBeFinishedAsADraft(kind: ActionKind) throws {
        let library = try Library()
        let uuid = try library.add(library.detected(kind: kind))
        let before = try library.row(uuid)
        #expect(throws: ActionStoreError.notMail) { _ = try library.store.finishActionAsDraft(uuid, at: at(3000)) }
        #expect(try library.row(uuid) == before)
    }

    /// Undo from `done` removes what the card created, so only a receipt that names it brings the card back: not one
    /// without an id, a webhook delivery or a draft.
    @Test func onlyAReceiptThatNamesWhatWasCreatedComesBackFromDone() throws {
        let library = try Library()
        let uuids = try library.detect([
            library.detected("No id", kind: .task), library.detected("Webhook", kind: .task),
            library.detected("Draft", kind: .mail), library.detected("Named", kind: .task),
        ])
        #expect(try library.store.startAction(uuids[0], at: at(3000)))
        #expect(try library.store.completeAction(uuids[0], receipt: ActionReceipt(completedAt: at(3001))))
        #expect(try library.store.startAction(uuids[1], at: at(3000)))
        #expect(
            try library.store.completeAction(
                uuids[1], receipt: ActionReceipt(remoteID: "r-2", completedAt: at(3001)), webhookID: "hook-1"))
        #expect(try library.store.finishActionAsDraft(uuids[2], at: at(3000)))
        for uuid in uuids.prefix(3) {
            #expect(throws: ActionStoreError.notRevertible) { _ = try library.store.reopenRevertedAction(uuid) }
            #expect(try library.read(uuid).state == .done)
        }

        #expect(try library.store.startAction(uuids[3], at: at(3000)))
        #expect(
            try library.store.completeAction(
                uuids[3], receipt: ActionReceipt(remoteID: "r-4", completedAt: at(3001))))
        #expect(try library.store.reopenRevertedAction(uuids[3]))
        let action = try library.read(uuids[3])
        #expect(action.state == .ready)
        #expect(action.receipt == nil)
        #expect(action.startedAt == nil && action.decidedAt == nil && action.doneAt == nil)
    }

    @Test func theAnswerToWhoWillDoItIsKeptOnlyForAnUnsureSpeaker() throws {
        let library = try Library()
        var sure = library.detected()
        sure.evidence.speakerRole = .other
        let uuids = try library.detect([library.detected(), sure])
        #expect(try library.store.chooseActionOwner(uuids[0], owner: "self"))
        #expect(try library.store.chooseActionOwner(uuids[1], owner: "self") == false)
        #expect(try library.read(uuids[0]).chosenOwner == "self")
        #expect(try library.read(uuids[1]).chosenOwner == nil)
    }

    @Test func dismissingAndRestoring() throws {
        let library = try Library()
        let uuid = try library.add()
        try library.force(uuid, state: .failed, failure: "offline")
        #expect(try library.store.dismissAction(uuid, at: at(3000)))
        #expect(try library.read(uuid).decidedAt == at(3000))
        #expect(try library.store.restoreAction(uuid, as: .needsYou))
        let action = try library.read(uuid)
        #expect(action.state == .needsYou)
        #expect(action.failure == nil)
        #expect(action.decidedAt == nil)
    }

    /// Dismissing does not settle what became of a call: the restored card still says it is unconfirmed.
    @Test(arguments: [ActionReadiness.ready, .needsYou])
    func restoringACardWithAnUnknownOutcomeKeepsItUnknown(readiness: ActionReadiness) throws {
        let library = try Library()
        let uuid = try library.add()
        #expect(try library.store.startAction(uuid, at: at(3000)))
        #expect(try library.store.failAction(uuid, failure: .unknownOutcome))
        #expect(try library.store.dismissAction(uuid, at: at(3100)))
        #expect(try library.store.waitingActionCount() == 0)
        #expect(try library.store.restoreAction(uuid, as: readiness))
        let action = try library.read(uuid)
        #expect(action.state == .unknownOutcome)
        #expect(action.failure == .unknownOutcome)
        #expect(action.decidedAt == nil)
        #expect(try library.store.waitingActionCount() == 1)
    }

    /// Undo removes what the last call created. After a retry, the unconfirmed earlier call may still have left a
    /// thing of its own, so the warning comes back with the card.
    @Test(
        arguments: [
            (ActionFailure.unknownOutcome, StoredActionState.unknownOutcome),
            (ActionFailure.offline, StoredActionState.ready),
        ], [false, true])
    func undoOfARetriedActionRemembersAnUnconfirmedTry(
        first: (failure: ActionFailure, undone: StoredActionState), held: Bool
    ) throws {
        let library = try Library()
        let uuid = try library.add(library.detected(kind: .task))
        #expect(try library.store.startAction(uuid, at: at(3000)))
        #expect(try library.store.failAction(uuid, failure: first.failure))
        if held {
            let token = try #require(try library.store.holdAction(uuid, until: at(4010), at: at(4000)))
            #expect(try library.store.startHeldAction(uuid, token: token, at: at(4010)))
        } else {
            #expect(try library.store.startAction(uuid, at: at(4000)))
        }
        #expect(try library.read(uuid).failure == nil)
        #expect(
            try library.store.completeAction(uuid, receipt: ActionReceipt(remoteID: "r", completedAt: at(4011))))
        #expect(try library.read(uuid).failure == nil)
        #expect(try library.store.reopenRevertedAction(uuid))
        let action = try library.read(uuid)
        #expect(action.state == first.undone)
        #expect(action.failure == (first.undone == .unknownOutcome ? .unknownOutcome : nil))
        #expect(action.receipt == nil && action.doneAt == nil)
        #expect(action.flags.unconfirmedTry == (first.failure == .unknownOutcome))
    }

    /// A retry that fails for certain settles nothing about the call that got no answer (C12): through the failure,
    /// dismiss and restore the card goes on saying so.
    @Test func theFirstTrysWarningOutlivesACertainFailure() throws {
        let library = try Library()
        let uuid = try library.add()
        #expect(try library.store.startAction(uuid, at: at(3000)))
        #expect(try library.read(uuid).flags.unconfirmedTry == false)
        #expect(try library.store.failAction(uuid, failure: .unknownOutcome))
        #expect(try library.store.startAction(uuid, at: at(3100)))
        #expect(
            try library.store.failAction(
                uuid, failure: .offline, trace: ActionFailureTrace(enabledInZapier: true)))
        let failed = try library.read(uuid)
        #expect(failed.state == .failed && failed.failure == .offline)
        #expect(failed.flags.unconfirmedTry && failed.flags.enabledInZapier)
        #expect(try library.store.dismissAction(uuid, at: at(3200)))
        #expect(try library.store.restoreAction(uuid, as: .ready))
        let restored = try library.read(uuid)
        #expect(restored.state == .ready && restored.flags.unconfirmedTry)
    }

    /// What a card asked may show in no field, so Restore brings back the question and not a `ready` card.
    @Test(arguments: [true, false])
    func restoringKeepsThatTheCardAsked(asked: Bool) throws {
        let library = try Library()
        let uuid = try library.add()
        try library.force(uuid, state: asked ? .needsYou : .ready)
        #expect(try library.store.dismissAction(uuid, at: at(3000)))
        #expect(try library.store.restoreAction(uuid, as: .ready))
        #expect(try library.read(uuid).state == (asked ? .needsYou : .ready))
        // The answer is not remembered past the restore.
        try library.force(uuid, state: .ready)
        #expect(try library.store.dismissAction(uuid, at: at(3100)))
        #expect(try library.store.restoreAction(uuid, as: .ready))
        #expect(try library.read(uuid).state == .ready)
    }

    @Test func aQuitLeavesHeldActionsUnsentAndRunningOnesUnknown() throws {
        let library = try Library()
        let uuids = try library.detect((0..<5).map { library.detected("A\($0)") })
        try library.force(uuids[0], state: .holding)
        try library.force(uuids[1], state: .running)
        try library.force(uuids[2], state: .holding)
        try library.force(uuids[3], state: .running)
        try library.force(uuids[4], state: .holding, failure: "unknownOutcome")
        let recovered = try library.store.recoverInterruptedActions(excluding: [uuids[2], uuids[3]])
        #expect(recovered.reopened == 2)
        #expect(recovered.unknown == 1)
        #expect(
            try uuids.map { try library.read($0).state }
                == [.ready, .unknownOutcome, .holding, .running, .unknownOutcome])
        #expect(try library.read(uuids[1]).failure == .unknownOutcome)
        let all = try library.store.recoverInterruptedActions()
        #expect(all.reopened == 1 && all.unknown == 1)
    }
}

@Suite struct ActionDetectionStoreTests {
    @Test func detectionStartsOnlyForALiveReadyMeetingThatWaitsForIt() throws {
        for status in ActionsStatus.allCases {
            let library = try Library()
            try library.queue.write {
                try $0.execute(sql: "UPDATE meeting SET actions_status = ?", arguments: [status.rawValue])
            }
            let waits = [.none, .needsWriter, .failed].contains(status)
            #expect(try library.store.beginDetection(library.meeting) == (waits ? status : nil), "\(status)")
            #expect(try library.store.actionsStatus(of: library.meeting) == (waits ? .running : status))
        }
        let trashed = try Library()
        try trashed.trash()
        #expect(try trashed.store.beginDetection(trashed.meeting) == nil)
        let processing = try Library()
        try processing.store.setStatus(processing.meeting, status: .processing)
        #expect(try processing.store.beginDetection(processing.meeting) == nil)
    }

    @Test func aResultIsStoredInCardOrderWithWhereItCameFrom() throws {
        let library = try Library()
        var second = library.detected("Second")
        second.content.readiness = .needsYou
        second.content.toolName = "create_issue"
        second.content.schemaFingerprint = "abc"
        second.content.flags = ActionFlags(conditional: true, vendorAIFields: [subject])
        second.taskRef = nil
        let uuids = try library.detect([library.detected("First"), second])

        #expect(try library.store.actionsStatus(of: library.meeting) == .ok)
        let meeting = try library.queue.read {
            try Row.fetchOne($0, sql: "SELECT actions_writer, actions_prompt_version FROM meeting")
        }
        #expect(meeting?["actions_writer"] == ActionsFixtureSet.claudeMark.databaseValue)
        #expect(meeting?["actions_prompt_version"] == "actions1")

        let actions = try library.store.actions(meetingID: library.meeting)
        #expect(actions.map(\.uuid) == uuids)
        #expect(actions.map(\.ordinal) == [0, 1])
        let first = actions[0]
        #expect(first.title == "First")
        #expect(first.meetingID == library.meeting && first.meetingUUID == "m-1")
        #expect(first.kind == .mail && first.connector == ConnectorID(rawValue: "google"))
        #expect(first.origin == .detected && first.state == .ready)
        #expect(first.quote == "I will send it" && first.quoteSegmentID == library.segment)
        #expect(first.quoteStartMs == 4200)
        #expect(first.speakerID == library.speaker && first.speakerName == "Anna Testowa")
        #expect(first.speakerRole == .unsure)
        #expect(first.taskRef == ActionTaskRef(ordinal: 1, textHash: "hash"))
        #expect(first.createdAt == at(2000))
        #expect(first.flags == byClaude() && first.edits == ActionEdits())
        #expect(first.toolName == nil && first.failure == nil && first.receipt == nil)
        #expect(actions[1].state == .needsYou)
        #expect(actions[1].toolName == "create_issue" && actions[1].schemaFingerprint == "abc")
        #expect(actions[1].flags == byClaude(ActionFlags(conditional: true, vendorAIFields: [subject])))
        #expect(actions[1].taskRef == nil)
    }

    @Test func anEmptyResultAndAResultNobodyWaitsFor() throws {
        let library = try Library()
        try library.detect([])
        #expect(try library.store.actionsStatus(of: library.meeting) == .empty)
        #expect(
            try library.store.finishDetection(
                library.meeting, actions: [library.detected()], writer: "w", promptVersion: "p", at: at(1)) == nil)
        #expect(try library.count() == 0)
        #expect(try library.store.actionsStatus(of: library.meeting) == .empty)
    }

    @Test func aResultThatCannotBeStoredWholeStoresNothing() throws {
        let library = try Library()
        _ = try library.store.beginDetection(library.meeting)
        var broken = library.detected()
        broken.evidence.segmentID = 999
        #expect(throws: ActionStoreError.evidenceNotOfMeeting) {
            _ = try library.store.finishDetection(
                library.meeting, actions: [library.detected(), broken], writer: "w", promptVersion: "p", at: at(1))
        }
        #expect(try library.count() == 0)
        #expect(try library.store.actionsStatus(of: library.meeting) == .running)
    }

    /// A valid speaker or segment id of another meeting is refused too: the card must never show that meeting's
    /// label or quote time. The whole result rolls back, the other meeting's rows stay as they were.
    @Test func aSpeakerOrSentenceFromAnotherMeetingIsRefusedWhole() throws {
        let library = try Library()
        let other = try library.otherMeeting(uuid: "m-2", startedAt: 2000)
        let otherSpeaker = try library.store.insertSpeaker(
            meetingID: other, label: "Marek", isSelf: false, channel: .system)
        let otherSegment = try library.store.insertSegment(
            meetingID: other, channel: .system, startMs: 0, endMs: 1000, text: "Other", speakerID: otherSpeaker)
        _ = try library.store.beginDetection(library.meeting)
        var foreignSegment = library.detected()
        foreignSegment.evidence.segmentID = otherSegment
        foreignSegment.evidence.speakerID = otherSpeaker
        #expect(throws: ActionStoreError.evidenceNotOfMeeting) {
            _ = try library.store.finishDetection(
                library.meeting, actions: [library.detected(), foreignSegment], writer: "w", promptVersion: "p",
                at: at(1))
        }
        #expect(try library.count() == 0)
        #expect(try library.store.actionsStatus(of: library.meeting) == .running)
        #expect(try library.store.actions(meetingID: other).isEmpty)
    }

    @Test func aSpeakerFromAnotherMeetingAloneIsRefused() throws {
        let library = try Library()
        let other = try library.otherMeeting(uuid: "m-2", startedAt: 2000)
        let otherSpeaker = try library.store.insertSpeaker(
            meetingID: other, label: "Marek", isSelf: false, channel: .system)
        _ = try library.store.beginDetection(library.meeting)
        var foreignSpeaker = library.detected()
        foreignSpeaker.evidence.speakerID = otherSpeaker
        #expect(throws: ActionStoreError.evidenceNotOfMeeting) {
            _ = try library.store.finishDetection(
                library.meeting, actions: [foreignSpeaker], writer: "w", promptVersion: "p", at: at(1))
        }
        #expect(try library.count() == 0)
        #expect(try library.store.actionsStatus(of: library.meeting) == .running)
    }

    @Test func aSegmentFromAnotherMeetingAloneIsRefused() throws {
        let library = try Library()
        let other = try library.otherMeeting(uuid: "m-2", startedAt: 2000)
        let otherSegment = try library.store.insertSegment(
            meetingID: other, channel: .system, startMs: 0, endMs: 1000, text: "Other")
        _ = try library.store.beginDetection(library.meeting)
        var foreignSegment = library.detected()
        foreignSegment.evidence.segmentID = otherSegment
        #expect(throws: ActionStoreError.evidenceNotOfMeeting) {
            _ = try library.store.finishDetection(
                library.meeting, actions: [foreignSegment], writer: "w", promptVersion: "p", at: at(1))
        }
        #expect(try library.count() == 0)
        #expect(try library.store.actionsStatus(of: library.meeting) == .running)
    }

    @Test(arguments: [
        (DetectionSettlement.needsWriter, ActionsStatus.needsWriter), (.failed, .failed), (.none, .none),
    ])
    func aRunWithoutAResultSettlesOnlyWhileRunning(settlement: DetectionSettlement, status: ActionsStatus) throws {
        let library = try Library()
        #expect(try library.store.settleDetection(library.meeting, as: settlement) == false)
        _ = try library.store.beginDetection(library.meeting)
        #expect(try library.store.settleDetection(library.meeting, as: settlement))
        #expect(try library.store.actionsStatus(of: library.meeting) == status)
    }

    @Test func aDetectionLeftRunningIsQueuedAgainUnlessAJobHoldsIt() throws {
        let library = try Library()
        let other = try library.otherMeeting(uuid: "m-2", startedAt: 2000)
        _ = try library.store.beginDetection(library.meeting)
        _ = try library.store.beginDetection(other)
        #expect(try library.store.recoverInterruptedDetection(excluding: [other]) == 1)
        #expect(try library.store.actionsStatus(of: library.meeting) == ActionsStatus.none)
        #expect(try library.store.actionsStatus(of: other) == .running)
        #expect(try library.store.recoverInterruptedDetection() == 1)
    }

    @Test func aManualCardHasNoQuoteOrSpeakerAndGoesLast() throws {
        let library = try Library()
        let content = NewActionContent(
            kind: .record, connector: ConnectorID(rawValue: "hubspot"), title: "Save", fields: [])
        let alone = try library.otherMeeting(uuid: "m-2", startedAt: 2000)
        let first = try #require(try library.store.insertManualAction(alone, content: content, at: at(1)))
        #expect(try library.read(first).ordinal == 0)

        try library.detect([library.detected(), library.detected()])
        let uuid = try #require(try library.store.insertManualAction(library.meeting, content: content, at: at(1)))
        let action = try library.read(uuid)
        #expect(action.origin == .manual && action.ordinal == 2)
        #expect(action.quote == nil && action.speakerRole == nil && action.speakerID == nil)
        #expect(action.speakerName == nil)
        #expect(action.taskRef == nil)

        try library.trash()
        #expect(try library.store.insertManualAction(library.meeting, content: content, at: at(1)) == nil)
        #expect(try library.store.insertManualAction(999, content: content, at: at(1)) == nil)
    }

    @Test func seeingTheActionsIsRemembered() throws {
        let library = try Library()
        #expect(try library.store.actionsSeenAt(of: library.meeting) == nil)
        try library.store.markActionsSeen(library.meeting, at: at(7000))
        #expect(try library.store.actionsSeenAt(of: library.meeting) == at(7000))
    }
}

@Suite struct ActionJSONTests {
    private static let values: [(ActionFieldType, ActionValue)] = [
        (.text, .text("Hi")),
        (.longText, .longText("one\ntwo")),
        (
            .people,
            .people([
                ActionPerson(name: "Anna Testowa", address: "anna@example.com", speakerID: "3"),
                ActionPerson(name: "Marek"),
            ])
        ),
        (.date, .date(.day(year: 2026, month: 12, day: 14))),
        (.dateTime, .date(.dateTime(Date(timeIntervalSinceReferenceDate: 100.25)))),
        (
            .timeRange,
            .timeRange(
                ActionTimeRange(
                    start: Date(timeIntervalSinceReferenceDate: 100), end: Date(timeIntervalSinceReferenceDate: 200)))
        ),
        (.choice, .choice(ActionChoice(id: "p1", title: "High", value: .number(Decimal(string: "1")!)))),
        (
            .choices,
            .choices([
                ActionChoice(id: "a", title: "A"),
                ActionChoice(id: "b", title: "B", value: .number(Decimal(string: "12345678901234567890.5")!)),
            ])
        ),
        (.number, .number(Decimal(string: "-0.000000000000000001234")!)),
        (.toggle, .toggle(false)),
        (.textList, .textList(["x", "y"])),
        (.unsupported, .unsupported(reason: "object")),
        (.text, .empty),
    ]

    private static var fields: [StoredActionField] {
        values.enumerated().map { index, pair in
            StoredActionField(id: ActionFieldID(rawValue: "f\(index)"), type: pair.0, value: pair.1)
        }
    }

    @Test func everyValueRoundTripsAsProposedAndAsAnEdit() throws {
        let library = try Library()
        var action = library.detected()
        action.content.fields = Self.fields
        let uuid = try library.add(action)
        #expect(try library.read(uuid).proposed == Self.fields)
        #expect(try library.read(uuid).fields == Self.fields)

        // Every field gets another field's value, so an edit that was lost would show. One that this build cannot edit
        // keeps its own.
        let values = Self.values.map(\.1)
        var shifted = Array(values.dropFirst() + values.prefix(1))
        for (index, field) in Self.fields.enumerated() {
            let isKnown = field.type != .unsupported
            #expect(try library.store.editActionField(uuid, field: field.id, value: shifted[index]) == isKnown)
            if !isKnown { shifted[index] = field.value }
        }
        let edited = try library.read(uuid)
        #expect(edited.fields.map(\.value) == shifted)
        #expect(edited.fields.map(\.type) == Self.fields.map(\.type))
        #expect(edited.proposed == Self.fields)
    }

    /// The stored format is on users' disks: a change to it must keep reading these texts.
    @Test func theStoredTextOfTheColumnsIsFixed() throws {
        let library = try Library()
        var action = library.detected()
        action.content.fields = [
            StoredActionField(id: subject, type: .text, value: .text("Hi")),
            StoredActionField(
                id: ActionFieldID(rawValue: "due"), type: .date,
                value: .date(.day(year: 2026, month: 12, day: 14))),
            StoredActionField(
                id: ActionFieldID(rawValue: "priority"), type: .choice,
                value: .choice(ActionChoice(id: "p", title: "P", value: .number(2)))),
        ]
        action.content.flags = ActionFlags(ambiguousDate: true)
        let uuid = try library.add(action)
        let proposed =
            #"{"fields":[{"id":"subject","type":"text","value":{"text":"Hi","type":"text"}},"#
            + #"{"id":"due","type":"date","value":{"day":{"day":14,"month":12,"year":2026},"type":"day"}},"#
            + #"{"id":"priority","type":"choice","value":{"choices":[{"id":"p","number":"2","title":"P"}],"#
            + #""type":"choice"}}],"v":1}"#
        #expect(try library.row(uuid)["proposed_json"] == proposed.databaseValue)
        #expect(try library.row(uuid)["speaker_name"] == "Speaker 1".databaseValue)
        let flags =
            #"{"ambiguousDate":true,"asksBesides":false,"asksForCondition":false,"conditional":false,"enabledInZapier":false,"#
            + #""fallbackLayout":false,"fileConfirmed":false,"needsFile":false,"notYetEnabled":false,"#
            + #""otherSpeakerAddress":false,"ownerUnknown":false,"personUnconfirmed":false,"suggestedDate":false,"suggestedLength":false,"#
            + #""unconfirmedDate":false,"unconfirmedTry":false,"vendorAIFields":[],"#
            + #""withdrawalReported":false,"writtenBy":"claude"}"#
        #expect(try library.row(uuid)["flags_json"] == flags.databaseValue)
        #expect(try library.row(uuid)["edited_json"] == .null)
        #expect(try library.store.editActionField(uuid, field: subject, value: .toggle(true)))
        #expect(try library.store.chooseActionAccount(uuid, accountID: "work"))
        let edits = #"{"v":1,"values":[{"id":"subject","value":{"toggle":true,"type":"toggle"}}],"account":"work"}"#
        #expect(try library.row(uuid)["edited_json"] == edits.databaseValue)

        #expect(try library.store.startAction(uuid, at: at(3000)))
        let link = try #require(URL(string: "https://example.com/browse/SALES-1"))
        #expect(
            try library.store.completeAction(
                uuid,
                receipt: ActionReceipt(
                    remoteID: "SALES-1", link: link, completedAt: Date(timeIntervalSinceReferenceDate: 100)),
                webhookID: "hook-1"))
        let receipt =
            #"{"completedAt":100,"link":"https://example.com/browse/SALES-1","remoteID":"SALES-1","v":1,"#
            + #""webhookID":"hook-1"}"#
        #expect(try library.row(uuid)["receipt_json"] == receipt.databaseValue)
    }

    /// An ordinary connector's proposal holds only the proposed fields: the meeting's speaker is stored in its own
    /// column, not in the text a connector would read.
    @Test func theSpeakerNameIsStoredApartFromTheProposal() throws {
        let library = try Library()
        var action = library.detected()
        action.evidence.speakerName = "Marek"
        let uuid = try library.add(action)
        let proposed =
            #"{"fields":[{"id":"subject","type":"text","value":{"text":"Offer","type":"text"}}],"v":1}"#
        #expect(try library.row(uuid)["proposed_json"] == proposed.databaseValue)
        #expect(try library.row(uuid)["speaker_name"] == "Marek".databaseValue)
        // A manual card has no speaker name at all.
        let manual = try #require(
            try library.store.insertManualAction(
                library.meeting,
                content: NewActionContent(
                    kind: .record, connector: ConnectorID(rawValue: "hubspot"), title: "Save", fields: []),
                at: at(1)))
        #expect(try library.row(manual)["speaker_name"] == DatabaseValue.null)
    }

    /// The other direction: these texts, written out here and not by the code under test, keep reading as this.
    @Test func theStoredTextsReadBack() throws {
        let library = try Library()
        let uuid = try library.add()
        let proposed = #"""
            {"v":1,"fields":[
            {"id":"a","type":"text","value":{"type":"text","text":"Hi"}},
            {"id":"b","type":"longText","value":{"type":"longText","text":"Long"}},
            {"id":"c","type":"people","value":{"type":"people","people":[
                {"name":"Anna Testowa","address":"anna@example.com","speakerID":"3"},{"name":"Marek"}]}},
            {"id":"d","type":"date","value":{"type":"day","day":{"year":2026,"month":12,"day":14}}},
            {"id":"e","type":"dateTime","value":{"type":"dateTime","date":100.25}},
            {"id":"f","type":"timeRange","value":{"type":"timeRange","start":100,"end":200}},
            {"id":"g","type":"choice","value":{"type":"choice","choices":[{"id":"p","title":"P","number":"1.5"}]}},
            {"id":"h","type":"choices","value":{"type":"choices","choices":[{"id":"a","title":"A","text":"x"}]}},
            {"id":"i","type":"number","value":{"type":"number","number":"-2.5"}},
            {"id":"j","type":"toggle","value":{"type":"toggle","toggle":true}},
            {"id":"k","type":"textList","value":{"type":"textList","list":["x","y"]}},
            {"id":"l","type":"unsupported","value":{"type":"unsupported","text":"object"}},
            {"id":"m","type":"text","value":{"type":"empty"}}]}
            """#
        let edited = #"{"v":1,"account":"work","values":[{"id":"a","value":{"type":"text","text":"Hello"}}]}"#
        let receipt = #"""
            {"v":1,"remoteID":"SALES-1","link":"https://example.com/browse/SALES-1","completedAt":100,
            "webhookID":"hook-1","executionID":"run-1","openedAsDraft":true}
            """#
        let flags = #"{"otherSpeakerAddress":true,"vendorAIFields":["a"]}"#
        try library.queue.write {
            try $0.execute(
                sql: """
                    UPDATE meeting_action SET speaker_id = NULL, quote_segment_id = NULL,
                        speaker_name = 'Speaker 2', proposed_json = ?, edited_json = ?, receipt_json = ?, flags_json = ?
                    """,
                arguments: [proposed, edited, receipt, flags])
        }
        let action = try library.read(uuid)
        let start = Date(timeIntervalSinceReferenceDate: 100)
        let values: [ActionValue] = [
            .text("Hi"), .longText("Long"),
            .people([
                ActionPerson(name: "Anna Testowa", address: "anna@example.com", speakerID: "3"),
                ActionPerson(name: "Marek"),
            ]),
            .date(.day(year: 2026, month: 12, day: 14)),
            .date(.dateTime(Date(timeIntervalSinceReferenceDate: 100.25))),
            .timeRange(ActionTimeRange(start: start, end: Date(timeIntervalSinceReferenceDate: 200))),
            .choice(ActionChoice(id: "p", title: "P", value: .number(Decimal(string: "1.5")!))),
            .choices([ActionChoice(id: "a", title: "A", value: .text("x"))]),
            .number(Decimal(string: "-2.5")!), .toggle(true), .textList(["x", "y"]), .unsupported(reason: "object"),
            .empty,
        ]
        #expect(action.proposed.map(\.value) == values)
        #expect(action.proposed.map(\.id.rawValue).joined() == "abcdefghijklm")
        #expect(action.speakerName == "Speaker 2")
        let greeting = ActionEdits.Value(id: ActionFieldID(rawValue: "a"), value: .text("Hello"))
        #expect(action.edits == ActionEdits(values: [greeting], account: "work"))
        #expect(
            action.receipt
                == StoredActionReceipt(
                    remoteID: "SALES-1", link: URL(string: "https://example.com/browse/SALES-1"), completedAt: start,
                    webhookID: "hook-1", executionID: "run-1", openedAsDraft: true))
        #expect(action.flags == ActionFlags(otherSpeakerAddress: true, vendorAIFields: [.init(rawValue: "a")]))
    }

    // MARK: A reported withdrawal

    /// A promise that was taken back and made again, and one nobody took back, stored as detection found them.
    private func addDetected(to library: Library) throws -> (asks: String, ready: String) {
        let lines = [
            "Wyślę ofertę Tomkowi.", "Nie wyślę oferty Tomkowi.", "Dobra, wyślę ofertę Tomkowi.", "Wyślę notatkę Oli.",
        ]
        func mail(_ quote: String, _ title: String, _ to: String) -> [String: Any] {
            PipelineFixtures.action("mail", "google", quote, title: title, ["to": [to]])
        }
        let outcome = try PipelineFixtures.pipeline(lines.map { (PipelineFixtures.marta, $0) }).detect([
            PipelineFixtures.answer(
                [mail("Dobra, wyślę ofertę Tomkowi", "Oferta", "Tomek"), mail("Wyślę notatkę Oli", "Notatka", "Ola")],
                withdrawals: [PipelineFixtures.withdrawal("mail", "Oferta", "Nie wyślę oferty Tomkowi")])
        ])
        let uuids = try library.detect(
            outcome.actions.map {
                var action = $0
                (action.evidence.segmentID, action.evidence.speakerID) = (library.segment, library.speaker)
                return action
            })
        try #require(uuids.count == 2)
        let asks = try #require(try uuids.first { try library.read($0).title == "Oferta" })
        return (asks, try #require(uuids.first { $0 != asks }))
    }

    @Test func aStoredCardStillAsksBecauseOfTheWithdrawal() throws {
        let library = try Library()
        let cards = try addDetected(to: library)
        #expect(try library.read(cards.asks).flags == byClaude(ActionFlags(withdrawalReported: true)))
        #expect(try library.read(cards.asks).state == .needsYou)
        #expect(try library.read(cards.ready).flags == byClaude())
        #expect(try library.read(cards.ready).state == .ready)
        // The flag decides, not what else the row says.
        try library.force(cards.asks, state: .ready)
        #expect(try library.read(cards.asks).state == .needsYou)
        #expect(try library.store.actionInbox(limit: 9).first { $0.uuid == cards.asks }?.state == .needsYou)
        for state in StoredActionState.allCases where state != .ready {
            try library.force(cards.asks, state: state)
            #expect(try library.read(cards.asks).state == state)
        }
    }

    /// Whole fields, an edit or a Restore make no such card ready. The user's answer does.
    @Test func onlyAnAnswerLetsACardWithAWithdrawalBeReady() throws {
        let library = try Library()
        let uuid = try addDetected(to: library).asks
        func stored() throws -> DatabaseValue? { try library.row(uuid)["state"] }
        #expect(try library.store.editActionField(uuid, field: subject, value: .text("Nowa oferta")))
        #expect(try library.store.setActionReadiness(uuid, .ready))
        #expect(try stored() == "needsYou".databaseValue)
        #expect(try library.store.holdAction(uuid, until: at(3010), at: at(3000)) == nil)
        #expect(try library.store.startAction(uuid, at: at(3000)) == false)
        #expect(try library.store.dismissAction(uuid, at: at(3000)))
        #expect(try library.store.restoreAction(uuid, as: .ready))
        #expect(try stored() == "needsYou".databaseValue)

        #expect(try library.store.answerReportedWithdrawal(uuid))
        #expect(try library.read(uuid).flags == byClaude() && library.read(uuid).state == .needsYou)
        #expect(try library.store.answerReportedWithdrawal(uuid) == false)
        #expect(try library.store.setActionReadiness(uuid, .ready))
        #expect(try library.read(uuid).state == .ready)
        #expect(try library.store.dismissAction(uuid, at: at(3000)))
        #expect(try library.store.restoreAction(uuid, as: .ready))
        #expect(try library.read(uuid).state == .ready)
    }

    /// A card somebody stores as ready with the flag is not.
    @Test func aCardIsNotStoredAsReadyBesideAWithdrawal() throws {
        let library = try Library()
        var action = library.detected()
        action.content.flags = ActionFlags(conditional: true, withdrawalReported: true)
        let uuid = try library.add(action)
        #expect(action.content.readiness == .ready)
        #expect(try library.row(uuid)["state"] == "needsYou".databaseValue)
        // The answer leaves the other flags.
        #expect(try library.store.answerReportedWithdrawal(uuid))
        #expect(try library.read(uuid).flags == byClaude(ActionFlags(conditional: true)))
    }

    /// What an older build stored has no such key, and what a newer one adds is ignored.
    @Test(arguments: [
        (#"{}"#, false),
        (
            #"{"ambiguousDate":false,"conditional":false,"enabledInZapier":false,"fallbackLayout":false,"#
                + #""notYetEnabled":false,"otherSpeakerAddress":false,"vendorAIFields":[]}"#, false
        ),
        (#"{"withdrawalReported":true}"#, true), (#"{"withdrawalReported":false}"#, false),
        (#"{"somethingNewer":{"a":[1]},"withdrawalReported":true}"#, true), (#"{"somethingNewer":"a"}"#, false),
    ])
    func flagsOfAnotherBuildAreRead(_ json: String, _ isReported: Bool) throws {
        let library = try Library()
        let uuid = try library.add()
        try library.queue.write { try $0.execute(sql: "UPDATE meeting_action SET flags_json = ?", arguments: [json]) }
        #expect(try library.read(uuid).flags == ActionFlags(withdrawalReported: isReported))
        #expect(try library.read(uuid).state == (isReported ? .needsYou : .ready))
        #expect(try library.store.setActionReadiness(uuid, .ready))
        #expect(try library.read(uuid).state == (isReported ? .needsYou : .ready))
    }

    /// A damaged flag is no "no": the card is not shown without its warning.
    @Test(arguments: ["\"yes\"", "1", "[true]"])
    func aFlagOfAnotherTypeIsNotReadAsNo(_ value: String) throws {
        let library = try Library()
        let uuid = try library.add()
        try library.queue.write {
            try $0.execute(
                sql: "UPDATE meeting_action SET flags_json = ?", arguments: ["{\"withdrawalReported\":\(value)}"])
        }
        #expect(try library.store.action(uuid: uuid) == nil)
    }

    /// Nothing of what was said goes into the flags: yes and no, the list of a connector's fields, empty here, and
    /// which of a closed set of writers made the card.
    @Test func theFlagsHoldNoWordsOfTheMeeting() throws {
        let library = try Library()
        let cards = try addDetected(to: library)
        for uuid in [cards.asks, cards.ready] {
            let stored = try #require(try library.row(uuid)["flags_json"])
            let json = try #require(String.fromDatabaseValue(stored))
            var flags = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
            #expect((flags.removeValue(forKey: "vendorAIFields") as? [Any])?.isEmpty == true)
            #expect(flags["withdrawalReported"] as? Bool == (uuid == cards.asks))
            #expect(flags.removeValue(forKey: "writtenBy") as? String == "claude")
            #expect(!flags.isEmpty)
            for (key, value) in flags {
                #expect(CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID(), "\(key)")
            }
        }
    }

    @Test func anEditReplacesTheEarlierOneAndAFieldTheCardLacksIsRefused() throws {
        let library = try Library()
        let uuid = try library.add()
        #expect(try library.store.editActionField(uuid, field: subject, value: .text("one")))
        #expect(try library.store.editActionField(uuid, field: subject, value: .text("two")))
        #expect(
            try library.store.editActionField(uuid, field: ActionFieldID(rawValue: "cc"), value: .text("x")) == false)
        let action = try library.read(uuid)
        #expect(action.edits.values == [ActionEdits.Value(id: subject, value: .text("two"))])
        #expect(action.edits.account == nil)
        #expect(try library.store.chooseActionAccount(uuid, accountID: "work"))
        #expect(try library.read(uuid).edits.account == "work")
        #expect(try library.read(uuid).fields.first?.value == .text("two"))
    }

    /// Which account a mail goes from and who the user says will do it change nothing of the card's content.
    @Test func onlyAChangeToAFieldMarksACardEdited() throws {
        let library = try Library()
        let uuid = try library.add()
        #expect(try library.read(uuid).isEdited == false)
        #expect(try library.store.chooseActionAccount(uuid, accountID: "work"))
        #expect(try library.store.chooseActionOwner(uuid, owner: "self"))
        #expect(try library.read(uuid).edits.account == "work")
        #expect(try library.read(uuid).isEdited == false)
        #expect(try library.store.editActionField(uuid, field: subject, value: .text("New")))
        #expect(try library.read(uuid).isEdited)
        #expect(try library.store.chooseActionAccount(uuid, accountID: "home"))
        #expect(try library.read(uuid).isEdited)
    }

    @Test func aValueTypeFromANewerBuildReadsAsUnsupported() throws {
        let library = try Library()
        let uuid = try library.add()
        try library.queue.write {
            try $0.execute(
                sql: """
                    UPDATE meeting_action SET proposed_json =
                        '{"v":1,"fields":[{"id":"subject","type":"map","value":{"type":"hologram"}}]}'
                    """)
        }
        #expect(try library.read(uuid).proposed.first?.value == .unsupported(reason: "hologram"))
    }

    /// A newer build may add a key or a value type at `"v":1`, with no migration. After a downgrade an edit changes
    /// only its own entry and leaves the rest of `edited_json` as it was.
    @Test func anEditKeepsWhatANewerBuildStoredNextToIt() throws {
        let library = try Library()
        var detected = library.detected()
        let body = ActionFieldID(rawValue: "body")
        let cc = ActionFieldID(rawValue: "cc")
        detected.content.fields += [
            StoredActionField(id: body, type: .longText, value: .empty),
            StoredActionField(id: cc, type: .text, value: .empty),
        ]
        let uuid = try library.add(detected)
        let hologram = #"{"id":"body","value":{"type":"hologram","mesh":[1.50,9007199254740993]}}"#
        let newer =
            #"{"v":1,"values":[{"id":"subject","value":{"type":"text","text":"Old"},"by":"later"},"#
            + hologram + #"],"signature":{"id":"s1"}}"#
        try library.queue.write {
            try $0.execute(sql: "UPDATE meeting_action SET edited_json = ?", arguments: [newer])
        }
        #expect(try library.store.editActionField(uuid, field: subject, value: .text("New")))
        #expect(try library.store.editActionField(uuid, field: cc, value: .toggle(true)))
        #expect(try library.store.chooseActionAccount(uuid, accountID: "work"))
        let kept =
            #"{"v":1,"values":[{"id":"subject","value":{"text":"New","type":"text"},"by":"later"},"#
            + hologram + #",{"id":"cc","value":{"toggle":true,"type":"toggle"}}],"signature":{"id":"s1"},"#
            + #""account":"work"}"#
        #expect(try library.row(uuid)["edited_json"] == kept.databaseValue)
        #expect(
            try library.read(uuid).fields.map(\.value)
                == [.text("New"), .unsupported(reason: "hologram"), .toggle(true)])
    }

    @Test(arguments: [
        "proposed_json = 'garbage'", #"proposed_json = '{"v":2,"fields":[]}'"#, "edited_json = 'garbage'",
        #"edited_json = '{"v":2,"values":[]}'"#,
        #"proposed_json = '{"v":1,"fields":[{"id":"subject","type":"text","value":{"type":"text"}}]}'"#,
        "state = 'later'", "origin = 'later'",
    ])
    func aRowThisBuildCannotReadIsLeftOutAndNotOverwritten(assignment: String) throws {
        let library = try Library()
        let uuid = try library.add()
        try library.queue.write { try $0.execute(sql: "UPDATE meeting_action SET \(assignment)") }
        let before = try library.row(uuid)
        #expect(try library.store.action(uuid: uuid) == nil)
        #expect(try library.store.actions(meetingID: library.meeting).isEmpty)
        #expect(try library.store.actionInbox(limit: 10).isEmpty)
        #expect(try library.store.editActionField(uuid, field: subject, value: .text("x")) == false)
        #expect(try library.row(uuid) == before)
    }

    /// SQLite's JSON ends a text at a NUL, so another id than the picked one would be kept.
    @Test func anAccountIdWithANULIsRefused() throws {
        let library = try Library()
        let uuid = try library.add()
        #expect(try library.store.chooseActionAccount(uuid, accountID: "home"))
        let before = try library.row(uuid)
        #expect(throws: ActionStoreError.accountWithNUL) {
            try library.store.chooseActionAccount(uuid, accountID: "work\u{0}other")
        }
        #expect(try library.row(uuid) == before)
    }

    /// A BLOB that spells a uuid reads as a text in GRDB, and SQLite never finds the row by that text.
    @Test func aUUIDThatIsNotATextIsRefused() throws {
        let library = try Library()
        let uuid = try library.add()
        try library.queue.write {
            try $0.execute(sql: "UPDATE meeting_action SET uuid = CAST(uuid AS BLOB)")
        }
        #expect(try library.store.actions(meetingID: library.meeting).isEmpty)
        #expect(try library.store.actionInbox(limit: 10).isEmpty)
        #expect(try library.store.waitingActionCount() == 0)
        #expect(try library.store.action(uuid: uuid) == nil)
    }

    /// GRDB describes an error with the statement and its arguments. What leaves the store has only SQLite's code.
    @Test func aDatabaseErrorLeavesTheStoreWithoutContent() throws {
        let library = try Library()
        var caught: (any Error)?
        do {
            try library.store.write {
                try $0.execute(
                    sql: "INSERT INTO meeting_action (uuid, title) VALUES (?, ?)", arguments: ["a", "Zielony Projekt"])
            }
        } catch { caught = error }
        guard case .database(let code)? = caught as? MeetingsStoreError else {
            Issue.record("not a content-free error")
            return
        }
        #expect(code & 0xff == 19, "SQLITE_CONSTRAINT")
        #expect(caught.map { String(reflecting: $0) }?.contains("Zielony") == false)
        #expect(throws: MeetingsStoreError.self) { try library.store.read { try $0.execute(sql: "nonsense") } }
        #expect(throws: MeetingsStoreError.unreadable) {
            _ = try library.store.read { try Int.fetchAll($0, sql: "SELECT NULL AS zielony") }
        }
    }

    @Test func everyFailureIsStoredAsItsCode() throws {
        let failures: [(ActionFailure, String)] = [
            (.offline, "offline"), (.notConnected, "notConnected"), (.signInExpired, "signInExpired"),
            (.forbidden, "forbidden"), (.notFound, "notFound"), (.rateLimited, "rateLimited"), (.timeout, "timeout"),
            (.needsField(ActionFieldID(rawValue: "component")), "needsField:component"), (.rejected, "rejected"),
            (.serverError, "serverError"), (.schemaChanged, "schemaChanged"),
            (.unsupportedField("Story: points"), "unsupportedField:Story: points"),
            (.unknownOutcome, "unknownOutcome"), (.unsupported, "unsupported"),
        ]
        for (failure, code) in failures {
            let library = try Library()
            let uuid = try library.add()
            #expect(try library.store.startAction(uuid, at: at(1)))
            #expect(try library.store.failAction(uuid, failure: failure))
            #expect(try library.row(uuid)["failure"] == code.databaseValue)
            let action = try library.read(uuid)
            #expect(action.failure == failure, "\(code)")
            #expect(action.state == (failure == .unknownOutcome ? .unknownOutcome : .failed), "\(code)")
        }
        #expect(ActionFailure(storedCode: "later") == nil)
        #expect(ActionFailure(storedCode: "offline:x") == nil)
        #expect(ActionFailure(storedCode: "needsField") == nil)
    }

    @Test func aFailedZapierRunKeepsThatTheActionIsNowOn() throws {
        let library = try Library()
        var action = library.detected()
        action.content.flags = ActionFlags(notYetEnabled: true)
        let uuid = try library.add(action)
        #expect(try library.store.startAction(uuid, at: at(1)))
        #expect(try library.store.failAction(uuid, failure: .rejected, trace: .init(enabledInZapier: true)))
        var failed = try library.read(uuid).flags
        failed.sent = nil
        #expect(failed == byClaude(ActionFlags(notYetEnabled: true, enabledInZapier: true)))
        #expect(try library.read(uuid).receipt == nil)
        // A retry that fails without a trace keeps it.
        #expect(try library.store.startAction(uuid, at: at(2)))
        #expect(try library.store.failAction(uuid, failure: .rejected))
        #expect(try library.read(uuid).flags.enabledInZapier)
    }
}

@Suite struct ActionLifecycleTests {
    /// A late success answers its own call and no other: `started_at` names it.
    @Test func aLateSuccessAnswersOnlyTheCallThatMadeIt() throws {
        let library = try Library()
        let uuid = try library.add()
        #expect(try library.store.startAction(uuid, at: at(3000)))
        #expect(try library.store.recoverInterruptedActions().unknown == 1)
        let receipt = ActionReceipt(remoteID: "made", completedAt: at(3001))
        func complete(startedAt: TimeInterval) throws -> Bool {
            try library.store.completeLateAction(
                uuid, receipt: receipt, startedAt: at(startedAt), earlierTry: false)
        }
        #expect(try complete(startedAt: 2999) == false)
        #expect(try library.row(uuid)["state"] == "unknownOutcome".databaseValue)
        #expect(try complete(startedAt: 3000))
        #expect(try library.row(uuid)["state"] == "done".databaseValue)
    }

    /// A late success of a webhook keeps the webhook's name, so nobody is asked to remove it from the card's app.
    @Test func aLateSuccessOfAWebhookIsNotRevertible() throws {
        let library = try Library()
        let uuid = try library.add()
        #expect(try library.store.startAction(uuid, at: at(3000)))
        #expect(try library.store.recoverInterruptedActions().unknown == 1)
        #expect(
            try library.store.completeLateAction(
                uuid, receipt: ActionReceipt(remoteID: "made", completedAt: at(3001)), startedAt: at(3000),
                earlierTry: false, webhookID: "hook-1"))
        #expect(try library.read(uuid).receipt?.webhookID == "hook-1")
        #expect(try library.read(uuid).receipt?.revertibleID == nil)
    }

    @Test(arguments: [false, true])
    func trashHidesTheActionsAndCancelsHoldsAndRestoreShowsThem(all: Bool) throws {
        let library = try Library()
        let uuids = try library.detect([library.detected(), library.detected(), library.detected()])
        #expect(try library.store.holdAction(uuids[0], until: at(3010), at: at(3000)) != nil)
        try library.force(uuids[1], state: .holding, failure: "unknownOutcome")
        try library.force(uuids[2], state: .running)
        if all {
            #expect(try library.store.trashAll(at: at(5000)).moved == 1)
        } else {
            try library.trash()
        }
        #expect(try library.store.action(uuid: uuids[0]) == nil)
        #expect(try library.store.actions(meetingID: library.meeting).isEmpty)
        #expect(try library.store.actionInbox(limit: 10).isEmpty)
        #expect(try library.store.waitingActionCount() == 0)

        _ = try library.store.restore(uuids: ["m-1"])
        let actions = try library.store.actions(meetingID: library.meeting)
        #expect(actions.map(\.state) == [.ready, .unknownOutcome, .running])
        #expect(actions[0].holdUntil == nil)
        #expect(try library.store.waitingActionCount() == 2)
    }

    @Test(arguments: ["delete", "purge", "retention", "clear"])
    func actionsGoWithTheirMeeting(how: String) throws {
        let library = try Library()
        _ = try library.add()
        #expect(try library.count() == 1)
        switch how {
        case "delete": try library.store.deleteMeetings([library.meeting])
        case "purge":
            try library.trash()
            #expect(try library.count() == 1)
            try library.store.purgeTrashed(olderThan: at(6000))
        case "retention": try library.store.applyRetention(cutoff: at(2000))
        default: try library.store.deleteAll()
        }
        #expect(try library.count() == 0)
    }

    @Test func aDeletedSpeakerOrSentenceLeavesTheActionWithItsQuote() throws {
        let library = try Library()
        let uuid = try library.add()
        try library.queue.write {
            try $0.execute(sql: "DELETE FROM meeting_segment")
            try $0.execute(sql: "DELETE FROM meeting_speaker")
        }
        let action = try library.read(uuid)
        #expect(action.quote == "I will send it" && action.speakerRole == .unsure)
        #expect(action.quoteSegmentID == nil && action.quoteStartMs == nil)
        #expect(action.speakerID == nil && action.speakerName == "Speaker 1")
    }

    @Test func anUnsureSpeakerWithoutASpeakerRowStillHasAName() throws {
        let library = try Library()
        var action = library.detected()
        action.evidence.speakerID = nil
        action.evidence.segmentID = nil
        let uuid = try library.add(action)
        #expect(try library.read(uuid).speakerName == "Speaker 1")
        #expect(try library.read(uuid).speakerID == nil)
    }

    @Test func aRenameAndAMergeKeepTheActionOnItsSpeaker() throws {
        let library = try Library()
        let target = try library.store.insertSpeaker(
            meetingID: library.meeting, label: "Marek", isSelf: false, channel: .system)
        let uuid = try library.add()
        #expect(try library.store.chooseActionOwner(uuid, owner: String(library.speaker)))
        try library.store.renameSpeaker(library.speaker, label: "Anna Nowak")
        #expect(try library.read(uuid).speakerName == "Anna Nowak")
        try library.store.mergeSpeaker(library.speaker, into: target, meetingID: library.meeting)
        let action = try library.read(uuid)
        #expect(action.speakerID == target && action.speakerName == "Marek")
        #expect(action.chosenOwner == String(target))
    }

    @Test func aSecondSpeakerPlanKeepsTheActionOnTheNameTheUserGave() throws {
        let library = try Library()
        let uuid = try library.add()
        #expect(try library.store.chooseActionOwner(uuid, owner: String(library.speaker)))
        try library.store.renameSpeaker(library.speaker, label: "Anna Nowak")
        try library.replan(["Mówca 1"], assignments: [library.segment: 0])
        let new = try #require(try library.store.speakers(meetingID: library.meeting).first)
        #expect(new.id != library.speaker && new.label == "Anna Nowak")
        let action = try library.read(uuid)
        #expect(action.speakerID == new.id && action.speakerName == "Anna Nowak")
        #expect(action.chosenOwner == String(new.id))
    }

    /// Without the name the action has no speaker of its own: the card names who the transcript gives the quoted
    /// sentence to, or else the name at detection. The answer names no speaker of the meeting (ids are never used
    /// again), so it is never read as another person.
    @Test(arguments: [
        ("no shared segment", "Speaker 1"), ("never named", "Mówca 1"), ("the seat went to another name", "Marek"),
    ])
    func aSecondSpeakerPlanNeverHandsAnActionToAnotherName(_ why: String, _ shown: String) throws {
        let library = try Library()
        let other = try library.store.insertSpeaker(
            meetingID: library.meeting, label: "Mówca 2", isSelf: false, channel: .system)
        let segments = try (0..<2).map { index in
            try library.store.insertSegment(
                meetingID: library.meeting, channel: .system, startMs: 7000 + index * 1000,
                endMs: 7500 + index * 1000, text: "Zielony", speakerID: other)
        }
        let uuid = try library.add()
        #expect(try library.store.chooseActionOwner(uuid, owner: String(library.speaker)))
        if why != "never named" { try library.store.renameSpeaker(library.speaker, label: "Anna Nowak") }
        var assignments = [segments[0]: 0, segments[1]: 0]
        if why != "no shared segment" { assignments[library.segment] = 0 }
        // Both old speakers end in one voice, and the other one has more of it.
        if why == "the seat went to another name" { try library.store.renameSpeaker(other, label: "Marek") }
        try library.replan(["Mówca 1"], assignments: assignments)
        let action = try library.read(uuid)
        #expect(action.speakerID == nil && action.speakerName == shown, "\(why)")
        #expect(action.chosenOwner == String(library.speaker), "\(why)")
        let ids = try library.store.speakers(meetingID: library.meeting).map(\.id)
        #expect(!ids.contains(library.speaker), "\(why)")
    }

    /// One old speaker was two voices: the name goes to the voice with more of its sentences. An action that quotes a
    /// sentence of the other voice does not move to that name, so the card never credits it with a line the
    /// transcript gives to someone else; "Who will do it?" is the user's own answer and follows the name.
    @Test(arguments: ["the quoted sentence goes with the name", "it goes to the other voice", "no quoted sentence"])
    func inASplitVoiceAnActionsSpeakerFollowsOnlyWithItsSentence(_ why: String) throws {
        let library = try Library()
        let others = try (0..<2).map { index in
            try library.store.insertSegment(
                meetingID: library.meeting, channel: .system, startMs: 7000 + index * 1000,
                endMs: 7500 + index * 1000, text: "Zielony", speakerID: library.speaker)
        }
        var detected = library.detected()
        if why == "no quoted sentence" { detected.evidence.segmentID = nil }
        let uuid = try library.add(detected)
        #expect(try library.store.chooseActionOwner(uuid, owner: String(library.speaker)))
        try library.store.renameSpeaker(library.speaker, label: "Anna Nowak")
        let quotedVoice = why == "the quoted sentence goes with the name" ? 0 : 1
        try library.replan(
            ["Mówca 1", "Mówca 2"], assignments: [others[0]: 0, others[1]: 0, library.segment: quotedVoice])
        let named = try #require(try library.store.speakers(meetingID: library.meeting).first)
        #expect(named.label == "Anna Nowak")
        let action = try library.read(uuid)
        #expect(action.chosenOwner == String(named.id), "\(why)")
        if why == "it goes to the other voice" {
            #expect(action.speakerID == nil && action.speakerName == "Mówca 2", "\(why)")
        } else {
            #expect(action.speakerID == named.id && action.speakerName == "Anna Nowak", "\(why)")
        }
    }

    /// "To ja" on a speaker without a typed name moves to the new speaker, and the actions go with it under the same
    /// rule as with a name.
    @Test(arguments: [false, true])
    func toJaWithoutATypedNameKeepsItsActions(quotedInAnotherVoice: Bool) throws {
        let library = try Library()
        let owner = try library.store.insertSpeaker(
            meetingID: library.meeting, label: "Mówca 2", isSelf: false, channel: .system)
        let segments = try (0..<3).map { index in
            try library.store.insertSegment(
                meetingID: library.meeting, channel: .system, startMs: 7000 + index * 1000,
                endMs: 7500 + index * 1000, text: "Zielony", speakerID: owner)
        }
        var detected = library.detected()
        detected.evidence.speakerID = owner
        detected.evidence.segmentID = segments[0]
        let uuid = try library.add(detected)
        #expect(try library.store.chooseActionOwner(uuid, owner: String(owner)))
        #expect(try library.store.markSelf(speakerID: owner))
        try library.replan(
            ["Mówca 1", "Mówca 2"],
            assignments: [
                library.segment: 0, segments[0]: quotedInAnotherVoice ? 0 : 1, segments[1]: 1, segments[2]: 1,
            ])
        let me = try #require(try library.store.speakers(meetingID: library.meeting).first(where: \.isSelf))
        #expect(me.id != owner && me.label == "Ja")
        let action = try library.read(uuid)
        #expect(action.chosenOwner == String(me.id))
        if quotedInAnotherVoice {
            #expect(action.speakerID == nil && action.speakerName == "Mówca 1")
        } else {
            #expect(action.speakerID == me.id && action.speakerName == "Ja")
        }
    }

    /// The name the user gave before the detection went to the other half of the voice: the name stored with the
    /// action is that one too, and the card must not credit it with a sentence of somebody else.
    @Test func aSpeakerSplitInTwoShowsWhoSaysTheSentenceNow() throws {
        let library = try Library()
        let others = try (0..<2).map { index in
            try library.store.insertSegment(
                meetingID: library.meeting, channel: .system, startMs: 7000 + index * 1000,
                endMs: 7500 + index * 1000, text: "Zielony", speakerID: library.speaker)
        }
        try library.store.renameSpeaker(library.speaker, label: "Anna Nowak")
        var detected = library.detected()
        detected.evidence.speakerName = "Anna Nowak"
        let uuid = try library.add(detected)
        try library.replan(
            ["Mówca 1", "Mówca 2"], assignments: [others[0]: 0, others[1]: 0, library.segment: 1])
        #expect(try library.read(uuid).speakerName == "Mówca 2")
        let voice = try #require(try library.store.speakers(meetingID: library.meeting).last)
        try library.store.renameSpeaker(voice.id, label: "Marek")
        #expect(try library.read(uuid).speakerName == "Marek")
        #expect(try library.store.actionInbox(limit: 1).first?.speakerName == "Marek")
    }

    /// The person who will do it and the one who is quoted each keep their own name through a second plan.
    @Test func anOwnerOtherThanTheQuotedSpeakerFollowsTheirOwnName() throws {
        let library = try Library()
        let marek = try library.store.insertSpeaker(
            meetingID: library.meeting, label: "Mówca 2", isSelf: false, channel: .system)
        let segment = try library.store.insertSegment(
            meetingID: library.meeting, channel: .system, startMs: 7000, endMs: 8000, text: "Zielony",
            speakerID: marek)
        let uuid = try library.add()
        #expect(try library.store.chooseActionOwner(uuid, owner: String(marek)))
        try library.store.renameSpeaker(library.speaker, label: "Anna Nowak")
        try library.store.renameSpeaker(marek, label: "Marek Nowak")
        try library.replan(["Mówca 1", "Mówca 2"], assignments: [segment: 0, library.segment: 1])
        let new = try library.store.speakers(meetingID: library.meeting)
        let action = try library.read(uuid)
        #expect(action.speakerID == new.first { $0.label == "Anna Nowak" }?.id)
        #expect(action.chosenOwner == new.first { $0.label == "Marek Nowak" }.map { String($0.id) })
        #expect(action.speakerName == "Anna Nowak")
        try library.store.mergeSpeaker(
            try #require(action.speakerID), into: try #require(Int64(action.chosenOwner ?? "")),
            meetingID: library.meeting)
        #expect(try library.read(uuid).speakerName == "Marek Nowak")
    }

    @Test func aRunningCardKeepsThatZapierTurnedTheActionOn() throws {
        let library = try Library()
        var action = library.detected()
        action.content.flags = ActionFlags(notYetEnabled: true)
        let uuid = try library.add(action)
        #expect(try library.store.startAction(uuid, at: at(1)))
        let before = try library.row(uuid)
        #expect(try !library.store.recordActionCheckpoint(uuid, ActionCheckpoint(rawValue: "later")))
        #expect(try library.row(uuid) == before)
        #expect(try library.store.recordActionCheckpoint(uuid, .enabledInZapier))
        // A quit before the run ends.
        _ = try library.store.recoverInterruptedActions()
        #expect(try library.read(uuid).state == .unknownOutcome)
        let flags = ActionFlags(notYetEnabled: true, enabledInZapier: true, unconfirmedTry: true)
        var kept = try library.read(uuid).flags
        kept.sent = nil
        #expect(kept == byClaude(flags))
    }

    @Test func theInboxGoesFromTheNewestMeetingAndPagesWithoutGaps() throws {
        let library = try Library()
        let newer = try library.otherMeeting(uuid: "m-2", startedAt: 3000)
        // The same start time as the first meeting: the later row comes first.
        let twin = try library.otherMeeting(uuid: "m-3", startedAt: 1000)
        func plain(_ title: String) -> DetectedAction {
            var action = library.detected(title)
            action.evidence.segmentID = nil
            action.evidence.speakerID = nil
            return action
        }
        try library.detect([plain("a1"), plain("a2")])
        try library.detect([plain("b1"), plain("b2")], in: newer)
        try library.detect([plain("c1")], in: twin)
        let order = ["b1", "b2", "c1", "a1", "a2"]
        #expect(try library.store.actionInbox(limit: 100).map(\.title) == order)
        for size in 1...5 {
            var seen: [String] = []
            var after: String?
            repeat {
                let page = try library.store.actionInbox(after: after, limit: size)
                #expect(page.count <= size)
                seen += page.map(\.title)
                after = page.last?.uuid
            } while after != nil && seen.count <= order.count
            #expect(seen == order, "pages of \(size)")
        }
        #expect(try library.store.actionInbox(after: "missing", limit: 10).isEmpty)
    }

    /// A row this build cannot read is no card, but it must not take a page's place either: with pages of one, an
    /// unreadable first row used to return an empty page and no cursor, hiding every readable card behind it.
    @Test func anUnreadableRowDoesNotHideACardBehindIt() throws {
        let library = try Library()
        let uuids = try library.detect((0..<3).map { library.detected("a\($0)") })
        try library.queue.write {
            try $0.execute(
                sql: "UPDATE meeting_action SET proposed_json = 'garbage' WHERE uuid = ?", arguments: [uuids[0]])
        }
        #expect(try library.store.actionInbox(limit: 100).map(\.title) == ["a1", "a2"])
        var seen: [String] = []
        var after: String?
        repeat {
            let page = try library.store.actionInbox(after: after, limit: 1)
            #expect(page.count <= 1)
            seen += page.map(\.title)
            after = page.last?.uuid
        } while after != nil && seen.count <= 2
        #expect(seen == ["a1", "a2"])
    }

    /// The tables are not STRICT, so a column can hold another type. Such a row is unreadable on every read path
    /// alike: no read crashes on it, the inbox and the count never offer a card that cannot be opened, and paging goes
    /// on past it. The damaged card sits in the newest meeting, ahead of every other, with its own speaker and
    /// sentence. `x'ff'` is a blob that is no text; the ids in `id` and `meeting_id` cannot be damaged (a rowid, and
    /// the join).
    @Test(arguments: [
        "UPDATE meeting_action SET ordinal = 'first' WHERE title = 'damaged'",
        "UPDATE meeting_action SET ordinal = 'first', proposed_json = 'garbage' WHERE title = 'damaged'",
        "UPDATE meeting_action SET ordinal = 0.5, proposed_json = 'garbage' WHERE title = 'damaged'",
        "UPDATE meeting SET started_at = 'yesterday' WHERE uuid = 'm-2'",
        "UPDATE meeting SET uuid = x'ff' WHERE uuid = 'm-2'",
        "UPDATE meeting_segment SET start_ms = 'soon' WHERE text = 'Synthetic sentence'",
        "UPDATE meeting_speaker SET label = x'ff' WHERE label = 'Marek Testowy'",
        "UPDATE meeting_action SET created_at = 'yesterday' WHERE title = 'damaged'",
        "UPDATE meeting_action SET hold_until = 'yesterday' WHERE title = 'damaged'",
        "UPDATE meeting_action SET started_at = 'yesterday' WHERE title = 'damaged'",
        "UPDATE meeting_action SET decided_at = 'yesterday' WHERE title = 'damaged'",
        "UPDATE meeting_action SET done_at = 'yesterday' WHERE title = 'damaged'",
        "UPDATE meeting_action SET task_ordinal = 'first' WHERE title = 'damaged'",
        "UPDATE meeting_action SET quote_segment_id = 'first' WHERE title = 'damaged'",
        "UPDATE meeting_action SET speaker_id = 'first' WHERE title = 'damaged'",
        "UPDATE meeting_action SET uuid = x'ff' WHERE title = 'damaged'",
        "UPDATE meeting_action SET kind = x'ff' WHERE title = 'damaged'",
        "UPDATE meeting_action SET connector = x'ff' WHERE title = 'damaged'",
        "UPDATE meeting_action SET tool_name = x'ff' WHERE title = 'damaged'",
        "UPDATE meeting_action SET schema_fingerprint = x'ff' WHERE title = 'damaged'",
        "UPDATE meeting_action SET origin = x'ff' WHERE title = 'damaged'",
        "UPDATE meeting_action SET state = x'ff' WHERE title = 'damaged'",
        "UPDATE meeting_action SET failure = x'ff' WHERE title = 'damaged'",
        "UPDATE meeting_action SET title = x'ff' WHERE title = 'damaged'",
        "UPDATE meeting_action SET quote = x'ff' WHERE title = 'damaged'",
        "UPDATE meeting_action SET speaker_role = x'ff' WHERE title = 'damaged'",
        "UPDATE meeting_action SET speaker_name = x'ff' WHERE title = 'damaged'",
        "UPDATE meeting_action SET chosen_owner = x'ff' WHERE title = 'damaged'",
        "UPDATE meeting_action SET task_hash = x'ff' WHERE title = 'damaged'",
        "UPDATE meeting_action SET proposed_json = x'ff' WHERE title = 'damaged'",
        "UPDATE meeting_action SET edited_json = x'ff' WHERE title = 'damaged'",
        "UPDATE meeting_action SET flags_json = x'ff' WHERE title = 'damaged'",
        "UPDATE meeting_action SET receipt_json = x'ff' WHERE title = 'damaged'",
        "UPDATE meeting_action SET flags_json = 'garbage' WHERE title = 'damaged'",
    ])
    func aRowWithAColumnOfAnotherTypeIsSkippedByEveryRead(damage: String) throws {
        let library = try Library()
        let newer = try library.otherMeeting(uuid: "m-2", startedAt: 3000)
        let speaker = try library.store.insertSpeaker(
            meetingID: newer, label: "Marek Testowy", isSelf: false, channel: .system)
        let segment = try library.store.insertSegment(
            meetingID: newer, channel: .system, startMs: 0, endMs: 1000, text: "Synthetic sentence",
            speakerID: speaker)
        var broken = library.detected("damaged")
        broken.evidence.speakerID = speaker
        broken.evidence.segmentID = segment
        func plain(_ title: String) -> DetectedAction {
            var action = library.detected(title)
            action.evidence.segmentID = nil
            action.evidence.speakerID = nil
            return action
        }
        let damaged = try #require(try library.detect([broken], in: newer).first)
        try library.detect([plain("a1"), plain("a2")])
        // Without the foreign keys, so a reference can hold what only a damaged file would.
        try library.queue.writeWithoutTransaction {
            try $0.execute(sql: "PRAGMA foreign_keys = OFF")
            try $0.execute(sql: damage)
            try $0.execute(sql: "PRAGMA foreign_keys = ON")
        }

        #expect(try library.store.actions(meetingID: newer).isEmpty)
        #expect(try library.store.action(uuid: damaged) == nil)
        #expect(try library.store.editActionField(damaged, field: subject, value: .text("New")) == false)
        #expect(try library.store.waitingActionCount() == 2)
        var seen: [String] = []
        var after: String?
        repeat {
            let page = try library.store.actionInbox(after: after, limit: 1)
            seen += page.map(\.title)
            after = page.last?.uuid
        } while after != nil && seen.count <= 2
        #expect(seen == ["a1", "a2"])
        // A page after the damaged row itself still finds what follows it (unless its uuid is what was damaged).
        if !damage.contains("SET uuid = x'ff' WHERE title") {
            #expect(try library.store.actionInbox(after: damaged, limit: 10).map(\.title) == ["a1", "a2"])
        }
    }

    /// Undo reads three columns of its own: another type in one of them changes nothing or is refused, never a crash.
    @Test func undoOfADamagedRowChangesNothing() throws {
        let library = try Library()
        let uuids = try library.detect((0..<3).map { library.detected("a\($0)", kind: .event) })
        for uuid in uuids {
            #expect(try library.store.startAction(uuid, at: at(3000)))
            #expect(
                try library.store.completeAction(
                    uuid, receipt: ActionReceipt(remoteID: "r", completedAt: at(3001))))
        }
        try library.queue.write {
            for (column, uuid) in zip(["state", "kind", "receipt_json"], uuids) {
                try $0.execute(sql: "UPDATE meeting_action SET \(column) = x'ff' WHERE uuid = ?", arguments: [uuid])
            }
        }
        let before = try uuids.map { try library.row($0) }
        #expect(try library.store.reopenRevertedAction(uuids[0]) == false)
        // The kind says nothing about Undo, so a damaged one does not stop it.
        #expect(try library.store.reopenRevertedAction(uuids[1]))
        #expect(throws: ActionStoreError.notRevertible) { _ = try library.store.reopenRevertedAction(uuids[2]) }
        #expect(try [uuids[0], uuids[2]].map { try library.row($0) } == [before[0], before[2]])
    }

    @Test func theWaitingCountIgnoresRowsThisBuildCannotRead() throws {
        let library = try Library()
        let uuids = try library.detect([library.detected("a"), library.detected("b")])
        #expect(try library.store.waitingActionCount() == 2)
        try library.queue.write {
            try $0.execute(
                sql: "UPDATE meeting_action SET proposed_json = 'garbage' WHERE uuid = ?", arguments: [uuids[0]])
        }
        #expect(try library.store.waitingActionCount() == 1)
    }

    @Test func onlyDetectedActionsThatWaitAreCounted() throws {
        for state in StoredActionState.allCases {
            let library = try Library()
            let uuid = try library.add()
            try library.force(uuid, state: state)
            let waits = [.ready, .needsYou, .failed, .unknownOutcome].contains(state)
            #expect(try library.store.waitingActionCount() == (waits ? 1 : 0), "\(state)")
        }
        let library = try Library()
        _ = try library.store.insertManualAction(
            library.meeting,
            content: NewActionContent(
                kind: .record, connector: ConnectorID(rawValue: "hubspot"), title: "Save", fields: []),
            at: at(1))
        #expect(try library.store.waitingActionCount() == 0)
    }
}

/// A damaged `flags_json` (LIN-59) stops no write about its card or its meeting.
@Suite struct DamagedActionFlagsTests {
    @Test func aDamagedRowStopsNoWrite() throws {
        let library = try Library()
        let uuids = try library.detect([library.detected(), library.detected()])
        try library.queue.write {
            try $0.execute(
                sql: "UPDATE meeting_action SET flags_json = 'garbage' WHERE uuid = ?", arguments: [uuids[0]])
        }
        try library.force(uuids[1], state: .running)
        #expect(try library.store.dismissAction(uuids[0], at: at(3000)))
        #expect(try library.store.recoverInterruptedActions().unknown == 1)
        try library.trash()
        #expect(try library.store.restoreReporting(uuids: ["m-1"]).restored == 1)
        #expect(try library.row(uuids[0])["flags_json"] == "garbage".databaseValue)
    }
}
