import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

@MainActor
@Suite struct MeetingsPluginTests {
    @Test func theManifestIsEnabledByDefaultAndComesAfterDictation() {
        let manifest = MeetingsPlugin.manifest
        #expect(manifest.id == "meetings")
        #expect(manifest.defaultEnabled)
        #expect(manifest.order > 40)
    }

    @Test func thePluginContributesTheRecordCommandTheSetupAndTheSettings() throws {
        let harness = try MeetingsHarness()
        let plugin = MeetingsPlugin(context: harness.context)
        #expect(plugin.requiredPermissions == [.microphone, .systemAudioRecording])
        #expect(
            plugin.commands.map(\.id) == ["meetings.record", "meetings.library", "meetings.hide-recording-message"])
        #expect(plugin.panelModes.map(\.id) == ["meetings.library"])
        #expect(plugin.onboardingSteps.map(\.id) == ["meetings.setup"])
        // Step 6.6f: the welcome page's line under the heading comes from the step, the view has the controls.
        let step = try #require(plugin.onboardingSteps.first)
        #expect(
            step.text.map { String(localized: $0) }
                == "Record meetings and get a transcript with the speakers told apart. By default everything runs on this Mac and nothing is uploaded."
        )
        #expect(plugin.searchSources.isEmpty)
        #expect(plugin.settingsPane() != nil)
    }

    /// Spec `2026-11-24-first-run-onboarding`, step 3.1: the step serves the meeting-notes goal and the plugin
    /// explains the call-audio permission in plain words. No UI reads either yet.
    @Test func theSetupStepServesMeetingNotesAndExplainsTheCallAudio() throws {
        let harness = try MeetingsHarness()
        let plugin = MeetingsPlugin(context: harness.context)
        let step = try #require(plugin.onboardingSteps.first)
        #expect(step.goal == .meetingNotes)
        #expect(
            plugin.permissionReason(for: .systemAudioRecording).map { String(localized: $0) }
                == "So notes include what the others say.")
        #expect(plugin.permissionReason(for: .microphone) == nil)
    }

    @Test func activatingOpensTheLibraryAndDeactivatingClosesIt() async throws {
        let harness = try MeetingsHarness()
        let plugin = MeetingsPlugin(context: harness.context)
        try await plugin.activate()
        #expect(plugin.library.status == .ready)
        #expect(plugin.library.retention.isRunning)
        await plugin.deactivate()
        await plugin.deactivate()
        #expect(plugin.library.status == .closed)
        #expect(!plugin.library.retention.isRunning)
        // Reactivating reopens the same library.
        try await plugin.activate()
        #expect(plugin.library.status == .ready)
        await plugin.deactivate()
    }

    /// A plugin whose controller records with scripted sessions and a manual clock.
    private func scriptedPlugin(
        _ harness: MeetingsHarness, behaviour: ScriptedSession.Behaviour, clock: ManualClock,
        sessions: Shared<[ScriptedSession]> = Shared([])
    ) -> MeetingsPlugin {
        let plugin = MeetingsPlugin(context: harness.context)
        plugin.adjustControllerDependencies = { dependencies in
            dependencies.authorizer = FakeAuthorizer(.granted)
            dependencies.speechModel = { .ready(modelID: "parakeet-ultra", folder: URL(filePath: "/tmp/lintel-model")) }
            dependencies.makeSession = { _ in
                let session = ScriptedSession(behaviour)
                sessions.update { $0.append(session) }
                return session
            }
            dependencies.clock = clock
            dependencies.shutdownTimeout = .seconds(5)
            dependencies.stateChanged = { ChangeSignal.shared.fire() }
        }
        return plugin
    }

    @Test(arguments: [true, false])
    func quittingAndSwitchingOffCloseTheInputsOfARecording(quitting: Bool) async throws {
        let harness = try MeetingsHarness()
        let sessions = Shared([ScriptedSession]())
        let plugin = scriptedPlugin(harness, behaviour: .init(), clock: ManualClock(), sessions: sessions)
        try await plugin.activate()
        let controller = try #require(plugin.controller)
        controller.start()
        await eventually("recording") { controller.phase == .recording }

        if quitting {
            await plugin.stopCapture()
        } else {
            await plugin.deactivate()
        }

        #expect(sessions.get().map(\.captureStopCount) == [1])
        if quitting { await plugin.deactivate() }
    }

    @Test func deactivatingWhileASessionOutlivesTheTimeoutKeepsTheLibraryOpenUntilItEnds() async throws {
        let harness = try MeetingsHarness()
        let clock = ManualClock()
        let release = Latch()
        var behaviour = ScriptedSession.Behaviour()
        behaviour.finishLatch = release
        let plugin = scriptedPlugin(harness, behaviour: behaviour, clock: clock)
        try await plugin.activate()
        let controller = try #require(plugin.controller)
        controller.start()
        await eventually("recording") { controller.phase == .recording }

        let deactivation = Task { @MainActor in await plugin.deactivate() }
        await eventually("waiting on the shutdown timeout") { clock.sleepers(for: .seconds(5)) == 1 }
        clock.advance(by: .seconds(5))
        await deactivation.value

        // The session is still processing: the library stays open and the meeting stays registered.
        #expect(plugin.library.status == .ready)
        #expect(plugin.library.liveMeetingIDs == [7])
        #expect(plugin.activity.isActive)
        #expect(plugin.controller == nil)
        #expect(plugin.lingeringController === controller)
        // The switched-off plugin still holds back an update relaunch while the session processes.
        #expect(plugin.busyReason == .processing)

        release.open()
        await eventually("the library closes once the session ended") { plugin.library.status == .closed }
        #expect(plugin.library.liveMeetingIDs.isEmpty)
        #expect(!plugin.activity.isActive)
        #expect(plugin.lingeringController == nil)
        #expect(plugin.busyReason == nil)
    }

    @Test func reactivatingWhileASessionLingersKeepsTheLibraryOpenAfterItEnds() async throws {
        let harness = try MeetingsHarness()
        let clock = ManualClock()
        let release = Latch()
        var behaviour = ScriptedSession.Behaviour()
        behaviour.finishLatch = release
        let plugin = scriptedPlugin(harness, behaviour: behaviour, clock: clock)
        try await plugin.activate()
        let first = try #require(plugin.controller)
        first.start()
        await eventually("recording") { first.phase == .recording }
        let deactivation = Task { @MainActor in await plugin.deactivate() }
        await eventually("waiting on the shutdown timeout") { clock.sleepers(for: .seconds(5)) == 1 }
        clock.advance(by: .seconds(5))
        await deactivation.value

        try await plugin.activate()
        release.open()
        await first.waitUntilEnded()
        // Nothing signals the release (the plugin's own task), so this looks again; `eventually` slept 60 s here.
        await eventuallyPolling("the lingering controller was released") { plugin.lingeringController == nil }
        #expect(plugin.library.status == .ready)
        await plugin.deactivate()
        #expect(plugin.library.status == .closed)
    }

    @Test func deactivatingWhileASessionEndsInTimeClosesTheLibrary() async throws {
        let harness = try MeetingsHarness()
        let plugin = scriptedPlugin(harness, behaviour: .init(), clock: ManualClock())
        try await plugin.activate()
        let controller = try #require(plugin.controller)
        controller.start()
        await eventually("recording") { controller.phase == .recording }
        await plugin.deactivate()
        #expect(plugin.library.status == .closed)
        #expect(plugin.lingeringController == nil)
        #expect(plugin.library.liveMeetingIDs.isEmpty)
    }

    @Test func eraseDataRemovesTheFolderAndTheKeychainItem() async throws {
        let harness = try MeetingsHarness()
        let plugin = MeetingsPlugin(context: harness.context)
        try await plugin.activate()
        try plugin.library.store?.insertMeeting(uuid: "a", startedAt: Date(), speechModelID: "m")
        let spool = harness.pluginDirectory.appending(path: "Spool/a", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: spool, withIntermediateDirectories: true)
        try Data("audio".utf8).write(to: spool.appending(path: "mic.spool"))
        #expect(harness.keychain.itemNames == ["com.lintelapp.meetings/master-key"])
        // The capture counters live in the same folder and go with it.
        try plugin.library.store?.captureCounters?.record(CaptureCounters())
        let counters = harness.pluginDirectory.appending(path: CaptureCountersStore.fileName)
        #expect(FileManager.default.fileExists(atPath: counters.path))

        await plugin.deactivate()
        try await plugin.eraseData()

        #expect(harness.keychain.itemNames.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: harness.pluginDirectory.path))
        // Erasing again, as the host does after it, is harmless.
        try await plugin.eraseData()
        // The next activation starts a fresh library with a new key.
        try await plugin.activate()
        #expect(plugin.library.status == .ready)
        #expect(try plugin.library.store?.meetingCount() == 0)
        await plugin.deactivate()
    }

    @Test func theLibraryNeverReachesTheRankingDatabase() async throws {
        let harness = try MeetingsHarness()
        let plugin = MeetingsPlugin(context: harness.context)
        try await plugin.activate()
        try plugin.library.store?.insertMeeting(uuid: "a", startedAt: Date(), speechModelID: "m")
        await plugin.deactivate()
        #expect(harness.usage.callCount == 0)
    }
}

@MainActor
@Suite struct MeetingsCommandTests {
    @Test func theRecordCommandHasTheContractedShortcutAndAppearsInTheMenu() throws {
        let harness = try MeetingsHarness()
        let plugin = MeetingsPlugin(context: harness.context)
        let command = try #require(plugin.commands.first)
        #expect(command.id == "meetings.record")
        #expect(command.defaultShortcut == KeyShortcut(key: "m", modifiers: [.control, .option]))
        #expect(command.showsInMenu)
        #expect(command.panelMode == nil)
        #expect(command.onKeyEvent == nil)
        #expect(command.symbolName != nil)
        // The settings pane has its recorder now that the command exists.
        #expect(plugin.settingsPane() != nil)
    }

    @Test func hideRecordingMessageAsksThePillAndHasNoDefaultShortcut() async throws {
        let harness = try MeetingsHarness()
        let hud = RecordingHUD()
        var system = MeetingsSystem.quiet
        system.makeHUD = { _ in hud }
        let plugin = MeetingsPlugin(context: harness.context, authorizer: nil, system: system)
        let command = try #require(plugin.commands.first { $0.id == "meetings.hide-recording-message" })
        #expect(command.defaultShortcut == nil && command.fallbackShortcut == nil)
        #expect(command.showsInMenu)
        await command.run()
        #expect(hud.dismissedMessages == 1)
    }

    @Test func theLibraryCommandOpensTheListModeWithoutAShortcut() throws {
        let harness = try MeetingsHarness()
        let plugin = MeetingsPlugin(context: harness.context)
        let command = try #require(plugin.commands.first { $0.id == "meetings.library" })
        #expect(command.panelMode == "meetings.library")
        #expect(command.defaultShortcut == nil)
        #expect(command.showsInMenu)
        #expect(command.onKeyEvent == nil)
        let mode = try #require(plugin.panelModes.first)
        #expect(mode.id == "meetings.library")
        #expect(mode.isListMode)
        #expect(mode.filters.map(\.id) == ["all", "withNotes", "needsAttention"])
        #expect(mode.makePreview != nil)
        #expect(mode.makeEmptyView != nil)
    }

    @Test func runningTheCommandBeforeActivationDoesNothing() async throws {
        let harness = try MeetingsHarness()
        let plugin = MeetingsPlugin(context: harness.context)
        await plugin.commands.first?.run()
        #expect(plugin.controller == nil)
        #expect(!plugin.activity.isActive)
    }

    @Test func activationCreatesTheControllerAndDeactivationDropsIt() async throws {
        let harness = try MeetingsHarness()
        let plugin = MeetingsPlugin(context: harness.context)
        try await plugin.activate()
        #expect(plugin.controller?.phase == .idle)
        await plugin.deactivate()
        #expect(plugin.controller == nil)
        #expect(plugin.library.status == .closed)
        // Reactivating works, and the library is not recording anything.
        try await plugin.activate()
        #expect(plugin.controller != nil)
        await plugin.deactivate()
    }
}
