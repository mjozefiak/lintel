import Foundation
import LintelKit
import LintelSpeech
import LintelTestSupport
import Testing

@testable import VoiceNotesPlugin

/// Words from the file, the wait for a model, and the one case in which a recording is thrown away.
@MainActor
@Suite(.timeLimit(.minutes(5))) struct VoiceTranscriberTests {
    private let second = 16_000

    private func words(_ rig: VoiceRig, _ uuid: UUID) async throws -> String {
        try (await rig.h.storeOf(rig.plugin.library)).sentences(of: uuid).map(\.sentence.text).joined(separator: " ")
    }

    /// Records, stops and waits for the transcriber.
    private func record(_ rig: VoiceRig, _ audio: () async -> Void) async throws -> UUID {
        let uuid = try await rig.record()
        await audio()
        await rig.recorder.stop()
        await rig.plugin.transcriber.drain()
        return uuid
    }

    @Test func theWordsOfARecordingAreSavedFromItsFile() async throws {
        let rig = try VoiceRig()
        let uuid = try await record(rig) {
            await rig.push(seconds: 1, value: 0)
            await rig.push(seconds: 2)
            await rig.push(seconds: 2, value: 0)
            await rig.push(seconds: 1)
        }
        let note = try #require(try await rig.note(uuid))
        #expect(note.state == .ready && note.speechModel == "test-model" && note.language == "en")
        #expect(try await words(rig, uuid) == "Zdanie 1. Zdanie 2.")
        // 300 ms before and 200 ms after each stretch of speech.
        #expect(rig.fakes.engine.lengths == [2 * second + 8_000, second + 4_800])
        let sentences = try (await rig.h.storeOf(rig.plugin.library)).sentences(of: uuid)
        #expect(sentences.map(\.sentence.startMs) == [700, 4_700])
        #expect(rig.plugin.busyReason == nil)
    }

    @Test func aLongStretchOfSpeechIsCutInItsPausesNeverAtAFixedSample() {
        var samples = [Int16](repeating: 8_000, count: 30 * second)
        let pauses = [(11 * second)..<(11 * second + 3_200), (22 * second)..<(22 * second + 3_200)]
        for pause in pauses {
            for index in pause { samples[index] = 0 }
        }
        let pieces = VoiceSegments.pieces(of: [0..<(30 * second)], in: samples)
        #expect(pieces.count == 3)
        #expect(pieces.first?.lowerBound == 0 && pieces.last?.upperBound == 30 * second)
        #expect(zip(pieces, pieces.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound })
        for (piece, pause) in zip(pieces, pauses) {
            #expect(pause.contains(piece.upperBound), "cut at \(piece.upperBound), outside the pause \(pause)")
        }
    }

    @Test func widenedRangesNeverOverlap() {
        let samples = [Int16](repeating: 0, count: 2 * second)
        let close = VoiceSegments.pieces(of: [0..<second, (second + 800)..<(2 * second)], in: samples)
        #expect(close == [0..<(second + 3_200), (second + 3_200)..<(2 * second)])
    }

    enum Trouble: CaseIterable, Sendable {
        case loading, decoding, detector, noModel
    }

    /// A model that fails keeps the note waiting with its audio; a later pass gets the words.
    @Test(arguments: Trouble.allCases)
    func aModelThatFailsLeavesTheNoteWaitingForTheNextTry(trouble: Trouble) async throws {
        let rig = try VoiceRig()
        let uuid = try await rig.record()
        await rig.push(seconds: 2)
        switch trouble {
        case .loading: rig.fakes.engine.failLoading(true)
        case .decoding: rig.fakes.engine.failNext(1)
        case .detector: rig.fakes.failDetector(FakeSpeechEngine.Failure())
        case .noModel: rig.fakes.installModel(false)
        }
        await rig.recorder.stop()
        await rig.plugin.transcriber.drain()
        let waiting = try #require(try await rig.note(uuid))
        #expect(waiting.state == .waiting && waiting.audioState == .kept)

        rig.fakes.engine.failLoading(false)
        rig.fakes.failDetector(nil)
        rig.fakes.installModel(true)
        await rig.plugin.transcriber.enqueueWaiting()
        await rig.plugin.transcriber.drain()
        #expect(try await rig.note(uuid)?.state == .ready)
    }

    @Test func aBusyModelIsAskedAgain() async throws {
        let rig = try VoiceRig()
        let other = try await rig.fakes.lease.acquire(
            modelID: "other", folder: URL(filePath: "/other"), engine: FakeSpeechEngine(), priority: .interactive,
            keepWarm: { .zero })
        let uuid = try await rig.record()
        await rig.push(seconds: 2)
        await rig.recorder.stop()
        #expect(await rig.clock.waitForSleepers(1, dueWithin: .seconds(1)))
        #expect(rig.plugin.busyReason == .processing)
        #expect(try await rig.note(uuid)?.state == .waiting)
        await other.release()
        rig.clock.advance(by: .seconds(1))
        await rig.plugin.transcriber.drain()
        #expect(try await rig.note(uuid)?.state == .ready)
    }

    @Test func aDictationGoesFirst() async throws {
        let rig = try VoiceRig()
        let uuid = try await rig.record()
        await rig.push(seconds: 2)
        // The transcriber is held before its first segment, until the dictation has the claim.
        let speech = rig.fakes.holdSpeech()
        await rig.recorder.stop()
        let token = try rig.fakes.claim.take(.dictation)
        speech.open()
        #expect(await rig.clock.waitForSleepers(1, dueWithin: .seconds(1)))
        #expect(rig.fakes.engine.lengths.isEmpty)
        token.release()
        rig.clock.advance(by: .seconds(1))
        await rig.plugin.transcriber.drain()
        #expect(try await rig.note(uuid)?.state == .ready)
    }

    // MARK: Nothing heard

    /// A quiet room, not a dead microphone: under the noise floor and not all zeros.
    @Test func trueSilenceEndedByHandIsDiscarded() async throws {
        let rig = try VoiceRig()
        let uuid = try await record(rig) { await rig.push(seconds: 3, value: 0.0005) }
        #expect(try await rig.note(uuid) == nil)
        #expect(!rig.h.hasAudio(uuid))
    }

    /// Too quiet for the detector, or loud with no speech: the level left the noise floor, so it is kept.
    @Test(arguments: [Float(0.01), 0.15])
    func soundTheDetectorDoesNotTakeForSpeechIsKept(value: Float) async throws {
        let rig = try VoiceRig()
        let uuid = try await record(rig) { await rig.push(seconds: 3, value: value) }
        #expect(try await rig.note(uuid)?.state == .noWords)
        #expect(rig.h.hasAudio(uuid))
    }

    /// Under 30 s a silence may go; from 30 s on it stays.
    @Test(arguments: [(29.9, false), (30.0, true)])
    func thirtySecondsIsWhereASilenceIsKept(seconds: Double, kept: Bool) async throws {
        let rig = try VoiceRig()
        let uuid = try await record(rig) { await rig.push(seconds: seconds, value: 0.0005) }
        #expect((try await rig.note(uuid) != nil) == kept)
        #expect(rig.h.hasAudio(uuid) == kept)
    }

    /// Just under -50 dBFS: the level alone would call it silence, the detector does not.
    @Test func quietSpeechTheDetectorHearsIsKeptWithItsWords() async throws {
        let rig = try VoiceRig()
        rig.fakes.setDetectorThreshold(0.002)
        let uuid = try await record(rig) { await rig.push(seconds: 3, value: 0.0028) }
        #expect(try await rig.note(uuid)?.state == .ready)
        #expect(rig.h.hasAudio(uuid))
    }

    /// All zeros is a muted or blocked microphone, not a quiet room.
    @Test func zerosAreNotSilence() async throws {
        let rig = try VoiceRig()
        let uuid = try await record(rig) { await rig.push(seconds: 3, value: 0) }
        #expect(await rig.status().silentInput)
        #expect(try await rig.note(uuid)?.state == .noWords)
        #expect(rig.h.hasAudio(uuid))
    }

    /// Audio that falls behind the clock is not all of the recording: nothing can be called silent. Three seconds of
    /// it over four of the clock are still all of it, over five they are not.
    @Test(arguments: [(4, false), (5, true)])
    func aMicrophoneThatGaveLessThanTheClockExpectsDiscardsNothing(elapsed: Int, kept: Bool) async throws {
        let rig = try VoiceRig()
        let uuid = try await record(rig) {
            await rig.push(seconds: 3, value: 0.0005)
            rig.clock.advance(by: .seconds(elapsed))
        }
        #expect((try await rig.note(uuid) != nil) == kept)
    }

    /// The detector breaks at once or in the middle of the recording: never silence, never done, always a reason.
    @Test(arguments: [0, 2], [Float(0.5), 0.0005])
    func aDetectorThatFailsLeavesTheNoteToBeFinished(after calls: Int, value: Float) async throws {
        let rig = try VoiceRig()
        rig.fakes.failDetector(FakeSpeechEngine.Failure(), after: calls)
        var results = rig.plugin.transcriber.results.stream().makeAsyncIterator()
        let uuid = try await record(rig) { await rig.push(seconds: 3, value: value) }
        #expect(await results.next()?.outcome == .waiting(.speechDetectionFailed))
        #expect(try await rig.note(uuid)?.state == .waiting)
        #expect(rig.h.hasAudio(uuid))
    }

    /// A piece the model can never recognise fails its note and lets the next one through.
    @Test func aNoteThatNeverTranscribesDoesNotHoldTheQueue() async throws {
        let rig = try VoiceRig()
        rig.fakes.engine.failNext(1)
        let first = try await record(rig) { await rig.push(seconds: 2) }
        let second = try await record(rig) { await rig.push(seconds: 2) }
        #expect(try await rig.note(first)?.state == .waiting)
        #expect(try await rig.note(second)?.state == .ready)
    }

    /// A silent note whose removal does not work at once: recorded as discarded, or saved like any other.
    @Test(arguments: [false, true])
    func aSilentNoteThatCannotBeRemovedIsNotLeftHalfDone(markFails: Bool) async throws {
        let rig = try VoiceRig()
        var results = rig.plugin.transcriber.results.stream().makeAsyncIterator()
        let uuid = try await record(rig) {
            await rig.push(seconds: 3, value: 0.0005)
            await rig.failRemoval(andMark: markFails)
        }
        let note = try #require(try await rig.note(uuid))
        #expect(await results.next()?.outcome == (markFails ? .noWords : .discarded))
        #expect(note.state == (markFails ? .noWords : .discarded))
        #expect(rig.h.hasAudio(uuid))
    }

    @Test func aSilenceThatEndedByItselfIsKept() async throws {
        let rig = try VoiceRig()
        let uuid = try await rig.record()
        await rig.push(seconds: 3, value: 0)
        rig.fakes.microphone.lose()
        _ = await rig.ended()
        await rig.plugin.transcriber.drain()
        #expect(try await rig.note(uuid)?.state == .noWords)
        #expect(rig.h.hasAudio(uuid))
    }

    /// A short silent file found after a crash is never discarded.
    @Test func aRecoveredSilenceIsKept() async throws {
        let rig = try VoiceRig()
        let first = rig.h.library()
        let (uuid, keys) = try await first.beginRecording(autoArrange: false)
        try rig.h.writeAudio(uuid, keys: keys, seconds: 2, closed: false)
        await first.close()
        try await rig.plugin.library.recover()
        await rig.plugin.transcriber.enqueueWaiting()
        await rig.plugin.transcriber.drain()
        #expect(rig.h.hasAudio(uuid))
        #expect(try await rig.note(uuid) != nil)
    }

    /// Without the detector's answer nobody knows that the recording is silent.
    @Test func aSilenceThatCannotBeJudgedIsKept() async throws {
        let rig = try VoiceRig()
        rig.fakes.failDetector(FakeSpeechEngine.Failure())
        let uuid = try await record(rig) { await rig.push(seconds: 3, value: 0.0005) }
        #expect(try await rig.note(uuid)?.state == .waiting)
        #expect(rig.h.hasAudio(uuid))
    }

    /// Only a recording read to its end can be called silent: the rest of a damaged one may hold the words.
    @Test func aSilentFileWithNoEndMarkIsNeverDiscarded() async throws {
        let rig = try VoiceRig()
        let (uuid, keys) = try await rig.plugin.library.beginRecording(autoArrange: false)
        try rig.h.writeAudio(uuid, keys: keys, seconds: 2, closed: false)
        try await rig.plugin.library.endRecording(uuid, durationMs: 2_000, reason: .stopped)
        await rig.plugin.transcriber.enqueue(uuid, discardIfNothingHeard: true)
        await rig.plugin.transcriber.drain()
        #expect(rig.h.hasAudio(uuid))
        #expect(try await rig.note(uuid) != nil)
    }

    @Test func theLanguageFollowsTheSetting() {
        let several = SpeechLanguageSelection(mode: .automatic, languages: ["pl", "en"], isDerived: false)
        let first = VoiceTranscriber.options(for: several, detected: nil)
        #expect(first.whisperLanguage == .detect(candidates: ["pl", "en"], fallback: "pl"))
        #expect(first.scriptHint == nil)
        #expect(VoiceTranscriber.options(for: several, detected: "en").whisperLanguage == .pinned("en"))
        let one = SpeechLanguageSelection(mode: .single("pl"), languages: ["en"], isDerived: false)
        #expect(VoiceTranscriber.options(for: one, detected: nil).whisperLanguage == .pinned("pl"))
        #expect(VoiceTranscriber.options(for: one, detected: nil).scriptHint != nil)
    }
}
