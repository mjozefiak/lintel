import Foundation
import LintelSpeech
import Testing

@testable import VoiceNotesPlugin

/// The pill's state, without a window: what it shows after what the recorder, the transcriber and the user said.
@Suite struct VoicePillFlowTests {
    private let note = UUID()

    private func running(_ elapsedMs: Int, silent: Bool = false) -> VoiceRecordingStatus {
        VoiceRecordingStatus(phase: .recording, note: note, elapsedMs: elapsedMs, silentInput: silent)
    }

    private func recording(at elapsedMs: Int) -> VoicePillFlow {
        var flow = VoicePillFlow()
        flow.recorder(VoiceRecordingStatus(phase: .starting))
        flow.recorder(running(elapsedMs))
        return flow
    }

    private func saving() -> VoiceRecordingStatus { VoiceRecordingStatus(phase: .saving, note: note) }

    private func saved(_ reason: VoiceEndReason, silent: Bool = false) -> VoiceRecordingStatus {
        VoiceRecordingStatus(note: note, outcome: .saved(reason), silentInput: silent)
    }

    /// `#expect` cannot call a mutating method of a variable.
    private func discardsNow(_ flow: inout VoicePillFlow) -> Bool { flow.cancel() }

    private func isQuestion(_ flow: VoicePillFlow) -> Bool {
        if case .question = flow.state { return true }
        return false
    }

    @Test(arguments: [0, 29_900, 30_000])
    func escapeDiscardsAShortRecordingAtOnce(elapsedMs: Int) {
        var flow = recording(at: elapsedMs)
        let now = discardsNow(&flow)
        #expect(now)
        #expect(flow.state == .discarding)
    }

    @Test(arguments: [30_100, 192_000])
    func escapeAsksAboutALongerOneAndTheRecordingGoesOn(elapsedMs: Int) {
        var flow = recording(at: elapsedMs)
        let first = discardsNow(&flow)
        #expect(!first)
        #expect(isQuestion(flow))
        flow.recorder(running(elapsedMs + 1_000))
        #expect(isQuestion(flow))
        // The second Escape closes the question.
        let later = discardsNow(&flow)
        #expect(!later)
        #expect(flow.state == .recording(VoicePillRecording(elapsedMs: elapsedMs + 1_000)))
    }

    @Test func discardInTheQuestionIsNotYetDiscarded() {
        var flow = recording(at: 40_000)
        _ = flow.cancel()
        let chosen = flow.discardChosen()
        #expect(chosen)
        #expect(flow.state == .discarding)
        // Audio still coming in does not bring the recording pill back.
        flow.recorder(running(41_000))
        flow.recorder(saving())
        #expect(flow.state == .discarding)
        flow.recorder(VoiceRecordingStatus(outcome: .discarded))
        #expect(flow.state == .discarded)
    }

    @Test func aDiscardThatFailedSaysTheNoteStayed() {
        var flow = recording(at: 1_000)
        _ = flow.cancel()
        flow.recorder(saving())
        flow.recorder(VoiceRecordingStatus(outcome: .discardFailed))
        #expect(flow.state == .discardFailed(note))
    }

    @Test func theLimitClosesTheQuestionAndSaves() {
        var flow = recording(at: 1_199_000)
        _ = flow.cancel()
        flow.recorder(saving())
        #expect(flow.state == .saving)
        // A press on the question's "Discard" that was already on its way discards nothing.
        let chosen = flow.discardChosen()
        #expect(!chosen)
        let later = discardsNow(&flow)
        #expect(!later)
        flow.recorder(saved(.limit))
        #expect(flow.state == .savedWith(.limit, note))
    }

    @Test(arguments: [
        VoiceEndReason.limit, .microphoneLost, .diskFull, .diskSlow, .writeFailed,
    ])
    func aRecordingThatEndedByItselfSaysWhyAtOnce(reason: VoiceEndReason) {
        var flow = recording(at: 5_000)
        flow.recorder(saving())
        flow.recorder(saved(reason))
        #expect(flow.state == .savedWith(reason, note))
        flow.result(note: note, .words)
        #expect(flow.state == .savedWith(reason, note))
    }

    /// A short silent note is removed by the transcriber after the recorder said "saved": the pill says nothing
    /// about the note before that decision.
    @Test func readyOnlyAfterTheTranscriberSaidSo() {
        var flow = recording(at: 5_000)
        flow.recorder(saving())
        flow.recorder(saved(.stopped))
        #expect(flow.state == .saving)
        flow.result(note: UUID(), .words)
        #expect(flow.state == .saving)
        flow.result(note: note, .words)
        #expect(flow.state == .ready(note))
    }

    @Test(arguments: [
        VoiceTranscriber.Outcome.words, .noWords, .incomplete, .unreadable, .discarded, .waiting(.noModel),
    ])
    func everyResultHasItsState(outcome: VoiceTranscriber.Outcome) {
        var flow = recording(at: 5_000)
        flow.recorder(saved(.stopped))
        flow.result(note: note, outcome)
        let expected: VoicePillState =
            switch outcome {
            case .words: .ready(note)
            case .noWords: .noWords(note, silent: false)
            case .incomplete: .partWords(note)
            case .unreadable: .unreadable(note)
            case .discarded: .nothingHeard
            case .waiting, .skipped: .wordsLater(note)
            }
        #expect(flow.state == expected)
    }

    @Test func aResultThatCameBeforeTheEndIsKept() {
        var flow = recording(at: 5_000)
        flow.result(note: note, .discarded)
        flow.recorder(saved(.stopped))
        #expect(flow.state == .nothingHeard)
    }

    @Test func aSilentRecordingWithoutWordsSaysSo() {
        var flow = recording(at: 40_000)
        flow.recorder(saved(.stopped, silent: true))
        flow.result(note: note, .noWords)
        #expect(flow.state == .noWords(note, silent: true))
    }

    @Test func slowWordsClaimNothingAndAreStillAwaited() {
        var flow = recording(at: 5_000)
        flow.recorder(saved(.stopped))
        flow.patienceRanOut()
        #expect(flow.state == .stillWriting)
        flow.dismiss()
        flow.result(note: note, .words)
        #expect(flow.state == .ready(note))
    }

    @Test func aNewRecordingForgetsTheWordsOfTheLastOne() {
        var flow = recording(at: 5_000)
        flow.recorder(saved(.stopped))
        flow.recorder(VoiceRecordingStatus(phase: .starting))
        flow.result(note: note, .words)
        #expect(flow.state == .starting(asksForMicrophone: false))
    }

    @Test func theShortcutDuringSavingIsSaidAndStaysUntilTheEnd() {
        var flow = recording(at: 5_000)
        flow.recorder(saving())
        flow.refusedWhileSaving()
        flow.recorder(saving())
        #expect(flow.state == .stillSaving)
        flow.recorder(saved(.stopped))
        #expect(flow.state == .saving)
    }

    @Test func aStartGivenUpByHandShowsNothing() {
        var flow = VoicePillFlow()
        flow.recorder(VoiceRecordingStatus(phase: .starting))
        flow.recorder(VoiceRecordingStatus())
        #expect(flow.state == nil)
    }

    @Test func escapeWhileStartingDiscards() {
        var flow = VoicePillFlow()
        flow.recorder(VoiceRecordingStatus(phase: .starting), microphoneUndecided: true)
        #expect(flow.state == .starting(asksForMicrophone: true))
        let now = discardsNow(&flow)
        #expect(now)
        flow.recorder(VoiceRecordingStatus(outcome: .discarded))
        #expect(flow.state == .discarded)
    }

    @Test func theEscapeClaimShowsInTheRecording() {
        var flow = recording(at: 5_000)
        flow.escapeClaimed(true)
        #expect(flow.state == .recording(VoicePillRecording(elapsedMs: 5_000, escapes: true)))
        flow.recorder(running(6_000))
        #expect(flow.state == .recording(VoicePillRecording(elapsedMs: 6_000, escapes: true)))
    }

    @Test(arguments: [
        VoiceRecordingRefusal.busy(.meeting), .busy(.dictation), .busy(.voiceNote), .microphoneDenied, .noSpeechModel,
        .lowDisk, .libraryUnavailable, .microphoneUnavailable, .timedOut,
    ])
    func aRefusalIsShown(refusal: VoiceRecordingRefusal) {
        var flow = VoicePillFlow()
        flow.recorder(VoiceRecordingStatus(outcome: .refused(refusal)))
        #expect(flow.state == .refused(refusal))
    }
}
