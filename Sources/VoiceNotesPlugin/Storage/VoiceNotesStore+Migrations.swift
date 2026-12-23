import GRDB

extension VoiceNotesStore {
    /// `voicenotes.sqlite`'s own migrator. Additive only: once `v1-voicenotes` has merged, a schema change is a new
    /// migration.
    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1-voicenotes") { db in try createV1(db) }
        return migrator
    }

    /// Times are milliseconds (`*_at` since 1970, `*_ms` from the start of the recording). `state`, `end_reason`
    /// and `kind` have no CHECK, so a later build can add a value without rebuilding a table.
    private static func createV1(_ db: Database) throws {
        try db.execute(
            sql: """
                CREATE TABLE voice_note (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    uuid TEXT NOT NULL UNIQUE,
                    created_at INTEGER NOT NULL,
                    duration_ms INTEGER NOT NULL DEFAULT 0,
                    title TEXT,
                    title_by_user INTEGER NOT NULL DEFAULT 0,
                    state TEXT NOT NULL,
                    end_reason TEXT,
                    language TEXT,
                    speech_model TEXT,
                    transcript_rev INTEGER NOT NULL DEFAULT 0,
                    auto_arrange INTEGER NOT NULL DEFAULT 0,
                    audio_state TEXT NOT NULL CHECK (audio_state IN ('recording', 'kept', 'deleted')),
                    audio_deleted_at INTEGER
                );
                CREATE INDEX voice_note_on_created_at ON voice_note(created_at, id);
                CREATE TABLE voice_sentence (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    note_id INTEGER NOT NULL REFERENCES voice_note(id) ON DELETE CASCADE,
                    transcript_rev INTEGER NOT NULL,
                    ord INTEGER NOT NULL,
                    paragraph INTEGER NOT NULL,
                    start_ms INTEGER NOT NULL,
                    end_ms INTEGER NOT NULL,
                    text TEXT NOT NULL,
                    words_json TEXT NOT NULL,
                    UNIQUE (note_id, transcript_rev, ord)
                );
                CREATE TABLE voice_version (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    note_id INTEGER NOT NULL REFERENCES voice_note(id) ON DELETE CASCADE,
                    template_json TEXT,
                    markdown TEXT NOT NULL,
                    points_json TEXT NOT NULL,
                    omitted_json TEXT NOT NULL,
                    transcript_rev INTEGER NOT NULL,
                    provider TEXT NOT NULL,
                    model TEXT,
                    prompt_version TEXT NOT NULL,
                    created_at INTEGER NOT NULL
                );
                CREATE INDEX voice_version_on_note_id ON voice_version(note_id);
                CREATE TABLE voice_job (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    note_id INTEGER NOT NULL REFERENCES voice_note(id) ON DELETE CASCADE,
                    kind TEXT NOT NULL,
                    template_json TEXT,
                    consent_revision INTEGER,
                    attempts INTEGER NOT NULL DEFAULT 0,
                    last_code TEXT,
                    created_at INTEGER NOT NULL
                );
                CREATE INDEX voice_job_on_note_id ON voice_job(note_id);
                CREATE TABLE voice_removed (
                    uuid TEXT PRIMARY KEY,
                    removed_at INTEGER NOT NULL
                );
                CREATE TABLE voice_waveform (
                    note_id INTEGER PRIMARY KEY REFERENCES voice_note(id) ON DELETE CASCADE,
                    format INTEGER NOT NULL,
                    bucket_ms INTEGER NOT NULL,
                    peaks BLOB NOT NULL
                );
                CREATE VIRTUAL TABLE voice_fts USING fts5(
                    title, words, version, tokenize='unicode61 remove_diacritics 2');
                CREATE TRIGGER voice_fts_note_ad AFTER DELETE ON voice_note BEGIN
                    DELETE FROM voice_fts WHERE rowid = old.id;
                END;
                CREATE TRIGGER voice_waveform_audio_gone AFTER UPDATE OF audio_state ON voice_note
                WHEN new.audio_state = 'deleted' BEGIN
                    DELETE FROM voice_waveform WHERE note_id = new.id;
                END;
                """
        )
    }
}
