import Foundation
import GRDB
import Testing

@testable import LintelPersistence

// An external-content index like the real ones. Made-up words only.

private let secret = "Zqkwarantannax"
/// As the index may store it: lower case, possibly without a shared prefix.
private let needle = Data("kwarantannax".utf8)
/// As for an index whose text is edited, and for one whose text never is.
private let search = FullTextErasure(indexes: ["t_fts": ["t"]], secureDelete: true)
private let unedited = FullTextErasure(indexes: ["t_fts": ["t"]], secureDelete: false)

private func option(_ db: Database) throws -> Int? {
    try Int.fetchOne(db, sql: "SELECT v FROM t_fts_config WHERE k = 'secure-delete'")
}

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
            _ = try search.markStale(db)
            for id in ids { try db.execute(sql: "DELETE FROM t WHERE id = ?", arguments: [id]) }
        }
    }

    func rebuild() throws {
        #expect(search.prepare(queue) == nil)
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

        #expect(search.prepare(fixture.queue) == nil)
        #expect(try fixture.queue.read { try search.isClean($0) })
        #expect(try fixture.queue.read(holdsSecret) == false)
        #expect(try fixture.fileHoldsSecret() == false)
    }

    @Test func aDeleteFollowedByTheRebuildLeavesNothingInTheFile() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        #expect(search.prepare(fixture.queue) == nil)
        try fixture.delete([1, 2, 3])
        #expect(try fixture.queue.read { try search.isClean($0) } == false)
        try fixture.rebuild()
        #expect(try fixture.fileHoldsSecret() == false)
        #expect(try fixture.queue.read { try search.isClean($0) })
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
        #expect(search.prepare(fixture.queue) == ResultCode.SQLITE_FULL.rawValue)
        #expect(try fixture.queue.read { try search.isClean($0) } == false)
        #expect(try fixture.queue.read(holdsSecret))

        try fixture.queue.writeWithoutTransaction { try $0.execute(sql: "PRAGMA max_page_count = 1000000") }
        #expect(search.prepare(fixture.queue) == nil)
        #expect(try fixture.queue.read(holdsSecret) == false)
    }

    @Test func aDeleteThatFailsKeepsRowsAndOption() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        #expect(search.prepare(fixture.queue) == nil)
        #expect(throws: Stop.self) {
            try fixture.queue.write { db in
                #expect(try search.markStale(db))
                try db.execute(sql: "DELETE FROM t")
                throw Stop()
            }
        }
        #expect(try fixture.queue.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM t") } == 400)
        #expect(try fixture.queue.read { try search.isClean($0) })
        // The option is back for real: a plain delete takes the word out.
        try fixture.queue.write { try $0.execute(sql: "DELETE FROM t WHERE id = 1") }
        #expect(try fixture.queue.read(holdsSecret) == false)
    }

    @Test func aCrashInTheMiddleOfADeleteLeavesTheDatabaseAsItWas() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        #expect(search.prepare(fixture.queue) == nil)
        let copy = fixture.directory.appending(path: "crashed.sqlite")
        try fixture.queue.write { db in
            // A cache this small writes pages out before the commit, so the copy needs the journal.
            try db.execute(sql: "PRAGMA cache_size = 5")
            _ = try search.markStale(db)
            try db.execute(sql: "DELETE FROM t")
            try FileManager.default.copyItem(at: fixture.url, to: copy)
            try FileManager.default.copyItem(atPath: fixture.url.path + "-journal", toPath: copy.path + "-journal")
        }
        let crashed = try DatabaseFactory.openQueue(at: copy, key: nil, migrator: migrator)
        #expect(try crashed.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM t") } == 400)
        #expect(try crashed.read { try search.isClean($0) })
        #expect(
            try crashed.read {
                try Int.fetchOne($0, sql: "SELECT count(*) FROM t_fts WHERE t_fts MATCH ?", arguments: [secret])
            } == 1)
    }

    @Test func aRebuildThatNeverRanIsDoneByTheNextPreparation() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        #expect(search.prepare(fixture.queue) == nil)
        try fixture.delete([1])
        #expect(search.prepare(fixture.queue) == nil)
        #expect(try fixture.fileHoldsSecret() == false)
        #expect(try fixture.queue.read { try search.isClean($0) })
    }

    @Test func aDeleteThatMarksNothingItselfIsMarkedByTheDatabase() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        #expect(search.prepare(fixture.queue) == nil)
        try fixture.queue.write { try $0.execute(sql: "DELETE FROM t WHERE id = 1") }
        #expect(try fixture.queue.read { try !search.isClean($0) })
        // The option is still on; a delete that follows turns it off all the same.
        #expect(try fixture.queue.read(option) == 1)
        try fixture.delete([2])
        #expect(try fixture.queue.read(option) == 0)
        #expect(search.prepare(fixture.queue) == nil)
        #expect(try fixture.fileHoldsSecret() == false)
    }

    @Test func nothingIsRewrittenForAnUnpreparedOrAnUntouchedIndex() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        func dump() throws -> [Data] {
            try fixture.queue.read { try Data.fetchAll($0, sql: "SELECT block FROM t_fts_data ORDER BY id") }
        }
        #expect(try fixture.queue.write { try search.markStale($0) } == false)
        #expect(try fixture.queue.read(option) == nil)
        #expect(search.prepare(fixture.queue) == nil)
        try fixture.queue.write { try $0.execute(sql: "INSERT INTO t (id, body) VALUES (500, 'nowy wiersz')") }
        let before = try dump()
        try fixture.rebuild()
        #expect(search.prepare(fixture.queue) == nil)
        #expect(try dump() == before)
    }

    @Test func anIndexWithoutTheOptionIsCleanedByTheRebuildAlone() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.queue.write { try $0.execute(sql: "DELETE FROM t WHERE id = 1") }
        #expect(unedited.prepare(fixture.queue) == nil)
        #expect(try fixture.fileHoldsSecret() == false)
        try fixture.queue.write { db in
            try db.execute(sql: "INSERT INTO t (id, body) VALUES (1, ?)", arguments: ["\(secret) znowu"])
        }

        try fixture.queue.write { db in
            #expect(try unedited.markStale(db))
            try db.execute(sql: "DELETE FROM t WHERE id = 1")
        }
        #expect(try fixture.queue.read(holdsSecret), "precondition: the delete alone keeps the words")
        #expect(unedited.prepare(fixture.queue) == nil)

        #expect(try fixture.fileHoldsSecret() == false)
        #expect(try fixture.queue.read { try unedited.isClean($0) })
        #expect(try fixture.queue.read(option) == nil, "updates of a row stay as fast as before")
    }
}
