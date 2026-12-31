import Foundation
import GRDB
import LintelKit
import LintelPersistence
import LintelSpeech
import Synchronization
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

/// A dictation that ended just now, or `secondsAgo`: the running plugin counts and keeps by the real clock.
func finishedNow(
    _ text: String = "one two three", formatted: String? = nil, secondsAgo: TimeInterval = 0, durationMs: Int = 4_000
) -> DictationEntry {
    activityEntry(
        text, formatted: formatted, offset: Date().timeIntervalSince(activityCutoff) - secondsAgo,
        durationMs: durationMs)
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
    try activityFillMarker(inFolder: directory.url)
}

func activityFillMarker(inFolder folder: URL) throws -> String? {
    let queue = try DatabaseQueue(path: folder.appending(path: DictationActivityStore.fileName).path)
    defer { try? queue.close() }
    return try queue.read { db in try String.fetchOne(db, sql: "SELECT fill FROM activity_meta") }
}

/// The stored words per day, oldest first; empty without a file.
func storedWords(in folder: URL) throws -> [Int] {
    let path = folder.appending(path: DictationActivityStore.fileName).path
    guard FileManager.default.fileExists(atPath: path) else { return [] }
    let queue = try DatabaseQueue(path: path)
    defer { try? queue.close() }
    return try queue.read { db in try Int.fetchAll(db, sql: "SELECT words FROM activity_day ORDER BY day") }
}

/// The plugin of a harness with Start released (or not), and its numbers' file.
@MainActor
struct NumbersRig {
    let harness: DictationHarness
    let keychain: MemoryKeychain
    let plugin: DictationPlugin

    init(
        settings: [String: SettingValue] = [:], released: Bool = true,
        authorizer: any MicrophoneAuthorizer = FakeAuthorizer()
    ) throws {
        keychain = MemoryKeychain()
        harness = try DictationHarness(settings: settings, keychain: keychain)
        let base = harness.context
        let context = PluginContext(
            storageDirectory: base.storageDirectory, settings: base.settings, usage: base.usage, logger: base.logger,
            keychain: base.keychain, pasteboard: base.pasteboard, events: base.events, workspace: base.workspace,
            permissions: base.permissions, clock: base.clock, modelsDirectory: base.modelsDirectory,
            releasedFeatures: released ? [DictationNumbers.releaseFeature] : [])
        plugin = DictationPlugin(context: context, makeBuiltInLLM: nil, authorizer: authorizer)
    }

    var folder: URL { plugin.context.storageDirectory }
    var settings: DictationSettings { plugin.settings }
    var hasFile: Bool {
        FileManager.default.fileExists(atPath: folder.appending(path: DictationActivityStore.fileName).path)
    }
    /// Every stored word, over all days.
    func total() throws -> Int { try storedWords(in: folder).reduce(0, +) }

    /// Hands the entry to the plugin's own closure, as a finished dictation does, and waits for the count.
    func dictate(_ entry: DictationEntry = finishedNow()) async {
        plugin.controller?.historyRecorder(entry)
        await plugin.numbers?.written()
    }

    func tearDown() async {
        await plugin.deactivate()
        harness.tearDown()
    }
}

/// Runs its action inside the first wait of `activate()`: the first time the plugin asks for the microphone's state.
final class DictatesWhenAsked: MicrophoneAuthorizer {
    let action = Mutex<(@MainActor @Sendable () -> Void)?>(nil)

    func status() -> MicrophoneAccess {
        let pending = action.withLock { state in
            defer { state = nil }
            return state
        }
        if let pending { MainActor.assumeIsolated { pending() } }
        return .granted
    }

    func requestAccess() async -> Bool { true }
}
