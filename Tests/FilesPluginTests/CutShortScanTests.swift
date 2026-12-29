import CoreServices
import Foundation
import LintelTestSupport
import Testing

@testable import FilesPlugin

/// A controller cancelled while it scans, over two roots and scripted streams.
@MainActor
@Suite("A scan cut short", .serialized, .timeLimit(.minutes(2)))
struct CutShortScanTests {
    /// The batches of events that make the index scan folders of both roots, `one` first.
    enum Request: CaseIterable {
        case droppedEvents
        case mustScanAboveTheRoots
        case mustScanTwoFolders
    }

    let directory: TemporaryDirectory
    let clock = TestClock()
    var roots: [String] { [directory.sub("one"), directory.sub("two")] }
    var storage: URL { directory.url.appending(path: "storage", directoryHint: .isDirectory) }

    init() throws {
        directory = try TemporaryDirectory()
        try directory.make(["one/folder/alpha.txt", "two/inner/deep.txt", "storage/"])
    }

    /// A controller that publishes after every batch of a scan, so `onApplied` runs while the scan does.
    private func run(_ streams: ScriptedStreams, onApplied: @escaping @Sendable () -> Void = {}) -> ControllerRun {
        ControllerRun(
            root: roots[0], storage: storage,
            configure: { configuration in
                let home = directory.url.path
                configuration.plan = RootPlanner.plan(
                    configuredRoots: roots, home: home, fullDiskAccess: true, addedProtected: [],
                    includesICloudDrive: false,
                    rules: IgnoreRules.make(home: home, userExclusions: [], includesHidden: false))
                configuration.publishInterval = .zero
                configuration.clock = clock
                configuration.makeStream = { _, sinceWhen, _ in streams.make(sinceWhen: sinceWhen) }
            },
            onApplied: onApplied)
    }

    private func events(_ request: Request) -> [FileEvent] {
        func mustScan(_ path: String) -> FileEvent {
            FileEvent(path: path, flags: UInt32(kFSEventStreamEventFlagMustScanSubDirs), id: 2000)
        }
        switch request {
        case .droppedEvents:
            return [FileEvent(path: roots[0], flags: UInt32(kFSEventStreamEventFlagUserDropped), id: 2000)]
        case .mustScanAboveTheRoots:
            return [mustScan("/")]
        case .mustScanTwoFolders:
            return [mustScan(roots[0] + "/folder"), mustScan(roots[1] + "/inner")]
        }
    }

    @Test(arguments: Request.allCases)
    func theNextStartScansEveryRoot(_ request: Request) async throws {
        let cancels = Latch()
        let streams = ScriptedStreams()
        let first = run(streams) {
            if cancels.isOpen { withUnsafeCurrentTask { $0?.cancel() } }
        }
        #expect(await first.ready())
        cancels.open()
        streams[0].send(events(request))
        #expect(await streams[0].stopped.wait())
        await first.stop()
        #expect(try IndexSnapshot.load(from: storage).complete == false)

        let second = run(ScriptedStreams())
        #expect(await second.ready())
        #expect(second.controller.fullScanCount == 1)
        #expect(second.contains("deep.txt"))
        await second.stop()
        #expect(try IndexSnapshot.load(from: storage).complete)
    }

    @Test func aStopAfterAScanEndedKeepsTheSnapshotComplete() async throws {
        let streams = ScriptedStreams()
        let first = run(streams)
        #expect(await first.ready())
        try directory.make(["one/found-by-scan.txt"])
        streams[0].send(events(.droppedEvents))
        #expect(await first.eventuallyIndexed { first.contains("found-by-scan.txt") })
        // The scan publishes before its batch is over; a later batch shows that it is.
        try directory.make(["one/next.txt"])
        streams[0].send([
            FileEvent(path: roots[0] + "/next.txt", flags: UInt32(kFSEventStreamEventFlagItemCreated), id: 2001)
        ])
        #expect(await first.eventuallyIndexed { first.contains("next.txt") })
        await first.stop()
        #expect(try IndexSnapshot.load(from: storage).complete)

        let second = run(ScriptedStreams())
        #expect(await second.ready())
        #expect(second.controller.fullScanCount == 0)
        await second.stop()
    }
}
