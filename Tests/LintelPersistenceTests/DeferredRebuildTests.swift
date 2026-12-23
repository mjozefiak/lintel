import LintelTestSupport
import Synchronization
import Testing

@testable import LintelPersistence

// When the rebuild that follows deletes runs, on a clock the test moves.

private final class Rig: Sendable {
    let clock = LintelTestSupport.TestClock()
    private let state = Mutex((busy: false, runs: 0, reported: [Int32]()))

    var runs: Int { state.withLock { $0.runs } }
    var reported: [Int32] { state.withLock { $0.reported } }
    func setBusy(_ busy: Bool) { state.withLock { $0.busy = busy } }

    func rebuild() -> DeferredRebuild {
        DeferredRebuild(
            isBusy: { self.state.withLock { $0.busy } }, sleep: { try await self.clock.sleep(for: $0) },
            now: clock.continuousNow(base: .now), report: { code in self.state.withLock { $0.reported.append(code) } })
    }

    var run: DeferredRebuild.Run {
        {
            self.state.withLock { $0.runs += 1 }
            return nil
        }
    }

    /// The wait is asleep again; only then does the test move the clock or read the count.
    func asleep() async -> Bool { await clock.waitForSleepers(1) }

    func ran(_ times: Int) async -> Bool { await pollUntil("ran \(times) time(s)") { self.runs == times } }
}

@Suite(.timeLimit(.minutes(1))) struct DeferredRebuildTests {
    @Test func itWaitsForThirtySecondsWithoutAReadOrAWrite() async {
        let rig = Rig()
        let rebuild = rig.rebuild()
        rebuild.schedule(rig.run)
        #expect(await rig.asleep())
        rig.clock.advance(by: .seconds(29))
        rebuild.touch()
        rig.clock.advance(by: .seconds(1))
        // Thirty seconds after the delete, one after the last read: it waits again.
        #expect(await rig.asleep())
        rig.clock.advance(by: .seconds(28))
        #expect(await rig.asleep())
        #expect(rig.runs == 0)
        rig.clock.advance(by: .seconds(1))
        #expect(await rig.ran(1))
        #expect(!rebuild.isWaiting)
    }

    @Test func anHourWithoutAQuietMomentIsEnough() async {
        let rig = Rig()
        let rebuild = rig.rebuild()
        rebuild.schedule(rig.run)
        // A read or a write every 29 seconds: 124 of them are 3596 seconds.
        for _ in 0..<124 {
            #expect(await rig.asleep())
            rebuild.touch()
            rig.clock.advance(by: .seconds(29))
        }
        #expect(await rig.asleep())
        #expect(rig.runs == 0)
        rebuild.touch()
        rig.clock.advance(by: .seconds(29))
        #expect(await rig.ran(1))
    }

    @Test func aRecordingComesFirstEvenAfterAnHourAndTheRebuildFollowsItAtOnce() async {
        let rig = Rig()
        let rebuild = rig.rebuild()
        rig.setBusy(true)
        rebuild.schedule(rig.run)
        for _ in 0..<3 {
            #expect(await rig.asleep())
            rig.clock.advance(by: DeferredRebuild.longest)
        }
        #expect(await rig.asleep())
        #expect(rig.runs == 0)
        rebuild.touch()
        rig.setBusy(false)
        rig.clock.advance(by: DeferredRebuild.recheck)
        #expect(await rig.ran(1))
    }

    @Test func afterARecordingShorterThanAnHourItStillWaitsForQuiet() async {
        let rig = Rig()
        let rebuild = rig.rebuild()
        rig.setBusy(true)
        rebuild.schedule(rig.run)
        #expect(await rig.asleep())
        rig.clock.advance(by: .seconds(600))
        #expect(await rig.asleep())
        rebuild.touch()
        rig.setBusy(false)
        rig.clock.advance(by: DeferredRebuild.recheck)
        #expect(await rig.asleep())
        #expect(rig.runs == 0)
        rig.clock.advance(by: DeferredRebuild.quiet)
        #expect(await rig.ran(1))
    }

    @Test func afterAnOpenItRunsRightAfterTheFirstReadAndNotBefore() async {
        let rig = Rig()
        let rebuild = rig.rebuild()
        rebuild.scheduleAfterOpen(rig.run)
        for _ in 0..<5 {
            #expect(await rig.asleep())
            rig.clock.advance(by: DeferredRebuild.recheck)
        }
        #expect(await rig.asleep())
        #expect(rig.runs == 0)
        rebuild.touch()
        rig.clock.advance(by: DeferredRebuild.recheck)
        #expect(await rig.ran(1))
    }

    @Test func afterAnOpenADatabaseNobodyReadsIsRebuiltOnceItIsQuiet() async {
        let rig = Rig()
        let rebuild = rig.rebuild()
        rebuild.scheduleAfterOpen(rig.run)
        #expect(await rig.asleep())
        rig.clock.advance(by: DeferredRebuild.quiet)
        #expect(await rig.ran(1))
    }

    @Test func afterAnOpenARecordingStillComesFirst() async {
        let rig = Rig()
        let rebuild = rig.rebuild()
        rig.setBusy(true)
        rebuild.scheduleAfterOpen(rig.run)
        #expect(await rig.asleep())
        rebuild.touch()
        rig.clock.advance(by: DeferredRebuild.recheck)
        #expect(await rig.asleep())
        #expect(rig.runs == 0)
        rig.setBusy(false)
        rig.clock.advance(by: DeferredRebuild.recheck)
        #expect(await rig.ran(1))
    }

    @Test func aCancelledRebuildDoesNotRun() async {
        let rig = Rig()
        let rebuild = rig.rebuild()
        rebuild.schedule(rig.run)
        #expect(await rig.asleep())
        rebuild.cancel()
        #expect(!rebuild.isWaiting)
        #expect(await pollUntil("the wait is dropped") { rig.clock.sleeperCount == 0 })
        rig.clock.advance(by: DeferredRebuild.longest)
        #expect(rig.runs == 0)
    }

    @Test func aDeleteThatComesWhileItRunsGetsItsOwnRebuild() async {
        let rig = Rig()
        let rebuild = rig.rebuild()
        let count = rig.run
        rebuild.schedule {
            if rig.runs == 0 {
                // As a delete does: it reads and writes the database, then asks.
                rebuild.touch()
                rebuild.schedule(count)
            }
            return count()
        }
        #expect(await rig.asleep())
        rig.clock.advance(by: DeferredRebuild.quiet)
        #expect(await rig.ran(1))
        #expect(await rig.asleep())
        rig.clock.advance(by: DeferredRebuild.quiet)
        #expect(await rig.ran(2))
        #expect(await pollUntil("nothing left") { !rebuild.isWaiting })
    }

    @Test func aFailureIsReportedByItsCode() async {
        let rig = Rig()
        let rebuild = rig.rebuild()
        rebuild.schedule { 11 }
        #expect(await rig.asleep())
        rig.clock.advance(by: DeferredRebuild.quiet)
        #expect(await pollUntil("reported") { rig.reported == [11] })
    }
}
