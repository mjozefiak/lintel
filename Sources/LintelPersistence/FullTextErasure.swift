import GRDB

/// Takes the words of deleted rows out of an FTS5 index. By default FTS5 only marks them as deleted and keeps the
/// old entries until some later merge.
///
/// Two tools, both on top of SQLite's `PRAGMA secure_delete`, which the stores set:
/// - the persistent option `secure-delete` of the index, for single changes. It is only ever turned on together
///   with a `rebuild`, in one transaction, so "the option is on" also means "earlier leftovers are gone";
/// - a `rebuild` after a permanent delete. `optimize` is not enough (it does nothing to an index of one segment),
///   and the option alone can keep a word as the first word of an index page.
///
/// Index names are code constants, never user data.
public enum FullTextErasure {
    /// Whether `index` has `secure-delete` on.
    public static func isOn(_ db: Database, index: String) throws -> Bool {
        try Int.fetchOne(db, sql: "SELECT v FROM \(index)_config WHERE k = 'secure-delete'") == 1
    }

    /// Run at every open. An index without the option gets it and is rebuilt, once; each index in its own
    /// transaction, so one that fails leaves the others done, stays as it was and is tried again at the next open.
    /// Returns SQLite's code of the first failure (it names no content), or `nil`.
    public static func prepare(_ queue: DatabaseQueue, indexes: [String]) -> Int32? {
        var failure: Int32?
        for index in indexes {
            do {
                try queue.write { db in
                    guard try !isOn(db, index: index) else { return }
                    try setSecureDelete(db, index: index, on: true)
                    try rebuild(db, index: index)
                }
            } catch {
                failure = failure ?? (error as? DatabaseError)?.extendedResultCode.rawValue ?? -1
            }
        }
        return failure
    }

    /// Runs `body`, which takes rows out of these indexes, and then rebuilds them from the rows that are left.
    /// The option is off meanwhile, because cutting a whole library out row by row takes minutes. All of it is part
    /// of the caller's transaction: when anything throws, or the app dies, rows and option are as before.
    ///
    /// With `needed` false, outside a transaction, or for an index without the option, only `body` runs.
    public static func rebuilding<T>(
        _ db: Database, indexes: [String], when needed: Bool, _ body: () throws -> T
    ) throws -> T {
        let rebuilt = needed && db.isInsideTransaction ? indexes.filter { (try? isOn(db, index: $0)) == true } : []
        for index in rebuilt { try setSecureDelete(db, index: index, on: false) }
        let result = try body()
        for index in rebuilt {
            try rebuild(db, index: index)
            try setSecureDelete(db, index: index, on: true)
        }
        return result
    }

    private static func setSecureDelete(_ db: Database, index: String, on: Bool) throws {
        try db.execute(
            sql: "INSERT INTO \(index)(\(index), rank) VALUES ('secure-delete', ?)", arguments: [on ? 1 : 0])
    }

    private static func rebuild(_ db: Database, index: String) throws {
        try db.execute(sql: "INSERT INTO \(index)(\(index)) VALUES ('rebuild')")
    }
}
