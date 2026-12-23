import Foundation
import LintelKit
import Testing
import os

@testable import DictationPlugin

/// The one-time fill of the numbers from the history (spec `2026-12-23-start-screen`, "Existing users").
@Suite struct ActivityFillTests {
    @Test func theFillTakesLiveEntriesBeforeTheFileWasMade() async throws {
        let directory = try TemporaryDirectory()
        let history = try ActivityHistory()
        try history.store.insert(activityEntry("one two", offset: -60, durationMs: 1_000))
        try history.store.insert(activityEntry("um", formatted: "Three four five.", offset: -120, durationMs: 2_000))
        try history.store.insert(activityEntry("six", offset: -2 * 86_400, durationMs: 500))
        try history.store.insert(activityEntry("   ", offset: -180, durationMs: 9_000))
        let trashed = try history.store.insert(activityEntry("in the trash", offset: -240))
        _ = try history.store.trash(id: trashed, at: activityCutoff)
        try history.store.insert(activityEntry("made after the file", offset: 60))

        let store = activityStore(in: directory, history: history.store)
        try await store.prepare()
        #expect(
            try await activityDays(store) == [
                ActivityDay(day: activityToday.adding(days: -2), words: 1, recordedMs: 500),
                ActivityDay(day: activityToday, words: 5, recordedMs: 3_000),
            ])
        #expect(try activityFillMarker(in: directory) == "done")
    }

    /// The history inserts in a task of its own, so a dictation that ends right after the launch may be in it when
    /// the fill reads; the fill's limit keeps it for the count, in either order of the two calls.
    @Test(arguments: [true, false])
    func aDictationRightAfterTheFillCountsOnce(preparedFirst: Bool) async throws {
        let directory = try TemporaryDirectory()
        let history = try ActivityHistory()
        try history.store.insert(activityEntry("one two", offset: -60))
        let early = activityEntry("three four five", offset: 1)
        try history.store.insert(early)

        let store = activityStore(in: directory, history: history.store)
        if preparedFirst { try await store.prepare() }
        try await store.count(early)
        try await store.prepare()
        #expect(try await activityDays(store).map(\.words) == [5])
    }

    enum Closed: CaseIterable {
        case historyOff, historyLocked, countingOff
    }

    @MainActor @Test(arguments: Closed.allCases)
    func historyOffLockedOrCountingOffSkipsForGood(reason: Closed) async throws {
        let directory = try TemporaryDirectory()
        let historyDirectory = try TemporaryDirectory()
        let keychain = MemoryKeychain()
        let settingsStore = MemorySettingsStore()
        let settings = DictationSettings(PluginSettings(pluginID: "dictation", store: settingsStore))
        let history = DictationHistory(
            directory: historyDirectory.url, keychain: keychain, settings: settings, clock: ContinuousClock(),
            runsRetentionJob: false, logger: Logger(subsystem: "com.lintelapp.tests", category: "dictation"))
        history.open()
        try #require(history.store).insert(activityEntry(offset: -60))
        history.close()

        if reason == .historyOff { settings.setHistoryEnabled(false) }
        if reason == .historyLocked { keychain.state.withLock { $0.readError = .interactionNotAllowed } }
        history.open()
        defer { history.close() }

        let skipped = DictationActivityStore(
            directory: directory.url,
            fill: ActivityFill(cutoff: activityCutoff, history: history, countsWords: reason != .countingOff),
            timeZone: { activityTimeZone })
        try await skipped.prepare()
        #expect(try await activityDays(skipped).isEmpty)
        #expect(try activityFillMarker(in: directory) == "skipped")
        await skipped.close()

        // Later everything is on and open: still nothing comes from the history.
        history.close()
        settings.setHistoryEnabled(true)
        keychain.state.withLock { $0.readError = nil }
        history.open()
        #expect(history.status == .ready)
        let later = DictationActivityStore(
            directory: directory.url,
            fill: ActivityFill(cutoff: activityCutoff, history: history, countsWords: true),
            timeZone: { activityTimeZone })
        try await later.prepare()
        #expect(try await activityDays(later).isEmpty)
    }

    @Test func aHistoryThatClosedMeanwhileSkipsTheFill() async throws {
        let directory = try TemporaryDirectory()
        let history = try ActivityHistory()
        try history.store.insert(activityEntry(offset: -60))
        try history.store.close()
        let store = activityStore(in: directory, history: history.store)
        try await store.count(activityEntry())
        #expect(try await activityDays(store).map(\.words) == [3])
        #expect(try activityFillMarker(in: directory) == "skipped")
    }
}
