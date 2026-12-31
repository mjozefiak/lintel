import AppKit
import Testing

@testable import LintelApp

/// The system's sleep, lock and user-switch notifications as one "can the user see the session", over plain
/// notification centres: nothing sleeps or locks.
@MainActor
@Suite struct SessionPresenceMonitorTests {
    @MainActor private final class Fixture {
        let workspace = NotificationCenter()
        let distributed = NotificationCenter()
        var lockRead = false
        private(set) var reports: [Bool] = []
        private(set) var monitor: SessionPresenceMonitor!

        init(lockedAtStart: Bool = false) {
            lockRead = lockedAtStart
            monitor = SessionPresenceMonitor(
                workspace: workspace, distributed: distributed, readsLock: { [unowned self] in lockRead })
            _ = monitor.observe { [unowned self] in reports.append($0) }
        }

        func post(_ name: Notification.Name) { workspace.post(name: name, object: nil) }
        func lock() { distributed.post(name: SessionPresenceMonitor.lockedName, object: nil) }
        func unlock() { distributed.post(name: SessionPresenceMonitor.unlockedName, object: nil) }
    }

    @Test func sleepIsReportedBeforeThePostReturnsAndWakeUndoesIt() {
        let fixture = Fixture()
        fixture.post(NSWorkspace.willSleepNotification)
        #expect(fixture.reports == [true])
        #expect(fixture.monitor.isAway)
        fixture.post(NSWorkspace.didWakeNotification)
        #expect(fixture.reports == [true, false])
        #expect(!fixture.monitor.isAway)
    }

    @Test func aWakeWithALockedScreenIsNotTheUserBack() {
        let fixture = Fixture()
        fixture.post(NSWorkspace.willSleepNotification)
        fixture.lockRead = true
        fixture.post(NSWorkspace.didWakeNotification)
        #expect(fixture.reports == [true])
        fixture.unlock()
        #expect(fixture.reports == [true, false])
    }

    @Test func theLockAndTheUserSwitchAreReportedAndMerged() {
        let fixture = Fixture()
        fixture.lock()
        fixture.post(NSWorkspace.willSleepNotification)
        fixture.post(NSWorkspace.sessionDidResignActiveNotification)
        #expect(fixture.reports == [true])
        fixture.post(NSWorkspace.didWakeNotification)
        fixture.post(NSWorkspace.sessionDidBecomeActiveNotification)
        fixture.unlock()
        #expect(fixture.reports == [true, false])
        fixture.post(NSWorkspace.sessionDidResignActiveNotification)
        fixture.post(NSWorkspace.sessionDidBecomeActiveNotification)
        #expect(fixture.reports == [true, false, true, false])
    }

    @Test func anUnlockIsAlsoAWake() {
        let fixture = Fixture()
        fixture.post(NSWorkspace.willSleepNotification)
        fixture.unlock()
        #expect(fixture.reports == [true, false])
    }

    @Test func aScreenAlreadyLockedAtTheStartIsAwayWithoutAReport() {
        let fixture = Fixture(lockedAtStart: true)
        #expect(fixture.monitor.isAway)
        #expect(fixture.reports.isEmpty)
        fixture.unlock()
        #expect(fixture.reports == [false])
    }

    @Test func aCancelledObservationHearsNothing() {
        let fixture = Fixture()
        var heard = 0
        let observation = fixture.monitor.observe { _ in heard += 1 }
        fixture.lock()
        observation.cancel()
        observation.cancel()
        fixture.unlock()
        #expect(heard == 1)
        #expect(fixture.reports == [true, false])
    }
}
