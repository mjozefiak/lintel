import GRDB
import Synchronization

/// Takes the words of deleted rows out of an FTS5 index.
///
/// Two tools, both on top of SQLite's `PRAGMA secure_delete`, which the stores set:
/// - the persistent option `secure-delete` of the index, for single changes;
/// - a `rebuild` after a permanent delete, because the option alone is not complete (and `optimize` is not enough).
///
/// The option also says whether the index waits for a rebuild: it is turned off in the transaction that deletes,
/// and back on only in the transaction that rebuilds. A rebuild that never ran is done at the next open.
///
/// Index names are code constants, never user data.
public enum FullTextErasure {
    /// Whether `index` has `secure-delete` on, so nothing waits for a rebuild.
    public static func isOn(_ db: Database, index: String) throws -> Bool {
        try option(db, index: index) == 1
    }

    /// Called inside a transaction that takes rows out of these indexes, before it does. `true` when an index now
    /// waits for a rebuild; one that never had the option is left to the next open.
    public static func markStale(_ db: Database, indexes: [String]) throws -> Bool {
        var waiting = false
        for index in indexes {
            guard let value = try option(db, index: index) else { continue }
            if value == 1 { try setSecureDelete(db, index: index, on: false) }
            waiting = true
        }
        return waiting
    }

    /// Rebuilds the indexes that `markStale` left waiting, inside the caller's transaction.
    public static func rebuildStale(_ db: Database, indexes: [String]) throws {
        for index in indexes where try option(db, index: index) == 0 {
            try rebuild(db, index: index)
        }
    }

    /// Run at every open: each index without the option (waiting, or never prepared) in its own transaction, so one
    /// that fails leaves the others done, stays as it was and is tried again at the next open. Returns SQLite's code
    /// of the first failure (it names no content), or `nil`.
    public static func prepare(_ queue: DatabaseQueue, indexes: [String]) -> Int32? {
        var failure: Int32?
        for index in indexes {
            do {
                try queue.write { db in
                    if try !isOn(db, index: index) { try rebuild(db, index: index) }
                }
            } catch {
                failure = failure ?? (error as? DatabaseError)?.extendedResultCode.rawValue ?? -1
            }
        }
        return failure
    }

    private static func rebuild(_ db: Database, index: String) throws {
        try setSecureDelete(db, index: index, on: true)
        try db.execute(sql: "INSERT INTO \(index)(\(index)) VALUES ('rebuild')")
    }

    /// A write transaction that a damaged search index does not stop: a delete or an edit that fails on it runs
    /// again after the indexes are rebuilt from the content. When the rebuild fails too, the first error is thrown.
    public static func write<T>(
        _ queue: DatabaseQueue, indexes: [String], _ updates: (Database) throws -> T
    ) throws -> T {
        do {
            return try queue.write(updates)
        } catch let damage as DatabaseError where damage.resultCode == .SQLITE_CORRUPT {
            do {
                try queue.write { db in
                    for index in indexes { try db.execute(sql: "INSERT INTO \(index)(\(index)) VALUES ('rebuild')") }
                }
            } catch {
                throw damage
            }
            return try queue.write(updates)
        }
    }

    private static func option(_ db: Database, index: String) throws -> Int? {
        try Int.fetchOne(db, sql: "SELECT v FROM \(index)_config WHERE k = 'secure-delete'")
    }

    private static func setSecureDelete(_ db: Database, index: String, on: Bool) throws {
        try db.execute(
            sql: "INSERT INTO \(index)(\(index), rank) VALUES ('secure-delete', ?)", arguments: [on ? 1 : 0])
    }
}

/// One rebuild after the last of a run of deletes, away from the caller's thread.
public final class DeferredRebuild: Sendable {
    public typealias Sleep = @Sendable (Duration) async throws -> Void

    /// How long after a delete the rebuild runs, and how often a postponed one is tried again.
    public static let delay: Duration = .seconds(5)

    private let task = Mutex<Task<Void, Never>?>(nil)
    private let sleep: Sleep

    public init(sleep: @escaping Sleep = { try await Task.sleep(for: $0) }) {
        self.sleep = sleep
    }

    /// Starts the delay over. `run` returns `false` when this is not the moment, and is then tried again.
    public func schedule(_ run: @escaping @Sendable () -> Bool) {
        let sleep = sleep
        task.withLock { current in
            current?.cancel()
            current = Task.detached(priority: .utility) {
                while !Task.isCancelled {
                    guard (try? await sleep(Self.delay)) != nil, !Task.isCancelled, !run() else { return }
                }
            }
        }
    }

    public func cancel() {
        task.withLock { current in
            current?.cancel()
            current = nil
        }
    }
}
