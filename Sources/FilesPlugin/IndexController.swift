import Foundation
import LintelCore
import Synchronization
import os

/// What the index is doing, for the panel's progress bar and the settings pane.
struct IndexStatus: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        /// Not started: the Full Disk Access step has not been seen yet, or the plugin is off.
        case waiting
        /// Reading the saved snapshot.
        case loading
        /// A full scan is running; results grow as it goes.
        case scanning
        /// Up to date and following FSEvents.
        case ready
    }

    var phase: Phase
    var count: Int

    static let waiting = IndexStatus(phase: .waiting, count: 0)
}

/// Runs the index (spec steps 3.4 and 3.5): loads the snapshot or scans, then follows FSEvents and saves
/// the snapshot. All work happens in `run()`, one job after another, so a rescan and an event batch never
/// interleave; events that arrive during a scan wait in the watcher's buffer and are applied afterwards
/// (reconciling is idempotent, so applying a change the scan already saw is harmless).
///
/// After a start from a complete snapshot the history of events since the snapshot's id is read twice: by the
/// live stream at once, and by a second stream `secondReadDelay` later, up to `HistoryDone`. Until that
/// second read ends, saves carry the snapshot's id, so the next start reads the same history again. Dropped
/// events of the second stream cause no scan: its read has not ended then. Another scan its history asks
/// for, and the live stream did not, is carried out, so a request for `/` still scans every root.
///
/// Once a cancellation cut a scan short, every save is partial, so the next start scans every root.
final class IndexController: Sendable {
    /// Paths to watch, the event id to replay from (`nil`: since now) and the latency.
    typealias MakeStream = @Sendable ([String], UInt64?, TimeInterval) -> any FileEventStream

    struct Configuration: Sendable {
        var plan: IndexPlan
        /// `Plugins/files/`.
        var storageDirectory: URL
        var workerCount = max(2, ProcessInfo.processInfo.activeProcessorCount)
        /// The snapshot is saved this often while there are unsaved changes.
        var saveInterval: Duration = .seconds(600)
        /// During a full scan, a partial snapshot is saved every this many entries.
        var partialSaveEvery = 100_000
        /// During a full scan, searches see new entries this often.
        var publishInterval: Duration = .milliseconds(400)
        var eventLatency: TimeInterval = 0.5
        /// How long after a start from a snapshot its history is read again; also the wait before the one
        /// further attempt when that stream does not start or reports dropped events.
        var secondReadDelay: Duration = .seconds(60)
        var clock: any Clock<Duration> = ContinuousClock()
        /// Runs between the start of the second read's stream and the moment it is kept (tests).
        var secondStreamStarted: @Sendable () async -> Void = {}
        /// Makes the streams of events: the live one and the one of the second read.
        var makeStream: MakeStream = { FileEventWatcher(paths: $0, sinceWhen: $1, latency: $2) }
    }

    private struct Progress {
        var lastEventID: UInt64 = 0
        var dirty = false
        var fullScans = 0
        /// The loaded snapshot's event id while the second read of its history has not ended: saves carry
        /// this id instead of `lastEventID`.
        var heldEventID: UInt64?
        /// The stream of the second read, once it started.
        var secondStream: (any FileEventStream)?
        /// During a full scan: the entry count of the next partial save.
        var nextPartialSave: Int?
        /// A cancellation cut a scan short: the index may miss entries.
        var scanCutShort = false
    }

    let index: FileIndex
    let configuration: Configuration
    private let onStatus: @Sendable (IndexStatus) -> Void
    private let onChange: @Sendable () -> Void
    private let logger: Logger
    private let progress = Mutex(Progress())
    private let signposter = OSSignposter(subsystem: "com.lintelapp", category: "files")
    /// Canonical root paths as FSEvents reports them, mapped to the roots (`RescanPlanner.aliases`).
    private let rootAliases: [String: String]

    init(
        index: FileIndex,
        configuration: Configuration,
        logger: Logger,
        onStatus: @escaping @Sendable (IndexStatus) -> Void,
        onChange: @escaping @Sendable () -> Void
    ) {
        self.index = index
        self.configuration = configuration
        self.logger = logger
        self.onStatus = onStatus
        self.onChange = onChange
        rootAliases = RescanPlanner.aliases(of: configuration.plan.roots)
    }

    /// How many full scans ran (tests: a valid snapshot must not cause one).
    var fullScanCount: Int { progress.withLock { $0.fullScans } }

    private var plan: IndexPlan { configuration.plan }
    private var scanner: BulkScanner {
        BulkScanner(rules: plan.rules, workerCount: configuration.workerCount)
    }

    // MARK: Run

    /// Loads or scans, then follows changes until the task is cancelled. Saves on the way out.
    func run() async {
        onStatus(IndexStatus(phase: .loading, count: index.snapshot.liveCount))
        let loaded = await load()
        let watcher = configuration.makeStream(plan.roots, loaded.replayFrom, configuration.eventLatency)
        let startID = FileEventWatcher.currentEventID
        if !watcher.start() {
            logger.error("FSEvents refused to watch the index roots")
        }
        defer { watcher.stop() }

        if loaded.needsFullScan {
            await fullScan()
            guard !Task.isCancelled else { return }
            progress.withLock { $0.lastEventID = max($0.lastEventID, startID) }
            await save(complete: true)
        }
        onStatus(IndexStatus(phase: .ready, count: await index.count))

        let (wakeups, wake) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        // Events buffered during the scan are handled right away.
        wake.yield()
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for await _ in watcher.wakeups { wake.yield() }
            }
            if let since = loaded.replayFrom {
                group.addTask {
                    await self.openSecondStream(since: since) { wake.yield() }
                }
            }
            group.addTask { [configuration] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: configuration.saveInterval)
                    wake.yield()
                }
            }
            var lastSave = ContinuousClock.now
            // The live stream's events that asked for a scan, so the second read does not ask for it again.
            var scansAskedFor: Set<FileEvent> = []
            for await _ in wakeups {
                let live = watcher.drain()
                if isHoldingEventID {
                    scansAskedFor.formUnion(live.events.filter(\.asksForAScan))
                }
                await handle(live)
                await applySecondRead(skipping: scansAskedFor)
                if progress.withLock({ $0.dirty }), ContinuousClock.now - lastSave >= configuration.saveInterval {
                    await save(complete: true)
                    lastSave = .now
                }
            }
            group.cancelAll()
        }
        if progress.withLock({ $0.dirty }) {
            await save(complete: true)
        }
    }

    // MARK: Second read

    private var isHoldingEventID: Bool { progress.withLock { $0.heldEventID != nil } }

    /// Waits, then opens a stream over the history since `since` and hands it to the run loop, which applies
    /// its events between the live ones. Tries once more when the stream does not start, or when the run
    /// loop stops it because it reports dropped events. No stream is left running when this task ends.
    private func openSecondStream(since: UInt64, wake: @Sendable () -> Void) async {
        for _ in 0..<2 {
            do {
                try await configuration.clock.sleep(for: configuration.secondReadDelay)
            } catch {
                return
            }
            // Nothing is left to read after a full scan.
            guard isHoldingEventID else { return }
            let stream = configuration.makeStream(plan.roots, since, configuration.eventLatency)
            guard stream.start() else {
                stream.stop()
                continue
            }
            await configuration.secondStreamStarted()
            // A full scan may have ended the read meanwhile: nothing would drain or stop the stream then.
            let kept = progress.withLock { progress -> Bool in
                guard progress.heldEventID != nil else { return false }
                progress.secondStream = stream
                return true
            }
            guard kept else {
                stream.stop()
                return
            }
            // Ends when the run loop stops the stream, or with this task.
            for await _ in stream.wakeups { wake() }
            stream.stop()
            guard !Task.isCancelled, isHoldingEventID else { return }
        }
        logger.error("The history could not be read again; the saved event id stays")
    }

    /// Applies what the second stream has so far. The read ends, and the saved id moves on, once it reached
    /// `HistoryDone` or every root was scanned again. A stream that reports dropped events is stopped instead.
    private func applySecondRead(skipping: Set<FileEvent>) async {
        guard isHoldingEventID else { return }
        let stream = progress.withLock { $0.secondStream }
        var reachedPresent = false
        // After a full scan there is nothing left to read.
        if let stream, fullScanCount == 0 {
            var drained = stream.drain()
            reachedPresent = drained.events.contains { $0.has(kFSEventStreamEventFlagHistoryDone) }
            let dropped = drained.overflowed || drained.events.contains(where: \.reportsDroppedEvents)
            drained.events.removeAll { $0.reportsDroppedEvents || skipping.contains($0) }
            await handle((drained.events, overflowed: false))
            if dropped {
                logger.notice("The second read of the history reports dropped events")
                progress.withLock { $0.secondStream = nil }
                stream.stop()
                return
            }
        }
        // A cancelled run may have applied only part of the events.
        guard !Task.isCancelled, reachedPresent || fullScanCount > 0 else { return }
        // The stream kept by now, which may have arrived after `stream` was read above.
        let last = progress.withLock { progress -> (any FileEventStream)? in
            defer { progress.secondStream = nil }
            progress.heldEventID = nil
            return progress.secondStream
        }
        last?.stop()
    }

    // MARK: Loading

    private struct Loaded {
        var needsFullScan: Bool
        /// The event id to replay FSEvents from, or `nil` for "since now".
        var replayFrom: UInt64?
    }

    /// Restores the snapshot when it matches the plan and the volumes. A partial snapshot is restored for
    /// immediate results, but a full scan follows. Anything else deletes the file and scans.
    private func load() async -> Loaded {
        let state = signposter.beginInterval("snapshot load")
        defer { signposter.endInterval("snapshot load", state) }
        let snapshot: IndexSnapshot
        do {
            snapshot = try IndexSnapshot.load(from: configuration.storageDirectory)
        } catch {
            if error != .missing {
                logger.notice("Index snapshot unusable (\(String(describing: error), privacy: .public)); rescanning")
                IndexSnapshot.delete(in: configuration.storageDirectory)
            }
            return Loaded(needsFullScan: true, replayFrom: nil)
        }
        guard snapshot.fingerprint == plan.fingerprint, Self.devicesMatch(snapshot.roots, plan: plan) else {
            logger.notice("Index snapshot does not match the roots or volumes; rescanning")
            IndexSnapshot.delete(in: configuration.storageDirectory)
            return Loaded(needsFullScan: true, replayFrom: nil)
        }
        await index.replace(with: snapshot.store)
        onChange()
        guard snapshot.complete else {
            logger.notice("Index snapshot is partial; rescanning")
            return Loaded(needsFullScan: true, replayFrom: nil)
        }
        progress.withLock {
            $0.lastEventID = snapshot.lastEventID
            $0.heldEventID = snapshot.lastEventID
        }
        logger.info("Loaded \(snapshot.store.liveCount, privacy: .public) index entries")
        return Loaded(needsFullScan: false, replayFrom: snapshot.lastEventID)
    }

    /// Every root of the plan that exists has the same FSEvents device UUID as when it was saved.
    static func devicesMatch(_ saved: [IndexSnapshot.Root], plan: IndexPlan) -> Bool {
        let byPath = Dictionary(saved.map { ($0.path, $0.deviceUUID) }, uniquingKeysWith: { first, _ in first })
        for root in plan.roots where BulkScanner.entry(at: root, followsLink: true) != nil {
            guard let uuid = byPath[root], uuid == (FileEventWatcher.deviceUUID(of: root) ?? "") else { return false }
        }
        return true
    }

    // MARK: Scanning

    /// Scans every root from scratch, publishing as it goes and saving a partial snapshot every
    /// `partialSaveEvery` entries.
    private func fullScan() async {
        let state = signposter.beginInterval("full scan")
        defer { signposter.endInterval("full scan", state) }
        progress.withLock { $0.fullScans += 1 }
        let started = ContinuousClock.now
        let roots = await index.setRoots(plan.roots) { path in
            BulkScanner.entry(at: path, followsLink: true).map { ($0.kind, $0.modified) }
        }
        onStatus(IndexStatus(phase: .scanning, count: 0))
        progress.withLock { $0.nextPartialSave = configuration.partialSaveEvery }
        defer { progress.withLock { $0.nextPartialSave = nil } }
        for path in plan.roots {
            guard let node = roots[path] else { continue }
            await scan(node: node, path: path)
            if Task.isCancelled {
                // The roots not reached keep what they held before.
                progress.withLock { $0.scanCutShort = true }
                return
            }
        }
        await index.publish()
        onChange()
        let elapsed = ContinuousClock.now - started
        let count = await index.count
        logger.info(
            "Scanned \(count, privacy: .public) entries in \(elapsed.components.seconds, privacy: .public) s")
    }

    /// Replaces everything below the folder at `node` with a fresh scan of `path`.
    private func scan(node: Int32, path: String) async {
        let token = await index.beginScan(at: node)
        let (batches, sink) = AsyncStream<[ScannedDirectory]>.makeStream()
        let cancelled = Mutex(false)
        let scanner = scanner
        let followsLink = plan.roots.contains(path)
        let worker = Self.runBlocking {
            scanner.scan(path, followsLink: followsLink, isCancelled: { cancelled.withLock { $0 } }) { sink.yield($0) }
            sink.finish()
        }
        await withTaskCancellationHandler {
            var lastPublish = ContinuousClock.now
            for await batch in batches {
                let count = await index.absorb(batch, scan: token)
                if ContinuousClock.now - lastPublish >= configuration.publishInterval {
                    await index.publish()
                    onChange()
                    lastPublish = .now
                    if progress.withLock({ $0.nextPartialSave != nil }) {
                        onStatus(IndexStatus(phase: .scanning, count: count))
                    }
                }
                await savePartialIfDue(count)
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
        await worker.value
        await index.endScan(token)
        // A cancelled task reads no further batches, so the folder may hold only part of its contents.
        if Task.isCancelled {
            progress.withLock { $0.scanCutShort = true }
        }
    }

    /// Runs blocking work (the scanner waits on its worker threads) on a GCD queue, so it never holds a
    /// Swift concurrency thread; awaiting the task suspends until the work ends.
    private static func runBlocking(_ work: @escaping @Sendable () -> Void) -> Task<Void, Never> {
        Task {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                DispatchQueue.global(qos: .utility).async {
                    work()
                    done.resume()
                }
            }
        }
    }

    /// During a full scan, saves an incomplete snapshot each time the count passes the next multiple of
    /// `partialSaveEvery`, so an interrupted first scan still gives results after a restart.
    private func savePartialIfDue(_ count: Int) async {
        let every = configuration.partialSaveEvery
        let due = progress.withLock { progress -> Bool in
            guard let next = progress.nextPartialSave, count >= next else { return false }
            progress.nextPartialSave = (count / every + 1) * every
            return true
        }
        if due {
            await save(complete: false)
        }
    }

    // MARK: Events

    private func handle(_ drained: (events: [FileEvent], overflowed: Bool)) async {
        guard !drained.events.isEmpty || drained.overflowed else { return }
        var plan = RescanPlanner.plan(
            drained.events, roots: self.plan.roots, rules: self.plan.rules, aliases: rootAliases)
        if drained.overflowed {
            plan.everything = true
            plan = RescanPlanner.coalesced(plan, roots: self.plan.roots)
        }
        let state = signposter.beginInterval("apply events")
        defer { signposter.endInterval("apply events", state) }

        if plan.everything {
            logger.notice("FSEvents dropped events; rescanning every root")
            await fullScan()
        } else {
            for root in plan.roots.sorted() {
                await rescan(root)
            }
            for subtree in plan.subtrees.sorted() {
                await rescan(subtree)
            }
            for folder in plan.folders.sorted() {
                await reconcile(folder)
            }
        }
        await index.publish()
        progress.withLock {
            $0.lastEventID = max($0.lastEventID, plan.lastEventID)
            $0.dirty = true
        }
        if !plan.isEmpty {
            onChange()
        }
        onStatus(IndexStatus(phase: .ready, count: await index.count))
    }

    /// Scans a root or subtree again; a root that is gone is removed, a new one is added.
    private func rescan(_ path: String) async {
        if plan.roots.contains(path) {
            let roots = await index.setRoots(plan.roots) { root in
                BulkScanner.entry(at: root, followsLink: true).map { ($0.kind, $0.modified) }
            }
            guard let node = roots[path] else {
                await index.remove(path: path)
                return
            }
            await scan(node: node, path: path)
            return
        }
        let found = await index.locate(path)
        if let node = found.node, found.kind == .directory, BulkScanner.entry(at: path)?.kind == .directory {
            await scan(node: node, path: path)
        } else {
            await reconcile(PathText.parent(path))
        }
    }

    /// Compares one folder with a fresh listing, walking up while the folder itself is missing on disk or
    /// in the index.
    private func reconcile(_ folder: String) async {
        var target = folder
        for _ in 0..<64 {
            let found = await index.locate(target)
            guard found.deepest != nil else { return }
            guard let node = found.node else {
                // Not indexed yet: the deepest indexed ancestor gains the missing folders.
                guard found.deepestKind == .directory else { return }
                target = found.deepestPath
                continue
            }
            guard found.kind == .directory else { return }
            guard let listing = scanner.list(target, followsLink: plan.roots.contains(target)) else {
                // Gone (or unreadable): its parent's listing drops it.
                if BulkScanner.entry(at: target) == nil, found.isRoot == false {
                    target = PathText.parent(target)
                    continue
                }
                return
            }
            for folder in await index.reconcile(node: node, path: target, listing: listing) {
                await scan(node: folder.node, path: folder.path)
            }
            return
        }
    }

    // MARK: Saving

    /// Saves the current index (atomically, mode 0600); partial once a scan was cut short.
    func save(complete: Bool) async {
        let store = await index.currentStore()
        let (lastEventID, cutShort) = progress.withLock { ($0.heldEventID ?? $0.lastEventID, $0.scanCutShort) }
        let complete = complete && !cutShort
        let roots = plan.roots.map {
            IndexSnapshot.Root(path: $0, deviceUUID: FileEventWatcher.deviceUUID(of: $0) ?? "")
        }
        let snapshot = IndexSnapshot(
            complete: complete, lastEventID: lastEventID, fingerprint: plan.fingerprint, roots: roots, store: store)
        let directory = configuration.storageDirectory
        let logger = logger
        let state = signposter.beginInterval("snapshot save")
        await Task.detached(priority: .utility) {
            do {
                try snapshot.save(in: directory)
            } catch {
                logger.error("Cannot save the index snapshot: \(String(describing: error), privacy: .public)")
            }
        }.value
        signposter.endInterval("snapshot save", state)
        if complete {
            progress.withLock { $0.dirty = false }
        }
    }
}

extension FileIndex {
    struct Location: Sendable {
        var node: Int32?
        var kind: EntryKind?
        var isRoot: Bool
        var deepest: Int32?
        var deepestPath: String
        var deepestKind: EntryKind?
    }

    /// Where a path is in the live index (not only the published snapshot).
    func locate(_ path: String) -> Location {
        let store = current
        let found = store.locate(path)
        let isRoot = found.node.map { store.flags[Int($0)].contains(.root) } ?? false
        return Location(
            node: found.node,
            kind: found.node.map(store.kind),
            isRoot: isRoot,
            deepest: found.deepest,
            deepestPath: found.deepest.map(store.path) ?? "",
            deepestKind: found.deepest.map(store.kind)
        )
    }
}
