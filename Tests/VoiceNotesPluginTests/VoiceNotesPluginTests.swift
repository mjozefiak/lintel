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
    private let shell: FakeShell?
    nonisolated init(_ shell: FakeShell? = nil) { self.shell = shell }
    var frontmostApplicationPID: pid_t? { nil }
    func open(_ url: URL) async throws {
        shell?.urls.append(url)
        shell?.changed.ring()
    }
    func revealInFinder(_ urls: [URL]) {}
    var frontmostApplication: RunningApplication? { nil }
    func runningApplication(processIdentifier: pid_t) -> RunningApplication? { nil }
}

@MainActor private final class NoPermissions: PermissionsReader {
    nonisolated init() {}
    func status(of permission: Permission) -> PermissionStatus { .denied }
}

private final class Settings: SettingsStore {
    private let values: [String: String]

    init(_ values: [String: String]) {
        self.values = Dictionary(
            uniqueKeysWithValues: values.map { ("plugins.voicenotes.\($0.key)", $0.value) })
    }

    func value(forKey key: String) -> SettingValue? { values[key].map(SettingValue.string) }
    func setValue(_ value: SettingValue?, forKey key: String) {}
}

@MainActor
@Suite(.timeLimit(.minutes(5))) struct VoiceNotesPluginTests {
    private func plugin(_ h: VoiceHarness, clock: TestClock) -> VoiceNotesPlugin {
        VoiceNotesPlugin(context: context(h, clock: clock), runtime: VoiceFakes().runtime())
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
        // The pass queues the note for its words: the fake model is there, and hears none in this audio.
        await plugin.transcriber.drain()

        #expect(try store.note(failed)?.state == .noWords)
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

    /// Notes tells a changed set of sources by identity, so the plugin keeps one source; asking for it opens nothing.
    @Test func everyReadOfTheSourcesGivesTheSameOne() throws {
        let h = try VoiceHarness()
        let plugin = plugin(h, clock: TestClock())
        let first = try #require(plugin.noteSources.first) as AnyObject
        let second = try #require(plugin.noteSources.first) as AnyObject
        #expect(first === second)
        #expect(h.files().isEmpty)
        #expect(h.keychain.reads == 0 && h.keychain.writes == 0)
    }

    /// The source holds nothing but the library, so one kept from before serves after the plugin was switched off
    /// and on, and after Erase Data.
    @Test func theOneSourceServesEveryActivationAndAnErase() async throws {
        let h = try VoiceHarness()
        let plugin = plugin(h, clock: TestClock())
        try await plugin.activate()
        let source = try #require(plugin.noteSources.first)
        let uuid = try await h.record(plugin.library)

        await plugin.deactivate()
        await #expect(throws: VoiceNotesError.closed) {
            try await source.list(matching: nil, after: nil, limit: 10)
        }
        try await plugin.activate()
        let again = try await source.list(matching: nil, after: nil, limit: 10)
        #expect(again.items.map(\.id.id) == [VoiceNotesStore.name(uuid)])

        // As the host erases: switched off, the plugin's own part, its folder, switched on.
        await plugin.deactivate()
        try await plugin.eraseData()
        try FileManager.default.removeItem(at: h.directory)
        try await plugin.activate()
        #expect(try await source.list(matching: nil, after: nil, limit: 10).items.isEmpty)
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
        voiceContext(h, clock: clock)
    }
}

/// What the pill asks of the app: the Escape key, the note, the Models pane and System Settings.
@MainActor
final class FakeShell {
    /// Whether Escape can be claimed; `false` while somebody else holds it.
    var escapeFree = true
    private(set) var claims = 0
    private(set) var releases = 0
    private var onEscape: (@MainActor @Sendable () -> Void)?
    private(set) var notes: [NoteKey] = []
    private(set) var models: [String?] = []
    var urls: [URL] = []
    let changed = ChangeBell()

    nonisolated init() {}

    var holdsEscape: Bool { claims > releases }

    /// The global Escape, as the host delivers it to whoever claimed it.
    func pressEscape() { onEscape?() }

    fileprivate func claim(_ handler: @escaping @MainActor @Sendable () -> Void) -> EscapeKeyClaim {
        guard escapeFree, !holdsEscape else { return .inactive }
        claims += 1
        onEscape = handler
        let claim = claims
        return EscapeKeyClaim(isActive: true) { [self] in
            guard releases < claim else { return }
            releases = claim
            onEscape = nil
        }
    }

    fileprivate func open(_ note: NoteKey) -> Bool {
        notes.append(note)
        return true
    }

    fileprivate func openModel(_ id: String?) { models.append(id) }
}

/// The host's side of the plugin, with nothing real behind it.
@MainActor
func voiceContext(
    _ h: VoiceHarness, clock: TestClock, settings: [String: String] = [:], shell: FakeShell? = nil
) -> PluginContext {
    PluginContext(
        storageDirectory: h.directory,
        settings: PluginSettings(pluginID: "voicenotes", store: Settings(settings)),
        usage: NoUsage(), logger: Logger(subsystem: "tests", category: "voicenotes"), keychain: h.keychain,
        pasteboard: NoPasteboard(), events: NoEvents(), workspace: NoWorkspace(shell), permissions: NoPermissions(),
        clock: clock, claimEscapeKey: { shell?.claim($0) ?? .inactive }, openModels: { shell?.openModel($0) },
        openNote: { shell?.open($0) ?? false })
}
