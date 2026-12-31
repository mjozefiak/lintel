import Foundation
import GRDB

/// The state of one meeting that every detection decision reads in its own transaction (the claim, the stored result
/// and every settlement): what it decides depends on the row as it is in that transaction.
struct DetectionState: Equatable, Sendable {
    var uuid: String
    var status: ActionsStatus
    /// `ready` and not in Recently deleted.
    var isLive: Bool
    /// There are words to read: a claim refuses a transcript without them.
    var hasTranscript: Bool
    var notes: NotesIdentity
    /// `notes_provider`: the provider that wrote the notes, `nil` for the built-in model.
    var notesProvider: String?
    /// When the meeting ended, in seconds since 1970; its start when no end was stored.
    var endedAt: Double

    /// The notes are the ones of the transcript as it is now: not `stale`, and not being written again.
    var hasCurrentNotes: Bool {
        notes.status == NotesStatus.ok.rawValue || notes.status == NotesStatus.partial.rawValue
    }
}

/// The right to end one detection, and what it was made from (`MeetingsStore.claimDetection`). Only the claim that has
/// the `running` row can finish or settle it.
struct DetectionClaim: Sendable {
    var id = UUID()
    let meetingID: Int64
    let uuid: String
    /// Where the meeting goes back to when the run leaves nothing.
    let previous: ActionsStatus
    let document: MeetingDocument
    let notes: NotesIdentity
    /// `DetectionState.endedAt`.
    var endedAt: Double = 0
}

/// Which notes a meeting has: two equal values are the same text of the same run, neither written again nor made stale
/// by a rename or "To ja" in between.
struct NotesIdentity: Equatable, Sendable {
    var status: String
    var generatedAt: Double?
    var markdown: String?
}

/// What this process knows of a `running` row.
enum DetectionHold: Equatable, Sendable {
    case claimed(UUID)
    /// The run ended and the row could not be written: the status it should have.
    case unsettled(ActionsStatus)
}

/// The reads of `ActionsService` about a meeting's detection, and who holds it; its transitions are in `+Actions`.
extension MeetingsStore {
    func detectionState(_ meetingID: Int64) throws -> DetectionState? {
        try read { try detectionState(meetingID, in: $0) }
    }

    /// The one read of a meeting's detection state: a claim, a stored result and every settlement judge the row by it
    /// inside their own transaction (in Recently deleted, the version of the notes, notes being written again).
    func detectionState(_ meetingID: Int64, in db: Database) throws -> DetectionState? {
        guard
            let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT uuid, actions_status, (status = 'ready' AND deleted_at IS NULL) AS live, notes_status,
                        notes_provider, notes_generated_at, notes_markdown, COALESCE(ended_at, started_at) AS ended,
                        EXISTS(SELECT 1 FROM meeting_segment WHERE meeting_id = meeting.id) AS spoken
                    FROM meeting WHERE id = ?
                    """,
                arguments: [meetingID])
        else { return nil }
        let columns = ActionColumns(row: row)
        let notesStatus: String = try columns.value("notes_status")
        guard let status = ActionsStatus(rawValue: try columns.value("actions_status")),
            NotesStatus(rawValue: notesStatus) != nil
        else { return nil }
        return DetectionState(
            uuid: try columns.value("uuid"), status: shown(status, of: meetingID), isLive: try columns.value("live"),
            hasTranscript: try columns.value("spoken"),
            notes: NotesIdentity(
                status: notesStatus, generatedAt: try columns.optional("notes_generated_at"),
                markdown: try columns.optional("notes_markdown")),
            notesProvider: try columns.optional("notes_provider"), endedAt: try columns.value("ended"))
    }

    static func notesIdentity(_ meetingID: Int64, in db: Database) throws -> NotesIdentity? {
        guard
            let row = try Row.fetchOne(
                db, sql: "SELECT notes_status, notes_generated_at, notes_markdown FROM meeting WHERE id = ?",
                arguments: [meetingID])
        else { return nil }
        let columns = ActionColumns(row: row)
        return NotesIdentity(
            status: try columns.value("notes_status"), generatedAt: try columns.optional("notes_generated_at"),
            markdown: try columns.optional("notes_markdown"))
    }

    func owns(_ claim: DetectionClaim) -> Bool {
        detectionHolds.withLock { $0[claim.meetingID] == .claimed(claim.id) }
    }

    /// Gives up the claim; a later one of the same meeting stays.
    func release(_ claim: DetectionClaim, to hold: DetectionHold?) {
        detectionHolds.withLock { if $0[claim.meetingID] == .claimed(claim.id) { $0[claim.meetingID] = hold } }
    }

    /// The status this store answers with for a run whose end could not be written; `nil` when none is pending.
    func unsettledStatus(of meetingID: Int64) -> ActionsStatus? {
        guard case .unsettled(let status) = detectionHolds.withLock({ $0[meetingID] }) else { return nil }
        return status
    }

    /// A row left `running` because its end could not be written counts as what it should say.
    private func shown(_ status: ActionsStatus, of meetingID: Int64) -> ActionsStatus {
        guard status == .running, case .unsettled(let settled) = detectionHolds.withLock({ $0[meetingID] }) else {
            return status
        }
        return settled
    }

    /// The meetings that wait for a writer and ended at or after `endedSince`, with notes of their transcript as it
    /// is now; never one in Recently deleted.
    func meetingsWaitingForWriter(endedSince: Date) throws -> [Int64] {
        try read { db in
            try Int64.fetchAll(
                db,
                sql: """
                    SELECT id FROM meeting
                    WHERE actions_status = 'needsWriter' AND status = 'ready' AND deleted_at IS NULL
                        AND notes_status IN ('ok', 'partial') AND COALESCE(ended_at, started_at) >= ?
                    ORDER BY id
                    """,
                arguments: [endedSince.timeIntervalSince1970])
        }
    }

    /// Which of these meetings exist and are not in Recently deleted.
    func liveMeetings(among ids: Set<Int64>) throws -> Set<Int64> {
        guard !ids.isEmpty else { return [] }
        let marks = Array(repeating: "?", count: ids.count).joined(separator: ", ")
        return try read { db in
            Set(
                try Int64.fetchAll(
                    db, sql: "SELECT id FROM meeting WHERE deleted_at IS NULL AND id IN (\(marks))",
                    arguments: StatementArguments(Array(ids))))
        }
    }

    /// Where the detection of every meeting stands that has one, counting only detected actions: a manual card
    /// never counts (spec decision I5).
    func detectionSummaries() throws -> [(uuid: String, status: ActionsStatus, count: Int)] {
        try read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT m.id, m.uuid, m.actions_status,
                        (SELECT count(*) FROM meeting_action a
                            WHERE a.meeting_id = m.id AND a.origin = 'detected') AS actions
                    FROM meeting m WHERE m.actions_status <> 'none' AND m.deleted_at IS NULL
                    """
            ).compactMap { row in
                let columns = ActionColumns(row: row)
                guard let id: Int64 = try? columns.value("id"), let uuid: String = try? columns.value("uuid"),
                    let raw: String = try? columns.value("actions_status"),
                    let status = ActionsStatus(rawValue: raw), let count: Int = try? columns.value("actions")
                else { return nil }
                return (uuid, shown(status, of: id), count)
            }
        }
    }
}
