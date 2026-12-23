import Foundation
import GRDB
import LintelKit

/// The post-meeting actions (migration `v6-actions`, spec `2026-12-09-post-meeting-actions`, Data Model). Every
/// state transition is one `UPDATE` guarded by the states it may start from, like the notes in `+Notes`: a stale
/// writer changes nothing and gets `false`. Whatever the user does to a card also needs its meeting to be live (not
/// in Recently deleted); only what ends a call or a hold does not. The rule for a database a newer Lintel migrated:
/// on a newer schema the app never updates or inserts action rows itself; the foreign keys may still delete rows with
/// a permanently deleted meeting and clear a speaker or segment reference when that speaker or segment is deleted.
/// So every writing method here throws `schemaNewer` there, and the trash and the speaker merge skip their action
/// updates (`MeetingsStore+Trash.swift`, `MeetingsStore+SpeakerNames.swift`). The speaker merge and a second
/// diarization (`MeetingsStore+Diarization.swift`) delete speakers; an action follows the merged speaker, and in a
/// second diarization the name the user gave. Titles, quotes and field values never reach a log.
extension MeetingsStore {
    // MARK: Detection

    func actionsStatus(of meetingID: Int64) throws -> ActionsStatus? {
        try read { db in
            try String.fetchOne(db, sql: "SELECT actions_status FROM meeting WHERE id = ?", arguments: [meetingID])
                .flatMap(ActionsStatus.init(rawValue:))
        }
    }

    /// `none` / `needsWriter` / `failed` → `running`, with what the job reads, in one transaction: the state of the
    /// meeting, the document and the claim belong together. `nil` when the meeting is gone, is not `ready`, is in
    /// Recently deleted (nothing of it is sent to detection), was detected already, or `fits` says no.
    func claimDetection(
        _ meetingID: Int64, if fits: (DetectionState, MeetingDocument) -> Bool = { _, _ in true }
    ) throws -> DetectionClaim? {
        let earlier = detectionHolds.withLock { $0[meetingID] }
        do {
            return try writeActions { db in
                let state = try self.detectionState(meetingID, in: db)
                guard let state, state.isLive, [.none, .needsWriter, .failed].contains(state.status),
                    let document = try Self.loadDocument(id: meetingID, includingTrashed: false, in: db),
                    fits(state, document)
                else { return nil }
                try db.execute(
                    sql: "UPDATE meeting SET actions_status = 'running' WHERE id = ?", arguments: [meetingID])
                let claim = DetectionClaim(
                    meetingID: meetingID, uuid: state.uuid, previous: state.status, document: document,
                    notes: state.notes)
                detectionHolds.withLock { $0[meetingID] = .claimed(claim.id) }
                return claim
            }
        } catch {
            detectionHolds.withLock { $0[meetingID] = earlier }
            throw error
        }
    }

    /// Stores a detection result, `running` → `ok`, or → `empty` without actions, in one transaction: either all of
    /// it is stored or nothing. Returns the new actions' uuids in card order. `nil`, and nothing is written, when the
    /// meeting is gone or in Recently deleted, when another claim has its run, when its notes are not the ones of the
    /// claim any more (written again, or stale after a rename or "To ja"), or when `isWanted` says no. That is asked
    /// last, directly before the commit, and must not read the store.
    func finishDetection(
        _ claim: DetectionClaim, actions: [DetectedAction], writer: String, promptVersion: String, at date: Date,
        isWanted: () -> Bool = { true }
    ) throws -> [String]? {
        struct Unwanted: Error {}
        do {
            let stored: [String]? = try writeActions { db in
                guard owns(claim), let state = try self.detectionState(claim.meetingID, in: db), state.isLive,
                    state.notes == claim.notes
                else { return nil }
                let status: ActionsStatus = actions.isEmpty ? .empty : .ok
                try db.execute(
                    sql: """
                        UPDATE meeting SET actions_status = ?, actions_writer = ?, actions_prompt_version = ?
                        WHERE id = ? AND actions_status = 'running' AND deleted_at IS NULL
                        """,
                    arguments: [status.rawValue, writer, promptVersion, claim.meetingID])
                guard db.changesCount == 1 else { return nil }
                let uuids = try actions.enumerated().map { ordinal, action in
                    try Self.insertAction(
                        action.content, evidence: action.evidence, taskRef: action.taskRef,
                        meetingID: claim.meetingID, ordinal: ordinal, at: date, in: db)
                }
                guard isWanted() else { throw Unwanted() }
                return uuids
            }
            if stored != nil { release(claim, to: nil) }
            return stored
        } catch is Unwanted {
            return nil
        }
    }

    /// `running` → `needsWriter`, `failed` or back to `none`, storing no action. Returns the status written, `nil` when
    /// the meeting is gone or another claim has its run. One rule for every settlement: it says something only about
    /// the notes the run read and a live meeting: when they changed meanwhile or are being written again, or
    /// `isWanted` says no, or the meeting is in Recently deleted, the status from before the claim comes back instead
    /// (a retry ends `failed` and Try Again stays).
    ///
    /// When the write itself fails the row stays `running`, and the claim is given up all the same: until the next
    /// open settles it, this store answers for the row with the status it should have had, and it can be claimed again.
    @discardableResult
    func settleDetection(
        _ claim: DetectionClaim, as settlement: DetectionSettlement, isWanted: () -> Bool = { true }
    ) throws -> ActionsStatus? {
        // What the transaction decided, for a write that fails after it.
        var decided: ActionsStatus?
        do {
            let settled: ActionsStatus? = try writeActions { db in
                guard owns(claim) else { return nil }
                var status = settlement.status
                let state = try self.detectionState(claim.meetingID, in: db)
                if try !isWanted() || state?.isLive != true || state?.notes != claim.notes {
                    status = claim.previous
                }
                decided = status
                try db.execute(
                    sql: "UPDATE meeting SET actions_status = ? WHERE id = ? AND actions_status = 'running'",
                    arguments: [status.rawValue, claim.meetingID])
                return db.changesCount == 1 ? status : nil
            }
            release(claim, to: nil)
            return settled
        } catch {
            let unwanted = settlement == .failed && !isWanted()
            release(claim, to: .unsettled(decided ?? (unwanted ? claim.previous : settlement.status)))
            throw error
        }
    }

    /// Crash recovery: a detection left `running` by a process that died becomes `none`, so it is queued again.
    /// Returns how many meetings that was. `excluding` are meetings a job of this process works on.
    @discardableResult
    func recoverInterruptedDetection(excluding: Set<Int64> = []) throws -> Int {
        try writeActions { db in
            try db.execute(
                sql: """
                    UPDATE meeting SET actions_status = 'none'
                    WHERE actions_status = 'running' AND id NOT IN (\(Self.marks(excluding.count)))
                    """,
                arguments: StatementArguments(Array(excluding)))
            return db.changesCount
        }
    }

    /// The user saw the meeting's actions.
    func markActionsSeen(_ meetingID: Int64, at date: Date) throws {
        try writeActions { db in
            try db.execute(
                sql: "UPDATE meeting SET actions_seen_at = ? WHERE id = ?",
                arguments: [date.timeIntervalSince1970, meetingID])
        }
    }

    func actionsSeenAt(of meetingID: Int64) throws -> Date? {
        try read { db in
            try Double.fetchOne(db, sql: "SELECT actions_seen_at FROM meeting WHERE id = ?", arguments: [meetingID])
                .map(Date.init(timeIntervalSince1970:))
        }
    }

    // MARK: A card the user made

    /// Adds a manual card (no quote, no speaker) after the meeting's other actions. Returns its uuid, `nil` when the
    /// meeting is gone or in Recently deleted.
    func insertManualAction(_ meetingID: Int64, content: NewActionContent, at date: Date) throws -> String? {
        try writeActions { db in
            guard
                try Bool.fetchOne(
                    db, sql: "SELECT EXISTS (SELECT 1 FROM meeting WHERE id = ? AND deleted_at IS NULL)",
                    arguments: [meetingID]) == true
            else { return nil }
            let ordinal =
                try Int.fetchOne(
                    db, sql: "SELECT COALESCE(MAX(ordinal) + 1, 0) FROM meeting_action WHERE meeting_id = ?",
                    arguments: [meetingID]) ?? 0
            return try Self.insertAction(
                content, evidence: nil, taskRef: nil, meetingID: meetingID, ordinal: ordinal, at: date, in: db)
        }
    }

    // MARK: Reading

    /// The actions of a live meeting in card order, finished and dismissed ones included.
    func actions(meetingID: Int64) throws -> [StoredAction] {
        try read { db in
            try Row.fetchAll(
                db, sql: "\(Self.selectActions) AND a.meeting_id = ? ORDER BY a.ordinal, a.id",
                arguments: [meetingID]
            ).compactMap(Self.action(from:))
        }
    }

    /// One action of a live meeting.
    func action(uuid: String) throws -> StoredAction? {
        try read { try Self.action(uuid: uuid, in: $0) }
    }

    fileprivate static func action(uuid: String, in db: Database) throws -> StoredAction? {
        try Row.fetchOne(db, sql: "\(selectActions) AND a.uuid = ?", arguments: [uuid]).flatMap(action(from:))
    }

    /// The actions of every live meeting, newest meeting first and in card order within one. `after` is the last
    /// action of the page before; a page after an action that no longer exists is empty. A row this build cannot
    /// read is skipped, not counted against the page: one ordered cursor is read until `limit` cards are collected
    /// or the query runs out, so an unreadable row never hides a card behind it. The ordering columns are never
    /// decoded here: the position of `after` goes back to SQLite as it is stored.
    func actionInbox(after: String? = nil, limit: Int) throws -> [StoredAction] {
        guard limit > 0 else { return [] }
        return try read { db in
            var condition = ""
            var arguments = StatementArguments()
            if let after {
                guard
                    let row = try Row.fetchOne(
                        db,
                        sql: """
                            SELECT m.started_at, m.id AS meeting_id, a.ordinal, a.id
                            FROM meeting_action a JOIN meeting m ON m.id = a.meeting_id WHERE a.uuid = ?
                            """,
                        arguments: [after])
                else { return [] }
                condition = """
                    AND (m.started_at < :started
                        OR (m.started_at = :started AND m.id < :meeting)
                        OR (m.id = :meeting AND (a.ordinal > :ordinal OR (a.ordinal = :ordinal AND a.id > :id))))
                    """
                arguments = [
                    "started": row["started_at"] as DatabaseValue, "meeting": row["meeting_id"] as DatabaseValue,
                    "ordinal": row["ordinal"] as DatabaseValue, "id": row["id"] as DatabaseValue,
                ]
            }
            let rows = try Row.fetchCursor(
                db,
                sql: "\(Self.selectActions) \(condition) ORDER BY m.started_at DESC, m.id DESC, a.ordinal, a.id",
                arguments: arguments)
            var cards: [StoredAction] = []
            while cards.count < limit, let row = try rows.next() {
                if let card = Self.action(from: row) { cards.append(card) }
            }
            return cards
        }
    }

    /// The detected actions of live meetings that wait for the user, counting only rows this build can read. A
    /// manual card and a row a newer build wrote in a form this build cannot read never count. The rows are counted
    /// as they are read and none is kept.
    func waitingActionCount() throws -> Int {
        try read { db in
            let rows = try Row.fetchCursor(
                db,
                sql: """
                    \(Self.selectActions) AND a.origin = 'detected'
                        AND a.state IN ('ready', 'needsYou', 'failed', 'unknownOutcome')
                    """
            )
            var count = 0
            while let row = try rows.next() {
                if Self.action(from: row) != nil { count += 1 }
            }
            return count
        }
    }

    // MARK: Editing

    /// One change of a card with everything that follows from it, in one transaction: what `body` throws, or a commit
    /// that fails, has changed nothing.
    func changeAction<T>(_ uuid: String, _ body: (ActionCardChange) throws -> T) throws -> T {
        try writeActions { try body(ActionCardChange(uuid: uuid, db: $0)) }
    }

    /// The states a card can be changed in: from the approval on, what was approved stays.
    private static let editable: [StoredActionState] = [.ready, .needsYou, .failed, .unknownOutcome]

    /// The user's value for one of the card's fields. False for a field the card does not have, and for one whose value
    /// or type this build does not know: replacing it would lose what a newer build stored.
    @discardableResult
    func editActionField(_ uuid: String, field: ActionFieldID, value: ActionValue) throws -> Bool {
        try writeActions { try Self.editActionField(uuid, field: field, value: value, in: $0) }
    }

    fileprivate static func editActionField(
        _ uuid: String, field: ActionFieldID, value: ActionValue, in db: Database
    ) throws -> Bool {
        let entry = try ActionJSON.encode(ActionEdits.Value(id: field, value: value))
        return try updateEdits(uuid, in: db) { action in
            guard action.fields.first(where: { $0.id == field })?.isKnown == true else { return nil }
            guard let index = action.edits.values.firstIndex(where: { $0.id == field }) else {
                return ("'$.values[#]', json(?)", entry)
            }
            return ("'$.values[\(index)].value', json_extract(?, '$.value')", entry)
        }
    }

    /// The account picked on the card. An id with a NUL is refused: SQLite's JSON would cut it there and keep
    /// another id than the one that was picked.
    @discardableResult
    func chooseActionAccount(_ uuid: String, accountID: String) throws -> Bool {
        try writeActions { try Self.chooseActionAccount(uuid, accountID: accountID, in: $0) }
    }

    fileprivate static func chooseActionAccount(_ uuid: String, accountID: String, in db: Database) throws -> Bool {
        guard !accountID.utf8.contains(0) else { throw ActionStoreError.accountWithNUL }
        return try updateEdits(uuid, in: db) { _ in ("'$.account', ?", accountID) }
    }

    /// The answer to "Who will do it?" (a speaker id or `self`), only for a card whose speaker is unsure.
    @discardableResult
    func chooseActionOwner(_ uuid: String, owner: String) throws -> Bool {
        try writeActions { try Self.chooseActionOwner(uuid, owner: owner, in: $0) }
    }

    fileprivate static func chooseActionOwner(_ uuid: String, owner: String, in db: Database) throws -> Bool {
        try transition(
            uuid, from: editable, set: "chosen_owner = ?", [owner], and: "speaker_role = 'unsure'", in: db)
    }

    /// `ready` / `needsYou` / `failed` → `ready` or `needsYou`, as the source finds the card's fields. An unknown
    /// outcome is never turned into either on its own, and a reported withdrawal keeps the card `needsYou`.
    @discardableResult
    func setActionReadiness(_ uuid: String, _ readiness: ActionReadiness) throws -> Bool {
        try writeActions { try Self.setActionReadiness(uuid, readiness, in: $0) }
    }

    fileprivate static func setActionReadiness(_ uuid: String, _ readiness: ActionReadiness, in db: Database) throws
        -> Bool
    {
        try transition(
            uuid, from: [.ready, .needsYou, .failed], set: "state = \(Self.readiness), failure = NULL",
            [readiness.state.rawValue], in: db)
    }

    /// The user looked at a card with a reported withdrawal and confirmed or changed it, so it no longer asks about it.
    /// The only place that clears `flags.withdrawalReported`; the state stays until `setActionReadiness`. Its caller is
    /// `MeetingActionSource.change` (an edit or an owner answer of the user) and `confirmReportedWithdrawal`.
    @discardableResult
    func answerReportedWithdrawal(_ uuid: String) throws -> Bool {
        try writeActions { try Self.answerReportedWithdrawal(uuid, in: $0) }
    }

    fileprivate static func answerReportedWithdrawal(_ uuid: String, in db: Database) throws -> Bool {
        try transition(
            uuid, from: editable, set: "flags_json = json_set(flags_json, '$.withdrawalReported', json('false'))",
            [], and: isWithdrawalReported, in: db)
    }

    // MARK: Approving

    /// `ready` / `failed` / `unknownOutcome` → `holding`: approved, nothing has been sent yet. The failure of an
    /// earlier try stays until the call starts, so a cancelled hold knows where the card was. Returns the token of
    /// this hold, new for every approval, which `startHeldAction` asks for; `nil` when nothing changed.
    @discardableResult
    func holdAction(_ uuid: String, until: Date, at date: Date) throws -> UUID? {
        try writeActions { try Self.holdAction(uuid, until: until, at: date, in: $0) }
    }

    fileprivate static func holdAction(_ uuid: String, until: Date, at date: Date, in db: Database) throws -> UUID? {
        let token = UUID()
        let held = try transition(
            uuid, from: startable, set: "state = 'holding', hold_until = ?, hold_token = ?, decided_at = ?",
            [until.timeIntervalSince1970, token.uuidString, date.timeIntervalSince1970], in: db)
        return held ? token : nil
    }

    /// The states a call can start from.
    private static let startable: [StoredActionState] = [.ready, .failed, .unknownOutcome]

    /// `holding` → `ready` (Undo, quit, trash); a retry of an unknown outcome goes back to `unknownOutcome`, because
    /// the first call may still have gone through.
    @discardableResult
    func cancelHeldAction(_ uuid: String) throws -> Bool {
        try transition(uuid, from: [.holding], set: Self.cancelledHold, [], liveOnly: false)
    }

    /// → `running`, stored before the call is made, for an action without a hold: from `ready`, `failed` or
    /// `unknownOutcome`. A card that is `holding` starts only through `startHeldAction`, so an immediate start never
    /// consumes a hold. Both starts remember an unconfirmed earlier try (`unconfirmed`).
    @discardableResult
    func startAction(_ uuid: String, at date: Date) throws -> Bool {
        try writeActions { try Self.startAction(uuid, at: date, in: $0) }
    }

    fileprivate static func startAction(_ uuid: String, at date: Date, in db: Database) throws -> Bool {
        try transition(
            uuid, from: startable,
            set: """
                state = 'running', failure = \(unconfirmed), receipt_json = NULL, hold_until = NULL,
                started_at = ?, decided_at = ?
                """,
            [date.timeIntervalSince1970, date.timeIntervalSince1970], in: db)
    }

    /// `holding` → `running` when the hold ends, stored before the call is made. Only the hold that is still
    /// current starts: the card must be `holding`, its deadline reached, and `token` (what `holdAction` returned)
    /// must still be the hold on the row. A timer that outlived an Undo, or one from an earlier approval, finds the
    /// state or the token changed and changes nothing, even when both approvals carry the same time.
    @discardableResult
    func startHeldAction(_ uuid: String, token: UUID, at date: Date) throws -> Bool {
        try transition(
            uuid, from: [.holding],
            set: """
                state = 'running', failure = \(Self.unconfirmed), receipt_json = NULL, hold_until = NULL,
                hold_token = NULL, started_at = ?
                """,
            [date.timeIntervalSince1970],
            and: "hold_token = ? AND hold_until IS NOT NULL AND hold_until <= ?",
            [token.uuidString, date.timeIntervalSince1970])
    }

    /// `running` → `done` with what the app answered; `webhookID` when the card went to a webhook.
    @discardableResult
    func completeAction(_ uuid: String, receipt: ActionReceipt, webhookID: String? = nil) throws -> Bool {
        let stored = try ActionJSON.encode(
            StoredActionReceipt(
                remoteID: receipt.remoteID, link: receipt.link, completedAt: receipt.completedAt, webhookID: webhookID,
                invitationMissing: receipt.invitationMissing ? true : nil))
        return try transition(
            uuid, from: [.running], set: "state = 'done', receipt_json = ?, done_at = ?",
            [stored, receipt.completedAt.timeIntervalSince1970], liveOnly: false)
    }

    /// The success of a call the row no longer shows as running: the library was closed while it was out, so recovery
    /// named it unknown (and it may have been dismissed since). `startedAt` names the call, so no other one is answered.
    /// `earlierTry`: a try before this one was never confirmed, and its warning stays.
    @discardableResult
    func completeLateAction(_ uuid: String, receipt: ActionReceipt, startedAt: Date, earlierTry: Bool) throws -> Bool {
        let stored = try ActionJSON.encode(
            StoredActionReceipt(
                remoteID: receipt.remoteID, link: receipt.link, completedAt: receipt.completedAt,
                invitationMissing: receipt.invitationMissing ? true : nil))
        let failure: String? = earlierTry ? ActionFailure.unknownOutcome.storedCode : nil
        let flag = earlierTry ? "true" : "false"
        return try transition(
            uuid, from: [.unknownOutcome, .dismissed, .holding],
            set: """
                state = 'done', failure = ?, receipt_json = ?, done_at = ?, hold_until = NULL, hold_token = NULL,
                flags_json = json_set(flags_json, '$.unconfirmedTry', json(?))
                """,
            [failure, stored, receipt.completedAt.timeIntervalSince1970, flag],
            and: "failure = 'unknownOutcome' AND started_at = ?", [startedAt.timeIntervalSince1970], liveOnly: false)
    }

    /// The invitation draft a finished event was missing has opened.
    @discardableResult
    func actionInvitationOpened(_ uuid: String) throws -> Bool {
        try transition(
            uuid, from: [.done], set: "receipt_json = json_remove(receipt_json, '$.invitationMissing')", [],
            liveOnly: false)
    }

    /// Stores what a running call reported before it ended (`ActionExecutionContext.reached`), so a quit in between
    /// does not lose it. True when it is stored; false for a card that is not running and for a checkpoint this
    /// build does not know.
    @discardableResult
    func recordActionCheckpoint(_ uuid: String, _ checkpoint: ActionCheckpoint) throws -> Bool {
        guard checkpoint == .enabledInZapier else { return false }
        return try transition(uuid, from: [.running], set: Self.flagging(["enabledInZapier"]), [], liveOnly: false)
    }

    /// `running` → `failed`, or `unknownOutcome` for that failure. What the call left behind is kept: Make's
    /// execution id, and that the action is now turned on in Zapier.
    @discardableResult
    func failAction(_ uuid: String, failure: ActionFailure, trace: ActionFailureTrace = ActionFailureTrace()) throws
        -> Bool
    {
        let state: StoredActionState = failure == .unknownOutcome ? .unknownOutcome : .failed
        let receipt = try trace.remoteID.map { try ActionJSON.encode(StoredActionReceipt(executionID: $0)) }
        // One assignment of the column: SQLite would keep only the last of two.
        var set: [String] = []
        if trace.enabledInZapier { set.append("enabledInZapier") }
        if failure == .unknownOutcome { set.append("unconfirmedTry") }
        let flags = set.isEmpty ? "" : ", \(Self.flagging(set))"
        return try transition(
            uuid, from: [.running], set: "state = ?, failure = ?, receipt_json = ?\(flags)",
            [state.rawValue, failure.storedCode, receipt], liveOnly: false)
    }

    /// "Open as Draft": the card was handed to the mail app, so it is `done`. Only a mail action can be finished
    /// this way; anything else is refused with `ActionStoreError.notMail` and left as it was.
    @discardableResult
    func finishActionAsDraft(_ uuid: String, at date: Date) throws -> Bool {
        let stored = try ActionJSON.encode(StoredActionReceipt(completedAt: date, openedAsDraft: true))
        return try writeActions { db in
            guard
                let kind = try String.fetchOne(
                    db, sql: "SELECT kind FROM meeting_action WHERE uuid = ?", arguments: [uuid])
            else { return false }
            guard ActionKind(rawValue: kind) == .mail else { throw ActionStoreError.notMail }
            let values: [(any DatabaseValueConvertible)?] = [
                stored, date.timeIntervalSince1970, date.timeIntervalSince1970, uuid,
            ]
            var arguments = StatementArguments(values)
            arguments += StatementArguments(Self.editable.map(\.rawValue))
            try db.execute(
                sql: """
                    UPDATE meeting_action
                    SET state = 'done', failure = NULL, receipt_json = ?, decided_at = ?, done_at = ?
                    WHERE uuid = ? AND state IN (\(Self.marks(Self.editable.count)))
                        AND meeting_id IN (SELECT id FROM meeting WHERE deleted_at IS NULL)
                    """,
                arguments: arguments)
            return db.changesCount == 1
        }
    }

    /// Undo of a finished card, after the app removed what it had created (`ActionConnectors.revert`): `done` →
    /// `ready`, or back to `unknownOutcome` when an earlier try is unconfirmed, because that call may have left a thing
    /// of its own. Only a receipt that names what was created comes back: a draft, a webhook delivery or an answer
    /// without an id is refused with `ActionStoreError.notRevertible`.
    @discardableResult
    func reopenRevertedAction(_ uuid: String) throws -> Bool {
        try writeActions { db in
            guard
                let row = try Row.fetchOne(
                    db, sql: "SELECT state, receipt_json FROM meeting_action WHERE uuid = ?", arguments: [uuid])
            else { return false }
            let columns = ActionColumns(row: row)
            // A call from a screen that is older than the row changes nothing, and is no refusal.
            guard (try? columns.value("state")) == StoredActionState.done.rawValue else { return false }
            guard
                let json: String = try? columns.value("receipt_json"),
                let receipt = ActionJSON.decode(StoredActionReceipt.self, from: json), receipt.revertibleID != nil
            else { throw ActionStoreError.notRevertible }
            try db.execute(
                sql: """
                    UPDATE meeting_action
                    SET \(Self.back(to: "'ready'")), receipt_json = NULL, started_at = NULL, decided_at = NULL,
                        done_at = NULL
                    WHERE uuid = ? AND state = 'done'
                        AND meeting_id IN (SELECT id FROM meeting WHERE deleted_at IS NULL)
                    """,
                arguments: [uuid])
            return db.changesCount == 1
        }
    }

    // MARK: Dismissing

    @discardableResult
    func dismissAction(_ uuid: String, at date: Date) throws -> Bool {
        // What a card asked may show in no field (`MeetingActionMapping`): the row remembers that it asked. The
        // right-hand sides read the row as it was before the `UPDATE`.
        try transition(
            uuid, from: Self.editable,
            set: """
                flags_json = CASE WHEN state = 'needsYou'
                    THEN json_set(flags_json, '$.askedBeforeDismiss', json('true'))
                    ELSE json_remove(flags_json, '$.askedBeforeDismiss') END,
                state = 'dismissed', decided_at = ?
                """,
            [date.timeIntervalSince1970])
    }

    /// `dismissed` → `ready` or `needsYou`, or back to `unknownOutcome` when what became of a call is unconfirmed:
    /// dismissing a card settles nothing about it.
    @discardableResult
    func restoreAction(_ uuid: String, as readiness: ActionReadiness) throws -> Bool {
        let asked =
            "CASE WHEN json_extract(flags_json, '$.askedBeforeDismiss') THEN 'needsYou' "
            + "ELSE \(Self.readiness) END"
        return try transition(
            uuid, from: [.dismissed],
            set: "\(Self.back(to: asked)), decided_at = NULL, "
                + "flags_json = json_remove(flags_json, '$.askedBeforeDismiss')",
            [readiness.state.rawValue])
    }

    // MARK: Recovery

    /// What a quit left behind: a held action was not sent and waits again; a running one may have gone through and
    /// becomes `unknownOutcome`, never run again by itself. `excluding` are the actions this process holds or runs.
    @discardableResult
    func recoverInterruptedActions(excluding: Set<String> = []) throws -> (reopened: Int, unknown: Int) {
        try writeActions { db in
            let others = "uuid NOT IN (\(Self.marks(excluding.count)))"
            let arguments = StatementArguments(Array(excluding))
            try db.execute(
                sql: "UPDATE meeting_action SET \(Self.cancelledHold) WHERE state = 'holding' AND \(others)",
                arguments: arguments)
            let reopened = db.changesCount
            try db.execute(
                sql: """
                    UPDATE meeting_action
                    SET state = 'unknownOutcome', failure = 'unknownOutcome', \(Self.flagging(["unconfirmedTry"]))
                    WHERE state = 'running' AND \(others)
                    """,
                arguments: arguments)
            return (reopened, db.changesCount)
        }
    }

    /// Cancels every hold of one meeting inside a caller's transaction (the move to Recently deleted).
    static func cancelHeldActions(meetingID: Int64, in db: Database) throws {
        try db.execute(
            sql: "UPDATE meeting_action SET \(cancelledHold) WHERE state = 'holding' AND meeting_id = ?",
            arguments: [meetingID])
    }

    // MARK: Private

    /// The flags of these keys set to `true`, the other flags kept. The keys are written here, never made from data.
    private static func flagging(_ keys: [String]) -> String {
        let entries = keys.map { "'$.\($0)', json('true')" }.joined(separator: ", ")
        return "flags_json = json_set(flags_json, \(entries))"
    }

    private static let isWithdrawalReported = "json_extract(flags_json, '$.withdrawalReported')"

    /// The bound state, or `needsYou` while the withdrawal reported for the card is not answered (`ActionFlags.state`).
    private static let readiness = "CASE WHEN \(isWithdrawalReported) THEN 'needsYou' ELSE ? END"

    /// What stays of the earlier tries' failure once a call starts: only that one of them is unconfirmed (D14).
    private static let unconfirmed = "CASE WHEN failure = 'unknownOutcome' THEN failure END"

    /// A card that goes back becomes `otherwise` (SQL), unless a call of it is unconfirmed: then it is
    /// `unknownOutcome` and keeps its warning. The right-hand sides read the row as it was before the `UPDATE`.
    private static func back(to otherwise: String) -> String {
        """
        state = CASE WHEN failure = 'unknownOutcome' THEN 'unknownOutcome' ELSE \(otherwise) END,
        failure = \(unconfirmed)
        """
    }

    private static let cancelledHold = """
        \(back(to: "'ready'")), hold_until = NULL, hold_token = NULL, decided_at = NULL
        """

    /// Whether this build may write `meeting_action` rows: `false` on a database a newer Lintel migrated. The two
    /// paths outside this file that would move an action (the trash, the speaker merge) ask before they touch one.
    static func actionsAreWritable(in db: Database) throws -> Bool {
        try !migrator.hasBeenSuperseded(db)
    }

    private func writeActions<T>(_ updates: (Database) throws -> T) throws -> T {
        try write { db in
            guard try Self.actionsAreWritable(in: db) else { throw MeetingsStoreError.schemaNewer }
            return try updates(db)
        }
    }

    private static func marks(_ count: Int) -> String {
        Array(repeating: "?", count: count).joined(separator: ", ")
    }

    /// One guarded `UPDATE` of one action; false when it changed nothing. `set` and `condition` are written here,
    /// never made from data. `check` refuses the call's own arguments, after the schema was found writable.
    private func transition(
        _ uuid: String, from states: [StoredActionState], set: String,
        _ values: [(any DatabaseValueConvertible)?], and condition: String? = nil,
        _ conditionValues: [(any DatabaseValueConvertible)?] = [], liveOnly: Bool = true,
        check: () throws -> Void = {}
    ) throws -> Bool {
        try writeActions { db in
            try check()
            return try Self.transition(
                uuid, from: states, set: set, values, and: condition, conditionValues, liveOnly: liveOnly, in: db)
        }
    }

    private static func transition(
        _ uuid: String, from states: [StoredActionState], set: String,
        _ values: [(any DatabaseValueConvertible)?], and condition: String? = nil,
        _ conditionValues: [(any DatabaseValueConvertible)?] = [], liveOnly: Bool = true, in db: Database
    ) throws -> Bool {
        var conditions = ["uuid = ?", "state IN (\(marks(states.count)))"]
        if let condition { conditions.append(condition) }
        if liveOnly { conditions.append("meeting_id IN (SELECT id FROM meeting WHERE deleted_at IS NULL)") }
        var arguments = StatementArguments(values)
        arguments += StatementArguments([uuid] + states.map(\.rawValue))
        arguments += StatementArguments(conditionValues)
        try db.execute(
            sql: "UPDATE meeting_action SET \(set) WHERE \(conditions.joined(separator: " AND "))",
            arguments: arguments)
        return db.changesCount == 1
    }

    /// Changes one entry of the card's edits. `patch` names the entry as the path and value
    /// arguments of `json_set` (written here, never made from data) and the text bound to its `?`. The stored JSON is
    /// patched, never encoded again from what this build decoded, so a key or a value type a newer build stored next
    /// to the entry stays.
    private static func updateEdits(
        _ uuid: String, in db: Database, _ patch: (StoredAction) -> (set: String, value: String)?
    ) throws -> Bool {
        guard let action = try action(uuid: uuid, in: db), editable.contains(action.state), let patch = patch(action)
        else { return false }
        try db.execute(
            sql: "UPDATE meeting_action SET edited_json = json_set(coalesce(edited_json, ?), \(patch.set)) "
                + "WHERE id = ?",
            arguments: [try ActionJSON.encode(ActionEdits()), patch.value, action.id])
        return db.changesCount == 1
    }

    private static func insertAction(
        _ content: NewActionContent, evidence: ActionEvidence?, taskRef: ActionTaskRef?, meetingID: Int64,
        ordinal: Int, at date: Date, in db: Database
    ) throws -> String {
        let uuid = UUID().uuidString
        let origin: ActionOrigin = evidence == nil ? .manual : .detected
        // A detected card may only point at its own meeting's speaker and sentence: an id from another meeting is
        // refused whole, so the card never shows that meeting's label or timestamp.
        if let segmentID = evidence?.segmentID,
            try Bool.fetchOne(
                db, sql: "SELECT EXISTS (SELECT 1 FROM meeting_segment WHERE id = ? AND meeting_id = ?)",
                arguments: [segmentID, meetingID]) != true
        {
            throw ActionStoreError.evidenceNotOfMeeting
        }
        if let speakerID = evidence?.speakerID,
            try Bool.fetchOne(
                db, sql: "SELECT EXISTS (SELECT 1 FROM meeting_speaker WHERE id = ? AND meeting_id = ?)",
                arguments: [speakerID, meetingID]) != true
        {
            throw ActionStoreError.evidenceNotOfMeeting
        }
        try db.execute(
            sql: """
                INSERT INTO meeting_action (uuid, meeting_id, ordinal, kind, connector, tool_name,
                    schema_fingerprint, origin, state, title, quote, quote_segment_id, speaker_id, speaker_role,
                    speaker_name, task_ordinal, task_hash, proposed_json, flags_json, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
            arguments: [
                uuid, meetingID, ordinal, content.kind.rawValue, content.connector.rawValue, content.toolName,
                content.schemaFingerprint, origin.rawValue,
                content.flags.state(content.readiness.state).rawValue, content.title,
                evidence?.quote, evidence?.segmentID, evidence?.speakerID, evidence?.speakerRole.rawValue,
                evidence?.speakerName, taskRef?.ordinal, taskRef?.textHash,
                try ActionJSON.encode(ProposedActionFields(fields: content.fields)),
                try ActionJSON.encode(content.flags), date.timeIntervalSince1970,
            ])
        return uuid
    }

    /// Every read starts here: only live meetings. More conditions follow with `AND`.
    private static let selectActions = """
        SELECT a.*, m.uuid AS meeting_uuid, m.started_at AS meeting_started_at, m.title AS meeting_title,
            s.label AS speaker_label, q.label AS quote_speaker_label, g.start_ms AS quote_start_ms,
            g.channel AS quote_channel, g.speaker_id AS quote_speaker_id
        FROM meeting_action a
        JOIN meeting m ON m.id = a.meeting_id
        LEFT JOIN meeting_speaker s ON s.id = a.speaker_id
        LEFT JOIN meeting_segment g ON g.id = a.quote_segment_id
        LEFT JOIN meeting_speaker q ON q.id = g.speaker_id
        WHERE m.deleted_at IS NULL
        """

    /// `nil` for a row this build cannot read: an unknown state or origin, fields, edits or flags it cannot decode
    /// (showing the proposed value in place of an unreadable edit would send what the user did not approve), or a
    /// column that holds another type (the tables are not `STRICT`). Every read makes its cards here, so none of them offers a
    /// card another one cannot open.
    private static func action(from row: Row) -> StoredAction? {
        try? decodeAction(ActionColumns(row: row))
    }

    private static func decodeAction(_ columns: ActionColumns) throws -> StoredAction {
        guard let state = StoredActionState(rawValue: try columns.value("state")),
            let origin = ActionOrigin(rawValue: try columns.value("origin")),
            let proposed = ActionJSON.decode(ProposedActionFields.self, from: try columns.value("proposed_json"))
        else { throw ActionColumns.Unreadable() }
        var edits = ActionEdits()
        if let json: String = try columns.optional("edited_json") {
            guard let stored = ActionJSON.decode(ActionEdits.self, from: json) else { throw ActionColumns.Unreadable() }
            edits = stored
        }
        // The inbox is ordered by it: a meeting without a readable start has no place in it.
        let meetingStart: Double = try columns.value("meeting_started_at")
        let flagsJSON: String = try columns.value("flags_json")
        // Read as "no flags", a damaged column would drop the guard's warnings from a card that can be approved.
        let flags = try JSONDecoder().decode(ActionFlags.self, from: Data(flagsJSON.utf8))
        func date(_ column: String) throws -> Date? {
            let seconds: Double? = try columns.optional(column)
            return seconds.map(Date.init(timeIntervalSince1970:))
        }
        let taskOrdinal: Int? = try columns.optional("task_ordinal")
        let taskHash: String? = try columns.optional("task_hash")
        var taskRef: ActionTaskRef?
        if let taskOrdinal, let taskHash {
            taskRef = ActionTaskRef(ordinal: taskOrdinal, textHash: taskHash)
        }
        let speakerLabel: String? = try columns.optional("speaker_label")
        // Without its own speaker (a second diarization split the voice) the card names who the transcript gives the
        // quoted sentence to now, never the name one half of the voice took along.
        let quoteSpeakerLabel: String? = try columns.optional("quote_speaker_label")
        let speakerName: String? = try columns.optional("speaker_name")
        let quoteChannel: String? = try columns.optional("quote_channel")
        let failure: String? = try columns.optional("failure")
        let role: String? = try columns.optional("speaker_role")
        let receipt: String? = try columns.optional("receipt_json")
        return StoredAction(
            id: try columns.value("id"), uuid: try columns.value("uuid"),
            meetingID: try columns.value("meeting_id"), meetingUUID: try columns.value("meeting_uuid"),
            meetingTitle: try columns.optional("meeting_title"),
            meetingStartedAt: Date(timeIntervalSince1970: meetingStart),
            ordinal: try columns.value("ordinal"), kind: ActionKind(rawValue: try columns.value("kind")),
            connector: ConnectorID(rawValue: try columns.value("connector")),
            toolName: try columns.optional("tool_name"),
            schemaFingerprint: try columns.optional("schema_fingerprint"), origin: origin, state: flags.state(state),
            // A running or finished card shows none: there the column only remembers an unconfirmed try, for Undo.
            failure: state == .running || state == .done ? nil : failure.flatMap(ActionFailure.init(storedCode:)),
            title: try columns.value("title"),
            quote: try columns.optional("quote"), quoteSegmentID: try columns.optional("quote_segment_id"),
            quoteStartMs: try columns.optional("quote_start_ms"),
            quoteChannel: quoteChannel.flatMap(AudioChannel.init(rawValue:)),
            quoteSpeakerID: try columns.optional("quote_speaker_id"),
            speakerID: try columns.optional("speaker_id"),
            speakerName: speakerLabel ?? quoteSpeakerLabel ?? speakerName,
            speakerRole: role.flatMap(ActionSpeaker.Role.init(rawValue:)),
            chosenOwner: try columns.optional("chosen_owner"), taskRef: taskRef, proposed: proposed.fields,
            edits: edits, flags: flags,
            receipt: receipt.flatMap { ActionJSON.decode(StoredActionReceipt.self, from: $0) },
            holdUntil: try date("hold_until"), startedAt: try date("started_at"),
            decidedAt: try date("decided_at"), doneAt: try date("done_at"),
            createdAt: Date(timeIntervalSince1970: try columns.value("created_at")))
    }
}

/// The card of one `MeetingsStore.changeAction`: every read and write is part of its transaction. The writes answer
/// `false` like the store's methods of the same names.
struct ActionCardChange {
    fileprivate let uuid: String
    fileprivate let db: Database

    /// The card as the transaction sees it now, with the speakers of its meeting; `nil` when it is gone or in Recently
    /// deleted, or when this build cannot read it.
    func read() throws -> (action: StoredAction, speakers: [MeetingsStore.SpeakerRow])? {
        guard let action = try MeetingsStore.action(uuid: uuid, in: db) else { return nil }
        return (action, try MeetingsStore.speakers(meetingID: action.meetingID, in: db))
    }

    func edit(_ field: ActionFieldID, to value: ActionValue) throws -> Bool {
        try MeetingsStore.editActionField(uuid, field: field, value: value, in: db)
    }

    func chooseAccount(_ accountID: String) throws -> Bool {
        try MeetingsStore.chooseActionAccount(uuid, accountID: accountID, in: db)
    }

    func chooseOwner(_ owner: String) throws -> Bool {
        try MeetingsStore.chooseActionOwner(uuid, owner: owner, in: db)
    }

    func setReadiness(_ readiness: ActionReadiness) throws -> Bool {
        try MeetingsStore.setActionReadiness(uuid, readiness, in: db)
    }

    /// The click's own start, in the transaction that read the card: what the user approved is what is held or sent.
    func hold(until: Date, at date: Date) throws -> UUID? {
        try MeetingsStore.holdAction(uuid, until: until, at: date, in: db)
    }

    func start(at date: Date) throws -> Bool {
        try MeetingsStore.startAction(uuid, at: date, in: db)
    }

    /// The user answered the question of a reported withdrawal on purpose: the flag goes, the state stays until
    /// `setReadiness`. False when the card has no flag, or is no longer in a state the user can change it in.
    func answerReportedWithdrawal() throws -> Bool {
        try MeetingsStore.answerReportedWithdrawal(uuid, in: db)
    }
}

/// The columns of one `meeting_action` row, converted from what SQLite stores. GRDB's typed subscript is never used
/// for them: on a mismatched type it converts in a cursor's row and traps in a copied one, and the reads use both.
struct ActionColumns {
    struct Unreadable: Error {}

    let row: Row

    /// A text has to be stored as `TEXT`. GRDB also reads a BLOB of valid UTF-8 as one, but SQLite never finds it
    /// by that text: a card with such a uuid would be listed and could not be opened.
    func value<Value: DatabaseValueConvertible>(_ column: String) throws -> Value {
        let stored = row[column] as DatabaseValue
        if Value.self == String.self, case .blob = stored.storage { throw Unreadable() }
        guard let value = Value.fromDatabaseValue(stored) else { throw Unreadable() }
        return value
    }

    /// `nil` only for `NULL`: a value of another type makes the row unreadable, not empty.
    func optional<Value: DatabaseValueConvertible>(_ column: String) throws -> Value? {
        (row[column] as DatabaseValue).isNull ? nil : try value(column)
    }
}
