import Foundation
import GRDB
import LintelSpeech
import LintelTestSupport
import Testing
import os

@testable import LintelAudio
@testable import MeetingsPlugin

/// Rings after every commit of the store it observes.
private final class CommitBell: TransactionObserver, Sendable {
    let bell = ChangeBell()

    func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool { true }
    func databaseDidChange(with event: DatabaseEvent) {}
    func databaseDidCommit(_ db: Database) { bell.ring() }
    func databaseDidRollback(_ db: Database) {}
}

/// `meeting.ended_at` is when the recording was told to end, however long the transcript takes afterwards.
@Suite struct MeetingEndTimeTests {
    enum End: CaseIterable {
        case stop, stopThenQuit, quit, timeLimit, fullDisk, inputLost
    }

    private static let start = Date(timeIntervalSince1970: 1_800_000_000)

    private static func speech() -> TrackScript {
        var track = TrackScript()
        track.silence(1)
        track.say(81, seconds: 2)
        track.silence(12)
        return track
    }

    private static func endedAt(_ rig: SessionRig, _ id: Int64) throws -> Date? {
        try rig.store.read {
            try Double.fetchOne($0, sql: "SELECT ended_at FROM meeting WHERE id = ?", arguments: [id])
        }.map(Date.init(timeIntervalSince1970:))
    }

    @Test(arguments: End.allCases)
    func theEndIsWhenTheRecordingWasToldToEnd(_ end: End) async throws {
        let rig = try SessionRig(texts: [81: "Said before the end"])
        let time = Shared(Self.start)
        let diskIsFull = Shared(false)
        var limits = rig.shortLimits
        if end == .timeLimit { limits.maximumDuration = .seconds(20) }
        rig.engine.gate.close()
        let track = Self.speech()
        let session = rig.session(
            mic: track, system: nil, limits: limits,
            freeSpace: { _ in diskIsFull.get() ? 10_000_000 : Int64.max }, withSystem: false, now: { time.get() })
        let log = SessionEventLog(session)
        let id = try await session.start()
        time.update { $0 += 600 }
        let told = time.get()
        if end == .fullDisk { diskIsFull.update { $0 = true } }
        rig.mic.push(track.samples)

        var stopping: Task<MeetingSession.Outcome, Never>?
        switch end {
        case .stop, .stopThenQuit: stopping = Task { await session.finish() }
        case .quit: await session.stopCapture()
        case .timeLimit: rig.mic.push([Float](repeating: 0, count: 6 * rate))
        case .fullDisk: break
        case .inputLost: rig.mic.end()
        }
        #expect(await log.wait { $0 == .stateChanged(.finishing) })
        // The transcript is still being written.
        time.update { $0 += 300 }
        if end == .stopThenQuit { await session.stopCapture() }
        time.update { $0 += 300 }
        rig.engine.gate.open()
        let outcome: MeetingSession.Outcome
        if let stopping { outcome = await stopping.value } else { outcome = await session.finish() }

        #expect(outcome.result == .ready)
        #expect(try Self.endedAt(rig, id) == told)
    }

    /// Told to end while an input was still opening: what already recorded is kept and ends then.
    @Test(arguments: [false, true])
    func theEndIsWhenItWasToldWhileAnInputWasStillOpening(quits: Bool) async throws {
        let rig = try SessionRig(texts: [81: "Said before the end"])
        let time = Shared(Self.start)
        let slow = SlowStartInput()
        let track = Self.speech()
        let session = rig.session(
            mic: track, system: TrackScript(), systemAudio: slow, now: { time.get() })
        let starting = Task { try await session.start() }
        #expect(await slow.entered.wait { slow.isEntered })
        time.update { $0 += 600 }
        let told = time.get()
        rig.mic.push(track.samples)

        var stopping: Task<MeetingSession.Outcome, Never>?
        if quits {
            await session.stopCapture()
        } else {
            stopping = Task { await session.finish() }
            #expect(await spin { await session.isFinishPending })
        }
        time.update { $0 += 300 }
        slow.gate.open()
        let id = try await starting.value
        let outcome: MeetingSession.Outcome
        if let stopping { outcome = await stopping.value } else { outcome = await session.finish() }

        #expect(outcome.result == .ready)
        #expect(try Self.endedAt(rig, id) == told)
    }

    /// Nothing was told to end: the one input that was open is lost while the other still opens, and the end is
    /// when that one failed.
    @Test func theEndAfterTheOnlyInputWasLostWhileTheOtherOpenedIsWhenThatOneAnswered() async throws {
        let rig = try SessionRig(texts: [81: "Said before the end"])
        let time = Shared(Self.start)
        let slow = SlowStartInput()
        slow.inner.setFailStart(true)
        let track = Self.speech()
        let session = rig.session(mic: track, system: TrackScript(), systemAudio: slow, now: { time.get() })
        let log = SessionEventLog(session)
        let starting = Task { try await session.start() }
        #expect(await slow.entered.wait { slow.isEntered })
        rig.mic.push(track.samples)
        rig.mic.end()
        #expect(await log.wait { $0 == .trackLost(.mic) })
        time.update { $0 += 600 }
        slow.gate.open()
        let id = try await starting.value

        #expect(await session.finish().result == .ready)
        #expect(try Self.endedAt(rig, id) == time.get())
    }

    /// The app ends while the transcript is being written: the next launch keeps the end the library has, settles or
    /// finishes the meeting, and the kept audio ages from that end.
    @Test(arguments: [false, true])
    func aMeetingCutOffWhileProcessingKeepsItsEnd(resumes: Bool) async throws {
        let rig = try SessionRig(texts: [81: "Said before the end"])
        let time = Shared(Self.start)
        let uuid = UUID()
        let name = SpoolStorage.name(of: uuid)
        rig.engine.gate.close()
        let track = Self.speech()
        let session = rig.session(mic: track, system: nil, uuid: uuid, withSystem: false, now: { time.get() })
        let id = try await session.start()
        time.update { $0 += 600 }
        let told = time.get()
        rig.mic.push(track.samples)
        let commits = CommitBell()
        try rig.store.write { $0.add(transactionObserver: commits, extent: .observerLifetime) }
        let stopping = Task { await session.finish() }
        let (store, spool, keys) = (rig.store, rig.spool, rig.keys)
        try #require(
            await commits.bell.wait("the sound to be saved") { (try? store.status(of: id)) == .processing })

        #expect(try Self.endedAt(rig, id) == told)
        // An end on the row does not make it a finished meeting.
        #expect(try store.detectionState(id)?.isLive == false)
        #expect(try store.applyRetention(cutoff: .distantFuture).isEmpty)
        #expect(try store.incompleteSpoolUUIDs().isEmpty)
        #expect(try store.expiredKeptSpoolUUIDs(cutoff: .distantFuture).isEmpty)

        let report = await MainActor.run {
            RecoveryJob(spool: spool, keys: keys, logger: Logger(subsystem: "tests", category: "end"))
                .recover(store: store, canResume: resumes)
        }
        if resumes {
            let engine = ScriptedEngine(texts: [81: "Said before the end"])
            let folder = rig.directory.url.appending(path: "model")
            let spans = track.spans
            let resumer = MeetingResumer(
                store: store, keys: keys, spool: spool, makeVAD: { _ in ScriptedVAD(spans) },
                speech: { _ in ResumeSpeech(engine: engine, modelID: "test-model", folder: folder) },
                lease: SpeechEngineLease(sleep: { try await NeverClock().sleep(for: $0) }),
                keepWarm: { .seconds(1) }, finalize: { _, _ in }, keepAudio: { true }, preRoll: .zero,
                postRoll: .zero)
            let meeting = try #require(report.toResume.first)
            #expect(await resumer.resume(meeting, acceptGap: false) { _ in } == .ready)
        } else {
            #expect(report.incomplete == [id])
        }

        #expect(try Self.endedAt(rig, id) == told)
        #expect(try store.status(of: id) == (resumes ? .ready : .incomplete))
        let duration = try store.read {
            try Int.fetchOne($0, sql: "SELECT duration_ms FROM meeting WHERE id = ?", arguments: [id])
        }
        #expect(duration == (resumes ? 15_000 : 0))
        #expect(try rig.rows(id).map(\.text) == (resumes ? ["Said before the end"] : []))
        #expect(try store.audioState(of: id) == (resumes ? .kept : .spool))
        #expect(FileManager.default.fileExists(atPath: spool.directory(for: uuid).path))
        #expect(try store.incompleteSpoolUUIDs() == (resumes ? [] : [name]))
        #expect(try store.expiredKeptSpoolUUIDs(cutoff: told) == [])
        #expect(try store.expiredKeptSpoolUUIDs(cutoff: told + 1) == (resumes ? [name] : []))

        // The process that was cut off is let go, so that the test leaves no task behind.
        rig.engine.gate.open()
        _ = await stopping.value
    }

    /// A short quiet recording: removed with its audio and reported as removed, or, when its row stays, ended at
    /// the stop like any other, however long the writes after it take.
    @Test(arguments: [false, true])
    func aShortQuietRecordingIsRemovedOrEndsAtTheStop(rowStays: Bool) async throws {
        let rig = try SessionRig()
        let time = Shared(Self.start)
        var track = TrackScript()
        track.silence(5)
        let uuid = UUID()
        let session = rig.session(mic: track, system: nil, uuid: uuid, withSystem: false, now: { time.get() })
        let id = try await session.start()
        if rowStays {
            try rig.store.write { db in
                try db.execute(
                    sql: "CREATE TRIGGER fail_here BEFORE DELETE ON meeting BEGIN SELECT RAISE(ABORT, 'fail'); END")
            }
        }
        time.update { $0 += 600 }
        let told = time.get()
        rig.store.onAdmitted.withLock { $0 = { time.update { $0 += 300 } } }
        rig.mic.push(track.samples)
        let outcome = await session.finish()
        rig.store.onAdmitted.withLock { $0 = nil }

        #expect(outcome.result == (rowStays ? .ready : .discarded))
        #expect(outcome.recordingRemoved == !rowStays)
        #expect(try rig.store.meetingCount() == (rowStays ? 1 : 0))
        #expect(try Self.endedAt(rig, id) == (rowStays ? told : nil))
        #expect(!FileManager.default.fileExists(atPath: rig.spool.directory(for: uuid).path))
    }

    /// "Finish" without the speech model leaves the end where it was.
    @MainActor
    @Test(arguments: [MeetingStatus.processing, .recording])
    func aFinishThatDoesNotSucceedKeepsTheEnd(_ status: MeetingStatus) async throws {
        let rig = try RecoveryRig(texts: [:])
        let mic = TrackScript.build([(1, 11, 3)], tail: 4)
        let meeting = try await rig.seed(status, mic: mic)
        let ended = RecoveryRig.now.addingTimeInterval(-600).timeIntervalSince1970
        try #require(rig.seedStoreAccess).write { db in
            try db.execute(sql: "UPDATE meeting SET ended_at = ? WHERE id = ?", arguments: [ended, meeting.id])
        }
        let library = rig.library(resumer: rig.resumerFactory(mic: mic, haveModel: false))
        library.open()
        let store = try #require(library.store)
        #expect(await pollUntil { (try? store.status(of: meeting.id)) == .incomplete && !library.isProcessing })
        #expect(try store.detectionState(meeting.id)?.endedAt == ended)

        let handle = try #require(library.finish(meetingID: meeting.id))
        for await _ in handle.events {}

        #expect(try store.status(of: meeting.id) == .incomplete)
        #expect(try store.detectionState(meeting.id)?.endedAt == ended)
        library.close()
    }

    @Test func aMeetingLeftUnfinishedEndsAtTheStopToo() async throws {
        let rig = try SessionRig()
        let time = Shared(Self.start)
        rig.engine.fail(81)
        rig.engine.gate.close()
        let track = Self.speech()
        let session = rig.session(mic: track, system: nil, withSystem: false, now: { time.get() })
        let log = SessionEventLog(session)
        let id = try await session.start()
        time.update { $0 += 600 }
        let told = time.get()
        rig.mic.push(track.samples)
        let stopping = Task { await session.finish() }
        #expect(await log.wait { $0 == .stateChanged(.finishing) })
        time.update { $0 += 300 }
        rig.engine.gate.open()

        #expect(await stopping.value.result == .incomplete)
        #expect(try Self.endedAt(rig, id) == told)
    }
}
