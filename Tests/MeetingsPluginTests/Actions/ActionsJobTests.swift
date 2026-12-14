import Dispatch
import Foundation
import GRDB
import LintelKit
import LintelTestSupport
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

    enum Withdrawal: CaseIterable { case theSwitch, anotherModel, modelNotAnnounced, noProvider, theLibraryCloses }

    /// The result waits for the database when the user changes their mind: the last look belongs to the write.
    @Test(arguments: Withdrawal.allCases)
    func aJobCanBeStoppedUntilItsResultIsWritten(_ withdrawal: Withdrawal) async throws {
        let release = LintelTestSupport.Latch()
        let concluding = LintelTestSupport.Latch()
        let rig = try ActionsRig(.held(by: release)) {
            $0.now = {
                concluding.open()
                return Date(timeIntervalSince1970: 1_800_000_000)
            }
        }
        await rig.service.start()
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
        case .anotherModel:
            rig.harness.settings.setValue(.string("opus"), forKey: Self.modelKey)
            rig.service.selectionChanged()
        case .modelNotAnnounced: rig.harness.settings.setValue(.string("opus"), forKey: Self.modelKey)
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

    /// The meeting waits with a job for the earlier model when its notes are written with the new one.
    @Test func theNewestWriterOfAQueuedMeetingWins() async throws {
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
        #expect(writer == "cli:claude-code/opus")
    }

    // MARK: The authorization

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
        #expect(authorization.decision() == .allowed)
        rig.harness.settings.setValue(.bool(false), forKey: Self.switchKey)
        #expect(authorization.decision() == .denied(.featureOff))
        release.open()
        await rig.settle()
    }
}
