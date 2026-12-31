import Dispatch
import Foundation
import GRDB
import LintelKit
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelProviders
@testable import MeetingsPlugin

/// Who may end a detection, and when a job may still be stopped: the races of `ActionsService` with the settings, the
/// library and its own earlier start.
@MainActor
@Suite struct ActionsJobTests {
    private static let switchKey = "plugins.meetings.actionsEnabled"
    private static let modelKey = "plugins.meetings.notesProviderModel"

    /// Keeps the one database connection busy, so a write that was asked for waits until `release`.
    private final class HeldDatabase: Sendable {
        private let holding = LintelTestSupport.Latch()
        private let gate = DispatchSemaphore(value: 0)

        init(_ store: MeetingsStore) {
            let holding = holding
            let gate = gate
            DispatchQueue.global().async {
                _ = try? store.write { _ in
                    holding.open()
                    gate.wait()
                }
            }
        }

        func wait() async { _ = await holding.wait() }
        func release() { gate.signal() }
    }

    enum Withdrawal: CaseIterable { case theSwitch, noProvider, theLibraryCloses }

    /// The result waits for the database when the user changes their mind: the last look belongs to the write.
    @Test(arguments: Withdrawal.allCases)
    func aJobCanBeStoppedUntilItsResultIsWritten(_ withdrawal: Withdrawal) async throws {
        let release = LintelTestSupport.Latch()
        let concluding = LintelTestSupport.Latch()
        // The service asks the time at its start too; from here on only the write of a result does.
        let started = Mutex(false)
        let rig = try ActionsRig(.held(by: release)) {
            $0.now = {
                if started.withLock({ $0 }) { concluding.open() }
                return Date(timeIntervalSince1970: 1_800_000_000)
            }
        }
        await rig.service.start()
        started.withLock { $0 = true }
        let id = try await rig.meeting()
        rig.notesStored(id)
        await rig.detector.started.wait(atLeast: 1)
        let store = rig.store
        let database = HeldDatabase(store)
        await database.wait()
        release.open()
        #expect(await concluding.wait())
        switch withdrawal {
        case .theSwitch: rig.harness.settings.setValue(.bool(false), forKey: Self.switchKey)
        case .noProvider:
            rig.settings.clearNotesProvider()
            rig.service.selectionChanged()
        case .theLibraryCloses: rig.service.cancelJobs()
        }
        database.release()
        await rig.settle()
        #expect(try rig.status(id) == ActionsStatus.none)
        #expect(try rig.actions(id).isEmpty)
    }

    /// Blocks the thread it is called on, which is what this wait is for: it needs no other thread to see the signal.
    private nonisolated static func blockingWait(_ semaphore: DispatchSemaphore, seconds: Double) -> Bool {
        semaphore.wait(timeout: .now() + seconds) == .success
    }

    /// A result that waits for a busy database takes no thread of the cooperative pool: with more such jobs than the pool
    /// has threads, another task still runs. Once the jobs wait, nothing in this test may need the pool before the
    /// databases are let go, not even the test's own `await`: so the last job, at the time of its result on the main
    /// thread, asks the probe and lets the databases go itself.
    @Test func aResultThatWaitsForTheDatabaseLeavesThePoolToOtherTasks() async throws {
        let count = ProcessInfo.processInfo.activeProcessorCount + 2
        let release = LintelTestSupport.Latch()
        let detected = DispatchSemaphore(value: 0)
        let left = Mutex(count)
        // The service asks the time at its start too; the results are counted only once every job has started.
        let counting = Mutex(false)
        let held = Mutex<[HeldDatabase]>([])
        let probe = Mutex<Bool?>(nil)
        var rigs: [(rig: ActionsRig, id: Int64)] = []
        for _ in 0..<count {
            let detector = FakeDetector { material, _ throws(ActionsDetectionFailure) in
                guard await release.wait() else { throw .cancelled }
                detected.signal()
                return ActionsFixtureSet.detection(for: material)
            }
            let rig = try ActionsRig(detector) {
                $0.now = {
                    if counting.withLock({ $0 }),
                        left.withLock({ value -> Int in
                            value -= 1
                            return value
                        }) == 0
                    {
                        // Every other job has gone to its database: a task queued after them must still run.
                        let ran = DispatchSemaphore(value: 0)
                        Task.detached(priority: Task.currentPriority) { ran.signal() }
                        probe.withLock { $0 = Self.blockingWait(ran, seconds: 10) }
                        for database in held.withLock({ $0 }) { database.release() }
                    }
                    return Date(timeIntervalSince1970: 1_800_000_000)
                }
            }
            await rig.service.start()
            let id = try await rig.meeting()
            rig.notesStored(id)
            await detector.started.wait(atLeast: 1)
            rigs.append((rig, id))
        }
        for entry in rigs {
            let database = HeldDatabase(entry.rig.store)
            await database.wait()
            held.withLock { $0.append(database) }
        }
        // Every detection ends while the main thread waits here, so no job reaches its result before all of them can.
        counting.withLock { $0 = true }
        release.open()
        for _ in 0..<count { #expect(Self.blockingWait(detected, seconds: 30)) }
        for entry in rigs {
            await entry.rig.settle()
            // A job that never came to its result has let no database go: the test then fails here, and never hangs.
            for database in held.withLock({ $0 }) { database.release() }
            #expect(try entry.rig.status(entry.id) == .ok)
        }
        #expect(probe.withLock { $0 } == true, "a task ran while the results waited for the database")
    }

    /// No connected app takes an action, so nobody was asked: neither "no actions" nor a failure, and the next notes are
    /// looked at. After a retry too: "failed" would offer Try Again for a question nobody can ask.
    @Test(arguments: [false, true])
    func nothingToAskLeavesTheMeetingAsItWas(afterAFailure: Bool) async throws {
        let outcome = Shared<ActionsDetectionFailure?>(afterAFailure ? .writerFailed : .nothingToAsk)
        let detector = FakeDetector { material, _ throws(ActionsDetectionFailure) in
            if let failure = outcome.get() { throw failure }
            return ActionsFixtureSet.detection(for: material)
        }
        let rig = try ActionsRig(detector)
        await rig.service.start()
        let id = try await rig.meeting()
        rig.notesStored(id)
        await rig.settle()
        if afterAFailure {
            outcome.update { $0 = .nothingToAsk }
            #expect(await rig.service.retry(id))
            await rig.settle()
        }
        #expect(try rig.status(id) == ActionsStatus.none)
        #expect(try rig.service.board.status(of: rig.uuid(id)) == .none)
        outcome.update { $0 = nil }
        rig.notesStored(id)
        await rig.settle()
        #expect(try rig.status(id) == .ok)
    }

    /// The row says only `running`. A claim that was given up, or that an earlier recovery took away, neither stores a
    /// result over the newer run nor ends it.
    @Test func onlyTheClaimThatHasTheRunEndsIt() async throws {
        let rig = try ActionsRig()
        let id = try await rig.meeting()
        let first = try #require(try rig.store.claimDetection(id))
        #expect(try rig.store.claimDetection(id) == nil)
        _ = try rig.store.recoverInterruptedDetection()
        let second = try #require(try rig.store.claimDetection(id))
        let before = try ActionsRig.dump(rig.store)
        #expect(
            try rig.store.finishDetection(first, actions: [], writer: "w", promptVersion: "p", at: .now) == nil)
        #expect(try rig.store.settleDetection(first, as: .failed) == nil)
        #expect(try ActionsRig.dump(rig.store) == before)
        #expect(try rig.store.settleDetection(second, as: .failed) == .failed)
        #expect(try rig.store.settleDetection(second, as: .none) == nil, "a claim ends one run once")
    }

    /// Two runs of the notes can carry the same time; their text tells them apart.
    @Test func otherNotesOfTheSameMomentAreOtherNotes() async throws {
        let rig = try ActionsRig()
        let id = try await rig.meeting()
        let claim = try #require(try rig.store.claimDetection(id))
        try rig.store.write {
            try $0.execute(
                sql: "UPDATE meeting SET notes_markdown = notes_markdown || ' more' WHERE id = ?", arguments: [id])
        }
        #expect(try rig.store.loadDocument(id: id)?.notesMarkdown?.hasSuffix(" more") == true)
        #expect(
            try rig.store.finishDetection(claim, actions: [], writer: "w", promptVersion: "p", at: .now) == nil)
        #expect(try rig.store.settleDetection(claim, as: .none) == ActionsStatus.none)
    }

    /// A meeting moved to Recently deleted while its job runs is no longer live: a failure of that job is no failure
    /// of the meeting, which goes back to what it was before the job.
    @Test func aFailureForAMeetingTrashedMeanwhileIsNoFailure() async throws {
        let release = LintelTestSupport.Latch()
        let detector = FakeDetector { _, _ throws(ActionsDetectionFailure) in
            await release.wait()
            throw .writerFailed
        }
        let rig = try ActionsRig(detector)
        await rig.service.start()
        let id = try await rig.meeting()
        rig.notesStored(id)
        await rig.detector.started.wait(atLeast: 1)
        let uuid = try rig.uuid(id)
        _ = try rig.store.trash(uuid: uuid, at: .now)
        release.open()
        await rig.settle()
        _ = try rig.store.restore(uuids: [uuid])
        #expect(try rig.status(id) == ActionsStatus.none)
        #expect(rig.service.board.status(of: uuid) == .none)
        #expect(try rig.actions(id).isEmpty)
    }

    /// A failure of superseded notes says nothing about the ones the meeting has now.
    @Test func aFailureForNotesThatChangedIsNoFailure() async throws {
        let release = LintelTestSupport.Latch()
        let detector = FakeDetector { _, _ throws(ActionsDetectionFailure) in
            await release.wait()
            throw .writerFailed
        }
        let rig = try ActionsRig(detector)
        await rig.service.start()
        let id = try await rig.meeting()
        rig.notesStored(id)
        await detector.started.wait(atLeast: 1)
        let speaker = try #require(try rig.store.speakers(meetingID: id).first).id
        try rig.store.renameSpeaker(speaker, label: "Ewa Testowa")
        release.open()
        await rig.settle()
        #expect(try rig.status(id) == ActionsStatus.none)
        #expect(try rig.service.board.status(of: rig.uuid(id)) == .none)
    }

    /// The same, when the end of that run cannot be written: what the transaction decided is what the board and the
    /// next claim see, so the new notes are looked at.
    @Test func aFailureForNotesThatChangedIsNoFailureAlsoWhenItCannotBeWritten() async throws {
        let release = LintelTestSupport.Latch()
        let fails = Shared(true)
        let detector = FakeDetector { material, _ throws(ActionsDetectionFailure) in
            guard fails.get() else { return ActionsFixtureSet.detection(for: material) }
            await release.wait()
            throw .writerFailed
        }
        let rig = try ActionsRig(detector)
        await rig.service.start()
        let id = try await rig.meeting()
        rig.notesStored(id)
        await detector.started.wait(atLeast: 1)
        let speaker = try #require(try rig.store.speakers(meetingID: id).first).id
        try rig.store.renameSpeaker(speaker, label: "Ewa Testowa")
        try Self.refuseTheEndOfARun(in: rig.store)
        release.open()
        await rig.settle()
        #expect(try rig.status(id) == .running)
        #expect(try rig.service.board.status(of: rig.uuid(id)) == .none)

        try rig.store.write { try $0.execute(sql: "DROP TRIGGER refuse") }
        fails.update { $0 = false }
        try Self.writeNotesAgain(id, in: rig.store)
        rig.notesStored(id)
        await rig.settle()
        #expect(try rig.status(id) == .ok)
    }

    private static func refuseTheEndOfARun(in store: MeetingsStore) throws {
        try store.write {
            try $0.execute(
                sql: """
                    CREATE TRIGGER refuse BEFORE UPDATE OF actions_status ON meeting WHEN OLD.actions_status = 'running'
                    BEGIN SELECT RAISE(ABORT, 'no'); END
                    """)
        }
    }

    private static func writeNotesAgain(_ id: Int64, in store: MeetingsStore, at seconds: Double = 2) throws {
        _ = try store.beginNotes(id)
        try store.finishNotes(
            id, markdown: "Notes again", status: .ok, promptVersion: "1", model: nil, provider: "claude-code",
            providerModel: "claude-sonnet-5-5", droppedCount: 0, generatedAt: Date(timeIntervalSince1970: seconds))
    }

    // MARK: The board

    /// The database refuses to end the run: the board does not go on saying "finding", and the meeting can be tried
    /// again at once, not after the next launch.
    @Test(arguments: [ActionsDetectionFailure.writerFailed, .notAuthorized])
    func aRunThatCannotBeSettledIsNotShownAsRunning(_ failure: ActionsDetectionFailure) async throws {
        let fails = Shared(true)
        let detector = FakeDetector { material, _ throws(ActionsDetectionFailure) in
            if fails.get() { throw failure }
            return ActionsFixtureSet.detection(for: material)
        }
        let rig = try ActionsRig(detector)
        await rig.service.start()
        let id = try await rig.meeting()
        try rig.store.write {
            try $0.execute(
                sql: """
                    CREATE TRIGGER refuse BEFORE UPDATE OF actions_status ON meeting WHEN OLD.actions_status = 'running'
                    BEGIN SELECT RAISE(ABORT, 'no'); END
                    """)
        }
        rig.notesStored(id)
        await rig.settle()
        let expected: ActionDetectionStatus = failure == .writerFailed ? .failed : .none
        #expect(try rig.service.board.status(of: rig.uuid(id)) == expected)
        #expect(try rig.status(id) == .running)
        // The next start over the same open library.
        await rig.service.shutDown()
        await rig.service.start()
        #expect(try rig.service.board.status(of: rig.uuid(id)) == expected)

        try rig.store.write { try $0.execute(sql: "DROP TRIGGER refuse") }
        fails.update { $0 = false }
        if failure == .writerFailed {
            #expect(await rig.service.retry(id))
        } else {
            rig.notesStored(id)
        }
        await rig.settle()
        #expect(try rig.status(id) == .ok)
        #expect(try rig.service.board.status(of: rig.uuid(id)) == .ready(count: 1))
    }

    /// The start reads the database while a job that was left behind ends: the later word stays.
    @Test func whatTheServiceSaidOutlivesWhatTheStartRead() {
        let board = ActionsBoard()
        board.set(.finding, for: "m")
        board.set(.none, for: "m")
        board.fill(["m": .finding, "other": .empty])
        #expect(board.status(of: "m") == .none)
        #expect(board.status(of: "other") == .empty)
    }

    // MARK: The queue

    /// The worker is busy with another meeting. New notes of a failed one queue a job that ends by itself; the user's
    /// Try Again answers yes, so it must run, whichever came first.
    @Test(arguments: [true, false])
    func aRetryOfAMeetingThatIsQueuedRuns(retryFirst: Bool) async throws {
        let release = LintelTestSupport.Latch()
        let rig = try ActionsRig(.held(by: release))
        await rig.service.start()
        let busy = try await rig.meeting()
        let failed = try await rig.meeting()
        let last = try await rig.meeting()
        _ = try rig.store.beginDetection(failed)
        _ = try rig.store.settleDetection(failed, as: .failed)
        rig.notesStored(busy)
        await rig.detector.started.wait(atLeast: 1)
        if retryFirst { #expect(await rig.service.retry(failed)) }
        rig.notesStored(failed)
        rig.notesStored(last)
        if !retryFirst { #expect(await rig.service.retry(failed)) }
        #expect(rig.service.queuedMeetings == [failed, last], "one job per meeting, in its place")
        release.open()
        await rig.settle()
        #expect(rig.detector.meetings == [busy, failed, last])
        #expect(try rig.status(failed) == .ok)
    }

    /// A retry runs and new notes are stored, so the waiting job is a retry too; the running one ends with "nothing to
    /// ask" and the meeting is `none` again. The new notes are still looked at.
    @Test func newNotesDuringARetryThatHasNothingToAskAreLookedAt() async throws {
        let calls = CountLatch()
        let release = LintelTestSupport.Latch()
        let detector = FakeDetector { material, _ throws(ActionsDetectionFailure) in
            switch calls.increment() {
            case 1: throw .writerFailed
            case 2:
                await release.wait()
                throw .nothingToAsk
            default: return ActionsFixtureSet.detection(for: material)
            }
        }
        let rig = try ActionsRig(detector)
        await rig.service.start()
        let id = try await rig.meeting()
        rig.notesStored(id)
        await rig.settle()
        #expect(try rig.status(id) == .failed)
        #expect(await rig.service.retry(id))
        await detector.started.wait(atLeast: 2)
        try Self.writeNotesAgain(id, in: rig.store)
        rig.notesStored(id)
        release.open()
        await rig.settle()
        #expect(detector.meetings.count == 3)
        #expect(try rig.status(id) == .ok)
    }

    /// The user's Try Again was accepted while the worker was busy; when its turn comes, the notes are being written
    /// again. The retry ends there: the meeting stays `failed` and the new notes wait for Try Again.
    @Test func aRetryWhoseTurnComesWhileNotesAreWrittenAgainEnds() async throws {
        let release = LintelTestSupport.Latch()
        let rig = try ActionsRig(.held(by: release))
        await rig.service.start()
        let busy = try await rig.meeting()
        let failed = try await rig.meeting()
        let uuid = try rig.uuid(failed)
        _ = try rig.store.beginDetection(failed)
        _ = try rig.store.settleDetection(failed, as: .failed)
        // The failure is seeded in the store; the board of the app has it from a start or a library change.
        rig.service.libraryChanged()
        #expect(await waitFor("the board to see the failure") { rig.service.board.status(of: uuid) == .failed })
        rig.notesStored(busy)
        await rig.detector.started.wait(atLeast: 1)
        #expect(await rig.service.retry(failed))
        _ = try rig.store.beginNotes(failed)
        release.open()
        await rig.settle()
        #expect(rig.detector.meetings == [busy])
        #expect(try rig.status(failed) == .failed)
        #expect(rig.service.board.status(of: uuid) == .failed)
        try rig.store.finishNotes(
            failed, markdown: "Notes again", status: .ok, promptVersion: "1", model: nil, provider: "claude-code",
            providerModel: "claude-sonnet-5-5", droppedCount: 0, generatedAt: Date(timeIntervalSince1970: 2))
        rig.notesStored(failed)
        await rig.settle()
        #expect(rig.detector.meetings == [busy])
        #expect(try rig.status(failed) == .failed)
        #expect(rig.service.board.status(of: uuid) == .failed)
        #expect(await rig.service.retry(failed))
        await rig.settle()
        #expect(rig.detector.meetings == [busy, failed])
        #expect(try rig.status(failed) == .ok)
    }

    /// The meeting waits in the queue when its notes are written with another model: the job runs once, on the model of
    /// the actions.
    @Test func aQueuedMeetingKeepsTheModelOfTheActionsWhateverWritesItsNotes() async throws {
        let release = LintelTestSupport.Latch()
        let rig = try ActionsRig(.held(by: release))
        await rig.service.start()
        let busy = try await rig.meeting()
        let id = try await rig.meeting()
        rig.notesStored(busy)
        rig.notesStored(id)
        await rig.detector.started.wait(atLeast: 1)
        rig.harness.settings.setValue(.string("opus"), forKey: Self.modelKey)
        rig.service.selectionChanged()
        rig.notesStored(id, NotesProviderSelection(provider: .claudeCode, model: "opus"))
        release.open()
        await rig.settle()
        #expect(try rig.status(id) == .ok)
        let writer = try rig.store.read {
            try String.fetchOne($0, sql: "SELECT actions_writer FROM meeting WHERE id = ?", arguments: [id])
        }
        #expect(writer == ActionsFixtureSet.actionsMark)
        #expect(rig.detector.meetings == [busy, id])
    }

    // MARK: The authorization

    /// The meeting may wait for the database: the switch and the choice are read after it, so a withdrawal during that
    /// wait is the answer.
    @Test func theConsentIsReadAfterTheMeetingIsAsked() async {
        let asking = LintelTestSupport.Latch()
        let answer = LintelTestSupport.Latch()
        let on = Shared(true)
        let authorization = ActionsAuthorization(
            writer: .provider(ActionsFixtureSet.selection), isOn: { on.get() },
            currentSelection: { ActionsFixtureSet.selection },
            isMeetingLive: {
                asking.open()
                return await answer.wait()
            })
        let decision = Task { await authorization.decision() }
        #expect(await asking.wait())
        on.update { $0 = false }
        answer.open()
        #expect(await decision.value == .denied(.featureOff))
    }

    /// What the detector is given reads the switch of this moment, not the one the job started with.
    @Test func theAuthorizationOfAJobFollowsTheSwitch() async throws {
        let given = Shared<ActionsAuthorization?>(nil)
        let release = LintelTestSupport.Latch()
        let detector = FakeDetector { material, authorization throws(ActionsDetectionFailure) in
            given.update { $0 = authorization }
            guard await release.wait() else { throw .cancelled }
            return ActionsFixtureSet.detection(for: material)
        }
        let rig = try ActionsRig(detector)
        await rig.service.start()
        rig.notesStored(try await rig.meeting())
        await detector.started.wait(atLeast: 1)
        #expect(await waitFor("the authorization") { given.get() != nil })
        let authorization = try #require(given.get())
        #expect(await authorization.decision() == .allowed)
        rig.harness.settings.setValue(.bool(false), forKey: Self.switchKey)
        #expect(await authorization.decision() == .denied(.featureOff))
        release.open()
        await rig.settle()
    }
}
