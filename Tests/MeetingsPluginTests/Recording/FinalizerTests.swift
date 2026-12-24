import Foundation
import GRDB
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelAudio
@testable import MeetingsPlugin

/// A diarizer without a model. Reads the whole track like the real one does (so the budget and the spool
/// reader are exercised) and answers from a script: the first call is the microphone, the second the system track.
final class ScriptedDiarizer: Diarizer {
    private struct State {
        var script: [Result<[DiarizedSpan], any Error>]
        var calls = 0
        var samples: [Int] = []
        var maximums: [Int] = []
        var releases = 0
    }

    let modelID = "diarization-test"
    private let state: Mutex<State>

    init(_ script: [Result<[DiarizedSpan], any Error>]) { state = Mutex(State(script: script)) }

    var calls: Int { state.withLock { $0.calls } }
    var samples: [Int] { state.withLock { $0.samples } }
    var maximums: [Int] { state.withLock { $0.maximums } }
    var releases: Int { state.withLock { $0.releases } }

    func diarize(_ source: any AudioSampleSource, maximumSamples: Int) async throws -> [DiarizedSpan] {
        state.withLock { $0.maximums.append(maximumSamples) }
        let buffer = try DiarizationAudioBuffer.read(from: source, maximumSamples: maximumSamples)
        let answer = state.withLock { state -> Result<[DiarizedSpan], any Error> in
            state.calls += 1
            state.samples.append(buffer.samples.count)
            return state.script.isEmpty ? .success([]) : state.script.removeFirst()
        }
        return try answer.get()
    }

    func release() async { state.withLock { $0.releases += 1 } }
}

/// A diarizer whose track never finishes on the clock it is given; it stops only when the finalizer cancels it.
final class StallingDiarizer: Diarizer {
    private struct State {
        var calls = 0
        var releases = 0
        var cancelled = false
    }

    let modelID = "diarization-test"
    private let state = Mutex(State())
    private let sleep: @Sendable (Duration) async throws -> Void
    private let stall: Duration

    init(
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        stall: Duration = .seconds(30)
    ) {
        self.sleep = sleep
        self.stall = stall
    }

    var calls: Int { state.withLock { $0.calls } }
    var releases: Int { state.withLock { $0.releases } }
    var cancelled: Bool { state.withLock { $0.cancelled } }

    func diarize(_ source: any AudioSampleSource, maximumSamples: Int) async throws -> [DiarizedSpan] {
        state.withLock { $0.calls += 1 }
        do {
            try await sleep(stall)
        } catch {
            state.withLock { $0.cancelled = true }
            throw error
        }
        return []
    }

    func release() async { state.withLock { $0.releases += 1 } }
}

/// A diarizer that spends `attempt` on the test clock per call: the first attempt fails with `failed` (so the
/// finalizer retries once) and the second succeeds.
final class SlowFailingDiarizer: Diarizer {
    private struct State {
        var calls = 0
        var releases = 0
    }

    let modelID = "diarization-test"
    private let state = Mutex(State())
    private let sleep: @Sendable (Duration) async throws -> Void
    private let attempt: Duration

    init(sleep: @escaping @Sendable (Duration) async throws -> Void, attempt: Duration = .milliseconds(600)) {
        self.sleep = sleep
        self.attempt = attempt
    }

    var calls: Int { state.withLock { $0.calls } }
    var releases: Int { state.withLock { $0.releases } }

    func diarize(_ source: any AudioSampleSource, maximumSamples: Int) async throws -> [DiarizedSpan] {
        let call = state.withLock { state -> Int in
            state.calls += 1
            return state.calls
        }
        try await sleep(attempt)
        guard call > 1 else { throw DiarizationError.failed }
        return [DiarizedSpan(cluster: "S1", startMs: 0, endMs: 4_000)]
    }

    func release() async { state.withLock { $0.releases += 1 } }
}

private struct Rig {
    let directory = try! TemporaryDirectory()
    let keys: MeetingKeys
    let store: MeetingsStore
    let spool: SpoolStorage
    let uuid = UUID()
    let meetingID: Int64

    init(mic: [(Int, Int)] = [(0, 4_000)], system: [(Int, Int)] = [(5_000, 9_000)], audioSeconds: Int = 12) throws {
        keys = try testKeys()
        store = try MeetingsStore.open(in: directory.url.appending(path: "meetings"), keys: keys)
        spool = SpoolStorage(pluginDirectory: directory.url.appending(path: "meetings"))
        meetingID = try store.insertMeeting(
            uuid: SpoolStorage.name(of: uuid), startedAt: Date(), speechModelID: "test", status: .processing)
        for (index, window) in mic.enumerated() {
            try store.insertSegment(
                meetingID: meetingID, channel: .mic, startMs: window.0, endMs: window.1, text: "m\(index)")
        }
        for (index, window) in system.enumerated() {
            try store.insertSegment(
                meetingID: meetingID, channel: .system, startMs: window.0, endMs: window.1, text: "s\(index)")
        }
        let pair = try SpoolWriter.createPair(in: spool, meeting: uuid, keys: keys, freeSpace: { _ in .max })
        let audio = [Int16](repeating: 1_000, count: audioSeconds * SpoolFormat.sampleRate)
        try pair.mic.append(audio)
        try pair.mic.close()
        try pair.system.append(audio)
        try pair.system.close()
    }

    /// Extends a spool file to the size of a recording of `samples` samples without writing the audio (the file
    /// becomes sparse); used for the length-dependent memory requirement.
    func extend(_ track: SpoolTrack, toSamples samples: Int) throws {
        let frameOverhead = SpoolFormat.frameHeaderLength + SpoolFormat.tagLength
        let frames = samples / SpoolFormat.samplesPerFrame
        let rest = samples % SpoolFormat.samplesPerFrame
        let size =
            SpoolFormat.headerLength + frames * (SpoolFormat.maxFrameBytes + frameOverhead) + frameOverhead
            + rest * MemoryLayout<Int16>.size
        let handle = try FileHandle(forWritingTo: spool.file(for: uuid, track: track))
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(size))
    }

    func finalizer(
        enabled: Bool = true, folder: URL? = URL(filePath: "/models"), diarizer: ScriptedDiarizer,
        budget: DiarizationBudget = DiarizationBudget(), availableMemory: @escaping @Sendable () -> UInt64 = { .max },
        outcomes: OutcomeLog? = nil
    ) -> MeetingFinalizer {
        MeetingFinalizer(
            store: store, keys: keys, spool: spool, isEnabled: { enabled }, modelFolder: { folder },
            makeDiarizer: { _ in diarizer }, budget: budget, availableMemory: availableMemory,
            onOutcome: { id, outcome in outcomes?.record(id, outcome) })
    }
}

final class OutcomeLog: Sendable {
    private let items = Mutex<[(Int64, DiarizationOutcome)]>([])
    func record(_ id: Int64, _ outcome: DiarizationOutcome) { items.withLock { $0.append((id, outcome)) } }
    var outcomes: [DiarizationOutcome] { items.withLock { $0.map(\.1) } }
}

private func span(_ cluster: String, _ start: Int, _ end: Int) -> DiarizedSpan {
    DiarizedSpan(cluster: cluster, startMs: start, endMs: end)
}

@Suite struct MeetingFinalizerTests {
    @Test func successWritesSpeakersLinksSegmentsAndRecordsTheModel() async throws {
        let rig = try Rig()
        let diarizer = ScriptedDiarizer([.success([span("S1", 0, 4_000)]), .success([span("S1", 5_000, 9_000)])])
        let log = OutcomeLog()
        let outcome = await rig.finalizer(diarizer: diarizer, outcomes: log).run(
            meetingID: rig.meetingID, uuid: rig.uuid)

        #expect(outcome == .diarized(speakers: 2))
        #expect(log.outcomes == [.diarized(speakers: 2)])
        #expect(try rig.store.speakerMode(of: rig.meetingID) == .diarized)
        #expect(try rig.store.diarizationModelID(of: rig.meetingID) == "diarization-test")
        let speakers = try rig.store.speakers(meetingID: rig.meetingID)
        #expect(speakers.map(\.label) == ["Ja", "Mówca 1"])
        #expect(speakers.map(\.isSelf) == [true, false])
        let linked = try rig.store.read { db in
            try Int.fetchOne(db, sql: "SELECT count(*) FROM meeting_segment WHERE speaker_id IS NOT NULL") ?? 0
        }
        #expect(linked == 2)
        // Each track was diarized on its own, with the whole spool, and the diarizer was released afterwards.
        #expect(diarizer.calls == 2)
        #expect(diarizer.samples == [12 * SpoolFormat.sampleRate, 12 * SpoolFormat.sampleRate])
        #expect(diarizer.releases == 1)
    }

    @Test func aLiveMeetingWithASilentSystemTrackGivesNumberedSpeakersAndNoJa() async throws {
        let rig = try Rig(mic: [(0, 3_000), (4_000, 8_000)], system: [])
        let diarizer = ScriptedDiarizer([.success([span("S1", 0, 3_000), span("S2", 4_000, 8_000)])])
        let outcome = await rig.finalizer(diarizer: diarizer).run(meetingID: rig.meetingID, uuid: rig.uuid)
        #expect(outcome == .diarized(speakers: 2))
        let speakers = try rig.store.speakers(meetingID: rig.meetingID)
        #expect(speakers.map(\.label) == ["Mówca 1", "Mówca 2"])
        #expect(speakers.allSatisfy { !$0.isSelf })
        // The track without segments was not diarized at all.
        #expect(diarizer.calls == 1)
        // "To ja": the user marks the second speaker.
        #expect(try rig.store.markSelf(speakerID: speakers[1].id))
        let after = try rig.store.speakers(meetingID: rig.meetingID)
        #expect(after.map(\.label) == ["Mówca 1", "Ja"])
        #expect(after.map(\.isSelf) == [false, true])
        // Marking the first one moves the flag and renumbers the former Ja.
        #expect(try rig.store.markSelf(speakerID: speakers[0].id))
        let moved = try rig.store.speakers(meetingID: rig.meetingID)
        #expect(moved.map(\.label) == ["Ja", "Mówca 2"])
        #expect(moved.map(\.isSelf) == [true, false])
    }

    @Test func markSelfKeepsANameTheUserChoseAndMarksNotesStale() async throws {
        let rig = try Rig(mic: [(0, 3_000)], system: [])
        _ = await rig.finalizer(diarizer: ScriptedDiarizer([.success([span("S1", 0, 3_000)])])).run(
            meetingID: rig.meetingID, uuid: rig.uuid)
        let speaker = try #require(rig.store.speakers(meetingID: rig.meetingID).first)
        try rig.store.renameSpeaker(speaker.id, label: "Marek")
        try rig.store.setNotes(rig.meetingID, markdown: "notes", status: .ok)
        #expect(try rig.store.markSelf(speakerID: speaker.id))
        let row = try #require(rig.store.speakers(meetingID: rig.meetingID).first)
        #expect(row.label == "Marek" && row.isSelf)
        #expect(try rig.store.notesStatus(of: rig.meetingID) == .stale)
        #expect(try !rig.store.markSelf(speakerID: 9_999))
    }

    @Test func aFailingDiarizerFallsBackToChannelsAndKeepsTheTranscript() async throws {
        let rig = try Rig()
        // The microphone track succeeds, the system track fails twice (one retry): the mic result is dropped.
        let diarizer = ScriptedDiarizer([
            .success([span("S1", 0, 4_000)]), .failure(DiarizationError.failed), .failure(DiarizationError.failed),
        ])
        let outcome = await rig.finalizer(diarizer: diarizer).run(meetingID: rig.meetingID, uuid: rig.uuid)
        #expect(outcome == .fallback(.failed))
        #expect(diarizer.calls == 3)
        #expect(try rig.store.speakerMode(of: rig.meetingID) == .channels)
        #expect(try rig.store.diarizationModelID(of: rig.meetingID) == nil)
        #expect(try rig.store.speakers(meetingID: rig.meetingID).map(\.label) == ["Ja", "Inni"])
        #expect(try rig.store.segmentCount(meetingID: rig.meetingID) == 2)
        #expect(diarizer.releases == 1)
    }

    @Test func aTransientFailureIsRetriedOnceAndThenSucceeds() async throws {
        let rig = try Rig()
        let diarizer = ScriptedDiarizer([
            .failure(DiarizationError.failed), .success([span("S1", 0, 4_000)]), .success([span("S1", 5_000, 9_000)]),
        ])
        let outcome = await rig.finalizer(diarizer: diarizer).run(meetingID: rig.meetingID, uuid: rig.uuid)
        #expect(outcome == .diarized(speakers: 2))
        #expect(diarizer.calls == 3)
        #expect(try rig.store.speakerMode(of: rig.meetingID) == .diarized)
    }

    @Test func aTrackOverTheBudgetIsNotRetried() async throws {
        let rig = try Rig()
        let diarizer = ScriptedDiarizer([])
        let budget = DiarizationBudget(maximumSamplesPerTrack: 5 * SpoolFormat.sampleRate)
        _ = await rig.finalizer(diarizer: diarizer, budget: budget).run(meetingID: rig.meetingID, uuid: rig.uuid)
        #expect(diarizer.maximums.count == 1)
    }

    @Test func aMicrophoneOnlyMeetingThatFallsBackGetsOneNeutralLabelInChannelsMode() async throws {
        let rig = try Rig(mic: [(0, 3_000), (4_000, 8_000)], system: [])
        let diarizer = ScriptedDiarizer([.failure(DiarizationError.failed), .failure(DiarizationError.failed)])
        let outcome = await rig.finalizer(diarizer: diarizer).run(meetingID: rig.meetingID, uuid: rig.uuid)
        #expect(outcome == .fallback(.failed))
        #expect(try rig.store.speakerMode(of: rig.meetingID) == .channels)
        let speakers = try rig.store.speakers(meetingID: rig.meetingID)
        #expect(speakers.map(\.label) == ["Mówca 1"])
        #expect(speakers.map(\.isSelf) == [false])
    }

    @Test func cancellationLeavesTheMeetingAndTheSpoolAlone() async throws {
        let rig = try Rig()
        let diarizer = ScriptedDiarizer([.failure(CancellationError())])
        let log = OutcomeLog()
        let outcome = await rig.finalizer(diarizer: diarizer, outcomes: log).run(
            meetingID: rig.meetingID, uuid: rig.uuid)
        #expect(outcome == .cancelled)
        #expect(log.outcomes == [.cancelled])
        // Nothing was written: no fallback labels, no mode, the spool is still there, the diarizer was released.
        #expect(try rig.store.speakerMode(of: rig.meetingID) == SpeakerMode.none)
        #expect(try rig.store.speakers(meetingID: rig.meetingID).isEmpty)
        #expect(FileManager.default.fileExists(atPath: rig.spool.directory(for: rig.uuid).path))
        #expect(diarizer.calls == 1)  // the system track was not started
        #expect(diarizer.releases == 1)
    }

    @Test func aCancelledTaskIsNotTurnedIntoAFallback() async throws {
        let rig = try Rig()
        let diarizer = ScriptedDiarizer([.success([span("S1", 0, 4_000)]), .success([span("S1", 5_000, 9_000)])])
        let finalizer = rig.finalizer(diarizer: diarizer)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await finalizer.run(meetingID: rig.meetingID, uuid: rig.uuid)
        }
        let outcome = await task.value
        #expect(outcome == .cancelled)
        #expect(try rig.store.speakerMode(of: rig.meetingID) == SpeakerMode.none)
        #expect(try rig.store.speakers(meetingID: rig.meetingID).isEmpty)
        #expect(FileManager.default.fileExists(atPath: rig.spool.directory(for: rig.uuid).path))
    }

    @Test func markSelfIsRefusedInChannelsMode() async throws {
        let rig = try Rig()
        let diarizer = ScriptedDiarizer([.failure(DiarizationError.failed), .failure(DiarizationError.failed)])
        _ = await rig.finalizer(diarizer: diarizer).run(meetingID: rig.meetingID, uuid: rig.uuid)
        #expect(try rig.store.speakerMode(of: rig.meetingID) == .channels)
        let before = try rig.store.speakers(meetingID: rig.meetingID)
        #expect(before.map(\.label) == ["Ja", "Inni"])
        #expect(try !rig.store.markSelf(speakerID: before[1].id))
        #expect(try rig.store.speakers(meetingID: rig.meetingID) == before)
        // Renaming still works.
        try rig.store.renameSpeaker(before[1].id, label: "Zespół")
        #expect(try rig.store.speakers(meetingID: rig.meetingID).map(\.label) == ["Ja", "Zespół"])
    }

    @Test func aFailedSpeakerPlanRollsBackToTheEarlierOne() async throws {
        let rig = try Rig()
        let diarizer = ScriptedDiarizer([.success([span("S1", 0, 4_000)]), .success([span("S1", 5_000, 9_000)])])
        _ = await rig.finalizer(diarizer: diarizer).run(meetingID: rig.meetingID, uuid: rig.uuid)
        let before = try rig.store.speakers(meetingID: rig.meetingID)
        // The last statement of the transaction fails; everything before it must be undone.
        try rig.store.write { db in
            try db.execute(
                sql: """
                    CREATE TRIGGER fail_mode BEFORE UPDATE OF speaker_mode ON meeting
                    BEGIN SELECT RAISE(ABORT, 'no'); END
                    """)
        }
        #expect(throws: (any Error).self) {
            try rig.store.applySpeakerPlan(
                SpeakerAssigner.channels(
                    segments: [
                        SegmentRef(id: 1, channel: .mic, startMs: 0, endMs: 1),
                        SegmentRef(id: 2, channel: .system, startMs: 0, endMs: 1),
                    ]),
                meetingID: rig.meetingID, diarizationModelID: nil)
        }
        #expect(try rig.store.speakers(meetingID: rig.meetingID) == before)
        #expect(try rig.store.speakerMode(of: rig.meetingID) == .diarized)
        #expect(try rig.store.diarizationModelID(of: rig.meetingID) == "diarization-test")
        let linked = try rig.store.read { db in
            try Int.fetchOne(db, sql: "SELECT count(*) FROM meeting_segment WHERE speaker_id IS NOT NULL") ?? 0
        }
        #expect(linked == 2)
    }

    /// A second finalization whose diarized plan cannot be stored keeps the speakers the rollback kept: the fallback
    /// is a second transaction and would replace them. The trigger hits the "To ja" update alone, so the `channels`
    /// write would succeed. All names are fictional.
    @Test func aSecondFinalizationThatCannotStoreItsPlanKeepsTheSpeakers() async throws {
        let rig = try Rig(system: [(5_000, 7_000), (7_500, 9_000)])
        let script: [Result<[DiarizedSpan], any Error>] = [
            .success([span("S1", 0, 4_000)]), .success([span("S1", 5_000, 7_000), span("S2", 7_500, 9_000)]),
        ]
        _ = await rig.finalizer(diarizer: ScriptedDiarizer(script)).run(meetingID: rig.meetingID, uuid: rig.uuid)
        let planned = try rig.store.speakers(meetingID: rig.meetingID)
        #expect(planned.map(\.channel) == [.mic, .system, .system])
        #expect(try rig.store.markSelf(speakerID: planned[1].id))
        try rig.store.renameSpeaker(planned[0].id, label: "Bogdan Testowy")
        try rig.store.renameSpeaker(planned[2].id, label: "Zofia Wysocka")
        let speakers = try rig.store.speakers(meetingID: rig.meetingID)
        #expect(speakers.map(\.label) == ["Bogdan Testowy", "Ja", "Zofia Wysocka"])
        #expect(speakers.map(\.isSelf) == [false, true, false])
        let states = try rig.store.speakerNameStates(meetingID: rig.meetingID)
        let segments = try speakerLinks(rig)
        try rig.store.write { db in
            try db.execute(
                sql: """
                    CREATE TRIGGER fail_owner BEFORE UPDATE OF is_self ON meeting_speaker
                    BEGIN SELECT RAISE(ABORT, 'no'); END
                    """)
        }

        let outcome = await rig.finalizer(diarizer: ScriptedDiarizer(script)).run(
            meetingID: rig.meetingID, uuid: rig.uuid)

        #expect(outcome == .fallback(.failed))
        #expect(try rig.store.speakers(meetingID: rig.meetingID) == speakers)
        #expect(try rig.store.speakerNameStates(meetingID: rig.meetingID) == states)
        #expect(try speakerLinks(rig) == segments)
        #expect(try rig.store.speakerMode(of: rig.meetingID) == .diarized)
        #expect(try rig.store.diarizationModelID(of: rig.meetingID) == "diarization-test")
    }

    @Test func aFirstFinalizationThatCannotStoreItsPlanFallsBackToChannels() async throws {
        let rig = try Rig()
        try rig.store.write { db in
            try db.execute(
                sql: """
                    CREATE TRIGGER fail_diarized BEFORE UPDATE OF speaker_mode ON meeting
                    WHEN NEW.speaker_mode = 'diarized'
                    BEGIN SELECT RAISE(ABORT, 'no'); END
                    """)
        }
        let diarizer = ScriptedDiarizer([.success([span("S1", 0, 4_000)]), .success([span("S1", 5_000, 9_000)])])

        let outcome = await rig.finalizer(diarizer: diarizer).run(meetingID: rig.meetingID, uuid: rig.uuid)

        #expect(outcome == .fallback(.failed))
        #expect(try rig.store.speakers(meetingID: rig.meetingID).map(\.label) == ["Ja", "Inni"])
        #expect(try rig.store.speakerMode(of: rig.meetingID) == .channels)
        #expect(try speakerLinks(rig).count == 2)
    }

    /// In `channels` mode the speakers are tracks, so the fallback keeps that kind of labels: it runs, the added
    /// segment gets one and the typed name is carried. All names are fictional.
    @Test func aSecondFinalizationInChannelsModeLabelsAddedSegmentsWhenThePlanCannotBeStored() async throws {
        let rig = try Rig()
        _ = await rig.finalizer(folder: nil, diarizer: ScriptedDiarizer([])).run(
            meetingID: rig.meetingID, uuid: rig.uuid)
        let first = try rig.store.speakers(meetingID: rig.meetingID)
        #expect(first.map(\.label) == ["Ja", "Inni"])
        try rig.store.renameSpeaker(first[1].id, label: "Zofia Wysocka")
        try rig.store.insertSegment(
            meetingID: rig.meetingID, channel: .system, startMs: 9_500, endMs: 11_000, text: "s1")
        try rig.store.write { db in
            try db.execute(
                sql: """
                    CREATE TRIGGER fail_diarized BEFORE UPDATE OF speaker_mode ON meeting
                    WHEN NEW.speaker_mode = 'diarized'
                    BEGIN SELECT RAISE(ABORT, 'no'); END
                    """)
        }
        let diarizer = ScriptedDiarizer([.success([span("S1", 0, 4_000)]), .success([span("S1", 5_000, 11_000)])])

        let outcome = await rig.finalizer(diarizer: diarizer).run(meetingID: rig.meetingID, uuid: rig.uuid)

        #expect(outcome == .fallback(.failed))
        #expect(try rig.store.speakerMode(of: rig.meetingID) == .channels)
        let speakers = try rig.store.speakers(meetingID: rig.meetingID)
        #expect(speakers.map(\.label) == ["Ja", "Zofia Wysocka"])
        #expect(try rig.store.speakerNameStates(meetingID: rig.meetingID).map(\.source) == [.me, .user])
        let links = try speakerLinks(rig)
        let system = try rig.store.segmentRefs(meetingID: rig.meetingID).filter { $0.channel == .system }
        #expect(system.count == 2)
        #expect(system.map { links[$0.id] } == [speakers.last?.id, speakers.last?.id])
    }

    /// The speaker of every linked segment, by segment id.
    private func speakerLinks(_ rig: Rig) throws -> [Int64: Int64] {
        try rig.store.read { db in
            let rows = try Row.fetchAll(
                db, sql: "SELECT id, speaker_id FROM meeting_segment WHERE speaker_id IS NOT NULL")
            return Dictionary(uniqueKeysWithValues: rows.map { ($0["id"] as Int64, $0["speaker_id"] as Int64) })
        }
    }

    @Test func aTrackOverTheBudgetSkipsDiarizationAndFallsBackToChannels() async throws {
        let rig = try Rig()
        let diarizer = ScriptedDiarizer([])
        let budget = DiarizationBudget(maximumSamplesPerTrack: 5 * SpoolFormat.sampleRate)
        let outcome = await rig.finalizer(diarizer: diarizer, budget: budget).run(
            meetingID: rig.meetingID, uuid: rig.uuid)
        #expect(outcome == .fallback(.overBudget))
        #expect(try rig.store.speakerMode(of: rig.meetingID) == .channels)
        #expect(try rig.store.speakers(meetingID: rig.meetingID).map(\.label) == ["Ja", "Inni"])
        #expect(diarizer.maximums == [5 * SpoolFormat.sampleRate])
        #expect(diarizer.releases == 1)
    }

    @Test func tooLittleFreeMemorySkipsDiarizationAndFallsBackToChannels() async throws {
        let rig = try Rig()
        let diarizer = ScriptedDiarizer([.success([span("S1", 0, 4_000)]), .success([span("S1", 5_000, 9_000)])])
        let made = Mutex(0)
        let finalizer = MeetingFinalizer(
            store: rig.store, keys: rig.keys, spool: rig.spool, isEnabled: { true },
            modelFolder: { URL(filePath: "/models") },
            makeDiarizer: { _ in
                made.withLock { $0 += 1 }
                return diarizer
            }, budget: DiarizationBudget(minimumAvailableMemoryBytes: 2_000), availableMemory: { 1_999 })
        let outcome = await finalizer.run(meetingID: rig.meetingID, uuid: rig.uuid)
        #expect(outcome == .fallback(.insufficientMemory))
        // Nothing was loaded or diarized; the meeting has channel labels, so its window shows the speakers banner.
        #expect(made.withLock { $0 } == 0)
        #expect(diarizer.calls == 0)
        #expect(diarizer.releases == 0)
        #expect(try rig.store.speakerMode(of: rig.meetingID) == .channels)
        #expect(try rig.store.speakers(meetingID: rig.meetingID).map(\.label) == ["Ja", "Inni"])
    }

    /// The short meeting's requirement is 0 (below the 30-minute row there is no requirement), not the 3-hour
    /// peak: 2.3 GiB available is less than 1.5 × the 3-hour peak (2.42 GiB), and the 12 s track is diarized.
    @Test func aShortTrackIsNotRefusedForLackingTheThreeHourMemoryRequirement() async throws {
        let rig = try Rig()
        let available: UInt64 = 2_469_606_656  // 2.3 GiB
        let diarizer = ScriptedDiarizer([.success([span("S1", 0, 4_000)]), .success([span("S1", 5_000, 9_000)])])
        let outcome = await rig.finalizer(diarizer: diarizer, availableMemory: { available }).run(
            meetingID: rig.meetingID, uuid: rig.uuid)
        #expect(outcome == .diarized(speakers: 2))
        #expect(diarizer.calls == 2)
    }

    /// Before LIN-119 there was no free-memory check; a track shorter than the shortest measured one keeps
    /// that behaviour (requirement 0), so the memory guard cannot make a short meeting worse.
    @Test func aShortTrackRunsEvenWhenTheMachineReportsNoFreeMemory() async throws {
        let rig = try Rig()
        let diarizer = ScriptedDiarizer([.success([span("S1", 0, 4_000)]), .success([span("S1", 5_000, 9_000)])])
        let outcome = await rig.finalizer(diarizer: diarizer, availableMemory: { 0 }).run(
            meetingID: rig.meetingID, uuid: rig.uuid)
        #expect(outcome == .diarized(speakers: 2))
        #expect(diarizer.calls == 2)
    }

    @Test func aThreeHourTrackIsRefusedWithThatSameMemory() async throws {
        let rig = try Rig()
        try rig.extend(.mic, toSamples: 3 * 60 * 60 * SpoolFormat.sampleRate)
        let available: UInt64 = 2_469_606_656  // 2.3 GiB, below 1.5 × the measured 3 h peak
        let diarizer = ScriptedDiarizer([.success([span("S1", 0, 4_000)])])
        let outcome = await rig.finalizer(diarizer: diarizer, availableMemory: { available }).run(
            meetingID: rig.meetingID, uuid: rig.uuid)
        #expect(outcome == .fallback(.insufficientMemory))
        #expect(diarizer.calls == 0)
        #expect(diarizer.releases == 0)
        #expect(try rig.store.speakerMode(of: rig.meetingID) == .channels)
        #expect(try rig.store.speakers(meetingID: rig.meetingID).map(\.label) == ["Ja", "Inni"])
    }

    @Test func aTrackOverTheTimeLimitIsCancelledAndFallsBackToChannels() async throws {
        let rig = try Rig()
        let clock = LintelTestSupport.TestClock()
        let diarizer = StallingDiarizer(sleep: clock.sleeper)
        let budget = DiarizationBudget(maximumProcessingDuration: .milliseconds(50))
        let log = OutcomeLog()
        let finalizer = MeetingFinalizer(
            store: rig.store, keys: rig.keys, spool: rig.spool, isEnabled: { true },
            modelFolder: { URL(filePath: "/models") }, makeDiarizer: { _ in diarizer }, budget: budget,
            availableMemory: { .max }, sleep: clock.sleeper,
            onOutcome: { id, outcome in log.record(id, outcome) })
        let task = Task { await finalizer.run(meetingID: rig.meetingID, uuid: rig.uuid) }
        // The limit timer and the diarizer's own sleep are both waiting on the test clock.
        #expect(await clock.waitForSleepers(2))
        clock.advance(by: .milliseconds(50))
        let timedOut = await task.value
        #expect(timedOut == .fallback(.timedOut))
        #expect(diarizer.calls == 1)
        #expect(diarizer.cancelled)
        #expect(diarizer.releases == 1)
        #expect(log.outcomes.last == .fallback(.timedOut))
        #expect(try rig.store.speakerMode(of: rig.meetingID) == .channels)
        #expect(try rig.store.speakers(meetingID: rig.meetingID).map(\.label) == ["Ja", "Inni"])
    }

    /// One limit covers the whole track, the retry included: two attempts of 0.6 s under a 1 s limit time out
    /// at 1 s instead of succeeding at 1.2 s (the per-attempt limit this replaces let it succeed).
    @Test func theTimeLimitCoversEveryAttemptOfATrack() async throws {
        let rig = try Rig(mic: [(0, 4_000)], system: [])
        let clock = LintelTestSupport.TestClock()
        let cancelledAttempt = LintelTestSupport.Latch()
        let diarizer = SlowFailingDiarizer(sleep: { duration in
            do {
                try await clock.sleeper(duration)
            } catch {
                cancelledAttempt.open()
                throw error
            }
        })
        let budget = DiarizationBudget(maximumProcessingDuration: .seconds(1))
        let finalizer = MeetingFinalizer(
            store: rig.store, keys: rig.keys, spool: rig.spool, isEnabled: { true },
            modelFolder: { URL(filePath: "/models") }, makeDiarizer: { _ in diarizer }, budget: budget,
            availableMemory: { .max }, sleep: clock.sleeper)
        let task = Task { await finalizer.run(meetingID: rig.meetingID, uuid: rig.uuid) }
        // First attempt: the limit timer (due at 1 s) and the attempt's own 0.6 s sleep.
        #expect(await clock.waitForSleepers(2))
        clock.advance(by: .milliseconds(600))
        // The retry sleeps again (due at 1.2 s) under the same timer, still due at 1 s.
        #expect(await clock.waitForSleepers(2))
        clock.advance(by: .milliseconds(400))
        // With one limit per track the timer fires now and cancels the second attempt's own sleep. Its
        // cancellation (not the cancelled first-attempt timer) is what the latch records.
        if await cancelledAttempt.wait(guard: .seconds(5), "the second attempt to be cancelled") {
            let outcome = await task.value
            #expect(outcome == .fallback(.timedOut))
        } else {
            // A per-attempt limit would let the second attempt finish at 1.2 s; show that it did.
            clock.advance(by: .milliseconds(200))
            let outcome = await task.value
            #expect(outcome == .fallback(.timedOut))
        }
        #expect(diarizer.calls == 2)
        #expect(diarizer.releases == 1)
        #expect(try rig.store.speakerMode(of: rig.meetingID) == .channels)
    }

    /// The default limit follows the track's own length: a 60-minute track gets 4 × 90.1 s = 361 s (not the
    /// 213 s minimum), so advancing past 213 s does not time it out and 361 s does.
    @Test func theDefaultTimeLimitFollowsTheTrackLength() async throws {
        let rig = try Rig(mic: [(0, 4_000)], system: [])
        try rig.extend(.mic, toSamples: 60 * 60 * SpoolFormat.sampleRate)
        let clock = LintelTestSupport.TestClock()
        let diarizer = StallingDiarizer(sleep: clock.sleeper, stall: .seconds(3_600))
        let finalizer = MeetingFinalizer(
            store: rig.store, keys: rig.keys, spool: rig.spool, isEnabled: { true },
            modelFolder: { URL(filePath: "/models") }, makeDiarizer: { _ in diarizer },
            availableMemory: { .max }, sleep: clock.sleeper)
        let task = Task { await finalizer.run(meetingID: rig.meetingID, uuid: rig.uuid) }
        #expect(await clock.waitForSleepers(2))
        clock.advance(by: .seconds(213))
        #expect(clock.wokenDeadlines.isEmpty)
        clock.advance(by: .seconds(148))
        #expect(await task.value == .fallback(.timedOut))
        #expect(clock.wokenDeadlines == [TestInstant(offset: .seconds(361))])
        #expect(diarizer.cancelled)
        #expect(try rig.store.speakerMode(of: rig.meetingID) == .channels)
    }

    @Test func everyFallbackReasonHasAClosedLogCodeOfItsOwn() {
        let codes = [
            DiarizationOutcome.Reason.modelMissing, .overBudget, .insufficientMemory, .timedOut, .failed,
            .spoolUnavailable,
        ].map(\.logCode.rawValue)
        #expect(
            codes == ["modelMissing", "overBudget", "insufficientMemory", "timedOut", "failed", "spoolUnavailable"])
        #expect(Set(codes).count == codes.count)
    }

    /// No unit test can sleep the Mac, so this pins the clock the default limit sleeper names:
    /// `Clock.suspending` stops while the system sleeps, `Clock.continuous` keeps counting and would expire
    /// the limit on wake.
    @Test func theDefaultTimeLimitSleepsOnTheSuspendingClock() throws {
        let source = try String(
            contentsOf: TestPaths.meetingsSource(named: "MeetingFinalizer.swift"), encoding: .utf8)
        #expect(source.contains("Task.sleep(for: $0, clock: .suspending)"))
        #expect(!source.contains("clock: .continuous"))
    }

    @Test func aMissingModelFallsBackWithoutCreatingADiarizer() async throws {
        let rig = try Rig()
        let diarizer = ScriptedDiarizer([])
        let outcome = await rig.finalizer(folder: nil, diarizer: diarizer).run(
            meetingID: rig.meetingID, uuid: rig.uuid)
        #expect(outcome == .fallback(.modelMissing))
        #expect(try rig.store.speakerMode(of: rig.meetingID) == .channels)
        #expect(diarizer.calls == 0)
    }

    @Test func anUnreadableSpoolFallsBack() async throws {
        let rig = try Rig()
        try FileManager.default.removeItem(at: rig.spool.file(for: rig.uuid, track: .system))
        let diarizer = ScriptedDiarizer([.success([span("S1", 0, 4_000)])])
        let outcome = await rig.finalizer(diarizer: diarizer).run(meetingID: rig.meetingID, uuid: rig.uuid)
        #expect(outcome == .fallback(.spoolUnavailable))
        #expect(try rig.store.speakerMode(of: rig.meetingID) == .channels)
    }

    @Test func aSpoolEncryptedForAnotherMeetingKeyFallsBack() async throws {
        let rig = try Rig()
        let wrong = MeetingFinalizer(
            store: rig.store, keys: try testKeys(3), spool: rig.spool, isEnabled: { true },
            modelFolder: { URL(filePath: "/models") }, makeDiarizer: { _ in ScriptedDiarizer([]) },
            availableMemory: { .max })
        let outcome = await wrong.run(meetingID: rig.meetingID, uuid: rig.uuid)
        #expect(outcome == .fallback(.spoolUnavailable))
    }

    @Test func diarizationOffGivesModeNoneWithoutTouchingTheModelOrTheSpool() async throws {
        let rig = try Rig()
        let diarizer = ScriptedDiarizer([])
        let outcome = await rig.finalizer(enabled: false, diarizer: diarizer).run(
            meetingID: rig.meetingID, uuid: rig.uuid)
        #expect(outcome == .disabled)
        #expect(try rig.store.speakerMode(of: rig.meetingID) == SpeakerMode.none)
        #expect(try rig.store.speakers(meetingID: rig.meetingID).isEmpty)
        #expect(diarizer.calls == 0 && diarizer.releases == 0)
        // The track stays on the segment as a hint.
        let channels = try rig.store.read { db in
            try String.fetchAll(db, sql: "SELECT DISTINCT channel FROM meeting_segment ORDER BY channel")
        }
        #expect(channels == ["mic", "system"])
    }

    @Test func aMeetingWithoutSegmentsHasNothingToLabel() async throws {
        let rig = try Rig(mic: [], system: [])
        let diarizer = ScriptedDiarizer([])
        let outcome = await rig.finalizer(diarizer: diarizer).run(meetingID: rig.meetingID, uuid: rig.uuid)
        #expect(outcome == .nothingToLabel)
        #expect(diarizer.calls == 0)
    }

    @Test func runningTwiceStartsFromACleanSlate() async throws {
        let rig = try Rig()
        let script: [Result<[DiarizedSpan], any Error>] = [
            .success([span("S1", 0, 4_000)]), .success([span("S1", 5_000, 9_000)]),
        ]
        _ = await rig.finalizer(diarizer: ScriptedDiarizer(script)).run(meetingID: rig.meetingID, uuid: rig.uuid)
        _ = await rig.finalizer(diarizer: ScriptedDiarizer(script)).run(meetingID: rig.meetingID, uuid: rig.uuid)
        #expect(try rig.store.speakerCount(meetingID: rig.meetingID) == 2)
    }

    // MARK: A later finalization that recognises nobody

    /// The ways a later finalization ends without recognising anybody. All names are fictional.
    enum Unrecognised: CaseIterable, Sendable {
        case modelMissing, insufficientMemory, overBudget, failed, spoolUnavailable, disabled
    }

    @Test(arguments: Unrecognised.allCases)
    func aLaterFinalizationThatRecognisesNobodyKeepsTheSpeakers(_ way: Unrecognised) async throws {
        let rig = try Rig(system: [(5_000, 7_000), (7_500, 9_000)])
        let before = try await recognisedAndNamed(rig)
        let outcome: DiarizationOutcome
        switch way {
        case .modelMissing:
            outcome = await rig.finalizer(folder: nil, diarizer: ScriptedDiarizer([])).run(
                meetingID: rig.meetingID, uuid: rig.uuid)
            #expect(outcome == .fallback(.modelMissing))
        case .insufficientMemory:
            outcome = await rig.finalizer(
                diarizer: ScriptedDiarizer([]), budget: DiarizationBudget(minimumAvailableMemoryBytes: 2_000),
                availableMemory: { 1_999 }
            ).run(meetingID: rig.meetingID, uuid: rig.uuid)
            #expect(outcome == .fallback(.insufficientMemory))
        case .overBudget:
            outcome = await rig.finalizer(
                diarizer: ScriptedDiarizer([]),
                budget: DiarizationBudget(maximumSamplesPerTrack: 5 * SpoolFormat.sampleRate)
            ).run(meetingID: rig.meetingID, uuid: rig.uuid)
            #expect(outcome == .fallback(.overBudget))
        case .failed:
            let failing = ScriptedDiarizer([.failure(DiarizationError.failed), .failure(DiarizationError.failed)])
            outcome = await rig.finalizer(diarizer: failing).run(meetingID: rig.meetingID, uuid: rig.uuid)
            #expect(outcome == .fallback(.failed))
        case .spoolUnavailable:
            try FileManager.default.removeItem(at: rig.spool.directory(for: rig.uuid))
            outcome = await rig.finalizer(diarizer: ScriptedDiarizer([])).run(
                meetingID: rig.meetingID, uuid: rig.uuid)
            #expect(outcome == .fallback(.spoolUnavailable))
        case .disabled:
            outcome = await rig.finalizer(enabled: false, diarizer: ScriptedDiarizer([])).run(
                meetingID: rig.meetingID, uuid: rig.uuid)
            #expect(outcome == .disabled)
        }
        try expectUnchanged(rig, before)
    }

    @Test func aLaterFinalizationOverTheTimeLimitKeepsTheSpeakers() async throws {
        let rig = try Rig(system: [(5_000, 7_000), (7_500, 9_000)])
        let before = try await recognisedAndNamed(rig)
        let clock = LintelTestSupport.TestClock()
        let diarizer = StallingDiarizer(sleep: clock.sleeper)
        let finalizer = MeetingFinalizer(
            store: rig.store, keys: rig.keys, spool: rig.spool, isEnabled: { true },
            modelFolder: { URL(filePath: "/models") }, makeDiarizer: { _ in diarizer },
            budget: DiarizationBudget(maximumProcessingDuration: .milliseconds(50)), availableMemory: { .max },
            sleep: clock.sleeper)
        let task = Task { await finalizer.run(meetingID: rig.meetingID, uuid: rig.uuid) }
        #expect(await clock.waitForSleepers(2))
        clock.advance(by: .milliseconds(50))
        #expect(await task.value == .fallback(.timedOut))
        try expectUnchanged(rig, before)
    }

    /// What was said after the crash has no speaker when the earlier ones are kept; it stays in the transcript, the
    /// export and what the notes are written from.
    @Test func aSegmentAddedSinceStaysInTheTranscriptWithoutASpeaker() async throws {
        let rig = try Rig(system: [(5_000, 7_000), (7_500, 9_000)])
        _ = try await recognisedAndNamed(rig)
        try rig.store.insertSegment(
            meetingID: rig.meetingID, channel: .system, startMs: 9_500, endMs: 11_000, text: "added later")
        _ = await rig.finalizer(folder: nil, diarizer: ScriptedDiarizer([])).run(
            meetingID: rig.meetingID, uuid: rig.uuid)

        let document = try #require(try rig.store.loadDocument(id: rig.meetingID))
        let added = try #require(document.segments.first { $0.text == "added later" })
        #expect(added.speakerID == nil)
        #expect(MarkdownExporter.export(document).contains("Unknown speaker: added later"))
        let utterance = try #require(NotesUtterance.make(from: document).first { $0.text.contains("added later") })
        #expect(utterance.speaker == "?")
    }

    /// The tracks' labels of an earlier finalization keep their names too when the recognition is off now.
    @Test func turningRecognitionOffKeepsTheTrackNames() async throws {
        let rig = try Rig()
        _ = await rig.finalizer(folder: nil, diarizer: ScriptedDiarizer([])).run(
            meetingID: rig.meetingID, uuid: rig.uuid)
        let tracks = try rig.store.speakers(meetingID: rig.meetingID)
        try rig.store.renameSpeaker(tracks[1].id, label: "Zofia Wysocka")

        _ = await rig.finalizer(enabled: false, diarizer: ScriptedDiarizer([])).run(
            meetingID: rig.meetingID, uuid: rig.uuid)

        #expect(try rig.store.speakers(meetingID: rig.meetingID).map(\.label) == ["Ja", "Zofia Wysocka"])
        #expect(try rig.store.speakerMode(of: rig.meetingID) == .channels)
    }

    /// A mode that cannot be read says nothing about the speakers, so nothing is written over them.
    @Test func speakersWhoseModeCannotBeReadAreNotReplaced() async throws {
        let rig = try Rig(system: [(5_000, 7_000), (7_500, 9_000)])
        _ = try await recognisedAndNamed(rig)
        let speakers = try rig.store.speakers(meetingID: rig.meetingID)
        try rig.store.write { db in try db.execute(sql: "UPDATE meeting SET speaker_mode = 'unreadable'") }

        _ = await rig.finalizer(folder: nil, diarizer: ScriptedDiarizer([])).run(
            meetingID: rig.meetingID, uuid: rig.uuid)

        #expect(try rig.store.speakers(meetingID: rig.meetingID) == speakers)
    }

    private struct Recognised {
        let speakers: [MeetingsStore.SpeakerRow]
        let states: [MeetingsStore.SpeakerNameState]
        let links: [Int64: Int64]
    }

    /// A first finalization that recognised three speakers; the user then named two and marked the third "To ja".
    private func recognisedAndNamed(_ rig: Rig) async throws -> Recognised {
        let script: [Result<[DiarizedSpan], any Error>] = [
            .success([span("S1", 0, 4_000)]), .success([span("S1", 5_000, 7_000), span("S2", 7_500, 9_000)]),
        ]
        _ = await rig.finalizer(diarizer: ScriptedDiarizer(script)).run(meetingID: rig.meetingID, uuid: rig.uuid)
        let planned = try rig.store.speakers(meetingID: rig.meetingID)
        #expect(try rig.store.markSelf(speakerID: planned[1].id))
        try rig.store.renameSpeaker(planned[0].id, label: "Bogdan Testowy")
        try rig.store.renameSpeaker(planned[2].id, label: "Zofia Wysocka")
        return Recognised(
            speakers: try rig.store.speakers(meetingID: rig.meetingID),
            states: try rig.store.speakerNameStates(meetingID: rig.meetingID), links: try speakerLinks(rig))
    }

    private func expectUnchanged(_ rig: Rig, _ before: Recognised) throws {
        #expect(before.speakers.map(\.label) == ["Bogdan Testowy", "Ja", "Zofia Wysocka"])
        #expect(try rig.store.speakers(meetingID: rig.meetingID) == before.speakers)
        #expect(try rig.store.speakerNameStates(meetingID: rig.meetingID) == before.states)
        #expect(try speakerLinks(rig) == before.links)
        #expect(try rig.store.speakerMode(of: rig.meetingID) == .diarized)
        #expect(try rig.store.diarizationModelID(of: rig.meetingID) == "diarization-test")
    }

    // MARK: Through the session hook

    @Test func theHookRunsInsideASessionBeforeTheMeetingIsReadyAndTheSpoolGoesAfterwards() async throws {
        let sessionRig = try SessionRig(texts: [11: "Dzień dobry", 12: "Hello there"])
        var mic = TrackScript()
        mic.silence(1)
        mic.say(11, seconds: 3)
        mic.silence(12)
        var system = TrackScript()
        system.silence(6)
        system.say(12, seconds: 3)
        system.silence(7)
        let uuid = UUID()
        let diarizer = ScriptedDiarizer([.success([span("S1", 1_000, 4_000)]), .success([span("S1", 6_000, 9_000)])])
        let finalizer = MeetingFinalizer(
            store: sessionRig.store, keys: sessionRig.keys, spool: sessionRig.spool, isEnabled: { true },
            modelFolder: { URL(filePath: "/models") }, makeDiarizer: { _ in diarizer },
            availableMemory: { .max })
        let statusSeen = Mutex<MeetingStatus?>(nil)
        let spoolSeen = Mutex(false)
        let store = sessionRig.store
        let spool = sessionRig.spool
        let hook = finalizer.hook
        let session = sessionRig.session(
            mic: mic, system: system, uuid: uuid,
            beforeReady: { id, uuid in
                await hook(id, uuid)
                statusSeen.withLock { $0 = try? store.status(of: id) }
                spoolSeen.withLock { $0 = FileManager.default.fileExists(atPath: spool.directory(for: uuid).path) }
            })
        let id = try await session.start()
        sessionRig.mic.push(mic.samples)
        sessionRig.system.push(system.samples)
        sessionRig.mic.end()
        sessionRig.system.end()
        let outcome = await session.finish()

        #expect(outcome.result == .ready)
        #expect(statusSeen.withLock { $0 } == .processing)
        #expect(spoolSeen.withLock { $0 })
        #expect(try store.speakerMode(of: id) == .diarized)
        #expect(try store.speakers(meetingID: id).map(\.label) == ["Ja", "Mówca 1"])
        #expect(try store.status(of: id) == .ready)
        #expect(!FileManager.default.fileExists(atPath: spool.directory(for: uuid).path))
        #expect(diarizer.releases == 1)
    }
}

@Suite struct FinalizerCancellationHookTests {
    @Test func aDiarizationCancelledByTheEngineKeepsTheMeetingFromBecomingReady() async throws {
        let sessionRig = try SessionRig(texts: [12: "Text"])
        var mic = TrackScript()
        mic.silence(1)
        mic.say(12, seconds: 3)
        mic.silence(12)
        let diarizer = ScriptedDiarizer([.failure(CancellationError())])
        let finalizer = MeetingFinalizer(
            store: sessionRig.store, keys: sessionRig.keys, spool: sessionRig.spool, isEnabled: { true },
            modelFolder: { URL(filePath: "/models") }, makeDiarizer: { _ in diarizer },
            availableMemory: { .max })
        let uuid = UUID()
        let session = sessionRig.session(
            mic: mic, system: nil, uuid: uuid, withSystem: false, beforeReady: finalizer.hook)
        let id = try await session.start()
        sessionRig.mic.push(mic.samples)
        sessionRig.mic.end()
        let outcome = await session.finish()
        #expect(outcome.result == .incomplete)
        #expect(try sessionRig.store.status(of: id) == .incomplete)
        #expect(try sessionRig.store.audioState(of: id) == .spool)
    }
}

/// `MeetingFinalizer` has no default for `availableMemory` (the old `{ .max }` default hid a missing wiring
/// from every test); this checks that the runtime's finalizer reads the machine's real free memory.
@MainActor
@Suite struct RuntimeFinalizerWiringTests {
    @Test func theRuntimesFinalizerReadsTheMachinesFreeMemory() throws {
        let harness = try MeetingsHarness()
        let keys = try testKeys()
        let store = try MeetingsStore.open(in: harness.pluginDirectory, keys: keys)
        let spool = SpoolStorage(pluginDirectory: harness.pluginDirectory)
        let runtime = MeetingsRuntime(context: harness.context, settings: harness.meetingsSettings)
        let finalizer = runtime.makeFinalizer(store: store, keys: keys, spool: spool)
        let available = finalizer.availableMemory()
        #expect(available > 0)
        #expect(available < .max)
    }
}
