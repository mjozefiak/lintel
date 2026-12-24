import Foundation
import GRDB
import LintelPersistence
import LintelTestSupport
import Synchronization
import Testing

@testable import DictationPlugin

// What `dictation.sqlite` keeps of the text of deleted entries. Made-up words and a test key only.

private let secret = "Zqkwarantannax"
private let start = Date(timeIntervalSince1970: 1_800_000_000)

private func keys() throws -> MasterKeys {
    try #require(MasterKeys(master: Data(repeating: 9, count: 32)))
}

private func pages(_ directory: TemporaryDirectory) throws -> Data {
    let file = directory.url.appending(path: DictationStore.fileName)
    // A committed transaction leaves no journal; one left behind could not be searched.
    for suffix in ["-journal", "-wal"] { #expect(!FileManager.default.fileExists(atPath: file.path + suffix)) }
    let key = try keys().derived(info: "sqlcipher")
    return try decryptedPages(of: file, key: key.withUnsafeBytes { Data($0) })
}

/// Everything the search index holds, as bytes.
private func indexContent(_ store: DictationStore) throws -> Data {
    try store.read { db in
        let blocks =
            try Data.fetchAll(db, sql: "SELECT block FROM dictation_fts_data")
            + Data.fetchAll(db, sql: "SELECT term FROM dictation_fts_idx")
        return Data(blocks.joined(separator: [0]))
    }
}

private func open(
    _ directory: TemporaryDirectory, cleanup: DeferredRebuild = still()
) throws -> DictationStore {
    try DictationStore.open(in: directory.url, keys: keys(), searchCleanup: cleanup)
}

/// A rebuild that never starts by itself: the gate stays busy, so a test runs it with `finishSearchCleanup`.
private func still() -> DeferredRebuild {
    DeferredRebuild(isBusy: { true }, sleep: { try await NeverClock().sleep(for: $0) })
}

/// The real timing rules on a clock the test moves.
private func timed(_ clock: LintelTestSupport.TestClock) -> DeferredRebuild {
    DeferredRebuild(
        isBusy: { false }, sleep: { try await clock.sleep(for: $0) }, now: clock.continuousNow(base: .now))
}

/// A store that has run for a while: its index is marked clean.
private func openPrepared(_ directory: TemporaryDirectory) throws -> DictationStore {
    let store = try open(directory)
    #expect(store.finishSearchCleanup() == nil)
    return store
}

/// The file as a crash right after a delete leaves it: the next start rebuilds by itself, after its first read.
private func expectRebuiltAfterACrash(
    _ source: TemporaryDirectory, sourceLocation: SourceLocation = #_sourceLocation
) async throws {
    let copy = try TemporaryDirectory()
    try FileManager.default.copyItem(
        at: source.url.appending(path: DictationStore.fileName), to: copy.url.appending(path: DictationStore.fileName))
    let released = try openAsReleased(copy)
    #expect(
        try released.read { try !DictationStore.search.isClean($0) }, "the delete left its mark",
        sourceLocation: sourceLocation)
    #expect(
        wordsFound([secret.lowercased()], in: try pages(copy)) != [], "precondition", sourceLocation: sourceLocation)
    try released.close()

    let clock = LintelTestSupport.TestClock()
    let rebuild = timed(clock)
    let restarted = try open(copy, cleanup: rebuild)
    defer { try? restarted.close() }
    _ = try restarted.count()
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
    try expectGone(restarted, copy, sourceLocation: sourceLocation)
}

/// The database as a released build leaves it: opened and migrated, nothing else.
private func openAsReleased(_ directory: TemporaryDirectory) throws -> DictationStore {
    let queue = try DatabaseFactory.openQueue(
        at: directory.url.appending(path: DictationStore.fileName), key: keys().database,
        migrator: DictationStore.migrator)
    try queue.writeWithoutTransaction { try $0.execute(sql: "PRAGMA secure_delete = ON") }
    return DictationStore(database: queue)
}

private func entry(_ raw: String, formatted: String? = nil, at offset: Double = 0) -> DictationEntry {
    DictationEntry(
        createdAt: start.addingTimeInterval(offset), durationMs: 4_000, rawText: raw, formattedText: formatted,
        formatMode: formatted == nil ? .raw : .clean, formatStatus: formatted == nil ? .none : .ok,
        detectedLanguages: "pl", speechModelID: "m", formatterModel: nil, targetBundleID: nil,
        pasteResult: .pasted)
}

/// An earlier history of dictations and deletes in mixed order, then ten entries without the word.
private func seed(_ store: DictationStore) throws {
    func long(_ name: String, _ word: String) throws -> Int64 {
        let text = (0..<300).map { "\(name)\($0)" }.joined(separator: " ") + " \(word) \(word)"
        return try store.insert(entry(text, at: 10))
    }
    let first = try long("alfa", "raz")
    let second = try long("beta", secret)
    let third = try long("gama", "trzy")
    try store.delete([third])
    try store.delete([first])
    _ = try long("delta", "cztery")
    try store.delete([second])
    #expect(store.finishSearchCleanup() == nil)
    for index in 0..<10 {
        try store.insert(entry("plan budżetu numer\(index)", formatted: "Plan budżetu.", at: 100 + Double(index)))
    }
}

private func expectGone(
    _ store: DictationStore, _ directory: TemporaryDirectory, sourceLocation: SourceLocation = #_sourceLocation
) throws {
    #expect(wordsFound([secret.lowercased()], in: try pages(directory)) == [], sourceLocation: sourceLocation)
    #expect(try store.search(secret, limit: 5) == [], sourceLocation: sourceLocation)
    #expect(try store.read { try DictationStore.search.isClean($0) }, sourceLocation: sourceLocation)
}

@Suite struct DictationSearchIndexDeleteTests {
    enum Path: CaseIterable { case one, several, age, count, trashPurged }

    @Test(arguments: Path.allCases) func aDeleteTakesTheWordOutOfTheFile(path: Path) async throws {
        let directory = try TemporaryDirectory()
        let store = try open(directory)
        try seed(store)
        // The oldest entries, so that age and count reach exactly these.
        let ids = try (0..<(path == .one ? 1 : 3)).map {
            try store.insert(entry("hasło \(secret) \($0)", formatted: "Hasło \(secret).", at: Double($0)))
        }
        #expect(wordsFound([secret.lowercased()], in: try pages(directory)) != [], "precondition")

        switch path {
        case .one, .several: try store.delete(ids)
        case .age: _ = try store.applyRetention(cutoff: start.addingTimeInterval(5), maximumCount: 1_000)
        case .count: _ = try store.applyRetention(cutoff: .distantPast, maximumCount: 11)
        case .trashPurged:
            for id in ids { _ = try store.trash(id: id, at: start) }
            #expect(try store.purgeTrashed(olderThan: start.addingTimeInterval(1)) == 3)
        }
        try await expectRebuiltAfterACrash(directory)
        // The rebuild the delete queues, without waiting for its time.
        #expect(store.finishSearchCleanup() == nil)

        try expectGone(store, directory)
        #expect(try store.search("budz", limit: 50).count == 10)
    }

    @Test func clearHistoryRebuildsAtOnce() throws {
        let directory = try TemporaryDirectory()
        let store = try open(directory)
        try seed(store)
        try store.insert(entry("hasło \(secret)"))

        try store.deleteAll()

        #expect(wordsFound([secret.lowercased()], in: try indexContent(store)) == [])
        try store.vacuum()
        try expectGone(store, directory)
        #expect(try store.count() == 0)
    }

    @Test func insertingAndTrashingDoNotMarkTheIndex() throws {
        let directory = try TemporaryDirectory()
        let store = try openPrepared(directory)
        let id = try store.insert(entry("plan budżetu"))
        _ = try store.trash(id: id, at: start)
        #expect(try store.purgeTrashed(olderThan: start.addingTimeInterval(-1)) == 0)

        #expect(try store.read { try DictationStore.search.isClean($0) })
        #expect(
            try store.read {
                try Int.fetchOne($0, sql: "SELECT count(*) FROM dictation_fts_config WHERE k = 'secure-delete'")
            } == 0, "an update of a row does no extra work in the index")
    }

    @Test(.timeLimit(.minutes(1))) func theQueuedRebuildRunsByItselfOnceTheHistoryIsQuiet() async throws {
        let directory = try TemporaryDirectory()
        let clock = LintelTestSupport.TestClock()
        let rebuild = timed(clock)
        let store = try open(directory, cleanup: rebuild)
        _ = try store.count()
        #expect(
            await pollUntil("the first rebuild ended") {
                clock.advance(by: DeferredRebuild.recheck)
                return !rebuild.isWaiting
            })
        let id = try store.insert(entry("hasło \(secret)"))

        try store.delete([id])
        #expect(try store.count() == 0, "the entry is gone at once")
        #expect(await clock.waitForSleepers(1))
        clock.advance(by: DeferredRebuild.quiet)

        #expect(await pollUntil("rebuilt") { !rebuild.isWaiting })
        try expectGone(store, directory)
    }

    /// Going back to an older build and forward again: that build deletes without clearing the mark, so the database
    /// does it, and this build still rebuilds.
    @Test func aDeleteByAnEarlierBuildIsRebuiltAway() throws {
        let directory = try TemporaryDirectory()
        let store = try openPrepared(directory)
        try seed(store)
        let id = try store.insert(entry("hasło \(secret)", formatted: "Hasło \(secret).", at: 1))
        #expect(store.finishSearchCleanup() == nil)
        try store.close()

        let earlier = try openAsReleased(directory)
        try earlier.write { try $0.execute(sql: "DELETE FROM dictation_entry WHERE id = ?", arguments: [id]) }
        try earlier.close()
        #expect(wordsFound([secret.lowercased()], in: try pages(directory)) != [], "precondition")

        let back = try open(directory)
        #expect(try back.read { try !DictationStore.search.isClean($0) })
        #expect(back.finishSearchCleanup() == nil)
        try expectGone(back, directory)
    }

    @Test func aRebuildThatNeverRanIsDoneByTheNextOpen() throws {
        let directory = try TemporaryDirectory()
        let store = try openPrepared(directory)
        try store.delete([try store.insert(entry("hasło \(secret)"))])
        #expect(wordsFound([secret.lowercased()], in: try pages(directory)) != [], "precondition")
        try store.close()

        let reopened = try open(directory)
        #expect(reopened.finishSearchCleanup() == nil)
        try expectGone(reopened, directory)
    }

    @Test func aLaterOpenDoesNotRebuild() throws {
        let directory = try TemporaryDirectory()
        let first = try open(directory)
        try seed(first)
        #expect(first.finishSearchCleanup() == nil)
        func dump(_ store: DictationStore) throws -> [Data] {
            try store.read { try Data.fetchAll($0, sql: "SELECT block FROM dictation_fts_data ORDER BY id") }
        }
        let before = try dump(first)
        try first.close()
        let second = try openPrepared(directory)
        #expect(try dump(second) == before)
    }

    @Test func aNewerDatabaseIsLeftAsItIs() throws {
        let directory = try TemporaryDirectory()
        let released = try openAsReleased(directory)
        try released.delete([try released.insert(entry("hasło \(secret)"))])
        try released.write { try $0.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v99-later')") }
        try released.close()

        let store = try open(directory)
        #expect(store.finishSearchCleanup() == nil)
        #expect(wordsFound([secret.lowercased()], in: try pages(directory)) != [])
    }

    enum Damage: CaseIterable { case badPages, lostPages, badStructure }

    @Test(arguments: Damage.allCases) func aDamagedIndexDoesNotStopADelete(damage: Damage) throws {
        let directory = try TemporaryDirectory()
        let store = try openPrepared(directory)
        let one = try store.insert(entry("hasło \(secret) jeden"))
        try store.insert(entry("hasło \(secret) dwa"))
        try store.write { db in
            let change =
                switch damage {
                case .badPages: "UPDATE dictation_fts_data SET block = x'ffffffff' WHERE id > 10"
                case .lostPages: "DELETE FROM dictation_fts_data WHERE id > 10"
                case .badStructure: "UPDATE dictation_fts_data SET block = x'ffffffffffff' WHERE id = 10"
                }
            try db.execute(sql: change)
        }

        try store.delete([one])
        #expect(store.finishSearchCleanup() == nil)

        #expect(try store.count() == 1)
        #expect(try store.search(secret, limit: 5).count == 1)
        try store.write {
            try $0.execute(sql: "INSERT INTO dictation_fts(dictation_fts, rank) VALUES ('integrity-check', 1)")
        }
    }
}

/// A database written by the code of tag `v0.1.0-beta.2`: made-up entries, one deleted, test key.
@Suite struct DictationSearchIndexBetaTwoTests {
    private static let queries = ["budz", "żółć", "Łodzi", "spotkani", "harmonogram", "kiwi", secret, "nic"]

    private func results(_ store: DictationStore) throws -> [String] {
        try Self.queries.map { String(describing: try store.search($0, limit: 50)) }
    }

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
        let directory = try TemporaryDirectory()
        let fixture = try #require(
            Bundle.module.url(forResource: "dictation", withExtension: "sqlite", subdirectory: "Fixtures/beta2"))
        try FileManager.default.copyItem(at: fixture, to: directory.url.appending(path: DictationStore.fileName))
        #expect(wordsFound([secret.lowercased()], in: try pages(directory)) != [], "precondition")
        let released = try openAsReleased(directory)
        let kept = try released.read(rows)
        let found = try results(released)
        #expect(found.filter { $0 != "[]" }.count > 3, "precondition")
        try released.close()

        let store = try open(directory)
        // The open itself rebuilds nothing: it does not hold up the first read.
        #expect(wordsFound([secret.lowercased()], in: try pages(directory)) != [])
        #expect(try results(store) == found)
        #expect(store.finishSearchCleanup() == nil)
        #expect(wordsFound([secret.lowercased()], in: try pages(directory)) == [])
        #expect(try store.read(rows) == kept)
        #expect(try results(store) == found)
        try store.write {
            try $0.execute(sql: "INSERT INTO dictation_fts(dictation_fts, rank) VALUES ('integrity-check', 1)")
        }
    }
}

private struct Entry {
    var id: Int64
    var words: [String]
    var createdAt: Double
    var trashedAt: Double?
}

private final class History {
    let directory: TemporaryDirectory
    let cleaning: Bool
    var store: DictationStore
    var entries: [Entry] = []
    /// Words of deleted entries.
    var gone: Set<String> = []
    private var clock = 0.0

    /// `cleaning` false: the database as a released build keeps it.
    init(cleaning: Bool) throws {
        directory = try TemporaryDirectory()
        self.cleaning = cleaning
        store = try cleaning ? open(directory) : openAsReleased(directory)
    }

    func reopen() throws {
        try store.close()
        store = try cleaning ? open(directory) : openAsReleased(directory)
    }

    private func tick() -> Double {
        clock += 1
        return clock
    }

    func add(_ random: inout SeededHistory) throws {
        let raw = random.text(upTo: random.next(8) == 0 ? 1_200 : 60)
        let formatted = random.next(2) == 0 ? random.text(upTo: 60) : nil
        let at = tick()
        let id = try store.insert(entry(raw.text, formatted: formatted?.text, at: at))
        entries.append(Entry(id: id, words: raw.markers + (formatted?.markers ?? []), createdAt: at))
    }

    /// Recently deleted: the entry and its words stay.
    func trash(_ random: inout SeededHistory) throws {
        guard !entries.isEmpty else { return }
        let index = random.next(entries.count)
        if entries[index].trashedAt == nil {
            let at = tick()
            _ = try store.trash(id: entries[index].id, at: start.addingTimeInterval(at))
            entries[index].trashedAt = at
        } else {
            _ = try store.restore(ids: [entries[index].id])
            entries[index].trashedAt = nil
        }
    }

    func drop(_ indexes: Set<Int>) {
        for index in indexes.sorted(by: >) { gone.formUnion(entries.remove(at: index).words) }
    }

    /// One delete by one of the ways the app has. Returns whether anything was deleted.
    func delete(_ random: inout SeededHistory) throws -> Bool {
        guard !entries.isEmpty else { return false }
        var some: Set<Int> = [random.next(entries.count)]
        for _ in 0..<random.next(3) { some.insert(random.next(entries.count)) }
        let oldestFirst = entries.indices.sorted { entries[$0].createdAt < entries[$1].createdAt }
        switch random.next(30) == 0 ? 12 : random.next(12) {
        case 0, 1, 2, 3, 4, 5:
            try store.delete(some.map { entries[$0].id })
            drop(some)
        case 6, 7:
            let cutoff = entries[oldestFirst[random.next(min(3, oldestFirst.count))]].createdAt + 0.5
            _ = try store.applyRetention(cutoff: start.addingTimeInterval(cutoff), maximumCount: 10_000)
            drop(Set(entries.indices.filter { entries[$0].createdAt < cutoff }))
        case 8, 9:
            let live = oldestFirst.reversed().filter { entries[$0].trashedAt == nil }
            let keep = max(0, live.count - 1 - random.next(3))
            _ = try store.applyRetention(cutoff: .distantPast, maximumCount: keep)
            drop(Set(live.dropFirst(keep)))
        case 10, 11:
            for position in some where entries[position].trashedAt == nil {
                let at = tick()
                _ = try store.trash(id: entries[position].id, at: start.addingTimeInterval(at))
                entries[position].trashedAt = at
            }
            let cutoff = tick()
            _ = try store.purgeTrashed(olderThan: start.addingTimeInterval(cutoff))
            drop(Set(entries.indices.filter { entries[$0].trashedAt != nil }))
        default:
            try store.deleteAll()
            drop(Set(entries.indices))
        }
        return true
    }

    /// The deleted words a table or an index still holds, searched in every byte of the file.
    ///
    /// Searched in a compacted copy (`VACUUM`), so the result does not depend on how rows lie in pages. Everything a
    /// table or an index holds is still there.
    func leftovers() throws -> Set<String> {
        let bytes = try compactedPages()
        // The control of the search itself: words of entries that exist are found.
        let alive = Set(entries.flatMap(\.words))
        #expect(wordsFound(alive, in: bytes) == alive)
        return wordsFound(gone, in: bytes)
    }

    private func compactedPages() throws -> Data {
        let file = directory.url.appending(path: DictationStore.fileName)
        let copy = directory.url.appending(path: "compacted.sqlite")
        try? FileManager.default.removeItem(at: copy)
        try FileManager.default.copyItem(at: file, to: copy)
        let queue = try DatabaseFactory.openQueue(at: copy, key: keys().database, migrator: DictationStore.migrator)
        try queue.writeWithoutTransaction { try $0.execute(sql: "VACUUM") }
        try queue.close()
        let key = try keys().derived(info: "sqlcipher")
        return try decryptedPages(of: copy, key: key.withUnsafeBytes { Data($0) })
    }
}

@Suite(.serialized) struct DictationSearchIndexRandomHistoryTests {
    @Test(arguments: [1, 2, 3, 5, 8, 13] as [UInt64])
    func noWordOfADeletedEntryIsLeftInTheFile(seed: UInt64) throws {
        var random = SeededHistory(seed: seed)
        let history = try History(cleaning: true)
        for _ in 0..<30 { try history.add(&random) }
        for step in 0..<120 {
            switch random.next(11) {
            case 0, 1, 2, 3: try history.add(&random)
            case 4, 5: try history.trash(&random)
            case 6: try history.reopen()
            default:
                if try history.delete(&random) {
                    // The queued rebuild runs now, or the app is closed first and the next start does it.
                    if random.next(3) == 0 { try history.reopen() }
                    #expect(history.store.finishSearchCleanup() == nil)
                    let left = try history.leftovers()
                    #expect(left == [], "seed \(seed), step \(step)")
                    if !left.isEmpty { return }
                }
            }
        }
        try history.reopen()
        #expect(history.store.finishSearchCleanup() == nil)
        #expect(try history.leftovers() == [], "seed \(seed), at the end")
        for entry in history.entries where entry.trashedAt == nil {
            for word in entry.words {
                #expect(try history.store.search(word, limit: 5).map(\.id) == [entry.id], "seed \(seed)")
            }
        }
    }

    /// The control: without the rebuild the file does keep words of deleted rows, and the search finds them.
    @Test(arguments: [1, 2, 3] as [UInt64])
    func withoutTheCleanupTheSearchFindsDeletedWords(seed: UInt64) throws {
        var random = SeededHistory(seed: seed)
        let history = try History(cleaning: false)
        for _ in 0..<30 { try history.add(&random) }
        for _ in 0..<10 {
            let index = random.next(history.entries.count)
            try history.store.delete([history.entries[index].id])
            history.drop([index])
        }
        #expect(try history.leftovers() != [], "seed \(seed)")
        // And the next open by this build takes them out.
        try history.store.close()
        history.store = try open(history.directory)
        #expect(history.store.finishSearchCleanup() == nil)
        #expect(try history.leftovers() == [], "seed \(seed)")
    }
}
