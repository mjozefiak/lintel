import Foundation
import GRDB
import LintelAudio
import LintelNotes

enum VoiceNoteState: String, Sendable {
    case recording
    /// The recording is saved; its words are not recognised yet.
    case waiting
    case ready
    case noWords = "no_words"
    /// Discarded, but it could not be removed yet: listed nowhere, never recovered, removed by the next pass.
    case discarded
}

enum VoiceAudioState: String, Sendable {
    case recording
    case kept
    case deleted
}

enum VoiceEndReason: String, Sendable {
    case stopped
    case limit
    case recovered
}

struct VoiceNoteRecord: Sendable, Equatable {
    var rowID: Int64
    var uuid: UUID
    var createdAt: Date
    var durationMs: Int
    var title: String?
    var state: VoiceNoteState
    var endReason: String?
    var language: String?
    var speechModel: String?
    var transcriptRevision: Int
    var autoArrange: Bool
    var audioState: VoiceAudioState
    var audioDeletedAt: Date?
}

struct StoredSentence: Sendable, Equatable {
    /// Never used again in this database.
    var id: Int64
    var sentence: NoteSentence
}

/// The loudness of the recording for the player, one byte per bucket. No row is a normal state (the app died
/// while recording): the player then draws a plain bar.
struct VoiceWaveform: Sendable, Equatable {
    static let format = 1
    static let bucketMs = 100

    var peaks: Data
    var format = VoiceWaveform.format
    var bucketMs = VoiceWaveform.bucketMs
}

/// The letters `remove_diacritics 2` leaves alone, folded as `note_fts` does.
enum VoiceFullText {
    static func fold(_ text: String) -> String {
        [("ł", "l"), ("Ł", "L"), ("đ", "d"), ("Đ", "D"), ("ø", "o"), ("Ø", "O")]
            .reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }

    /// Every word of the query as a prefix, all of them required; `nil` when there is no word to look for.
    static func match(_ query: String) -> String? {
        let words = fold(query).split { !$0.isLetter && !$0.isNumber }
        return words.isEmpty ? nil : words.map { "\"\($0)\"*" }.joined(separator: " ")
    }
}

extension VoiceNotesStore {
    static let batch = 500

    static func milliseconds(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }
    static func date(_ milliseconds: Int64) -> Date { Date(timeIntervalSince1970: Double(milliseconds) / 1000) }
    /// The stored form of a uuid, and the name of its audio folder.
    static func name(_ uuid: UUID) -> String { SpoolStorage.name(of: uuid) }

    // MARK: Recording

    /// The row of a recording, written BEFORE the first frame of audio, so a folder never exists without it.
    func beginRecording(_ uuid: UUID, createdAt: Date, autoArrange: Bool) throws {
        try write { db in
            try db.execute(
                sql: """
                    INSERT INTO voice_note (uuid, created_at, state, auto_arrange, audio_state)
                    VALUES (?, ?, 'recording', ?, 'recording')
                    """, arguments: [Self.name(uuid), Self.milliseconds(createdAt), autoArrange])
        }
    }

    /// Closes a recording that was running (ended normally or found after a crash): the audio is kept and the note
    /// waits for its words. Returns `false` when there is no such note or it is not recording.
    @discardableResult
    func endRecording(_ uuid: UUID, durationMs: Int, reason: VoiceEndReason) throws -> Bool {
        try write { db in
            try db.execute(
                sql: """
                    UPDATE voice_note SET
                        state = CASE WHEN state = 'recording' THEN 'waiting' ELSE state END,
                        audio_state = CASE WHEN audio_state = 'recording' THEN 'kept' ELSE audio_state END,
                        duration_ms = ?, end_reason = ?
                    WHERE uuid = ? AND (state = 'recording' OR audio_state = 'recording')
                    """, arguments: [max(0, durationMs), reason.rawValue, Self.name(uuid)])
            return db.changesCount > 0
        }
    }

    /// Ignored for a note that is gone or whose audio was deleted: a late write never brings a waveform back.
    @discardableResult
    func saveWaveform(_ waveform: VoiceWaveform, of uuid: UUID) throws -> Bool {
        try write { db in
            try db.execute(
                sql: """
                    INSERT OR REPLACE INTO voice_waveform (note_id, format, bucket_ms, peaks)
                    SELECT id, ?, ?, ? FROM voice_note WHERE uuid = ? AND audio_state != 'deleted'
                    """,
                arguments: [waveform.format, waveform.bucketMs, waveform.peaks, Self.name(uuid)])
            return db.changesCount > 0
        }
    }

    func waveform(of uuid: UUID) throws -> VoiceWaveform? {
        try read { db in
            try Row.fetchOne(
                db,
                sql: """
                    SELECT w.format, w.bucket_ms, w.peaks FROM voice_waveform w
                    JOIN voice_note n ON n.id = w.note_id WHERE n.uuid = ?
                    """, arguments: [Self.name(uuid)]
            ).map { VoiceWaveform(peaks: $0["peaks"], format: $0["format"], bucketMs: $0["bucket_ms"]) }
        }
    }

    // MARK: Words

    /// Adds one recognition of the whole note as a new revision; earlier sentences stay. A recognition with no
    /// words never replaces words that are there. Returns `false` for a note that is gone or still recording.
    @discardableResult
    func saveTranscript(
        _ sentences: [NoteSentence], of uuid: UUID, language: String?, speechModel: String?
    ) throws -> Bool {
        try write { db in
            guard
                let note = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT id, transcript_rev, title, title_by_user FROM voice_note
                        WHERE uuid = ? AND state NOT IN ('recording', 'discarded')
                        """, arguments: [Self.name(uuid)])
            else { return false }
            let id: Int64 = note["id"]
            let previous: Int = note["transcript_rev"]
            guard !sentences.isEmpty else {
                if previous == 0 {
                    try db.execute(
                        sql: "UPDATE voice_note SET state = 'no_words', language = ?, speech_model = ? WHERE id = ?",
                        arguments: [language, speechModel, id])
                }
                return true
            }
            let revision = previous + 1
            for (order, sentence) in sentences.enumerated() {
                try db.execute(
                    sql: """
                        INSERT INTO voice_sentence
                            (note_id, transcript_rev, ord, paragraph, start_ms, end_ms, text, words_json)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                        """,
                    arguments: [
                        id, revision, order, sentence.paragraph, sentence.startMs, sentence.endMs, sentence.text,
                        try Self.wordsJSON(sentence.words),
                    ])
            }
            let byUser: Bool = note["title_by_user"]
            let title: String? = byUser ? note["title"] : SpokenText.title(of: sentences)
            try db.execute(
                sql: """
                    UPDATE voice_note SET transcript_rev = ?, state = 'ready', language = ?, speech_model = ?,
                        title = ? WHERE id = ?
                    """, arguments: [revision, language, speechModel, title, id])
            try db.execute(sql: "DELETE FROM voice_fts WHERE rowid = ?", arguments: [id])
            try db.execute(
                sql: "INSERT INTO voice_fts (rowid, title, words, version) VALUES (?, ?, ?, '')",
                arguments: [
                    id, VoiceFullText.fold(title ?? ""),
                    VoiceFullText.fold(sentences.map(\.text).joined(separator: " ")),
                ])
            // An earlier revision had a search row: its words leave the index too.
            if previous > 0 { try Self.purgeSearchIndex(db) }
            return true
        }
    }

    /// The sentences of one revision, by default the current one.
    func sentences(of uuid: UUID, revision: Int? = nil) throws -> [StoredSentence] {
        try read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT s.id, s.paragraph, s.start_ms, s.end_ms, s.text, s.words_json FROM voice_sentence s
                    JOIN voice_note n ON n.id = s.note_id
                    WHERE n.uuid = ? AND s.transcript_rev = COALESCE(?, n.transcript_rev) ORDER BY s.ord
                    """, arguments: [Self.name(uuid), revision]
            ).map { row in
                StoredSentence(
                    id: row["id"],
                    sentence: NoteSentence(
                        text: row["text"], paragraph: row["paragraph"], startMs: row["start_ms"],
                        endMs: row["end_ms"], words: Self.words(row["words_json"])))
            }
        }
    }

    private struct StoredWord: Codable {
        var start: Int
        var end: Int
        var offset: Int
    }

    private static func wordsJSON(_ words: [WordTime]) throws -> String {
        let stored = words.map { StoredWord(start: $0.startMs, end: $0.endMs, offset: $0.offset) }
        return String(decoding: try JSONEncoder().encode(stored), as: UTF8.self)
    }

    private static func words(_ json: String) -> [WordTime] {
        let stored = (try? JSONDecoder().decode([StoredWord].self, from: Data(json.utf8))) ?? []
        return stored.map { WordTime(startMs: $0.start, endMs: $0.end, offset: $0.offset) }
    }

    // MARK: Reading notes

    private static let columns = """
        n.id, n.uuid, n.created_at, n.duration_ms, n.title, n.state, n.end_reason, n.language, n.speech_model,
        n.transcript_rev, n.auto_arrange, n.audio_state, n.audio_deleted_at
        """

    private static func record(_ row: Row) -> VoiceNoteRecord? {
        guard let uuid = UUID(uuidString: row["uuid"]) else { return nil }
        let deletedAt: Int64? = row["audio_deleted_at"]
        return VoiceNoteRecord(
            rowID: row["id"], uuid: uuid, createdAt: date(row["created_at"]), durationMs: row["duration_ms"],
            title: row["title"],
            // A state of a newer build reads as ready: the note is shown, nothing is done to it.
            state: VoiceNoteState(rawValue: row["state"]) ?? .ready, endReason: row["end_reason"],
            language: row["language"], speechModel: row["speech_model"], transcriptRevision: row["transcript_rev"],
            autoArrange: row["auto_arrange"], audioState: VoiceAudioState(rawValue: row["audio_state"]) ?? .kept,
            audioDeletedAt: deletedAt.map(date))
    }

    func note(_ uuid: UUID) throws -> VoiceNoteRecord? {
        try read { db in
            try Row.fetchOne(
                db, sql: "SELECT \(Self.columns) FROM voice_note n WHERE n.uuid = ?", arguments: [Self.name(uuid)]
            ).flatMap(Self.record)
        }
    }

    /// One page, newest first, with the number of all matching notes. `match` is an FTS query (`VoiceFullText`).
    func notes(match: String? = nil, after: (createdAt: Int64, rowID: Int64)? = nil, limit: Int) throws
        -> (notes: [VoiceNoteRecord], total: Int)
    {
        try read { db in
            // A discarded recording that still waits to be removed is not a note.
            var from = "FROM voice_note n WHERE n.state != 'discarded'"
            var arguments: [any DatabaseValueConvertible] = []
            if let match {
                from += " AND n.id IN (SELECT rowid FROM voice_fts WHERE voice_fts MATCH ?)"
                arguments.append(match)
            }
            let total = try Int.fetchOne(db, sql: "SELECT COUNT(*) \(from)", arguments: .init(arguments)) ?? 0
            if let after {
                from += " AND (n.created_at < ? OR (n.created_at = ? AND n.id < ?))"
                arguments += [after.createdAt, after.createdAt, after.rowID]
            }
            arguments.append(max(0, limit))
            let rows = try Row.fetchAll(
                db, sql: "SELECT \(Self.columns) \(from) ORDER BY n.created_at DESC, n.id DESC LIMIT ?",
                arguments: .init(arguments))
            return (rows.compactMap(Self.record), total)
        }
    }

    /// Notes whose recording never ended (the app died while it ran). A discarded one is never recovered.
    func interrupted() throws -> [UUID] {
        try uuids(where: "(state = 'recording' OR audio_state = 'recording') AND state != 'discarded'")
    }

    /// Discarded recordings that still wait to be removed.
    func discarded() throws -> [UUID] {
        try uuids(where: "state = 'discarded'")
    }

    /// Notes whose words are still to be recognised.
    func waitingForWords() throws -> [UUID] {
        try uuids(where: "state = 'waiting'")
    }

    private func uuids(where condition: String) throws -> [UUID] {
        try read { db in
            try String.fetchAll(db, sql: "SELECT uuid FROM voice_note WHERE \(condition) ORDER BY created_at, id")
                .compactMap { UUID(uuidString: $0) }
        }
    }
}
