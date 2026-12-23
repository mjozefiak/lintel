import Foundation
import GRDB
import Testing

@testable import LintelPersistence

// An external-content index like the real ones. Made-up words only.

private let secret = "Zqkwarantannax"
/// As the index may store it: lower case, possibly without a shared prefix.
private let needle = Data("kwarantannax".utf8)

private func holdsSecret(_ db: Database) throws -> Bool {
    try ["t_fts_data", "t_fts_idx"].contains { table in
        try Row.fetchAll(db, sql: "SELECT * FROM \(table)").contains { row in
            row.databaseValues.contains { value in
                switch value.storage {
                case .blob(let data): data.range(of: needle) != nil
                case .string(let text): Data(text.lowercased().utf8).range(of: needle) != nil
                default: false
                }
            }
        }
    }
}

private var migrator: DatabaseMigrator {
    var migrator = DatabaseMigrator()
    migrator.registerMigration("v1") { db in
        try db.execute(
            sql: """
                CREATE TABLE t (id INTEGER PRIMARY KEY, body TEXT NOT NULL);
                CREATE VIRTUAL TABLE t_fts USING fts5(body, content='t', content_rowid='id');
                CREATE TRIGGER t_ai AFTER INSERT ON t BEGIN
                    INSERT INTO t_fts(rowid, body) VALUES (new.id, new.body);
                END;
                CREATE TRIGGER t_ad AFTER DELETE ON t BEGIN
                    INSERT INTO t_fts(t_fts, rowid, body) VALUES ('delete', old.id, old.body);
                END;
                """)
    }
    return migrator
}

private struct Fixture {
    let directory: URL
    let url: URL
    let queue: DatabaseQueue

    /// 400 rows of made-up words, the first of which holds the secret one.
    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "lintel-fts-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appending(path: "plain.sqlite")
        queue = try DatabaseFactory.openQueue(at: url, key: nil, migrator: migrator)
        try queue.writeWithoutTransaction { try $0.execute(sql: "PRAGMA secure_delete = ON") }
        try queue.write { db in
            try db.execute(sql: "INSERT INTO t (id, body) VALUES (1, ?)", arguments: ["\(secret) i reszta"])
            for row in 2...400 {
                try db.execute(
                    sql: "INSERT INTO t (id, body) VALUES (?, ?)",
                    // Random hex, so the index is large enough not to fit back into the pages it frees.
                    arguments: [row, "\(UUID().uuidString) \(UUID().uuidString) budzet harmonogram"])
            }
        }
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }

    func fileHoldsSecret() throws -> Bool { try Data(contentsOf: url).range(of: needle) != nil }

    /// As the stores do it: marked and deleted in one transaction, rebuilt later.
    func delete(_ ids: [Int]) throws {
        try queue.write { db in
            _ = try FullTextErasure.markStale(db, indexes: ["t_fts"])
            for id in ids { try db.execute(sql: "DELETE FROM t WHERE id = ?", arguments: [id]) }
        }
    }

    func rebuild() throws {
        try queue.write { try FullTextErasure.rebuildStale($0, indexes: ["t_fts"]) }
    }
}

private struct Stop: Error {}

@Suite struct FullTextErasureTests {
    @Test func aPlainDeleteKeepsTheWordAndPreparingTakesItOutOfTheFile() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.queue.write { try $0.execute(sql: "DELETE FROM t WHERE id = 1") }
        #expect(try fixture.queue.read(holdsSecret), "precondition: FTS5 keeps the words of deleted rows")
        #expect(try fixture.fileHoldsSecret())

        #expect(FullTextErasure.prepare(fixture.queue, indexes: ["t_fts"]) == nil)
        #expect(try fixture.queue.read { try FullTextErasure.isOn($0, index: "t_fts") })
        #expect(try fixture.queue.read(holdsSecret) == false)
        #expect(try fixture.fileHoldsSecret() == false)
    }

    @Test func aDeleteFollowedByTheRebuildLeavesNothingInTheFile() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        #expect(FullTextErasure.prepare(fixture.queue, indexes: ["t_fts"]) == nil)
        try fixture.delete([1, 2, 3])
        #expect(try fixture.queue.read { try FullTextErasure.isOn($0, index: "t_fts") } == false)
        try fixture.rebuild()
        #expect(try fixture.fileHoldsSecret() == false)
        #expect(try fixture.queue.read { try FullTextErasure.isOn($0, index: "t_fts") })
        #expect(
            try fixture.queue.read {
                try Int.fetchOne($0, sql: "SELECT count(*) FROM t_fts WHERE t_fts MATCH 'budzet'")
            } == 397)
    }

    @Test func aPreparationThatRunsOutOfSpaceChangesNothingAndRunsAgain() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.queue.write { try $0.execute(sql: "DELETE FROM t WHERE id = 1") }
        // No page may be added, so the rebuild stops half way, after the option was already set.
        try fixture.queue.writeWithoutTransaction { db in
            try db.execute(sql: "VACUUM")
            let pages = try Int.fetchOne(db, sql: "PRAGMA page_count") ?? 0
            try db.execute(sql: "PRAGMA max_page_count = \(pages)")
        }
        try fixture.queue.write { db in
            try db.execute(sql: "INSERT INTO t_fts(t_fts, rank) VALUES ('pgsz', 64)")
        }
        #expect(FullTextErasure.prepare(fixture.queue, indexes: ["t_fts"]) == ResultCode.SQLITE_FULL.rawValue)
        #expect(try fixture.queue.read { try FullTextErasure.isOn($0, index: "t_fts") } == false)
        #expect(try fixture.queue.read(holdsSecret))

        try fixture.queue.writeWithoutTransaction { try $0.execute(sql: "PRAGMA max_page_count = 1000000") }
        #expect(FullTextErasure.prepare(fixture.queue, indexes: ["t_fts"]) == nil)
        #expect(try fixture.queue.read(holdsSecret) == false)
    }

    @Test func aDeleteThatFailsKeepsRowsAndOption() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        #expect(FullTextErasure.prepare(fixture.queue, indexes: ["t_fts"]) == nil)
        #expect(throws: Stop.self) {
            try fixture.queue.write { db in
                #expect(try FullTextErasure.markStale(db, indexes: ["t_fts"]))
                try db.execute(sql: "DELETE FROM t")
                throw Stop()
            }
        }
        #expect(try fixture.queue.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM t") } == 400)
        #expect(try fixture.queue.read { try FullTextErasure.isOn($0, index: "t_fts") })
        // The option is back for real: a plain delete takes the word out.
        try fixture.queue.write { try $0.execute(sql: "DELETE FROM t WHERE id = 1") }
        #expect(try fixture.queue.read(holdsSecret) == false)
    }

    @Test func aCrashInTheMiddleOfADeleteLeavesTheDatabaseAsItWas() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        #expect(FullTextErasure.prepare(fixture.queue, indexes: ["t_fts"]) == nil)
        let copy = fixture.directory.appending(path: "crashed.sqlite")
        try fixture.queue.write { db in
            // A cache this small writes pages out before the commit, so the copy needs the journal.
            try db.execute(sql: "PRAGMA cache_size = 5")
            _ = try FullTextErasure.markStale(db, indexes: ["t_fts"])
            try db.execute(sql: "DELETE FROM t")
            try FileManager.default.copyItem(at: fixture.url, to: copy)
            try FileManager.default.copyItem(atPath: fixture.url.path + "-journal", toPath: copy.path + "-journal")
        }
        let crashed = try DatabaseFactory.openQueue(at: copy, key: nil, migrator: migrator)
        #expect(try crashed.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM t") } == 400)
        #expect(try crashed.read { try FullTextErasure.isOn($0, index: "t_fts") })
        #expect(
            try crashed.read {
                try Int.fetchOne($0, sql: "SELECT count(*) FROM t_fts WHERE t_fts MATCH ?", arguments: [secret])
            } == 1)
    }

    @Test func aRebuildThatNeverRanIsDoneByTheNextPreparation() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        #expect(FullTextErasure.prepare(fixture.queue, indexes: ["t_fts"]) == nil)
        try fixture.delete([1])
        #expect(FullTextErasure.prepare(fixture.queue, indexes: ["t_fts"]) == nil)
        #expect(try fixture.fileHoldsSecret() == false)
        #expect(try fixture.queue.read { try FullTextErasure.isOn($0, index: "t_fts") })
    }

    @Test func nothingIsRewrittenForAnUnpreparedOrAnUntouchedIndex() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        func options() throws -> Int? {
            try fixture.queue.read {
                try Int.fetchOne($0, sql: "SELECT count(*) FROM t_fts_config WHERE k = 'secure-delete'")
            }
        }
        func dump() throws -> [Data] {
            try fixture.queue.read { try Data.fetchAll($0, sql: "SELECT block FROM t_fts_data ORDER BY id") }
        }
        #expect(try fixture.queue.write { try FullTextErasure.markStale($0, indexes: ["t_fts"]) } == false)
        #expect(try options() == 0)
        #expect(FullTextErasure.prepare(fixture.queue, indexes: ["t_fts"]) == nil)
        try fixture.queue.write { try $0.execute(sql: "DELETE FROM t WHERE id = 2") }
        let before = try dump()
        try fixture.rebuild()
        #expect(FullTextErasure.prepare(fixture.queue, indexes: ["t_fts"]) == nil)
        #expect(try dump() == before)
    }
}
