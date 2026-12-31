import Foundation
import LintelSpeech
import Testing

@testable import MeetingsPlugin

/// Meetings and the app's one `RecordingClaim`: held from the start until the capture is over, with or without a
/// microphone, refused only while a voice note records, and unchanged next to a dictation.
@MainActor
@Suite(.endsControllerRigs) struct MeetingControllerClaimTests {
    private let refusesAVoiceNote = RecordingClaim.Refusal(holder: .meeting)

    @Test func theClaimIsHeldUntilTheCaptureIsOver() async throws {
        let rig = try ControllerRig()
        let latch = Latch()
        rig.behaviour.finishLatch = latch
        rig.controller.start()
        #expect(rig.claim.holder == .meeting)
        await eventually("recording") { rig.controller.phase == .recording }
        #expect(throws: refusesAVoiceNote) { try rig.claim.take(.voiceNote) }

        // Stopping: the tracks are not closed yet.
        rig.controller.stop()
        #expect(rig.claim.holder == .meeting)
        let shown = rig.hud.states.count
        rig.session?.send(.stateChanged(.finishing))
        await eventually("the finishing event is handled") { rig.hud.states.count > shown }
        #expect(rig.claim.holder == .meeting)
        rig.session?.send(.stateChanged(.processing))
        await eventually("the capture is over") { rig.claim.holder == nil }
        // What is left is processing: the meeting is not over, only the recording is.
        #expect(rig.controller.phase == .finishing)
        #expect(rig.activity.isActive)
        // Q7 of the voice notes spec: a note may be recorded while the meeting before it is processed.
        #expect(throws: Never.self) { _ = try rig.claim.take(.voiceNote) }
        latch.open()
        await eventually("idle") { rig.controller.phase == .idle }
        #expect(rig.claim.holder == nil)
    }

    /// A late start of the microphone may still open it: the meeting goes on to its end, the place stays taken.
    @Test(arguments: [false, true])
    func theClaimStaysWhileAnInputIsStillBeingOpened(meetingEnds: Bool) async throws {
        let rig = try ControllerRig()
        let latch = Latch()
        rig.behaviour.finishLatch = latch
        await rig.startRecording()
        let session = try #require(rig.session)
        session.openings.begin()

        rig.controller.stop()
        let shown = rig.hud.states.count
        session.send(.stateChanged(.processing))
        await eventually("the processing event is handled") { rig.hud.states.count > shown }
        #expect(rig.claim.holder == .meeting)
        if meetingEnds {
            latch.open()
            await eventually("idle") { rig.controller.phase == .idle }
            #expect(rig.claim.holder == .meeting)
        }

        session.openings.end()
        #expect(rig.claim.holder == nil)
        latch.open()
        await eventually("idle") { rig.controller.phase == .idle }
    }

    @Test func aMeetingWithoutAMicrophoneTakesItToo() async throws {
        let denied = try ControllerRig(access: .denied)
        denied.controller.start()
        await eventually("asks") { denied.controller.phase == .awaitingMicrophoneDecision }
        // A pending question records nothing.
        #expect(denied.claim.holder == nil)
        denied.controller.perform(.recordSystemAudioOnly)
        #expect(denied.claim.holder == .meeting)
        await eventually("recording") { denied.controller.phase == .recording }
        #expect(denied.requests.last?.recordsMicrophone == false)
        #expect(throws: refusesAVoiceNote) { try denied.claim.take(.voiceNote) }
    }

    @Test func aLostMicrophoneKeepsTheClaimWhileTheMeetingGoesOn() async throws {
        let rig = try ControllerRig()
        await rig.startRecording()
        rig.session?.send(.trackLost(.mic))
        await rig.drainEvents()
        #expect(rig.claim.holder == .meeting)
    }

    @Test(arguments: MeetingControllerRestartTests.Ending.allCases)
    func everyEndingGivesTheClaimBack(ending: MeetingControllerRestartTests.Ending) async throws {
        let rig = try ControllerRig()
        try await MeetingControllerRestartTests().end(ending, rig)
        #expect(rig.claim.holder == nil)
    }

    enum Entry: CaseIterable, Sendable {
        case shortcut, command, suggestion, systemAudioOnly
    }

    @Test(arguments: Entry.allCases)
    func nothingStartsWhileAVoiceNoteRecords(entry: Entry) async throws {
        var observed: [MeetingHUDState?] = []
        let rig = try ControllerRig(
            access: entry == .systemAudioOnly ? .denied : .granted, hudObserver: { observed.append($0) })
        if entry == .systemAudioOnly {
            rig.controller.start()
            await eventually("asks") { rig.controller.phase == .awaitingMicrophoneDecision }
        }
        let note = try rig.claim.take(.voiceNote)
        switch entry {
        case .shortcut: rig.controller.toggle()
        case .command: rig.controller.start()
        case .suggestion: rig.controller.start(fromSuggestionOf: "com.example.calls")
        case .systemAudioOnly: rig.controller.perform(.recordSystemAudioOnly)
        }
        #expect(rig.controller.phase == .idle)
        #expect(rig.sessions.isEmpty)
        #expect(!rig.activity.isActive)
        #expect(rig.claim.holder == .voiceNote)
        // The HUD says who records and its observer is told: a waiting live recorder is answered by that.
        #expect(rig.hud.states.last == .problem(.noteRecording))
        #expect(observed.last == .problem(.noteRecording))

        // The refused attempt left nothing behind.
        note.release()
        rig.authorizer.set(.granted)
        await rig.startRecording()
        #expect(rig.requests.last?.sourceBundleID == nil)
        #expect(rig.claim.holder == .meeting)
    }

    @Test func aMeetingStartsDuringADictationAsItDid() async throws {
        let rig = try ControllerRig()
        let dictation = try rig.claim.take(.dictation)
        await rig.startRecording()
        dictation.release()
        #expect(rig.claim.holder == .meeting)
        rig.controller.stop()
        await eventually("idle") { rig.controller.phase == .idle }
        #expect(rig.claim.holder == nil)
    }

    /// A second controller (the plugin switched on again while the first one still finishes) is turned away by
    /// the session gate: giving its own place back must not free the first one's.
    @Test func anAttemptThatFailsDoesNotFreeSomebodyElsesPlace() async throws {
        let claim = RecordingClaim()
        let first = try ControllerRig(claim: claim)
        first.behaviour.hangsOnFinish = true
        await first.startRecording()
        let second = try ControllerRig(claim: claim)
        second.behaviour.startError = MeetingSessionError.anotherSessionActive
        second.controller.start()
        await eventually("turned away") { second.controller.phase == .idle }
        #expect(claim.holder == .meeting)
        await second.controller.shutDown()
        #expect(claim.holder == .meeting)
    }

    @Test func aShutDownThatTimesOutKeepsTheClaimUntilTheCaptureEnds() async throws {
        let rig = try ControllerRig(shutdownTimeout: .seconds(5))
        let latch = Latch()
        rig.behaviour.finishLatch = latch
        await rig.startRecording()
        let shutDown = Task { await rig.controller.shutDown() }
        await eventually("waiting") { rig.session?.finishCount == 1 && rig.clock.sleepers > 0 }
        rig.clock.advance(by: .seconds(5))
        #expect(await shutDown.value == false)
        // The tracks may still be open.
        #expect(rig.claim.holder == .meeting)
        latch.open()
        await rig.controller.waitUntilEnded()
        #expect(rig.claim.holder == nil)
    }

    @Test func quickStartsAndStopsLeaveTheClaimFree() async throws {
        let rig = try ControllerRig()
        for round in 0..<60 {
            rig.controller.toggle()
            for _ in 0..<(round % 5) { await Task.yield() }
            rig.controller.toggle()
            await eventually("idle, round \(round)") { rig.controller.phase == .idle }
            #expect(rig.claim.holder == nil, "round \(round)")
        }
    }

    @Test func thePluginsShareTheAppsClaim() async throws {
        let rig = try ControllerRig()
        let dependencies = MeetingController.Dependencies(
            library: rig.library, settings: rig.harness.meetingsSettings, authorizer: rig.authorizer,
            activity: rig.activity, speechModel: { .missing }, makeSession: { _ in ScriptedSession() },
            hud: rig.hud, clock: rig.clock, openSettings: {}, openURL: { _ in })
        #expect(dependencies.claim === RecordingClaim.shared)
    }
}
