import Foundation
import GRDB
import LintelPersistence
import Synchronization

enum MeetingsStoreError: Error, Equatable {
    /// The store was closed (the plugin deactivated) while background work still used it.
    case closed
    /// A newer Lintel migrated the database: actions are read, never written or inserted (`MeetingsStore+Actions`);
    /// a permanent delete of a meeting still takes its action rows along through the foreign key.
    case schemaNewer
    /// SQLite refused the statement; only its extended result code.
    case database(code: Int32)
    /// A stored value has another type than its column.
    case unreadable
}

/// `meeting.status` (spec: Data Model).
enum MeetingStatus: String, Sendable, CaseIterable {
    case recording
    case processing
    case ready
    case incomplete
    case failed

    /// A meeting that is being recorded or finished; retention never deletes these.
    var isActive: Bool { self == .recording || self == .processing }
}

/// `meeting.notes_status`.
enum NotesStatus: String, Sendable, CaseIterable {
    case none
    case running
    case ok
    case partial
    case failed
    case stale
}

/// `meeting.speaker_mode`.
enum SpeakerMode: String, Sendable, CaseIterable {
    case diarized
    case channels
    case none
}

/// `meeting.audio_state`.
enum AudioState: String, Sendable, CaseIterable {
    case spool
    case deleted
    /// The user opted in to `plugins.meetings.keepAudio`: the encrypted spool of a `ready` meeting stays until
    /// `keptAudioDays` have passed, the meeting is deleted or the user removes it. No schema change: the column
    /// is free text. Code from before this value reads it as unknown and treats the audio as gone.
    case kept
}

/// `meeting_speaker.source_channel` and `meeting_segment.channel`.
enum AudioChannel: String, Sendable, CaseIterable {
    case mic
    case system
}

/// The encrypted meetings library: `meetings.sqlite` (SQLCipher) in `Plugins/meetings/`, with two FTS5
/// indexes (the transcript and the title plus notes) kept in sync by triggers (spec: Data Model). GRDB
/// serialises access, so the store is safe to use from any task. Transcript text and notes never reach a log.
final class MeetingsStore: Sendable {
    static let fileName = "meetings.sqlite"
    /// The two full-text indexes (`FullTextErasure`).
    static let search = FullTextErasure(
        indexes: ["meeting_fts": ["meeting_segment"], "meeting_notes_fts": ["meeting"]], secureDelete: true)

    /// The rebuild of the search indexes that follows deletes (`queueSearchCleanup`).
    private let searchCleanup: DeferredRebuild
    /// A newer Lintel migrated this database: its indexes are left as they are.
    private let isNewer: Bool
    private let database: DatabaseQueue
    private let closed = Mutex(false)
    /// Every access runs on it from the closed check to its end, and so does the close, so the connection never closes
    /// between the two. A serial queue serves in order: a run of short accesses does not keep another thread waiting,
    /// as an unfair lock would. `isClosed` does not go through it: a long access (`VACUUM`) does not hold that up.
    private let gate = DispatchQueue(label: "com.lintelapp.meetings.store")
    /// Tests only: runs between the closed check and the access.
    let onAdmitted = Mutex<(@Sendable () -> Void)?>(nil)
    /// Who may end the detection of a meeting (`+Detection`). The table has no column for it: a run of an earlier
    /// process is settled by `recoverInterruptedDetection` before anyone has the store.
    let detectionHolds = Mutex<[Int64: DetectionHold]>([:])
    /// The capture counters next to the database (`open(in:)`); every delete prunes the entries of the meetings
    /// it removed, so no counters outlive their meeting. `nil` for a store built on a bare queue.
    let captureCounters: CaptureCountersStore?

    init(
        database: DatabaseQueue, captureCounters: CaptureCountersStore? = nil, isNewer: Bool = false,
        searchCleanup: DeferredRebuild = DeferredRebuild()
    ) {
        self.searchCleanup = searchCleanup
        self.database = database
        self.captureCounters = captureCounters
        self.isNewer = isNewer
    }

    /// Drops the capture counters of meetings that no longer exist (numbers only, so a failure is not an error of
    /// the delete; the next delete tries again). `dropDiscarded` also drops those of meetings discarded as quiet.
    func pruneCaptureCounters(dropDiscarded: Bool = false) {
        guard let captureCounters,
            let existing = try? read({ db in Set(try Int64.fetchAll(db, sql: "SELECT id FROM meeting")) })
        else { return }
        try? captureCounters.prune(keeping: existing, dropDiscarded: dropDiscarded)
    }

    var isClosed: Bool { closed.withLock { $0 } }

    func read<T>(_ value: (Database) throws -> T) throws -> T {
        try access { try $0.read(value) }
    }

    func write<T>(_ updates: (Database) throws -> T) throws -> T {
        try access { try Self.search.write($0, updates) }
    }

    func vacuum() throws {
        try access { try $0.vacuum() }
    }

    /// Closes the database after an access in progress; any later access throws `MeetingsStoreError.closed`.
    func close() throws {
        let alreadyClosed = closed.withLock { flag -> Bool in
            let was = flag
            flag = true
            return was
        }
        guard !alreadyClosed else { return }
        searchCleanup.cancel()
        try gate.sync { try database.close() }
    }

    /// GRDB's errors describe the statement with its arguments, or the row: titles, quotes and names of other people.
    /// So none of them leaves the store, whoever prints the error; only SQLite's code does.
    private func contentFree(_ error: any Error) -> any Error {
        switch error {
        case let error as DatabaseError:
            // A store that is closing is "closed" to callers, whatever else went wrong.
            return isClosed
                ? MeetingsStoreError.closed : MeetingsStoreError.database(code: error.extendedResultCode.rawValue)
        case is RowDecodingError: return MeetingsStoreError.unreadable
        default: return error
        }
    }

    private func access<T>(_ body: (DatabaseQueue) throws -> T) throws -> T {
        try gate.sync {
            guard !isClosed else { throw MeetingsStoreError.closed }
            onAdmitted.withLock { $0 }?()
            searchCleanup.touch()
            do {
                return try body(database)
            } catch {
                throw contentFree(error)
            }
        }
    }

    /// Opens (or creates) the encrypted database in `directory` (mode 0700; the file is 0600).
    static func open(
        in directory: URL, keys: MeetingKeys, fileManager: FileManager = .default,
        searchCleanup: DeferredRebuild = DeferredRebuild()
    ) throws -> MeetingsStore {
        try fileManager.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let queue = try DatabaseFactory.openQueue(
            at: directory.appending(path: fileName), key: keys.database, migrator: migrator, fileManager: fileManager)
        // Deleted rows are overwritten instead of lingering in free pages.
        let newer: Bool
        do {
            try queue.writeWithoutTransaction { db in try db.execute(sql: "PRAGMA secure_delete = ON") }
            newer = try queue.read { db in try migrator.hasBeenSuperseded(db) }
        } catch {
            try? queue.close()
            throw error
        }
        let store = MeetingsStore(
            database: queue, captureCounters: CaptureCountersStore(directory: directory), isNewer: newer,
            searchCleanup: searchCleanup)
        // A rebuild an earlier start left waiting, or the first one: after the first read, not before it.
        if (try? queue.read { try !search.isClean($0) }) ?? true {
            searchCleanup.scheduleAfterOpen { [weak store] in store?.finishSearchCleanup() }
        }
        return store
    }

    /// The permanent delete of these meetings inside a write transaction (their speakers, segments and actions go
    /// with them).
    func deleteRows(_ ids: [Int64], in db: Database) throws {
        guard !ids.isEmpty else { return }
        try queueSearchCleanup(in: db)
        for id in ids {
            try db.execute(sql: "DELETE FROM meeting WHERE id = ?", arguments: [id])
        }
    }

    /// Called inside every transaction that permanently deletes a meeting, before it does: the search indexes are
    /// marked in that transaction and rebuilt later (`DeferredRebuild`), or else after the next open.
    func queueSearchCleanup(in db: Database) throws {
        try searchCleanup.queue(in: db, Self.search) { [weak self] in self?.finishSearchCleanup() }
    }

    /// Rebuilds the search indexes that wait for it. Returns SQLite's code when that failed; they stay marked.
    @discardableResult
    func finishSearchCleanup() -> Int32? {
        guard !isNewer else { return nil }
        // Closed meanwhile: the next open does it.
        return (try? access { Self.search.prepare($0) }) ?? nil
    }

    /// The frozen folding expression of migration `v1-meetings`: nested `replace()` calls for ł, Ł, đ, Đ, ø, Ø
    /// (NULL stays NULL). Never edit; a new folding needs a new migration.
    static func frozenFoldingSQL(_ expression: String) -> String {
        "replace(replace(replace(replace(replace(replace(\(expression), 'ł', 'l'), 'Ł', 'L'), 'đ', 'd'), 'Đ', 'D'), 'ø', 'o'), 'Ø', 'O')"
    }

    /// `meetings.sqlite`'s own migrator. Additive only, never edited once released
    /// (`BACKWARD_COMPATIBILITY.md` section 2).
    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1-meetings") { db in
            try db.execute(
                sql: """
                    CREATE TABLE meeting (
                        id INTEGER PRIMARY KEY AUTOINCREMENT,
                        uuid TEXT NOT NULL UNIQUE,
                        started_at DOUBLE NOT NULL,
                        ended_at DOUBLE,
                        duration_ms INTEGER NOT NULL DEFAULT 0,
                        title TEXT,
                        source_bundle_id TEXT,
                        status TEXT NOT NULL DEFAULT 'recording',
                        speaker_mode TEXT NOT NULL DEFAULT 'none',
                        languages TEXT NOT NULL DEFAULT '',
                        speech_model_id TEXT NOT NULL DEFAULT '',
                        diarization_model_id TEXT,
                        audio_state TEXT NOT NULL DEFAULT 'spool',
                        notes_markdown TEXT,
                        notes_status TEXT NOT NULL DEFAULT 'none',
                        notes_prompt_version TEXT,
                        notes_model TEXT,
                        notes_dropped_count INTEGER NOT NULL DEFAULT 0,
                        notes_generated_at DOUBLE,
                        resume_attempts INTEGER NOT NULL DEFAULT 0,
                        audio_gap INTEGER NOT NULL DEFAULT 0
                    );
                    CREATE INDEX meeting_on_started_at ON meeting(started_at);
                    CREATE TABLE meeting_speaker (
                        id INTEGER PRIMARY KEY AUTOINCREMENT,
                        meeting_id INTEGER NOT NULL REFERENCES meeting(id) ON DELETE CASCADE,
                        label TEXT NOT NULL,
                        is_self INTEGER NOT NULL DEFAULT 0,
                        source_channel TEXT NOT NULL
                    );
                    CREATE INDEX meeting_speaker_on_meeting_id ON meeting_speaker(meeting_id);
                    CREATE TABLE meeting_segment (
                        id INTEGER PRIMARY KEY AUTOINCREMENT,
                        meeting_id INTEGER NOT NULL REFERENCES meeting(id) ON DELETE CASCADE,
                        channel TEXT NOT NULL,
                        start_ms INTEGER NOT NULL,
                        end_ms INTEGER NOT NULL,
                        speaker_id INTEGER REFERENCES meeting_speaker(id) ON DELETE SET NULL,
                        text TEXT NOT NULL
                    );
                    CREATE INDEX meeting_segment_on_meeting_id ON meeting_segment(meeting_id, start_ms);
                    CREATE INDEX meeting_segment_on_speaker_id ON meeting_segment(speaker_id);
                    """
            )
            // "zolc" finds "żółć": `remove_diacritics 2` folds ż, ó and ć but not ł, which has no decomposition.
            // The index therefore reads the text through a view that folds the few letters SQLite leaves alone;
            // the triggers fold the same way, and queries are folded in Swift (`FullTextFolding`).
            // The folding below is FROZEN: this migration never changes after release, so the letters are
            // written out here instead of being read from `FullTextFolding.pairs`. A test compares both; adding
            // a letter to `pairs` later fails it and needs a NEW migration that rebuilds the views, triggers
            // and indexes.
            let segmentText = frozenFoldingSQL("text")
            let newSegmentText = frozenFoldingSQL("new.text")
            let oldSegmentText = frozenFoldingSQL("old.text")
            let notes = frozenFoldingSQL("notes_markdown")
            let newTitle = frozenFoldingSQL("new.title")
            let oldTitle = frozenFoldingSQL("old.title")
            let newNotes = frozenFoldingSQL("new.notes_markdown")
            let oldNotes = frozenFoldingSQL("old.notes_markdown")
            try db.execute(
                sql: """
                    CREATE VIEW meeting_segment_indexed AS SELECT id, \(segmentText) AS text FROM meeting_segment;
                    CREATE VIRTUAL TABLE meeting_fts USING fts5(
                        text, content='meeting_segment_indexed', content_rowid='id',
                        tokenize='unicode61 remove_diacritics 2');
                    CREATE TRIGGER meeting_segment_ai AFTER INSERT ON meeting_segment BEGIN
                        INSERT INTO meeting_fts(rowid, text) VALUES (new.id, \(newSegmentText));
                    END;
                    CREATE TRIGGER meeting_segment_ad AFTER DELETE ON meeting_segment BEGIN
                        INSERT INTO meeting_fts(meeting_fts, rowid, text) VALUES ('delete', old.id, \(oldSegmentText));
                    END;
                    CREATE TRIGGER meeting_segment_au AFTER UPDATE OF text ON meeting_segment BEGIN
                        INSERT INTO meeting_fts(meeting_fts, rowid, text) VALUES ('delete', old.id, \(oldSegmentText));
                        INSERT INTO meeting_fts(rowid, text) VALUES (new.id, \(newSegmentText));
                    END;
                    CREATE VIEW meeting_notes_indexed AS
                        SELECT id, \(frozenFoldingSQL("title")) AS title, \(notes) AS notes_markdown FROM meeting;
                    CREATE VIRTUAL TABLE meeting_notes_fts USING fts5(
                        title, notes_markdown, content='meeting_notes_indexed', content_rowid='id',
                        tokenize='unicode61 remove_diacritics 2');
                    CREATE TRIGGER meeting_notes_ai AFTER INSERT ON meeting BEGIN
                        INSERT INTO meeting_notes_fts(rowid, title, notes_markdown)
                        VALUES (new.id, \(newTitle), \(newNotes));
                    END;
                    CREATE TRIGGER meeting_notes_ad AFTER DELETE ON meeting BEGIN
                        INSERT INTO meeting_notes_fts(meeting_notes_fts, rowid, title, notes_markdown)
                        VALUES ('delete', old.id, \(oldTitle), \(oldNotes));
                    END;
                    CREATE TRIGGER meeting_notes_au AFTER UPDATE OF title, notes_markdown ON meeting BEGIN
                        INSERT INTO meeting_notes_fts(meeting_notes_fts, rowid, title, notes_markdown)
                        VALUES ('delete', old.id, \(oldTitle), \(oldNotes));
                        INSERT INTO meeting_notes_fts(rowid, title, notes_markdown)
                        VALUES (new.id, \(newTitle), \(newNotes));
                    END;
                    """
            )
        }
        // MEET-1.6: when the recorder copied the consent sentence (Unix seconds); NULL = never. Additive only.
        migrator.registerMigration("v2-consent") { db in
            try db.execute(sql: "ALTER TABLE meeting ADD COLUMN consent_text_copied_at INTEGER")
        }
        // External AI providers (spec `2026-11-10-external-ai-providers`, Data Model): which provider and model
        // wrote the notes now in `notes_markdown`. NULL = the built-in model or no notes. Additive only; an older
        // build never names the columns and loses nothing.
        migrator.registerMigration("v3-notes-provider") { db in
            try db.execute(sql: "ALTER TABLE meeting ADD COLUMN notes_provider TEXT")
            try db.execute(sql: "ALTER TABLE meeting ADD COLUMN notes_provider_model TEXT")
        }
        // #295: a meeting that became `ready` while notes were on and the built-in notes model was missing waits for
        // the model across restarts. 1 = waiting. Additive only; an older build never names the column, so it reads
        // every meeting as not waiting and loses nothing.
        migrator.registerMigration("v4-notes-awaiting-model") { db in
            try db.execute(sql: "ALTER TABLE meeting ADD COLUMN notes_awaiting_model INTEGER NOT NULL DEFAULT 0")
        }
        // Recently deleted (notes explorer spec, Data Model): `deleted_at` is the Unix time (seconds, REAL) a meeting
        // moved to Recently deleted; NULL = live. Nothing else moves: the spool, the kept recording and the FTS rows of
        // a trashed meeting stay until the 30-day purge, so a restore brings the audio back. Every read the user sees
        // filters `deleted_at IS NULL`. Additive only: an older build never names the column or the index, reads every
        // row as live and loses nothing. The name is registered after every migration already released, never
        // between them.
        migrator.registerMigration("v4-trash") { db in
            try db.execute(sql: "ALTER TABLE meeting ADD COLUMN deleted_at REAL")
            try db.execute(
                sql: "CREATE INDEX meeting_deleted ON meeting(deleted_at) WHERE deleted_at IS NOT NULL")
        }
        // Speaker names (spec `2026-11-25-meeting-speaker-names`, Data Model): where each speaker's name came from
        // (`NameSource`), how sure it is (`SpeakerNameStatus`), a waiting suggestion and the names the user refused
        // for this cluster (a JSON array of strings), plus the evidence the names were resolved from. The evidence
        // points at a segment and never copies its text. Existing rows only get the new columns; `label` and
        // `is_self` stay. Additive only: an older build never names the columns or the table and loses nothing.
        migrator.registerMigration("v5-speaker-names") { db in
            try db.execute(
                sql: """
                    ALTER TABLE meeting_speaker ADD COLUMN name_source TEXT NOT NULL DEFAULT 'default';
                    ALTER TABLE meeting_speaker ADD COLUMN name_status TEXT NOT NULL DEFAULT 'confirmed';
                    ALTER TABLE meeting_speaker ADD COLUMN suggested_name TEXT;
                    ALTER TABLE meeting_speaker ADD COLUMN rejected_names TEXT;
                    CREATE TABLE meeting_name_evidence (
                        id INTEGER PRIMARY KEY,
                        meeting_id INTEGER NOT NULL REFERENCES meeting(id) ON DELETE CASCADE,
                        speaker_id INTEGER REFERENCES meeting_speaker(id) ON DELETE SET NULL,
                        source TEXT NOT NULL,
                        name TEXT NOT NULL,
                        kind TEXT,
                        segment_id INTEGER REFERENCES meeting_segment(id) ON DELETE SET NULL,
                        start_ms INTEGER,
                        end_ms INTEGER,
                        strength REAL NOT NULL
                    );
                    CREATE INDEX meeting_name_evidence_on_meeting_id ON meeting_name_evidence(meeting_id);
                    """
            )
            // The backfill, in this order: the user's own speaker (`is_self = 1`) is `self`; every speaker of a
            // `channels` meeting is a track, not a person, and is `default`; a generic label is `default`;
            // anything else is a name the user typed and is `user`. The generic labels are FROZEN here, written
            // out instead of read from `SpeakerLabels` or `NotesGuard.isGenericLabel` (a test compares them with
            // `SpeakerLabels`; a new default label needs a NEW migration):
            // - the labels the code writes: "Ja" (`SpeakerLabels.me`), "Inni" (`SpeakerLabels.others`) and
            //   "Mówca N" (`SpeakerLabels.numbered`), the same in every language (the labels are data, not UI);
            // - the spec's other generic forms "Rozmówca N" and "Speaker N";
            // each exactly as written (case and spaces count), alone or followed by one space and digits only.
            try db.execute(
                sql: """
                    UPDATE meeting_speaker SET name_source = CASE
                        WHEN is_self = 1 THEN 'self'
                        WHEN meeting_id IN (SELECT id FROM meeting WHERE speaker_mode = 'channels') THEN 'default'
                        WHEN \(frozenGenericLabelSQL("label")) THEN 'default'
                        ELSE 'user'
                    END
                    """)
        }
        // Post-meeting actions (spec `2026-12-09-post-meeting-actions`, Data Model, step 1.2): where the detection
        // of a meeting's actions stands and the actions themselves. A detected action always has its quote and
        // speaker role; only a card the user made (`origin = 'manual'`) has neither. `speaker_name` is the name at
        // detection, kept apart from `proposed_json` so the proposal holds only its fields. `hold_token` is a new UUID
        // for every approval that waits on a hold and NULL otherwise: only its holder may start the call. Actions go
        // with their meeting. Additive only: an older build never names the columns or the table and loses nothing.
        // The indexes on the two `SET NULL` references keep a deleted sentence or speaker from scanning the table.
        migrator.registerMigration("v6-actions") { db in
            try db.execute(
                sql: """
                    ALTER TABLE meeting ADD COLUMN actions_status TEXT NOT NULL DEFAULT 'none';
                    ALTER TABLE meeting ADD COLUMN actions_writer TEXT;
                    ALTER TABLE meeting ADD COLUMN actions_prompt_version TEXT;
                    ALTER TABLE meeting ADD COLUMN actions_seen_at REAL;
                    CREATE TABLE meeting_action (
                        id INTEGER PRIMARY KEY AUTOINCREMENT,
                        uuid TEXT NOT NULL UNIQUE,
                        meeting_id INTEGER NOT NULL REFERENCES meeting(id) ON DELETE CASCADE,
                        ordinal INTEGER NOT NULL,
                        kind TEXT NOT NULL,
                        connector TEXT NOT NULL,
                        tool_name TEXT,
                        schema_fingerprint TEXT,
                        origin TEXT NOT NULL DEFAULT 'detected',
                        state TEXT NOT NULL,
                        failure TEXT,
                        title TEXT NOT NULL,
                        quote TEXT,
                        quote_segment_id INTEGER REFERENCES meeting_segment(id) ON DELETE SET NULL,
                        speaker_id INTEGER REFERENCES meeting_speaker(id) ON DELETE SET NULL,
                        speaker_role TEXT,
                        speaker_name TEXT,
                        chosen_owner TEXT,
                        task_ordinal INTEGER,
                        task_hash TEXT,
                        proposed_json TEXT NOT NULL,
                        edited_json TEXT,
                        flags_json TEXT NOT NULL DEFAULT '{}',
                        receipt_json TEXT,
                        hold_until REAL,
                        hold_token TEXT,
                        started_at REAL,
                        decided_at REAL,
                        done_at REAL,
                        created_at REAL NOT NULL,
                        CHECK (origin = 'manual' OR (quote IS NOT NULL AND speaker_role IS NOT NULL))
                    );
                    CREATE INDEX meeting_action_on_meeting ON meeting_action(meeting_id, ordinal);
                    CREATE INDEX meeting_action_waiting ON meeting_action(state)
                        WHERE state IN ('ready','needsYou','failed','unknownOutcome');
                    CREATE INDEX meeting_action_on_segment ON meeting_action(quote_segment_id)
                        WHERE quote_segment_id IS NOT NULL;
                    CREATE INDEX meeting_action_on_speaker ON meeting_action(speaker_id)
                        WHERE speaker_id IS NOT NULL;
                    """
            )
        }
        return migrator
    }

    /// The frozen test of migration `v5-speaker-names` for a generic speaker label: one of the words below, alone
    /// or followed by one space and digits only. Never edit; a new default label needs a new migration.
    static func frozenGenericLabelSQL(_ expression: String) -> String {
        let words: [(word: String, digitsFrom: Int)] = [
            ("Ja", 4), ("Inni", 6), ("Mówca", 7), ("Rozmówca", 10), ("Speaker", 9),
        ]
        let numbered = words.map { word, digitsFrom in
            "(\(expression) GLOB '\(word) [0-9]*' AND substr(\(expression), \(digitsFrom)) NOT GLOB '*[^0-9]*')"
        }
        let plain = words.map { "'\($0.word)'" }.joined(separator: ", ")
        return "(\(expression) IN (\(plain)) OR " + numbered.joined(separator: " OR ") + ")"
    }
}

// MARK: - Access

extension MeetingsStore {
    // MARK: Writing

    /// Creates the `recording` entry of a new meeting. `uuid` names its spool folder.
    @discardableResult
    func insertMeeting(
        uuid: String, startedAt: Date, speechModelID: String, status: MeetingStatus = .recording,
        sourceBundleID: String? = nil
    ) throws -> Int64 {
        try write { db in
            try db.execute(
                sql: """
                    INSERT INTO meeting (uuid, started_at, speech_model_id, status, source_bundle_id)
                    VALUES (?, ?, ?, ?, ?)
                    """,
                arguments: [uuid, startedAt.timeIntervalSince1970, speechModelID, status.rawValue, sourceBundleID])
            return db.lastInsertedRowID
        }
    }

    /// Adds a speaker. The user's own speaker gets `name_source = self`, any other one `default` (the column's
    /// default), like the backfill of `v5-speaker-names`.
    @discardableResult
    func insertSpeaker(meetingID: Int64, label: String, isSelf: Bool, channel: AudioChannel) throws -> Int64 {
        try write { db in
            try db.execute(
                sql: """
                    INSERT INTO meeting_speaker (meeting_id, label, is_self, source_channel, name_source)
                    VALUES (?, ?, ?, ?, ?)
                    """,
                arguments: [
                    meetingID, label, isSelf, channel.rawValue,
                    (isSelf ? NameSource.me : NameSource.default).rawValue,
                ])
            return db.lastInsertedRowID
        }
    }

    @discardableResult
    func insertSegment(
        meetingID: Int64, channel: AudioChannel, startMs: Int, endMs: Int, text: String, speakerID: Int64? = nil,
        cutShort: Bool = false, replacingCutShort: Bool = false
    ) throws -> Int64 {
        // `end_ms = start_ms` means "only the beginning of its sentence": an ordinary row never has that shape.
        let endMs = cutShort ? startMs : max(endMs, startMs + 1)
        return try write { db in
            // A cut beginning this row says in full goes with the same commit: never twice, never neither.
            if replacingCutShort {
                try deleteCutRows(db, meetingID: meetingID, channel: channel, startMs: startMs, endMs: endMs)
            }
            try db.execute(
                sql: """
                    INSERT INTO meeting_segment (meeting_id, channel, start_ms, end_ms, speaker_id, text)
                    VALUES (?, ?, ?, ?, ?, ?)
                    """,
                arguments: [meetingID, channel.rawValue, startMs, endMs, speakerID, text])
            return db.lastInsertedRowID
        }
    }

    func setSegmentText(_ id: Int64, text: String) throws {
        try write { db in
            try db.execute(sql: "UPDATE meeting_segment SET text = ? WHERE id = ?", arguments: [text, id])
        }
    }

    func setTitle(_ id: Int64, title: String?) throws {
        try write { db in
            try db.execute(sql: "UPDATE meeting SET title = ? WHERE id = ?", arguments: [title, id])
        }
    }

    func setStatus(_ id: Int64, status: MeetingStatus, endedAt: Date? = nil, durationMs: Int? = nil) throws {
        try write { db in
            try db.execute(
                sql: """
                    UPDATE meeting SET status = ?, ended_at = COALESCE(?, ended_at),
                        duration_ms = COALESCE(?, duration_ms)
                    WHERE id = ?
                    """,
                arguments: [status.rawValue, endedAt?.timeIntervalSince1970, durationMs, id])
        }
    }

    /// `setStatus(.processing)` that suspends instead of holding its thread while another write is under way.
    /// `endedAt`, when the recording was told to end, is written with it, so that a meeting whose processing is
    /// cut off keeps it.
    func markProcessing(_ id: Int64, endedAt: Date? = nil) async throws {
        guard !isClosed else { throw MeetingsStoreError.closed }
        onAdmitted.withLock { $0 }?()
        do {
            try await database.write { db in
                try db.execute(
                    sql: "UPDATE meeting SET status = ?, ended_at = COALESCE(?, ended_at) WHERE id = ?",
                    arguments: [MeetingStatus.processing.rawValue, endedAt?.timeIntervalSince1970, id])
            }
        } catch {
            throw contentFree(error)
        }
    }

    /// The cut beginnings (rows with no length) of a sentence that was transcribed again and came to nothing of
    /// its own.
    func deleteCutShort(meetingID: Int64, channel: AudioChannel, startMs: Int, endMs: Int) throws {
        try write { db in
            try deleteCutRows(db, meetingID: meetingID, channel: channel, startMs: startMs, endMs: endMs)
        }
    }

    private func deleteCutRows(
        _ db: Database, meetingID: Int64, channel: AudioChannel, startMs: Int, endMs: Int
    ) throws {
        let cut = "meeting_id = ? AND channel = ? AND start_ms = end_ms AND start_ms >= ? AND start_ms < ?"
        let arguments: StatementArguments = [meetingID, channel.rawValue, startMs, endMs]
        // Most sentences were never cut: no row, no rebuild.
        let found = try Bool.fetchOne(
            db, sql: "SELECT EXISTS(SELECT 1 FROM meeting_segment WHERE \(cut))", arguments: arguments)
        guard found == true else { return }
        try queueSearchCleanup(in: db)
        try db.execute(sql: "DELETE FROM meeting_segment WHERE \(cut)", arguments: arguments)
    }

    func setNotes(_ id: Int64, markdown: String?, status: NotesStatus) throws {
        try write { db in
            try db.execute(
                sql: "UPDATE meeting SET notes_markdown = ?, notes_status = ? WHERE id = ?",
                arguments: [markdown, status.rawValue, id])
        }
    }

    /// Remembers that the recorder copied the consent sentence (only the time, never the text). The first copy
    /// is kept; a later one does not move it.
    func markConsentTextCopied(_ id: Int64, at date: Date) throws {
        try write { db in
            try db.execute(
                sql: "UPDATE meeting SET consent_text_copied_at = ? WHERE id = ? AND consent_text_copied_at IS NULL",
                arguments: [Int64(date.timeIntervalSince1970), id])
        }
    }

    /// Marks the meeting's audio as having a hole (`audio_gap = 1`). Never clears it.
    func setAudioGap(_ id: Int64) throws {
        try write { db in
            try db.execute(sql: "UPDATE meeting SET audio_gap = 1 WHERE id = ?", arguments: [id])
        }
    }

    func setAudioState(_ id: Int64, state: AudioState) throws {
        try write { db in
            try db.execute(sql: "UPDATE meeting SET audio_state = ? WHERE id = ?", arguments: [state.rawValue, id])
        }
    }

    /// Renames a speaker. The name is the user's from now on (`name_source = user`, `confirmed`, the suggestion
    /// cleared; a resolution never overwrites it). The notes of the meeting become `stale` when there are notes or
    /// they are being written for the first time (`running`, no text yet); the job then stores its text as `stale`.
    func renameSpeaker(_ id: Int64, label: String) throws {
        try write { try Self.renameSpeaker(id, label: label, in: $0) }
    }

    /// `renameSpeaker` inside the caller's transaction.
    static func renameSpeaker(_ id: Int64, label: String, in db: Database) throws {
        try db.execute(
            sql: """
                UPDATE meeting_speaker
                SET label = ?, name_source = 'user', name_status = 'confirmed', suggested_name = NULL
                WHERE id = ?
                """,
            arguments: [label, id])
        try db.execute(
            sql: """
                UPDATE meeting SET notes_status = 'stale'
                WHERE (notes_markdown IS NOT NULL OR notes_status = 'running')
                    AND id = (SELECT meeting_id FROM meeting_speaker WHERE id = ?)
                """,
            arguments: [id])
    }

    /// The owner's name changed (`plugins.meetings.selfName`): the notes of every meeting that shows it become
    /// `stale`, in one transaction. That is a diarized meeting with notes (or notes being written) whose
    /// `is_self` speaker still has the default label `SpeakerLabels.me`; any other meeting never used the name.
    func markNotesStaleForSelfName() throws {
        try write { db in
            try db.execute(
                sql: """
                    UPDATE meeting SET notes_status = 'stale'
                    WHERE (notes_markdown IS NOT NULL OR notes_status = 'running')
                        AND speaker_mode = ?
                        AND EXISTS (
                            SELECT 1 FROM meeting_speaker
                            WHERE meeting_speaker.meeting_id = meeting.id AND is_self = 1 AND label = ?)
                    """,
                arguments: [SpeakerMode.diarized.rawValue, SpeakerLabels.me])
        }
    }

    /// Deletes meetings; their speakers and segments go with them (`ON DELETE CASCADE`).
    func deleteMeetings(_ ids: [Int64]) throws {
        guard !ids.isEmpty else { return }
        try write { db in try deleteRows(ids, in: db) }
        pruneCaptureCounters()
    }

    func deleteAll(press: ActionPress) throws {
        try write { db in try deleteRows(try Int64.fetchAll(db, sql: "SELECT id FROM meeting"), in: db) }
        pruneCaptureCounters(dropDiscarded: true)
    }

    /// Deletes the meetings that started before `cutoff`, except those still being recorded or processed and
    /// those in `excluding` (being finished right now). Returns the `uuid`s of the deleted meetings (their
    /// spool folders).
    @discardableResult
    func applyRetention(cutoff: Date, excluding: Set<Int64> = []) throws -> [String] {
        defer { pruneCaptureCounters() }
        return try write { db in
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT id, uuid FROM meeting WHERE started_at < ? AND status NOT IN ('recording', 'processing')",
                arguments: [cutoff.timeIntervalSince1970]
            ).filter { !excluding.contains($0["id"] as Int64) }
            try deleteRows(rows.map { $0["id"] as Int64 }, in: db)
            return rows.map { $0["uuid"] as String }
        }
    }

    /// Marks the audio of these meetings as removed (their spool folders were deleted).
    func markAudioDeleted(uuids: [String]) throws {
        guard !uuids.isEmpty else { return }
        try write { db in
            for uuid in uuids {
                try db.execute(sql: "UPDATE meeting SET audio_state = 'deleted' WHERE uuid = ?", arguments: [uuid])
            }
        }
    }

    // MARK: Reading

    /// The `uuid`s of interrupted (`incomplete` or `failed`) meetings whose audio is still in the spool: the only
    /// spools that may age out.
    /// Meetings in `excluding` (being finished right now) are left out.
    func incompleteSpoolUUIDs(excluding: Set<Int64> = []) throws -> [String] {
        try read { db in
            try Row.fetchAll(
                db,
                sql: "SELECT id, uuid FROM meeting WHERE status IN ('incomplete', 'failed') AND audio_state = 'spool'"
            ).filter { !excluding.contains($0["id"] as Int64) }.map { $0["uuid"] as String }
        }
    }

    /// How many meetings a retention pass with `cutoff` would delete (the confirmation shows it).
    func expiredMeetingCount(cutoff: Date, excluding protected: Set<Int64> = []) throws -> Int {
        try read { db in
            try Row.fetchAll(
                db,
                sql: "SELECT id FROM meeting WHERE started_at < ? AND status NOT IN ('recording', 'processing')",
                arguments: [cutoff.timeIntervalSince1970]
            ).filter { !protected.contains($0["id"] as Int64) }.count
        }
    }

    /// The `uuid`s of `ready` meetings whose audio was kept (`audio_state = kept`), except those in `excluding`.
    func keptSpoolUUIDs(excluding: Set<Int64> = []) throws -> [String] {
        try read { db in
            try Row.fetchAll(db, sql: "SELECT id, uuid FROM meeting WHERE audio_state = 'kept'")
                .filter { !excluding.contains($0["id"] as Int64) }.map { $0["uuid"] as String }
        }
    }

    /// The kept audio that has aged out: meetings that ended (started, when no end time was written) before
    /// `cutoff`. Meetings in `excluding` are left out.
    func expiredKeptSpoolUUIDs(cutoff: Date, excluding: Set<Int64> = []) throws -> [String] {
        try read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT id, uuid FROM meeting
                    WHERE audio_state = 'kept' AND COALESCE(ended_at, started_at) < ?
                    """,
                arguments: [cutoff.timeIntervalSince1970]
            ).filter { !excluding.contains($0["id"] as Int64) }.map { $0["uuid"] as String }
        }
    }

    /// How many meetings still hold kept audio (the privacy section shows it).
    func keptAudioCount() throws -> Int {
        try read { db in
            try Int.fetchOne(db, sql: "SELECT count(*) FROM meeting WHERE audio_state = 'kept'") ?? 0
        }
    }

    func audioState(of id: Int64) throws -> AudioState? {
        try read { db in
            try String.fetchOne(db, sql: "SELECT audio_state FROM meeting WHERE id = ?", arguments: [id])
                .flatMap(AudioState.init(rawValue:))
        }
    }

    func meetingCount() throws -> Int {
        try read { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM meeting WHERE deleted_at IS NULL") ?? 0 }
    }

    func segmentCount(meetingID: Int64? = nil) throws -> Int {
        try read { db in
            if let meetingID {
                return try Int.fetchOne(
                    db, sql: "SELECT count(*) FROM meeting_segment WHERE meeting_id = ?", arguments: [meetingID]) ?? 0
            }
            return try Int.fetchOne(db, sql: "SELECT count(*) FROM meeting_segment") ?? 0
        }
    }

    func speakerCount(meetingID: Int64) throws -> Int {
        try read { db in
            try Int.fetchOne(
                db, sql: "SELECT count(*) FROM meeting_speaker WHERE meeting_id = ?", arguments: [meetingID]) ?? 0
        }
    }

    /// Ids of meetings, newest first.
    func meetingIDs() throws -> [Int64] {
        try read { db in
            try Int64.fetchAll(
                db, sql: "SELECT id FROM meeting WHERE deleted_at IS NULL ORDER BY started_at DESC, id DESC")
        }
    }

    func status(of id: Int64) throws -> MeetingStatus? {
        try read { db in
            try String.fetchOne(db, sql: "SELECT status FROM meeting WHERE id = ?", arguments: [id])
                .flatMap(MeetingStatus.init(rawValue:))
        }
    }

    func notesStatus(of id: Int64) throws -> NotesStatus? {
        try read { db in
            try String.fetchOne(db, sql: "SELECT notes_status FROM meeting WHERE id = ?", arguments: [id])
                .flatMap(NotesStatus.init(rawValue:))
        }
    }

    /// Ids of the segments that match: every typed word as a prefix, best rank first.
    func searchSegments(_ text: String, limit: Int) throws -> [Int64] {
        guard let pattern = FTS5Pattern(matchingAllPrefixesIn: FullTextFolding.fold(text)) else { return [] }
        return try read { db in
            try Int64.fetchAll(
                db,
                sql: """
                    SELECT meeting_fts.rowid FROM meeting_fts
                    JOIN meeting_segment AS segment ON segment.id = meeting_fts.rowid
                    JOIN meeting ON meeting.id = segment.meeting_id
                    WHERE meeting_fts MATCH ? AND meeting.deleted_at IS NULL ORDER BY rank LIMIT ?
                    """,
                arguments: [pattern, max(0, limit)])
        }
    }

    /// Ids of the meetings whose title or notes match: every typed word as a prefix, best rank first.
    func searchNotes(_ text: String, limit: Int) throws -> [Int64] {
        guard let pattern = FTS5Pattern(matchingAllPrefixesIn: FullTextFolding.fold(text)) else { return [] }
        return try read { db in
            try Int64.fetchAll(
                db,
                sql: """
                    SELECT meeting_notes_fts.rowid FROM meeting_notes_fts
                    JOIN meeting ON meeting.id = meeting_notes_fts.rowid
                    WHERE meeting_notes_fts MATCH ? AND meeting.deleted_at IS NULL ORDER BY rank LIMIT ?
                    """,
                arguments: [pattern, max(0, limit)])
        }
    }
}

/// The letters `unicode61 remove_diacritics 2` leaves alone because they do not decompose: they are replaced
/// by their plain letter before indexing (in SQL, by the frozen view and triggers of `v1-meetings`) and before searching (in Swift).
/// Everything else (ż, ó, ć, ę, ą, ś, ź, ń, accents) the tokenizer folds itself. The migration's SQL is a frozen
/// copy of `pairs`; changing `pairs` needs a new migration.
enum FullTextFolding {
    static let pairs: [(from: String, to: String)] = [
        ("ł", "l"), ("Ł", "L"), ("đ", "d"), ("Đ", "D"), ("ø", "o"), ("Ø", "O"),
    ]

    static func fold(_ text: String) -> String {
        pairs.reduce(text) { $0.replacingOccurrences(of: $1.from, with: $1.to) }
    }
}
