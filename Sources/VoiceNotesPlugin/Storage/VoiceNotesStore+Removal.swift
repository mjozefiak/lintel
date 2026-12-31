import Foundation
import GRDB

/// Removing a note and its audio (spec "Removing a note"). The database is changed first, in one transaction; the
/// audio files are deleted afterwards, and again by every later pass, so a crash between the two repairs itself.
/// Deleting only the audio goes the other way round (`VoiceNotesLibrary.removeAudio`): no row calls audio deleted
/// that is still on the disk.
extension VoiceNotesStore {
    /// What a list of audio folders is for the database, read at one moment.
    struct Folders: Equatable, Sendable {
        /// The note is removed, or its audio is deleted: the folder goes.
        var gone: Set<String> = []
        /// No row and no tombstone.
        var unknown: Set<String> = []
    }

    /// Removes the notes with their words, versions, jobs, waveform and search rows, and leaves a tombstone for
    /// each (the uuid and the date, nothing else). A uuid with no note is skipped. Returns the removed ones.
    @discardableResult
    func remove(_ uuids: [UUID], at now: Date) throws -> [UUID] {
        try write { db in
            let removed = try uuids.filter { uuid in
                // The sentences, versions, jobs and waveform go by cascade, the search row by trigger.
                try db.execute(sql: "DELETE FROM voice_note WHERE uuid = ?", arguments: [Self.name(uuid)])
                guard db.changesCount > 0 else { return false }
                try db.execute(
                    sql: "INSERT OR IGNORE INTO voice_removed (uuid, removed_at) VALUES (?, ?)",
                    arguments: [Self.name(uuid), Self.milliseconds(now)])
                return true
            }
            // Once for the whole batch: its cost is that of the whole index.
            if !removed.isEmpty { try Self.purgeSearchIndex(db) }
            return removed
        }
    }

    /// FTS5 keeps the words of a deleted row in its old segments, and `PRAGMA secure_delete` does not reach them.
    /// Building the index again from the rows that are left, in the transaction that deleted, leaves none. EVERY
    /// statement that deletes or changes a row of `voice_fts` is followed by this.
    ///
    /// Not `optimize`: after some histories of inserts and deletes it keeps the delete markers, and the words with
    /// them. Not the `secure-delete` option: far slower for hundreds of notes (spec "Removing a note").
    static func purgeSearchIndex(_ db: Database) throws {
        try db.execute(sql: "INSERT INTO voice_fts(voice_fts) VALUES('rebuild')")
    }

    /// Records that a recording was discarded, when it could not be removed at once. `false` when there is none.
    @discardableResult
    func markDiscarded(_ uuid: UUID) throws -> Bool {
        try write { db in
            try db.execute(
                sql: "UPDATE voice_note SET state = 'discarded' WHERE uuid = ?", arguments: [Self.name(uuid)])
            return db.changesCount > 0
        }
    }

    /// Records that the audio of these notes is deleted; the note and its words stay, the waveform goes in the same
    /// transaction (trigger `voice_waveform_audio_gone`). Only kept audio: a running recording is left alone.
    /// Returns the notes that changed.
    @discardableResult
    func removeAudio(_ uuids: [UUID], at now: Date) throws -> [UUID] {
        try write { db in
            try uuids.filter { uuid in
                try db.execute(
                    sql: """
                        UPDATE voice_note SET audio_state = 'deleted', audio_deleted_at = ?
                        WHERE uuid = ? AND audio_state = 'kept'
                        """, arguments: [Self.milliseconds(now), Self.name(uuid)])
                return db.changesCount > 0
            }
        }
    }

    /// Which of these uuids have a note.
    func existing(among uuids: [UUID]) throws -> Set<UUID> {
        try found(uuids, table: "voice_note")
    }

    /// Which of these uuids were removed (have a tombstone).
    func removed(among uuids: [UUID]) throws -> Set<UUID> {
        try found(uuids, table: "voice_removed")
    }

    private func found(_ uuids: [UUID], table: String) throws -> Set<UUID> {
        try read { db in
            var found = Set<UUID>()
            for start in stride(from: 0, to: uuids.count, by: Self.batch) {
                let names = uuids[start..<min(start + Self.batch, uuids.count)].map(Self.name)
                let rows = try String.fetchAll(
                    db,
                    sql: "SELECT uuid FROM \(table) WHERE uuid IN (\(databaseQuestionMarks(count: names.count)))",
                    arguments: StatementArguments(names))
                found.formUnion(rows.compactMap { UUID(uuidString: $0) })
            }
            return found
        }
    }

    /// Sorts the folder names in one read, so a note removed or added meanwhile is never taken for an unknown one.
    /// Names come back as given.
    func folders(_ names: [String]) throws -> Folders {
        try read { db in
            var result = Folders()
            for name in names {
                let stored = name.lowercased()
                let audio = try String.fetchOne(
                    db, sql: "SELECT audio_state FROM voice_note WHERE uuid = ?", arguments: [stored])
                if let audio {
                    if audio == VoiceAudioState.deleted.rawValue { result.gone.insert(name) }
                } else if try Bool.fetchOne(
                    db, sql: "SELECT EXISTS (SELECT 1 FROM voice_removed WHERE uuid = ?)", arguments: [stored]) == true
                {
                    result.gone.insert(name)
                } else {
                    result.unknown.insert(name)
                }
            }
            return result
        }
    }
}
