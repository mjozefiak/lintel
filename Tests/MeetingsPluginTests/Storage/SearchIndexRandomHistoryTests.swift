import CommonCrypto
import Foundation
import GRDB
import LintelPersistence
import Testing

@testable import MeetingsPlugin

// Random histories of `meetings.sqlite`, then the words of deleted meetings are looked for in every page of the
// file, decrypted. Made-up words only; the decrypted pages stay in memory.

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

    /// A word of its own, to look for later.
    mutating func marker() -> String {
        String((0..<14).map { _ in Character(UnicodeScalar(UInt8(97 + next(26)))) })
    }

    /// Common words and one to three markers.
    mutating func text(upTo length: Int) -> (text: String, markers: [String]) {
        let common = ["plan", "budżet", "Łódź", "żółć", "spotkanie", "harmonogram", "jutro", "klient", "wersja"]
        var parts = (0..<next(length) + 1).map { _ in common[next(common.count)] }
        let markers = (0..<next(3) + 1).map { _ in marker() }
        for word in markers { parts.insert(word, at: next(parts.count + 1)) }
        return (parts.joined(separator: " "), markers)
    }
}

private struct Meeting {
    var id: Int64
    var uuid: String
    var ageInDays: Int
    var segments: [Int64: [String]] = [:]
    var title: [String] = []
    var notes: [String] = []
    var markers: [String] { title + notes + segments.values.flatMap { $0 } }
}

private final class Library {
    let directory: TemporaryDirectory
    let cleaning: Bool
    var store: MeetingsStore
    var meetings: [Meeting] = []
    /// Words of deleted meetings, and words edited away.
    var gone: Set<String> = []

    /// `cleaning` false: the database as a released build keeps it, without the index option.
    init(cleaning: Bool) throws {
        directory = try TemporaryDirectory()
        self.cleaning = cleaning
        store = try Self.open(directory, cleaning: cleaning)
    }

    private var file: URL { directory.url.appending(path: MeetingsStore.fileName) }

    static func open(_ directory: TemporaryDirectory, cleaning: Bool) throws -> MeetingsStore {
        if cleaning { return try MeetingsStore.open(in: directory.url, keys: testKeys()) }
        let queue = try DatabaseFactory.openQueue(
            at: directory.url.appending(path: MeetingsStore.fileName), key: testKeys().database,
            migrator: MeetingsStore.migrator)
        try queue.writeWithoutTransaction { try $0.execute(sql: "PRAGMA secure_delete = ON") }
        return MeetingsStore(database: queue)
    }

    func reopen() throws {
        try store.close()
        store = try Self.open(directory, cleaning: cleaning)
    }

    /// The deleted words still found in the file or in what lies beside it.
    func leftovers() throws -> Set<String> {
        let key = try #require(MasterKeys(master: Data(repeating: 9, count: 32))).derived(info: "sqlcipher")
        let pages = try decryptedPages(file, key: key.withUnsafeBytes { Data($0) })
        // A committed transaction leaves no journal; one left behind could not be searched.
        for suffix in ["-journal", "-wal"] { #expect(!FileManager.default.fileExists(atPath: file.path + suffix)) }
        // The control of the search itself: words of meetings that exist are found.
        let alive = Set(meetings.flatMap(\.markers))
        #expect(words(alive, in: pages) == alive)
        return words(gone, in: pages)
    }

    func drop(_ indexes: Set<Int>) {
        for index in indexes.sorted(by: >) { gone.formUnion(meetings.remove(at: index).markers) }
    }

    func add(_ history: inout History) throws {
        let uuid = history.marker()
        let age = history.next(20)
        let id = try store.insertMeeting(
            uuid: uuid, startedAt: Date().addingTimeInterval(-Double(age) * 86_400), speechModelID: "m",
            status: .ready)
        var meeting = Meeting(id: id, uuid: uuid, ageInDays: age)
        for position in 0..<history.next(history.next(4) == 0 ? 80 : 20) + 1 {
            let (text, markers) = history.text(upTo: 40)
            let segment = try store.insertSegment(
                meetingID: id, channel: .mic, startMs: position, endMs: position + 1, text: text)
            meeting.segments[segment] = markers
        }
        let title = history.text(upTo: 6)
        try store.setTitle(id, title: title.text)
        meeting.title = title.markers
        let notes = history.text(upTo: 300)
        try store.setNotes(id, markdown: notes.text, status: .ok)
        meeting.notes = notes.markers
        meetings.append(meeting)
    }

    func edit(_ history: inout History) throws {
        guard !meetings.isEmpty else { return }
        let index = history.next(meetings.count)
        let id = meetings[index].id
        switch history.next(3) {
        case 0:
            let title = history.text(upTo: 6)
            try store.setTitle(id, title: title.text)
            gone.formUnion(meetings[index].title)
            meetings[index].title = title.markers
        case 1:
            let notes = history.text(upTo: 300)
            try store.setNotes(id, markdown: notes.text, status: .ok)
            gone.formUnion(meetings[index].notes)
            meetings[index].notes = notes.markers
        default:
            let segments = meetings[index].segments.keys.sorted()
            let segment = segments[history.next(segments.count)]
            let text = history.text(upTo: 40)
            try store.setSegmentText(segment, text: text.text)
            gone.formUnion(meetings[index].segments[segment] ?? [])
            meetings[index].segments[segment] = text.markers
        }
    }

    /// One permanent delete by one of the ways the app has. Returns whether anything was deleted.
    func delete(_ history: inout History) throws -> Bool {
        guard !meetings.isEmpty else { return false }
        let now = Date()
        let index = history.next(meetings.count)
        var some: Set<Int> = [index]
        for _ in 0..<history.next(3) { some.insert(history.next(meetings.count)) }
        switch history.next(40) == 0 ? 11 + history.next(2) : history.next(11) {
        case 0, 1, 2, 3:
            #expect(try store.deleteMeeting(meetings[index].id, spool: NoSpoolMaintenance()))
            drop([index])
        case 4, 5, 6:
            try store.deleteMeetings(some.map { meetings[$0].id })
            drop(some)
        case 7, 8:
            for position in some {
                _ = try store.trash(uuid: meetings[position].uuid, at: now.addingTimeInterval(-40 * 86_400))
            }
            _ = try store.purgeTrashed(olderThan: now.addingTimeInterval(-30 * 86_400), excluding: [])
            drop(some)
        case 9, 10:
            let days = 16 + history.next(4)
            _ = try store.applyRetention(cutoff: now.addingTimeInterval(-Double(days) * 86_400 - 3_600))
            drop(Set(meetings.indices.filter { meetings[$0].ageInDays > days }))
        case 11:
            _ = try store.deleteFinishedMeetings(excluding: [meetings[index].id])
            drop(Set(meetings.indices).subtracting([index]))
        default:
            try store.deleteAll()
            drop(Set(meetings.indices))
        }
        return true
    }
}

@Suite struct MeetingSearchIndexRandomHistoryTests {
    @Test(arguments: [1, 2, 3, 5, 8, 13] as [UInt64])
    func noWordOfADeletedMeetingIsLeftInTheFile(seed: UInt64) throws {
        var history = History(state: seed)
        let library = try Library(cleaning: true)
        for _ in 0..<20 { try library.add(&history) }
        for step in 0..<80 {
            switch history.next(10) {
            case 0, 1, 2, 3: try library.add(&history)
            case 4, 5: try library.edit(&history)
            case 6: try library.reopen()
            default:
                if try library.delete(&history) {
                    // Either the queued rebuild runs, or the app is closed before it does.
                    if history.next(3) == 0 {
                        try library.reopen()
                    } else {
                        #expect(library.store.finishSearchCleanup())
                    }
                    let left = try library.leftovers()
                    #expect(left == [], "seed \(seed), step \(step)")
                    if !left.isEmpty { return }
                }
            }
        }
        try library.reopen()
        #expect(try library.leftovers() == [], "seed \(seed), at the end")
        for meeting in library.meetings {
            for word in meeting.title + meeting.notes {
                #expect(try library.store.searchNotes(word, limit: 5) == [meeting.id], "seed \(seed)")
            }
            for (segment, markers) in meeting.segments {
                for word in markers {
                    #expect(try library.store.searchSegments(word, limit: 5) == [segment], "seed \(seed)")
                }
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
            #expect(try library.store.deleteMeeting(library.meetings[1].id, spool: NoSpoolMaintenance()))
            library.drop([1])
        }
        #expect(try library.leftovers() != [], "seed \(seed)")
        // And the next open by this build takes them out.
        try library.store.close()
        library.store = try Library.open(library.directory, cleaning: true)
        #expect(try library.leftovers() == [], "seed \(seed)")
    }
}
