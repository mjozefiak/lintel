import CoreServices
import Foundation
import LintelTestSupport
import Synchronization
import Testing

@testable import FilesPlugin

/// An event stream the test writes to.
final class ScriptedStream: FileEventStream {
    let sinceWhen: UInt64?
    private let starts: Bool
    private let buffer = Mutex<(events: [FileEvent], overflowed: Bool)>(([], false))
    private let continuation: AsyncStream<Void>.Continuation
    let wakeups: AsyncStream<Void>
    let stopped = Latch()

    init(sinceWhen: UInt64?, starts: Bool) {
        self.sinceWhen = sinceWhen
        self.starts = starts
        (wakeups, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    func start() -> Bool { starts }

    func stop() {
        continuation.finish()
        stopped.open()
    }

    func drain() -> (events: [FileEvent], overflowed: Bool) {
        buffer.withLock { buffer in
            defer { buffer = ([], false) }
            return buffer
        }
    }

    func send(_ events: [FileEvent]) {
        buffer.withLock { $0.events.append(contentsOf: events) }
        continuation.yield()
    }

    /// As `FileEventWatcher` after its buffer overflowed: the events are gone.
    func overflow() {
        buffer.withLock { $0.overflowed = true }
        continuation.yield()
    }
}

/// Every stream a controller made, in order: the live one first, then those of the second read.
final class ScriptedStreams: Sendable {
    private let made = Mutex<[ScriptedStream]>([])
    private let refused: Set<Int>
    let count = CountLatch()

    init(refusing refused: Set<Int> = []) {
        self.refused = refused
    }

    func make(sinceWhen: UInt64?) -> ScriptedStream {
        let stream = made.withLock { made in
            let stream = ScriptedStream(sinceWhen: sinceWhen, starts: !refused.contains(made.count))
            made.append(stream)
            return stream
        }
        count.increment()
        return stream
    }

    subscript(_ index: Int) -> ScriptedStream { made.withLock { $0[index] } }
}

/// The second read of the history after a start from a snapshot: scripted streams and a manual clock.
@MainActor
@Suite("Second read of the history", .serialized, .timeLimit(.minutes(5)))
struct SecondReadTests {
    /// The event id of the snapshot every test starts from.
    static let snapshotID: UInt64 = 1000

    let directory: TemporaryDirectory
    let clock = TestClock()
    var root: String { directory.sub("root") }
    var storage: URL { directory.url.appending(path: "storage", directoryHint: .isDirectory) }

    init() throws {
        directory = try TemporaryDirectory()
        try directory.make(["root/alpha.txt", "root/folder/beta.txt", "root/other/gamma.txt", "storage/"])
    }

    // `onApplied` comes first: a trailing closure of `run` is it.
    private func run(
        _ streams: ScriptedStreams, onApplied: @escaping @Sendable () -> Void = {},
        secondStreamStarted: @escaping @Sendable () async -> Void = {}
    ) -> ControllerRun {
        ControllerRun(
            root: root, storage: storage,
            configure: { configuration in
                configuration.clock = clock
                configuration.secondStreamStarted = secondStreamStarted
                configuration.makeStream = { _, sinceWhen, _ in streams.make(sinceWhen: sinceWhen) }
            },
            onApplied: onApplied)
    }

    /// Scans once and leaves a complete snapshot at `snapshotID`.
    private func saveSnapshot() async throws {
        let first = run(ScriptedStreams())
        #expect(await first.ready())
        await first.stop()
        var snapshot = try IndexSnapshot.load(from: storage)
        snapshot.lastEventID = Self.snapshotID
        try snapshot.save(in: storage)
    }

    private func savedID() throws -> UInt64 {
        try IndexSnapshot.load(from: storage).lastEventID
    }

    private func created(_ path: String, id: UInt64) -> FileEvent {
        FileEvent(path: root + "/" + path, flags: UInt32(kFSEventStreamEventFlagItemCreated), id: id)
    }

    private func mustScan(_ path: String, id: UInt64) -> FileEvent {
        FileEvent(path: root + "/" + path, flags: UInt32(kFSEventStreamEventFlagMustScanSubDirs), id: id)
    }

    private func historyDone(id: UInt64) -> FileEvent {
        FileEvent(path: "", flags: UInt32(kFSEventStreamEventFlagHistoryDone), id: id)
    }

    /// Moves the clock past the wait and returns the stream number `index`.
    private func openSecondRead(_ streams: ScriptedStreams, number index: Int = 1) async -> ScriptedStream? {
        guard await clock.waitForSleepers(1) else { return nil }
        clock.advance(by: .seconds(60))
        guard await streams.count.wait(atLeast: index + 1) else { return nil }
        return streams[index]
    }

    @Test func anEventOfTheSecondReadReachesSearch() async throws {
        try await saveSnapshot()
        try directory.make(["root/folder/late.txt"])
        let streams = ScriptedStreams()
        let run = run(streams)
        #expect(await run.ready())
        #expect(streams[0].sinceWhen == Self.snapshotID)
        streams[0].send([historyDone(id: 1100)])
        #expect(await clock.waitForSleepers(1))
        clock.advance(by: .seconds(59))
        #expect(clock.sleeperCount == 1, "the history is not read again before the wait is over")
        #expect(!run.contains("late.txt"))

        clock.advance(by: .seconds(1))
        #expect(await streams.count.wait(atLeast: 2))
        #expect(streams[1].sinceWhen == Self.snapshotID)
        streams[1].send([created("folder/late.txt", id: 1001), historyDone(id: 1100)])
        #expect(await run.eventuallyIndexed { run.contains("late.txt") })
        #expect(await streams[1].stopped.wait())
        #expect(run.controller.fullScanCount == 0)
        await run.stop()
    }

    @Test func theSavedIDStaysAtTheSnapshotsUntilHistoryDone() async throws {
        try await saveSnapshot()
        let streams = ScriptedStreams()
        let run = run(streams)
        #expect(await run.ready())
        try directory.make(["root/live.txt"])
        streams[0].send([created("live.txt", id: 2000)])
        #expect(await run.eventuallyIndexed { run.contains("live.txt") })
        await run.controller.save(complete: true)
        #expect(try savedID() == Self.snapshotID)

        let second = try #require(await openSecondRead(streams))
        try directory.make(["root/early.txt"])
        second.send([created("early.txt", id: 1001)])
        #expect(await run.eventuallyIndexed { run.contains("early.txt") })
        await run.controller.save(complete: true)
        #expect(try savedID() == Self.snapshotID)

        second.send([historyDone(id: 1500)])
        #expect(await second.stopped.wait())
        await run.controller.save(complete: true)
        #expect(try savedID() == 2000)
        await run.stop()
    }

    @Test func stoppingDuringTheSecondReadEndsItsStreamAndKeepsTheSnapshotsID() async throws {
        try await saveSnapshot()
        let streams = ScriptedStreams()
        let run = run(streams)
        #expect(await run.ready())
        try directory.make(["root/live.txt"])
        streams[0].send([created("live.txt", id: 2000)])
        #expect(await run.eventuallyIndexed { run.contains("live.txt") })
        let second = try #require(await openSecondRead(streams))

        await run.stop()

        #expect(second.stopped.isOpen)
        #expect(streams[0].stopped.isOpen)
        #expect(try savedID() == Self.snapshotID)
        #expect(try IndexSnapshot.load(from: storage).store.locate(directory.sub("root/live.txt")).node != nil)
    }

    /// The controller's task is cancelled while it applies the batch that holds `HistoryDone`.
    @Test func cancellationWhileTheSecondReadIsAppliedKeepsTheSnapshotsID() async throws {
        try await saveSnapshot()
        let cancels = Latch()
        let streams = ScriptedStreams()
        let run = run(streams) {
            if cancels.isOpen { withUnsafeCurrentTask { $0?.cancel() } }
        }
        #expect(await run.ready())
        let second = try #require(await openSecondRead(streams))
        try directory.make(["root/late.txt"])
        cancels.open()
        second.send([created("late.txt", id: 1001), historyDone(id: 1500)])
        #expect(await second.stopped.wait())
        await run.stop()
        #expect(try savedID() == Self.snapshotID)
    }

    @Test func stoppingBeforeTheSecondReadOpensNoStream() async throws {
        try await saveSnapshot()
        let streams = ScriptedStreams()
        let run = run(streams)
        #expect(await run.ready())
        #expect(await clock.waitForSleepers(1))
        await run.stop()
        #expect(clock.sleeperCount == 0)
        #expect(streams.count.count == 1)
    }

    @Test func aStreamThatDoesNotStartIsTriedOnceMore() async throws {
        try await saveSnapshot()
        let streams = ScriptedStreams(refusing: [1])
        let run = run(streams)
        #expect(await run.ready())
        let first = try #require(await openSecondRead(streams))
        #expect(await first.stopped.wait())
        let again = try #require(await openSecondRead(streams, number: 2))
        #expect(again.sinceWhen == Self.snapshotID)
        try directory.make(["root/late.txt"])
        again.send([created("late.txt", id: 1001), historyDone(id: 1500)])
        #expect(await again.stopped.wait())
        #expect(run.contains("late.txt"))
        await run.stop()
        #expect(try savedID() == 1500)
    }

    @Test func twoStreamsThatDoNotStartLeaveTheSnapshotsID() async throws {
        try await saveSnapshot()
        let streams = ScriptedStreams(refusing: [1, 2])
        let run = run(streams)
        #expect(await run.ready())
        let first = try #require(await openSecondRead(streams))
        #expect(await first.stopped.wait())
        let again = try #require(await openSecondRead(streams, number: 2))
        #expect(await again.stopped.wait())
        try directory.make(["root/live.txt"])
        streams[0].send([created("live.txt", id: 2000)])
        #expect(await run.eventuallyIndexed { run.contains("live.txt") })
        await run.stop()
        #expect(streams.count.count == 3)
        #expect(try savedID() == Self.snapshotID)
    }

    @Test func anEventSeenByBothStreamsLeavesOneEntry() async throws {
        try await saveSnapshot()
        let streams = ScriptedStreams()
        let run = run(streams)
        #expect(await run.ready())
        let before = run.index.snapshot.liveCount
        try directory.make(["root/folder/twice.txt"])
        streams[0].send([created("folder/twice.txt", id: 1001)])
        #expect(await run.eventuallyIndexed { run.contains("twice.txt") })
        let second = try #require(await openSecondRead(streams))
        second.send([created("folder/twice.txt", id: 1001), historyDone(id: 1100)])
        #expect(await second.stopped.wait())
        #expect(run.index.snapshot.liveCount == before + 1)
        #expect(run.controller.fullScanCount == 0)
        await run.stop()
    }

    /// The second read leaves out a scan the live stream asked for, and keeps one only it reports.
    @Test func aScanTheLiveStreamAskedForIsNotRepeated() async throws {
        try await saveSnapshot()
        let streams = ScriptedStreams()
        let run = run(streams)
        #expect(await run.ready())
        try directory.make(["root/folder/first.txt"])
        streams[0].send([mustScan("folder", id: 1001)])
        #expect(await run.eventuallyIndexed { run.contains("first.txt") })

        let second = try #require(await openSecondRead(streams))
        // No event reports these two files: only a scan of their folder finds them.
        try directory.make(["root/folder/unreported.txt", "root/other/unreported-too.txt"])
        second.send([mustScan("folder", id: 1001), mustScan("other", id: 1002), historyDone(id: 1100)])
        #expect(await second.stopped.wait())
        #expect(run.contains("unreported-too.txt"))
        #expect(!run.contains("unreported.txt"))
        await run.stop()
    }

    @Test func afterAFullScanTheHistoryIsNotReadAgain() async throws {
        try await saveSnapshot()
        let streams = ScriptedStreams()
        let run = run(streams)
        #expect(await run.ready())
        #expect(await clock.waitForSleepers(1))
        try directory.make(["root/found-by-scan.txt"])
        streams[0].send([FileEvent(path: root, flags: UInt32(kFSEventStreamEventFlagUserDropped), id: 2000)])
        #expect(await run.eventuallyIndexed { run.contains("found-by-scan.txt") })
        // The scan publishes before its batch is over; a later batch shows that it is.
        try directory.make(["root/next.txt"])
        streams[0].send([created("next.txt", id: 2001)])
        #expect(await run.eventuallyIndexed { run.contains("next.txt") })
        clock.advance(by: .seconds(60))
        await run.stop()
        #expect(run.controller.fullScanCount == 1)
        #expect(streams.count.count == 1)
        #expect(try savedID() == 2001)
    }

    @Test func aSecondReadThatOverflowsIsTriedOnceMoreWithoutAScan() async throws {
        try await saveSnapshot()
        let streams = ScriptedStreams()
        let run = run(streams)
        #expect(await run.ready())
        let second = try #require(await openSecondRead(streams))
        second.overflow()
        #expect(await second.stopped.wait())
        let again = try #require(await openSecondRead(streams, number: 2))
        #expect(again.sinceWhen == Self.snapshotID)
        again.send([historyDone(id: 1500)])
        #expect(await again.stopped.wait())
        await run.stop()
        #expect(run.controller.fullScanCount == 0)
        #expect(try savedID() == 1500)
    }

    /// Both attempts report dropped events, the second one together with `HistoryDone`.
    @Test func droppedEventsInTheSecondReadKeepTheSnapshotsIDWithoutAScan() async throws {
        try await saveSnapshot()
        let streams = ScriptedStreams()
        let run = run(streams)
        #expect(await run.ready())
        let dropped = FileEvent(path: root, flags: UInt32(kFSEventStreamEventFlagUserDropped), id: 1200)
        let second = try #require(await openSecondRead(streams))
        try directory.make(["root/folder/reported.txt"])
        second.send([created("folder/reported.txt", id: 1001), dropped])
        #expect(await second.stopped.wait())
        let again = try #require(await openSecondRead(streams, number: 2))
        again.send([dropped, historyDone(id: 1500)])
        #expect(await again.stopped.wait())
        await run.stop()
        #expect(run.contains("reported.txt"))
        #expect(run.controller.fullScanCount == 0)
        #expect(streams.count.count == 3)
        #expect(try savedID() == Self.snapshotID)
    }

    @Test func aFullScanOfTheLiveStreamEndsTheSecondRead() async throws {
        try await saveSnapshot()
        let streams = ScriptedStreams()
        let run = run(streams)
        #expect(await run.ready())
        let second = try #require(await openSecondRead(streams))
        streams[0].overflow()
        #expect(await second.stopped.wait())
        #expect(run.controller.fullScanCount == 1)
        try directory.make(["root/next.txt"])
        streams[0].send([created("next.txt", id: 2001)])
        #expect(await run.eventuallyIndexed { run.contains("next.txt") })
        await run.stop()
        #expect(try savedID() == 2001)
    }

    /// A full scan ends the read after the second stream started and before it is kept.
    @Test func aSecondStreamStartedAsTheReadEndsIsStopped() async throws {
        try await saveSnapshot()
        let started = Latch()
        let resume = Latch()
        let streams = ScriptedStreams()
        let run = run(
            streams,
            secondStreamStarted: {
                started.open()
                _ = await resume.wait()
            })
        #expect(await run.ready())
        let second = try #require(await openSecondRead(streams))
        #expect(await started.wait())
        try directory.make(["root/found-by-scan.txt"])
        streams[0].overflow()
        #expect(await run.eventuallyIndexed { run.contains("found-by-scan.txt") })
        // The scan publishes before its batch is over; a later batch shows that it is.
        try directory.make(["root/next.txt"])
        streams[0].send([created("next.txt", id: 2001)])
        #expect(await run.eventuallyIndexed { run.contains("next.txt") })

        resume.open()
        #expect(await second.stopped.wait())
        await run.stop()
        #expect(streams.count.count == 2)
    }

    @Test func aStartWithAFullScanReadsNoHistoryAgain() async throws {
        let streams = ScriptedStreams()
        let run = run(streams)
        #expect(await run.ready())
        await run.stop()
        #expect(clock.sleepCalls == 0)
        #expect(streams.count.count == 1)
    }
}
