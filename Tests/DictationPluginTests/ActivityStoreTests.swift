import Foundation
import GRDB
import LintelKit
import Synchronization
import Testing

@testable import DictationPlugin

/// `activity.sqlite` (spec `2026-12-23-start-screen`, "Numbers"): days, words and recorded time, nothing else.
@Suite struct ActivityStoreTests {
    private func file(_ directory: TemporaryDirectory, suffix: String = "") -> URL {
        directory.url.appending(path: DictationActivityStore.fileName + suffix)
    }

    private func mode(of url: URL) throws -> Int? {
        (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
    }

    @Test func dictationsAddUpPerDay() async throws {
        let directory = try TemporaryDirectory()
        let changes = Mutex(0)
        let store = activityStore(in: directory, changed: { changes.withLock { $0 += 1 } })
        try await store.count(activityEntry("one two three", durationMs: 4_000))
        try await store.count(activityEntry("um four", formatted: "Four five.", offset: 60, durationMs: 2_000))
        try await store.count(activityEntry("yesterday", offset: -86_400, durationMs: 1_000))
        // No word: nothing is counted, the time neither.
        try await store.count(activityEntry("  \n ", offset: 120, durationMs: 9_000))
        #expect(
            try await activityDays(store) == [
                ActivityDay(day: activityToday.adding(days: -1), words: 1, recordedMs: 1_000),
                ActivityDay(day: activityToday, words: 5, recordedMs: 6_000),
            ])
        #expect(try await store.days(from: activityToday, to: activityToday).map(\.words) == [5])
        #expect(changes.withLock { $0 } == 3)
    }

    @Test func noTextReachesTheFile() async throws {
        let directory = try TemporaryDirectory()
        let history = try ActivityHistory()
        try history.store.insert(activityEntry("qqfilledqq", offset: -60, target: "com.example.qqbundleqq"))
        let store = activityStore(in: directory, history: history.store)
        try await store.count(
            activityEntry("qqrawqq", formatted: "qqcleanqq text", target: "com.example.qqbundleqq"))
        #expect(try await activityDays(store).map(\.words) == [3])
        let written = try FileManager.default.contentsOfDirectory(atPath: directory.url.path)
        #expect(written.contains(DictationActivityStore.fileName))
        for name in written {
            let bytes = try Data(contentsOf: directory.url.appending(path: name))
            for sentinel in ["qqfilledqq", "qqrawqq", "qqcleanqq", "qqbundleqq", "parakeet"] {
                #expect(bytes.range(of: Data(sentinel.utf8)) == nil, "\(sentinel) is in \(name)")
            }
        }
    }

    /// The database and SQLite's rollback journal, which is there only while a transaction writes.
    @Test func theFileIsPrivate() async throws {
        let directory = try TemporaryDirectory()
        let store = activityStore(in: directory)
        try await store.count(activityEntry())
        #expect(try mode(of: file(directory)) == 0o600)
        try expectAPrivateJournal(in: directory)
        #expect(!FileManager.default.fileExists(atPath: file(directory, suffix: "-wal").path))
    }

    private func expectAPrivateJournal(in directory: TemporaryDirectory) throws {
        let queue = try DatabaseQueue(path: file(directory).path)
        defer { try? queue.close() }
        try queue.write { db in
            try db.execute(sql: "UPDATE activity_day SET words = words + 1")
            #expect(try mode(of: file(directory, suffix: "-journal")) == 0o600)
        }
    }

    @Test func oldDaysGoWhenADayIsWritten() async throws {
        let directory = try TemporaryDirectory()
        let store = activityStore(in: directory)
        try await store.count(activityEntry(offset: -401 * 86_400))
        try await store.count(activityEntry(offset: -400 * 86_400))
        #expect(try await activityDays(store).count == 2)
        try await store.count(activityEntry())
        #expect(
            try await activityDays(store).map(\.day) == [activityToday.adding(days: -400), activityToday])
    }

    @Test func clearKeepsTheFillMarker() async throws {
        let directory = try TemporaryDirectory()
        let history = try ActivityHistory()
        try history.store.insert(activityEntry(offset: -60))
        let changes = Mutex(0)
        let store = activityStore(in: directory, history: history.store, changed: { changes.withLock { $0 += 1 } })
        try await store.prepare()
        #expect(try await activityDays(store).count == 1)
        try await store.clear()
        #expect(try await activityDays(store).isEmpty)
        #expect(changes.withLock { $0 } == 1)
        #expect(try activityFillMarker(in: directory) == "done")
        // The cleared day is overwritten, not only unlinked.
        #expect(try Data(contentsOf: file(directory)).range(of: Data("2026-12-23".utf8)) == nil)
    }

    @Test func nothingIsFilledAgainAfterClear() async throws {
        let directory = try TemporaryDirectory()
        let history = try ActivityHistory()
        try history.store.insert(activityEntry(offset: -60))
        let first = activityStore(in: directory, history: history.store)
        try await first.clear()
        await first.close()
        let next = activityStore(
            in: directory, history: history.store, cutoff: activityCutoff.addingTimeInterval(3_600))
        try await next.prepare()
        #expect(try await activityDays(next).isEmpty)
    }

    /// Warsaw is one hour ahead of UTC in December: a dictation that ends at 00:00:30 belongs to the new day.
    @Test func aDictationOverMidnightBelongsToTheDayItEnded() async throws {
        let directory = try TemporaryDirectory()
        let store = activityStore(in: directory)
        let midnight: TimeInterval = 12 * 3_600
        try await store.count(activityEntry(offset: midnight - 30, durationMs: 20_000))
        try await store.count(activityEntry(offset: midnight + 30, durationMs: 90_000))
        #expect(
            try await activityDays(store) == [
                ActivityDay(day: activityToday, words: 3, recordedMs: 20_000),
                ActivityDay(day: activityToday.adding(days: 1), words: 3, recordedMs: 90_000),
            ])
    }

    @Test func aClosedStoreNeverMakesTheFileAgain() async throws {
        let directory = try TemporaryDirectory()
        let store = activityStore(in: directory)
        await store.close()
        await #expect(throws: DictationActivityError.closed) { try await store.count(activityEntry()) }
        await #expect(throws: DictationActivityError.closed) { try await store.prepare() }
        await #expect(throws: DictationActivityError.closed) { try await store.clear() }
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.url.path).isEmpty)
    }

    @Test func theSourceReadsTheStoreAndItsStreamsEndWithTheHub() async throws {
        let directory = try TemporaryDirectory()
        let hub = NoteChangeHub()
        let store = activityStore(in: directory, changed: { hub.notify() })
        let source = DictationActivitySource(store: store, hub: hub)
        #expect(source.pluginID == "dictation")
        var changes = source.changes().makeAsyncIterator()
        try await store.count(activityEntry())
        #expect(await changes.next() != nil)
        #expect(try await source.days(from: activityToday, to: activityToday).map(\.words) == [3])
        hub.finishAll()
        #expect(await changes.next() == nil)
    }
}
