import Foundation
import GRDB
import LintelPersistence
import Synchronization

/// How the text was produced.
enum FormatMode: String, Sendable, CaseIterable {
    case raw
    case clean
}

/// What became of the formatting: `none` in raw mode, `ok` for every chunk, `partial` when some chunks stayed
/// raw, `failed` when all did.
enum FormatStatus: String, Sendable {
    case none
    case ok
    case partial
    case failed
}

enum PasteResult: String, Sendable {
    case pasted
    case copied
    case failed
}

/// One finished dictation (spec: Data Model → `dictation_entry`).
struct DictationEntry: Sendable, Equatable, Identifiable {
    var id: Int64 = 0
    var createdAt: Date
    var durationMs: Int
    /// The transcript before formatting.
    var rawText: String
    /// The cleaned text; `nil` in raw mode, or when formatting failed for every chunk.
    var formattedText: String?
    var formatMode: FormatMode
    var formatStatus: FormatStatus
    /// For example `pl,en`.
    var detectedLanguages: String
    var speechModelID: String
    var formatterModel: String?
    var targetBundleID: String?
    var pasteResult: PasteResult
    /// When the entry moved to Recently deleted (`deleted_at`); `nil` for a live one. Only the rows read for
    /// Recently deleted carry it.
    var deletedAt: Date?

    /// What Return pastes: the cleaned text when there is one.
    var bestText: String { formattedText ?? rawText }
}

enum DictationStoreError: Error {
    /// The store was closed (the plugin deactivated) while background work still used it.
    case closed
}

/// The encrypted dictation history: `dictation.sqlite` (SQLCipher) in `Plugins/dictation/`, with an FTS5 index
/// over the raw and the formatted text kept in sync by triggers (spec: Data Model). GRDB serialises access,
/// so the store is safe to use from any task. The text never reaches a log.
final class DictationStore: Sendable {
    static let fileName = "dictation.sqlite"
    /// Dictated text is never edited, so the index does without `secure-delete`.
    static let search = FullTextErasure(
        indexes: ["dictation_fts": ["dictation_entry"]], secureDelete: false)

    private let database: DatabaseQueue
    private let lock = NSLock()
    private let closed = Mutex(false)
    /// The rebuild of the search index that follows deletes (`queueSearchCleanup`).
    let searchCleanup: DeferredRebuild
    /// A newer Lintel migrated this database: its index is left as it is.
    let isNewer: Bool

    init(database: DatabaseQueue, isNewer: Bool = false, searchCleanup: DeferredRebuild = DeferredRebuild()) {
        self.database = database
        self.isNewer = isNewer
        self.searchCleanup = searchCleanup
    }

    var closedFlag: Bool { closed.withLock { $0 } }

    func read<T>(_ value: (Database) throws -> T) throws -> T {
        try access { try $0.read(value) }
    }

    func write<T>(_ updates: (Database) throws -> T) throws -> T {
        try access { try Self.search.write($0, updates) }
    }

    func closeDatabase() throws {
        lock.lock()
        defer { lock.unlock() }
        guard !closedFlag else { return }
        closed.withLock { $0 = true }
        searchCleanup.cancel()
        try database.close()
    }

    func access<T>(_ body: (DatabaseQueue) throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        guard !closedFlag else { throw DictationStoreError.closed }
        searchCleanup.touch()
        return try body(database)
    }

    /// `dictation.sqlite`'s own migrator. Additive only, never edited once released
    /// (`BACKWARD_COMPATIBILITY.md` section 2).
    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1-history") { db in
            try db.execute(
                sql: """
                    CREATE TABLE dictation_entry (
                        id INTEGER PRIMARY KEY AUTOINCREMENT,
                        created_at DOUBLE NOT NULL,
                        duration_ms INTEGER NOT NULL DEFAULT 0,
                        raw_text TEXT NOT NULL,
                        formatted_text TEXT,
                        format_mode TEXT NOT NULL DEFAULT 'raw',
                        format_status TEXT NOT NULL DEFAULT 'none',
                        detected_languages TEXT NOT NULL DEFAULT '',
                        speech_model_id TEXT NOT NULL DEFAULT '',
                        formatter_model TEXT,
                        target_bundle_id TEXT,
                        paste_result TEXT NOT NULL DEFAULT 'pasted'
                    );
                    CREATE INDEX dictation_entry_on_created_at ON dictation_entry(created_at);
                    """
            )
            try db.create(virtualTable: "dictation_fts", using: FTS5()) { table in
                table.synchronize(withTable: "dictation_entry")
                table.tokenizer = .unicode61()
                table.column("raw_text")
                table.column("formatted_text")
            }
        }
        // Recently deleted (notes explorer spec, Data Model): `deleted_at` is Unix seconds in whole microseconds,
        // NULL = live. A trashed entry keeps its row and its full-text entry until the purge; every read the user
        // sees filters it out. Registered after every migration already released, never between them.
        migrator.registerMigration("v2-trash") { db in
            try db.execute(
                sql: """
                    ALTER TABLE dictation_entry ADD COLUMN deleted_at REAL;
                    CREATE INDEX dictation_entry_deleted ON dictation_entry(deleted_at) WHERE deleted_at IS NOT NULL;
                    """
            )
        }
        return migrator
    }
}
