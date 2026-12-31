import Foundation
import LintelKit
import LintelSpeech
import LintelTestSupport
import Testing

@testable import MeetingsPlugin

/// `LiveRecorder.details()` of the meetings: every fact the recording panel shows, read from the HUD's states, and
/// back to nothing once the recording is over. Nothing real is captured, shown or stored.
@MainActor
@Suite(.endsControllerRigs) struct LiveRecordingDetailsTests {
    /// What a running recording with the default settings says.
    private let running = LiveRecordingDetails(remindsToTellOthers: true, writesNotes: true)

    @Test func nothingIsSaidBeforeAndAfterARecording() async throws {
        let rig = try RecorderRig()
        #expect(rig.recorder.currentDetails == LiveRecordingDetails())
        try await rig.startRecording()
        #expect(rig.recorder.currentDetails == running)
        await rig.recorder.stop(writeNotes: true)
        await eventually("the meeting is saved") { rig.controller.controller.phase == .idle }
        #expect(rig.recorder.currentDetails == LiveRecordingDetails())
    }

    @Test func theReminderFollowsItsSettingAndStaysForTheWholeRecording() async throws {
        let rig = try RecorderRig()
        try await rig.startRecording()
        // The pill drops its line after 8 s; the panel's fact stays.
        await eventually("the reminder's timer") { rig.controller.clock.sleepers(for: .seconds(8)) == 1 }
        await rig.controller.advance(by: .seconds(8), firing: 1)
        #expect(rig.controller.hud.lastRecording?.showsConsent == false)
        #expect(rig.recorder.currentDetails.remindsToTellOthers)

        let silent = try RecorderRig(["plugins.meetings.consentReminder": .bool(false)])
        try await silent.startRecording()
        #expect(!silent.recorder.currentDetails.remindsToTellOthers)
        #expect(silent.recorder.currentDetails.writesNotes)
    }

    @Test func notesThatAreOffAreNotWritten() async throws {
        let rig = try RecorderRig(["plugins.meetings.notesEnabled": .bool(false)])
        try await rig.startRecording()
        #expect(!rig.recorder.currentDetails.writesNotes)
        #expect(rig.recorder.currentDetails.remindsToTellOthers)
    }

    @Test func aStopWithoutNotesSaysNoNotesWhileTheMeetingIsSaved() async throws {
        let rig = try RecorderRig()
        let release = Latch()
        rig.controller.behaviour.finishLatch = release
        try await rig.startRecording()
        await rig.recorder.stop(writeNotes: false)
        #expect(rig.recorder.currentDetails == LiveRecordingDetails(stage: .saving))
        release.open()
        await eventually("saved") { rig.controller.controller.phase == .idle }
        #expect(rig.recorder.currentDetails == LiveRecordingDetails())
    }

    @Test func theMicrophoneUsedInPlaceOfTheChosenOneIsNamedWhileItRecords() async throws {
        let rig = try RecorderRig()
        try await rig.startRecording()
        rig.controller.session?.send(.microphoneFallback(requested: "Studio", using: "Built-in"))
        await rig.drainEvents()
        #expect(
            rig.recorder.currentDetails.microphoneFallback
                == LiveRecordingDetails.MicrophoneFallback(chosen: "Studio", used: "Built-in"))
        // A microphone that records nothing is the status's warning, not a fallback.
        rig.controller.session?.send(.trackLost(.mic))
        await rig.drainEvents()
        #expect(rig.recorder.currentDetails.microphoneFallback == nil)
        rig.controller.session?.send(.trackResumed(.mic))
        rig.controller.session?.send(.microphoneFallback(requested: nil, using: "Built-in"))
        await rig.drainEvents()
        #expect(
            rig.recorder.currentDetails.microphoneFallback
                == LiveRecordingDetails.MicrophoneFallback(used: "Built-in"))
        rig.controller.session?.send(.trackUnavailable(.mic))
        await rig.drainEvents()
        #expect(rig.recorder.currentDetails.microphoneFallback == nil)
    }

    @Test func aRecordingOfTheOthersOnlyIsSaidToBeTheUsersChoice() async throws {
        let rig = try RecorderRig(access: .denied)
        rig.controller.controller.start()
        await eventually("the decision") { rig.controller.controller.phase == .awaitingMicrophoneDecision }
        rig.controller.controller.perform(.recordSystemAudioOnly)
        await eventually("recording") { rig.controller.controller.phase == .recording }
        await rig.drainEvents()
        #expect(rig.recorder.currentDetails.microphoneLeftOut)
    }

    @Test func aMicrophoneThatDidNotStartIsNotAChoice() async throws {
        let rig = try RecorderRig()
        try await rig.startRecording()
        rig.controller.session?.send(.trackUnavailable(.mic))
        await rig.drainEvents()
        #expect(!rig.recorder.currentDetails.microphoneLeftOut)
    }

    @Test func aFallbackThatEndsIsGone() async throws {
        let rig = try RecorderRig()
        try await rig.startRecording()
        rig.controller.session?.send(.microphoneFallback(requested: "Studio", using: "Built-in"))
        rig.controller.session?.send(.microphoneFallbackEnded)
        await rig.drainEvents()
        #expect(rig.recorder.currentDetails == running)
    }

    @Test func theStagesAfterTheEndSayWhatIsLeft() async throws {
        let rig = try RecorderRig()
        let release = Latch()
        rig.controller.behaviour.finishLatch = release
        try await rig.startRecording()
        await rig.recorder.stop(writeNotes: true)
        #expect(rig.recorder.currentDetails == LiveRecordingDetails(writesNotes: true, stage: .saving))
        rig.controller.session?.send(.replaying(remaining: 3))
        await eventually("transcribing") {
            rig.recorder.currentDetails.stage == .transcribing(remaining: 3)
        }
        rig.controller.session?.send(.replaying(remaining: 1))
        await eventually("one left") { rig.recorder.currentDetails.stage == .transcribing(remaining: 1) }
        rig.controller.session?.send(.stateChanged(.processing))
        let next: LiveRecordingDetails.Stage =
            rig.harness.meetingsSettings.diarization ? .recognisingSpeakers : .saving
        await eventually("closing") { rig.recorder.currentDetails.stage == next }
        release.open()
        await eventually("saved") { rig.controller.controller.phase == .idle }
        #expect(rig.recorder.currentDetails == LiveRecordingDetails())
    }

    @Test func everyProcessingStateHasItsStage() {
        #expect(MeetingsLiveRecorder.stage(.finishing) == .saving)
        #expect(MeetingsLiveRecorder.stage(.processing(.closing)) == .saving)
        #expect(MeetingsLiveRecorder.stage(.processing(.recognisingSpeakers)) == .recognisingSpeakers)
        #expect(MeetingsLiveRecorder.stage(.processing(.transcribing(remaining: 2))) == .transcribing(remaining: 2))
        #expect(MeetingsLiveRecorder.stage(.saved) == nil)
    }

    @Test func aRecordingThatRanOutOfDiskSaysSoWhileItIsSaved() async throws {
        let rig = try RecorderRig()
        let release = Latch()
        rig.controller.behaviour.finishLatch = release
        try await rig.startRecording()
        rig.controller.session?.send(.lowDisk)
        await rig.drainEvents()
        #expect(!rig.recorder.currentDetails.endedForLowDisk)
        // What the session does next by itself.
        rig.controller.session?.send(.stateChanged(.finishing))
        await eventually("saving") { rig.recorder.currentDetails.stage == .saving }
        #expect(rig.recorder.currentDetails.endedForLowDisk)
        rig.controller.session?.send(.finished(MeetingSessionOutcome(result: .ready, meetingID: 7)))
        await eventually("saved") { rig.controller.controller.phase == .idle }
        #expect(rig.recorder.currentDetails == LiveRecordingDetails())
        release.open()

        // The next recording starts clean, and one the user ends says nothing about the disk.
        rig.controller.behaviour.finishLatch = nil
        try await rig.startRecording()
        await rig.recorder.stop(writeNotes: true)
        #expect(!rig.recorder.currentDetails.endedForLowDisk)
    }

    @Test func aStartThatFailsLeavesNothingBehind() async throws {
        let rig = try RecorderRig()
        rig.controller.behaviour.startError = MeetingSessionError.noAudioInput
        await #expect(throws: LiveRecordingFailure.noAudioInput) { try await rig.recorder.start() }
        #expect(rig.recorder.currentDetails == LiveRecordingDetails())
    }

    @Test func theCommandsFailedStartLeavesNothingBehindEither() async throws {
        let rig = try RecorderRig()
        rig.controller.behaviour.startError = MeetingSessionError.noAudioInput
        rig.controller.controller.toggle()
        await eventually("refused") { rig.controller.hud.last == .problem(.noAudioInput) }
        #expect(rig.recorder.currentDetails == LiveRecordingDetails())
    }

    @Test func aStreamReplaysFollowsAndEndsWithTheEmptyValue() async throws {
        let rig = try RecorderRig()
        try await rig.startRecording()
        let collector = DetailsCollector(rig.recorder.details())
        await collector.wait { $0 == [.value(running)] }
        rig.controller.session?.send(.microphoneFallback(requested: "Studio", using: "Built-in"))
        let fallback = LiveRecordingDetails(
            remindsToTellOthers: true, writesNotes: true,
            microphoneFallback: .init(chosen: "Studio", used: "Built-in"))
        await collector.wait { $0.last == .value(fallback) }
        rig.recorder.detach()
        await collector.wait { $0.last == .ended }
        #expect(collector.steps == [.value(running), .value(fallback), .value(LiveRecordingDetails()), .ended])
    }

    @Test func aRecorderThatIsNotAttachedReplaysTheEmptyValueAndEnds() async throws {
        let rig = try RecorderRig()
        rig.recorder.detach()
        let collector = DetailsCollector(rig.recorder.details())
        await collector.wait { $0.last == .ended }
        #expect(collector.steps == [.value(LiveRecordingDetails()), .ended])
    }

    // MARK: The pill's fixes

    @Test func theMicrophoneIsStartedAgainOnlyWhileARecordingRuns() async throws {
        let rig = try RecorderRig()
        await rig.recorder.retryMicrophone()
        #expect(rig.controller.sessions.isEmpty)
        try await rig.startRecording()
        await rig.recorder.retryMicrophone()
        await eventually("the session is asked") { rig.controller.session?.retryCount == 1 }
        #expect(rig.controller.settingsOpened == 0)
    }

    @Test func theCallAudioFixOpensWhatThePillsButtonOpens() async throws {
        let rig = try RecorderRig()
        try await rig.startRecording()
        await rig.recorder.openCallAudioSettings()
        #expect(rig.controller.settingsOpened == 1)
        rig.controller.controller.perform(.openSettings)
        #expect(rig.controller.settingsOpened == 2)
        #expect(rig.controller.session?.retryCount == 0)
        rig.recorder.detach()
        await rig.recorder.openCallAudioSettings()
        await rig.recorder.retryMicrophone()
        #expect(rig.controller.settingsOpened == 2)
    }

    @Test func aControllerOfAnEarlierActivationChangesNothing() async throws {
        let rig = try RecorderRig()
        try await rig.startRecording()
        rig.recorder.hudChanged(.saved, from: UUID())
        rig.recorder.hudChanged(.finishing, from: UUID())
        #expect(rig.recorder.currentDetails == running)
    }
}

/// Reads a details stream in order; each step rings `changes`, so a test waits for the one it needs.
@MainActor
private final class DetailsCollector {
    enum Step: Equatable {
        case value(LiveRecordingDetails)
        case ended
    }

    private(set) var steps: [Step] = []
    private let changes = ChangeBell()

    init(_ stream: AsyncStream<LiveRecordingDetails>) {
        Task { @MainActor [weak self] in
            for await value in stream {
                self?.steps.append(.value(value))
                self?.changes.ring()
            }
            self?.steps.append(.ended)
            self?.changes.ring()
        }
    }

    func wait(sourceLocation: SourceLocation = #_sourceLocation, _ condition: @escaping ([Step]) -> Bool) async {
        await changes.wait("the details stream to answer", sourceLocation: sourceLocation) { condition(self.steps) }
    }
}
