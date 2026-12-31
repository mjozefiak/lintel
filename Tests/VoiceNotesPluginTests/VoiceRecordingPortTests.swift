import Foundation
import LintelKit
import LintelSpeech
import LintelTestSupport
import Testing

@testable import VoiceNotesPlugin

/// The port of the Record button: what it says, and what starting and stopping through it do.
@MainActor
@Suite(.timeLimit(.minutes(5))) struct VoiceRecordingPortTests {
    /// Reads until `expected`: the stream keeps only the newest state.
    private func wait(
        _ states: inout AsyncStream<VoiceRecordingState>.Iterator, for expected: VoiceRecordingState
    ) async {
        while let state = await states.next(isolation: #isolation) {
            if state == expected { return }
        }
        Issue.record("the stream ended without the state")
    }

    @Test func aRecordingStartedAndStoppedThroughThePortGivesItsKey() async throws {
        let rig = try VoiceRig()
        let port = try #require(rig.plugin.voiceRecorder)
        var states = port.states().makeAsyncIterator()
        await wait(&states, for: .idle)

        await port.start()
        await wait(&states, for: .recording)
        let uuid = try #require(await rig.status().note)
        await rig.push(seconds: 2)
        let key = await port.stop()

        #expect(key == NoteKey(pluginID: "voicenotes", id: VoiceNotesStore.name(uuid)))
        await wait(&states, for: .idle)
        #expect(try await rig.note(uuid)?.durationMs == 2_000)
    }

    @Test(arguments: [(RecordingClaim.Holder.meeting, VoiceRecordingState.Other.meeting), (.dictation, .dictation)])
    func theButtonSaysWhoElseIsRecording(holder: RecordingClaim.Holder, other: VoiceRecordingState.Other)
        async throws
    {
        let rig = try VoiceRig()
        let port = try #require(rig.plugin.voiceRecorder)
        var states = port.states().makeAsyncIterator()
        await wait(&states, for: .idle)

        let token = try rig.fakes.claim.take(holder)
        await wait(&states, for: .busy(other))
        await port.start()
        #expect(await rig.status().phase == .idle)
        #expect(await port.stop() == nil)

        token.release()
        await wait(&states, for: .idle)
    }

    enum Refusal: CaseIterable, Sendable {
        case noModel, noMicrophoneAccess, aMeetingJustStarted
    }

    /// The button says nothing about a start that was refused: the pill does, with the reason.
    @Test(arguments: Refusal.allCases)
    func aStartRefusedThroughTheButtonShowsThePillWithTheReason(refusal: Refusal) async throws {
        let rig = try VoiceRig()
        var token: RecordingClaim.Token?
        let text: String
        switch refusal {
        case .noModel:
            rig.fakes.installModel(false)
            text = "No speech model"
        case .noMicrophoneAccess:
            rig.fakes.authorizer.set(.denied)
            text = "No microphone access"
        case .aMeetingJustStarted:
            // The button still says "Record": the claim was taken after it was drawn.
            token = try rig.fakes.claim.take(.meeting)
            text = "A meeting is being recorded"
        }
        try await rig.plugin.activate()

        let port = try #require(rig.plugin.voiceRecorder)

        await port.start()

        await rig.pill.wait("the refusal") {
            if case .refused? = $0 { return true }
            return false
        }
        #expect(rig.pill.shown?.pill.text == text)
        #expect(!rig.fakes.microphone.isOpen)
        token?.release()
        await rig.plugin.deactivate()
    }

    @Test func switchingOffEndsTheStreamAndNothingStarts() async throws {
        let rig = try VoiceRig()
        let port = try #require(rig.plugin.voiceRecorder)
        try await rig.plugin.activate()
        var states = port.states().makeAsyncIterator()
        await wait(&states, for: .idle)

        await rig.plugin.deactivate()

        while await states.next(isolation: #isolation) != nil {}
        await port.start()
        #expect(await rig.status().phase == .idle)
        #expect(!rig.fakes.microphone.isOpen)
    }
}
