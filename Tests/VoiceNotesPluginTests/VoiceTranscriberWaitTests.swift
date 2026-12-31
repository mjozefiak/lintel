import Foundation
import LintelAudio
import LintelKit
import LintelSpeech
import LintelTestSupport
import Testing

@testable import VoiceNotesPlugin

/// What the transcriber waits for: a dictation, a model that does not answer, a stop, a quick off and on.
@MainActor
@Suite(.timeLimit(.minutes(5))) struct VoiceTranscriberWaitTests {
    /// Lets `limit` expire, once the held call is under way and the limit is being waited for.
    private func expire(_ rig: VoiceRig, _ held: Held, _ limit: Duration) async {
        #expect(await held.entered.wait(atLeast: 1))
        #expect(await rig.clock.waitForSleepers(1, dueWithin: limit))
        rig.clock.advance(by: limit)
    }

    /// Records `seconds` of speech and stops; the transcriber has it when this returns.
    private func record(_ rig: VoiceRig, seconds: Double = 2) async throws -> UUID {
        let uuid = try await rig.record()
        await rig.push(seconds: seconds)
        await rig.recorder.stop()
        return uuid
    }

    private func state(_ rig: VoiceRig, _ uuid: UUID) async throws -> VoiceNoteState? {
        try await rig.note(uuid)?.state
    }

    // MARK: A dictation

    /// The claim answers "meeting" while both record: the question is whether a dictation holds its place.
    @Test func aDictationDuringAMeetingGoesFirst() async throws {
        let rig = try VoiceRig()
        let uuid = try await rig.record()
        await rig.push(seconds: 2)
        let speech = rig.fakes.holdSpeech()
        await rig.recorder.stop()
        let meeting = try rig.fakes.claim.take(.meeting)
        let dictation = try rig.fakes.claim.take(.dictation)
        speech.open()
        #expect(await rig.clock.waitForSleepers(1, dueWithin: .seconds(1)))
        #expect(rig.fakes.engine.lengths.isEmpty)
        dictation.release()
        // The meeting alone does not stop a note.
        rig.clock.advance(by: .seconds(1))
        await rig.plugin.transcriber.drain()
        #expect(try await state(rig, uuid) == .ready)
        meeting.release()
    }

    @Test func aDictationThatStartsWhileTheModelLoadsGoesFirst() async throws {
        let rig = try VoiceRig()
        let load = rig.fakes.engine.holdLoad()
        let uuid = try await record(rig)
        #expect(await load.entered.wait(atLeast: 1))
        let meeting = try rig.fakes.claim.take(.meeting)
        let dictation = try rig.fakes.claim.take(.dictation)
        load.release()
        #expect(await rig.clock.waitForSleepers(1, dueWithin: .seconds(1)))
        #expect(rig.fakes.engine.lengths.isEmpty)
        dictation.release()
        rig.clock.advance(by: .seconds(1))
        await rig.plugin.transcriber.drain()
        #expect(try await state(rig, uuid) == .ready)
        meeting.release()
    }

    // MARK: What does not answer

    enum Call: CaseIterable, Sendable {
        case load, recognition
    }

    /// The engine does one thing at a time: after one call that does not answer, the next notes are put off without
    /// asking it, nothing holds an update back, and they are tried when it answers.
    @Test(arguments: Call.allCases)
    func aCallOfTheEngineThatDoesNotAnswerDoesNotHoldTheRest(call: Call) async throws {
        let rig = try VoiceRig()
        var results = rig.plugin.transcriber.results.stream().makeAsyncIterator()
        let held = call == .load ? rig.fakes.engine.holdLoad() : rig.fakes.engine.holdTranscription()
        let first = try await record(rig)
        await expire(rig, held, call == .load ? .seconds(300) : .seconds(120))
        #expect(await results.next()?.outcome == .waiting(.stalled))
        await rig.plugin.transcriber.drain()
        #expect(rig.plugin.busyReason == nil)

        let second = try await record(rig)
        await rig.plugin.transcriber.drain()
        #expect(await results.next()?.outcome == .waiting(.stalled))
        #expect(rig.plugin.busyReason == nil)

        held.release()
        #expect(await results.next()?.note == second)
        #expect(try await state(rig, second) == .ready)
        // The one that hung waits for the next maintenance pass, so it cannot go round and round.
        #expect(try await state(rig, first) == .waiting)
        await rig.plugin.transcriber.enqueueWaiting()
        await rig.plugin.transcriber.drain()
        #expect(try await state(rig, first) == .ready)
    }

    @Test func aDetectorThatDoesNotAnswerDoesNotHoldTheNextNote() async throws {
        let rig = try VoiceRig()
        var results = rig.plugin.transcriber.results.stream().makeAsyncIterator()
        let held = rig.fakes.holdDetector()
        let first = try await record(rig)
        await expire(rig, held, .seconds(300))
        #expect(await results.next()?.outcome == .waiting(.stalled))

        let second = try await record(rig)
        await rig.plugin.transcriber.drain()
        #expect(try await state(rig, second) == .ready)
        #expect(try await state(rig, first) == .waiting)
        #expect(rig.h.hasAudio(first))
        held.release()
    }

    @Test func aModelLookupThatDoesNotAnswerLeavesTheNoteWaiting() async throws {
        let rig = try VoiceRig()
        var results = rig.plugin.transcriber.results.stream().makeAsyncIterator()
        let uuid = try await rig.record()
        await rig.push(seconds: 2)
        let held = rig.fakes.holdModel()
        await rig.recorder.stop()
        await expire(rig, held, .seconds(10))
        #expect(await results.next()?.outcome == .waiting(.stalled))
        await rig.plugin.transcriber.drain()
        #expect(rig.plugin.busyReason == nil)
        #expect(try await state(rig, uuid) == .waiting)
        held.release()
    }

    @Test func aModelInUseForTooLongLeavesTheNoteWaiting() async throws {
        var limits = VoiceTranscriber.Limits()
        limits.busy = .seconds(3)
        let rig = try VoiceRig(transcriberLimits: limits)
        var results = rig.plugin.transcriber.results.stream().makeAsyncIterator()
        let other = try await rig.fakes.lease.acquire(
            modelID: "other", folder: URL(filePath: "/other"), engine: FakeSpeechEngine(), priority: .interactive,
            keepWarm: { .zero })
        let uuid = try await record(rig)
        for _ in 0..<3 {
            #expect(await rig.clock.waitForSleepers(1, dueWithin: .seconds(1)))
            rig.clock.advance(by: .seconds(1))
        }
        #expect(await results.next()?.outcome == .waiting(.stalled))
        #expect(try await state(rig, uuid) == .waiting)
        await other.release()
    }

    // MARK: Stopping

    /// A stop ends the run: the second segment of the note in hand never reaches the model.
    @Test func aStoppedTranscriberSendsNoFurtherSegment() async throws {
        let rig = try VoiceRig()
        let held = rig.fakes.engine.holdTranscription()
        let uuid = try await rig.record()
        await rig.push(seconds: 2)
        await rig.push(seconds: 2, value: 0)
        await rig.push(seconds: 2)
        await rig.recorder.stop()
        #expect(await held.entered.wait(atLeast: 1))
        await rig.plugin.transcriber.stop()
        held.release()
        #expect(await held.answered.wait(atLeast: 1))
        await rig.plugin.transcriber.drain()
        #expect(rig.fakes.engine.lengths.count == 1)
        #expect(rig.plugin.busyReason == nil)
        #expect(try await state(rig, uuid) == .waiting)
    }

    /// The model answers no cancellation: off and on while it loads, the note is taken again and not an hour later.
    @Test(arguments: [false, true])
    func offAndOnWhileTheModelLoadsStillGivesTheWords(erasureRefused: Bool) async throws {
        let rig = try VoiceRig()
        let load = rig.fakes.engine.holdLoad()
        try await rig.plugin.activate()
        let uuid = try await record(rig)
        #expect(await load.entered.wait(atLeast: 1))

        await rig.plugin.deactivate()
        if erasureRefused {
            rig.h.keychain.failDeletes()
            await #expect(throws: (any Error).self) { try await rig.plugin.eraseData() }
        }
        let passes = CountLatch()
        rig.plugin.maintenancePassFinished = { passes.increment() }
        try await rig.plugin.activate()
        #expect(await passes.wait(atLeast: 1))
        load.release()
        await rig.plugin.transcriber.drain()

        #expect(try await state(rig, uuid) == .ready)
        await rig.plugin.deactivate()
    }

    /// Off and on again before the stopped worker has had a turn: it still has the note in hand.
    @Test func aNoteQueuedWhileTheStoppedWorkerHoldsItIsNotDropped() async throws {
        let rig = try VoiceRig()
        let load = rig.fakes.engine.holdLoad()
        let uuid = try await record(rig)
        #expect(await load.entered.wait(atLeast: 1))
        await restart(rig.plugin.transcriber, with: uuid)
        load.release()
        await rig.plugin.transcriber.drain()
        #expect(try await state(rig, uuid) == .ready)
    }

    /// All three on the transcriber's own turn, so nothing of the stopped worker runs between them.
    private func restart(_ transcriber: isolated VoiceTranscriber, with note: UUID) {
        transcriber.stop()
        transcriber.reopen()
        transcriber.enqueue(note)
    }

    @Test func offAndOnWhileTheModelIsLookedForStillGivesTheWords() async throws {
        let rig = try VoiceRig()
        try await rig.plugin.activate()
        let uuid = try await rig.record()
        await rig.push(seconds: 2)
        let speech = rig.fakes.holdSpeech()
        await rig.recorder.stop()

        await rig.plugin.deactivate()
        let passes = CountLatch()
        rig.plugin.maintenancePassFinished = { passes.increment() }
        try await rig.plugin.activate()
        #expect(await passes.wait(atLeast: 1))
        speech.open()
        await rig.plugin.transcriber.drain()

        #expect(try await state(rig, uuid) == .ready)
        await rig.plugin.deactivate()
    }

    /// A flag to discard given for the note in hand is not kept for a later try.
    @Test func aDiscardFlagForANoteInHandDoesNotOutliveItsWork() async throws {
        let rig = try VoiceRig()
        let library = rig.plugin.library
        let (uuid, keys) = try await library.beginRecording(autoArrange: false)
        try rig.h.writeAudio(uuid, keys: keys, seconds: 2, closed: true)
        try await library.endRecording(uuid, durationMs: 2_000, reason: .stopped)
        // Nothing in this file is over the detector's threshold.
        rig.fakes.failDetector(FakeSpeechEngine.Failure())
        let speech = rig.fakes.holdSpeech()
        await rig.plugin.transcriber.enqueue(uuid)
        await rig.plugin.transcriber.enqueue(uuid, discardIfNothingHeard: true)
        speech.open()
        await rig.plugin.transcriber.drain()

        rig.fakes.failDetector(nil)
        await rig.plugin.transcriber.enqueueWaiting()
        await rig.plugin.transcriber.drain()
        #expect(try await state(rig, uuid) == .noWords)
        #expect(rig.h.hasAudio(uuid))
    }

    // MARK: Removal while a note is in hand

    /// Erase Data as the host does it, during a recording and while its words are waited for.
    @Test(arguments: [false, true])
    func erasingDuringARecordingOrATranscriptionLeavesNothing(transcribing: Bool) async throws {
        let rig = try VoiceRig()
        try await rig.plugin.activate()
        _ = try await rig.record()
        await rig.push(seconds: 5)
        let speech = rig.fakes.holdSpeech()
        if transcribing { await rig.recorder.stop() }

        await rig.plugin.deactivate()
        try await rig.plugin.eraseData()
        try FileManager.default.removeItem(at: rig.h.directory)
        try FileManager.default.createDirectory(at: rig.h.directory, withIntermediateDirectories: true)
        try await rig.plugin.activate()
        speech.open()
        await rig.plugin.transcriber.drain()

        #expect(rig.h.files().isEmpty)
        #expect(rig.h.keychain.itemNames.isEmpty)
        #expect(rig.fakes.claim.holder == nil)
        await rig.plugin.deactivate()
    }

    @Test func deletingDuringATranscriptionBringsNothingBack() async throws {
        let rig = try VoiceRig()
        let uuid = try await rig.record()
        await rig.push(seconds: 2)
        let held = rig.fakes.engine.holdTranscription()
        await rig.recorder.stop()
        #expect(await held.entered.wait(atLeast: 1))
        try await rig.plugin.library.remove(uuid)
        held.release()
        await rig.plugin.transcriber.drain()

        #expect(try await rig.note(uuid) == nil)
        #expect(!rig.h.hasAudio(uuid))
        #expect(try (await rig.h.storeOf(rig.plugin.library)).count("voice_sentence") == 0)
    }

    // MARK: A damaged file

    /// 10 s recorded, one byte of the middle damaged: only the start can be read.
    private func damaged(_ rig: VoiceRig) async throws -> UUID {
        let library = rig.plugin.library
        let (uuid, keys) = try await library.beginRecording(autoArrange: false)
        try rig.h.writeAudio(uuid, keys: keys, seconds: 10, closed: true)
        try await library.endRecording(uuid, durationMs: 10_000, reason: .stopped)
        let file = rig.h.spool.file(for: uuid, track: .mic)
        var bytes = try Data(contentsOf: file)
        bytes[bytes.count / 2] ^= 0xFF
        try bytes.write(to: file)
        let readable = try await rig.readableMs(uuid)
        #expect(readable > 0 && readable < 10_000)
        return uuid
    }

    /// What was read is kept and never called complete, whether it holds words or not.
    @Test(arguments: [true, false])
    func wordsOfADamagedFileAreNotCalledComplete(speech: Bool) async throws {
        let rig = try VoiceRig()
        var results = rig.plugin.transcriber.results.stream().makeAsyncIterator()
        rig.fakes.setDetectorThreshold(speech ? 0.001 : 0.5)
        let uuid = try await damaged(rig)
        await rig.plugin.transcriber.enqueue(uuid, discardIfNothingHeard: !speech)
        await rig.plugin.transcriber.drain()

        #expect(await results.next()?.outcome == .incomplete)
        let note = try #require(try await rig.note(uuid))
        #expect(note.state == .partial && note.audioState == .kept && note.durationMs == 10_000)
        #expect(rig.h.hasAudio(uuid))
        let sentences = try (await rig.h.storeOf(rig.plugin.library)).sentences(of: uuid)
        #expect(sentences.map(\.sentence.text) == (speech ? ["Zdanie 1."] : []))
        let page = try await VoiceNoteSource(library: rig.plugin.library).list(matching: nil, after: nil, limit: 5)
        #expect(page.items.first?.state == .partial)
        // Not tried round and round: the file will not heal.
        await rig.plugin.transcriber.enqueueWaiting()
        await rig.plugin.transcriber.drain()
        #expect(rig.fakes.engine.lengths.count == (speech ? 1 : 0))
    }

    /// A file closed with its end mark that still holds less than was recorded is not silence either.
    @Test func aSilentFileShorterThanItsRowIsNeverDiscarded() async throws {
        let rig = try VoiceRig()
        let library = rig.plugin.library
        let (uuid, keys) = try await library.beginRecording(autoArrange: false)
        try rig.h.writeAudio(uuid, keys: keys, seconds: 2, closed: true)
        try await library.endRecording(uuid, durationMs: 10_000, reason: .stopped)
        await rig.plugin.transcriber.enqueue(uuid, discardIfNothingHeard: true)
        await rig.plugin.transcriber.drain()
        #expect(try await state(rig, uuid) == .partial)
        #expect(rig.h.hasAudio(uuid))
    }

    /// The length is read again when the words are saved: words of a part are refused.
    @Test(arguments: [true, false])
    func aLengthThatChangedSinceTheAudioWasReadRefusesTheWords(speech: Bool) async throws {
        let rig = try VoiceRig()
        let uuid = try await rig.record()
        await rig.push(seconds: 2, value: speech ? 0.5 : 0.01)
        let held = rig.fakes.holdSpeech()
        await rig.recorder.stop()
        // Another copy of the app took the note's end meanwhile. The transcriber has read the row already.
        #expect(await pollUntil("the model to be asked for") { rig.fakes.speechAsked >= 2 })
        try (await rig.h.storeOf(rig.plugin.library)).write { db in
            try db.execute(sql: "UPDATE voice_note SET duration_ms = 1000")
        }
        held.open()
        await rig.plugin.transcriber.drain()

        #expect(try await state(rig, uuid) == .waiting)
        #expect(try (await rig.h.storeOf(rig.plugin.library)).sentences(of: uuid).isEmpty)
    }
}
