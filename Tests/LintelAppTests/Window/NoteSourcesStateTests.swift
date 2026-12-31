import AppKit
import Foundation
import LintelKit
import LintelPersistence
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelApp

extension PluginState {
    fileprivate var isActivating: Bool {
        if case .activating = self { true } else { false }
    }
}

private nonisolated struct SilentNoteSource: NoteSource {
    let pluginID: PluginID
    func list(matching: NormalizedQuery?, after: NoteCursor?, limit: Int) async throws -> NotePage { NotePage() }
    func exists(_ keys: [NoteKey]) async throws -> Set<NoteKey> { [] }
    func content(for key: NoteKey) async throws -> NoteContent? { nil }
    func delete(_ key: NoteKey) async throws {}
    func actions(for key: NoteKey) -> [NoteSourceAction] { [] }
    func makeChanges() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
}

/// What `SlowSourcePlugin` shares with its test.
private nonisolated final class SlowSourceControl: Sendable {
    let gate = Gate()
    let fails = Mutex(false)
    @MainActor var context: PluginContext?
    @MainActor var answerAtInit: NoteSourcesState?
}

private nonisolated enum SlowSourceControlKey: PluginServiceKey {
    static func make(context: PluginContext) -> SlowSourceControl { SlowSourceControl() }
}

/// Has a note source; its activation waits for the test, and fails when told to.
private final class SlowSourcePlugin: LintelPlugin {
    static let manifest = PluginManifest(id: "slowsource", displayName: "Slow", symbolName: "note", order: 2)
    private let control: SlowSourceControl

    init(context: PluginContext) {
        control = context.services.value(SlowSourceControlKey.self, for: context)
        control.context = context
        control.answerAtInit = context.noteSourcesState()
    }

    var noteSources: [any NoteSource] { [SilentNoteSource(pluginID: "slowsource")] }

    func activate() async throws {
        await control.gate.wait()
        if control.fails.withLock({ $0 }) { throw TestError.eraseFailed }
    }
}

/// Has a note source and cannot start.
private final class BrokenSourcePlugin: LintelPlugin {
    static let manifest = PluginManifest(id: "brokensource", displayName: "Broken", symbolName: "note", order: 1)
    init(context: PluginContext) {}
    var noteSources: [any NoteSource] { [SilentNoteSource(pluginID: "brokensource")] }
    func activate() async throws { throw TestError.eraseFailed }
}

/// Cannot start either, and has no notes: it must not hold up the first day.
private final class BrokenAppPlugin: LintelPlugin {
    static let manifest = PluginManifest(id: "brokenapp", displayName: "Broken app", symbolName: "app", order: 3)
    init(context: PluginContext) {}
    func activate() async throws { throw TestError.eraseFailed }
}

/// Spec `2026-12-23-start-screen`: `PluginContext.noteSourcesState` as the shell answers it, and the signal of
/// `noteSourcesChanged` when that answer moves.
@MainActor @Suite struct NoteSourcesStateTests {
    private func coordinator(_ rig: TestEnvironment, _ types: [any LintelPlugin.Type]) -> AppCoordinator {
        AppCoordinator(
            environment: rig.environment, pluginTypes: types, registrar: InMemoryHotkeyRegistrar(),
            occupiedShortcuts: { [] }, launchAtLogin: NoLaunchAtLogin())
    }

    private func control(_ rig: TestEnvironment) -> SlowSourceControl {
        rig.environment.services.value(
            SlowSourceControlKey.self, for: rig.environment.makeContext(for: SlowSourcePlugin.manifest))
    }

    /// The answer, and the number of sources, at each signal of `noteSourcesChanged`, from now on.
    private final class Signals {
        var answers: [NoteSourcesState] = []
        var sources: [Int] = []
    }

    private func watch(_ context: PluginContext) -> (Signals, Task<Void, Never>) {
        let changes = context.noteSourcesChanged()
        let signals = Signals()
        let task = Task { @MainActor in
            for await _ in changes {
                signals.answers.append(context.noteSourcesState())
                signals.sources.append(context.noteSources().count)
            }
        }
        return (signals, task)
    }

    @Test func beforeThePluginsStartItSaysStartingFromTheFirstCall() throws {
        let rig = try TestEnvironment()
        defer { rig.tearDown() }
        let coordinator = coordinator(rig, [SlowSourcePlugin.self])
        let control = control(rig)
        #expect(control.answerAtInit == .starting)
        #expect(control.context?.noteSourcesState() == .starting)
        withExtendedLifetime(coordinator) {}
    }

    @Test(arguments: [false, true])
    func theEndOfAStartIsSignalled(fails: Bool) async throws {
        let rig = try TestEnvironment()
        defer { rig.tearDown() }
        let coordinator = coordinator(rig, [SlowSourcePlugin.self])
        let control = control(rig)
        control.fails.withLock { $0 = fails }
        let start = Task { await coordinator.host.start() }
        #expect(await pollUntil("activating") { coordinator.host.state(of: "slowsource")?.isActivating == true })
        let context = try #require(control.context)
        #expect(context.noteSourcesState() == .starting)
        // Let the signal of `activating` itself pass before watching.
        for _ in 0..<20 { await Task.yield() }
        let (signals, watching) = watch(context)
        defer { watching.cancel() }

        control.gate.open()
        await start.value
        let expected: NoteSourcesState = fails ? .failed : .complete
        #expect(await pollUntil("the signal", guard: .seconds(5)) { signals.answers.last == expected })
    }

    @Test(arguments: [false, true])
    func switchingAPluginOffIsSignalled(hadFailed: Bool) async throws {
        let rig = try TestEnvironment()
        defer { rig.tearDown() }
        let coordinator = coordinator(rig, [SlowSourcePlugin.self])
        let control = control(rig)
        control.fails.withLock { $0 = hadFailed }
        control.gate.open()
        await coordinator.host.start()
        let context = try #require(control.context)
        #expect(context.noteSourcesState() == (hadFailed ? .failed : .complete))
        for _ in 0..<20 { await Task.yield() }
        let (signals, watching) = watch(context)
        defer { watching.cancel() }

        await coordinator.host.setEnabled(false, for: "slowsource")
        #expect(await pollUntil("the signal", guard: .seconds(5)) { signals.answers.last == .complete })
    }

    /// Switched on in Settings, and started again after a failure ("Try Again"): Start and Notes hear of both.
    @Test(arguments: [false, true])
    func switchingAPluginOnIsSignalled(hadFailed: Bool) async throws {
        let rig = try TestEnvironment()
        defer { rig.tearDown() }
        let coordinator = coordinator(rig, [SlowSourcePlugin.self])
        let control = control(rig)
        control.gate.open()
        control.fails.withLock { $0 = hadFailed }
        if !hadFailed { await coordinator.host.setEnabled(false, for: "slowsource") }
        await coordinator.host.start()
        let context = try #require(control.context)
        #expect(context.noteSourcesState() == (hadFailed ? .failed : .complete))
        #expect(context.noteSources().isEmpty)
        for _ in 0..<20 { await Task.yield() }
        let (signals, watching) = watch(context)
        defer { watching.cancel() }

        control.fails.withLock { $0 = false }
        await coordinator.host.setEnabled(true, for: "slowsource")
        #expect(
            await pollUntil("the signal with the source", guard: .seconds(5)) {
                signals.answers.last == .complete && signals.sources.last == 1
            })
    }

    @Test func onlyEnabledPluginsWithNoteSourcesCount() async throws {
        let rig = try TestEnvironment()
        defer { rig.tearDown() }
        control(rig).gate.open()
        let host = rig.makeHost([SlowSourcePlugin.self, BrokenAppPlugin.self, BrokenSourcePlugin.self])
        await host.setEnabled(false, for: "brokensource")
        await host.start()
        #expect(host.state(of: "brokenapp")?.isFailed == true)
        #expect(AppCoordinator.noteSourcesState(host) == .complete)
        await host.stop()
    }

    /// The answer reads `noteSources` of plugins that are not active (off, failed, not started yet).
    @Test func askingBeforeThePluginsStartOpensNothing() throws {
        QuietMeetings.install()
        let name = "lintel-sources-state-\(UUID().uuidString)"
        let root = FileManager.default.temporaryDirectory.appending(path: name, directoryHint: .isDirectory)
        try AppEnvironment.createPrivateDirectory(root, fileManager: .default)
        defer { try? FileManager.default.removeItem(at: root) }
        let keychain = CountingKeychain()
        let environment = AppEnvironment(
            dataRoot: root, cachesRoot: root.appending(path: "Caches", directoryHint: .isDirectory),
            settings: InMemorySettingsStore(), keychain: keychain, pasteboardName: NSPasteboard.Name(name),
            usage: InMemoryUsageRecorder(), registersGlobalHotkeys: false, fullDiskAccess: .denied)
        let host = PluginHost(
            pluginTypes: PluginRegistry.all, makeContext: { environment.makeContext(for: $0) },
            settings: environment.settings)

        #expect(AppCoordinator.noteSourcesState(host) == .starting)
        #expect(keychain.callCount == 0)
        for entry in host.entries where !entry.plugin.noteSources.isEmpty {
            #expect(!FileManager.default.fileExists(atPath: entry.storageDirectory.path))
        }
    }

    @Test func aFailureGoesBeforeAPluginThatStillStarts() async throws {
        let rig = try TestEnvironment()
        defer { rig.tearDown() }
        let host = rig.makeHost([BrokenSourcePlugin.self, SlowSourcePlugin.self])
        let start = Task { await host.start() }
        #expect(await pollUntil("activating") { host.state(of: "slowsource")?.isActivating == true })
        #expect(AppCoordinator.noteSourcesState(host) == .failed)
        control(rig).gate.open()
        await start.value
        await host.stop()
    }
}
