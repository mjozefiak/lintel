import Foundation
import LintelAudio
import LintelKit
import LintelSpeech
import LintelTestSupport
import LintelUI
import Testing

@testable import LintelProviders
@testable import MeetingsPlugin

/// Spec `2026-12-09-post-meeting-actions`, step 1.5: the queue, its one job and every way it ends.
@MainActor
@Suite struct ActionsServiceTests {
    @Test func storedNotesStartOneDetectionOffTheMainActorAndItsResultIsStored() async throws {
        let rig = try ActionsRig()
        await rig.service.start()
        let id = try await rig.meeting()
        rig.notesStored(id)
        await rig.settle()
        #expect(rig.detector.meetings == [id])
        #expect(!rig.detector.ranOnMain)
        #expect(try rig.status(id) == .ok)
        #expect(try rig.actions(id).map(\.title) == ["Send the Zielony offer"])
        #expect(try rig.service.board.status(of: rig.uuid(id)) == .ready(count: 1))
        let writer = try rig.store.read { try String.fetchOne($0, sql: "SELECT actions_writer FROM meeting") }
        #expect(writer == ActionsFixtureSet.actionsMark)
    }

    /// A rig's library and its service are released when the rig goes: the library's close hook holds the service
    /// weakly, as the plugin's wiring does.
    @Test func anActionsRigIsReleasedWithItsLibrary() throws {
        let refs = try weakRefsOfARig()

        #expect(refs.library == nil)
        #expect(refs.service == nil)
    }

    private final class WeakRefs {
        weak var library: MeetingsLibrary?
        weak var service: ActionsService?
    }

    private func weakRefsOfARig() throws -> WeakRefs {
        let refs = WeakRefs()
        let rig = try ActionsRig()
        refs.library = rig.library
        refs.service = rig.service
        rig.library.close()
        return refs
    }

    /// The constant of the build.
    @Test func theReleaseGateIsOn() throws {
        #expect(ActionsReleaseGate.enabled)
        let rig = try ActionsRig()
        #expect(ActionsService.Dependencies(library: rig.library, settings: rig.settings).isReleased)
        #expect(ActionsService.Dependencies(library: rig.library, settings: rig.settings).detector == nil)
    }

    enum Missing: CaseIterable { case gate, detector, theSwitch, start, choice }

    @Test(arguments: Missing.allCases)
    func withoutOneConditionNothingIsQueuedAndNothingIsWritten(_ missing: Missing) async throws {
        var settings = ProviderFixtures.chosen
        if missing == .theSwitch { settings["plugins.meetings.actionsEnabled"] = .bool(false) }
        if missing == .choice { settings["plugins.meetings.notesProvider"] = nil }
        let rig = try ActionsRig(
            settings: settings, released: missing != .gate, detects: missing != .detector)
        if missing != .start { await rig.service.start() }
        let id = try await rig.meeting()
        let failed = try await rig.meeting()
        _ = try rig.store.beginDetection(failed)
        try rig.store.settleDetection(failed, as: .failed)
        let before = try ActionsRig.dump(rig.store)
        rig.notesStored(id)
        #expect(!rig.service.isBusy)
        #expect(await rig.service.retry(failed) == false)
        #expect(!rig.service.isBusy)
        #expect(rig.detector.started.count == 0)
        #expect(try ActionsRig.dump(rig.store) == before)
    }

    @Test func notesWrittenOnThisMacAreNeverSentToTheNotesProvider() async throws {
        let rig = try ActionsRig()
        await rig.service.start()
        let id = try await rig.meeting(provider: nil)
        // The origin and the row disagree: the job of the other notes does not take the meeting.
        rig.notesStored(id)
        await rig.settle()
        #expect(try rig.status(id) == ActionsStatus.none)
        rig.service.notesStored(id, origin: .builtIn)
        await rig.settle()
        #expect(try rig.status(id) == .needsWriter)
        #expect(rig.detector.started.count == 0)
    }

    enum Unfit: CaseIterable {
        case trashed, deleted, stale, notesRunning, notesFailed, detected, failedBefore, processing
    }

    @Test(arguments: Unfit.allCases)
    func aMeetingThatDoesNotFitAnyMoreIsDroppedWithoutAWrite(_ unfit: Unfit) async throws {
        let notes: NotesStatus =
            switch unfit {
            case .stale: .stale
            case .notesRunning: .running
            case .notesFailed: .failed
            default: .ok
            }
        let rig = try ActionsRig()
        await rig.service.start()
        let id = try await rig.meeting(notes: notes)
        switch unfit {
        case .trashed: _ = try rig.store.trash(uuid: rig.uuid(id), at: .now)
        case .deleted: try rig.store.deleteMeetings([id])
        case .detected:
            _ = try rig.store.beginDetection(id)
            _ = try rig.store.finishDetection(id, actions: [], writer: "w", promptVersion: "p", at: .now)
        case .failedBefore:
            _ = try rig.store.beginDetection(id)
            try rig.store.settleDetection(id, as: .failed)
        case .processing: try rig.store.setStatus(id, status: .processing)
        default: break
        }
        let before = try ActionsRig.dump(rig.store)
        rig.notesStored(id)
        await rig.settle()
        #expect(rig.detector.started.count == 0)
        #expect(try ActionsRig.dump(rig.store) == before)
    }

    @Test func jobsRunOneAtATimeInTheirOrderAndAMeetingIsQueuedOnce() async throws {
        let release = LintelTestSupport.Latch()
        let rig = try ActionsRig(.held(by: release))
        await rig.service.start()
        let ids = [try await rig.meeting(), try await rig.meeting(), try await rig.meeting()]
        for id in [ids[1], ids[0], ids[2], ids[0]] { rig.notesStored(id) }
        await rig.detector.started.wait(atLeast: 1)
        #expect(rig.service.queuedMeetings == [ids[0], ids[2]])
        release.open()
        await rig.settle()
        #expect(rig.detector.meetings == [ids[1], ids[0], ids[2]])
        #expect(rig.detector.mostAtOnce == 1)
    }

    enum Stop: CaseIterable { case trash, delete, theSwitch, noProvider, shutDown, close }

    private func stop(_ stop: Stop, _ id: Int64, in rig: ActionsRig) async throws {
        switch stop {
        case .trash:
            _ = try rig.store.trash(uuid: rig.uuid(id), at: .now)
            rig.service.libraryChanged()
        case .delete:
            try rig.store.deleteMeetings([id])
            rig.service.libraryChanged()
        case .theSwitch:
            rig.harness.settings.setValue(.bool(false), forKey: "plugins.meetings.actionsEnabled")
        case .noProvider:
            rig.settings.clearNotesProvider()
            rig.service.selectionChanged()
        case .shutDown: await rig.service.shutDown()
        case .close: rig.library.close()
        }
    }

    /// The detector is never opened: a stop that did not reach the job would leave the test waiting. The switch has no
    /// control yet and so no event: its job ends with the answer, which is not stored.
    @Test(arguments: Stop.allCases)
    func aRunningJobIsStoppedAndLeavesNothing(_ kind: Stop) async throws {
        let release = LintelTestSupport.Latch()
        let rig = try ActionsRig(.held(by: release))
        await rig.service.start()
        let id = try await rig.meeting()
        let uuid = try rig.uuid(id)
        rig.notesStored(id)
        await rig.detector.started.wait(atLeast: 1)
        #expect(try rig.status(id) == .running)
        #expect(rig.service.board.status(of: uuid) == .finding)
        try await stop(kind, id, in: rig)
        if kind == .theSwitch { release.open() }
        await rig.settle()
        await rig.detector.ended.wait(atLeast: 1)
        #expect(rig.service.board.status(of: uuid) == .none)
        if kind == .close { rig.library.open() }
        let store = try #require(rig.library.store)
        #expect(try store.actionsStatus(of: id) == (kind == .delete ? nil : ActionsStatus.none))
        #expect(try store.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM meeting_action") } == 0)
    }

    @Test(arguments: Stop.allCases)
    func aQueuedJobIsStoppedBeforeItStarts(_ kind: Stop) async throws {
        let release = LintelTestSupport.Latch()
        let rig = try ActionsRig(.held(by: release))
        await rig.service.start()
        let first = try await rig.meeting()
        let id = try await rig.meeting()
        rig.notesStored(first)
        rig.notesStored(id)
        await rig.detector.started.wait(atLeast: 1)
        try await stop(kind, id, in: rig)
        release.open()
        await rig.settle()
        #expect(rig.detector.meetings == [first])
        if kind == .close { rig.library.open() }
        let store = try #require(rig.library.store)
        #expect(try store.actionsStatus(of: id) == (kind == .delete ? nil : ActionsStatus.none))
    }

    /// The trash wins over a result that was on its way, also when the service was not told about it yet.
    @Test func aResultForAMeetingThatWasTrashedMeanwhileIsNotStored() async throws {
        let release = LintelTestSupport.Latch()
        let rig = try ActionsRig(.held(by: release))
        await rig.service.start()
        let id = try await rig.meeting()
        rig.notesStored(id)
        await rig.detector.started.wait(atLeast: 1)
        _ = try rig.store.trash(uuid: rig.uuid(id), at: .now)
        release.open()
        await rig.settle()
        _ = try rig.store.restore(uuids: [rig.uuid(id)])
        #expect(try rig.status(id) == ActionsStatus.none)
        #expect(try rig.actions(id).isEmpty)
    }

    /// Another meeting's trash says nothing about the running job.
    @Test func aChangeOfAnotherMeetingStopsNothing() async throws {
        let release = LintelTestSupport.Latch()
        let rig = try ActionsRig(.held(by: release))
        await rig.service.start()
        let id = try await rig.meeting()
        let other = try await rig.meeting()
        let queued = try await rig.meeting()
        for meeting in [id, other, queued] { rig.notesStored(meeting) }
        await rig.detector.started.wait(atLeast: 1)
        _ = try rig.store.trash(uuid: rig.uuid(other), at: .now)
        rig.service.libraryChanged()
        rig.service.libraryChanged()
        await waitForQueue(rig, [queued])
        release.open()
        await rig.settle()
        #expect(rig.detector.meetings == [id, queued])
        #expect(try rig.status(id) == .ok)
    }

    /// Every change is looked at, not only the first one while a job runs.
    @Test func aSecondChangeOfTheLibraryIsSeenToo() async throws {
        let release = LintelTestSupport.Latch()
        let rig = try ActionsRig(.held(by: release))
        await rig.service.start()
        let ids = [try await rig.meeting(), try await rig.meeting(), try await rig.meeting()]
        for id in ids { rig.notesStored(id) }
        await rig.detector.started.wait(atLeast: 1)
        _ = try rig.store.trash(uuid: rig.uuid(ids[1]), at: .now)
        rig.service.libraryChanged()
        await waitForQueue(rig, [ids[2]])
        _ = try rig.store.trash(uuid: rig.uuid(ids[2]), at: .now)
        rig.service.libraryChanged()
        await waitForQueue(rig, [])
        release.open()
        await rig.settle()
        #expect(rig.detector.meetings == [ids[0]])
    }

    private func waitForQueue(_ rig: ActionsRig, _ ids: [Int64]) async {
        #expect(await waitFor("the queue") { rig.service.queuedMeetings == ids })
    }

    @Test func afterShutDownNothingIsAcceptedUntilTheNextStart() async throws {
        let rig = try ActionsRig()
        await rig.service.start()
        let id = try await rig.meeting()
        await rig.service.shutDown()
        rig.notesStored(id)
        #expect(!rig.service.isBusy)
        await rig.service.start()
        rig.notesStored(id)
        await rig.settle()
        #expect(try rig.status(id) == .ok)
    }

    /// Codex cx419e major 3: a start whose read meets the library closing fills nothing: what the store no longer open
    /// said belongs to no open one, and the next `libraryChanged` fills the board from the one opened again. The
    /// pause after `ActionsIO.statuses` and before `board.fill` holds the start exactly there, so the close always
    /// comes after the read and before the fill. Without the guard on the open store the board fills again.
    @Test func aStartThatMeetsACloseLeavesTheBoardEmpty() async throws {
        let reached = LintelTestSupport.Latch()
        let proceed = LintelTestSupport.Latch()
        let armed = Shared(false)
        let rig = try ActionsRig { dependencies in
            dependencies.statusesReadPause = {
                guard armed.get() else { return }
                reached.open()
                _ = await proceed.wait()
            }
        }
        await rig.service.start()
        let id = try await rig.meeting()
        rig.notesStored(id)
        await rig.settle()
        let uuid = try rig.uuid(id)
        await rig.service.shutDown()
        #expect(rig.service.board.status(of: uuid) == .none)
        armed.update { $0 = true }
        let start = Task { await rig.service.start() }
        await reached.wait()
        rig.library.close()
        proceed.open()
        await start.value
        #expect(rig.service.board.snapshot.isEmpty)
    }

    /// A job that ignores its cancellation does not hold up the quit, and its late result goes nowhere.
    @Test func aJobThatDoesNotStopIsLeftBehind() async throws {
        let release = Flag()
        let clock = LintelTestSupport.TestClock()
        let detector = FakeDetector { material, _ in
            _ = await Task.detached { await release.wait() }.value
            return ActionsFixtureSet.detection(for: material)
        }
        let rig = try ActionsRig(detector) { $0.sleep = clock.sleeper }
        await rig.service.start()
        let id = try await rig.meeting()
        rig.notesStored(id)
        await detector.started.wait(atLeast: 1)
        let stopping = Task { await rig.service.shutDown() }
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(5))
        await stopping.value
        #expect(!rig.service.isBusy)
        let changes = rig.changes.get()
        rig.library.close()
        release.set()
        await detector.ended.wait(atLeast: 1)
        rig.library.open()
        #expect(try rig.status(id) == ActionsStatus.none)
        #expect(try rig.actions(id).isEmpty)
        #expect(rig.changes.get() == changes)
    }

    /// The job an earlier start left behind ends while the next start runs its own: it neither frees the queue nor takes
    /// a job from it.
    @Test func aJobLeftBehindDoesNotTouchTheQueueOfTheNextStart() async throws {
        let late = Flag()
        let release = LintelTestSupport.Latch()
        let clock = LintelTestSupport.TestClock()
        let calls = CountLatch()
        let detector = FakeDetector { material, _ throws(ActionsDetectionFailure) in
            if calls.increment() == 1 {
                _ = await Task.detached { await late.wait() }.value
            } else {
                guard await release.wait() else { throw .cancelled }
            }
            return ActionsFixtureSet.detection(for: material)
        }
        let rig = try ActionsRig(detector) { $0.sleep = clock.sleeper }
        await rig.service.start()
        let ids = [try await rig.meeting(), try await rig.meeting(), try await rig.meeting()]
        rig.notesStored(ids[0])
        await detector.started.wait(atLeast: 1)
        let stopping = Task { await rig.service.shutDown() }
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(5))
        await stopping.value

        await rig.service.start()
        rig.notesStored(ids[1])
        rig.notesStored(ids[2])
        await detector.started.wait(atLeast: 2)
        let uuid = try rig.uuid(ids[0])
        #expect(rig.service.board.status(of: uuid) == .finding)
        let changes = rig.changes.get()
        late.set()
        #expect(await waitFor("the late job to settle") { (try? rig.status(ids[0])) == ActionsStatus.none })
        // The database says "none": the board of this start says so too, and it is announced.
        #expect(await waitFor("the board to follow") { rig.service.board.status(of: uuid) == .none })
        #expect(await waitFor("the announcement") { rig.changes.get() == changes + 1 })
        #expect(rig.service.queuedMeetings == [ids[2]])
        release.open()
        await rig.settle()
        #expect(detector.meetings == ids)
        #expect(try rig.status(ids[0]) == ActionsStatus.none)
        #expect(try rig.status(ids[1]) == .ok && rig.status(ids[2]) == .ok)
    }

    /// Codex 6(a): without a job the entry of a deleted meeting must not stay on the board.
    @Test(arguments: [true, false])
    func aDeletedMeetingLeavesTheBoardWithoutAJob(permanently: Bool) async throws {
        let rig = try ActionsRig()
        await rig.service.start()
        let gone = try await rig.meeting()
        let kept = try await rig.meeting()
        for id in [gone, kept] { rig.notesStored(id) }
        await rig.settle()
        let goneUUID = try rig.uuid(gone)
        let keptUUID = try rig.uuid(kept)
        #expect(rig.service.board.status(of: goneUUID) == .ready(count: 1))
        #expect(!rig.service.isBusy)
        if permanently {
            try rig.store.deleteMeetings([gone])
        } else {
            _ = try rig.store.trash(uuid: goneUUID, at: .now)
        }
        rig.service.libraryChanged()
        #expect(await waitFor("the board to forget the meeting") { rig.service.board.status(of: goneUUID) == .none })
        #expect(rig.service.board.status(of: keptUUID) == .ready(count: 1))
    }

    /// A job an earlier start left behind holds the row `running`; the notes were written again meanwhile, so its end
    /// stores nothing and the meeting is queued again, once.
    @Test func aJobThatAnEarlierJobHeldOffRunsWhenThatOneEnds() async throws {
        let (rig, detector, late, clock) = try await leftBehind()
        let id = try await rig.meeting()
        rig.notesStored(id)
        await detector.started.wait(atLeast: 1)
        try await restart(rig, clock)
        try rewriteNotes(rig, id)
        rig.notesStored(id)
        await rig.settle()
        #expect(try rig.status(id) == .running)
        late.set()
        #expect(await waitFor("the meeting to be looked at again") { (try? rig.status(id)) == .ok })
        await rig.settle()
        #expect(detector.meetings == [id, id])
        #expect(try rig.actions(id).count == 1)
    }

    /// Several requests behind one late job (the shutdown cancelled it, so it put the status back): one more job, not
    /// one for each, and nothing after it.
    @Test func severalRequestsBehindALateJobMakeOneJob() async throws {
        let (rig, detector, late, clock) = try await leftBehind()
        let id = try await rig.meeting()
        rig.notesStored(id)
        await detector.started.wait(atLeast: 1)
        try await restart(rig, clock)
        rig.notesStored(id)
        rig.notesStored(id)
        await rig.settle()
        late.set()
        #expect(await waitFor("the meeting to be looked at again") { (try? rig.status(id)) == .ok })
        await rig.settle()
        #expect(detector.meetings == [id, id])
        #expect(try rig.actions(id).count == 1)
    }

    private func leftBehind() async throws -> (ActionsRig, FakeDetector, Flag, LintelTestSupport.TestClock) {
        let late = Flag()
        let calls = CountLatch()
        let detector = FakeDetector { material, _ throws(ActionsDetectionFailure) in
            if calls.increment() == 1 { _ = await Task.detached { await late.wait() }.value }
            return ActionsFixtureSet.detection(for: material)
        }
        let clock = LintelTestSupport.TestClock()
        let rig = try ActionsRig(detector) { $0.sleep = clock.sleeper }
        await rig.service.start()
        return (rig, detector, late, clock)
    }

    private func restart(_ rig: ActionsRig, _ clock: LintelTestSupport.TestClock) async throws {
        let stopping = Task { await rig.service.shutDown() }
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(5))
        await stopping.value
        await rig.service.start()
    }

    private func rewriteNotes(_ rig: ActionsRig, _ id: Int64) throws {
        _ = try rig.store.beginNotes(id)
        try rig.store.finishNotes(
            id, markdown: "Other notes", status: .ok, promptVersion: "1", model: nil, provider: "claude-code",
            providerModel: "claude-sonnet-5-5", droppedCount: 0, generatedAt: Date(timeIntervalSince1970: 2))
    }

    @Test(arguments: [
        ActionsDetectionFailure.writerUnavailable, .timedOut, .writerFailed, .unusableAnswer,
    ])
    func aFailureIsSettledAndCanBeRetried(_ failure: ActionsDetectionFailure) async throws {
        let fails = Shared(true)
        let detector = FakeDetector { material, _ throws(ActionsDetectionFailure) in
            if fails.get() { throw failure }
            return ActionsFixtureSet.detection(for: material)
        }
        let rig = try ActionsRig(detector)
        await rig.service.start()
        let id = try await rig.meeting()
        rig.notesStored(id)
        await rig.settle()
        #expect(try rig.status(id) == .failed)
        #expect(try rig.service.board.status(of: rig.uuid(id)) == .failed)
        // New notes do not try again by themselves, the user does.
        rig.notesStored(id)
        await rig.settle()
        #expect(detector.started.count == 1)
        fails.update { $0 = false }
        #expect(await rig.service.retry(id))
        await rig.settle()
        #expect(try rig.status(id) == .ok)
        #expect(await rig.service.retry(id) == false)
    }

    /// A retry that is stopped leaves the card that offers it.
    @Test func aStoppedRetryIsFailedAgain() async throws {
        let release = LintelTestSupport.Latch()
        let rig = try ActionsRig(.held(by: release))
        await rig.service.start()
        let id = try await rig.meeting()
        _ = try rig.store.beginDetection(id)
        try rig.store.settleDetection(id, as: .failed)
        #expect(await rig.service.retry(id))
        await rig.detector.started.wait(atLeast: 1)
        rig.settings.clearNotesProvider()
        rig.service.selectionChanged()
        await rig.settle()
        #expect(try rig.status(id) == .failed)
    }

    @Test func aRetryNeedsTheProviderThatWroteTheNotes() async throws {
        let rig = try ActionsRig()
        await rig.service.start()
        let id = try await rig.meeting()
        _ = try rig.store.beginDetection(id)
        try rig.store.settleDetection(id, as: .failed)
        rig.settings.clearNotesProvider()
        #expect(await rig.service.retry(id) == false)
        #expect(try rig.status(id) == .failed)
        #expect(rig.detector.started.count == 0)
    }

    @Test func aTrashedMeetingCannotBeTriedAgain() async throws {
        let rig = try ActionsRig()
        await rig.service.start()
        let id = try await rig.meeting()
        _ = try rig.store.beginDetection(id)
        try rig.store.settleDetection(id, as: .failed)
        _ = try rig.store.trash(uuid: rig.uuid(id), at: .now)
        #expect(await rig.service.retry(id) == false)
        #expect(!rig.service.isBusy)
    }

    @Test func aRefusedAuthorizationIsNoFailure() async throws {
        let rig = try ActionsRig(FakeDetector { _, _ throws(ActionsDetectionFailure) in throw .notAuthorized })
        await rig.service.start()
        let id = try await rig.meeting()
        rig.notesStored(id)
        await rig.settle()
        #expect(try rig.status(id) == ActionsStatus.none)
    }

    /// The speakers were assigned again while the job ran: its result points at rows that are gone.
    @Test func aSecondFinalizationWhileAJobRunsEndsFailedAndTheRetryReadsTheNewSpeakers() async throws {
        let release = LintelTestSupport.Latch()
        let rig = try ActionsRig(.held(by: release))
        await rig.service.start()
        let id = try await rig.meeting()
        rig.notesStored(id)
        await rig.detector.started.wait(atLeast: 1)
        let segment = try #require(try rig.store.segmentRefs(meetingID: id).first).id
        try rig.store.applySpeakerPlan(
            SpeakerPlan(
                mode: .diarized, speakers: [.init(label: "Mówca 1", isSelf: false, channel: .system)],
                assignments: [segment: 0]),
            meetingID: id, diarizationModelID: "d")
        release.open()
        await rig.settle()
        #expect(try rig.status(id) == .failed)
        #expect(try rig.actions(id).isEmpty)
        #expect(await rig.service.retry(id))
        await rig.settle()
        #expect(try rig.actions(id).map(\.speakerName) == ["Mówca 1"])
    }

    /// New notes of the same meeting wait for the running job: after a result they start nothing, after a job that was
    /// put back they do.
    @Test(arguments: [true, false])
    func newNotesWhileAJobRunsStartAnotherOnlyWhenItLeftNothing(stored: Bool) async throws {
        let release = LintelTestSupport.Latch()
        let calls = CountLatch()
        let detector = FakeDetector { material, _ throws(ActionsDetectionFailure) in
            let first = calls.increment() == 1
            await release.wait()
            if first, !stored { throw .notAuthorized }
            return ActionsFixtureSet.detection(for: material)
        }
        let rig = try ActionsRig(detector)
        await rig.service.start()
        let id = try await rig.meeting()
        rig.notesStored(id)
        await detector.started.wait(atLeast: 1)
        rig.notesStored(id)
        rig.notesStored(id)
        #expect(rig.service.queuedMeetings.isEmpty)
        release.open()
        await rig.settle()
        #expect(detector.started.count == (stored ? 1 : 2))
        #expect(try rig.actions(id).count == 1)
        #expect(try rig.status(id) == .ok)
    }

    @Test func aMeetingWithoutActionsIsEmptyAndNotLookedAtAgain() async throws {
        let rig = try ActionsRig(FakeDetector { _, _ in ActionsDetection(actions: [], promptVersion: "actions1") })
        await rig.service.start()
        let id = try await rig.meeting()
        rig.notesStored(id)
        await rig.settle()
        rig.notesStored(id)
        await rig.settle()
        #expect(try rig.status(id) == .empty)
        #expect(try rig.service.board.status(of: rig.uuid(id)) == .empty)
        #expect(rig.detector.started.count == 1)
    }

    /// While the gate is off not even the stored statuses are shown.
    @Test func withTheGateOffTheBoardStaysEmpty() async throws {
        let rig = try ActionsRig(released: false)
        let id = try await rig.meeting()
        _ = try rig.store.beginDetection(id)
        try rig.store.settleDetection(id, as: .failed)
        await rig.service.start()
        #expect(try rig.service.board.status(of: rig.uuid(id)) == .none)
    }

    /// A cut answer (`ActionsDetection.isPartial`) keeps the actions it has; without any it never says "no actions".
    @Test(arguments: [true, false])
    func aCutAnswerIsNeverNoActions(hasActions: Bool) async throws {
        let rig = try ActionsRig(
            FakeDetector { material, _ in
                var detection = ActionsFixtureSet.detection(for: material)
                detection.isPartial = true
                if !hasActions { detection.actions = [] }
                return detection
            })
        await rig.service.start()
        let id = try await rig.meeting()
        rig.notesStored(id)
        await rig.settle()
        #expect(try rig.status(id) == (hasActions ? .ok : .failed))
        #expect(try rig.actions(id).count == (hasActions ? 1 : 0))
        #expect(try rig.service.board.status(of: rig.uuid(id)) == (hasActions ? .ready(count: 1) : .failed))
    }

    /// The board answers for the meetings of earlier launches, and a newer schema only makes jobs impossible.
    @Test(arguments: [false, true])
    func startReadsTheStoredStatuses(newerSchema: Bool) async throws {
        let rig = try ActionsRig()
        let id = try await rig.meeting()
        let untouched = try await rig.meeting()
        _ = try rig.store.beginDetection(id)
        try rig.store.settleDetection(id, as: .failed)
        if newerSchema {
            try rig.store.write {
                try $0.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v99-synthetic-later')")
            }
        }
        await rig.service.start()
        #expect(try rig.service.board.status(of: rig.uuid(id)) == .failed)
        #expect(try rig.service.board.status(of: rig.uuid(untouched)) == .none)
        let before = try ActionsRig.dump(rig.store)
        rig.notesStored(untouched)
        await rig.settle()
        #expect(try rig.status(untouched) == (newerSchema ? ActionsStatus.none : .ok))
        #expect(rig.detector.started.count == (newerSchema ? 0 : 1))
        if newerSchema { #expect(try ActionsRig.dump(rig.store) == before) }
    }
}

/// `ActionsAuthorization` and the one way to a process, over a fake process: "0 processes without a chosen provider".
@MainActor
@Suite struct ActionsAuthorizationTests {
    /// A detector that sends one request, as part 2 will.
    @Test func aDetectionUnderWayMayStartNothingAfterStopAccepting() async throws {
        let release = LintelTestSupport.Latch()
        let seen = Shared<ActionsAuthorization?>(nil)
        let detector = FakeDetector { material, authorization throws(ActionsDetectionFailure) in
            seen.update { $0 = authorization }
            await release.wait("the quit")
            return ActionsFixtureSet.detection(for: material)
        }
        let rig = try ActionsRig(detector)
        await rig.service.start()
        let id = try await rig.meeting()
        rig.notesStored(id)
        await detector.started.wait(atLeast: 1, "the detection to start")
        let authorization = try #require(seen.get())
        #expect(authorization.mayStart())

        rig.service.stopAccepting()

        #expect(!authorization.mayStart())
        #expect(await authorization.isAllowed() == false)
        release.open()
        await rig.settle()
    }

    /// Switched off and on again: what was closed for the old jobs is open for the new ones.
    @Test func actionsStartProcessesAgainAfterBeingSwitchedOffAndOn() async throws {
        let process = CountingProviderProcess()
        let rig = try ActionsRig(detector(process))
        await rig.service.start()
        rig.service.stopAccepting()
        await rig.service.shutDown()
        await rig.service.start()
        let id = try await rig.meeting()

        rig.notesStored(id)
        await rig.settle()

        #expect(process.contentRuns == 1)
    }

    private func detector(_ process: CountingProviderProcess, gate: ProviderGate = ProviderGate()) -> FakeDetector {
        let runner = ProviderFixtures.runner(process, gate: gate)
        return FakeDetector { material, authorization throws(ActionsDetectionFailure) in
            _ = try await ActionsProviderCall(runner: runner, authorization: authorization)
                .run([ChatMessage(role: "user", content: material.document.segments.first?.text ?? "x")])
            return ActionsFixtureSet.detection(for: material)
        }
    }

    @Test func aChosenProviderGetsOneRequestWithTheModelOfTheActions() async throws {
        let process = CountingProviderProcess(answer: "{}")
        let rig = try ActionsRig(detector(process))
        await rig.service.start()
        let id = try await rig.meeting()
        rig.notesStored(id)
        await rig.settle()
        #expect(process.contentRuns == 1)
        #expect(process.specs.first?.arguments.contains(ActionsFixtureSet.actionsSelection.model) == true)
        #expect(try rig.status(id) == .ok)
    }

    enum Change: CaseIterable { case none, gate, theSwitch, noChoice, provider, model, trash, delete, closed }

    @Test(arguments: Change.allCases)
    func theAnswerIsReadAgainAtEveryQuestion(_ change: Change) async throws {
        let rig = try ActionsRig()
        let id = try await rig.meeting()
        let process = CountingProviderProcess(answer: "{}")
        let settings = rig.settings
        let store = rig.store
        let writer: ActionsWriter = .provider(
            change == .provider
                ? NotesProviderSelection(provider: ProviderID(rawValue: "other"), model: "sonnet")
                : ActionsFixtureSet.selection)
        let authorization = ActionsAuthorization(
            writer: writer, isOn: { change != .gate && settings.actionsEnabled },
            currentSelection: { settings.notesProviderSelection },
            isMeetingLive: { ((try? store.liveMeetings(among: [id])) ?? []).contains(id) })
        var expected = ProviderDecision.allowed
        switch change {
        case .none: break
        case .gate: expected = .denied(.featureOff)
        case .theSwitch:
            rig.harness.settings.setValue(.bool(false), forKey: "plugins.meetings.actionsEnabled")
            expected = .denied(.featureOff)
        case .noChoice:
            settings.clearNotesProvider()
            expected = .denied(.noConsent)
        case .provider: expected = .denied(.otherProvider)
        case .model:
            rig.harness.settings.setValue(.string("opus"), forKey: "plugins.meetings.notesProviderModel")
            expected = .denied(.otherModel)
        case .trash:
            _ = try store.trash(uuid: rig.uuid(id), at: .now)
            expected = .denied(.withdrawn)
        case .delete:
            try store.deleteMeetings([id])
            expected = .denied(.withdrawn)
        case .closed:
            rig.library.close()
            expected = .denied(.withdrawn)
        }
        #expect(await authorization.decision() == expected)
        guard change != .provider else { return }
        let call = ActionsProviderCall(
            runner: ProviderFixtures.runner(process, gate: ProviderGate()), authorization: authorization)
        if change == .none {
            _ = try await call.run([ChatMessage(role: "user", content: "x")])
        } else {
            await #expect(throws: ActionsDetectionFailure.notAuthorized) {
                _ = try await call.run([ChatMessage(role: "user", content: "x")])
            }
        }
        #expect(process.contentRuns == (change == .none ? 1 : 0))
    }

    /// The request waits behind another one of the provider, and the meeting goes to Recently deleted meanwhile,
    /// without the service being told: the question at the start of the process says no.
    @Test func aMeetingTrashedWhileItsRequestWaitsStartsNothing() async throws {
        let gate = ProviderGate()
        let process = CountingProviderProcess(answer: "{}")
        let rig = try ActionsRig(detector(process, gate: gate))
        await rig.service.start()
        let id = try await rig.meeting()
        let holding = LintelTestSupport.Latch()
        let release = LintelTestSupport.Latch()
        let holder = Task {
            try await gate.withSlot(ProviderID.claudeCode) {
                holding.open()
                await release.wait()
            }
        }
        await holding.wait()
        rig.notesStored(id)
        #expect(await pollUntil("the request to wait") { await gate.queuedCount == 1 })
        _ = try rig.store.trash(uuid: rig.uuid(id), at: .now)
        release.open()
        try await holder.value
        await rig.settle()
        #expect(process.contentRuns == 0)
        #expect(try rig.status(id) == ActionsStatus.none)
    }

    /// The log and the provider's queue tell an actions request from one for notes by it.
    @Test func theRequestIsOneOfTheActions() {
        let authorization = ActionsAuthorization(
            writer: .provider(ActionsFixtureSet.selection), isOn: { true },
            currentSelection: { ActionsFixtureSet.selection }, isMeetingLive: { true })
        let request = ActionsProviderCall(
            runner: ProviderFixtures.runner(CountingProviderProcess(), gate: ProviderGate()),
            authorization: authorization
        ).request([ChatMessage(role: "user", content: "x")])!
        #expect(request.feature == .meetingsActions)
        #expect(request.lane == .background)
        #expect(request.provider == .claudeCode && request.model == "sonnet")
    }

    @Test func everyProviderErrorIsOneOfTheClosedFailures() {
        let expected: [(ProviderError, ActionsDetectionFailure)] = [
            (.notAuthorized(.noConsent), .notAuthorized), (.isolationNotVerified, .writerUnavailable),
            (.isolationProblem(["x"]), .writerUnavailable), (.unsupportedProvider, .writerUnavailable),
            (.invalidModel, .writerUnavailable), (.invalidRequest, .writerUnavailable),
            (.notInstalled, .writerUnavailable), (.timedOut, .timedOut), (.cancelled, .cancelled),
            (.outputTooLarge, .writerFailed), (.launchFailed, .writerFailed),
            (.failed(.rateLimited), .writerLimitReached),
            (.failed(.modelNotAvailable), .writerModelNotAvailable),
            // A spend limit does not renew by itself: no sentence may promise that it will.
            (.failed(.spendLimited), .writerFailed), (.failed(.other), .writerFailed),
            (.failed(.network), .writerFailed), (.failed(.notSignedIn), .writerFailed),
            (.failed(.incompatibleVersion), .writerFailed),
        ]
        for (error, failure) in expected { #expect(ActionsProviderCall.failure(of: error) == failure) }
        #expect(ActionsProviderCall.failure(of: CancellationError()) == .cancelled)
    }
}

/// `NotesService` and `ActionsService` together, and the plugin as the app builds it.
@MainActor
@Suite struct ActionsTriggerTests {
    private struct Joined {
        let notes: NotesServiceRig
        let actions: ActionsService
        let detector: FakeDetector
        let process: CountingProviderProcess
        let origins: Shared<[StoredNotesOrigin]>

        @MainActor func settle() async {
            _ = await notes.settle()
            _ = await waitFor("the actions jobs") { !actions.isBusy }
        }
    }

    private func joined(
        released: Bool, settings: [String: SettingValue] = ProviderFixtures.chosen,
        process: CountingProviderProcess = CountingProviderProcess(), detector: FakeDetector? = nil
    ) throws -> Joined {
        let runner = ProviderFixtures.runner(process, gate: ProviderGate())
        // Sends one request of its own, so a detection that runs shows in the process count.
        let detector =
            detector
            ?? FakeDetector { material, authorization throws(ActionsDetectionFailure) in
                _ = try await ActionsProviderCall(runner: runner, authorization: authorization)
                    .run([ChatMessage(role: "user", content: "x")])
                return ActionsFixtureSet.detection(for: material)
            }
        let origins = Shared<[StoredNotesOrigin]>([])
        var actions: ActionsService?
        let notes = try NotesServiceRig(
            settings: settings, providerRunner: runner,
            adjust: { dependencies, library in
                var deps = ActionsService.Dependencies(
                    library: library, settings: dependencies.settings, detector: detector, isReleased: released)
                // As `ActionsRig`: the queue as it runs where the choice of Claude covers the actions.
                deps.notesConsent = .everyChoiceCoversActions
                let service = ActionsService(deps)
                actions = service
                dependencies.notesStored = { id, origin in
                    origins.update { $0.append(origin) }
                    service.notesStored(id, origin: origin)
                }
                dependencies.selectionChanged = { service.selectionChanged() }
                // Two runs never finish at the same moment.
                let runs = Shared(0)
                dependencies.now = {
                    runs.update { $0 += 1 }
                    return Date(timeIntervalSince1970: 1_800_000_000 + Double(runs.get()))
                }
            })
        return Joined(
            notes: notes, actions: try #require(actions), detector: detector, process: process, origins: origins)
    }

    private func start(_ joined: Joined) async throws -> Int64 {
        await joined.actions.start()
        await joined.notes.start()
        let id = try await joined.notes.addMeeting()
        joined.notes.library.meetingReady(id)
        return id
    }

    /// The release gate's promise: Claude chosen, notes stored, and still no second request and no write.
    @Test func withTheGateOffStoredNotesStartNothing() async throws {
        // The exact model the CLI reports goes into the note's mark; the actions are told the one the user chose.
        let process = CountingProviderProcess { _, _ in
            ProviderFixtures.output(
                answer: ProviderFixtures.draft, modelUsage: ["claude-sonnet-5-5": ["inputTokens": 1]])
        }
        let joined = try joined(released: false, process: process)
        let id = try await start(joined)
        await joined.settle()
        #expect(joined.origins.get() == [.provider(ActionsFixtureSet.selection)])
        #expect(try joined.notes.record(id).status == .ok)
        #expect(joined.process.contentRuns == 1, "the notes only")
        #expect(joined.detector.started.count == 0)
        let store = joined.notes.store
        #expect(try store.actionsStatus(of: id) == ActionsStatus.none)
        #expect(try store.actions(meetingID: id).isEmpty)
        #expect(try store.read { try String.fetchOne($0, sql: "SELECT actions_writer FROM meeting") } == nil)
    }

    @Test func withTheGateOnTheDetectionFollowsTheNotes() async throws {
        let joined = try joined(released: true)
        let id = try await start(joined)
        await joined.settle()
        #expect(joined.process.contentRuns == 2)
        #expect(try joined.notes.store.actionsStatus(of: id) == .ok)
    }

    /// The notes go to the model the user chose, the request for actions after them to the measured one (LIN-124).
    @Test(arguments: ["sonnet", "opus", "fable"])
    func theNotesKeepTheirModelAndTheActionsTakeTheirOwn(notesModel: String) async throws {
        var settings = ProviderFixtures.chosen
        settings["plugins.meetings.notesProviderModel"] = .string(notesModel)
        let joined = try joined(released: true, settings: settings)
        let id = try await start(joined)
        await joined.settle()
        let models = joined.process.specs.compactMap { spec in
            spec.arguments.firstIndex(of: "--model").map { spec.arguments[$0 + 1] }
        }
        #expect(models == [notesModel, ActionsFixtureSet.actionsSelection.model])
        #expect(joined.notes.settings.notesProviderSelection?.model == notesModel)
        #expect(try joined.notes.store.actionsStatus(of: id) == .ok)
    }

    /// `ProviderNotesMatrixTests` for the actions: the built-in model wrote the notes.
    @Test func withoutAChosenProviderNoProcessStartsForTheActions() async throws {
        let joined = try joined(released: true, settings: ["plugins.meetings.notesEnabled": .bool(true)])
        let id = try await start(joined)
        await joined.settle()
        #expect(joined.origins.get() == [.builtIn])
        #expect(joined.process.contentRuns == 0 && joined.process.probeRuns == 0)
        #expect(joined.detector.started.count == 0)
        #expect(try joined.notes.store.actionsStatus(of: id) == .needsWriter)
    }

    @Test func failedNotesTellNobody() async throws {
        let joined = try joined(
            released: true, process: CountingProviderProcess(answer: "no format at all"))
        let id = try await start(joined)
        await joined.settle()
        #expect(try joined.notes.record(id).status == .failed)
        #expect(joined.origins.get().isEmpty)
        #expect(joined.detector.started.count == 0)
    }

    /// A rename while the notes are written makes them stale: only the second, current result is told.
    @Test func staleNotesTellNobodyUntilTheyAreWrittenAgain() async throws {
        let calls = CountLatch()
        let release = LintelTestSupport.Latch()
        let process = CountingProviderProcess { _, _ in
            calls.increment()
            await release.wait()
            return ProviderFixtures.output(answer: ProviderFixtures.draft)
        }
        let joined = try joined(released: true, process: process, detector: FakeDetector())
        let id = try await start(joined)
        await calls.wait(atLeast: 1)
        let speaker = try #require(try joined.notes.document(id).speakers.first).id
        try await joined.notes.perform { try $0.renameSpeaker(speaker, label: "Ewa Testowa") }
        release.open()
        await joined.settle()
        #expect(calls.count == 2)
        #expect(joined.origins.get().count == 1)
        #expect(joined.detector.started.count == 1)
    }

    /// The running request is stopped with the choice, as the notes' one is.
    @Test func leavingTheProviderStopsARunningDetection() async throws {
        let never = LintelTestSupport.Latch()
        let joined = try joined(released: true, detector: .held(by: never))
        let id = try await start(joined)
        await joined.detector.started.wait(atLeast: 1)
        joined.notes.settings.clearNotesProvider()
        joined.notes.service.selectionChanged()
        await joined.settle()
        #expect(try joined.notes.store.actionsStatus(of: id) == ActionsStatus.none)
    }

    enum DuringDetection: CaseIterable { case regenerated, renamed, toMe, writtenOnThisMac }

    /// The notes the job was made from are not the meeting's current ones any more when it ends: its result is dropped,
    /// the meeting goes back to where it was, and the job of the newer notes runs.
    @Test(arguments: DuringDetection.allCases)
    func aResultForNotesThatAreNoLongerCurrentIsNotStored(_ change: DuringDetection) async throws {
        let release = LintelTestSupport.Latch()
        let calls = CountLatch()
        let detector = FakeDetector { material, _ in
            let call = calls.increment()
            await release.wait()
            var detection = ActionsFixtureSet.detection(for: material)
            detection.actions[0].content.title = "Run \(call)"
            return detection
        }
        let joined = try joined(released: true, detector: detector)
        let id = try await start(joined)
        await detector.started.wait(atLeast: 1)
        let speaker = try #require(try joined.notes.document(id).speakers.first).id
        switch change {
        case .regenerated:
            joined.notes.service.regenerate(id)
            _ = await joined.notes.settle()
            #expect(joined.origins.get().count == 2)
        case .renamed: try await joined.notes.perform { try $0.renameSpeaker(speaker, label: "Ewa Testowa") }
        case .toMe:
            try await joined.notes.perform { store in
                try store.write { try $0.execute(sql: "UPDATE meeting SET speaker_mode = 'diarized'") }
                _ = try store.markSelf(speakerID: speaker)
            }
        case .writtenOnThisMac:
            joined.notes.service.writeOnThisMac(id)
            _ = await joined.notes.settle()
            #expect(joined.origins.get().last == .builtIn)
        }
        release.open()
        await joined.settle()
        let store = joined.notes.store
        if change == .regenerated {
            #expect(try store.actions(meetingID: id).map(\.title) == ["Run 2"])
            #expect(try store.actionsStatus(of: id) == .ok)
            return
        }
        #expect(try store.actions(meetingID: id).isEmpty)
        // The notes written on this Mac have no writer for their actions.
        let local = change == .writtenOnThisMac
        #expect(try store.actionsStatus(of: id) == (local ? .needsWriter : ActionsStatus.none))
        #expect(
            joined.actions.board.status(of: try #require(try store.meetingUUID(id: id)))
                == (local ? .needsWriter(asked: false) : .none))
        // New notes by the chosen provider are looked at as if nothing had run.
        joined.notes.service.regenerate(id)
        await joined.settle()
        #expect(try store.actions(meetingID: id).map(\.title) == ["Run 2"])
    }

    /// The user's Try Again runs when the notes are written again: the retry goes back to "failed", and the newer job,
    /// which is the same wish, still starts.
    @Test func newNotesDuringARetryAreLookedAt() async throws {
        let release = LintelTestSupport.Latch()
        let calls = CountLatch()
        let detector = FakeDetector { material, _ throws(ActionsDetectionFailure) in
            let call = calls.increment()
            if call == 1 { throw .writerFailed }
            await release.wait()
            var detection = ActionsFixtureSet.detection(for: material)
            detection.actions[0].content.title = "Run \(call)"
            return detection
        }
        let joined = try joined(released: true, detector: detector)
        let id = try await start(joined)
        await joined.settle()
        #expect(try joined.notes.store.actionsStatus(of: id) == .failed)
        #expect(await joined.actions.retry(id))
        await detector.started.wait(atLeast: 2)
        joined.notes.service.regenerate(id)
        _ = await joined.notes.settle()
        release.open()
        await joined.settle()
        #expect(try joined.notes.store.actions(meetingID: id).map(\.title) == ["Run 3"])
    }

    /// The meeting is deleted while its notes are written: they are not stored, so there is nothing to look at.
    @Test func discardedNotesTellNobody() async throws {
        let calls = CountLatch()
        let release = LintelTestSupport.Latch()
        let process = CountingProviderProcess { _, _ in
            calls.increment()
            await release.wait()
            return ProviderFixtures.output(answer: ProviderFixtures.draft)
        }
        let joined = try joined(released: true, process: process, detector: FakeDetector())
        let id = try await start(joined)
        await calls.wait(atLeast: 1)
        try await joined.notes.perform { try $0.deleteMeetings([id]) }
        release.open()
        await joined.settle()
        #expect(joined.origins.get().isEmpty)
        #expect(joined.detector.started.count == 0)
    }

    /// "Clear Library" deletes the meeting whose detection runs: the job is stopped like after any other delete.
    @Test func clearingTheLibraryStopsARunningDetection() async throws {
        let never = LintelTestSupport.Latch()
        let joined = try joined(released: true, detector: .held(by: never))
        _ = try await start(joined)
        await joined.detector.started.wait(atLeast: 1)
        let relay = ActionsServiceRelay()
        let actions = joined.actions
        relay.connect { actions.libraryChanged() }
        let library = joined.notes.library
        let privacy = MeetingsPrivacyActions(
            library: library, spool: SpoolStorage(pluginDirectory: joined.notes.harness.pluginDirectory),
            changed: { relay.notify() })
        #expect(try privacy.clearLibrary().removed == 1)
        await joined.detector.ended.wait(atLeast: 1)
        await joined.settle()
    }

    /// The Settings button as the plugin wires it: whoever lists the notes or the actions hears that they are gone.
    @Test func clearLibraryInSettingsTellsEveryObserver() async throws {
        let (plugin, harness) = try plugin(CountingProviderProcess())
        try await plugin.activate()
        _ = try #require(plugin.library.store).insertMeeting(
            uuid: "m", startedAt: .now, speechModelID: "m", status: .ready)
        let heard = CountLatch()
        let streams = [plugin.actionSource.changes(), plugin.noteSource.makeChanges()]
        let listeners = streams.map { stream in
            Task {
                for await _ in stream {
                    heard.increment()
                    return
                }
            }
        }
        let before = harness.changes.get()
        await plugin.ui.model.clearLibrary()?.value
        #expect(try plugin.library.store?.meetingCount() == 0)
        #expect(harness.changes.get() > before)
        #expect(await waitFor("both streams") { heard.count == 2 })
        for listener in listeners { listener.cancel() }
        await plugin.deactivate()
    }

    /// Keychain locked at activation, then unlocked and "Try Again" in Settings: the library opens again through the
    /// plugin's own `changed` closure, so the Notes source, the Actions source and `resultsChanged` all hear it (with
    /// the gate on, the same closure tells `ActionsService.libraryChanged`, which fills its board from the reopened
    /// library). The banner's local closure used to call only `context.resultsChanged`.
    @Test func tryAgainInSettingsReopensTheLibraryAndTellsEveryObserver() async throws {
        let harness = try MeetingsHarness(settings: ProviderFixtures.chosen)
        let seed = harness.library()
        seed.open()
        let store = try #require(seed.store)
        let id = try store.insertMeeting(
            uuid: "m-failed", startedAt: Date(), speechModelID: "m", status: .ready)
        let speaker = try store.insertSpeaker(
            meetingID: id, label: "Anna Testowa", isSelf: false, channel: .system)
        try store.insertSegment(
            meetingID: id, channel: .system, startMs: 0, endMs: 1000, text: "I will send it", speakerID: speaker)
        _ = try store.beginDetection(id)
        try store.settleDetection(id, as: .failed)
        seed.close()
        harness.keychain.failReads(with: .interactionNotAllowed)

        let plugin = MeetingsPlugin(
            context: harness.context, authorizer: FakeAuthorizer(.granted),
            adjustActionsDependencies: { $0.isReleased = true })
        try await plugin.activate()
        #expect(plugin.library.status == .unavailable(.locked))
        let heard = CountLatch()
        let streams = [plugin.actionSource.changes(), plugin.noteSource.makeChanges()]
        let listeners = streams.map { stream in
            Task {
                for await _ in stream {
                    heard.increment()
                    return
                }
            }
        }
        harness.keychain.failReads(with: nil)
        let banner = try #require(plugin.settingsStatus)
        #expect(banner.title.key == "Meetings are paused")
        guard case .plugin(let actionID, let perform) = banner.fix.first?.destination else {
            Issue.record("not a plugin action")
            return
        }
        #expect(actionID == MeetingsPlugin.retryLibraryActionID)
        let before = harness.changes.get()
        await perform()
        #expect(plugin.library.status == .ready)
        #expect(harness.changes.get() > before)
        let heardBoth = await pollUntil("the change streams after Try Again") {
            heard.count == 2
        }
        #expect(heardBoth)
        // The relay the plugin connected, not only the streams, fills the Actions board from the reopened library.
        let filled = await pollUntil("the actions board after Try Again") {
            plugin.actions.board.status(of: "m-failed") == .failed
        }
        #expect(filled)
        let key = NoteKey(pluginID: MeetingLibraryPresentation.pluginID, id: "m-failed")
        #expect(plugin.actionSource.detectionStatus(for: key) == .failed)
        for listener in listeners { listener.cancel() }
        await plugin.deactivate()
    }

    /// The order and the hook of the app's own wiring. No job is needed: the board is set by hand.
    @Test func thePluginStopsTheActionsWithTheLibraryAndBeforeTheNotes() async throws {
        let (plugin, _) = try plugin(CountingProviderProcess())
        try await plugin.activate()
        plugin.actions.board.set(.finding, for: "m")
        plugin.library.close()
        #expect(plugin.actions.board.status(of: "m") == .none, "closing the library ends the jobs")
        await plugin.deactivate()
        let facade = try String(contentsOf: TestPaths.meetingsSource(named: "MeetingsPlugin.swift"), encoding: .utf8)
        let actions = try #require(facade.range(of: "await actions.shutDown()"))
        let notes = try #require(facade.range(of: "await notes.shutDown()"))
        #expect(actions.lowerBound < notes.lowerBound)
    }

    /// The plugin in the app's own wiring, on a Mac with 16 GB. `shut` holds the release gate off for a test that
    /// is about the gate.
    private func plugin(
        _ process: CountingProviderProcess, settings: [String: SettingValue] = ProviderFixtures.chosen,
        releasedFeatures: Set<String> = [], shut: Bool = false, connectors: any ActionConnectors = NoConnectors()
    ) throws -> (MeetingsPlugin, MeetingsHarness) {
        let harness = try MeetingsHarness(
            settings: settings, connectors: connectors, releasedFeatures: releasedFeatures)
        var system = MeetingsSystem.quiet
        system.makeProviderRunner = { _, _ in ProviderFixtures.runner(process, gate: ProviderGate()) }
        let plugin = MeetingsPlugin(
            context: harness.context, authorizer: nil, system: system,
            adjustActionsDependencies: shut ? { $0.isReleased = false } : nil, physicalMemory: 16 << 30)
        return (plugin, harness)
    }

    /// With the gate on, every build has the actions, whatever features the app hands over.
    @Test func theActionsAreOpenWhateverFeaturesTheAppHandsOver() async throws {
        for (features, isOpen) in [(["meetingactions"], true), (["voicenotes"], true), ([], true)] {
            let (plugin, _) = try plugin(CountingProviderProcess(), releasedFeatures: Set(features))
            try await plugin.activate()
            #expect(plugin.actions.isReleased == isOpen, "\(features)")
            #expect(plugin.actionSources.count == (isOpen ? 1 : 0), "\(features)")
            await plugin.deactivate()
        }
        #expect(ActionsReleaseGate.enabled)
    }

    /// The app's own wiring with the gate held off, with Claude chosen.
    @Test func withTheGateShutThePluginRunsNoDetectionAndOffersNoActions() async throws {
        let process = CountingProviderProcess()
        let (plugin, _) = try plugin(process, shut: true)
        try await plugin.activate()
        let store = try #require(plugin.library.store)
        let id = try store.insertMeeting(uuid: "m", startedAt: .now, speechModelID: "m", status: .ready)
        for utterance in NotesFixtures.meeting() {
            try store.insertSegment(
                meetingID: id, channel: .system, startMs: utterance.startMs, endMs: utterance.startMs + 2_000,
                text: utterance.text)
        }
        let before = try ActionsRig.dump(store)
        plugin.library.meetingReady(id)
        #expect(await waitFor("the notes") { !plugin.notes.isBusy })
        #expect(try store.notesStatus(of: id) == .ok)
        #expect(!plugin.actions.isBusy)
        #expect(process.contentRuns == 1, "the notes only")
        #expect(try ActionsRig.dump(store) == before)
        #expect(plugin.actionSources.isEmpty)
        await plugin.deactivate()
    }

    /// A ready meeting of the plugin's library that ends a moment from now, so no hold by age keeps it.
    private func meetingThatEnds(in plugin: MeetingsPlugin, notesBy provider: String?) async throws -> Int64 {
        let store = try #require(plugin.library.store)
        let id = try await ActionsRig.seed(store, notes: .ok, provider: provider, startedAt: .now)
        try store.write {
            try $0.execute(
                sql: "UPDATE meeting SET ended_at = ? WHERE id = ?",
                arguments: [Date().timeIntervalSince1970 + 2, id])
        }
        return id
    }

    /// The plugin as it ships, its gate untouched: one source of cards, and the detection follows the notes where
    /// the choice of Claude for them covers the actions.
    @Test func thePluginAsItShipsLooksForActionsAfterTheNotes() async throws {
        let process = CountingProviderProcess()
        let settings = ProviderFixtures.chosen.merging(
            ["plugins.meetings.notesProviderCoversActions": .bool(true)]
        ) { _, new in new }
        let (plugin, _) = try plugin(process, settings: settings, connectors: TargetsOnly())
        try await plugin.activate()
        #expect(plugin.actionSources.count == 1)
        let store = try #require(plugin.library.store)
        let id = try store.insertMeeting(uuid: "m", startedAt: .now, speechModelID: "m", status: .ready)
        for utterance in NotesFixtures.meeting() {
            try store.insertSegment(
                meetingID: id, channel: .system, startMs: utterance.startMs, endMs: utterance.startMs + 2_000,
                text: utterance.text)
        }
        try store.write {
            try $0.execute(
                sql: "UPDATE meeting SET ended_at = ? WHERE id = ?",
                arguments: [Date().timeIntervalSince1970 + 2, id])
        }
        plugin.library.meetingReady(id)
        #expect(await waitFor("the notes and the search") { !plugin.notes.isBusy && !plugin.actions.isBusy })
        #expect(await waitFor("the request of the search") { process.contentRuns > 1 })
        #expect(process.specs.dropFirst().allSatisfy { $0.arguments.contains("claude-sonnet-5-6") })
        #expect(await waitFor("the search ends") { !plugin.actions.isBusy })
        #expect(try store.actionsStatus(of: id) != ActionsStatus.none)
        await plugin.deactivate()
    }

    /// As it ships, with no model chosen for the actions: nothing of a meeting goes anywhere for them.
    @Test(arguments: [[String: SettingValue](), ProviderFixtures.chosen])
    func thePluginAsItShipsSendsNothingForActionsWithoutAChosenModel(settings: [String: SettingValue]) async throws {
        let process = CountingProviderProcess()
        let (plugin, _) = try plugin(process, settings: settings, connectors: TargetsOnly())
        try await plugin.activate()
        #expect(plugin.actionSources.count == 1)
        // Notes of this Mac without a choice, or by a choice of Claude made without words that name the actions.
        let id = try await meetingThatEnds(in: plugin, notesBy: settings.isEmpty ? nil : "claude-code")
        plugin.actions.notesStored(
            id, origin: settings.isEmpty ? .builtIn : .provider(ActionsFixtureSet.selection))
        #expect(await waitFor("the search rests") { !plugin.actions.isBusy })
        let store = try #require(plugin.library.store)
        #expect(await waitFor("the meeting waits") { (try? store.actionsStatus(of: id)) == .needsWriter })
        #expect(process.contentRuns == 0)
        #expect(try store.actions(meetingID: id).isEmpty)
        await plugin.deactivate()
    }

    /// The one lock left: the plugin wires the detector and never names the gate's value.
    @Test func thePluginLeavesTheGateToTheService() throws {
        let facade = try String(contentsOf: TestPaths.meetingsSource(named: "MeetingsPlugin.swift"), encoding: .utf8)
        #expect(facade.contains("ActionsService.Dependencies(") && facade.contains("ActionsDetector("))
        #expect(!facade.contains("isReleased:"))
        // It opens past the gate for the try-out feature alone.
        let opens = "ActionsReleaseGate.enabled || context.releasedFeatures.contains(Self.actionsFeature)"
        #expect(facade.components(separatedBy: "isReleased =").count == 2 && facade.contains(opens))
        #expect(ActionsReleaseGate.enabled)
    }

    /// Counts and closed codes only: every value a log line of the actions takes is on this list.
    @Test func theLogLinesOfTheActionsCarryNoContent() throws {
        let allowed: Set<String> = ["count", "code", "report.detections", "report.reopened", "report.unknown"]
        for name in ["ActionsService.swift", "ActionsRecovery.swift"] {
            let text = try String(contentsOf: TestPaths.meetingsSource(named: name), encoding: .utf8)
            let values = text.matches(of: /\\\(([^,()]+), privacy: \.public\)/).map { String($0.1) }
            #expect(!values.isEmpty && Set(values).isSubset(of: allowed), "\(name): \(values)")
            #expect(
                text.components(separatedBy: "\\(").count - 1 == values.count, "\(name): an interpolation elsewhere")
        }
        for name in [
            "MeetingActionSource.swift", "MeetingActionMapping.swift", "ActionsAuthorization.swift",
            "ActionsDetecting.swift", "MeetingsStore+Detection.swift", "ActionsDetector.swift",
            "ActionsServerClient.swift", "ActionsServerModels.swift", "ActionsWriterResolver.swift",
            "ActionTextClaims.swift",
        ] {
            let text = try String(contentsOf: TestPaths.meetingsSource(named: name), encoding: .utf8)
            #expect(!text.contains("logger") && !text.contains("print(") && !text.contains("Logger("), "\(name)")
        }
        // The holds and calls log fixed sentences only.
        let runs = try String(contentsOf: TestPaths.meetingsSource(named: "ActionRuns.swift"), encoding: .utf8)
        let lines = runs.split(separator: "\n").filter { $0.contains("logger.") }
        #expect(!lines.isEmpty && lines.allSatisfy { !$0.contains("\\(") && !$0.contains("privacy:") })
        #expect(!runs.contains("print("))
    }
}
