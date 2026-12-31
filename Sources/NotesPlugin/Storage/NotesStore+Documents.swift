import Foundation
import GRDB
import LintelCore
import LintelKit
import LintelPersistence

/// A new document (a manual note, or an overlaid layer of a recorded note) with its first revision.
struct NewNoteDocument: Sendable {
    var key: NoteKey
    var layer: String
    var kind: NoteKind
    var sourcePluginID: PluginID
    var titleOverride: String?
    var sourceState: NoteSourceState?
    var sourceStartedAtMs: Int64?
    var sourceVersionSeen: String?
    var author: String
    var body: String
    var summary: String?
    var blocksJSON: String?
    var metaJSON: String?
    var now: Date
}

/// A revision appended to an existing document.
struct NewNoteRevision: Sendable {
    var docID: Int64
    var author: String
    var state: NoteRevisionState
    var body: String
    var summary: String?
    var blocksJSON: String?
    var metaJSON: String?
    var now: Date
    /// For an `applied` revision: the head the writer saw; the head moves only when it is still this one.
    var expectedHeadID: Int64?
    /// Set in the same transaction (a reconciliation): the source layer version this revision was made against.
    var sourceVersionSeen: String?
}

extension NotesStore {
    /// The manual-note plugin id (`source_plugin_id` of a manual note).
    static let manualPluginID = PluginID(rawValue: "notes")

    /// The one layer of a manual note.
    static let manualLayer = "body"
    /// A title is a line of at most this many characters.
    static let titleLimit = 200

    /// A manual note (step 4.4): key `notes:<uuid>`, layer `body`, kind manual, no title, an empty body written by
    /// `human`. The key is new for every note and never reused (spec "Data Model", Identity).
    @discardableResult
    func createManualNote(id: UUID = UUID(), body: String = "", now: Date) throws -> NoteKey {
        let key = NoteKey(pluginID: Self.manualPluginID, id: id.uuidString.lowercased())
        try insertDocument(Self.manualDocument(key: key, body: body, title: nil, now: now))
        return key
    }

    /// The one document of a manual note. A text it starts with ("Make note" from a dictation, My notes of a recording
    /// that was thrown away) is written by `human`: it is the user's own, copied once, with no link to where it came
    /// from.
    static func manualDocument(key: NoteKey, body: String, title: String?, now: Date) -> NewNoteDocument {
        let blocks =
            body.isEmpty
            ? StoredBlocks(blocks: []).json
            : BlockAttribution().stored(body: body, author: NoteAuthor.human.rawValue, previous: []).json
        return NewNoteDocument(
            key: key, layer: manualLayer, kind: .manual, sourcePluginID: manualPluginID, titleOverride: title,
            sourceState: nil, sourceStartedAtMs: nil, sourceVersionSeen: nil, author: NoteAuthor.human.rawValue,
            body: body, summary: nil, blocksJSON: blocks, metaJSON: nil, now: now)
    }

    /// `title_override` of a manual note (the only kind that has one): one line without control or bidirectional
    /// characters, at most `titleLimit` characters; empty clears it. The full-text index follows in the same
    /// statement (trigger `note_fts_doc_au`). Returns whether a manual note was updated.
    @discardableResult
    func setTitleOverride(key: NoteKey, title: String?, now: Date) throws -> Bool {
        let clean = Self.cleanTitle(title)
        return try write { db in
            try db.execute(
                sql: """
                    UPDATE note_doc SET title_override = ?, updated_at = ?
                    WHERE key = ? AND layer = ? AND source_plugin_id = ?
                    """,
                arguments: [
                    clean, now.timeIntervalSince1970, key.rawValue, Self.manualLayer, Self.manualPluginID.rawValue,
                ])
            return db.changesCount > 0
        }
    }

    /// A title as it is stored: its lines joined, bidi and control characters stripped, trimmed, cut at the limit;
    /// `nil` when nothing is left.
    static func cleanTitle(_ title: String?) -> String? {
        guard let title else { return nil }
        let oneLine = title.components(separatedBy: .newlines).filter { !$0.isEmpty }.joined(separator: " ")
            .replacingOccurrences(of: "\t", with: " ")
        let clean = MarkdownText.strippingBidiAndControls(oneLine).trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty else { return nil }
        return String(clean.prefix(titleLimit))
    }

    /// Inserts the document and its first revision, and points the head at it, in one transaction.
    @discardableResult
    func insertDocument(_ document: NewNoteDocument) throws -> (docID: Int64, revisionID: Int64) {
        try write { db in try Self.insertDocument(document, in: db) }
    }

    static func insertDocument(_ document: NewNoteDocument, in db: Database) throws -> (
        docID: Int64, revisionID: Int64
    ) {
        try db.execute(
            sql: """
                INSERT INTO note_doc (key, layer, kind, source_plugin_id, title_override, head_revision_id,
                    created_at, updated_at, source_state, source_started_at_ms, source_version_seen)
                VALUES (?, ?, ?, ?, ?, 0, ?, ?, ?, ?, ?)
                """,
            arguments: [
                document.key.rawValue, document.layer, document.kind.rawValue, document.sourcePluginID.rawValue,
                document.titleOverride, document.now.timeIntervalSince1970, document.now.timeIntervalSince1970,
                document.sourceState?.rawValue, document.sourceStartedAtMs, document.sourceVersionSeen,
            ])
        let docID = db.lastInsertedRowID
        try db.execute(
            sql: """
                INSERT INTO note_revision (doc_id, seq, author, state, created_at, summary, body_markdown,
                    blocks_json, meta_json)
                VALUES (?, 1, ?, 'applied', ?, ?, ?, ?, ?)
                """,
            arguments: [
                docID, document.author, document.now.timeIntervalSince1970, document.summary, document.body,
                document.blocksJSON, document.metaJSON,
            ])
        let revisionID = db.lastInsertedRowID
        try db.execute(
            sql: "UPDATE note_doc SET head_revision_id = ? WHERE id = ?", arguments: [revisionID, docID])
        return (docID, revisionID)
    }

    /// Appends a revision. An `applied` one moves the head with compare-and-set, in the same transaction; when
    /// the head is no longer `expectedHeadID` nothing is written and `casConflict` is thrown. A `proposed` or
    /// `discarded` one never moves the head.
    @discardableResult
    func appendRevision(_ revision: NewNoteRevision) throws -> Int64 {
        try write { db in try Self.appendRevision(revision, in: db) }
    }

    static func appendRevision(_ revision: NewNoteRevision, in db: Database) throws -> Int64 {
        let seq =
            try Int.fetchOne(
                db, sql: "SELECT COALESCE(MAX(seq), 0) + 1 FROM note_revision WHERE doc_id = ?",
                arguments: [revision.docID]) ?? 1
        try db.execute(
            sql: """
                INSERT INTO note_revision (doc_id, seq, author, state, created_at, summary, body_markdown,
                    blocks_json, meta_json)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
            arguments: [
                revision.docID, seq, revision.author, revision.state.rawValue,
                revision.now.timeIntervalSince1970, revision.summary, revision.body, revision.blocksJSON,
                revision.metaJSON,
            ])
        let id = db.lastInsertedRowID
        if revision.state == .applied {
            try db.execute(
                sql: """
                    UPDATE note_doc SET head_revision_id = ?, updated_at = ?
                    WHERE id = ? AND head_revision_id = ?
                    """,
                arguments: [id, revision.now.timeIntervalSince1970, revision.docID, revision.expectedHeadID])
            if db.changesCount != 1 { throw NotesError.casConflict }
        }
        if let seen = revision.sourceVersionSeen {
            try db.execute(
                sql: "UPDATE note_doc SET source_version_seen = ? WHERE id = ?", arguments: [seen, revision.docID])
        }
        return id
    }

    /// The permanent delete of these documents inside a write transaction (their revisions and comments go with
    /// them).
    func deleteRows(_ ids: [Int64], in db: Database) throws {
        guard !ids.isEmpty else { return }
        try queueSearchCleanup(in: db)
        for id in ids { try db.execute(sql: "DELETE FROM note_doc WHERE id = ?", arguments: [id]) }
    }

    /// Called inside every transaction that permanently deletes documents or revisions, or takes documents out of
    /// the search index in number, before it does: the index is marked in that transaction and rebuilt later
    /// (`DeferredRebuild`), or else after the next open.
    func queueSearchCleanup(in db: Database) throws {
        try searchCleanup.queue(in: db, Self.search) { [weak self] in self?.finishSearchCleanup() }
    }

    /// Rebuilds the search index when it waits for it. Returns SQLite's code when that failed; it stays marked.
    /// A newer or read-only database is left as it is.
    @discardableResult
    func finishSearchCleanup() -> Int32? {
        guard blockedReason == nil else { return nil }
        // Closed meanwhile: the next open does it.
        return (try? writeMaintenanceQueue { Self.search.prepare($0) }) ?? nil
    }

    func deleteDocument(_ id: Int64) throws {
        try writeMaintenance { db in try deleteRows([id], in: db) }
    }

    /// Deletes every live overlay of a recorded note (after the source deleted it). Detached rows stay.
    @discardableResult
    func deleteLiveOverlays(of key: NoteKey) throws -> Int {
        try writeMaintenance { db in
            let ids = try Int64.fetchAll(
                db, sql: "SELECT id FROM note_doc WHERE key = ? AND source_state IS NOT 'detached'",
                arguments: [key.rawValue])
            try deleteRows(ids, in: db)
            return ids.count
        }
    }

    /// Moves every live row of the key to `detached` in ONE transaction together with `alongside` (the re-key
    /// of an open document, the pending-write bookkeeping): when that throws, nothing is detached. Rows that carry a
    /// Recently deleted mark are deleted instead (never a kept copy) and are not counted.
    @discardableResult
    func detach(_ key: NoteKey, alongside: (Database) throws -> Void = { _ in }) throws -> Int {
        try writeMaintenance { db in
            _ = try deleteMarkedOverlays(of: key, in: db)
            try db.execute(
                sql: """
                    UPDATE note_doc SET source_state = 'detached'
                    WHERE key = ? AND source_plugin_id != 'notes' AND source_state IS NOT 'detached'
                    """,
                arguments: [key.rawValue])
            let changed = db.changesCount
            try alongside(db)
            return changed
        }
    }

    /// The persistent rule: a `detached` row that is not kept (`keptSQL`), and not open in the registry
    /// (`openDocIDs`), is deleted. Returns how many were deleted.
    @discardableResult
    func deleteUnkeptDetached(excluding openDocIDs: Set<Int64> = []) throws -> Int {
        try writeMaintenance { db in
            let ids = try Int64.fetchAll(
                db,
                sql: """
                    SELECT d.id FROM note_doc d WHERE d.source_state = 'detached' AND NOT \(Self.keptSQL)
                    """
            ).filter { !openDocIDs.contains($0) }
            try deleteRows(ids, in: db)
            return ids.count
        }
    }

    /// User writing (an applied or `proposed` `human` revision (a proposal is text kept after a compare-and-set
    /// loss, never discarded), or an applied `agent` revision with `comment_ids`, one definition), a comment of the
    /// user's (resolved ones too) or an open comment: the overlay is never deleted with its source. A malformed
    /// `meta_json` counts as no `comment_ids` (`json_valid` guards `json_extract`, so one bad row cannot make a
    /// listing throw).
    static let keptSQL = """
        (EXISTS (SELECT 1 FROM note_revision r WHERE r.doc_id = d.id
                    AND ((r.state = 'applied' AND r.author = 'human')
                        OR (r.state = 'proposed' AND r.author = 'human')
                        OR (r.state = 'applied' AND r.author = 'agent' AND CASE WHEN json_valid(r.meta_json)
                                THEN json_extract(r.meta_json, '$.comment_ids') END IS NOT NULL)))
            OR EXISTS (SELECT 1 FROM note_comment c WHERE c.doc_id = d.id
                        AND (c.author = 'human' OR c.status = 'open')))
        """
}

// MARK: - Overlay rows

extension NotesStore {
    private static let overlayColumns = """
        d.id, d.key, d.layer, d.kind, d.source_plugin_id, d.title_override, d.source_started_at_ms, d.created_at,
        d.updated_at, \(keptSQL) AS kept
        """

    private func overlayRecords(_ db: Database, where condition: String, arguments: StatementArguments)
        throws -> [OverlayRecord]
    {
        let rows = try Row.fetchAll(
            db,
            sql: "SELECT \(Self.overlayColumns) FROM note_doc d WHERE \(condition) ORDER BY d.id",
            arguments: arguments)
        return rows.compactMap { row -> OverlayRecord? in
            let rawKey: String = row["key"]
            guard let key = NoteKey(rawValue: rawKey) else { return nil }
            return OverlayRecord(
                docID: row["id"], key: key, layer: row["layer"], kind: NoteKind(rawValue: row["kind"]),
                sourcePluginID: PluginID(rawValue: row["source_plugin_id"]), title: row["title_override"],
                startedAtMs: row["source_started_at_ms"],
                createdAt: Date(timeIntervalSince1970: row["created_at"]),
                updatedAt: Date(timeIntervalSince1970: row["updated_at"]), isKept: row["kept"])
        }
    }

    /// Live (not detached) overlays of recorded notes with these keys, also when the trash sweep marked them: the
    /// owner listed the key, so it decides; a stale mark is cleared by the next sweep, and the user's text is shown
    /// meanwhile instead of the source's.
    func liveOverlays(for keys: [NoteKey]) throws -> [OverlayRecord] {
        guard !keys.isEmpty else { return [] }
        return try read { db in
            var result: [OverlayRecord] = []
            for chunk in stride(from: 0, to: keys.count, by: 500) {
                let part = keys[chunk..<min(chunk + 500, keys.count)].map(\.rawValue)
                let marks = databaseQuestionMarks(count: part.count)
                result += try overlayRecords(
                    db,
                    where: "d.key IN (\(marks)) AND d.source_plugin_id != 'notes' AND d.source_state IS NOT 'detached'",
                    arguments: StatementArguments(part))
            }
            return result
        }
    }

    /// Manual notes that are not in Recently deleted.
    func manualOverlays() throws -> [OverlayRecord] {
        try read { db in
            try overlayRecords(db, where: "d.source_plugin_id = 'notes' AND d.deleted_at IS NULL", arguments: [])
        }
    }

    func detachedOverlays() throws -> [OverlayRecord] {
        try read { db in try overlayRecords(db, where: "d.source_state = 'detached'", arguments: []) }
    }

    /// Live, kept overlays of recorded notes whose plugin is not in `excluding`; an overlay whose owner put the
    /// note in Recently deleted is not one of them.
    func keptOverlays(excludingPlugins excluding: Set<PluginID>) throws -> [OverlayRecord] {
        try read { db in
            try overlayRecords(
                db,
                where: """
                    d.source_plugin_id != 'notes' AND d.source_state IS NOT 'detached' AND d.deleted_at IS NULL
                    AND \(Self.keptSQL)
                    """,
                arguments: []
            ).filter { !excluding.contains($0.sourcePluginID) }
        }
    }

    /// Every key with a live overlay of a recorded note, marked ones included (the sweep clears or deletes them).
    func liveOverlayKeys() throws -> [NoteKey] {
        try read { db in
            try String.fetchAll(
                db,
                sql: """
                    SELECT DISTINCT key FROM note_doc
                    WHERE source_plugin_id != 'notes' AND source_state IS NOT 'detached' ORDER BY key
                    """
            ).compactMap { NoteKey(rawValue: $0) }
        }
    }
}

extension NoteKey {
    /// A key read back from the database; `nil` for anything that is not `<plugin id>:<id>`.
    init?(rawValue raw: String) {
        guard let separator = raw.firstIndex(of: ":"), separator != raw.startIndex,
            raw.index(after: separator) != raw.endIndex
        else { return nil }
        self.init(
            pluginID: PluginID(rawValue: String(raw[..<separator])),
            id: String(raw[raw.index(after: separator)...]))
    }
}
