import Foundation
import GRDB
import LintelPersistence
import Synchronization

/// The encrypted store of voice notes: `voicenotes.sqlite` (SQLCipher, 0600) in `Plugins/voicenotes/` (spec
/// `2026-12-23-voice-notes`, "Data Model"). GRDB serialises access. Words, titles and template text never reach a log.
///
/// A database written by a newer Lintel is read-only: every write refuses, and with it every file deletion that
/// would follow from one.
final class VoiceNotesStore: Sendable {
    static let fileName = "voicenotes.sqlite"

    private let database: DatabaseQueue
    /// Accesses and the close run on it, in order (as in `MeetingsStore`).
    private let gate = DispatchQueue(label: "com.lintelapp.voicenotes.store")
    private let closed = Mutex(false)
    /// Tests only: runs between the closed check and the access.
    let onAdmitted = Mutex<(@Sendable () -> Void)?>(nil)
    let hasNewerSchema: Bool

    private init(database: DatabaseQueue, hasNewerSchema: Bool) {
        self.database = database
        self.hasNewerSchema = hasNewerSchema
    }

    /// Opens (or creates) the database in `directory` (mode 0700).
    static func open(in directory: URL, key: DatabaseKey, fileManager: FileManager = .default) throws
        -> VoiceNotesStore
    {
        try fileManager.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let queue = try DatabaseFactory.openQueue(
            at: directory.appending(path: fileName), key: key, migrator: migrator, fileManager: fileManager)
        do {
            // Removed words are overwritten instead of lingering in free pages.
            try queue.writeWithoutTransaction { db in try db.execute(sql: "PRAGMA secure_delete = ON") }
            let applied = try queue.read { db in try migrator.appliedIdentifiers(db) }
            return VoiceNotesStore(database: queue, hasNewerSchema: !applied.isSubset(of: Set(migrator.migrations)))
        } catch {
            try? queue.close()
            throw error
        }
    }

    func read<T>(_ value: (Database) throws -> T) throws -> T {
        try access { try database.read(value) }
    }

    /// One transaction. Refused for a database of a newer Lintel.
    func write<T>(_ updates: (Database) throws -> T) throws -> T {
        if hasNewerSchema { throw VoiceNotesError.newerSchema }
        return try access { try database.write(updates) }
    }

    func close() throws {
        closed.withLock { $0 = true }
        try gate.sync { try database.close() }
    }

    private func access<T>(_ body: () throws -> T) throws -> T {
        try gate.sync {
            guard !closed.withLock({ $0 }) else { throw VoiceNotesError.closed }
            onAdmitted.withLock { $0 }?()
            return try body()
        }
    }
}

/// Why the store cannot be used. Codes only, never content.
enum VoiceNotesError: Error, Equatable {
    /// The plugin is switched off.
    case closed
    /// Nothing has been recorded yet, so there is no database to ask.
    case noLibrary
    /// The key is definitely gone. Only a new recording archives the database and starts over.
    case keyMissing
    /// The Keychain is locked, refused or failed. Nothing was changed.
    case keyUnavailable(KeyStoreError)
    case newerSchema
    /// The audio folder could not be deleted: nothing records it as deleted.
    case audioNotDeleted
}
