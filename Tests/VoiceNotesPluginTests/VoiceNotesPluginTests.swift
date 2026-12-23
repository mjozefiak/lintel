import Foundation
import LintelKit
import LintelTestSupport
import Testing
import os

@testable import VoiceNotesPlugin

private final class NoUsage: UsageRecorder {
    func recordUse(of key: ItemKey, queryPrefix: String?, at date: Date) async throws {
        Issue.record("voice notes never reach ranking.sqlite")
    }
    func stats(for keys: [ItemKey], queryPrefix: String?) async throws -> [ItemKey: UsageStats] { [:] }
}

@MainActor private final class NoPasteboard: PasteboardClient {
    nonisolated init() {}
    var changeCount: Int { 0 }
    func string() -> String? { nil }
    func setString(_ string: String) -> Int { 0 }
}

@MainActor private final class NoEvents: EventPoster {
    nonisolated init() {}
    func postPaste() throws(EventPosterError) {}
}

@MainActor private final class NoWorkspace: WorkspaceClient {
    nonisolated init() {}
    var frontmostApplicationPID: pid_t? { nil }
    func open(_ url: URL) async throws {}
    func revealInFinder(_ urls: [URL]) {}
    var frontmostApplication: RunningApplication? { nil }
    func runningApplication(processIdentifier: pid_t) -> RunningApplication? { nil }
}

@MainActor private final class NoPermissions: PermissionsReader {
    nonisolated init() {}
    func status(of permission: Permission) -> PermissionStatus { .denied }
}

private final class Settings: SettingsStore {
    func value(forKey key: String) -> SettingValue? { nil }
    func setValue(_ value: SettingValue?, forKey key: String) {}
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct VoiceNotesPluginTests {
    private func plugin(_ h: VoiceHarness, clock: TestClock) -> VoiceNotesPlugin {
        VoiceNotesPlugin(context: context(h, clock: clock))
    }

    @Test func theManifest() {
        let manifest = VoiceNotesPlugin.manifest
        #expect(manifest.id == "voicenotes")
        #expect(manifest.settingsGroup == .voice)
        #expect(manifest.defaultEnabled)
    }

    @Test func activationTouchesNoFileAndNoKeychain() async throws {
        let h = try VoiceHarness()
        let clock = TestClock()
        let plugin = plugin(h, clock: clock)
        #expect(h.keychain.reads == 0)
        let passes = CountLatch()
        plugin.maintenancePassFinished = { passes.increment() }
        try await plugin.activate()
        #expect(await passes.wait(atLeast: 1))
        #expect(plugin.noteSources.map(\.pluginID) == ["voicenotes"])
        #expect(plugin.settingsPane() == nil)
        await plugin.deactivate()
        #expect(h.files().isEmpty)
        #expect(h.keychain.reads == 0 && h.keychain.writes == 0)
    }

    @Test func theFirstPassRecoversAndSweepsAndLaterOnesSweepAgain() async throws {
        let h = try VoiceHarness()
        let first = h.library()
        let removed = try await h.record(first)
        try (try await h.storeOf(first)).remove([removed], at: h.now)
        let (crashed, keys) = try await first.beginRecording(autoArrange: false)
        try h.writeAudio(crashed, keys: keys, seconds: 3, closed: false)
        await first.close()

        let clock = TestClock()
        let plugin = plugin(h, clock: clock)
        let passes = CountLatch()
        plugin.maintenancePassFinished = { passes.increment() }
        try await plugin.activate()
        #expect(await passes.wait(atLeast: 1))
        #expect(!h.hasAudio(removed) && h.hasAudio(crashed))
        #expect(try (await h.storeOf(plugin.library)).note(crashed)?.endReason == "recovered")

        let later = try await h.record(plugin.library)
        try (try await h.storeOf(plugin.library)).remove([later], at: h.now)
        #expect(await clock.waitForSleepers(1))
        clock.advance(by: .seconds(3600))
        #expect(await passes.wait(atLeast: 2))
        #expect(!h.hasAudio(later))
        await plugin.deactivate()
    }

    /// A recording whose end could not be written (or whose "Discard" wrote nothing) does not stay "recording" until
    /// the next launch. One that is still running is left alone.
    @Test func everyPassClosesWhatCouldNotBeEndedAndLeavesARunningRecording() async throws {
        let h = try VoiceHarness()
        let clock = TestClock()
        let plugin = plugin(h, clock: clock)
        let passes = CountLatch()
        plugin.maintenancePassFinished = { passes.increment() }
        _ = try await h.record(plugin.library)
        try await plugin.activate()
        #expect(await passes.wait(atLeast: 1))

        let library = plugin.library
        let (failed, keys) = try await library.beginRecording(autoArrange: false)
        try h.writeAudio(failed, keys: keys, seconds: 2, closed: true)
        let (running, _) = try await library.beginRecording(autoArrange: false)
        let store = try await h.storeOf(library)
        try store.write { db in
            try db.execute(sql: "CREATE TRIGGER full BEFORE UPDATE ON voice_note BEGIN SELECT RAISE(ABORT, 'f'); END")
        }
        await #expect(throws: (any Error).self) {
            try await library.endRecording(failed, durationMs: 2_000, reason: .stopped)
        }
        try store.write { db in try db.execute(sql: "DROP TRIGGER full") }

        #expect(await clock.waitForSleepers(1))
        clock.advance(by: .seconds(3600))
        #expect(await passes.wait(atLeast: 2))

        #expect(try store.note(failed)?.state == .waiting)
        #expect(try store.note(failed)?.durationMs == 2_000)
        #expect(try store.note(running)?.state == .recording)
        await plugin.deactivate()
    }

    @Test func switchingOffEndsTheChangeStreamsAndOnAgainOpensAgain() async throws {
        let h = try VoiceHarness()
        let plugin = plugin(h, clock: TestClock())
        try await plugin.activate()
        let source = try #require(plugin.noteSources.first)
        let changes = source.makeChanges()
        let uuid = try await h.record(plugin.library)
        await plugin.deactivate()
        var seen = 0
        for await _ in changes { seen += 1 }
        #expect(seen == 1, "coalesced, and the stream ended")
        await #expect(throws: VoiceNotesError.closed) { try await source.exists([]) }
        try await plugin.activate()
        #expect(try (await h.storeOf(plugin.library)).note(uuid) != nil)
        await plugin.deactivate()
    }

    @Test func eraseDataRemovesTheKey() async throws {
        let h = try VoiceHarness()
        let plugin = plugin(h, clock: TestClock())
        _ = try await h.record(plugin.library)
        try await plugin.eraseData()
        #expect(h.keychain.itemNames.isEmpty)
    }

    private func context(_ h: VoiceHarness, clock: TestClock) -> PluginContext {
        PluginContext(
            storageDirectory: h.directory,
            settings: PluginSettings(pluginID: "voicenotes", store: Settings()),
            usage: NoUsage(), logger: Logger(subsystem: "tests", category: "voicenotes"), keychain: h.keychain,
            pasteboard: NoPasteboard(), events: NoEvents(), workspace: NoWorkspace(), permissions: NoPermissions(),
            clock: clock)
    }
}
