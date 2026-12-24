import Foundation
import GRDB
import LintelKit
import LintelPersistence
import LintelTestSupport
import Testing

@testable import NotesPlugin

// Random histories of `notes.sqlite`, then the words of deleted notes are looked for in every page of the file,
// decrypted. Made-up words only; the decrypted pages stay in memory.

private let start = Date(timeIntervalSince1970: 1_800_000_000)

private struct Note {
    var docID: Int64
    var revisionID: Int64
    var key: NoteKey
    var title: [String]
    var body: [String]
    var trashed = false
    var markers: [String] { title + body }
}

private final class Library {
    let harness: NotesHarness
    let cleaning: Bool
    var store: NotesStore
    var notes: [Note] = []
    var overlays: [(docID: Int64, detached: Bool, markers: [String])] = []
    /// Words of deleted documents, and words edited away.
    var gone: Set<String> = []
    private var made = 0

    private static var keys: NotesKeys {
        get throws { try NotesKeys(#require(MasterKeys(master: Data(repeating: 9, count: 32)))) }
    }

    /// `cleaning` false: the database as a released build keeps it, without the index option.
    init(cleaning: Bool) throws {
        harness = try NotesHarness()
        self.cleaning = cleaning
        try FileManager.default.createDirectory(at: harness.directory, withIntermediateDirectories: true)
        store = try Self.open(harness.directory, cleaning: cleaning)
    }

    private var file: URL { harness.directory.appending(path: NotesStore.fileName) }

    static func open(_ directory: URL, cleaning: Bool) throws -> NotesStore {
        if cleaning {
            // The gate stays busy, so the rebuild runs only when the history says so.
            return try NotesStore.open(
                in: directory, keys: keys,
                searchCleanup: DeferredRebuild(isBusy: { true }, sleep: { try await NeverClock().sleep(for: $0) }))
        }
        let queue = try DatabaseFactory.openQueue(
            at: directory.appending(path: NotesStore.fileName), key: keys.database, migrator: NotesStore.migrator)
        try queue.writeWithoutTransaction { try $0.execute(sql: "PRAGMA secure_delete = ON") }
        return NotesStore(database: queue)
    }

    func reopen() throws {
        try store.close()
        store = try Self.open(harness.directory, cleaning: cleaning)
    }

    /// The deleted words a table or an index still holds, searched in every byte of the file.
    ///
    /// Searched in a compacted copy (`VACUUM`), so the result does not depend on how rows lie in pages. Everything a
    /// table or an index holds is still there.
    func leftovers() throws -> Set<String> {
        let pages = try compactedPages()
        // A committed transaction leaves no journal; one left behind could not be searched.
        for suffix in ["-journal", "-wal"] { #expect(!FileManager.default.fileExists(atPath: file.path + suffix)) }
        // The control of the search itself: words of documents that exist are found.
        let alive = Set(notes.flatMap(\.markers) + overlays.flatMap(\.markers))
        #expect(wordsFound(alive, in: pages) == alive)
        return wordsFound(gone, in: pages)
    }

    private func compactedPages() throws -> Data {
        let copy = harness.directory.appending(path: "compacted.sqlite")
        try? FileManager.default.removeItem(at: copy)
        try FileManager.default.copyItem(at: file, to: copy)
        let queue = try DatabaseFactory.openQueue(at: copy, key: Self.keys.database, migrator: NotesStore.migrator)
        try queue.writeWithoutTransaction { try $0.execute(sql: "VACUUM") }
        try queue.close()
        let key = try #require(MasterKeys(master: Data(repeating: 9, count: 32))).derived(info: "sqlcipher")
        return try decryptedPages(of: copy, key: key.withUnsafeBytes { Data($0) })
    }

    /// The words of trashed notes that the search index still holds.
    func trashedWordsInIndex() throws -> Set<String> {
        let wanted = Set(notes.filter(\.trashed).flatMap(\.markers))
        let blobs = try store.read { db in
            try Data.fetchAll(db, sql: "SELECT block FROM note_fts_data")
                + Data.fetchAll(db, sql: "SELECT term FROM note_fts_idx WHERE typeof(term) = 'blob'")
        }
        return wordsFound(wanted, in: Data(blobs.joined(separator: [0])))
    }

    func add(_ history: inout SeededHistory) throws {
        made += 1
        let title = history.text(upTo: 5)
        let body = history.text(upTo: history.next(5) == 0 ? 1_500 : 200)
        let key = NoteKey(pluginID: "notes", id: "n\(made)")
        let ids = try store.insertDocument(.manual("n\(made)", body: body.text, title: title.text))
        notes.append(
            Note(docID: ids.docID, revisionID: ids.revisionID, key: key, title: title.markers, body: body.markers))
    }

    func addOverlay(_ history: inout SeededHistory) throws {
        made += 1
        let body = history.text(upTo: 200)
        let state: NoteSourceState = history.next(2) == 0 ? .present : .detached
        let id = try store.insertDocument(.overlay("m\(made)", body: body.text, state: state)).docID
        overlays.append((id, state == .detached, body.markers))
    }

    func edit(_ history: inout SeededHistory) throws {
        let live = notes.indices.filter { !notes[$0].trashed }
        guard !live.isEmpty else { return }
        let index = live[history.next(live.count)]
        let body = history.text(upTo: 200)
        let amended = try store.amendHead(
            docID: notes[index].docID, revisionID: notes[index].revisionID, body: body.text, blocksJSON: nil,
            now: start)
        #expect(amended)
        gone.formUnion(notes[index].body)
        notes[index].body = body.markers
    }

    private func drop(_ indexes: Set<Int>) {
        for index in indexes.sorted(by: >) { gone.formUnion(notes.remove(at: index).markers) }
    }

    /// Moves to Recently deleted, or back.
    func move(_ history: inout SeededHistory) throws {
        guard !notes.isEmpty else { return }
        var some: Set<Int> = [history.next(notes.count)]
        for _ in 0..<history.next(4) { some.insert(history.next(notes.count)) }
        switch history.next(30) == 0 ? 3 : [0, 1, 2, 4, 5][history.next(5)] {
        case 0, 1, 2:
            _ = try store.trashManualNotes(some.map { notes[$0].key }, at: start)
            for index in some { notes[index].trashed = true }
        case 3:
            _ = try store.trashAllManualNotes(at: start)
            for index in notes.indices { notes[index].trashed = true }
        default:
            _ = try store.restoreManualNotes(some.map { notes[$0].key })
            for index in some { notes[index].trashed = false }
        }
    }

    /// One permanent delete by one of the ways the app has. Returns whether anything was deleted.
    func delete(_ history: inout SeededHistory) throws -> Bool {
        switch history.next(8) {
        case 0, 1, 2, 3:
            guard !notes.isEmpty else { return false }
            var some: Set<Int> = [history.next(notes.count)]
            if history.next(3) == 0 {
                for _ in 0..<history.next(4) { some.insert(history.next(notes.count)) }
            }
            _ = try store.deleteManualNotes(some.map { notes[$0].key })
            drop(some)
        case 4:
            guard notes.contains(where: \.trashed), history.next(8) == 0 else { return false }
            _ = try store.applyRetention(now: start.addingTimeInterval(31 * 86_400), purgesTrash: true)
            drop(Set(notes.indices.filter { notes[$0].trashed }))
            // The same pass removes the copies of removed recordings that hold no writing of the user.
            gone.formUnion(overlays.filter(\.detached).flatMap(\.markers))
            overlays.removeAll(where: \.detached)
        default:
            guard !overlays.isEmpty else { return false }
            let index = history.next(overlays.count)
            if history.next(2) == 0 {
                try store.deleteDocument(overlays[index].docID)
            } else {
                _ = try store.deleteDocuments([overlays[index].docID])
            }
            gone.formUnion(overlays.remove(at: index).markers)
        }
        return true
    }
}

/// Seconds of computing per seed: on a thread of its own, so the rest of the run does not wait for it.
@Suite(.serialized, .ownThread) struct NotesSearchIndexRandomHistoryTests {
    @Test(arguments: [1, 2, 3, 5, 8, 13] as [UInt64])
    func noWordOfADeletedNoteIsLeftInTheFile(seed: UInt64) throws {
        #expect(OwnThreadTrait.isCurrent)
        var history = SeededHistory(seed: seed)
        let library = try Library(cleaning: true)
        for _ in 0..<60 { try library.add(&history) }
        for step in 0..<90 {
            switch history.next(14) {
            case 0, 1, 2: try library.add(&history)
            case 3: try library.addOverlay(&history)
            case 4, 5: try library.edit(&history)
            case 6, 7:
                try library.move(&history)
                #expect(library.store.finishSearchCleanup() == nil)
                #expect(try library.trashedWordsInIndex() == [], "seed \(seed), step \(step)")
            case 8: try library.reopen()
            default:
                if try library.delete(&history) {
                    // Either the queued rebuild runs, or the app is closed before it does.
                    if history.next(3) == 0 { try library.reopen() }
                    #expect(library.store.finishSearchCleanup() == nil)
                    let left = try library.leftovers()
                    #expect(left == [], "seed \(seed), step \(step)")
                    if !left.isEmpty { return }
                }
            }
        }
        try library.reopen()
        #expect(library.store.finishSearchCleanup() == nil)
        #expect(try library.leftovers() == [], "seed \(seed), at the end")
        for note in library.notes where !note.trashed {
            for word in note.markers {
                #expect(try library.store.search(word).count == 1, "seed \(seed)")
            }
        }
    }

    /// The control: the same kind of history without the cleanup does leave words, and the search finds them.
    @Test(arguments: [1, 2, 3] as [UInt64])
    func withoutTheCleanupTheSearchFindsDeletedWords(seed: UInt64) throws {
        var history = SeededHistory(seed: seed)
        let library = try Library(cleaning: false)
        for _ in 0..<12 { try library.add(&history) }
        for _ in 0..<3 {
            let note = library.notes.remove(at: 1)
            _ = try library.store.deleteManualNotes([note.key])
            library.gone.formUnion(note.markers)
        }
        #expect(try library.leftovers() != [], "seed \(seed)")
        // And the next open by this build takes them out.
        try library.store.close()
        library.store = try Library.open(library.harness.directory, cleaning: true)
        #expect(library.store.finishSearchCleanup() == nil)
        #expect(try library.leftovers() == [], "seed \(seed)")
    }
}
