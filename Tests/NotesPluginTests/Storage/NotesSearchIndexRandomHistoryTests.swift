import CommonCrypto
import Foundation
import GRDB
import LintelKit
import LintelPersistence
import Testing

@testable import NotesPlugin

// Random histories of `notes.sqlite`, then the words of deleted notes are looked for in every page of the file,
// decrypted. Made-up words only; the decrypted pages stay in memory.

/// Every page of the file, decrypted with the test key.
private func decryptedPages(_ url: URL, key: Data) throws -> Data {
    let file = try Data(contentsOf: url)
    var result = Data()
    for start in stride(from: 0, to: file.count, by: 4_096) {
        let page = Data(file[start..<start + 4_096])
        let body = Data(page[(start == 0 ? 16 : 0)..<4_016])
        let iv = Data(page[4_016..<4_032])
        var plain = Data(count: body.count)
        var moved = 0
        let status = plain.withUnsafeMutableBytes { out in
            body.withUnsafeBytes { input in
                iv.withUnsafeBytes { iv in
                    key.withUnsafeBytes { key in
                        CCCrypt(
                            CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), 0, key.baseAddress, key.count,
                            iv.baseAddress, input.baseAddress, input.count, out.baseAddress, out.count, &moved)
                    }
                }
            }
        }
        try #require(status == CCCryptorStatus(kCCSuccess) && moved == body.count)
        result.append(plain)
    }
    return result
}

/// The last eight letters of a word as one number.
private func tail(_ word: String) -> UInt64 { word.utf8.suffix(8).reduce(0) { $0 << 8 | UInt64($1) } }

/// Which of the words are anywhere in the bytes, whatever their case.
private func words(_ wanted: Set<String>, in bytes: Data) -> Set<String> {
    let tails = Dictionary(wanted.map { (tail($0), $0) }, uniquingKeysWith: { first, _ in first })
    var found: Set<String> = []
    var window: UInt64 = 0
    var letters = 0
    bytes.withUnsafeBytes { buffer in
        for byte in buffer {
            let lower = byte | 0x20
            guard lower >= 0x61 && lower <= 0x7A else {
                letters = 0
                continue
            }
            window = window << 8 | UInt64(lower)
            letters += 1
            if letters >= 8, let word = tails[window] { found.insert(word) }
        }
    }
    return found
}

/// A repeatable stream of choices and words.
private struct History {
    var state: UInt64

    mutating func next(_ bound: Int) -> Int {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int((state >> 33) % UInt64(bound))
    }

    mutating func marker() -> String {
        String((0..<14).map { _ in Character(UnicodeScalar(UInt8(97 + next(26)))) })
    }

    mutating func text(upTo length: Int) -> (text: String, markers: [String]) {
        let common = ["plan", "budżet", "Łódź", "żółć", "spotkanie", "harmonogram", "jutro", "klient", "wersja"]
        var parts = (0..<next(length) + 1).map { _ in common[next(common.count)] }
        let markers = (0..<next(3) + 1).map { _ in marker() }
        for word in markers { parts.insert(word, at: next(parts.count + 1)) }
        return (parts.joined(separator: " "), markers)
    }
}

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
        if cleaning { return try NotesStore.open(in: directory, keys: keys) }
        let queue = try DatabaseFactory.openQueue(
            at: directory.appending(path: NotesStore.fileName), key: keys.database, migrator: NotesStore.migrator)
        try queue.writeWithoutTransaction { try $0.execute(sql: "PRAGMA secure_delete = ON") }
        return NotesStore(database: queue)
    }

    func reopen() throws {
        try store.close()
        store = try Self.open(harness.directory, cleaning: cleaning)
    }

    /// The deleted words still found in the file or in what lies beside it.
    func leftovers() throws -> Set<String> {
        let key = try #require(MasterKeys(master: Data(repeating: 9, count: 32))).derived(info: "sqlcipher")
        let pages = try decryptedPages(file, key: key.withUnsafeBytes { Data($0) })
        // A committed transaction leaves no journal; one left behind could not be searched.
        for suffix in ["-journal", "-wal"] { #expect(!FileManager.default.fileExists(atPath: file.path + suffix)) }
        // The control of the search itself: words of documents that exist are found.
        let alive = Set(notes.flatMap(\.markers) + overlays.flatMap(\.markers))
        #expect(words(alive, in: pages) == alive)
        return words(gone, in: pages)
    }

    /// The words of trashed notes that the search index still holds.
    func trashedWordsInIndex() throws -> Set<String> {
        let wanted = Set(notes.filter(\.trashed).flatMap(\.markers))
        let blobs = try store.read { db in
            try Data.fetchAll(db, sql: "SELECT block FROM note_fts_data")
                + Data.fetchAll(db, sql: "SELECT term FROM note_fts_idx WHERE typeof(term) = 'blob'")
        }
        return words(wanted, in: Data(blobs.joined(separator: [0])))
    }

    func add(_ history: inout History) throws {
        made += 1
        let title = history.text(upTo: 5)
        let body = history.text(upTo: history.next(5) == 0 ? 1_500 : 200)
        let key = NoteKey(pluginID: "notes", id: "n\(made)")
        let ids = try store.insertDocument(.manual("n\(made)", body: body.text, title: title.text))
        notes.append(
            Note(docID: ids.docID, revisionID: ids.revisionID, key: key, title: title.markers, body: body.markers))
    }

    func addOverlay(_ history: inout History) throws {
        made += 1
        let body = history.text(upTo: 200)
        let state: NoteSourceState = history.next(2) == 0 ? .present : .detached
        let id = try store.insertDocument(.overlay("m\(made)", body: body.text, state: state)).docID
        overlays.append((id, state == .detached, body.markers))
    }

    func edit(_ history: inout History) throws {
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
    func move(_ history: inout History) throws {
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
    func delete(_ history: inout History) throws -> Bool {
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

@Suite struct NotesSearchIndexRandomHistoryTests {
    @Test(arguments: [1, 2, 3, 5, 8, 13] as [UInt64])
    func noWordOfADeletedNoteIsLeftInTheFile(seed: UInt64) throws {
        var history = History(state: seed)
        let library = try Library(cleaning: true)
        for _ in 0..<60 { try library.add(&history) }
        for step in 0..<90 {
            switch history.next(14) {
            case 0, 1, 2: try library.add(&history)
            case 3: try library.addOverlay(&history)
            case 4, 5: try library.edit(&history)
            case 6, 7:
                try library.move(&history)
                library.store.finishSearchCleanup()
                #expect(try library.trashedWordsInIndex() == [], "seed \(seed), step \(step)")
            case 8: try library.reopen()
            default:
                if try library.delete(&history) {
                    // Either the queued rebuild runs, or the app is closed before it does.
                    if history.next(3) == 0 { try library.reopen() } else { library.store.finishSearchCleanup() }
                    let left = try library.leftovers()
                    #expect(left == [], "seed \(seed), step \(step)")
                    if !left.isEmpty { return }
                }
            }
        }
        try library.reopen()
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
        var history = History(state: seed)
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
        #expect(try library.leftovers() == [], "seed \(seed)")
    }
}
