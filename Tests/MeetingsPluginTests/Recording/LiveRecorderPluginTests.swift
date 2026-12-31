import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// The plugin's part of the notes explorer's live recording (step 2.3): `LintelPlugin.liveRecorder` exists
/// while the plugin is active, records through the same controller as the shortcut, and its lifecycle follows
/// the plugin's. Nothing real is captured, shown or stored.
@MainActor
@Suite struct LiveRecorderPluginTests {
    /// A plugin whose controller records with a scripted session and a manual clock.
    private func scriptedPlugin(
        _ harness: MeetingsHarness, behaviour: ScriptedSession.Behaviour = ScriptedSession.Behaviour(),
        onSession: @escaping @MainActor (ScriptedSession) -> Void = { _ in }
    ) -> MeetingsPlugin {
        let plugin = MeetingsPlugin(context: harness.context)
        let clock = ManualClock()
        plugin.adjustControllerDependencies = { dependencies in
            dependencies.authorizer = FakeAuthorizer(.granted)
            dependencies.speechModel = { .ready(modelID: "parakeet-ultra", folder: URL(filePath: "/tmp/lintel-model")) }
            dependencies.makeSession = { _ in
                let session = ScriptedSession(behaviour)
                onSession(session)
                return session
            }
            dependencies.clock = clock
            dependencies.shutdownTimeout = .seconds(5)
            dependencies.stateChanged = { ChangeSignal.shared.fire() }
        }
        return plugin
    }

    @Test func theLiveRecorderExistsOnlyWhileThePluginIsActive() async throws {
        let harness = try MeetingsHarness()
        let plugin = MeetingsPlugin(context: harness.context)
        #expect(plugin.liveRecorder == nil)
        try await plugin.activate()
        #expect(plugin.liveRecorder != nil)
        #expect(plugin.liveRecorder?.pluginID == "meetings")
        await plugin.deactivate()
        #expect(plugin.liveRecorder == nil)
    }

    @Test func aRecordingFromTheWindowRunsInTheControllerAndDeactivatingEndsTheStatusStream() async throws {
        let harness = try MeetingsHarness()
        let plugin = scriptedPlugin(harness)
        try await plugin.activate()
        let recorder = try #require(plugin.liveRecorder)
        let collector = StatusCollector(recorder.status())
        await waitForStep(collector) { $0 == .value(.idle) }
        try await recorder.start()
        #expect(plugin.controller?.phase == .recording)
        await plugin.deactivate()
        // `.idle` is the last value before every stream ends.
        await waitForStep(collector) { $0 == .ended }
        #expect(collector.steps.dropLast().last == .value(.idle))
    }

    @Test func theShortcutsRecordingReachesTheWindowStatus() async throws {
        let harness = try MeetingsHarness()
        let plugin = scriptedPlugin(harness)
        try await plugin.activate()
        let recorder = try #require(plugin.liveRecorder)
        // The command (`meetings.record`) starts the same controller; the window's status follows it instead of
        // starting a second recording.
        plugin.controller?.toggle()
        await eventually("the recording runs") { plugin.controller?.phase == .recording }
        #expect(plugin.liveRecorderAdapter.currentStatus != .idle)
        await #expect(throws: LiveRecordingFailure.alreadyRecording) { try await recorder.start() }
        await plugin.deactivate()
    }

    /// The plugin hands the recorder its own settings: both facts of `details()` come from the store.
    @Test(arguments: [true, false])
    func theDetailsFollowThePluginsSettings(on: Bool) async throws {
        let harness = try MeetingsHarness(settings: [
            "plugins.meetings.consentReminder": .bool(on), "plugins.meetings.notesEnabled": .bool(on),
        ])
        let plugin = scriptedPlugin(harness)
        try await plugin.activate()
        let recorder = try #require(plugin.liveRecorder)
        try await recorder.start()
        #expect(plugin.liveRecorderAdapter.currentDetails.remindsToTellOthers == on)
        #expect(plugin.liveRecorderAdapter.currentDetails.writesNotes == on)
        await plugin.deactivate()
        #expect(plugin.liveRecorderAdapter.currentDetails == LiveRecordingDetails())
    }

    /// The plugin wires the controller's question to the recorder: a window that says a refusal keeps the pill
    /// away, and the command's refusal is the pill's.
    @Test func aRefusalTheWindowSaysNeverReachesThePill() async throws {
        let harness = try MeetingsHarness()
        var behaviour = ScriptedSession.Behaviour()
        behaviour.startError = MeetingSessionError.noAudioInput
        let plugin = scriptedPlugin(harness, behaviour: behaviour)
        let hud = RecordingHUD()
        let scripted = plugin.adjustControllerDependencies
        plugin.adjustControllerDependencies = { dependencies in
            scripted?(&dependencies)
            dependencies.hud = hud
        }
        try await plugin.activate()
        let recorder = try #require(plugin.liveRecorder)
        await #expect(throws: LiveRecordingFailure.noAudioInput) {
            try await recorder.start(saysRefusal: { true })
        }
        #expect(!hud.states.contains(.problem(.noAudioInput)))
        plugin.controller?.toggle()
        await eventually("the pill's sentence") { hud.last == .problem(.noAudioInput) }
        await plugin.deactivate()
    }

    /// The plugin wires the controller's word on a discarded recording to the recorder.
    @Test(arguments: [false, true])
    func theRemovalOfADiscardedRecordingReachesTheRecorder(removed: Bool) async throws {
        let harness = try MeetingsHarness()
        let plugin = scriptedPlugin(harness)
        let scripted = plugin.adjustControllerDependencies
        plugin.adjustControllerDependencies = { dependencies in
            scripted?(&dependencies)
            // The row is what gives the recording its Notes key.
            dependencies.makeSession = { request in
                var behaviour = ScriptedSession.Behaviour()
                behaviour.meetingID =
                    (try? request.store.insertMeeting(
                        uuid: "wired", startedAt: Date(), speechModelID: request.modelID)) ?? 0
                behaviour.outcome = MeetingSessionOutcome(
                    result: .discarded, meetingID: nil, recordingRemoved: removed)
                return ScriptedSession(behaviour)
            }
        }
        try await plugin.activate()
        let recorder = try #require(plugin.liveRecorder)
        let key = NoteKey(pluginID: "meetings", id: "wired")
        let statuses = StatusCollector(recorder.status())
        try await recorder.start()
        await waitForStep(statuses) { if case .value(.recording) = $0 { true } else { false } }
        await recorder.stop(writeNotes: true)
        await waitForStep(statuses) { $0 == .value(.failed(key: key, reason: .discarded)) }
        #expect(recorder.confirmsRemoval(of: key) == removed)
        statuses.cancel()
        await plugin.deactivate()
    }

    @Test func stoppingWithoutNotesKeepsTheAutomaticNotesOffForThatMeeting() async throws {
        let harness = try MeetingsHarness()
        // The notes are on for a new install, so a saved meeting would queue its job by itself.
        #expect(harness.meetingsSettings.notesEnabled)
        let plugin = scriptedPlugin(harness)
        try await plugin.activate()
        let recorder = try #require(plugin.liveRecorder)
        try await recorder.start()
        await recorder.stop(writeNotes: false)
        // The meeting is saved without a notes job; the same call for another meeting does queue one.
        await eventually("the meeting was saved") { plugin.controller?.phase == .idle }
        #expect(plugin.notes.board.phase(of: 7) == nil)
        plugin.library.meetingReady(8)
        #expect(plugin.notes.board.phase(of: 8) == .queued)
        await plugin.deactivate()
    }

    @Test func deactivatingDuringAPendingStartAnswersItWithAnError() async throws {
        let harness = try MeetingsHarness()
        let authorizer = FakeAuthorizer(.notDetermined)
        let prompt = Latch()
        authorizer.holdAnswers(until: prompt)
        let plugin = MeetingsPlugin(context: harness.context)
        plugin.adjustControllerDependencies = { dependencies in
            dependencies.authorizer = authorizer
            dependencies.speechModel = {
                .ready(modelID: "parakeet-ultra", folder: URL(filePath: "/tmp/lintel-model"))
            }
            dependencies.makeSession = { _ in ScriptedSession() }
            dependencies.clock = ManualClock()
            dependencies.stateChanged = { ChangeSignal.shared.fire() }
        }
        try await plugin.activate()
        let recorder = try #require(plugin.liveRecorder)
        let recording = Task { try await recorder.start() }
        await eventually("the prompt") { authorizer.requests == 1 }
        // The plugin is switched off while the window's start waits: it gets an error, not a success for nothing.
        await plugin.deactivate()
        await #expect(throws: LiveRecordingFailure.other) { try await recording.value }
        prompt.open()
    }

    @Test func theCommandDuringAPendingStartCancelsIt() async throws {
        let harness = try MeetingsHarness()
        let starting = Latch()
        var behaviour = ScriptedSession.Behaviour()
        behaviour.startLatch = starting
        var session: ScriptedSession?
        let plugin = scriptedPlugin(harness, behaviour: behaviour) { session = $0 }
        try await plugin.activate()
        let recorder = try #require(plugin.liveRecorder)
        let recording = Task { try await recorder.start() }
        await eventually("the session is starting") { session?.startCount == 1 }
        // ⌃⌥M: the command reaches the controller, not the recorder, and the window still learns it was the user.
        let command = try #require(plugin.commands.first { $0.id == MeetingsUI.recordCommandID })
        await command.run()
        await #expect(throws: CancellationError.self) { try await recording.value }
        starting.open()
        await eventually("the meeting is over") { plugin.controller?.phase == .idle }
        await plugin.deactivate()
    }

    @Test func stoppingWithNotesLeavesTheAutomaticNotesOn() async throws {
        let harness = try MeetingsHarness()
        let plugin = scriptedPlugin(harness)
        try await plugin.activate()
        let recorder = try #require(plugin.liveRecorder)
        try await recorder.start()
        // The recorder's own stop is the same path as the shortcut's "Stop and Write Notes".
        await recorder.stop(writeNotes: true)
        await eventually("the meeting was saved") { plugin.controller?.phase == .idle }
        #expect(plugin.notes.board.phase(of: 7) == .queued)
        await plugin.deactivate()
    }
}
