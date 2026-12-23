import Foundation
import GRDB
import LintelPersistence
import Testing
import os

@testable import MeetingsPlugin

// What the two search indexes of `meetings.sqlite` keep of words that were deleted. Made-up words only.

private let secret = "Zqkwarantannax"
/// Without the first letters: FTS5 stores terms in lower case and leaves out a prefix shared with the term before.
private let needle = Data("kwarantannax".utf8)

private let day: TimeInterval = 86_400
private let now = Date(timeIntervalSince1970: 1_800_000_000)

/// The shadow tables of the search indexes that hold the word.
private func indexTablesHoldingSecret(_ db: Database) throws -> [String] {
    let tables = try String.fetchAll(
        db,
        sql: """
            SELECT name FROM sqlite_master
            WHERE type = 'table' AND name GLOB '*_fts_*' AND sql NOT LIKE 'CREATE VIRTUAL%' ORDER BY name
            """)
    return try tables.filter { table in
        try Row.fetchAll(db, sql: "SELECT * FROM \"\(table)\"").contains { row in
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

/// Every stored byte of the transcript and notes indexes, to tell whether anything rewrote them.
private func indexDump(_ db: Database) throws -> [Data] {
    try ["meeting_fts_data", "meeting_notes_fts_data"].flatMap { table in
        try Data.fetchAll(db, sql: "SELECT block FROM \(table) ORDER BY id")
    }
}

/// The index pages without the first four bytes of the structure record (row 10): FTS5's settings counter.
private func indexPages(_ db: Database) throws -> [Data] {
    try ["meeting_fts_data", "meeting_notes_fts_data"].flatMap { table in
        try Row.fetchAll(db, sql: "SELECT id, block FROM \(table) ORDER BY id").map { row in
            row["id"] as Int64 == 10 ? Data((row["block"] as Data).dropFirst(4)) : row["block"] as Data
        }
    }
}

/// A permanent delete leaves the indexes as a rebuild from the remaining rows does: no old index page is reused.
private func expectRebuilt(_ store: MeetingsStore, sourceLocation: SourceLocation = #_sourceLocation) throws {
    let before = try store.read(indexPages)
    try store.write { db in
        for index in MeetingsStore.searchIndexes {
            #expect(try FullTextErasure.isOn(db, index: index), sourceLocation: sourceLocation)
            try db.execute(sql: "INSERT INTO \(index)(\(index)) VALUES ('rebuild')")
        }
    }
    #expect(try store.read(indexPages) == before, sourceLocation: sourceLocation)
}

private func openStore(_ directory: TemporaryDirectory) throws -> MeetingsStore {
    try MeetingsStore.open(in: directory.url, keys: testKeys())
}

/// The database as a released build leaves it: opened and migrated, nothing else.
private func openAsReleased(_ directory: TemporaryDirectory) throws -> MeetingsStore {
    let queue = try DatabaseFactory.openQueue(
        at: directory.url.appending(path: MeetingsStore.fileName), key: testKeys().database,
        migrator: MeetingsStore.migrator)
    try queue.writeWithoutTransaction { try $0.execute(sql: "PRAGMA secure_delete = ON") }
    return MeetingsStore(database: queue)
}

private struct Seeded {
    var meeting: Int64
    var segment: Int64
}

/// A meeting whose title, transcript and notes hold the word, and one that does not.
private func seed(_ store: MeetingsStore, secretStartedAt: Date = now) throws -> (secret: Seeded, plain: Int64) {
    let plain = try store.insertMeeting(uuid: "plain", startedAt: now, speechModelID: "m", status: .ready)
    for index in 0..<20 {
        try store.insertSegment(
            meetingID: plain, channel: .mic, startMs: index, endMs: index + 1, text: "Plan budżetu numer\(index)")
    }
    try store.setNotes(plain, markdown: "- Budżet i harmonogram", status: .ok)
    let id = try store.insertMeeting(
        uuid: "secret", startedAt: secretStartedAt, speechModelID: "m", status: .ready)
    let segment = try store.insertSegment(
        meetingID: id, channel: .mic, startMs: 0, endMs: 1_000, text: "To jest \(secret) w rozmowie")
    try store.setTitle(id, title: "Temat \(secret)")
    try store.setNotes(id, markdown: "- Punkt \(secret) i reszta", status: .ok)
    return (Seeded(meeting: id, segment: segment), plain)
}

private func expectSecretIndexed(_ store: MeetingsStore, sourceLocation: SourceLocation = #_sourceLocation) throws {
    let tables = try store.read(indexTablesHoldingSecret)
    #expect(
        tables.contains("meeting_fts_data") && tables.contains("meeting_notes_fts_data"),
        sourceLocation: sourceLocation)
}

private func expectGoneAndPlainFound(
    _ store: MeetingsStore, plain: Int64?, sourceLocation: SourceLocation = #_sourceLocation
) throws {
    #expect(try store.read(indexTablesHoldingSecret) == [], sourceLocation: sourceLocation)
    #expect(try store.searchSegments(secret, limit: 5) == [], sourceLocation: sourceLocation)
    #expect(try store.searchNotes(secret, limit: 5) == [], sourceLocation: sourceLocation)
    if let plain {
        #expect(try store.searchNotes("budzetu harmonogram", limit: 5) == [], sourceLocation: sourceLocation)
        #expect(try store.searchNotes("budzet", limit: 5) == [plain], sourceLocation: sourceLocation)
        #expect(try store.searchSegments("budzetu", limit: 50).count == 20, sourceLocation: sourceLocation)
    }
}

/// Another meeting with more of the same, so a delete of several rows goes the bulk way.
private func addSecond(_ store: MeetingsStore, startedAt: Date = now) throws {
    let id = try store.insertMeeting(uuid: "secret-2", startedAt: startedAt, speechModelID: "m", status: .ready)
    try store.insertSegment(meetingID: id, channel: .mic, startMs: 0, endMs: 1, text: "Drugi \(secret) tutaj")
    try store.setNotes(id, markdown: "- \(secret)", status: .ok)
}

private func retention() async -> RetentionJob {
    await RetentionJob(clock: ContinuousClock(), now: { now }, logger: Logger(subsystem: "t", category: "t"))
}

/// Every way words leave the meetings library takes them out of the search indexes too.
@Suite struct MeetingSearchIndexDeleteTests {
    @Test func deletingOneMeeting() throws {
        let directory = try TemporaryDirectory()
        let store = try openStore(directory)
        let (seeded, plain) = try seed(store)
        try expectSecretIndexed(store)
        #expect(try store.deleteMeeting(seeded.meeting, spool: NoSpoolMaintenance()))
        try expectGoneAndPlainFound(store, plain: plain)
        try expectRebuilt(store)
    }

    @Test func deletingMeetingsByID() throws {
        let directory = try TemporaryDirectory()
        let store = try openStore(directory)
        let (seeded, plain) = try seed(store)
        try expectSecretIndexed(store)
        try store.deleteMeetings([seeded.meeting])
        try expectGoneAndPlainFound(store, plain: plain)
        try expectRebuilt(store)
    }

    @Test func deletingEverything() throws {
        let directory = try TemporaryDirectory()
        let store = try openStore(directory)
        _ = try seed(store)
        try store.deleteAll()
        try expectGoneAndPlainFound(store, plain: nil)
        try expectRebuilt(store)
        #expect(try store.meetingCount() == 0)
    }

    @Test @MainActor func clearLibrary() throws {
        let rig = try SettingsRig()
        rig.library.open()
        defer { rig.library.close() }
        let store = try #require(rig.library.store)
        _ = try seed(store)
        try addSecond(store)
        try expectSecretIndexed(store)
        let privacy = MeetingsPrivacyActions(library: rig.library, spool: rig.spool, changed: {})
        #expect(try privacy.clearLibrary().removed == 3)
        try expectGoneAndPlainFound(store, plain: nil)
        try expectRebuilt(store)
    }

    @Test(arguments: [false, true]) func retentionByAge(several: Bool) async throws {
        let directory = try TemporaryDirectory()
        let store = try openStore(directory)
        let old = now.addingTimeInterval(-40 * day)
        let (_, plain) = try seed(store, secretStartedAt: old)
        if several { try addSecond(store, startedAt: old) }
        try expectSecretIndexed(store)
        let deleted = await retention().run(store: store, policy: .init(retentionDays: 30, orphanAudioDays: 7))
        #expect(deleted == (several ? 2 : 1))
        try expectGoneAndPlainFound(store, plain: plain)
        try expectRebuilt(store)
    }

    @Test(arguments: [false, true]) func purgeFromRecentlyDeleted(several: Bool) async throws {
        let directory = try TemporaryDirectory()
        let store = try openStore(directory)
        let (_, plain) = try seed(store)
        if several { try addSecond(store) }
        let trashed = now.addingTimeInterval(-31 * day)
        _ = try store.trash(uuid: "secret", at: trashed)
        if several { _ = try store.trash(uuid: "secret-2", at: trashed) }
        try expectSecretIndexed(store)
        let deleted = await retention().run(store: store, policy: .init(retentionDays: 0, orphanAudioDays: 7))
        #expect(deleted == (several ? 2 : 1))
        try expectGoneAndPlainFound(store, plain: plain)
        try expectRebuilt(store)
    }

    @Test func notesWrittenAgain() throws {
        let directory = try TemporaryDirectory()
        let store = try openStore(directory)
        let (seeded, plain) = try seed(store)
        try store.setSegmentText(seeded.segment, text: "To jest inne w rozmowie")
        try store.setTitle(seeded.meeting, title: "Nowy temat")
        #expect(try store.read(indexTablesHoldingSecret).contains("meeting_notes_fts_data"))
        try store.setNotes(seeded.meeting, markdown: "- Inny punkt", status: .ok)
        try expectGoneAndPlainFound(store, plain: plain)
    }

    @Test func titleChanged() throws {
        let directory = try TemporaryDirectory()
        let store = try openStore(directory)
        let (seeded, plain) = try seed(store)
        try store.setSegmentText(seeded.segment, text: "To jest inne w rozmowie")
        try store.setNotes(seeded.meeting, markdown: "- Inny punkt", status: .ok)
        #expect(try store.read(indexTablesHoldingSecret).contains("meeting_notes_fts_data"))
        try store.setTitle(seeded.meeting, title: "Nowy temat")
        try expectGoneAndPlainFound(store, plain: plain)
    }

    @Test func transcriptSegmentReplaced() throws {
        let directory = try TemporaryDirectory()
        let store = try openStore(directory)
        let (seeded, plain) = try seed(store)
        try store.setTitle(seeded.meeting, title: "Nowy temat")
        try store.setNotes(seeded.meeting, markdown: "- Inny punkt", status: .ok)
        #expect(try store.read(indexTablesHoldingSecret).contains("meeting_fts_data"))
        try store.setSegmentText(seeded.segment, text: "To jest inne w rozmowie")
        try expectGoneAndPlainFound(store, plain: plain)
    }
}

/// Copies the database files aside while a delete is still in its transaction: what a crash there leaves.
private final class CrashingSpool: SpoolMaintenance {
    let source: URL
    let target: URL
    let fails: Bool

    init(source: URL, target: URL, fails: Bool = false) {
        self.source = source
        self.target = target
        self.fails = fails
    }

    func removeSpools(forMeetings uuids: [String]) -> [String] {
        for name in [MeetingsStore.fileName, MeetingsStore.fileName + "-journal"] {
            try? FileManager.default.copyItem(
                at: source.appending(path: name), to: target.appending(path: name))
        }
        return []
    }

    /// `true` makes the delete roll back.
    func hasSpool(forMeeting uuid: String) -> Bool { fails }
    func spoolFolderNames() -> [String] { [] }
    func removeSpools(olderThan cutoff: Date, among candidates: Set<String>) -> [String] { [] }
}

@Suite struct MeetingSearchIndexInterruptionTests {
    @Test func aCrashBeforeTheDeleteCommitsKeepsTheMeetingAndTheProtection() throws {
        let directory = try TemporaryDirectory()
        let copy = try TemporaryDirectory()
        let store = try openStore(directory)
        let (seeded, plain) = try seed(store)
        #expect(
            try store.deleteMeeting(seeded.meeting, spool: CrashingSpool(source: directory.url, target: copy.url)))

        let recovered = try openStore(copy)
        #expect(try recovered.meetingCount() == 2)
        #expect(try recovered.searchSegments(secret, limit: 5) == [seeded.segment])
        #expect(try recovered.searchNotes(secret, limit: 5) == [seeded.meeting])
        #expect(try recovered.deleteMeeting(seeded.meeting, spool: NoSpoolMaintenance()))
        try expectGoneAndPlainFound(recovered, plain: plain)
    }

    @Test func aDeleteThatRollsBackLeavesTheNextOneClean() throws {
        let directory = try TemporaryDirectory()
        let copy = try TemporaryDirectory()
        let store = try openStore(directory)
        let (seeded, plain) = try seed(store)
        #expect(throws: MeetingActionError.spoolNotRemoved) {
            try store.deleteMeeting(
                seeded.meeting, spool: CrashingSpool(source: directory.url, target: copy.url, fails: true))
        }
        #expect(try store.searchSegments(secret, limit: 5) == [seeded.segment])
        // An edit, which relies on the index option alone, still takes the word out.
        try store.setSegmentText(seeded.segment, text: "To jest inne w rozmowie")
        try store.setTitle(seeded.meeting, title: "Nowy temat")
        try store.setNotes(seeded.meeting, markdown: "- Inny punkt", status: .ok)
        try expectGoneAndPlainFound(store, plain: plain)
    }
}

/// A database a released build wrote: what earlier deletes left is cleaned by the next open, once.
@Suite struct MeetingSearchIndexCleanupTests {
    private static let queries = [
        "budzet", "budżetu", "harmonogram", "lodz", "Łódź", "zolc", "żółć", "dorde", "Đorđe", "bjorn", "numer7",
        "spotkanie zespolu", "nic",
    ]

    private func addPolish(_ store: MeetingsStore) throws {
        for (index, text) in ["Żółć w Łodzi", "Đorđe i Bjørn", "Spotkanie zespołu w Łodzi"].enumerated() {
            let id = try store.insertMeeting(uuid: "pl\(index)", startedAt: now, speechModelID: "m", status: .ready)
            try store.insertSegment(meetingID: id, channel: .mic, startMs: 0, endMs: 1, text: text)
            try store.setNotes(id, markdown: "- \(text)", status: .ok)
        }
    }

    private func results(_ store: MeetingsStore) throws -> [[Int64]] {
        try Self.queries.flatMap { query in
            [try store.searchSegments(query, limit: 100), try store.searchNotes(query, limit: 100)]
        }
    }

    /// The made-up word of one meeting that was deleted before this build ran.
    private func releasedDatabase(_ directory: TemporaryDirectory) throws {
        let released = try openAsReleased(directory)
        let (seeded, _) = try seed(released)
        try addPolish(released)
        try released.deleteMeetings([seeded.meeting])
        #expect(try released.read(indexTablesHoldingSecret).contains("meeting_fts_data"), "precondition")
        try released.close()
    }

    @Test func theNextOpenCleansAndLosesNothing() throws {
        let directory = try TemporaryDirectory()
        try releasedDatabase(directory)
        let before = try openAsReleased(directory)
        let found = try results(before)
        let counts = try (before.meetingCount(), before.segmentCount())
        #expect(found.filter { !$0.isEmpty }.count > 15, "precondition")
        try before.close()

        let store = try openStore(directory)
        #expect(try store.read(indexTablesHoldingSecret) == [])
        #expect(try results(store) == found)
        #expect(try (store.meetingCount(), store.segmentCount()) == counts)
        try store.write { db in
            for index in ["meeting_fts", "meeting_notes_fts"] {
                try db.execute(sql: "INSERT INTO \(index)(\(index), rank) VALUES ('integrity-check', 1)")
            }
        }
    }

    @Test func aLaterOpenDoesNotRebuild() throws {
        let directory = try TemporaryDirectory()
        let first = try openStore(directory)
        _ = try seed(first)
        try addPolish(first)
        let dump = try first.read(indexDump)
        try first.close()
        let second = try openStore(directory)
        #expect(try second.read(indexDump) == dump)
    }

    @Test func aNewerDatabaseIsLeftAsItIs() throws {
        let directory = try TemporaryDirectory()
        try releasedDatabase(directory)
        let newer = try openAsReleased(directory)
        try newer.write { try $0.execute(sql: "INSERT INTO grdb_migrations VALUES ('v99-future')") }
        let dump = try newer.read(indexDump)
        try newer.close()
        let store = try openStore(directory)
        #expect(try store.read(indexDump) == dump)
        #expect(
            try store.read {
                try Int.fetchOne($0, sql: "SELECT count(*) FROM meeting_fts_config WHERE k = 'secure-delete'")
            } == 0)
    }

    @Test func aCleanupThatFailsDoesNotStopTheOpenAndRunsAgain() throws {
        let directory = try TemporaryDirectory()
        try releasedDatabase(directory)
        let broken = try openAsReleased(directory)
        let view = try #require(
            try broken.read {
                try String.fetchOne($0, sql: "SELECT sql FROM sqlite_master WHERE name = 'meeting_notes_indexed'")
            })
        try broken.write { try $0.execute(sql: "DROP VIEW meeting_notes_indexed") }
        try broken.close()

        let store = try openStore(directory)
        // The other index was cleaned all the same.
        #expect(try store.read(indexTablesHoldingSecret).allSatisfy { $0.hasPrefix("meeting_notes_fts") })
        #expect(try store.read(indexTablesHoldingSecret) != [])
        try store.write { try $0.execute(sql: view) }
        try store.close()

        #expect(try openStore(directory).read(indexTablesHoldingSecret) == [])
    }
}
