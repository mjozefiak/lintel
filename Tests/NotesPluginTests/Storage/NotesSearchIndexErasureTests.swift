import Foundation
import GRDB
import LintelKit
import LintelPersistence
import LintelTestSupport
import Synchronization
import Testing

@testable import NotesPlugin

// What the search index of `notes.sqlite` keeps of words that were deleted. Made-up words only.

private let secret = "Zqkwarantannax"
/// As the index may store it: lower case, possibly without a shared prefix.
private let needle = Data("kwarantannax".utf8)

private let start = Date(timeIntervalSince1970: 1_800_000_000)
private let day: TimeInterval = 86_400

/// The tables that hold the word: all of them, or only the shadow tables of the search index.
private func tablesHoldingSecret(_ db: Database, indexOnly: Bool) throws -> [String] {
    let tables = try String.fetchAll(
        db,
        sql: """
            SELECT name FROM sqlite_master
            WHERE type = 'table' AND sql NOT LIKE 'CREATE VIRTUAL%' ORDER BY name
            """)
    return try tables.filter { !indexOnly || $0.hasPrefix("note_fts_") }.filter { table in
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

private func indexDump(_ db: Database) throws -> [Data] {
    try Data.fetchAll(db, sql: "SELECT block FROM note_fts_data ORDER BY id")
}

/// The index pages without the first four bytes of the structure record (row 10): FTS5's settings counter.
private func indexPages(_ db: Database) throws -> [Data] {
    try Row.fetchAll(db, sql: "SELECT id, block FROM note_fts_data ORDER BY id").map { row in
        row["id"] as Int64 == 10 ? Data((row["block"] as Data).dropFirst(4)) : row["block"] as Data
    }
}

/// A permanent delete leaves the index as a rebuild from the remaining documents does: no old index page is reused.
private func expectRebuilt(_ store: NotesStore, sourceLocation: SourceLocation = #_sourceLocation) throws {
    let before = try store.read(indexPages)
    try store.writeMaintenance { db in
        #expect(try NotesStore.search.isClean(db), sourceLocation: sourceLocation)
        #expect(
            try Int.fetchOne(db, sql: "SELECT v FROM note_fts_config WHERE k = 'secure-delete'") == 1,
            sourceLocation: sourceLocation)
        try db.execute(sql: "INSERT INTO note_fts(note_fts) VALUES ('rebuild')")
    }
    #expect(try store.read(indexPages) == before, sourceLocation: sourceLocation)
}

private func key(_ id: String) -> NoteKey { NoteKey(pluginID: "notes", id: id) }
private func meeting(_ id: String) -> NoteKey { NoteKey(pluginID: "meetings", id: id) }

private func keys(of harness: NotesHarness) throws -> NotesKeys {
    let master = NotesKeyStore(keychain: harness.keychain).master
    if case .found(let existing) = master.lookup() { return NotesKeys(existing) }
    return NotesKeys(try master.create())
}

/// The database as a released build leaves it: opened and migrated, nothing else.
private func openAsReleased(_ harness: NotesHarness) throws -> NotesStore {
    try FileManager.default.createDirectory(at: harness.directory, withIntermediateDirectories: true)
    let queue = try DatabaseFactory.openQueue(
        at: harness.directory.appending(path: NotesStore.fileName), key: keys(of: harness).database,
        migrator: NotesStore.migrator)
    try queue.writeWithoutTransaction { try $0.execute(sql: "PRAGMA secure_delete = ON") }
    return NotesStore(database: queue)
}

/// A harness whose index rebuild runs only when the test says so.
private func heldHarness() throws -> NotesHarness {
    let harness = try NotesHarness()
    harness.holdsSearchRebuild = true
    return harness
}

/// The file as a crash right after a delete leaves it: the next start rebuilds by itself, after its first read.
@MainActor
private func expectRebuiltAfterACrash(
    _ source: NotesHarness, leftInIndex: Bool = true, sourceLocation: SourceLocation = #_sourceLocation
) async throws {
    let copy = try NotesHarness()
    defer { withExtendedLifetime(copy) {} }
    try FileManager.default.createDirectory(at: copy.directory, withIntermediateDirectories: true)
    try FileManager.default.copyItem(
        at: source.directory.appending(path: NotesStore.fileName),
        to: copy.directory.appending(path: NotesStore.fileName))
    let keys = try keys(of: source)
    let released = NotesStore(
        database: try DatabaseFactory.openQueue(
            at: copy.directory.appending(path: NotesStore.fileName), key: keys.database,
            migrator: NotesStore.migrator))
    #expect(
        try released.read { try !NotesStore.search.isClean($0) }, "the delete left its mark",
        sourceLocation: sourceLocation)
    if leftInIndex {
        #expect(
            try released.read { try tablesHoldingSecret($0, indexOnly: true) } != [], "precondition",
            sourceLocation: sourceLocation)
    }
    try released.close()

    let clock = LintelTestSupport.TestClock()
    let rebuild = DeferredRebuild(
        isBusy: { false }, sleep: { try await clock.sleep(for: $0) }, now: clock.continuousNow(base: .now))
    let restarted = try NotesStore.open(in: copy.directory, keys: keys, searchCleanup: rebuild)
    defer { try? restarted.close() }
    _ = try restarted.search("budzecie")
    let moved = Mutex(false)
    #expect(
        await pollUntil("rebuilt after the restart", sourceLocation: sourceLocation) {
            // One step, once the wait is asleep: the first read is enough, without any quiet.
            if !moved.withLock({ $0 }), clock.sleeperCount > 0 {
                moved.withLock { $0 = true }
                clock.advance(by: DeferredRebuild.recheck)
            }
            return !rebuild.isWaiting
        }, sourceLocation: sourceLocation)
    #expect(try restarted.read { try NotesStore.search.isClean($0) }, sourceLocation: sourceLocation)
    #expect(
        try restarted.read { try tablesHoldingSecret($0, indexOnly: true) } == [], sourceLocation: sourceLocation)
}

/// An earlier history of adds and deletes in mixed order, already cleaned up, so nothing waits for a rebuild.
private func churn(_ store: NotesStore, prepared: Bool) throws {
    func add(_ name: String, repeating word: String) throws {
        let text = (0..<300).map { "\(name)\($0)" }.joined(separator: " ")
        try store.insertDocument(.manual(name, body: "\(text) \(word) \(word)", title: "\(word) \(name)"))
    }
    try add("alfa", repeating: "raz")
    try add("beta", repeating: secret)
    try add("gama", repeating: "trzy")
    try store.deleteManualNotes([key("gama")])
    try store.deleteManualNotes([key("alfa")])
    try add("delta", repeating: "cztery")
    try store.deleteManualNotes([key("beta")])
    if prepared { #expect(store.finishSearchCleanup() == nil) }
}

/// Ten notes without the word, after an earlier history of deletes.
private func seedPlain(_ store: NotesStore, prepared: Bool = true) throws {
    try churn(store, prepared: prepared)
    for index in 0..<10 {
        try store.insertDocument(.manual("o\(index)", body: "inna treść numer\(index) o budżecie"))
    }
}

private func expectIndexed(_ store: NotesStore, sourceLocation: SourceLocation = #_sourceLocation) throws {
    #expect(
        try store.read { try tablesHoldingSecret($0, indexOnly: true) }.contains("note_fts_data"),
        sourceLocation: sourceLocation)
}

/// `indexOnly`: the note itself may still hold the word (moved to Recently deleted, or kept in its history).
private func expectGone(
    _ store: NotesStore, indexOnly: Bool = false, sourceLocation: SourceLocation = #_sourceLocation
) throws {
    // The rebuild a delete queues, without waiting for its time.
    #expect(store.finishSearchCleanup() == nil)
    #expect(
        try store.read { try tablesHoldingSecret($0, indexOnly: indexOnly) } == [], sourceLocation: sourceLocation)
    #expect(try store.search(secret) == [], sourceLocation: sourceLocation)
    #expect(try store.search("budzecie").count == 10, sourceLocation: sourceLocation)
}

@MainActor
@Suite(.finishesRigs, .timeLimit(.minutes(5))) struct NotesSearchIndexDeleteTests {
    private func trash(_ store: NotesStore) -> ManualNotesTrash {
        ManualNotesTrash(store: { store }, now: { start }, changes: TrashChangeBroadcaster())
    }

    /// Manual notes `s0`, `s1`, ... that hold the word in the title and the body.
    private func seedSecret(_ store: NotesStore, count: Int) throws -> [NoteKey] {
        try (0..<count).map { index in
            try store.insertDocument(
                .manual("s\(index)", body: "Zdanie \(secret) tutaj.", title: "Temat \(secret)"))
            return key("s\(index)")
        }
    }

    @Test(arguments: [1, 3]) func deleteNow(count: Int) async throws {
        let rig = try DocRig(holdsSearchRebuild: true)
        try seedPlain(rig.store)
        let keys = try seedSecret(rig.store, count: count)
        try expectIndexed(rig.store)
        try await trash(rig.store).deleteNow(keys.map(\.rawValue))
        try await expectRebuiltAfterACrash(rig.harness)
        try expectGone(rig.store)
        try expectRebuilt(rig.store)
    }

    @Test(arguments: [1, 3]) func movedToRecentlyDeletedAndThenEmptied(count: Int) async throws {
        let rig = try DocRig(holdsSearchRebuild: true)
        try seedPlain(rig.store)
        let keys = try seedSecret(rig.store, count: count)
        try await trash(rig.store).trash(keys.map(\.rawValue))
        if count > 1 {
            rig.store.finishSearchCleanup()
            try expectRebuilt(rig.store)
        }
        // The notes stay, the index no longer holds them.
        try expectGone(rig.store, indexOnly: true)
        try await trash(rig.store).deleteNow(keys.map(\.rawValue))
        // Moving to Recently deleted took the words out of the index already; the delete still marks it.
        try await expectRebuiltAfterACrash(rig.harness, leftInIndex: false)
        try expectGone(rig.store)
        try expectRebuilt(rig.store)
    }

    @Test func allMovedToRecentlyDeletedAndRestored() throws {
        let rig = try DocRig(holdsSearchRebuild: true)
        try seedPlain(rig.store)
        _ = try seedSecret(rig.store, count: 3)
        try rig.store.trashAllManualNotes(at: start)
        rig.store.finishSearchCleanup()
        try expectRebuilt(rig.store)
        #expect(try rig.store.read { try tablesHoldingSecret($0, indexOnly: true) } == [])
        #expect(try rig.store.search("budzecie") == [])
        try rig.store.restoreManualBatch(deletedAt: start)
        #expect(try rig.store.search(secret).count == 3)
        #expect(try rig.store.search("budzecie").count == 10)
    }

    @Test(arguments: [1, 3]) func purgedAfterThirtyDays(count: Int) async throws {
        let rig = try DocRig(holdsSearchRebuild: true)
        try seedPlain(rig.store)
        let keys = try seedSecret(rig.store, count: count)
        try await trash(rig.store).trash(keys.map(\.rawValue))
        #expect(
            try rig.store.applyRetention(now: start.addingTimeInterval(31 * day), purgesTrash: true) == count)
        // Moving to Recently deleted took the words out of the index already; the delete still marks it.
        try await expectRebuiltAfterACrash(rig.harness, leftInIndex: false)
        try expectGone(rig.store)
        try expectRebuilt(rig.store)
    }

    @Test func typedAndRemovedInOneEditingSession() async throws {
        let rig = try DocRig(holdsSearchRebuild: true)
        try seedPlain(rig.store)
        let id = try rig.store.insertDocument(.manual("a", body: "Początek.")).docID
        let writer = rig.writer(.existing(docID: id))
        writer.submit("Początek. Zdanie \(secret).")
        _ = try await writer.flush()
        try expectIndexed(rig.store)
        writer.submit("Początek.")
        _ = try await writer.flush(closingSession: true)
        try expectGone(rig.store)
    }

    @Test func aSentenceRemovedLaterStaysOnlyInTheHistory() async throws {
        let rig = try DocRig(holdsSearchRebuild: true)
        try seedPlain(rig.store)
        let id = try rig.store.insertDocument(.manual("a", body: "Zdanie \(secret) tutaj.")).docID
        let writer = rig.writer(.existing(docID: id))
        writer.submit("Zdanie tutaj.")
        _ = try await writer.flush(closingSession: true)
        try expectGone(rig.store, indexOnly: true)
    }

    @Test func prunedRevisions() async throws {
        let rig = try DocRig(holdsSearchRebuild: true)
        try seedPlain(rig.store)
        let created = try rig.store.insertDocument(.manual("a", body: "Zdanie \(secret) tutaj."))
        var head = created.revisionID
        for index in 0..<3 {
            head = try rig.store.appendRevision(
                NewNoteRevision(
                    docID: created.docID, author: "human", state: .applied, body: "v\(index)", now: start,
                    expectedHeadID: head))
        }
        #expect(try rig.store.read { try tablesHoldingSecret($0, indexOnly: false) } != [], "precondition")
        #expect(try rig.store.prune(docID: created.docID, cap: 1) == 3)
        #expect(try rig.store.read { try !NotesStore.search.isClean($0) }, "pruning marks the index")
        try expectGone(rig.store)
        try expectRebuilt(rig.store)
    }

    private func overlays(
        _ store: NotesStore, count: Int, state: NoteSourceState
    ) throws -> [Int64] {
        try (0..<count).map { index in
            try store.insertDocument(
                .overlay("m\(index)", body: "Zdanie \(secret).", state: state)
            ).docID
        }
    }

    @Test(arguments: [1, 3]) func keptCopiesDeleted(count: Int) async throws {
        let rig = try DocRig(holdsSearchRebuild: true)
        try seedPlain(rig.store)
        let ids = try overlays(rig.store, count: count, state: .detached)
        try expectIndexed(rig.store)
        #expect(try rig.store.deleteDocuments(ids) == count)
        try await expectRebuiltAfterACrash(rig.harness)
        try expectGone(rig.store)
        try expectRebuilt(rig.store)
    }

    @Test(arguments: [1, 3]) func leftoverDetachedRowsDeleted(count: Int) async throws {
        let rig = try DocRig(holdsSearchRebuild: true)
        try seedPlain(rig.store)
        _ = try overlays(rig.store, count: count, state: .detached)
        #expect(try rig.store.deleteUnkeptDetached() == count)
        try await expectRebuiltAfterACrash(rig.harness)
        try expectGone(rig.store)
        try expectRebuilt(rig.store)
    }

    @Test func theCopiesOfOneRemovedRecordingDeleted() async throws {
        let rig = try DocRig(holdsSearchRebuild: true)
        try seedPlain(rig.store)
        _ = try overlays(rig.store, count: 1, state: .detached)
        #expect(try rig.store.deleteDetachedOverlays(key: meeting("m0"), startedAtMs: 1_000) == 1)
        try await expectRebuiltAfterACrash(rig.harness)
        try expectGone(rig.store)
        try expectRebuilt(rig.store)
    }

    @Test func theLiveOverlaysOfADeletedRecordingDeleted() async throws {
        let rig = try DocRig(holdsSearchRebuild: true)
        try seedPlain(rig.store)
        _ = try overlays(rig.store, count: 1, state: .present)
        #expect(try rig.store.deleteLiveOverlays(of: meeting("m0")) == 1)
        try await expectRebuiltAfterACrash(rig.harness)
        try expectGone(rig.store)
        try expectRebuilt(rig.store)
    }

    @Test func theOverlaysOfARemovedRecordingDeletedByItsKey() async throws {
        let rig = try DocRig(holdsSearchRebuild: true)
        try seedPlain(rig.store)
        _ = try overlays(rig.store, count: 2, state: .present)
        #expect(try rig.store.deleteRemovedNotes([meeting("m0"), meeting("m1")]) == 2)
        try await expectRebuiltAfterACrash(rig.harness)
        try expectGone(rig.store)
        try expectRebuilt(rig.store)
    }

    /// The My notes of a thrown-away recording move into a new note: what an earlier version of them held and the last
    /// one does not goes with the copy.
    @Test func theCopyOfAThrownAwayRecordingMovedIntoANewNote() async throws {
        let rig = try DocRig(holdsSearchRebuild: true)
        try seedPlain(rig.store)
        var copy = NewNoteDocument.overlay("m0", body: "Zdanie \(secret).", state: .detached)
        copy.layer = NotesStore.mineLayer
        let made = try rig.store.insertDocument(copy)
        try rig.store.appendRevision(
            NewNoteRevision(
                docID: made.docID, author: "human", state: .applied, body: "Zostaje.", now: start,
                expectedHeadID: made.revisionID))
        // Only the history holds the word: the index already keeps the last version alone.
        #expect(try rig.store.read { try tablesHoldingSecret($0, indexOnly: false) } == ["note_revision"])
        #expect(try rig.store.makeNoteOfTyped(in: meeting("m0"), title: { _ in "Notatki" }, now: start) != nil)
        try await expectRebuiltAfterACrash(rig.harness, leftInIndex: false)
        try expectGone(rig.store)
        try expectRebuilt(rig.store)
    }

    @Test func oneDocumentDeleted() async throws {
        let rig = try DocRig(holdsSearchRebuild: true)
        try seedPlain(rig.store)
        let ids = try overlays(rig.store, count: 1, state: .present)
        try rig.store.deleteDocument(ids[0])
        try await expectRebuiltAfterACrash(rig.harness)
        try expectGone(rig.store)
        try expectRebuilt(rig.store)
    }

    @Test(arguments: [false, true]) func anOverlayMarkedDeletedAndThenDetached(throughSweep: Bool) throws {
        let rig = try DocRig(holdsSearchRebuild: true)
        try seedPlain(rig.store)
        _ = try overlays(rig.store, count: 3, state: .present)
        let stamps = Dictionary(uniqueKeysWithValues: (0..<3).map { (meeting("m\($0)"), start) })
        #expect(try rig.store.markOverlaysTrashed(stamps) == 3)
        rig.store.finishSearchCleanup()
        try expectRebuilt(rig.store)
        #expect(try rig.store.read { try tablesHoldingSecret($0, indexOnly: true) } == [])
        for index in 0..<3 {
            if throughSweep {
                _ = try rig.store.detachOrDeleteTrashed(meeting("m\(index)"))
            } else {
                try rig.store.detach(meeting("m\(index)"))
            }
        }
        try expectGone(rig.store)
    }
}

/// A database a released build wrote: what earlier deletes left is cleaned by the next open, once.
@MainActor
@Suite(.timeLimit(.minutes(5))) struct NotesSearchIndexCleanupTests {
    /// Going back to an older build and forward again: that build deletes without clearing the mark, so the database
    /// does it, and this build still rebuilds.
    @Test(arguments: ["note_doc", "note_revision"])
    func aDeleteByAnEarlierBuildIsRebuiltAway(table: String) throws {
        let harness = try heldHarness()
        let keys = try keys(of: harness)
        func current() throws -> NotesStore {
            try NotesStore.open(
                in: harness.directory, keys: keys,
                searchCleanup: DeferredRebuild(isBusy: { true }, sleep: { try await NeverClock().sleep(for: $0) }))
        }
        try FileManager.default.createDirectory(at: harness.directory, withIntermediateDirectories: true)
        let store = try current()
        try seedPlain(store)
        let saved = try store.insertDocument(.manual("s", body: "Zdanie \(secret)", title: "Temat"))
        _ = try store.appendRevision(
            NewNoteRevision(
                docID: saved.docID, author: "human", state: .applied, body: "Zdanie bez niego", now: start,
                expectedHeadID: saved.revisionID))
        #expect(store.finishSearchCleanup() == nil)
        try store.close()

        let earlier = try openAsReleased(harness)
        // A note deleted for good, or an old version that build pruned.
        try earlier.write { db in
            let id = table == "note_doc" ? saved.docID : saved.revisionID
            try db.execute(sql: "DELETE FROM \(table) WHERE id = ?", arguments: [id])
        }
        #expect(try earlier.read { try !NotesStore.search.isClean($0) })
        try earlier.close()

        let back = try current()
        #expect(back.finishSearchCleanup() == nil)
        #expect(try back.read { try NotesStore.search.isClean($0) })
        #expect(try back.read { try tablesHoldingSecret($0, indexOnly: true) } == [])
        try back.close()
    }

    private static let queries = [
        "budzecie", "budżecie", "lodz", "Łódź", "zolc", "żółć", "dorde", "Đorđe", "bjorn", "numer7",
        "spotkanie zespolu", "tytul", "nic",
    ]

    private func results(_ store: NotesStore) throws -> [[NoteSearchHit]] {
        try Self.queries.map { try store.search($0) }
    }

    private func releasedDatabase(_ harness: NotesHarness) throws {
        let released = try openAsReleased(harness)
        try seedPlain(released, prepared: false)
        for (index, text) in ["Żółć w Łodzi", "Đorđe i Bjørn", "Spotkanie zespołu"].enumerated() {
            try released.insertDocument(.manual("p\(index)", body: text, title: "Tytuł \(index)"))
        }
        try released.insertDocument(.manual("s", body: "Zdanie \(secret) tutaj."))
        try released.deleteManualNotes([key("s")])
        #expect(try released.read { try tablesHoldingSecret($0, indexOnly: true) } != [], "precondition")
        try released.close()
    }

    @Test func theNextOpenCleansAndLosesNothing() throws {
        let harness = try heldHarness()
        try releasedDatabase(harness)
        let before = try openAsReleased(harness)
        let found = try results(before)
        #expect(found.filter { !$0.isEmpty }.count > 8, "precondition")
        try before.close()

        let store = try harness.openStore()
        // The open itself rebuilds nothing: it does not hold up the first read.
        #expect(try store.read { try tablesHoldingSecret($0, indexOnly: true) } != [])
        #expect(try results(store) == found)
        #expect(store.finishSearchCleanup() == nil)
        #expect(try store.read { try tablesHoldingSecret($0, indexOnly: false) } == [])
        #expect(try results(store) == found)
        try store.write {
            try $0.execute(sql: "INSERT INTO note_fts(note_fts, rank) VALUES ('integrity-check', 1)")
        }
    }

    @Test func aLaterOpenDoesNotRebuild() throws {
        let harness = try heldHarness()
        let first = try harness.openStore()
        try seedPlain(first)
        #expect(first.finishSearchCleanup() == nil)
        let dump = try first.read(indexDump)
        try first.close()
        let second = try harness.openStore()
        #expect(second.finishSearchCleanup() == nil)
        #expect(try second.read(indexDump) == dump)
    }

    @Test(arguments: [true, false]) func aReadOnlyOrNewerDatabaseIsLeftAsItIs(readOnly: Bool) throws {
        let harness = try heldHarness()
        try releasedDatabase(harness)
        let released = try openAsReleased(harness)
        if !readOnly {
            try released.write { try $0.execute(sql: "INSERT INTO grdb_migrations VALUES ('v99-future')") }
        }
        let dump = try released.read(indexDump)
        try released.close()
        if readOnly { harness.settingsStore.setValue(.bool(true), forKey: "plugins.notes.readOnly") }
        let store = try harness.openStore()
        #expect(store.finishSearchCleanup() == nil)
        #expect(try store.read(indexDump) == dump)
        #expect(
            try store.read {
                try Int.fetchOne($0, sql: "SELECT count(*) FROM note_fts_config WHERE k = 'secure-delete'")
            } == 0)
    }

    @Test func aCleanupThatFailsDoesNotStopTheOpenAndRunsAgain() async throws {
        let harness = try NotesHarness()
        try releasedDatabase(harness)
        let broken = try openAsReleased(harness)
        try broken.write { try $0.execute(sql: "ALTER TABLE note_fts_content RENAME TO note_fts_hidden") }
        try broken.close()

        let store = try harness.openStore()
        // The rebuild that follows the first read fails and says so.
        #expect(try store.search("budzecie").count == 10)
        #expect(
            await pollUntil("the failure is logged") {
                harness.log.errors.contains { $0.contains("searchIndexNotCleaned") }
            })
        #expect(try store.read { try tablesHoldingSecret($0, indexOnly: true) } != [])
        try store.write { try $0.execute(sql: "ALTER TABLE note_fts_hidden RENAME TO note_fts_content") }
        try store.close()

        let again = try harness.openStore()
        #expect(again.finishSearchCleanup() == nil)
        #expect(try again.read { try tablesHoldingSecret($0, indexOnly: true) } == [])
    }
}

/// A database written by the code of tag `v0.1.0-beta.2`: made-up notes, some trashed or deleted, test key.
@Suite struct NotesSearchIndexBetaTwoTests {
    private static let queries = [
        "budzet", "zolc", "Łodzi", "Đorđe", "bjorn", "harmonogram", "kiwi", "dopisek", "spotkanie", secret, "nic",
    ]

    /// Every row of every table that is not part of a search index.
    private func rows(_ db: Database) throws -> [String: [String]] {
        let tables = try String.fetchAll(
            db, sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT GLOB '*_fts*'")
        return try Dictionary(
            uniqueKeysWithValues: tables.map { table in
                (table, try Row.fetchAll(db, sql: "SELECT * FROM \"\(table)\"").map(\.description).sorted())
            })
    }

    @Test func theFirstOpenCleansItAndKeepsEverythingElse() throws {
        let harness = try NotesHarness()
        defer { withExtendedLifetime(harness) {} }
        let directory = harness.directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: NotesStore.fileName)
        let fixture = try #require(
            Bundle.module.url(forResource: "notes", withExtension: "sqlite", subdirectory: "Fixtures/beta2"))
        try FileManager.default.copyItem(at: fixture, to: file)
        let keys = try NotesKeys(#require(MasterKeys(master: Data(repeating: 9, count: 32))))
        let queue = try DatabaseFactory.openQueue(at: file, key: keys.database, migrator: NotesStore.migrator)
        let released = NotesStore(database: queue)
        #expect(try released.read { try tablesHoldingSecret($0, indexOnly: true) } != [], "precondition")
        let kept = try released.read(rows)
        let found = try Self.queries.map { try released.search($0) }
        #expect(found.filter { !$0.isEmpty }.count > 6, "precondition")
        try released.close()

        let held = DeferredRebuild(isBusy: { true }, sleep: { try await NeverClock().sleep(for: $0) })
        let store = try NotesStore.open(in: directory, keys: keys, searchCleanup: held)
        #expect(store.finishSearchCleanup() == nil)
        #expect(try store.read { try tablesHoldingSecret($0, indexOnly: false) } == [])
        #expect(try store.read(rows) == kept)
        #expect(try Self.queries.map { try store.search($0) } == found)
        try store.write {
            try $0.execute(sql: "INSERT INTO note_fts(note_fts, rank) VALUES ('integrity-check', 1)")
        }
    }
}

/// The queued rebuild of the notes index: never at the cost of a save or of a delete.
@MainActor @Suite(.timeLimit(.minutes(5))) struct NotesSearchIndexScheduleTests {
    @Test func savesMadeWhileTheIndexIsRebuiltAreKept() async throws {
        let harness = try heldHarness()
        let store = try harness.openStore()
        #expect(store.finishSearchCleanup() == nil)
        for index in 0..<30 {
            try store.insertDocument(.manual("v\(index)", body: "Zdanie \(secret) numer\(index)."))
        }
        let live = try store.insertDocument(.manual("live", body: "Początek."))

        let writer = Task.detached {
            var applied = 0
            for round in 0..<200
            where try store.amendHead(
                docID: live.docID, revisionID: live.revisionID, body: "Zapis \(round) o budżecie.", blocksJSON: nil,
                now: start)
            {
                applied += 1
            }
            return applied
        }
        let cleaner = Task.detached {
            for index in 0..<30 {
                try store.deleteManualNotes([key("v\(index)")])
                store.finishSearchCleanup()
            }
        }
        #expect(try await writer.value == 200)
        try await cleaner.value

        #expect(try store.search("199").count == 1)
        #expect(try store.read { try tablesHoldingSecret($0, indexOnly: false) } == [])
        try store.write {
            try $0.execute(sql: "INSERT INTO note_fts(note_fts, rank) VALUES ('integrity-check', 1)")
        }
    }

    enum Damage: CaseIterable { case badPages, lostPages, badStructure }

    @Test(arguments: Damage.allCases) func aDamagedIndexDoesNotStopADelete(damage: Damage) throws {
        let harness = try heldHarness()
        let store = try harness.openStore()
        #expect(store.finishSearchCleanup() == nil)
        for id in ["a", "b", "kept"] {
            try store.insertDocument(.manual(id, body: "Zdanie \(secret) \(id)."))
        }
        try store.write { db in
            let change =
                switch damage {
                case .badPages: "UPDATE note_fts_data SET block = x'ffffffff' WHERE id > 10"
                case .lostPages: "DELETE FROM note_fts_data WHERE id > 10"
                case .badStructure: "UPDATE note_fts_data SET block = x'ffffffffffff' WHERE id = 10"
                }
            try db.execute(sql: change)
        }

        try store.deleteManualNotes([key("a")])
        try store.trashManualNotes([key("b")], at: start)
        try store.deleteManualNotes([key("b")])
        store.finishSearchCleanup()

        #expect(try store.search(secret).count == 1)
        try store.write {
            try $0.execute(sql: "INSERT INTO note_fts(note_fts, rank) VALUES ('integrity-check', 1)")
        }
    }
}
