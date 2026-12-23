import Foundation
import GRDB
import LintelKit
import LintelPersistence
import Testing

@testable import DictationPlugin

/// The moment the fixtures' numbers begin: 2026-12-23 12:00 in Warsaw.
let activityCutoff = Date(timeIntervalSince1970: 1_798_023_600)
let activityTimeZone = TimeZone(identifier: "Europe/Warsaw") ?? .gmt
let activityToday = CalendarDay(year: 2026, month: 12, day: 23)

/// A dictation ended `offset` seconds after the numbers begin (negative: before).
func activityEntry(
    _ text: String = "one two three", formatted: String? = nil, offset: TimeInterval = 0, durationMs: Int = 4_000,
    target: String? = "com.apple.TextEdit"
) -> DictationEntry {
    DictationEntry(
        createdAt: activityCutoff.addingTimeInterval(offset), durationMs: durationMs, rawText: text,
        formattedText: formatted, formatMode: formatted == nil ? .raw : .clean,
        formatStatus: formatted == nil ? .none : .ok, detectedLanguages: "en", speechModelID: "parakeet-ultra",
        formatterModel: nil, targetBundleID: target, pasteResult: .pasted)
}

/// A history over a folder that lives as long as the fixture.
struct ActivityHistory {
    let directory: TemporaryDirectory
    let store: DictationStore

    init() throws {
        directory = try TemporaryDirectory()
        let keys = try #require(MasterKeys(master: Data(repeating: 7, count: 32)))
        store = try DictationStore.open(in: directory.url, keys: keys)
    }
}

func activityStore(
    in directory: TemporaryDirectory, history: DictationStore? = nil, cutoff: Date = activityCutoff,
    changed: @escaping @Sendable () -> Void = {}
) -> DictationActivityStore {
    DictationActivityStore(
        directory: directory.url, fill: ActivityFill(cutoff: cutoff, history: history),
        timeZone: { activityTimeZone }, changed: changed)
}

func activityDays(_ store: DictationActivityStore) async throws -> [ActivityDay] {
    try await store.days(
        from: CalendarDay(year: 2000, month: 1, day: 1), to: CalendarDay(year: 2100, month: 1, day: 1))
}

/// The `fill` value of the file's `activity_meta` row.
func activityFillMarker(in directory: TemporaryDirectory) throws -> String? {
    let queue = try DatabaseQueue(path: directory.url.appending(path: DictationActivityStore.fileName).path)
    defer { try? queue.close() }
    return try queue.read { db in try String.fetchOne(db, sql: "SELECT fill FROM activity_meta") }
}
