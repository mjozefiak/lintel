import Foundation
import LintelAudio
import LintelSpeech
import Synchronization
import Testing

@testable import MeetingsPlugin

private let words: [Int: String] = [11: "First thing said", 12: "Second thing said"]

/// 11 at 1-4 s, 12 at 8-11 s, silence up to `total`.
private func talk(total: Double) -> TrackScript {
    var script = TrackScript()
    script.silence(1)
    script.say(11, seconds: 3)
    script.silence(4)
    script.say(12, seconds: 3)
    script.silence(total - 11)
    return script
}

/// One second at a time: the detector sees the track as it comes, not as one block.
private func feed(_ input: ControlledInput, _ script: TrackScript) {
    for start in stride(from: 0, to: script.samples.count, by: rate) {
        input.push(Array(script.samples[start..<min(start + rate, script.samples.count)]))
    }
    input.end()
}

private struct Recorded {
    var outcome: MeetingSessionOutcome
    var id: Int64
    var uuid: UUID
}

private func record(
    _ rig: SessionRig, mic: TrackScript, system: TrackScript? = nil, keepAudio: Bool = false
) async throws -> Recorded {
    let uuid = UUID()
    let session = rig.session(
        mic: mic, system: system, uuid: uuid, withSystem: system != nil, keepAudio: keepAudio)
    let log = SessionEventLog(session)
    let id = try await session.start()
    feed(rig.mic, mic)
    if let system { feed(rig.system, system) }
    let outcome = await session.finish()
    await log.drain()
    return Recorded(outcome: outcome, id: id, uuid: uuid)
}

/// A recording whose speech detection failed was not heard in full: it is never finished or thrown away as quiet.
@Suite struct DetectionFailureTests {
    private func expectKeptToFinishLater(
        _ run: Recorded, _ rig: SessionRig, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        #expect(run.outcome.result == .incomplete, sourceLocation: sourceLocation)
        #expect(try rig.store.status(of: run.id) == .incomplete, sourceLocation: sourceLocation)
        #expect(try rig.store.audioState(of: run.id) == .spool, sourceLocation: sourceLocation)
        #expect(
            FileManager.default.fileExists(atPath: rig.spool.file(for: run.uuid, track: .mic).path),
            sourceLocation: sourceLocation)
        // The cleanup sees it as any other unfinished meeting.
        #expect(
            try rig.store.incompleteSpoolUUIDs() == [SpoolStorage.name(of: run.uuid)], sourceLocation: sourceLocation)
    }

    @Test(arguments: [0.5, 6.0], [12.0, 20.0])
    func aRecordingWithFailedDetectionKeepsItsAudio(failsAt: Double, total: Double) async throws {
        let rig = try SessionRig(texts: words)
        var mic = talk(total: total)
        mic.failDetector(at: failsAt)
        let run = try await record(rig, mic: mic)
        try expectKeptToFinishLater(run, rig)
    }

    @Test func aQuietRecordingIsStillThrownAway() async throws {
        let rig = try SessionRig()
        var mic = TrackScript()
        mic.silence(12)
        let run = try await record(rig, mic: mic)
        #expect(run.outcome.result == .discarded)
    }

    @Test func keepRecordingsDoesNotCloseItAsFinished() async throws {
        let rig = try SessionRig(texts: words)
        var mic = talk(total: 20)
        mic.failDetector(at: 6)
        let run = try await record(rig, mic: mic, keepAudio: true)
        try expectKeptToFinishLater(run, rig)
    }

    @Test func oneTrackOfTwoIsEnough() async throws {
        let rig = try SessionRig(texts: words)
        var system = TrackScript()
        system.silence(20)
        system.failDetector(at: 0.5)
        let run = try await record(rig, mic: talk(total: 20), system: system)
        try expectKeptToFinishLater(run, rig)
        #expect(try rig.rows(run.id).map(\.text) == ["First thing said", "Second thing said"])
    }

    @Test func speechOpenAtTheFailureIsClosedThere() async throws {
        let rig = try SessionRig(texts: words)
        var mic = talk(total: 20)
        mic.failDetector(at: 9)
        let run = try await record(rig, mic: mic)
        let rows = try rig.rows(run.id)
        #expect(rows.map(\.text) == ["First thing said", "Second thing said"])
        #expect(rows.last?.startMs == 8_000)
        // Its text stops in mid-sentence: stored with no length, which no other row has.
        #expect(rows.last?.endMs == 8_000)
    }

    /// The rule an earlier build resumes by is the one here: the cut row covers nothing of its sentence, so that
    /// build writes the sentence again. It may leave the beginning twice, it cannot leave the end out.
    @Test func theCutRowCoversNothingForAnyBuild() async throws {
        let rig = try SessionRig(texts: words)
        var mic = talk(total: 20)
        mic.failDetector(at: 10)
        let run = try await record(rig, mic: mic)
        let stored = try rig.rows(run.id).map { (start: Int($0.startMs), end: Int($0.endMs)) }
        let sentence = mic.spans[1]
        #expect(MeetingResumer.uncovered([sentence], by: stored) == [sentence])
    }

    @Test func theDetectorIsNotAskedAgain() async throws {
        let rig = try SessionRig(texts: words)
        var mic = talk(total: 20)
        mic.failDetector(at: 6)
        let run = try await record(rig, mic: mic)
        // Asked again, this one would have found the second utterance, counted from the wrong place.
        #expect(try rig.rows(run.id).map(\.text) == ["First thing said"])
    }

    @Test func withTheAudioNotWrittenEitherItFailedAndIsNeverCalledSaved() async throws {
        let rig = try SessionRig(texts: words)
        var mic = talk(total: 20)
        mic.failDetector(at: 0.5)
        struct DiskFailure: Error {}
        let session = rig.session(
            mic: mic, system: nil, withSystem: false, spoolAppend: { _, _ in throw DiskFailure() })
        let id = try await session.start()
        feed(rig.mic, mic)
        let outcome = await session.finish()
        #expect(outcome.result == .failed)
        #expect(try rig.store.status(of: id) == .failed)
    }

    @Test func theSessionSaysItOnceForTheTrack() async throws {
        let rig = try SessionRig(texts: words)
        var mic = talk(total: 20)
        mic.failDetector(at: 0.5)
        let session = rig.session(mic: mic, system: nil, withSystem: false)
        let log = SessionEventLog(session)
        _ = try await session.start()
        feed(rig.mic, mic)
        _ = await session.finish()
        await log.drain()
        let failures = log.all.filter { if case .detectionFailed = $0 { true } else { false } }
        #expect(failures.count == 1)
    }

    private func finishLater(_ run: Recorded, _ rig: SessionRig, spans: [Range<Int>]) async throws -> ResumeOutcome {
        let meeting = try #require(try rig.store.recoverableMeeting(id: run.id))
        let engine = rig.engine
        let folder = rig.directory.url.appending(path: "model")
        let resumer = MeetingResumer(
            store: rig.store, keys: rig.keys, spool: rig.spool, makeVAD: { _ in ScriptedVAD(spans) },
            speech: { _ in ResumeSpeech(engine: engine, modelID: "test-model", folder: folder) }, lease: rig.lease,
            keepWarm: { .seconds(1) }, finalize: { _, _ in }, preRoll: .zero, postRoll: .zero)
        return await resumer.resume(meeting, acceptGap: false) { _ in }
    }

    /// The row cut at the failure covers less than half of its sentence (9 s) or more than half of it (10 s).
    /// Either way the whole sentence takes its place: written once, with nothing missing.
    @Test(arguments: [9.0, 10.0])
    func finishingItLaterWritesEverythingOnce(failsAt: Double) async throws {
        let rig = try SessionRig(texts: words)
        var mic = talk(total: 20)
        mic.failDetector(at: failsAt)
        let run = try await record(rig, mic: mic)
        #expect(try await finishLater(run, rig, spans: mic.spans) == .ready)
        let rows = try rig.rows(run.id)
        #expect(rows.map(\.text) == ["First thing said", "Second thing said"])
        #expect(rows.map(\.startMs) == [1_000, 8_000])
        #expect(rows.map(\.endMs) == [4_000, 11_000])
    }

    @Test func theCutRowStaysWhenItsSentenceCannotBeTranscribedAgain() async throws {
        let rig = try SessionRig(texts: words)
        var mic = talk(total: 20)
        mic.failDetector(at: 10)
        // The first sentence has no row, so the later run writes it first: that must not take the cut row away.
        // Twice: the recording tries a failed sentence once more at its end.
        rig.engine.fail(11, times: 2)
        let run = try await record(rig, mic: mic)
        #expect(try rig.rows(run.id).map(\.text) == ["Second thing said"])
        rig.engine.fail(12)
        #expect(try await finishLater(run, rig, spans: mic.spans) != .ready)
        #expect(try rig.rows(run.id).map(\.text) == ["First thing said", "Second thing said"])
        #expect(try rig.store.audioState(of: run.id) == .spool)
    }
}

/// A sentence that is finished later and comes out empty, or as the other track's words, takes its cut beginning
/// with it: a finished meeting keeps no half sentence.
@Suite struct CutRowWithoutASentenceTests {
    @Test(arguments: ["", "We meet on Friday at noon"])
    func theCutRowGoesWithIt(later: String) async throws {
        let rig = try SessionRig(texts: [12: "We meet on Friday at noon", 13: "Unrelated opening words"])
        var mic = TrackScript()
        mic.silence(8)
        mic.say(13, seconds: 3)
        mic.silence(9)
        mic.failDetector(at: 10)
        var system = TrackScript()
        system.silence(8)
        system.say(12, seconds: 3)
        system.silence(9)
        let session = rig.session(mic: mic, system: system)
        let id = try await session.start()
        for (input, script) in [(rig.mic, mic), (rig.system, system)] {
            for start in stride(from: 0, to: script.samples.count, by: rate) {
                input.push(Array(script.samples[start..<min(start + rate, script.samples.count)]))
            }
            input.end()
        }
        #expect(await session.finish().result == .incomplete)
        #expect(try rig.rows(id).map(\.text).sorted() == ["Unrelated opening words", "We meet on Friday at noon"])

        rig.engine.say(13, later)
        let meeting = try #require(try rig.store.recoverableMeeting(id: id))
        let engine = rig.engine
        let folder = rig.directory.url.appending(path: "model")
        let spans = mic.spans
        let resumer = MeetingResumer(
            store: rig.store, keys: rig.keys, spool: rig.spool, makeVAD: { _ in ScriptedVAD(spans) },
            speech: { _ in ResumeSpeech(engine: engine, modelID: "test-model", folder: folder) }, lease: rig.lease,
            keepWarm: { .seconds(1) }, finalize: { _, _ in }, preRoll: .zero, postRoll: .zero)
        #expect(await resumer.resume(meeting, acceptGap: false) { _ in } == .ready)
        #expect(try rig.rows(id).map(\.text) == ["We meet on Friday at noon"])
    }
}

/// What the whole sentence takes with it: the cut beginnings it says, on its own track, and nothing else.
@Suite struct CutRowReplacementTests {
    @Test func onlyCutRowsOfTheSameTrackInsideTheSentenceGo() throws {
        let rig = try SessionRig()
        let id = try rig.store.insertMeeting(
            uuid: SpoolStorage.name(of: UUID()), startedAt: Date(), speechModelID: "test")
        for (channel, start, end, text) in [
            (AudioChannel.mic, 999, 999, "before"), (.mic, 1_000, 1_000, "cut"), (.mic, 2_000, 3_000, "whole row"),
            (.system, 1_000, 1_000, "other track"), (.mic, 4_000, 4_000, "after"),
        ] {
            try rig.store.insertSegment(
                meetingID: id, channel: channel, startMs: start, endMs: end, text: text, cutShort: start == end)
        }
        try rig.store.insertSegment(
            meetingID: id, channel: .mic, startMs: 1_000, endMs: 4_000, text: "sentence", replacingCutShort: true)
        #expect(Set(try rig.rows(id).map(\.text)) == ["before", "whole row", "other track", "after", "sentence"])
    }
}

/// Everything that reads rows meets one with no length: it keeps its words, its place and a speaker.
@Suite struct CutRowReadersTests {
    @Test func onlyACutRowHasNoLength() throws {
        let rig = try SessionRig()
        let id = try rig.store.insertMeeting(
            uuid: SpoolStorage.name(of: UUID()), startedAt: Date(), speechModelID: "test")
        try rig.store.insertSegment(meetingID: id, channel: .mic, startMs: 500, endMs: 500, text: "ordinary")
        try rig.store.insertSegment(
            meetingID: id, channel: .mic, startMs: 700, endMs: 900, text: "cut", cutShort: true)
        #expect(try rig.rows(id).map(\.endMs) == [501, 700])
    }

    @Test func itIsExportedSearchedGivenToNotesAndToASpeaker() async throws {
        let rig = try SessionRig(texts: words)
        var mic = talk(total: 20)
        mic.failDetector(at: 9)
        let run = try await record(rig, mic: mic)
        let document = try #require(try rig.store.loadDocument(id: run.id))
        #expect(document.segments.map(\.text) == ["First thing said", "Second thing said"])
        #expect(try rig.store.searchSegments("Second", limit: 5).count == 1)
        let lines = NotesUtterance.make(from: document).map(\.text).joined(separator: " ")
        #expect(lines.contains("Second thing said"))
        // The speaker heard around that moment, not the nearest other one.
        let refs = try rig.store.segmentRefs(meetingID: run.id)
        let plan = SpeakerAssigner.diarized(
            segments: refs,
            spans: [
                .mic: [
                    DiarizedSpan(cluster: "1", startMs: 0, endMs: 5_000),
                    DiarizedSpan(cluster: "2", startMs: 7_000, endMs: 12_000),
                ]
            ])
        let cut = try #require(refs.last)
        #expect(cut.durationMs == 0)
        #expect(plan.assignments[cut.id] != nil)
        #expect(plan.assignments[cut.id] != plan.assignments[refs[0].id])
    }
}

/// The warning while recording: one sentence, until the end.
@MainActor
@Suite(.endsControllerRigs) struct DetectionFailureHUDTests {
    private static let sentence = "Still recording, finish the text later"

    @Test func theWarningStaysToTheEndAndIsReadOnce() async throws {
        let rig = try ControllerRig()
        await rig.startRecording()
        rig.session?.send(.detectionFailed(.mic))
        await rig.drainEvents()
        rig.session?.send(.detectionFailed(.system))
        rig.session?.send(.trackResumed(.mic))
        await rig.drainEvents()
        let state = try #require(rig.hud.last)
        #expect(rig.hud.lastRecording?.notice == .detectionFailed)
        #expect(state.line == Self.sentence)
        #expect(state.announcement == Self.sentence)
        #expect(state.actions == [.stop])
        var gate = MeetingAnnouncementGate()
        let spoken = rig.hud.states.compactMap { gate.announce($0) }
        #expect(spoken.filter { $0 == Self.sentence }.count == 1)
    }

    @Test func whatTheUserCanActOnComesFirst() {
        var recording = MeetingHUDState.Recording()
        recording.detectionFailed = true
        #expect(recording.notice == .detectionFailed)
        // Nothing to do about these: the warning is above them.
        recording.noSystemAudio = true
        recording.noMicrophoneAudio = true
        recording.secondsLeft = 60
        #expect(recording.notice == .detectionFailed)
        recording.lost = [.system]
        #expect(recording.notice == .systemAudioLost)
        recording.lost = [.mic]
        #expect(recording.notice == .deviceDisconnected)
        recording.writeProblem = true
        #expect(recording.notice == .writeProblem)
    }
}
