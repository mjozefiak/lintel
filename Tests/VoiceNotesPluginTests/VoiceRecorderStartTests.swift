import Foundation
import LintelAudio
import LintelSpeech
import LintelTestSupport
import Testing

@testable import VoiceNotesPlugin

/// A start that does not answer, two quick presses of the shortcut and a discard while the recording is being saved.
@MainActor
@Suite(.timeLimit(.minutes(5))) struct VoiceRecorderStartTests {
    /// Lets the limit of a step expire, once that step is under way and its limit is being waited for.
    private func expire(_ rig: VoiceRig, _ held: Held, _ limit: Duration = .seconds(10)) async {
        #expect(await held.entered.wait(atLeast: 1))
        #expect(await rig.clock.waitForSleepers(1, dueWithin: limit))
        rig.clock.advance(by: limit)
    }

    private func rows(_ rig: VoiceRig, _ table: String = "voice_note") async throws -> Int {
        guard let opened = try await rig.plugin.library.existing() else { return 0 }
        return try opened.store.count(table)
    }

    // MARK: A step that does not answer

    typealias Step = VoiceFakes.Step

    /// The claim comes back at the limit, and what answers later opens nothing and leaves nothing.
    @Test(arguments: Step.allCases)
    func aStepOfTheStartThatDoesNotAnswerIsGivenUp(step: Step) async throws {
        let rig = try VoiceRig()
        let held = rig.fakes.hold(step)
        let start = Task { await rig.recorder.start() }
        await expire(rig, held)
        await start.value

        let status = await rig.status()
        #expect(status.phase == .idle && status.outcome == .refused(.timedOut))
        #expect(rig.fakes.claim.holder == nil)
        #expect(rig.plugin.busyReason == nil)
        // Somebody else records at once.
        try rig.fakes.claim.take(.meeting).release()

        held.release()
        #expect(await held.answered.wait(atLeast: 1))
        #expect(await pollUntil("the late answer to leave nothing") { rig.h.spool.spoolFolderNames().isEmpty })
        #expect(await pollUntil("the late row to go") { (try? await rows(rig)) == 0 })
        // A database that answered in time for the library to see that nobody waits wrote no row at all.
        if step == .database { #expect(try await rows(rig, "voice_removed") == 0) }
        #expect(rig.fakes.microphone.starts == 0 && rig.fakes.devices.isEmpty)
    }

    /// From the database on, a stop waits for the start: at most as long as the step may take.
    @Test(arguments: [Step.database, .file])
    func aStopDuringAStepThatHangsReturns(step: Step) async throws {
        let rig = try VoiceRig()
        let held = rig.fakes.hold(step)
        let start = Task { await rig.recorder.start() }
        #expect(await held.entered.wait(atLeast: 1))
        let stop = Task { await rig.recorder.stop() }
        await expire(rig, held)
        await stop.value
        await start.value
        #expect(rig.fakes.claim.holder == nil)
        held.release()
        #expect(await held.answered.wait(atLeast: 1))
        #expect(await pollUntil("nothing to be left") { (try? await rows(rig)) == 0 })
        #expect(rig.fakes.devices.isEmpty)
    }

    /// Two presses at once, the second while the database or the file is still being made: nothing is opened.
    @Test(arguments: [Step.database, .file])
    func aStopBeforeTheMicrophoneAsksForNone(step: Step) async throws {
        let rig = try VoiceRig()
        let held = rig.fakes.hold(step)
        let start = Task { await rig.recorder.start() }
        #expect(await held.entered.wait(atLeast: 1))
        let stop = Task { await rig.recorder.toggle() }
        #expect(await pollUntil("the stop to arrive") { await rig.recorder.stopAsked })
        held.release()
        await start.value
        await stop.value
        #expect(rig.fakes.devices.isEmpty)
        #expect(try await rows(rig) == 0)
        #expect(rig.h.spool.spoolFolderNames().isEmpty)
        #expect(rig.fakes.claim.holder == nil)
    }

    // MARK: Two quick presses

    @Test func aDoublePressWhileTheMicrophoneOpensLeavesNoEmptyNote() async throws {
        let rig = try VoiceRig()
        rig.fakes.microphone.hangStart()
        let start = Task { await rig.recorder.toggle() }
        #expect(await pollUntil("the microphone to be asked") { rig.fakes.devices.count == 1 })
        let stop = Task { await rig.recorder.toggle() }
        #expect(await pollUntil("the stop to arrive") { await rig.recorder.stopAsked })
        rig.fakes.microphone.release.open()
        await start.value
        await stop.value
        await rig.plugin.transcriber.drain()

        #expect(await rig.ended() == nil)
        #expect(await !rig.status().silentInput)
        #expect(try await rows(rig) == 0)
        #expect(rig.h.spool.spoolFolderNames().isEmpty)
        #expect(rig.fakes.claim.holder == nil && !rig.fakes.microphone.isOpen)
    }

    /// The second press lands when the microphone runs and has not delivered a sample yet; a quit does the same.
    @Test(arguments: [false, true])
    func aRecordingEndedBeforeItsFirstSampleLeavesNoNote(quit: Bool) async throws {
        let rig = try VoiceRig()
        _ = try await rig.record()
        if quit { await rig.plugin.stopCapture() } else { await rig.recorder.toggle() }
        #expect(await rig.ended() == nil)
        #expect(try await rows(rig) == 0)
        #expect(rig.h.spool.spoolFolderNames().isEmpty)
    }

    /// The row cannot go: it is closed like any other, never left "recording".
    @Test func anEmptyRecordingThatCannotBeRemovedIsStillClosed() async throws {
        let rig = try VoiceRig()
        let uuid = try await rig.record()
        await rig.failRemoval(andMark: true)
        await rig.recorder.stop()
        await rig.plugin.transcriber.drain()
        let note = try #require(try await rig.note(uuid))
        #expect(note.state == .noWords && note.audioState == .kept)
    }

    // MARK: The database at the end

    @Test func aDatabaseThatDoesNotTakeTheEndDoesNotHoldTheStop() async throws {
        let rig = try VoiceRig()
        let held = rig.fakes.holdSave()
        let uuid = try await rig.record()
        await rig.push(seconds: 3)
        let stop = Task { await rig.recorder.stop() }
        await expire(rig, held)
        await stop.value

        #expect(await rig.ended() == .saved(.stopped))
        #expect(rig.fakes.claim.holder == nil && rig.plugin.busyReason == nil)
        held.release()
        #expect(await pollUntil("the words") { (try? await rig.note(uuid)?.state) == .ready })
    }

    // MARK: Discard while saving

    @Test func discardWhileSavingRemovesTheNoteAndSendsNothing() async throws {
        let rig = try VoiceRig()
        let held = rig.fakes.holdSave()
        let uuid = try await rig.record()
        await rig.push(seconds: 3)
        let stop = Task { await rig.recorder.stop() }
        #expect(await held.entered.wait(atLeast: 1))
        #expect(await rig.status().phase == .saving)
        let discard = Task { await rig.recorder.discard() }
        #expect(await pollUntil("the discard to arrive") { await rig.recorder.discards })
        held.release()
        await stop.value
        await discard.value
        await rig.plugin.transcriber.drain()

        #expect(await rig.ended() == .discarded)
        #expect(try await rig.note(uuid) == nil)
        #expect(!rig.h.hasAudio(uuid))
        #expect(rig.fakes.engine.lengths.isEmpty)
    }

    /// The recorder gave up waiting for the database: the discard is carried out when it answers.
    @Test func aDiscardOfARecordingTheDatabaseHasNotTakenYetIsCarriedOut() async throws {
        let rig = try VoiceRig()
        let held = rig.fakes.holdSave()
        let uuid = try await rig.record()
        await rig.push(seconds: 3)
        let discard = Task { await rig.recorder.stop() }
        #expect(await held.entered.wait(atLeast: 1))
        let second = Task { await rig.recorder.discard() }
        #expect(await pollUntil("the discard to arrive") { await rig.recorder.discards })
        await expire(rig, held)
        await discard.value
        await second.value

        #expect(await rig.ended() == .discardFailed)
        // The row is finished already, so the next change the library announces is the removal, made after the
        // audio folder is gone.
        var changes = rig.plugin.library.changes.stream().makeAsyncIterator()
        held.release()
        await changes.next(isolation: #isolation)
        #expect(try await rows(rig) == 0)
        await rig.plugin.transcriber.drain()
        #expect(!rig.h.hasAudio(uuid))
        #expect(rig.fakes.engine.lengths.isEmpty)
    }

    @Test func aDiscardThatCannotBeWrittenAfterTheSaveKeepsTheNote() async throws {
        let rig = try VoiceRig()
        let held = rig.fakes.holdSave()
        let uuid = try await rig.record()
        await rig.push(seconds: 3)
        let stop = Task { await rig.recorder.stop() }
        #expect(await held.entered.wait(atLeast: 1))
        await rig.failRemoval(andMark: true)
        let discard = Task { await rig.recorder.discard() }
        #expect(await pollUntil("the discard to arrive") { await rig.recorder.discards })
        held.release()
        await stop.value
        await discard.value
        await rig.plugin.transcriber.drain()

        #expect(await rig.ended() == .discardFailed)
        #expect(try await rig.note(uuid)?.state == .ready)
    }

    // MARK: The sink

    /// What a slow microphone still delivers once the file is being closed is neither written nor counted.
    @Test func aSealedSinkTakesNothingMore() async throws {
        let h = try VoiceHarness()
        let control = WriterControl()
        let library = h.library()
        let (uuid, keys) = try await library.beginRecording(autoArrange: false)
        let sink = VoiceSpoolSink(writer: try control.make(h.spool, uuid, keys))
        #expect(sink.append([Int16](repeating: 1, count: 1_600)))
        sink.seal()
        #expect(!sink.append([Int16](repeating: 1, count: 1_600)))
        await sink.close()
        #expect(!sink.append([Int16](repeating: 1, count: 1_600)))
        #expect(sink.failure == nil)
        #expect(control.written == 1_600)
    }
}
