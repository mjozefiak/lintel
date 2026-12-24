import GRDB
import Synchronization

/// Takes the words of deleted rows out of the FTS5 indexes of one database.
///
/// A permanent delete is followed by a `rebuild` of the index from the rows that are left (`optimize` is not
/// enough, and neither is FTS5's `secure-delete` alone). A mark of our own in `<index>_config`, which FTS5 and older
/// builds ignore, says whether the index waits for one: it is cleared in the transaction that deletes and set in the
/// one that rebuilds, so a rebuild that never ran is done at the next open. The first rebuild also leaves a trigger
/// in the database that clears the mark on a delete, so it is cleared when an older build deletes too. The stores
/// also set SQLite's `PRAGMA secure_delete`.
///
/// Index and table names are code constants, never user data.
public struct FullTextErasure: Sendable {
    public let indexes: [String]
    /// The tables each index takes its rows from.
    private let tables: [String: [String]]
    /// Keeps the FTS5 option `secure-delete` on between rebuilds, for text that is edited. It makes every update of
    /// a row far slower, so indexes whose text is never edited do without.
    private let secureDelete: Bool

    public init(indexes: KeyValuePairs<String, [String]>, secureDelete: Bool) {
        self.indexes = indexes.map(\.key)
        tables = Dictionary(uniqueKeysWithValues: indexes.map { ($0.key, $0.value) })
        self.secureDelete = secureDelete
    }

    /// Whether every index has been rebuilt since the last delete.
    public func isClean(_ db: Database) throws -> Bool {
        try indexes.allSatisfy { try mark(db, index: $0) == 1 }
    }

    /// Called inside a transaction that takes rows out of these indexes, before it does. `true` when an index now
    /// waits for a rebuild; one that was never prepared is left to the next open.
    public func markStale(_ db: Database) throws -> Bool {
        var waiting = false
        for index in indexes {
            guard let value = try mark(db, index: index) else { continue }
            if value == 1 { try setMark(db, index: index, clean: false) }
            // Without the option a delete of many rows is fast; the rebuild turns it on again. Also when the mark
            // was already cleared, which the trigger does without touching the option.
            if secureDelete { try setSecureDelete(db, index: index, on: false) }
            waiting = true
        }
        return waiting
    }

    /// Rebuilds every index now, inside the caller's transaction.
    public func rebuild(_ db: Database) throws {
        for index in indexes { try rebuild(db, index: index) }
    }

    /// Rebuilds every index that waits or was never prepared, each in its own transaction, so one that fails leaves
    /// the others done, stays as it was and is tried again. The mark is set only in the transaction that rebuilds,
    /// so a delete that comes later leaves a new one. Returns SQLite's code of the first failure (it names no
    /// content), or `nil`.
    public func prepare(_ queue: DatabaseQueue) -> Int32? {
        var failure: Int32?
        for index in indexes {
            do {
                try queue.write { db in
                    if try mark(db, index: index) != 1 { try rebuild(db, index: index) }
                }
            } catch {
                failure = failure ?? (error as? DatabaseError)?.extendedResultCode.rawValue ?? -1
            }
        }
        return failure
    }

    /// A write transaction that a damaged search index does not stop: a delete or an edit that fails on it runs
    /// again after the indexes are rebuilt from the content. When the rebuild fails too, the first error is thrown.
    public func write<T>(_ queue: DatabaseQueue, _ updates: (Database) throws -> T) throws -> T {
        do {
            return try queue.write(updates)
        } catch let damage as DatabaseError where damage.resultCode == .SQLITE_CORRUPT {
            do {
                try queue.write { db in try rebuild(db) }
            } catch {
                throw damage
            }
            return try queue.write(updates)
        }
    }

    private func rebuild(_ db: Database, index: String) throws {
        // The rebuild first: on a damaged index nothing else of FTS5 may work before it.
        try db.execute(sql: "INSERT INTO \(index)(\(index)) VALUES ('rebuild')")
        if secureDelete { try setSecureDelete(db, index: index, on: true) }
        try setMark(db, index: index, clean: true)
        for table in tables[index] ?? [] { try markOnDelete(db, index: index, table: table) }
    }

    /// An older build deletes without clearing the mark; the database does it for that build.
    private func markOnDelete(_ db: Database, index: String, table: String) throws {
        try db.execute(
            sql: """
                CREATE TRIGGER IF NOT EXISTS lintel_\(index)_\(table)_waits AFTER DELETE ON \(table) BEGIN
                    UPDATE \(index)_config SET v = 0 WHERE k = 'lintel-rebuilt' AND v != 0;
                END
                """)
    }

    private func mark(_ db: Database, index: String) throws -> Int? {
        try Int.fetchOne(db, sql: "SELECT v FROM \(index)_config WHERE k = 'lintel-rebuilt'")
    }

    private func setMark(_ db: Database, index: String, clean: Bool) throws {
        try db.execute(
            sql: "REPLACE INTO \(index)_config(k, v) VALUES ('lintel-rebuilt', ?)", arguments: [clean ? 1 : 0])
    }

    private func setSecureDelete(_ db: Database, index: String, on: Bool) throws {
        try db.execute(
            sql: "INSERT INTO \(index)(\(index), rank) VALUES ('secure-delete', ?)", arguments: [on ? 1 : 0])
    }
}

/// What a search index rebuild gives way to outside its own database: a recording, a dictation, a meeting being
/// processed, the app quitting. The app shell sets it once.
public final class RebuildGate: Sendable {
    public typealias Busy = @Sendable () async -> Bool

    public static let shared = RebuildGate()

    private let state = Mutex<(busy: Busy, closed: Bool)>(({ false }, false))

    public init() {}

    public func follow(_ busy: @escaping Busy) {
        state.withLock { $0.busy = busy }
    }

    /// The app is quitting: no rebuild starts from now on.
    public func close() {
        state.withLock { $0.closed = true }
    }

    public func isBusy() async -> Bool {
        let (busy, closed) = state.withLock { $0 }
        if closed { return true }
        return await busy()
    }
}

/// The rebuild that follows deletes, off the caller's thread and out of the user's way: it waits until the database
/// has had no read or write for `quiet`, at most `longest`; after an open that found one due it starts right after
/// the first read. It never starts while the gate is busy. What is left waiting is marked in the database, so a
/// rebuild that never ran is done after the next open.
public final class DeferredRebuild: Sendable {
    public typealias Sleep = @Sendable (Duration) async throws -> Void
    public typealias Now = @Sendable () -> ContinuousClock.Instant
    /// Rebuilds what is due; returns SQLite's code when it failed.
    public typealias Run = @Sendable () -> Int32?

    public static let quiet: Duration = .seconds(30)
    public static let longest: Duration = .seconds(3600)
    /// How soon after the gate is free, or after the first read, the rebuild starts.
    public static let recheck: Duration = .seconds(1)

    private struct State {
        var task: Task<Void, Never>?
        var lastAccess: ContinuousClock.Instant
        var waitingSince: ContinuousClock.Instant?
        var afterOpen = false
        var hasRead = false
        var requests = 0
    }

    private let state: Mutex<State>
    private let isBusy: RebuildGate.Busy
    private let sleep: Sleep
    private let now: Now
    private let report: @Sendable (Int32) -> Void

    public init(
        isBusy: @escaping RebuildGate.Busy = { await RebuildGate.shared.isBusy() },
        sleep: @escaping Sleep = { try await Task.sleep(for: $0) },
        now: @escaping Now = { ContinuousClock.now },
        report: @escaping @Sendable (Int32) -> Void = { _ in }
    ) {
        self.isBusy = isBusy
        self.sleep = sleep
        self.now = now
        self.report = report
        state = Mutex(State(lastAccess: now()))
    }

    /// Whether a rebuild is still to run.
    public var isWaiting: Bool { state.withLock { $0.task != nil } }

    /// Every read and write of the database calls this.
    public func touch() {
        let time = now()
        state.withLock {
            $0.lastAccess = time
            $0.hasRead = true
        }
    }

    /// Called inside a transaction that deletes, before it does: marks the indexes in that transaction and, once it
    /// commits, asks for the rebuild.
    public func queue(in db: Database, _ search: FullTextErasure, run: @escaping Run) throws {
        guard try search.markStale(db) else { return }
        db.afterNextTransaction { [self] _ in schedule(run) }
    }

    /// Runs `run` once the database is quiet.
    public func schedule(_ run: @escaping Run) {
        start(run, afterOpen: false)
    }

    /// For an open that found a rebuild due: runs `run` right after the first read, without waiting for quiet.
    public func scheduleAfterOpen(_ run: @escaping Run) {
        start(run, afterOpen: true)
    }

    public func cancel() {
        state.withLock {
            $0.task?.cancel()
            $0.task = nil
            $0.waitingSince = nil
        }
    }

    private func start(_ run: @escaping Run, afterOpen: Bool) {
        let time = now()
        state.withLock { state in
            state.requests += 1
            state.waitingSince = state.waitingSince ?? time
            if afterOpen {
                state.afterOpen = true
                state.hasRead = false
            }
            guard state.task == nil else { return }
            state.task = Task.detached(priority: .utility) { [self] in await wait(then: run) }
        }
    }

    /// How long to sleep before looking again, or `nil` to run now.
    private func pause(busy: Bool) -> Duration? {
        let time = now()
        return state.withLock { state in
            if busy { return Self.recheck }
            if state.afterOpen && state.hasRead { return nil }
            let quietLeft = Self.quiet - state.lastAccess.duration(to: time)
            let longestLeft = Self.longest - (state.waitingSince ?? time).duration(to: time)
            if quietLeft <= .zero || longestLeft <= .zero { return nil }
            return state.afterOpen ? Self.recheck : min(quietLeft, longestLeft)
        }
    }

    private func wait(then run: Run) async {
        while !Task.isCancelled {
            if let pause = pause(busy: await isBusy()) {
                guard (try? await sleep(pause)) != nil else { return }
                continue
            }
            guard !Task.isCancelled else { return }
            let seen = state.withLock { $0.requests }
            if let failure = run() { report(failure) }
            let time = now()
            let done = state.withLock { state in
                // Cancelled: the state belongs to whoever cancelled, or to a newer task.
                if Task.isCancelled { return true }
                state.afterOpen = false
                // A delete that came while it ran starts a new wait.
                if state.requests != seen {
                    state.waitingSince = time
                    return false
                }
                state.task = nil
                state.waitingSince = nil
                return true
            }
            if done { return }
        }
    }
}
