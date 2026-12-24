import Foundation
import GRDB
import LintelKit
import LintelSpeech
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelApp
@testable import LintelProviders
@testable import MeetingsPlugin

/// Quitting while the host is still activating: nothing is activated from then on.
extension PluginHostTests {
    @Test func quittingDuringTheLaunchActivatesNoLaterPlugin() async {
        defer { env.tearDown() }
        HeldPlugin.reset(holdsActivation: true)
        let host = env.makeHost([HeldPlugin.self, CapturingAfterHeld.self])
        let launch = Task { await host.start() }
        await HeldPlugin.reached.wait("the first activation")

        await host.stopCapture()
        HeldPlugin.release.open()
        await launch.value

        #expect(!LifecycleLog.shared.events.contains("after.activate"))
        #expect(host.state(of: "after").map(isOff) == true)
        await host.stop()
    }

    @Test func quittingBetweenTheActivationTaskAndItsStartActivatesNothing() async {
        defer { env.tearDown() }
        // The storage directory is made just before the activation task.
        let files = HookedFileManager()
        let host = PluginHost(
            pluginTypes: [AlphaPlugin.self], makeContext: { env.environment.makeContext(for: $0) },
            settings: env.settings, fileManager: files)
        files.beforeDirectory = { host.closeForQuit() }

        await host.start()

        #expect(LifecycleLog.shared.events.isEmpty)
        #expect(host.state(of: "alpha").map(isOff) == true)
    }

    @Test func switchingOnAPluginWhileQuittingActivatesNothing() async {
        defer { env.tearDown() }
        let host = env.makeHost([BetaPlugin.self])
        await host.start()
        await host.stopCapture()

        await host.setEnabled(true, for: "beta")

        #expect(!LifecycleLog.shared.events.contains("beta.activate"))
        #expect(host.state(of: "beta").map(isOff) == true)
        #expect(host.isEnabled("beta"), "the choice is kept for the next start")
        await host.stop()
    }

    @Test func eraseDataUnderWayWhenQuittingEndsAndActivatesNothingAgain() async throws {
        defer { env.tearDown() }
        HeldPlugin.reset(holdsActivation: false)
        let host = env.makeHost([HeldPlugin.self])
        await host.start()
        let erasing = Task { try await host.eraseData(for: "held") }
        await HeldPlugin.reached.wait("the erase")

        await host.stopCapture()
        HeldPlugin.release.open()
        try await erasing.value

        #expect(LifecycleLog.shared.events.filter { $0 == "held.activate" }.count == 1)
        #expect(LifecycleLog.shared.events.contains("held.erased"))
        // Not started again, so what was erased is not made again either.
        #expect(host.entries.allSatisfy { !FileManager.default.fileExists(atPath: $0.storageDirectory.path) })
        #expect(host.state(of: "held").map(isOff) == true)
        await host.stop()
    }

    /// The real Meetings plugin over a meeting a provider owes notes to: quitting while an earlier plugin activates
    /// sends nothing, and the next start sends it once.
    @Test func quittingDuringTheLaunchSendsNoOwedNotes() async throws {
        defer { env.tearDown() }
        env.settings.setValue(.bool(true), forKey: "plugins.meetings.notesEnabled")
        env.settings.setValue(.string("claude-code"), forKey: "plugins.meetings.notesProvider")
        env.settings.setValue(.string("sonnet"), forKey: "plugins.meetings.notesProviderModel")
        // The seeding start looks at the provider's program too: it has a process of its own.
        OwedMeetings.process = OwedProcess()
        let id = try await owedMeeting()
        let process = OwedProcess()
        OwedMeetings.process = process

        HeldPlugin.reset(holdsActivation: true)
        let quit = env.makeHost([HeldPlugin.self, OwedMeetings.self])
        let launch = Task { await quit.start() }
        await HeldPlugin.reached.wait("the first activation")
        await quit.stopCapture()
        HeldPlugin.release.open()
        await launch.value
        await quit.stop()
        #expect(process.runs == 0 && process.probeRuns == 0)

        let next = env.makeHost([OwedMeetings.self])
        await next.start()
        let plugin = try #require(OwedMeetings.last)
        #expect(await pollUntil("the owed notes") { process.runs > 0 && !plugin.notes.isBusy })
        #expect(process.runs == 1)
        let store = try #require(plugin.library.store)
        let mark = try store.read { db in
            try Int.fetchOne(db, sql: "SELECT notes_awaiting_model FROM meeting WHERE id = ?", arguments: [id])
        }
        #expect(mark == 0)
        await next.stop()
    }

    /// A `ready` meeting with a transcript and a mark, in the database the next host opens.
    private func owedMeeting() async throws -> Int64 {
        let host = env.makeHost([OwedMeetings.self])
        await host.start()
        let store = try #require(OwedMeetings.last?.library.store)
        let id = try store.insertMeeting(uuid: "owed", startedAt: .now, speechModelID: "m", status: .ready)
        try store.insertSegment(
            meetingID: id, channel: .system, startMs: 1_000, endMs: 4_000,
            text: "Zatwierdzamy budżet na marketing bez zmian.")
        try store.markNotesOwed(id, mark: 2)
        await host.stop()
        return id
    }

    private func isOff(_ state: PluginState) -> Bool {
        if case .disabled = state { true } else { false }
    }
}

/// Holds its activation, or else its erase, until the test lets it go.
final class HeldPlugin: LintelPlugin {
    static let manifest = PluginManifest(id: "held", displayName: "Held", symbolName: "hourglass", order: 1)
    static var holdsActivation = true
    static var reached = LintelTestSupport.Latch()
    static var release = LintelTestSupport.Latch()

    static func reset(holdsActivation: Bool) {
        self.holdsActivation = holdsActivation
        reached = LintelTestSupport.Latch()
        release = LintelTestSupport.Latch()
    }

    init(context: PluginContext) {}

    func activate() async throws {
        LifecycleLog.shared.record("held.activate")
        guard Self.holdsActivation else { return }
        Self.reached.open()
        await Self.release.wait("the quit")
    }

    func deactivate() async {}

    func eraseData() async throws {
        Self.reached.open()
        await Self.release.wait("the quit")
        LifecycleLog.shared.record("held.erased")
    }
}

/// Activated after `HeldPlugin`.
final class CapturingAfterHeld: LintelPlugin {
    static let manifest = PluginManifest(id: "after", displayName: "After", symbolName: "circle", order: 2)

    init(context: PluginContext) {}

    func activate() async throws { LifecycleLog.shared.record("after.activate") }
    func deactivate() async {}
}

/// `MeetingsPlugin` over a provider process that only counts.
final class OwedMeetings: LintelPlugin {
    static let manifest = MeetingsPlugin.manifest
    static var process = OwedProcess()
    static var last: MeetingsPlugin?

    private let inner: MeetingsPlugin

    init(context: PluginContext) {
        var system = MeetingsSystem.standard
        let process = Self.process
        system.makeProviderRunner = { directory, _ in
            ProviderRunner(
                system: ProviderSystem(locator: QuietProviderLocator(), process: process),
                descriptors: [ProviderDescriptor.claudeCode.with(isolationVerified: true)],
                cachesDirectory: directory, gate: ProviderGate(), temporaryDirectory: TestDirectory.root)
        }
        inner = MeetingsPlugin(context: context, authorizer: nil, system: system)
        Self.last = inner
    }

    func activate() async throws { try await inner.activate() }
    func deactivate() async { await inner.deactivate() }
    func stopCapture() async { await inner.stopCapture() }
}

nonisolated final class OwedProcess: ProviderProcessRunning, Sendable {
    private let count = Mutex((content: 0, probes: 0))

    var runs: Int { count.withLock { $0.content } }
    var probeRuns: Int { count.withLock { $0.probes } }

    func runContent(_ spec: ProviderProcessSpec) async throws -> ProviderProcessOutput {
        count.withLock { $0.content += 1 }
        return Self.answer
    }

    func runProbe(_ spec: ProviderProcessSpec) async throws -> ProviderProcessOutput {
        count.withLock { $0.probes += 1 }
        return Self.answer
    }

    private static var answer: ProviderProcessOutput {
        ProviderProcessOutput(
            stdout: Data(#"{"type":"result","is_error":false,"result":"TITLE: Budget\nSUMMARY: Agreed."}"#.utf8),
            stderr: Data(), exitCode: 0, ending: .exited)
    }
}

/// Calls `beforeDirectory` once, when the host makes a plugin's storage directory.
nonisolated final class HookedFileManager: FileManager {
    nonisolated(unsafe) var beforeDirectory: (@MainActor () -> Void)?

    override func createDirectory(
        at url: URL, withIntermediateDirectories createIntermediates: Bool,
        attributes: [FileAttributeKey: Any]? = nil
    ) throws {
        if let hook = beforeDirectory {
            beforeDirectory = nil
            MainActor.assumeIsolated { hook() }
        }
        try super.createDirectory(
            at: url, withIntermediateDirectories: createIntermediates, attributes: attributes)
    }
}
