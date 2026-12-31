import Foundation
import GRDB
import LintelKit
import LintelTestSupport
import Testing
import os

@testable import MeetingsPlugin

/// A search for actions that Lintel closed under: after the next start the meeting says so, and nothing looks again
/// by itself.
@MainActor @Suite struct ActionsInterruptedTests {
    /// The first detection is held until the test lets go of it.
    private struct Rig {
        let rig: ActionsRig
        let release = LintelTestSupport.Latch()

        @MainActor init() throws {
            rig = try ActionsRig(FakeDetector.held(by: release))
        }

        @MainActor func meeting() async throws -> Int64 {
            let id = try await rig.meeting()
            try rig.store.write {
                try $0.execute(
                    sql: "UPDATE meeting SET ended_at = ? WHERE id = ?", arguments: [1_800_000_000.0 - 600, id])
            }
            return id
        }

        /// A search that is under way.
        @MainActor func searching() async throws -> Int64 {
            await rig.service.start()
            let id = try await meeting()
            rig.notesStored(id)
            await rig.detector.started.wait(atLeast: 1)
            return id
        }

        @MainActor func restart() async {
            await rig.service.shutDown()
            await rig.service.start()
        }

        @MainActor func isInterrupted(_ id: Int64) throws -> Bool {
            rig.service.board.isInterrupted(try rig.uuid(id))
        }
    }

    @Test func aSearchCutOffByTheShutdownIsSaidSoAndStartsOnlyOnAClick() async throws {
        let it = try Rig()
        let id = try await it.searching()

        await it.restart()

        #expect(try it.rig.status(id) == ActionsStatus.none)
        #expect(try it.isInterrupted(id))
        #expect(it.rig.detector.meetings == [id], "nothing looks again by itself")
        #expect(it.rig.settings.actionsSearching == [try it.rig.uuid(id)])

        it.release.open()
        #expect(await it.rig.service.retry(id))
        await it.rig.settle()
        #expect(it.rig.detector.meetings == [id, id])
        #expect(try it.rig.status(id) == .ok)
        #expect(try !it.isInterrupted(id))
        #expect(it.rig.settings.actionsSearching.isEmpty)
    }

    @Test func aMeetingStillWaitingItsTurnIsSaidSoToo() async throws {
        let it = try Rig()
        let first = try await it.searching()
        let second = try await it.meeting()
        it.rig.notesStored(second)

        await it.restart()

        #expect(try it.isInterrupted(first))
        #expect(try it.isInterrupted(second))
        #expect(it.rig.detector.meetings == [first])
    }

    /// A crash leaves the row `running`; the open of the library puts it back and the meeting is remembered.
    @Test func aSearchCutOffByACrashIsSaidSo() async throws {
        let it = try Rig()
        let id = try await it.meeting()
        _ = try it.rig.store.beginDetection(id)
        it.rig.settings.setActionsSearching(try it.rig.uuid(id), true)

        ActionsRecovery.run(store: it.rig.store, logger: Logger(subsystem: "test", category: "test"))
        await it.rig.service.start()

        #expect(try it.isInterrupted(id))
        #expect(it.rig.detector.meetings.isEmpty)
    }

    @Test func aSearchThatEndedIsNotOneThatWasInterrupted() async throws {
        let it = try Rig()
        let done = try await it.searching()
        it.release.open()
        await it.rig.settle()
        #expect(try it.rig.status(done) == .ok)

        await it.restart()

        #expect(it.rig.settings.actionsSearching.isEmpty)
        #expect(try !it.isInterrupted(done))
    }

    /// The user's own stop is not an interruption to report.
    @Test func switchingActionsOffLeavesNothingToReport() async throws {
        let it = try Rig()
        let id = try await it.searching()

        it.rig.settings.setActionsEnabled(false)
        it.rig.service.selectionChanged()
        await it.rig.settle()
        await it.restart()

        #expect(it.rig.settings.actionsSearching.isEmpty)
        #expect(try !it.isInterrupted(id))
    }

    @Test func theListStaysShortAndEraseDataClearsIt() throws {
        let it = try Rig()
        let settings = it.rig.settings
        for number in 1...25 { settings.setActionsSearching("meeting-\(number)", true) }
        #expect(settings.actionsSearching.count == 20)
        #expect(settings.actionsSearching.last == "meeting-25")

        settings.clearActionsWriter()
        #expect(settings.actionsSearching.isEmpty)
    }
}
