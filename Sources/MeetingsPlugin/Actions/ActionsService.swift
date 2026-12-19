import Foundation
import LintelKit
import LintelProviders
import Synchronization
import os

/// Where the detection of each meeting stands, by its uuid, for readers on any thread: `ActionSource` answers it
/// while a view is drawn. Written by `ActionsService`; a meeting that is not in it was never looked at.
final class ActionsBoard: Sendable {
    private let state = Mutex<[String: ActionDetectionStatus]>([:])

    func status(of uuid: String) -> ActionDetectionStatus { state.withLock { $0[uuid] ?? .none } }

    func set(_ status: ActionDetectionStatus, for uuid: String) {
        state.withLock { $0[uuid] = status }
    }

    /// What the database says at the start; a status the service has set since stays, `none` too.
    func fill(_ stored: [String: ActionDetectionStatus]) {
        state.withLock { $0.merge(stored) { current, _ in current } }
    }

    func removeAll() { state.withLock { $0 = [:] } }

    var snapshot: [String: ActionDetectionStatus] { state.withLock { $0 } }

    var meetings: Set<String> { state.withLock { Set($0.keys) } }

    func remove(_ uuids: Set<String>) {
        state.withLock { for uuid in uuids { $0[uuid] = nil } }
    }
}

/// Looks for the follow-ups of a meeting once its notes are stored (spec `2026-12-09-post-meeting-actions`,
/// Detection). It owns the queue; one job runs at a time.
///
/// - `notesStored` is the only automatic way in, and a job is queued only while the release gate and
///   `plugins.meetings.actionsEnabled` are on, a detector exists and the writer of the notes is the one chosen now.
///   Notes written on this Mac queue nothing: their writer policy is step 1.6.
/// - Before it starts, a job is checked again against the settings and the meeting's row: live, `ready`, notes
///   current, not detected yet. A job that fails a check is dropped and writes nothing.
/// - `actions_status` goes `none` (a retry: `failed`) → `running` → `ok` / `empty` / `failed`. The job holds a
///   `DetectionClaim` while it runs, and only that claim ends it. A job that is cancelled (the plugin goes off, the app
///   quits, the meeting is deleted, the writer or the switch changes), also while its result waits for the database,
///   puts the earlier status back and stores no action; so does one whose notes are not the ones it read any more.
/// - The queue is in memory: a restart forgets it, and a detection a crash left `running` is settled by
///   `ActionsRecovery`.
///
/// The state lives on the main actor; every database access and the detection run off it. Only counts and closed
/// codes are logged.
@MainActor
final class ActionsService {
    struct Dependencies {
        var library: MeetingsLibrary
        var settings: MeetingsSettings
        /// `nil` in the app until part 2 of step 1.5: nothing is queued without one.
        var detector: (any ActionsDetecting)?
        var isReleased = ActionsReleaseGate.enabled
        var now: @Sendable () -> Date = { Date() }
        var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
        /// How long `shutDown` waits for a job that does not stop.
        var shutdownLimit: Duration = .seconds(5)
        var changed: @Sendable () -> Void = {}
        /// The board changed without a job: a meeting came back from Recently deleted, or one went. Not `changed`, which
        /// also tells the service that the library changed.
        var boardChanged: @Sendable () -> Void = {}
        /// Where a test holds a job; never set in the app.
        var pause: @Sendable (Pause) async -> Void = { _ in }
        var logger = Logger(subsystem: "com.lintelapp", category: "meetings")
    }

    enum Pause: Sendable { case claimFailed }

    private struct Job: Equatable {
        var meetingID: Int64
        var writer: ActionsWriter
        /// The status the meeting must still have when the job starts: `failed` for a retry the user asked for.
        var expected = ActionsStatus.none
    }

    let board = ActionsBoard()

    private let deps: Dependencies
    private var queue: [Job] = []
    private var current: Job?
    private var worker: Task<Void, Never>?
    private var jobTask: Task<Void, Never>?
    private var liveCheck: Task<Void, Never>?
    /// The looks at the library that have not ended (`libraryChanged`), a cancelled one too until it returns.
    private var looks = 0
    /// Asked for while a job of the same meeting runs: its notes were stored again. It starts after the running one and
    /// ends at its first check when that one stored a result.
    private var again: Job?
    /// A Try Again whose turn came while the meeting's notes were being written again: the next notes of that meeting
    /// are looked at as that retry, because the meeting still says `failed` then.
    private var waitingForNotes: [Int64: Job] = [:]
    /// A job whose claim failed because the row says `running`: a job an earlier start left behind still holds it, and
    /// these notes were not its. When that one ends (`requeueBehind`, the only place) the meeting is queued again, once.
    private var behindLateJob: [Int64: Job] = [:]
    /// The meetings whose `process` is under way, across starts: a job an earlier start left behind is still in it.
    /// Only the main actor reads and changes it, so "a job of this meeting runs" has no window.
    private var running: Set<Int64> = []
    /// What the job that just ended read and whether it left a result; for the one that asked for another look.
    private var lastEnd: (meetingID: Int64, notes: NotesIdentity, hasResult: Bool)?
    /// Counts every request in `again`: a look at the notes that began before a newer request is not about it.
    private var againCount = 0
    /// Bumped by `shutDown`: a job that did not stop in time must not touch the state of a later start.
    private var epoch = 0
    private var accepting = false

    init(_ dependencies: Dependencies) {
        deps = dependencies
    }

    var isReleased: Bool { deps.isReleased }
    var isBusy: Bool { current != nil || !queue.isEmpty }
    /// A job runs, also one an earlier start left behind.
    var isRunningAnyJob: Bool { !running.isEmpty }
    var queuedMeetings: [Int64] { queue.map(\.meetingID) }
    /// Meetings whose job waits for something else than its turn: a late job's end, or the notes of a retry.
    var parkedMeetings: [Int64] { Array(behindLateJob.keys) + Array(waitingForNotes.keys) }
    var isLookingAtTheLibrary: Bool { looks > 0 }

    // MARK: Lifecycle

    func start() async {
        accepting = true
        guard deps.isReleased, let store = deps.library.store else { return }
        let epoch = epoch
        let stored = await ActionsIO.statuses(in: store)
        guard epoch == self.epoch else { return }
        board.fill(stored)
    }

    /// Queued jobs are dropped; the running one is cancelled and has put its status back when this returns. One that
    /// does not stop within `shutdownLimit` finds the library closed and writes nothing; `ActionsRecovery` settles it.
    func shutDown() async {
        accepting = false
        epoch += 1
        queue = []
        again = nil
        waitingForNotes = [:]
        behindLateJob = [:]
        liveCheck?.cancel()
        liveCheck = nil
        jobTask?.cancel()
        let worker = worker
        if let worker {
            _ = try? await NotesDeadline.run(limit: deps.shutdownLimit, sleep: deps.sleep) { phase in
                phase(.running)
                await worker.value
            }
        }
        self.worker = nil
        jobTask = nil
        current = nil
        board.removeAll()
    }

    /// The library closes or is erased: the jobs end, later ones are accepted again.
    func cancelJobs() {
        queue = []
        again = nil
        waitingForNotes = [:]
        behindLateJob = [:]
        liveCheck?.cancel()
        liveCheck = nil
        jobTask?.cancel()
        board.removeAll()
    }

    // MARK: Requests

    /// `NotesService` stored the notes of a meeting (`ok` or `partial`, not stale).
    func notesStored(_ meetingID: Int64, origin: StoredNotesOrigin) {
        guard case .provider(let selection) = origin else { return }
        enqueue(Job(meetingID: meetingID, writer: .provider(selection)))
    }

    /// "Try Again" on a failed detection. `false` when it cannot run now: the meeting did not fail, its notes were
    /// written by somebody else than the writer chosen now, or a condition of every job is missing.
    func retry(_ meetingID: Int64) async -> Bool {
        guard let selection = deps.settings.notesProviderSelection, let store = deps.library.store else { return false }
        let job = Job(meetingID: meetingID, writer: .provider(selection), expected: .failed)
        guard mayRun(job),
            await ActionsIO.canStart(job.meetingID, expected: job.expected, writer: job.writer, in: store)
        else { return false }
        return enqueue(job)
    }

    /// The provider choice changed: a running job for the earlier one is stopped (its process gets SIGTERM).
    func selectionChanged() {
        if let current, !mayRun(current) { jobTask?.cancel() }
    }

    /// A meeting may have been deleted or moved to Recently deleted: its jobs end, with or without a running one, and
    /// its entry leaves the board, so nothing says `ready` or `failed` for it any more. The look that began last
    /// replaces an earlier one, so it always sees the latest change; a job queued after it is checked when it starts.
    func libraryChanged() {
        // Not while off: a late job's end is ignored then (`show`), so a board filled now would keep a `finding` that the
        // database no longer says, and `start()` only adds the entries that are missing.
        guard accepting, let store = deps.library.store else { return }
        let ids = Set(
            queue.map(\.meetingID) + [current?.meetingID, again?.meetingID].compactMap { $0 } + parkedMeetings)
        let shown = board.meetings
        liveCheck?.cancel()
        looks += 1
        liveCheck = Task { [weak self] in
            async let liveIDs = ActionsIO.live(ids, in: store)
            async let liveUUIDs = ActionsIO.live(uuids: shown, in: store)
            async let stored = ActionsIO.statuses(in: store)
            let (live, alive, statuses) = await (liveIDs, liveUUIDs, stored)
            self?.looks -= 1
            guard !Task.isCancelled, let self, self.deps.library.store === store else { return }
            let before = board.snapshot
            if let live { drop(ids.subtracting(live)) }
            if let alive { board.remove(shown.subtracting(alive)) }
            // What the database says now, for a meeting that came back from Recently deleted. A status the service
            // has set stays. `boardChanged`, not `changed`: that one calls this method again.
            board.fill(statuses)
            if board.snapshot != before { deps.boardChanged() }
        }
    }

    private func drop(_ gone: Set<Int64>) {
        queue.removeAll { gone.contains($0.meetingID) }
        if let current, gone.contains(current.meetingID) { jobTask?.cancel() }
        if let again, gone.contains(again.meetingID) { self.again = nil }
        for id in gone {
            waitingForNotes[id] = nil
            behindLateJob[id] = nil
        }
    }

    /// What can stop a job without a look at the database.
    private func mayRun(_ job: Job) -> Bool {
        accepting && deps.isReleased && deps.detector != nil && deps.settings.actionsEnabled
            && deps.settings.notesProviderSelection == job.writer.selection
    }

    /// One job per meeting: a newer one takes the place of the one that waits.
    @discardableResult
    private func enqueue(_ job: Job) -> Bool {
        guard mayRun(job) else { return false }
        var job = job
        if let waiting = waitingForNotes.removeValue(forKey: job.meetingID) { job = Self.job(job, after: waiting) }
        if let waiting = behindLateJob.removeValue(forKey: job.meetingID) { job = Self.job(job, after: waiting) }
        if let current, current.meetingID == job.meetingID {
            again = Self.job(job, after: again ?? current)
            againCount += 1
            return true
        }
        if let index = queue.firstIndex(where: { $0.meetingID == job.meetingID }) {
            queue[index] = Self.job(job, after: queue[index])
            return true
        }
        queue.append(job)
        if worker == nil { worker = Task { await self.drain() } }
        return true
    }

    /// The newer job has the writer of the newer notes, and stays the retry the user asked for when either is one: the
    /// meeting says `failed` then, where a job for new notes alone would end by itself.
    private static func job(_ job: Job, after earlier: Job) -> Job {
        var job = job
        if earlier.expected == .failed { job.expected = .failed }
        return job
    }

    // MARK: One job

    private func drain() async {
        let epoch = epoch
        while epoch == self.epoch, !queue.isEmpty {
            let job = queue.removeFirst()
            current = job
            lastEnd = nil
            let task = Task { await self.process(job) }
            jobTask = task
            await task.value
            guard epoch == self.epoch else { return }
            let skipAgain = await readItAlready()
            guard epoch == self.epoch else { return }
            jobTask = nil
            current = nil
            if let next = again {
                again = nil
                if !skipAgain { enqueue(next) }
            }
            deps.changed()
        }
        if epoch == self.epoch { worker = nil }
    }

    /// Notes that were stored again while the job ended with a result had been read by it already (it claimed the
    /// meeting after they were written): nothing new to look at. The answer is read from the database, and a request
    /// that came while it was read is not covered.
    private func readItAlready() async -> Bool {
        let ended = lastEnd
        lastEnd = nil
        guard again != nil, let ended, ended.hasResult, ended.meetingID == current?.meetingID,
            let store = deps.library.store
        else { return false }
        let count = againCount
        let notes = await ActionsIO.notes(of: ended.meetingID, in: store)
        return count == againCount && notes == ended.notes
    }

    private func process(_ job: Job) async {
        guard mayRun(job), deps.detector != nil, let store = deps.library.store else { return }
        let epoch = epoch
        let id = job.meetingID
        // A job of this meeting that an earlier start left behind is still in `process` (`running` outlives a start):
        // this one waits for its end (`requeueBehind`), before it asks the database, because the late job may end at any
        // step of that. After the library was closed and opened again the late job holds no row in the new store, but the
        // wait stays: the new job of this meeting starts when the late one ends (a delay, not a loss).
        guard running.insert(id).inserted else {
            behindLateJob[id] = job
            return
        }
        await run(job, store: store, epoch: epoch)
        running.remove(id)
        if accepting { requeueBehind(id) }
    }

    private func run(_ job: Job, store: MeetingsStore, epoch: Int) async {
        guard let detector = deps.detector else { return }
        let id = job.meetingID
        let claiming = await ActionsIO.claim(id, expected: job.expected, writer: job.writer, in: store)
        guard let claim = claiming.claim else {
            await deps.pause(.claimFailed)
            if job.expected == .failed, let state = claiming.state, state.isLive, !state.hasCurrentNotes,
                epoch == self.epoch, accepting
            {
                waitingForNotes[id] = job
            }
            return
        }
        show(.finding, of: claim, in: store)
        deps.changed()

        let settings = deps.settings
        let isReleased = deps.isReleased
        let isOn: @Sendable () -> Bool = { isReleased && settings.actionsEnabled }
        let outcome: Result<ActionsDetection, ActionsDetectionFailure>
        if Task.isCancelled || !mayRun(job) {
            outcome = .failure(.cancelled)
        } else {
            outcome = await ActionsIO.detect(
                with: detector, ActionsMaterial(document: claim.document, selfName: settings.selfName),
                authorization: ActionsAuthorization(
                    writer: job.writer, isOn: isOn,
                    currentSelection: { settings.notesProviderSelection },
                    isMeetingLive: { await ActionsIO.isLive(id, in: store) }))
        }
        // Whether the result is still wanted is asked at the write, not here: it may wait for the database.
        let end = await ActionsIO.conclude(
            outcome, of: claim, writer: job.writer, at: deps.now(), in: store,
            isWanted: { isOn() && settings.notesProviderSelection == job.writer.selection })
        log(end)
        show(end.status, of: claim, in: store)
        // An accepted retry whose result was put back because the meeting's notes are not the ones it read (written
        // again, or being written again) waits for them, as one whose turn came then (`waitingForNotes`): an accepted
        // retry lives until it runs or is cancelled, and the next notes of that meeting run as it. The state was read
        // in the transaction that put the result back.
        if case .putBack = end.outcome, job.expected == .failed, epoch == self.epoch, accepting,
            let state = end.state, state.isLive, state.notes != claim.notes
        {
            waitingForNotes[id] = job
        }
        // A job an earlier start left behind: nobody else announces its end.
        if epoch == self.epoch { lastEnd = (id, claim.notes, hasResult: end.hasResult) }
        if epoch != self.epoch, accepting { deps.changed() }
    }

    /// The one rule for a job that waited for a late one: it is queued again once, the claim checks the row as for any
    /// job, and a job that fails its claim for another reason than `running` is dropped, so nothing loops.
    private func requeueBehind(_ meetingID: Int64) {
        guard let job = behindLateJob.removeValue(forKey: meetingID) else { return }
        enqueue(job)
    }

    /// Also for a job left behind by an earlier start: while the store is still open, the board of this start has read
    /// its run from the database.
    private func show(_ status: ActionDetectionStatus, of claim: DetectionClaim, in store: MeetingsStore) {
        guard accepting, deps.library.store === store else { return }
        board.set(status, for: claim.uuid)
    }

    private func log(_ end: ActionsIO.End) {
        switch end.outcome {
        case .stored(let count, let isPartial):
            deps.logger.notice("Actions found: \(count, privacy: .public)")
            if isPartial { deps.logger.notice("Actions: the answer was cut, some may be missing") }
        case .putBack: deps.logger.notice("Actions: the job was stopped or its notes changed")
        case .nothingToAsk: deps.logger.notice("Actions: nothing to ask")
        case .failed(let code): deps.logger.error("Actions failed: \(code, privacy: .public)")
        }
    }
}

/// The blocking parts of a job, off the main actor and off the cooperative pool: every call of the store waits on a
/// thread of Dispatch (`database`).
private enum ActionsIO {
    struct End: Sendable {
        enum Outcome: Sendable {
            case stored(Int, isPartial: Bool)
            case putBack
            case nothingToAsk
            /// A closed code, never an error's text.
            case failed(String)
        }

        var outcome: Outcome
        var status: ActionDetectionStatus
        /// The meeting state read in the transaction that ended the run (put back, failed or without a result), `nil`
        /// when no transaction read it or the write failed. The next step depends on this read, never on a later one.
        var state: DetectionState?

        /// The run stored its actions or settled `failed`: the notes it read have their answer.
        var hasResult: Bool {
            switch outcome {
            case .stored, .failed: true
            case .putBack, .nothingToAsk: false
            }
        }
    }

    /// Runs a call of the store on a thread of Dispatch. The store blocks while another transaction runs (a `VACUUM`,
    /// a test that holds the database); a thread of the cooperative pool that waits for it is missing to every other
    /// task of the process, and the pool has only as many as the Mac has cores. Dispatch adds a thread for one that
    /// blocks.
    static func database<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async { continuation.resume(returning: body()) }
        }
    }

    @concurrent static func statuses(in store: MeetingsStore) async -> [String: ActionDetectionStatus] {
        let stored = await database { (try? store.detectionSummaries()) ?? [] }
        return Dictionary(stored.map { ($0.uuid, status($0.status, count: $0.count)) }) { first, _ in first }
    }

    private static func status(_ status: ActionsStatus, count: Int) -> ActionDetectionStatus {
        switch status {
        case .none: .none
        case .needsWriter: .needsWriter(asked: false)
        case .running: .finding
        case .ok: .ready(count: count)
        case .empty: .empty
        case .failed: .failed
        }
    }

    /// `nil` when the library cannot say.
    @concurrent static func live(_ ids: Set<Int64>, in store: MeetingsStore) async -> Set<Int64>? {
        await database { try? store.liveMeetings(among: ids) }
    }

    /// `nil` when the library cannot say.
    @concurrent static func live(uuids: Set<String>, in store: MeetingsStore) async -> Set<String>? {
        await database { try? store.liveMeetings(withUUIDs: uuids) }
    }

    /// `false` also when the library cannot say.
    @concurrent static func isLive(_ id: Int64, in store: MeetingsStore) async -> Bool {
        await live([id], in: store)?.contains(id) ?? false
    }

    @concurrent static func canStart(
        _ id: Int64, expected: ActionsStatus, writer: ActionsWriter, in store: MeetingsStore
    ) async -> Bool {
        await database {
            guard let state = try? store.detectionState(id) else { return false }
            return fits(state, expected: expected, writer: writer)
        }
    }

    private static func fits(_ state: DetectionState, expected: ActionsStatus, writer: ActionsWriter) -> Bool {
        state.isLive && state.hasCurrentNotes && state.status == expected
            && state.notesProvider == writer.selection.provider.rawValue
    }

    /// The notes of the meeting as they are now; `nil` when the library cannot say.
    @concurrent static func notes(of id: Int64, in store: MeetingsStore) async -> NotesIdentity? {
        await database { try? store.read { try MeetingsStore.notesIdentity(id, in: $0) } }
    }

    struct Claiming: Sendable {
        var claim: DetectionClaim?
        /// The meeting state read in the claim's transaction, for the next step when the claim is refused.
        var state: DetectionState?
    }

    /// Checks the meeting and marks it `running`; `nil` when the job must not start, and then nothing was written. A
    /// retry also starts from `none`: a run that ended with nothing to ask put the meeting back while it waited.
    @concurrent static func claim(
        _ id: Int64, expected: ActionsStatus, writer: ActionsWriter, in store: MeetingsStore
    ) async -> Claiming {
        guard !Task.isCancelled else { return Claiming(claim: nil, state: nil) }
        return await database {
            var seen: DetectionState?
            let claim = try? store.claimDetection(
                id,
                if: { state, document in
                    (fits(state, expected: expected, writer: writer)
                        || expected == .failed && fits(state, expected: .none, writer: writer))
                        && !document.segments.isEmpty
                }, saw: { seen = $0 })
            return Claiming(claim: claim, state: seen)
        }
    }

    @concurrent static func detect(
        with detector: any ActionsDetecting, _ material: ActionsMaterial, authorization: ActionsAuthorization
    ) async -> Result<ActionsDetection, ActionsDetectionFailure> {
        do throws(ActionsDetectionFailure) {
            return .success(try await detector.detect(material, authorization: authorization))
        } catch {
            return .failure(error)
        }
    }

    /// Settles the meeting whatever the job ended with, also in a cancelled task. A cancellation and `isWanted` count
    /// until the transaction that stores the result commits.
    @concurrent static func conclude(
        _ result: Result<ActionsDetection, ActionsDetectionFailure>, of claim: DetectionClaim, writer: ActionsWriter,
        at date: Date, in store: MeetingsStore, isWanted: @escaping @Sendable () -> Bool
    ) async -> End {
        // Not `Task.isCancelled`: the question is asked on the thread of the database.
        let revoked = Mutex(false)
        return await withTaskCancellationHandler {
            await database {
                settle(result, of: claim, writer: writer, at: date, in: store) {
                    !revoked.withLock { $0 } && isWanted()
                }
            }
        } onCancel: {
            revoked.withLock { $0 = true }
        }
    }

    private static func settle(
        _ result: Result<ActionsDetection, ActionsDetectionFailure>, of claim: DetectionClaim, writer: ActionsWriter,
        at date: Date, in store: MeetingsStore, isWanted: () -> Bool
    ) -> End {
        switch result {
        case .success(let detection) where detection.isPartial && detection.actions.isEmpty:
            // "No actions" would be a claim about words nobody read; a failed detection can be tried again.
            return fail("answerCut", claim, in: store, isWanted: isWanted)
        case .success(let detection):
            do {
                let stored = try store.finishDetection(
                    claim, actions: detection.actions, writer: writer.mark, promptVersion: detection.promptVersion,
                    at: date, isWanted: isWanted)
                // `nil`: the meeting is gone, its notes changed or the job was stopped.
                guard let stored else { return putBack(claim, as: settlement(claim.previous), in: store) }
                return End(
                    outcome: .stored(stored.count, isPartial: detection.isPartial),
                    status: status(stored.isEmpty ? .empty : .ok, count: stored.count), state: nil)
            } catch ActionStoreError.evidenceNotOfMeeting {
                // The speakers were assigned again while the job ran: the result points at speakers that are gone.
                return fail("evidenceChanged", claim, in: store, isWanted: isWanted)
            } catch {
                return fail("notStored", claim, in: store, isWanted: isWanted)
            }
        case .failure(.cancelled), .failure(.notAuthorized):
            return putBack(claim, as: settlement(claim.previous), in: store)
        case .failure(.nothingToAsk):
            var end = putBack(claim, as: .none, in: store)
            end.outcome = .nothingToAsk
            return end
        case .failure(let failure): return fail(failure.rawValue, claim, in: store, isWanted: isWanted)
        }
    }

    private static func putBack(
        _ claim: DetectionClaim, as settlement: DetectionSettlement, in store: MeetingsStore
    ) -> End {
        let settled: ActionsStatus?
        var seen: DetectionState?
        do {
            settled = try store.settleDetection(claim, as: settlement, saw: { seen = $0 })
        } catch {
            settled = settlement.status
            seen = nil
        }
        return End(outcome: .putBack, status: status(settled ?? .none, count: 0), state: seen)
    }

    private static func fail(
        _ code: String, _ claim: DetectionClaim, in store: MeetingsStore, isWanted: () -> Bool
    ) -> End {
        let settled: ActionsStatus?
        var seen: DetectionState?
        do {
            settled = try store.settleDetection(claim, as: .failed, isWanted: isWanted, saw: { seen = $0 })
        } catch {
            // What the transaction decided, also for notes that changed; the store answers with it until the next open.
            settled = store.unsettledStatus(of: claim.meetingID) ?? (isWanted() ? .failed : claim.previous)
            seen = nil
        }
        return End(
            outcome: settled == .failed ? .failed(code) : .putBack, status: status(settled ?? .none, count: 0),
            state: seen)
    }

    private static func settlement(_ previous: ActionsStatus) -> DetectionSettlement {
        switch previous {
        case .failed: .failed
        case .needsWriter: .needsWriter
        case .none, .running, .ok, .empty: .none
        }
    }
}

/// `ActionsService.libraryChanged` for a closure that is made before the service and may be called on any thread.
final class ActionsServiceRelay: Sendable {
    private let target = Mutex<(@MainActor @Sendable () -> Void)?>(nil)

    func connect(_ action: @escaping @MainActor @Sendable () -> Void) { target.withLock { $0 = action } }

    func notify() {
        guard let action = target.withLock({ $0 }) else { return }
        Task { @MainActor in action() }
    }
}
