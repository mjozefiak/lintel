import Foundation
import GRDB

/// What `ActionsService` checks before it detects the actions of a meeting.
struct DetectionCandidate: Equatable, Sendable {
    var uuid: String
    var status: ActionsStatus
    /// `ready` and not in Recently deleted.
    var isLive: Bool
    var notesStatus: NotesStatus
    /// `notes_provider`: the provider that wrote the notes, `nil` for the built-in model.
    var notesProvider: String?

    /// The notes are the ones of the transcript as it is now: not `stale`, and not being written again.
    var hasCurrentNotes: Bool { notesStatus == .ok || notesStatus == .partial }
}

/// The reads of `ActionsService` about a meeting's detection; its transitions are in `+Actions`.
extension MeetingsStore {
    func detectionCandidate(_ meetingID: Int64) throws -> DetectionCandidate? {
        try read { db in
            guard
                let row = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT uuid, actions_status, (status = 'ready' AND deleted_at IS NULL) AS live, notes_status,
                            notes_provider
                        FROM meeting WHERE id = ?
                        """,
                    arguments: [meetingID])
            else { return nil }
            let columns = ActionColumns(row: row)
            guard let status = ActionsStatus(rawValue: try columns.value("actions_status")),
                let notes = NotesStatus(rawValue: try columns.value("notes_status"))
            else { return nil }
            return DetectionCandidate(
                uuid: try columns.value("uuid"), status: status, isLive: try columns.value("live"),
                notesStatus: notes, notesProvider: try columns.optional("notes_provider"))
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

    /// Where the detection of every meeting stands that has one, and of `meetingID` alone when it is given.
    func detectionSummaries(of meetingID: Int64? = nil) throws -> [(uuid: String, status: ActionsStatus, count: Int)] {
        try read { db in
            let one = meetingID == nil ? "" : "AND m.id = ?"
            return try Row.fetchAll(
                db,
                sql: """
                    SELECT m.uuid, m.actions_status,
                        (SELECT count(*) FROM meeting_action a WHERE a.meeting_id = m.id) AS actions
                    FROM meeting m WHERE m.actions_status <> 'none' \(one)
                    """,
                arguments: meetingID.map { [$0] } ?? []
            ).compactMap { row in
                let columns = ActionColumns(row: row)
                guard let uuid: String = try? columns.value("uuid"),
                    let raw: String = try? columns.value("actions_status"),
                    let status = ActionsStatus(rawValue: raw), let count: Int = try? columns.value("actions")
                else { return nil }
                return (uuid, status, count)
            }
        }
    }
}
