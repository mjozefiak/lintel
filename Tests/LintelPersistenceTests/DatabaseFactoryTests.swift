import Foundation
import GRDB
import Testing

@testable import LintelPersistence

@Suite(.timeLimit(.minutes(1))) struct DatabaseFactoryTests {
    private var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in try db.execute(sql: "CREATE TABLE t (id INTEGER PRIMARY KEY)") }
        return migrator
    }

    /// Two copies of the app open the same file, and only one can write at a time. The other one waits its turn
    /// (without `busyMode` its write fails at once, and the row is lost).
    @Test func aWriteWaitsForTheOtherCopyOfTheApp() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "shared.sqlite")
        let first = try DatabaseFactory.openQueue(at: url, key: nil, migrator: migrator)
        let second = try DatabaseFactory.openQueue(at: url, key: nil, migrator: migrator)
        let locked = DispatchSemaphore(value: 0)
        let aboutToWrite = DispatchSemaphore(value: 0)

        // Threads of their own: nothing here may block the cooperative pool.
        async let long: Void = onAThread {
            try first.write { db in
                try db.execute(sql: "INSERT INTO t VALUES (1)")
                locked.signal()
                aboutToWrite.wait()
                // The lock is held while the other write tries to get it.
                Thread.sleep(forTimeInterval: 0.3)
            }
        }
        async let short: Void = onAThread {
            locked.wait()
            aboutToWrite.signal()
            try second.write { db in try db.execute(sql: "INSERT INTO t VALUES (2)") }
        }
        _ = try await (long, short)

        let rows = try await first.read { db in try Int.fetchAll(db, sql: "SELECT id FROM t ORDER BY id") }
        #expect(rows == [1, 2])
    }

    #if DEBUG
    /// The tests' sync switch adds a pragma of its own to every connection. The wait for the other copy stays.
    @Test func aWriteStillWaitsWithTheDiskSyncOff() async throws {
        DatabaseFactory.skipDiskSyncForTests()
        try await aWriteWaitsForTheOtherCopyOfTheApp()
    }
    #endif

    /// The wait covers the longest transaction, a rebuild of a big search index.
    @Test func everyConnectionWaitsTheWholeTimeout() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let queue = try DatabaseFactory.openQueue(
            at: directory.appending(path: "a.sqlite"), key: nil, migrator: migrator)
        let milliseconds = try queue.read { db in try Int.fetchOne(db, sql: "PRAGMA busy_timeout") }
        #expect(milliseconds == Int(DatabaseFactory.busyTimeout * 1000))
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "lintel-factory-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func onAThread(_ work: @escaping @Sendable () throws -> Void) async throws {
        try await withCheckedThrowingContinuation { continuation in
            Thread.detachNewThread { continuation.resume(with: Result(catching: work)) }
        }
    }
}
