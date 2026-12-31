import Foundation
import GRDB
import LintelKit
import LintelTestSupport
import Testing

@testable import LintelProviders
@testable import MeetingsPlugin

/// A recording whose transcript is still being written counts as ended when it was stopped: what happens meanwhile
/// (the information about the actions, a choice of the model) is after it. Every case counts what was sent.
@MainActor
@Suite struct ActionsStoppedMeetingTests {
    /// A real recording into the plugin's library, with a clock of its own and a transcription the test holds.
    private struct Recording {
        let rig: FollowRig
        let session: SessionRig
        let recorder: MeetingSession
        let time = Shared(Date())
        let track: TrackScript

        /// `opening`: a second input, whose start waits until the test lets it answer.
        @MainActor init(
            _ rig: FollowRig, opening: SlowStartInput? = nil, maximumDuration: Duration? = nil,
            diskIsFull: Shared<Bool> = Shared(false)
        ) throws {
            self.rig = rig
            var track = TrackScript()
            track.silence(1)
            track.say(81, seconds: 2)
            track.silence(12)
            self.track = track
            session = try SessionRig(texts: [81: "Zatwierdzamy ten budżet bez zmian."])
            let time = time
            session.engine.gate.close()
            var limits = session.shortLimits
            if let maximumDuration { limits.maximumDuration = maximumDuration }
            recorder = session.session(
                mic: track, system: opening.map { _ in TrackScript() }, limits: limits,
                freeSpace: { _ in diskIsFull.get() ? 10_000_000 : Int64.max }, withSystem: opening != nil,
                systemAudio: opening, store: rig.store, now: { time.get() })
        }

        /// Records and stops at `date`; the transcript stays unwritten until `transcribe`.
        @MainActor func stop(at date: Date) async throws -> (id: Int64, finishing: Task<Void, Never>) {
            time.update { $0 = date.addingTimeInterval(-600) }
            let id = try await recorder.start()
            session.mic.push(track.samples)
            time.update { $0 = date }
            let recorder = recorder
            let log = SessionEventLog(recorder)
            let finishing = Task { _ = await recorder.finish() }
            #expect(await log.wait { $0 == .stateChanged(.finishing) })
            // The turn that said it has taken the time of the stop.
            _ = await recorder.state
            return (id, finishing)
        }

        /// The transcript is ready, long after the stop; the notes are written and whatever follows them runs.
        @MainActor func transcribe(_ stopped: (id: Int64, finishing: Task<Void, Never>)) async throws {
            time.update { $0 = Date().addingTimeInterval(3600) }
            session.engine.gate.open()
            await stopped.finishing.value
            #expect(try rig.store.status(of: stopped.id) == .ready)
            for utterance in NotesFixtures.meeting() {
                try rig.store.insertSegment(
                    meetingID: stopped.id, channel: .system, startMs: utterance.startMs,
                    endMs: utterance.startMs + 2_000, text: utterance.text)
            }
            rig.plugin.library.meetingReady(stopped.id)
            await rig.settle()
        }
    }

    private static func waitsForItsClick(_ rig: FollowRig, _ id: Int64, _ reason: ActionSearchWait) async throws {
        #expect(rig.process.contentRuns == 1, "the notes only")
        #expect(rig.actionRuns == 0)
        let key = try rig.key(id)
        #expect(try rig.store.actionsStatus(of: id) == .needsWriter)
        #expect(await rig.source.searchWait(for: key) == reason)
        #expect(await rig.source.searchOffer(for: key) == .anthropic)
    }

    /// Stopped more than a day before the information, so that the case holds whatever the information lets through
    /// of the last day: only the time of the stop is under test.
    @Test func stoppedBeforeTheInformationAndTranscribedAfterItWaitsForItsClick() async throws {
        var settings = FollowRig.earlier
        let since = Date().addingTimeInterval(-100 * 3600)
        settings["plugins.meetings.notesActionsSince"] = .integer(Int(since.timeIntervalSince1970 * 1000))
        let rig = try await FollowRig(settings)
        let recording = try Recording(rig)
        let stopped = try await recording.stop(at: Date().addingTimeInterval(-30 * 3600))
        await rig.showNotice()
        try await recording.transcribe(stopped)

        try await Self.waitsForItsClick(rig, stopped.id, .olderThanAutomaticSearch)
        await rig.stop()
    }

    enum Cause: CaseIterable { case timeLimit, fullDisk }

    /// The recording reached its limit, or the disk ran low, while the other input was still opening, and the
    /// information was on screen before that input answered.
    @Test(arguments: Cause.allCases)
    func endedBeforeTheInformationWhileAnInputStillOpenedWaitsForItsClick(_ cause: Cause) async throws {
        var settings = FollowRig.earlier
        let since = Date().addingTimeInterval(-100 * 3600)
        settings["plugins.meetings.notesActionsSince"] = .integer(Int(since.timeIntervalSince1970 * 1000))
        let rig = try await FollowRig(settings)
        let opening = SlowStartInput()
        let diskIsFull = Shared(false)
        let recording = try Recording(
            rig, opening: opening, maximumDuration: cause == .timeLimit ? .seconds(20) : nil, diskIsFull: diskIsFull)
        let recorder = recording.recorder
        let log = SessionEventLog(recorder)
        let told = Date().addingTimeInterval(-30 * 3600)
        recording.time.update { $0 = told.addingTimeInterval(-600) }
        let starting = Task { try await recorder.start() }
        #expect(await opening.entered.wait { opening.isEntered })
        recording.time.update { $0 = told }
        diskIsFull.update { $0 = cause == .fullDisk }
        recording.session.mic.push(recording.track.samples)
        recording.session.mic.push([Float](repeating: 0, count: 6 * rate))
        let said: MeetingSessionEvent = cause == .timeLimit ? .limitReached : .lowDisk
        #expect(await log.wait { $0 == said })
        // The turn that said it has taken the time of the end.
        #expect(await recorder.isFinishPending)
        await rig.showNotice()
        recording.time.update { $0 = Date().addingTimeInterval(1800) }
        opening.gate.open()
        let id = try await starting.value
        try await recording.transcribe((id, Task { _ = await recorder.finish() }))

        let ended = try rig.store.read {
            try Double.fetchOne($0, sql: "SELECT ended_at FROM meeting WHERE id = ?", arguments: [id])
        }
        #expect(ended == told.timeIntervalSince1970)
        try await Self.waitsForItsClick(rig, id, .olderThanAutomaticSearch)
        await rig.stop()
    }

    @Test func stoppedAfterTheInformationGoesOnce() async throws {
        let rig = try await FollowRig()
        await rig.showNotice()
        let recording = try Recording(rig)
        let stopped = try await recording.stop(at: Date().addingTimeInterval(10))
        try await recording.transcribe(stopped)

        #expect(rig.actionRuns == 1)
        await rig.stop()
    }

    @Test func stoppedBeforeTheChoiceOfTheModelAndTranscribedAfterItWaitsForItsClick() async throws {
        let rig = try await FollowRig(FollowRig.notesOnly)
        let recording = try Recording(rig)
        let stopped = try await recording.stop(at: Date().addingTimeInterval(-10))
        rig.provider.choose(.claudeCode)
        await rig.settle()
        try await recording.transcribe(stopped)

        try await Self.waitsForItsClick(rig, stopped.id, .olderThanChoice)
        await rig.stop()
    }

    @Test func stoppedAfterTheChoiceOfTheModelGoesOnce() async throws {
        let rig = try await FollowRig(FollowRig.notesOnly)
        rig.provider.choose(.claudeCode)
        await rig.settle()
        let recording = try Recording(rig)
        let stopped = try await recording.stop(at: Date().addingTimeInterval(10))
        try await recording.transcribe(stopped)

        #expect(rig.actionRuns == 1)
        await rig.stop()
    }
}
