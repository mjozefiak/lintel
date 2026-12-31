import Foundation
import GRDB

/// Speaker rows and the segment-to-speaker link (diarization, spec step 1.6).
extension MeetingsStore {
    struct SpeakerRow: Equatable, Sendable {
        let id: Int64
        let label: String
        let isSelf: Bool
        let channel: AudioChannel
    }

    /// The meeting's segments in time order, without their text.
    func segmentRefs(meetingID: Int64) throws -> [SegmentRef] {
        try read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT id, channel, start_ms, end_ms FROM meeting_segment
                    WHERE meeting_id = ? ORDER BY start_ms, id
                    """, arguments: [meetingID]
            ).compactMap { row -> SegmentRef? in
                let name: String = row["channel"]
                guard let channel = AudioChannel(rawValue: name) else { return nil }
                return SegmentRef(id: row["id"], channel: channel, startMs: row["start_ms"], endMs: row["end_ms"])
            }
        }
    }

    /// Replaces the meeting's speakers with the plan's in one transaction and sets `speaker_id` of its
    /// segments, `speaker_mode` and `diarization_model_id`. Running it again (a second finalization) starts
    /// from a clean slate: the old speakers go and their segments are re-linked, except for what the user decided
    /// about names (speaker names spec, Edge Cases, "Ponowna finalizacja"): a name the user gave or confirmed and the
    /// names the user rejected move to the new speakers that share the old one's segments, and so does the user's
    /// own choice of who is "me" ("To ja"), over the plan's pick, where the names leave it a speaker
    /// (`carryNames`). The plan's own pick is stored as `applied`, an automatic result, so it is never taken for
    /// that choice.
    func applySpeakerPlan(_ plan: SpeakerPlan, meetingID: Int64, diarizationModelID: String?) throws {
        try write { db in
            let previous = try Self.namesToCarry(meetingID: meetingID, newMode: plan.mode, in: db)
            try db.execute(sql: "DELETE FROM meeting_speaker WHERE meeting_id = ?", arguments: [meetingID])
            try db.execute(
                sql: "UPDATE meeting_segment SET speaker_id = NULL WHERE meeting_id = ?", arguments: [meetingID])
            var ids: [Int64] = []
            for speaker in plan.speakers {
                try db.execute(
                    sql: """
                        INSERT INTO meeting_speaker
                            (meeting_id, label, is_self, source_channel, name_source, name_status)
                        VALUES (?, ?, ?, ?, ?, ?)
                        """,
                    arguments: [
                        meetingID, speaker.label, speaker.isSelf, speaker.channel.rawValue,
                        (speaker.isSelf ? NameSource.me : NameSource.default).rawValue,
                        (speaker.isSelf ? SpeakerNameStatus.applied : SpeakerNameStatus.confirmed).rawValue,
                    ])
                ids.append(db.lastInsertedRowID)
            }
            for (segmentID, index) in plan.assignments where ids.indices.contains(index) {
                try db.execute(
                    sql: "UPDATE meeting_segment SET speaker_id = ? WHERE id = ? AND meeting_id = ?",
                    arguments: [ids[index], segmentID, meetingID])
            }
            try Self.carryNames(previous, to: ids, assignments: plan.assignments, meetingID: meetingID, in: db)
            try db.execute(
                sql: "UPDATE meeting SET speaker_mode = ?, diarization_model_id = ? WHERE id = ?",
                arguments: [plan.mode.rawValue, diarizationModelID, meetingID])
        }
    }

    func speakers(meetingID: Int64) throws -> [SpeakerRow] {
        try read { try Self.speakers(meetingID: meetingID, in: $0) }
    }

    static func speakers(meetingID: Int64, in db: Database) throws -> [SpeakerRow] {
        try Row.fetchAll(
            db,
            sql: "SELECT id, label, is_self, source_channel FROM meeting_speaker WHERE meeting_id = ? ORDER BY id",
            arguments: [meetingID]
        ).compactMap { row -> SpeakerRow? in
            let name: String = row["source_channel"]
            guard let channel = AudioChannel(rawValue: name) else { return nil }
            return SpeakerRow(id: row["id"], label: row["label"], isSelf: row["is_self"], channel: channel)
        }
    }

    func speakerMode(of meetingID: Int64) throws -> SpeakerMode? {
        try read { db in
            try String.fetchOne(db, sql: "SELECT speaker_mode FROM meeting WHERE id = ?", arguments: [meetingID])
                .flatMap(SpeakerMode.init(rawValue:))
        }
    }

    func diarizationModelID(of meetingID: Int64) throws -> String? {
        try read { db in
            try String.fetchOne(
                db, sql: "SELECT diarization_model_id FROM meeting WHERE id = ?", arguments: [meetingID])
        }
    }

    /// "To ja": makes this speaker the one `is_self` speaker of its meeting (`name_source = self`, `confirmed`, the
    /// suggestion cleared). A speaker still named by the default ("Mówca N") becomes "Ja"; one the user renamed
    /// keeps its name. The speaker who was "Ja" before loses the flag and, if still labelled "Ja", gets the lowest
    /// free "Mówca N" (`name_source = default`); one with another label keeps it as the user's (`user`). Notes that exist (or are being
    /// written) become `stale`, like after a rename. Returns false when the speaker does not exist **or when the meeting is in
    /// `channels` mode**: there the speakers are tracks ("Ja" / "Inni", or one neutral "Mówca 1"), not people,
    /// and moving the flag would break the track-to-label rule the banner promises. Renaming still works.
    @discardableResult
    func markSelf(speakerID: Int64) throws -> Bool {
        try write { try Self.markSelf(speakerID: speakerID, in: $0) != nil }
    }

    /// The write of `markSelf` inside the caller's transaction; returns the meeting, `nil` when it was refused.
    private static func markSelf(speakerID: Int64, in db: Database) throws -> Int64? {
        guard
            let row = try Row.fetchOne(
                db, sql: "SELECT meeting_id, label FROM meeting_speaker WHERE id = ?", arguments: [speakerID])
        else { return nil }
        let meetingID: Int64 = row["meeting_id"]
        let label: String = row["label"]
        let mode = try String.fetchOne(
            db, sql: "SELECT speaker_mode FROM meeting WHERE id = ?", arguments: [meetingID])
        if mode == SpeakerMode.channels.rawValue { return nil }
        try makeSelf(speakerID: speakerID, label: label, meetingID: meetingID, in: db)
        try markNotesStale(meetingID: meetingID, in: db)
        return meetingID
    }

    private static func markNotesStale(meetingID: Int64, in db: Database) throws {
        try db.execute(
            sql: """
                UPDATE meeting SET notes_status = 'stale'
                WHERE id = ? AND (notes_markdown IS NOT NULL OR notes_status = 'running')
                """,
            arguments: [meetingID])
    }

    // MARK: "To ja" and a rename that can be taken back

    /// What one "To ja" or one rename changed, so that it can be taken back. Held in memory only.
    struct SelfMarkRecord: Sendable, Equatable {
        /// Everything about a speaker that "To ja" or anything after it may change.
        struct Speaker: Sendable, Equatable {
            var id: Int64
            var label: String
            var isSelf: Bool
            var nameSource: String
            var nameStatus: String
            var suggestedName: String?
            var rejectedNames: String?
        }

        var meetingID: Int64
        var before: [Speaker]
        var after: [Speaker]
        var notesBefore: NotesIdentity
        var notesAfter: NotesIdentity
    }

    /// `markSelf` with the record of what it changed, all in one transaction. `nil` when it was refused.
    func markSelfRecording(speakerID: Int64) throws -> SelfMarkRecord? {
        try write { db in
            guard
                let meetingID = try Int64.fetchOne(
                    db, sql: "SELECT meeting_id FROM meeting_speaker WHERE id = ?", arguments: [speakerID])
            else { return nil }
            let before = try Self.selfMarkSpeakers(meetingID: meetingID, in: db)
            guard let notesBefore = try Self.selfMarkNotes(meetingID: meetingID, in: db),
                try Self.markSelf(speakerID: speakerID, in: db) != nil,
                let notesAfter = try Self.selfMarkNotes(meetingID: meetingID, in: db)
            else { return nil }
            return SelfMarkRecord(
                meetingID: meetingID, before: before,
                after: try Self.selfMarkSpeakers(meetingID: meetingID, in: db), notesBefore: notesBefore,
                notesAfter: notesAfter)
        }
    }

    /// `renameSpeaker` with the record of what it changed, all in one transaction. `nil` when the speaker is gone.
    func renameSpeakerRecording(_ id: Int64, label: String) throws -> SelfMarkRecord? {
        try write { db in
            guard
                let meetingID = try Int64.fetchOne(
                    db, sql: "SELECT meeting_id FROM meeting_speaker WHERE id = ?", arguments: [id])
            else { return nil }
            let before = try Self.selfMarkSpeakers(meetingID: meetingID, in: db)
            guard let notesBefore = try Self.selfMarkNotes(meetingID: meetingID, in: db) else { return nil }
            try Self.renameSpeaker(id, label: label, in: db)
            guard let notesAfter = try Self.selfMarkNotes(meetingID: meetingID, in: db) else { return nil }
            return SelfMarkRecord(
                meetingID: meetingID, before: before,
                after: try Self.selfMarkSpeakers(meetingID: meetingID, in: db), notesBefore: notesBefore,
                notesAfter: notesAfter)
        }
    }

    /// Takes a rename back in one transaction: the speaker is as before it, the name's origin and a waiting
    /// suggestion included. The notes' status goes back only while nothing else touched the speakers or the notes.
    /// Returns false and changes nothing when this speaker differs from what the rename left.
    func undoRename(_ record: SelfMarkRecord, speakerID: Int64) throws -> Bool {
        try write { db in
            let speakers = try Self.selfMarkSpeakers(meetingID: record.meetingID, in: db)
            guard let now = speakers.first(where: { $0.id == speakerID }),
                now == record.after.first(where: { $0.id == speakerID }),
                let before = record.before.first(where: { $0.id == speakerID })
            else { return false }
            let notes = try Self.selfMarkNotes(meetingID: record.meetingID, in: db)
            try Self.restore(before, in: db)
            try Self.restoreNotes(
                record, untouched: speakers == record.after && notes == record.notesAfter, in: db)
            return true
        }
    }

    /// Takes a "To ja" back in one transaction: the speakers it changed are as they were before, and so is the notes'
    /// status while the notes are still as it left them (otherwise they stay, or become, `stale`). Returns false and
    /// changes nothing when any speaker of the meeting differs from what "To ja" left, in `channels` mode and while
    /// the meeting is being recorded.
    func undoMarkSelf(_ record: SelfMarkRecord) throws -> Bool {
        try write { db in
            let meetingID = record.meetingID
            guard
                let row = try Row.fetchOne(
                    db, sql: "SELECT speaker_mode, status FROM meeting WHERE id = ?", arguments: [meetingID])
            else { return false }
            let mode: String? = row["speaker_mode"]
            let status: String = row["status"]
            guard mode != SpeakerMode.channels.rawValue, status != MeetingStatus.recording.rawValue,
                try Self.selfMarkSpeakers(meetingID: meetingID, in: db) == record.after
            else { return false }
            let notes = try Self.selfMarkNotes(meetingID: meetingID, in: db)
            for speaker in record.before where !record.after.contains(speaker) {
                try Self.restore(speaker, in: db)
            }
            // Written again or being written since: they may use the names that go now.
            try Self.restoreNotes(record, untouched: notes == record.notesAfter, in: db)
            return true
        }
    }

    private static func restore(_ speaker: SelfMarkRecord.Speaker, in db: Database) throws {
        try db.execute(
            sql: """
                UPDATE meeting_speaker
                SET label = ?, is_self = ?, name_source = ?, name_status = ?, suggested_name = ?
                WHERE id = ?
                """,
            arguments: [
                speaker.label, speaker.isSelf, speaker.nameSource, speaker.nameStatus, speaker.suggestedName,
                speaker.id,
            ])
    }

    /// The notes' status after an undo: as it was while nothing else touched the meeting, else `stale`. Never back to
    /// `running`: the job that was writing them may have ended, and nothing would take the status off again. A job
    /// still at work stores its text as `stale`.
    private static func restoreNotes(_ record: SelfMarkRecord, untouched: Bool, in db: Database) throws {
        guard untouched else { return try markNotesStale(meetingID: record.meetingID, in: db) }
        guard record.notesBefore.status != NotesStatus.running.rawValue else { return }
        try db.execute(
            sql: "UPDATE meeting SET notes_status = ? WHERE id = ?",
            arguments: [record.notesBefore.status, record.meetingID])
    }

    private static func selfMarkSpeakers(meetingID: Int64, in db: Database) throws -> [SelfMarkRecord.Speaker] {
        try Row.fetchAll(
            db,
            sql: """
                SELECT id, label, is_self, name_source, name_status, suggested_name, rejected_names
                FROM meeting_speaker WHERE meeting_id = ? ORDER BY id
                """,
            arguments: [meetingID]
        ).map { row in
            SelfMarkRecord.Speaker(
                id: row["id"], label: row["label"], isSelf: row["is_self"], nameSource: row["name_source"],
                nameStatus: row["name_status"], suggestedName: row["suggested_name"],
                rejectedNames: row["rejected_names"])
        }
    }

    private static func selfMarkNotes(meetingID: Int64, in db: Database) throws -> NotesIdentity? {
        try Row.fetchOne(
            db, sql: "SELECT notes_status, notes_generated_at, notes_markdown FROM meeting WHERE id = ?",
            arguments: [meetingID]
        ).map { row in
            NotesIdentity(
                status: row["notes_status"], generatedAt: row["notes_generated_at"], markdown: row["notes_markdown"])
        }
    }

    /// The label and flag changes of "To ja" (`markSelf`), inside the caller's transaction: the speaker who was
    /// "me" loses the flag, and `speakerID`, labelled `label` now, gets it.
    static func makeSelf(speakerID: Int64, label: String, meetingID: Int64, in db: Database) throws {
        let labels = try String.fetchAll(
            db, sql: "SELECT label FROM meeting_speaker WHERE meeting_id = ?", arguments: [meetingID])
        let previous = try Row.fetchAll(
            db, sql: "SELECT id, label FROM meeting_speaker WHERE meeting_id = ? AND is_self = 1 AND id != ?",
            arguments: [meetingID, speakerID])
        var taken = Set(labels)
        for old in previous {
            let oldID: Int64 = old["id"]
            let oldLabel: String = old["label"]
            if oldLabel == SpeakerLabels.me {
                var number = 1
                while taken.contains(SpeakerLabels.numbered(number)) { number += 1 }
                let renamed = SpeakerLabels.numbered(number)
                taken.insert(renamed)
                try db.execute(
                    sql: """
                        UPDATE meeting_speaker
                        SET is_self = 0, label = ?, name_source = 'default', name_status = 'confirmed',
                            suggested_name = NULL
                        WHERE id = ?
                        """,
                    arguments: [renamed, oldID])
            } else {
                // The label is one the user gave (it is not the default "Ja"), so it stays theirs.
                try db.execute(
                    sql: """
                        UPDATE meeting_speaker
                        SET is_self = 0, name_source = 'user', name_status = 'confirmed', suggested_name = NULL
                        WHERE id = ?
                        """,
                    arguments: [oldID])
            }
        }
        try db.execute(
            sql: """
                UPDATE meeting_speaker
                SET is_self = 1, label = ?, name_source = 'self', name_status = 'confirmed', suggested_name = NULL
                WHERE id = ?
                """,
            arguments: [isNumberedLabel(label) ? SpeakerLabels.me : label, speakerID])
    }

    /// "Mówca N", the default label of a speaker who is not the user.
    static func isNumberedLabel(_ label: String) -> Bool { voiceNumber(label) != nil }

    /// N of the default label "Mówca N"; `nil` for any other label.
    static func voiceNumber(_ label: String) -> Int? {
        guard label.hasPrefix(SpeakerLabels.numberedPrefix) else { return nil }
        return Int(label.dropFirst(SpeakerLabels.numberedPrefix.count))
    }
}
