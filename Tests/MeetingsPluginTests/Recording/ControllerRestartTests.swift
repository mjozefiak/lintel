import Foundation
import LintelSpeech
import Testing

@testable import MeetingsPlugin

/// However one meeting attempt ends (saved, refused, failed, cancelled, plugin off), the controller is idle
/// and the next one records.
@MainActor
@Suite(.endsControllerRigs) struct MeetingControllerRestartTests {
    enum Ending: CaseIterable, Sendable {
        case saved, discarded, notStarted, noFinishedEvent, endedByItself, endedWhileStarting, startFailed,
            stoppedWhileStarting, stoppedBeforeTheChecks, noModel, modelBeingRemoved, microphoneDenied,
            decisionDismissed, stoppedDuringThePrompt, systemAudioOnly, pluginOff, pluginOffBeforeTheSession
    }

    func end(_ ending: Ending, _ rig: ControllerRig) async throws {
        let controller = try #require(rig.controller)
        switch ending {
        case .saved, .discarded, .notStarted, .noFinishedEvent:
            if ending == .discarded { rig.behaviour.outcome = MeetingSessionOutcome(result: .discarded) }
            if ending == .notStarted { rig.behaviour.outcome = MeetingSessionOutcome(result: .notStarted) }
            rig.behaviour.omitsFinished = ending == .noFinishedEvent
            await rig.startRecording()
            controller.stop()
        case .endedByItself:
            await rig.startRecording()
            rig.session?.send(.finished(MeetingSessionOutcome(result: .incomplete)))
        case .endedWhileStarting:
            rig.behaviour.finishesDuringStart = true
            controller.start()
        case .startFailed:
            rig.behaviour.startError = MeetingSessionError.noAudioInput
            controller.start()
        case .stoppedWhileStarting:
            let latch = Latch()
            rig.behaviour.startLatch = latch
            controller.start()
            await eventually("the session starts") { rig.session?.startCount == 1 }
            controller.stop()
            latch.open()
        case .stoppedBeforeTheChecks:
            controller.toggle()
            controller.toggle()
        case .noModel:
            let lookup = rig.lookup
            rig.lookup = .missing
            controller.start()
            await eventually("refused") { controller.phase == .idle }
            rig.lookup = lookup
        case .modelBeingRemoved:
            rig.activity.beginModelRemoval()
            controller.start()
            rig.activity.endModelRemoval()
        case .microphoneDenied:
            rig.authorizer.set(.denied)
            rig.harness.settings.setValue(.bool(false), forKey: "plugins.meetings.systemAudio")
            controller.start()
            await eventually("refused") { controller.phase == .idle }
            rig.authorizer.set(.granted)
        case .decisionDismissed:
            rig.authorizer.set(.denied)
            controller.start()
            await eventually("asks") { controller.phase == .awaitingMicrophoneDecision }
            controller.perform(.dismiss)
            rig.authorizer.set(.granted)
        case .stoppedDuringThePrompt:
            let prompt = Latch()
            rig.authorizer.holdAnswers(until: prompt)
            rig.authorizer.set(.notDetermined)
            controller.start()
            await eventually("asks") { rig.hud.last == .allowMicrophone }
            controller.stop()
            prompt.open()
            rig.authorizer.set(.granted)
        case .systemAudioOnly:
            rig.authorizer.set(.denied)
            controller.start()
            await eventually("asks") { controller.phase == .awaitingMicrophoneDecision }
            controller.perform(.recordSystemAudioOnly)
            await eventually("recording") { controller.phase == .recording }
            controller.stop()
            rig.authorizer.set(.granted)
        case .pluginOff:
            await rig.startRecording()
            await controller.shutDown()
        case .pluginOffBeforeTheSession:
            controller.start()
            await controller.shutDown()
        }
        await eventually("idle again") { controller.phase == .idle }
    }

    @Test(arguments: Ending.allCases)
    func theNextMeetingRecords(after ending: Ending) async throws {
        let rig = try ControllerRig()
        try await end(ending, rig)
        #expect(!rig.activity.isActive)

        rig.behaviour = ScriptedSession.Behaviour()
        await rig.startRecording()
        #expect(rig.controller.phase == .recording)
        #expect(rig.activity.isActive)
    }
}
