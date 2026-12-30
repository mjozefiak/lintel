import Foundation
import GRDB
import LintelCore
import LintelPersistence

extension DictationStore {
    /// Opens (or creates) the encrypted database in `directory`.
    static func open(
        in directory: URL, keys: MasterKeys, fileManager: FileManager = .default,
        searchCleanup: DeferredRebuild = DeferredRebuild()
    ) throws -> DictationStore {
        try fileManager.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let queue = try DatabaseFactory.openQueue(
            at: directory.appending(path: fileName), key: keys.database, migrator: migrator, fileManager: fileManager)
        // Deleted rows are overwritten instead of lingering in free pages.
        try queue.writeWithoutTransaction { db in try db.execute(sql: "PRAGMA secure_delete = ON") }
        let newer = try queue.read { db in try migrator.hasBeenSuperseded(db) }
        let store = DictationStore(database: queue, isNewer: newer, searchCleanup: searchCleanup)
        // A rebuild an earlier start left waiting, or the first one: after the first read, not before it.
        if (try? queue.read { try !search.isClean($0) }) ?? true {
            searchCleanup.scheduleAfterOpen { [weak store] in store?.finishSearchCleanup() }
        }
        return store
    }

    var isClosed: Bool { closedFlag }

    func close() throws {
        try closeDatabase()
    }

    // MARK: Writing

    @discardableResult
    func insert(_ entry: DictationEntry) throws -> Int64 {
        try write { db in
            try db.execute(
                sql: """
                    INSERT INTO dictation_entry (created_at, duration_ms, raw_text, formatted_text, format_mode,
                        format_status, detected_languages, speech_model_id, formatter_model, target_bundle_id,
                        paste_result)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    entry.createdAt.timeIntervalSince1970, entry.durationMs, entry.rawText, entry.formattedText,
                    entry.formatMode.rawValue, entry.formatStatus.rawValue, entry.detectedLanguages,
                    entry.speechModelID, entry.formatterModel, entry.targetBundleID, entry.pasteResult.rawValue,
                ])
            return db.lastInsertedRowID
        }
    }

    func delete(_ ids: [Int64]) throws {
        guard !ids.isEmpty else { return }
        try write { db in
            try queueSearchCleanup(in: db)
            for id in ids {
                try db.execute(sql: "DELETE FROM dictation_entry WHERE id = ?", arguments: [id])
            }
        }
    }

    func deleteAll() throws {
        try write { db in
            try db.execute(sql: "DELETE FROM dictation_entry")
            try Self.search.rebuild(db)
        }
    }

    /// Called inside every transaction that deletes entries one by one, before it does: the search index is marked
    /// in that transaction and rebuilt later (`DeferredRebuild`), or else after the next open.
    func queueSearchCleanup(in db: Database) throws {
        try searchCleanup.queue(in: db, Self.search) { [weak self] in self?.finishSearchCleanup() }
    }

    /// Rebuilds the search index when it waits for it. Returns SQLite's code when that failed; it stays marked.
    @discardableResult
    func finishSearchCleanup() -> Int32? {
        guard !isNewer else { return nil }
        // Closed meanwhile: the next open does it.
        return (try? access { Self.search.prepare($0) }) ?? nil
    }

    /// Deletes entries older than `cutoff` (live and trashed alike, at once) and every live entry beyond the
    /// `maximumCount` newest: an entry in Recently deleted does not count toward the maximum. Returns how many.
    @discardableResult
    func applyRetention(cutoff: Date, maximumCount: Int) throws -> Int {
        let ids = try read { db -> [Int64] in
            let old = try Int64.fetchAll(
                db, sql: "SELECT id FROM dictation_entry WHERE created_at < ?",
                arguments: [cutoff.timeIntervalSince1970])
            let surplus = try Int64.fetchAll(
                db,
                sql: """
                    SELECT id FROM dictation_entry WHERE deleted_at IS NULL
                    ORDER BY created_at DESC, id DESC LIMIT -1 OFFSET ?
                    """,
                arguments: [max(0, maximumCount)])
            return Array(Set(old).union(surplus))
        }
        try delete(ids)
        return ids.count
    }

    /// How many entries `applyRetention(cutoff:maximumCount:)` and `purgeTrashed(olderThan: purgeCutoff)` would delete
    /// together. Reads no text.
    func dueCount(cutoff: Date, maximumCount: Int, purgeCutoff: Date) throws -> Int {
        try read { db in
            try Int.fetchOne(
                db,
                sql: """
                    SELECT count(*) FROM dictation_entry
                    WHERE created_at < :cutoff OR (deleted_at IS NOT NULL AND deleted_at < :purge)
                        OR id IN (SELECT id FROM dictation_entry WHERE deleted_at IS NULL
                            ORDER BY created_at DESC, id DESC LIMIT -1 OFFSET :maximum)
                    """,
                arguments: [
                    "cutoff": cutoff.timeIntervalSince1970, "purge": purgeCutoff.timeIntervalSince1970,
                    "maximum": max(0, maximumCount),
                ]) ?? 0
        }
    }

    /// How many entries of the history itself `applyRetention(cutoff:maximumCount:)` would delete: nothing in
    /// Recently deleted is counted. Reads no text.
    func liveDueCount(cutoff: Date, maximumCount: Int) throws -> Int {
        try read { db in
            try Int.fetchOne(
                db,
                sql: """
                    SELECT count(*) FROM dictation_entry
                    WHERE deleted_at IS NULL AND (created_at < :cutoff
                        OR id IN (SELECT id FROM dictation_entry WHERE deleted_at IS NULL
                            ORDER BY created_at DESC, id DESC LIMIT -1 OFFSET :maximum))
                    """,
                arguments: ["cutoff": cutoff.timeIntervalSince1970, "maximum": max(0, maximumCount)]) ?? 0
        }
    }

    func vacuum() throws {
        try access { try $0.vacuum() }
    }

    // MARK: Reading

    /// Every row, the ones in Recently deleted included (Clear History removes them too); `liveCount` is the
    /// ones the history shows.
    func count() throws -> Int {
        try read { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM dictation_entry") ?? 0 }
    }

    /// Newest first, optionally only entries with (`formatted`) or without (`raw`) a cleaned text.
    func recent(limit: Int, filter: HistoryFilter? = nil) throws -> [DictationEntry] {
        try read { db in
            var sql = "SELECT * FROM dictation_entry WHERE deleted_at IS NULL"
            if let clause = filter?.clause { sql += " AND " + clause }
            sql += " ORDER BY created_at DESC, id DESC LIMIT ?"
            return try Row.fetchAll(db, sql: sql, arguments: [max(0, limit)]).compactMap(Self.entry)
        }
    }

    /// Full-text matches on the raw and the formatted text: every typed word as a prefix, best rank first.
    func search(_ text: String, limit: Int, filter: HistoryFilter? = nil) throws -> [DictationEntry] {
        guard let pattern = FTS5Pattern(matchingAllPrefixesIn: text) else { return [] }
        return try read { db in
            var sql = """
                SELECT dictation_entry.* FROM dictation_entry
                JOIN dictation_fts ON dictation_fts.rowid = dictation_entry.id
                WHERE dictation_fts MATCH ? AND dictation_entry.deleted_at IS NULL
                """
            if let clause = filter?.clause { sql += " AND dictation_entry." + clause }
            sql += " ORDER BY dictation_fts.rank LIMIT ?"
            return try Row.fetchAll(db, sql: sql, arguments: [pattern, max(0, limit)]).compactMap(Self.entry)
        }
    }

    /// Where a page of `noteEntries` starts: after the entry with this time and id (newest first).
    struct NotePosition: Sendable, Equatable {
        var createdAt: Double
        var id: Int64
    }

    /// Newest first, optionally only entries whose raw or cleaned text matches `text` (every word a prefix),
    /// optionally only those after `after`. A text without a searchable word finds nothing.
    func noteEntries(matching text: String?, after: NotePosition?, limit: Int) throws -> [DictationEntry] {
        guard let (clause, arguments) = noteConditions(matching: text, after: after) else { return [] }
        return try read { db in
            var all = arguments
            all += [max(0, limit)]
            return try Row.fetchAll(
                db, sql: "SELECT * FROM dictation_entry \(clause) ORDER BY created_at DESC, id DESC LIMIT ?",
                arguments: all
            ).compactMap(Self.entry)
        }
    }

    func noteCount(matching text: String?) throws -> Int {
        guard let (clause, arguments) = noteConditions(matching: text, after: nil) else { return 0 }
        return try read { db in
            try Int.fetchOne(db, sql: "SELECT count(*) FROM dictation_entry \(clause)", arguments: arguments) ?? 0
        }
    }

    private func noteConditions(matching text: String?, after: NotePosition?) -> (String, StatementArguments)? {
        var conditions = ["deleted_at IS NULL"]
        var arguments = StatementArguments()
        if let after {
            conditions.append("(created_at < ? OR (created_at = ? AND id < ?))")
            arguments += [after.createdAt, after.createdAt, after.id]
        }
        if let text {
            guard let pattern = FTS5Pattern(matchingAllPrefixesIn: text) else { return nil }
            conditions.append("id IN (SELECT rowid FROM dictation_fts WHERE dictation_fts MATCH ?)")
            arguments += [pattern]
        }
        return ("WHERE " + conditions.joined(separator: " AND "), arguments)
    }

    /// The entries with these ids, the ones in Recently deleted included (what `exists` asks for: a trashed entry
    /// is not gone).
    func entries(ids: [Int64]) throws -> [DictationEntry] {
        guard !ids.isEmpty else { return [] }
        let marks = ids.map { _ in "?" }.joined(separator: ", ")
        return try read { db in
            try Row.fetchAll(
                db, sql: "SELECT * FROM dictation_entry WHERE id IN (\(marks))", arguments: StatementArguments(ids)
            ).compactMap(Self.entry)
        }
    }

    /// One entry; one in Recently deleted only with `includingTrashed` (the note source's `content` and `delete`).
    func entry(_ id: Int64, includingTrashed: Bool = false) throws -> DictationEntry? {
        let live = includingTrashed ? "" : " AND deleted_at IS NULL"
        return try read { db in
            try Row.fetchOne(
                db, sql: "SELECT * FROM dictation_entry WHERE id = ?" + live, arguments: [id]
            ).flatMap(Self.entry)
        }
    }

    static func entry(_ row: Row) -> DictationEntry? {
        guard let id: Int64 = row["id"], let created: Double = row["created_at"], let raw: String = row["raw_text"]
        else { return nil }
        return DictationEntry(
            id: id, createdAt: Date(timeIntervalSince1970: created), durationMs: row["duration_ms"] ?? 0,
            rawText: raw, formattedText: row["formatted_text"],
            formatMode: FormatMode(rawValue: row["format_mode"] ?? "") ?? .raw,
            formatStatus: FormatStatus(rawValue: row["format_status"] ?? "") ?? .none,
            detectedLanguages: row["detected_languages"] ?? "", speechModelID: row["speech_model_id"] ?? "",
            formatterModel: row["formatter_model"], targetBundleID: row["target_bundle_id"],
            pasteResult: PasteResult(rawValue: row["paste_result"] ?? "") ?? .pasted,
            deletedAt: (row["deleted_at"] as Double?).map(TrashStamp.date(column:)))
    }
}

/// The history list's filters (Command-1 to Command-3).
enum HistoryFilter: String, Sendable, CaseIterable {
    case all
    case formatted
    case raw

    /// The SQL condition, or `nil` for everything.
    var clause: String? {
        switch self {
        case .all: nil
        case .formatted: "formatted_text IS NOT NULL"
        case .raw: "formatted_text IS NULL"
        }
    }
}
