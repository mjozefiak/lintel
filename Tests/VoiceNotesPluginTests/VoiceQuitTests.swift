import Foundation
import LintelAudio
import LintelSpeech
import LintelTestSupport
import Testing

@testable import VoiceNotesPlugin

/// Quitting Lintel with voice notes at work, in the order the app does it: `prepareForQuit()`, `stopCapture()`, then
/// `deactivate()`. What was recorded is on disk before anything else is waited for, and no speech model gets anything.
@MainActor
@Suite(.timeLimit(.minutes(5))) struct VoiceQuitTests {
    /// How often anything of a speech model was asked for or given something.
    private struct Starts: Equatable {
        var lookups, detectors, loads, recognitions: Int

        init(_ fakes: VoiceFakes) {
            lookups = fakes.speechAsked
            detectors = fakes.detectorsMade
            loads = fakes.engine.loads
            recognitions = fakes.engine.lengths.count
        }
    }

    /// Two stretches of speech: two recognitions.
    private func twoSentences(_ rig: VoiceRig) async {
        await rig.push(seconds: 2)
        await rig.push(seconds: 2, value: 0.001)
        await rig.push(seconds: 2)
    }

    /// The whole file was closed: a reader reaches its end mark.
    private func isClosed(_ rig: VoiceRig, _ uuid: UUID) async throws -> Bool {
        let opened = try #require(try await rig.plugin.library.existing())
        let reader = try SpoolReader(
            file: rig.h.spool.file(for: uuid, track: .mic), meeting: uuid, track: .mic, keys: opened.keys)
        while try reader.nextSamples() != nil {}
        return reader.endState == .complete
    }

    @Test func quittingWhileRecordingSavesTheSoundFirstAndCallsNoModel() async throws {
        let rig = try VoiceRig()
        try await rig.plugin.activate()
        let uuid = try await rig.record()
        await twoSentences(rig)
        let before = Starts(rig.fakes)
        // The database takes the end of the recording and does not answer yet.
        let save = rig.fakes.holdSave()

        rig.plugin.prepareForQuit()
        let stop = Task { await rig.plugin.stopCapture() }
        #expect(await save.entered.wait(atLeast: 1))
        #expect(!rig.fakes.microphone.isOpen && rig.fakes.microphone.stops == 1)
        #expect(try await isClosed(rig, uuid))
        #expect(try await rig.readableMs(uuid) == 6_000)
        #expect(rig.fakes.claim.holder == nil)

        save.release()
        await stop.value
        await rig.plugin.deactivate()
        await rig.plugin.transcriber.drain()

        #expect(Starts(rig.fakes) == before)
        // The next launch: the note is there, saved, and waits for its words.
        let note = try #require(try await rig.h.storeOf(rig.h.library()).note(uuid))
        #expect(note.state == .waiting && note.durationMs == 6_000 && note.audioState == .kept)
    }

    /// The note in hand asks for no further segment, and the queued one for nothing at all. `prepareForQuit()` alone
    /// does that: it comes before any step of the shutdown.
    @Test func afterQuitNoSpeechModelGetsAnythingMore() async throws {
        let rig = try VoiceRig()
        try await rig.plugin.activate()
        let held = rig.fakes.engine.holdTranscription()
        let first = try await rig.record()
        await twoSentences(rig)
        await rig.recorder.stop()
        #expect(await held.entered.wait(atLeast: 1))
        let second = try await rig.record()
        await twoSentences(rig)
        await rig.recorder.stop()
        let before = Starts(rig.fakes)
        #expect(before.recognitions == 1)

        rig.plugin.prepareForQuit()
        held.release()
        await rig.plugin.transcriber.drain()

        #expect(Starts(rig.fakes) == before)
        for uuid in [first, second] { #expect(try await rig.note(uuid)?.state == .waiting) }
        #expect(rig.plugin.busyReason == nil)
    }

    /// A shortcut pressed while the app quits, also after an activation that was still under way.
    @Test func afterQuitNoRecordingStarts() async throws {
        let rig = try VoiceRig()
        rig.plugin.prepareForQuit()
        try await rig.plugin.activate()
        await rig.recorder.toggle()
        #expect(await rig.status().phase == .idle)
        #expect(rig.fakes.devices.isEmpty && rig.fakes.microphone.starts == 0)
        #expect(rig.fakes.claim.holder == nil)
    }

    /// Switched off and on again: the words of the note saved on the way out come at the next pass.
    @Test func switchingOffHoldsTheModelBackOnlyUntilTheNextActivation() async throws {
        let rig = try VoiceRig()
        try await rig.plugin.activate()
        let uuid = try await rig.record()
        await twoSentences(rig)
        let before = Starts(rig.fakes)
        await rig.plugin.deactivate()
        await rig.plugin.transcriber.drain()
        // Not even the model was looked for: what is saved on the way out is not taken up at all.
        #expect(Starts(rig.fakes) == before)

        let passed = Latch()
        rig.plugin.maintenancePassFinished = { passed.open() }
        try await rig.plugin.activate()
        #expect(await passed.wait())
        await rig.plugin.transcriber.drain()
        #expect(try await rig.note(uuid)?.state == .ready)
        #expect(rig.fakes.engine.lengths.count == 2)
    }
}
