import Dispatch
import Foundation
import LintelKit
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelProviders
@testable import MeetingsPlugin

/// The queue of `ActionsService` around the library and a restart: what a meeting that comes back from Recently
/// deleted shows, a job that waits for one an earlier start left behind, and a retry that meets new notes.
@MainActor @Suite struct ActionsQueueTests {
    // MARK: The board and Recently deleted

    /// A meeting that is restored shows what the database says again, and the card list is told once.
    @Test func aRestoredMeetingGetsItsStatusBack() async throws {
        let boards = Shared(0)
        let rig = try ActionsRig { $0.boardChanged = { boards.update { $0 += 1 } } }
        await rig.service.start()
        let id = try await rig.meeting()
        rig.notesStored(id)
        await rig.settle()
        let uuid = try rig.uuid(id)
        #expect(rig.service.board.status(of: uuid) == .ready(count: 1))
        _ = try rig.store.trash(uuid: uuid, at: .now)
        rig.service.libraryChanged()
        #expect(await waitFor("the board to forget it") { rig.service.board.status(of: uuid) == .none })
        _ = try rig.store.restore(uuids: [uuid])
        let changes = rig.changes.get()
        let told = boards.get()
        rig.service.libraryChanged()
        #expect(await waitFor("the status to come back") { rig.service.board.status(of: uuid) == .ready(count: 1) })
        #expect(boards.get() == told + 1)
        // A look at a library that did not change tells nobody, and the service's own `changed` is never called by it.
        rig.service.libraryChanged()
        _ = await waitFor("the look to end") { !rig.service.isLookingAtTheLibrary }
        #expect(boards.get() == told + 1)
        #expect(rig.changes.get() == changes)
        #expect(try rig.status(id) == .ok)
    }

    /// A manual card is not part of what the detection found: the board counts only detected actions after a restart
    /// and after the meeting comes back from Recently deleted, where the status is read from the database.
    @Test func aManualCardIsNotCountedAfterARestartOrARestore() async throws {
        let rig = try ActionsRig()
        await rig.service.start()
        let id = try await rig.meeting()
        rig.notesStored(id)
        await rig.settle()
        let uuid = try rig.uuid(id)
        #expect(rig.service.board.status(of: uuid) == .ready(count: 1))
        let manual = NewActionContent(
            kind: .record, connector: ConnectorID(rawValue: "hubspot"), title: "Save", fields: [])
        _ = try rig.store.insertManualAction(id, content: manual, at: .now)
        #expect(rig.service.board.status(of: uuid) == .ready(count: 1))
        await rig.service.shutDown()
        await rig.service.start()
        #expect(rig.service.board.status(of: uuid) == .ready(count: 1))
        _ = try rig.store.trash(uuid: uuid, at: .now)
        rig.service.libraryChanged()
        #expect(await waitFor("the board to forget it") { rig.service.board.status(of: uuid) == .none })
        _ = try rig.store.restore(uuids: [uuid])
        rig.service.libraryChanged()
        #expect(await waitFor("the status to come back") { rig.service.board.status(of: uuid) != .none })
        #expect(rig.service.board.status(of: uuid) == .ready(count: 1))
    }

    /// The start reads what the database says, and a meeting in Recently deleted is not a meeting with actions.
    @Test func aTrashedMeetingIsNotOnTheBoardAfterAStart() async throws {
        let rig = try ActionsRig()
        await rig.service.start()
        let id = try await rig.meeting()
        rig.notesStored(id)
        await rig.settle()
        let uuid = try rig.uuid(id)
        _ = try rig.store.trash(uuid: uuid, at: .now)
        await rig.service.shutDown()
        await rig.service.start()
        #expect(rig.service.board.status(of: uuid) == .none)
        #expect(try rig.store.detectionSummaries().isEmpty)
    }

    // MARK: A late job

    private func leftBehind(
        pause: @escaping @Sendable (ActionsService.Pause) async -> Void = { _ in }
    ) async throws -> (ActionsRig, FakeDetector, Flag, LintelTestSupport.TestClock) {
        let late = Flag()
        let calls = CountLatch()
        let detector = FakeDetector { material, _ throws(ActionsDetectionFailure) in
            if calls.increment() == 1 { _ = await Task.detached { await late.wait() }.value }
            return ActionsFixtureSet.detection(for: material)
        }
        let clock = LintelTestSupport.TestClock()
        let rig = try ActionsRig(detector) {
            $0.sleep = clock.sleeper
            $0.pause = pause
        }
        await rig.service.start()
        return (rig, detector, late, clock)
    }

    private func restart(_ rig: ActionsRig, _ clock: LintelTestSupport.TestClock) async {
        let stopping = Task { await rig.service.shutDown() }
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(5))
        await stopping.value
        await rig.service.start()
    }

    /// The late job ends while the new job's claim has just failed and its next step has not run: the meeting is
    /// still looked at, once.
    @Test func aLateJobThatEndsBeforeTheNewOnesNextStepLosesNothing() async throws {
        let reached = CountLatch()
        let proceed = LintelTestSupport.Latch()
        let (rig, detector, late, clock) = try await leftBehind { _ in
            reached.increment()
            await proceed.wait()
        }
        let id = try await rig.meeting()
        rig.notesStored(id)
        await detector.started.wait(atLeast: 1)
        await restart(rig, clock)
        rig.notesStored(id)
        #expect(
            await waitFor("the new job to stand at its claim or to wait") {
                reached.count == 1 || !rig.service.isBusy
            })
        late.set()
        await detector.ended.wait(atLeast: 1)
        proceed.open()
        #expect(await waitFor("the meeting to be looked at again") { (try? rig.status(id)) == .ok })
        await rig.settle()
        #expect(detector.meetings == [id, id])
        #expect(try rig.actions(id).count == 1)
        #expect(rig.service.parkedMeetings.isEmpty)
    }

    /// The late job ends after the new job parked: it is queued at that end and not before.
    @Test func aJobParkedBehindALateOneStartsAtItsEndOnly() async throws {
        let (rig, detector, late, clock) = try await leftBehind()
        let id = try await rig.meeting()
        rig.notesStored(id)
        await detector.started.wait(atLeast: 1)
        await restart(rig, clock)
        rig.notesStored(id)
        await rig.settle()
        #expect(rig.service.parkedMeetings == [id])
        #expect(detector.started.count == 1)
        late.set()
        #expect(await waitFor("the meeting to be looked at again") { (try? rig.status(id)) == .ok })
        await rig.settle()
        #expect(detector.meetings == [id, id])
        #expect(rig.service.parkedMeetings.isEmpty)
    }

    /// Off with the library still open (a recording is still processed) and a job that did not stop: a change of the
    /// library fills no board, so after the late job's end and a start the board says what the database says.
    @Test func aLibraryChangeWhileOffLeavesTheBoardAlone() async throws {
        let (rig, detector, late, clock) = try await leftBehind()
        let id = try await rig.meeting()
        rig.notesStored(id)
        await detector.started.wait(atLeast: 1)
        let stopping = Task { await rig.service.shutDown() }
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(5))
        await stopping.value
        let uuid = try rig.uuid(id)
        rig.service.libraryChanged()
        _ = await waitFor("the look to end") { !rig.service.isLookingAtTheLibrary }
        #expect(rig.service.board.status(of: uuid) == .none)
        late.set()
        _ = await waitFor("the late job to end") { !rig.service.isRunningAnyJob }
        await rig.service.start()
        rig.service.libraryChanged()
        _ = await waitFor("the look to end") { !rig.service.isLookingAtTheLibrary }
        #expect(try rig.status(id) == ActionsStatus.none)
        #expect(rig.service.board.status(of: uuid) == .none)
    }

    /// A job that fails its claim for another reason than a late job is dropped: it waits for nothing.
    @Test func aJobThatFailsItsClaimWaitsForNothing() async throws {
        let rig = try ActionsRig()
        await rig.service.start()
        let id = try await rig.meeting()
        rig.notesStored(id)
        await rig.settle()
        #expect(try rig.status(id) == .ok)
        rig.notesStored(id)
        await rig.settle()
        #expect(rig.service.parkedMeetings.isEmpty)
        #expect(rig.detector.started.count == 1)
    }

    /// A meeting that is deleted while its job waits behind a late one is forgotten: it is not looked at when it comes
    /// back and the late job ends.
    @Test func aDeletedMeetingLeavesTheJobsThatWaitBehindALateOne() async throws {
        let (rig, detector, late, clock) = try await leftBehind()
        let id = try await rig.meeting()
        rig.notesStored(id)
        await detector.started.wait(atLeast: 1)
        await restart(rig, clock)
        rig.notesStored(id)
        await rig.settle()
        #expect(rig.service.parkedMeetings == [id])
        let uuid = try rig.uuid(id)
        _ = try rig.store.trash(uuid: uuid, at: .now)
        rig.service.libraryChanged()
        #expect(await waitFor("the job to be forgotten") { rig.service.parkedMeetings.isEmpty })
        _ = try rig.store.restore(uuids: [uuid])
        late.set()
        await detector.ended.wait(atLeast: 1)
        #expect(await waitFor("the late job to put the meeting back") { (try? rig.status(id)) == ActionsStatus.none })
        await rig.settle()
        #expect(detector.started.count == 1)
    }

    /// A meeting trashed and quickly restored while the queue waits behind a late job: the look that read the trash
    /// must still forget the parked job even though a second `libraryChanged` supersedes that look before it applies.
    /// Otherwise the end of the late job queues the parked job and looks at the meeting again without a request.
    /// The pause after the look's reads holds the first look there, so the restore and the second change come
    /// between its read and its result; once both looks have ended, the restored meeting is `finding` again.
    @Test func aTrashRestoredBeforeTheLookAppliesStillForgetsTheParkedJob() async throws {
        let late = Flag()
        let calls = CountLatch()
        let detector = FakeDetector { material, _ throws(ActionsDetectionFailure) in
            if calls.increment() == 1 {
                _ = await Task.detached { await late.wait() }.value
                throw .cancelled
            }
            return ActionsFixtureSet.detection(for: material)
        }
        let hold = LookHold()
        let clock = LintelTestSupport.TestClock()
        let rig = try ActionsRig(detector) {
            $0.sleep = clock.sleeper
            $0.statusesReadPause = { await hold.pass() }
        }
        await rig.service.start()
        let id = try await rig.meeting()
        let uuid = try rig.uuid(id)
        rig.notesStored(id)
        await detector.started.wait(atLeast: 1)
        let stopping = Task { await rig.service.shutDown() }
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(5))
        await stopping.value
        await rig.service.start()
        rig.notesStored(id)
        await rig.settle()
        #expect(rig.service.parkedMeetings == [id])

        _ = try rig.store.trash(uuid: uuid, at: Date(timeIntervalSince1970: 1_800_000_000))
        hold.arm()
        rig.service.libraryChanged()  // the first look reads the meeting in Recently deleted
        await hold.reached.wait(atLeast: 1)
        // The meeting comes back and the second change supersedes the look before it applies its result.
        _ = try rig.store.restore(uuids: [uuid])
        rig.service.libraryChanged()
        hold.proceed.open()
        #expect(await waitFor("both looks to end") { !rig.service.isLookingAtTheLibrary })
        #expect(rig.service.board.status(of: uuid) == .finding, "the restored meeting was looked at again")

        late.set()
        await detector.ended.wait(atLeast: 1)
        #expect(
            await waitFor("the late job and its queue to end") { !rig.service.isBusy && !rig.service.isRunningAnyJob })
        #expect(rig.service.parkedMeetings.isEmpty)
        #expect(detector.started.count == 1, "the parked job ran after the meeting came back")
        #expect(try rig.status(id) == ActionsStatus.none)
    }

    /// Where the job of the meeting is when a slow look that read it in Recently deleted applies its result.
    enum Place: CaseIterable {
        case queued, running, parked, waiting
    }

    /// The meeting comes back and its notes are stored again while that look reads: the job this queues is not the
    /// trashed one, and the look takes away nothing that was queued after it began.
    @Test(arguments: Place.allCases)
    func aSlowLookDropsNoJobQueuedAfterItBegan(place: Place) async throws {
        let late = Flag()
        let calls = CountLatch()
        let detector = FakeDetector { material, _ throws(ActionsDetectionFailure) in
            let call = calls.increment()
            if place == .waiting {
                if call <= 2 { throw .writerMissing }
            } else if call == 1 {
                _ = await Task.detached { await late.wait() }.value
            }
            return ActionsFixtureSet.detection(for: material)
        }
        let hold = LookHold()
        let clock = LintelTestSupport.TestClock()
        let rig = try ActionsRig(detector) {
            $0.sleep = clock.sleeper
            $0.statusesReadPause = { await hold.pass() }
        }
        await rig.service.start()
        let other = try await rig.meeting()
        let id = try await rig.meeting()
        let uuid = try rig.uuid(id)
        if place == .queued {
            rig.notesStored(other)
            await detector.started.wait(atLeast: 1)
        }
        rig.notesStored(id)
        switch place {
        case .queued: #expect(rig.service.queuedMeetings == [id])
        case .running: await detector.started.wait(atLeast: 1)
        case .parked:
            await detector.started.wait(atLeast: 1)
            await restart(rig, clock)
            rig.notesStored(id)
            await rig.settle()
            #expect(rig.service.parkedMeetings == [id])
        case .waiting:
            await rig.settle()
            #expect(rig.service.waitingMeetings == [id])
        }

        _ = try rig.store.trash(uuid: uuid, at: Date(timeIntervalSince1970: 1_800_000_000))
        hold.arm()
        rig.service.libraryChanged()
        await hold.reached.wait(atLeast: 1)
        _ = try rig.store.restore(uuids: [uuid])
        try rewriteNotes(rig, id: id)
        rig.notesStored(id)
        if place == .parked || place == .waiting { await rig.settle() }
        rig.service.libraryChanged()
        hold.proceed.open()
        #expect(await waitFor("both looks to end") { !rig.service.isLookingAtTheLibrary })

        late.set()
        if place == .waiting { await rig.service.writerChanged() }
        #expect(await waitFor("the queue to end") { !rig.service.isBusy && !rig.service.isRunningAnyJob })
        #expect(try rig.status(id) == .ok, "the meeting was not looked at again")
        #expect(try rig.actions(id).count == 1)
    }

    /// Holds the first look that arrives while armed, after its reads and before it applies them.
    private final class LookHold: Sendable {
        let reached = CountLatch()
        let proceed = LintelTestSupport.Latch()
        private let armed = Mutex(false)

        func arm() { armed.withLock { $0 = true } }

        func pass() async {
            let hold = armed.withLock { armed in
                defer { armed = false }
                return armed
            }
            guard hold else { return }
            reached.increment()
            _ = await proceed.wait()
        }
    }

    // MARK: A retry that meets new notes

    /// Codex C2: the retry is the running job before it has read the meeting, the notes are stored again meanwhile and
    /// it reads them. It ends as failed, and what it read is not asked again by itself.
    @Test func newNotesStoredBeforeTheRetryReadsThemAreNotLookedAtTwice() async throws {
        let rig = try ActionsRig(FakeDetector { _, _ throws(ActionsDetectionFailure) in throw .writerFailed })
        await rig.service.start()
        let id = try await rig.meeting()
        _ = try rig.store.beginDetection(id)
        try rig.store.settleDetection(id, as: .failed)
        #expect(await rig.service.retry(id))
        try rewriteNotes(rig, id: id)
        // The database is held: the retry has left the queue and cannot read the meeting yet.
        let holding = Latch()
        let release = DispatchSemaphore(value: 0)
        let store = rig.store
        DispatchQueue.global().async {
            try? store.write { _ in
                holding.open()
                release.wait()
            }
        }
        await holding.wait()
        #expect(await waitFor("the retry to be the running job") { rig.service.queuedMeetings.isEmpty })
        rig.notesStored(id)
        release.signal()
        await rig.settle()
        #expect(try rig.status(id) == .failed)
        #expect(rig.detector.started.count == 1)
    }

    /// Notes stored again after the retry has read the meeting are still looked at (the first one is put back).
    @Test func newNotesStoredAfterTheRetryReadItAreLookedAt() async throws {
        let release = LintelTestSupport.Latch()
        let rig = try ActionsRig(.held(by: release))
        await rig.service.start()
        let id = try await rig.meeting()
        _ = try rig.store.beginDetection(id)
        try rig.store.settleDetection(id, as: .failed)
        #expect(await rig.service.retry(id))
        await rig.detector.started.wait(atLeast: 1)
        try rewriteNotes(rig, id: id)
        rig.notesStored(id)
        release.open()
        await rig.settle()
        #expect(rig.detector.started.count == 2)
        #expect(try rig.status(id) == .ok)
    }

    /// Regeneration starts while the retry runs and the retry ends before the new notes are stored: the retry ends
    /// (`failed`, one look) and the notes stored later are not looked at by themselves; Try Again looks at them.
    @Test func aRetryThatEndsWhileItsNotesAreWrittenAgainEndsAndLeavesTryAgain() async throws {
        let release = LintelTestSupport.Latch()
        let calls = CountLatch()
        let notes = Mutex<[String?]>([])
        let detector = FakeDetector { material, _ throws(ActionsDetectionFailure) in
            notes.withLock { $0.append(material.document.notesMarkdown) }
            if calls.increment() == 1 { await release.wait() }
            return ActionsFixtureSet.detection(for: material)
        }
        let rig = try ActionsRig(detector)
        await rig.service.start()
        let id = try await rig.meeting()
        let uuid = try rig.uuid(id)
        _ = try rig.store.beginDetection(id)
        try rig.store.settleDetection(id, as: .failed)
        #expect(await rig.service.retry(id))
        await rig.detector.started.wait(atLeast: 1)
        _ = try rig.store.beginNotes(id)
        release.open()
        await rig.settle()
        #expect(try rig.status(id) == .failed)
        #expect(rig.service.board.status(of: uuid) == .failed)
        #expect(rig.detector.started.count == 1)
        try rig.store.finishNotes(
            id, markdown: "Other notes", status: .ok, promptVersion: "1", model: nil, provider: "claude-code",
            providerModel: "claude-sonnet-5-5", droppedCount: 0, generatedAt: Date(timeIntervalSince1970: 2))
        rig.notesStored(id)
        await rig.settle()
        #expect(rig.detector.started.count == 1)
        #expect(try rig.status(id) == .failed)
        #expect(rig.service.board.status(of: uuid) == .failed)
        #expect(await rig.service.retry(id))
        await rig.settle()
        #expect(rig.detector.started.count == 2)
        #expect(notes.withLock { $0 } == ["Notes", "Other notes"])
        #expect(try rig.status(id) == .ok)
        #expect(try rig.actions(id).count == 1)
    }

    /// The retry has read the meeting, its notes are stored again, then the detector fails: the new notes are owed a
    /// look (the retry did not read them), so the meeting is looked at again and does not stay `failed`.
    @Test func newNotesDuringARetryThatFailsAreLookedAt() async throws {
        let release = LintelTestSupport.Latch()
        let calls = CountLatch()
        let rig = try ActionsRig(
            FakeDetector { material, _ throws(ActionsDetectionFailure) in
                if calls.increment() == 1 {
                    _ = await release.wait()
                    throw .writerFailed
                }
                return ActionsFixtureSet.detection(for: material)
            })
        await rig.service.start()
        let id = try await rig.meeting()
        _ = try rig.store.beginDetection(id)
        try rig.store.settleDetection(id, as: .failed)
        #expect(await rig.service.retry(id))
        await rig.detector.started.wait(atLeast: 1)
        try rewriteNotes(rig, id: id)
        rig.notesStored(id)
        release.open()
        await rig.settle()
        #expect(rig.detector.started.count == 2)
        #expect(try rig.status(id) == .ok)
    }

    func rewriteNotes(_ rig: ActionsRig, id: Int64) throws {
        _ = try rig.store.beginNotes(id)
        try rig.store.finishNotes(
            id, markdown: "Other notes \(UUID())", status: .ok, promptVersion: "1", model: nil, provider: "claude-code",
            providerModel: "claude-sonnet-5-5", droppedCount: 0, generatedAt: Date(timeIntervalSince1970: 2))
    }

    // MARK: A retry with another model (Codex C4, spec: Detection, Writer)

    /// The retry runs on the model chosen now for the notes: a change of model does not take the retry away, and the
    /// meeting says which model looked.
    @Test func aRetryRunsOnTheModelChosenNow() async throws {
        let rig = try ActionsRig()
        await rig.service.start()
        let id = try await rig.meeting()
        _ = try rig.store.beginDetection(id)
        try rig.store.settleDetection(id, as: .failed)
        rig.harness.settings.setValue(.string("opus"), forKey: "plugins.meetings.notesProviderModel")
        #expect(await rig.service.retry(id))
        await rig.settle()
        #expect(try rig.status(id) == .ok)
        #expect(try writerMark(rig, id) == "cli:claude-code/opus")
    }

    /// A change of provider is a refusal: notes the built-in model wrote, or no provider chosen any more.
    @Test func aRetryNeedsTheProviderThatIsChosenAndWroteTheNotes() async throws {
        let rig = try ActionsRig()
        await rig.service.start()
        let id = try await rig.meeting()
        _ = try rig.store.beginDetection(id)
        try rig.store.settleDetection(id, as: .failed)
        rig.settings.clearNotesProvider()
        #expect(await rig.service.retry(id) == false)
        #expect(rig.detector.started.count == 0)
        #expect(try rig.status(id) == .failed)
    }

    /// A running job never ends on another model than the one it began with: when the model changes it is stopped, and
    /// nothing is stored for the new one.
    @Test func aRunningJobNeverEndsOnAnotherModel() async throws {
        let release = LintelTestSupport.Latch()
        let rig = try ActionsRig(.held(by: release))
        await rig.service.start()
        let id = try await rig.meeting()
        rig.notesStored(id)
        await rig.detector.started.wait(atLeast: 1)
        rig.harness.settings.setValue(.string("opus"), forKey: "plugins.meetings.notesProviderModel")
        rig.service.selectionChanged()
        await rig.settle()
        #expect(try rig.status(id) == ActionsStatus.none)
        #expect(try rig.actions(id).isEmpty)
        #expect(try writerMark(rig, id) == nil)
    }

    /// The writer the row names is the one that ran.
    @Test func theRowNamesTheModelThatRan() async throws {
        let rig = try ActionsRig()
        await rig.service.start()
        let id = try await rig.meeting()
        rig.notesStored(id)
        await rig.settle()
        #expect(try writerMark(rig, id) == "cli:claude-code/sonnet")
    }

    private func writerMark(_ rig: ActionsRig, _ id: Int64) throws -> String? {
        try rig.store.read { db in
            try String.fetchOne(db, sql: "SELECT actions_writer FROM meeting WHERE id = ?", arguments: [id])
        }
    }
}
