import Dispatch
import Foundation
import LintelKit
import LintelTestSupport
import Synchronization
import Testing

@testable import AppsPlugin

@Suite @MainActor struct AppsSettingsTests {
    func makeModel(_ directory: TemporaryDirectory, settings: MemorySettings = MemorySettings()) async
        -> AppsSettingsModel
    {
        let store = ActivityStore(directory: directory.url, now: VirtualTime().now, clock: NeverClock())
        await store.load()
        return AppsSettingsModel(settings: PluginSettings(pluginID: "apps", store: settings), store: store)
    }

    @Test func theToggleWritesTheSetting() async throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let settings = MemorySettings()
        let model = await makeModel(directory, settings: settings)
        #expect(model.suggestionsEnabled)
        var changes: [Bool] = []
        model.suggestionsChanged = { changes.append($0) }
        model.setSuggestionsEnabled(false)
        #expect(settings.value(forKey: "plugins.apps.suggestions.enabled") == .bool(false))
        #expect(!model.suggestionsEnabled)
        #expect(changes == [false])
        model.setSpotlightEnabled(false)
        #expect(settings.value(forKey: "plugins.apps.spotlight") == .bool(false))
    }

    /// Runs the seed on a private queue instead of the cooperative pool: the reader blocks its thread on
    /// purpose, and under `LIBDISPATCH_COOPERATIVE_POOL_STRICT=1` a blocked cooperative thread is never replaced,
    /// so every other task of the process (the main actor's resumptions included) would wait forever.
    final class OffPoolExecutor: SerialExecutor, TaskExecutor, @unchecked Sendable {
        private let queue = DispatchQueue(label: "LintelTests.AppsSettings.seed")

        func enqueue(_ job: consuming ExecutorJob) {
            let job = UnownedJob(job)
            queue.async { job.runSynchronously(on: self.asUnownedSerialExecutor()) }
        }

        func asUnownedSerialExecutor() -> UnownedSerialExecutor {
            UnownedSerialExecutor(ordinary: self)
        }
    }

    /// Blocks in the first read until the test releases it.
    final class BlockingReader: UsageDatesReader {
        let started = Latch()
        private let release = DispatchSemaphore(value: 0)

        /// Lets the held read return once the seed has been cancelled.
        func unblock() { release.signal() }

        func usedDates(of url: URL) -> [Date] {
            started.open()
            release.wait()
            return [Date(timeIntervalSince1970: 1_800_000_000)]
        }
    }

    @Test func clearingDuringTheSeedCancelsIt() async throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let time = VirtualTime()
        let model = await makeModel(directory)
        let reader = BlockingReader()
        let seeder = ActivitySeeder(store: model.store, reader: reader, now: time.now)
        let apps = [AppRecord(bundleIdentifier: "com.example.mail", path: "/Applications/Mail.app", name: "Mail")]
        let executor = OffPoolExecutor()
        let seed = Task.detached {
            try await withTaskExecutorPreference(executor) {
                try await seeder.run(apps: apps, spotlightEnabled: true)
            }
        }
        await reader.started.wait()
        model.willClearActivity = {
            seed.cancel()
            reader.unblock()
        }
        await model.clearActivity()
        await #expect(throws: CancellationError.self) { try await seed.value }
        #expect(model.store.snapshot.apps.isEmpty)
        #expect(model.store.snapshot.seededAt == ActivityStore.seedCleared)
    }

    @Test func clearingEmptiesTheStoreAndKeepsTheSeedAway() async throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let model = await makeModel(directory)
        await model.store.recordUse(of: "com.example.notes", at: Date(timeIntervalSince1970: 1_800_000_000))
        model.reload()
        #expect(model.hasActivity)
        await model.clearActivity()
        #expect(model.store.snapshot.apps.isEmpty)
        #expect(model.store.snapshot.seededAt == ActivityStore.seedCleared)
        #expect(!model.hasActivity)
        // The cleared state is on disk at once.
        let reopened = ActivityStore(directory: directory.url, now: VirtualTime().now, clock: NeverClock())
        await reopened.load()
        #expect(reopened.snapshot.seededAt == ActivityStore.seedCleared)
    }

    @Test func aNewerFileDisablesClearing() async throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let file = directory.url.appending(path: ActivityStore.fileName)
        let original = Data(#"{"version":7}"#.utf8)
        try original.write(to: file)
        let model = await makeModel(directory)
        #expect(model.isReadOnly)
        await model.clearActivity()
        #expect(try Data(contentsOf: file) == original)
    }

    @Test func hiddenAppsCanBeShownAgain() async throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let settings = MemorySettings()
        let model = await makeModel(directory, settings: settings)
        model.appName = { $0 == "com.example.mail" ? "Mail" : nil }
        var changes = 0
        model.resultsChanged = { changes += 1 }
        model.hide("com.example.mail")
        model.hide("com.example.gone")
        model.hide("com.example.mail")
        #expect(model.hidden == ["com.example.mail", "com.example.gone"])
        #expect(model.displayName(of: "com.example.mail") == "Mail")
        #expect(model.displayName(of: "com.example.gone") == "com.example.gone")
        model.restore("com.example.mail")
        #expect(settings.value(forKey: "plugins.apps.suggestions.hidden") == .stringArray(["com.example.gone"]))
        model.restore("com.example.gone")
        #expect(settings.value(forKey: "plugins.apps.suggestions.hidden") == nil)
        #expect(model.hidden.isEmpty)
        #expect(changes == 4)
    }
}
