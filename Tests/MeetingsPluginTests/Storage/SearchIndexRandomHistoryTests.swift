import Foundation
import GRDB
import LintelPersistence
import LintelTestSupport
import Testing

@testable import MeetingsPlugin

// Random histories of `meetings.sqlite`, then the words of deleted meetings are looked for in every page of the
// file, decrypted. Made-up words only; the decrypted pages stay in memory.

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
        if cleaning {
            // The gate stays busy, so the rebuild runs only when the history says so.
            return try MeetingsStore.open(
                in: directory.url, keys: testKeys(),
                searchCleanup: DeferredRebuild(isBusy: { true }, sleep: { try await NeverClock().sleep(for: $0) }))
        }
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

    /// The deleted words a table or an index still holds, searched in every byte of the file.
    ///
    /// Searched in a compacted copy (`VACUUM`), so the result does not depend on how rows lie in pages. Everything a
    /// table or an index holds is still there.
    func leftovers() throws -> Set<String> {
        let pages = try compactedPages()
        // A committed transaction leaves no journal; one left behind could not be searched.
        for suffix in ["-journal", "-wal"] { #expect(!FileManager.default.fileExists(atPath: file.path + suffix)) }
        // The control of the search itself: words of meetings that exist are found.
        let alive = Set(meetings.flatMap(\.markers))
        #expect(wordsFound(alive, in: pages) == alive)
        return wordsFound(gone, in: pages)
    }

    private func compactedPages() throws -> Data {
        let copy = directory.url.appending(path: "compacted.sqlite")
        try? FileManager.default.removeItem(at: copy)
        try FileManager.default.copyItem(at: file, to: copy)
        let queue = try DatabaseFactory.openQueue(at: copy, key: testKeys().database, migrator: MeetingsStore.migrator)
        try queue.writeWithoutTransaction { try $0.execute(sql: "VACUUM") }
        try queue.close()
        let key = try #require(MasterKeys(master: Data(repeating: 9, count: 32))).derived(info: "sqlcipher")
        return try decryptedPages(of: copy, key: key.withUnsafeBytes { Data($0) })
    }

    func drop(_ indexes: Set<Int>) {
        for index in indexes.sorted(by: >) { gone.formUnion(meetings.remove(at: index).markers) }
    }

    func add(_ history: inout SeededHistory) throws {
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

    func edit(_ history: inout SeededHistory) throws {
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
    func delete(_ history: inout SeededHistory) throws -> Bool {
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

/// Seconds of computing per seed: on a thread of its own, so the rest of the run does not wait for it.
@Suite(.serialized, .ownThread) struct MeetingSearchIndexRandomHistoryTests {
    @Test(arguments: [1, 2, 3, 5, 8, 13] as [UInt64])
    func noWordOfADeletedMeetingIsLeftInTheFile(seed: UInt64) throws {
        #expect(OwnThreadTrait.isCurrent)
        var history = SeededHistory(seed: seed)
        let library = try Library(cleaning: true)
        for _ in 0..<20 { try library.add(&history) }
        for step in 0..<80 {
            switch history.next(10) {
            case 0, 1, 2, 3: try library.add(&history)
            case 4, 5: try library.edit(&history)
            case 6: try library.reopen()
            default:
                if try library.delete(&history) {
                    // The queued rebuild runs now, or the app is closed first and the next start does it.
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
        var history = SeededHistory(seed: seed)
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
        #expect(library.store.finishSearchCleanup() == nil)
        #expect(try library.leftovers() == [], "seed \(seed)")
    }
}
