import Foundation
import LintelKit
import LintelProviders
import LintelSpeech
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

    /// "Not now" was answered (I7) since the entries that wait for a writer were set.
    func setWriterAsked(_ asked: Bool) {
        state.withLock { state in
            for (uuid, status) in state {
                if case .needsWriter = status { state[uuid] = .needsWriter(asked: asked) }
            }
        }
    }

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
///   `plugins.meetings.actionsEnabled` are on, a detector exists and, for notes by Claude, the writer of the notes is
///   the one chosen now.
/// - Before it starts, a job is checked again against the settings and the meeting's row: live, `ready`, notes
///   current, not detected yet. A job that fails a check is dropped and writes nothing.
/// - `ActionsWriterPolicy` names the writer (`ActionsWriterResolver`). With none the meeting goes to `needsWriter`,
///   nothing runs, and no other writer ever takes over. The meetings of this start that wait are queued again once the
///   policy names one (the model was downloaded, a writer was chosen), looked for every `modelWatchInterval` and at
///   `writerChanged()`. Nothing is downloaded here.
/// - `actions_status` goes `none` (a retry: `failed`; a waiting meeting: `needsWriter`) → `running` → `ok` / `empty` /
///   `failed` / `needsWriter`. The job holds a `DetectionClaim` while it runs, and only that claim ends it. A job that
///   is cancelled (the plugin goes off, the app quits, the meeting is deleted, the writer or the switch changes), also
///   while its result waits for the database, puts the earlier status back and stores no action; so does one whose
///   notes are not the ones it read any more.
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
        /// `ActionsDetector` in the app; nothing is queued without one.
        var detector: (any ActionsDetecting)?
        /// The GGUF file of a downloaded model, or `nil`. Never downloads.
        var modelFile: @Sendable (LLMModel) async -> URL? = { _ in nil }
        /// How often the file of the model and the choice are looked for while a meeting waits for a writer.
        var modelWatchInterval: Duration = .seconds(15)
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
        /// Where a test holds a start or a look after it read the statuses and before it fills the board; never set in
        /// the app.
        var statusesReadPause: @Sendable () async -> Void = {}
        var logger = Logger(subsystem: "com.lintelapp", category: "meetings")
    }

    enum Pause: Sendable { case claimFailed }

    private struct Job: Equatable {
        var meetingID: Int64
        var notes: ActionsWriterPolicy.NotesSource
        /// The settings that name the writer, as they were when the job was queued.
        var choice: ActionsWriterResolver.Choice
        /// The status the meeting must still have when the job starts: `failed` for a retry the user asked for. A job
        /// expecting `none` also takes a meeting that waits for a writer.
        var expected = ActionsStatus.none
        /// Set by `enqueue`, later for a later job; see `drop`.
        var number = 0
    }

    /// A meeting of this start at `needsWriter`.
    private struct Waiting {
        /// The settings a writer was tried with and could not work: they are not tried again by themselves.
        var failed: ActionsWriterResolver.Choice?
        /// Like `Job.number`.
        var number: Int
    }

    let board = ActionsBoard()

    private let starts = JobStartGate()
    private let deps: Dependencies
    private var queue: [Job] = []
    private var current: Job?
    private var worker: Task<Void, Never>?
    private var jobTask: Task<Void, Never>?
    private var liveCheck: Task<Void, Never>?
    /// The looks at the library that have not ended (`libraryChanged`), a cancelled one too until it returns.
    private var looks = 0
    /// A change that came while a look read the library: made into the next look when this one has applied its
    /// result, the newest snapshot only. So an earlier look that saw a meeting in Recently deleted is never
    /// superseded, and the trash it saw still forgets the meeting's jobs.
    private var lookAgain: (ids: Set<Int64>, shown: Set<String>)?
    /// Identifies the current look; cancelled or replaced looks must not touch a later one's state.
    private var lookSerial = 0
    /// Asked for while a job of the same meeting runs: its notes were stored again. It starts after the running one and
    /// ends at its first check when that one stored a result.
    private var again: Job?
    /// The meetings queued again once the policy names a writer for them.
    private var waiting: [Int64: Waiting] = [:]
    private var watch: Task<Void, Never>?
    /// A job whose claim failed because the row says `running`: a job an earlier start left behind still holds it, and
    /// these notes were not its. When that one ends (`requeueBehind`, the only place) the meeting is queued again, once.
    private var behindLateJob: [Int64: Job] = [:]
    /// The meetings whose `process` is under way, across starts: a job an earlier start left behind is still in it.
    /// Only the main actor reads and changes it, so "a job of this meeting runs" has no window.
    private var running: Set<Int64> = []
    /// What the job that just ended read and whether it left a result; for the one that asked for another look.
    private var lastEnd: (meetingID: Int64, notes: NotesIdentity, hasResult: Bool)?
    /// The number of the last job or waiting entry, across starts.
    private var lastNumber = 0
    /// Counts every request in `again`: a look at the notes that began before a newer request is not about it.
    private var againCount = 0
    /// Bumped by `shutDown`: a job that did not stop in time must not touch the state of a later start.
    private var epoch = 0
    private var accepting = false

    init(_ dependencies: Dependencies) {
        deps = dependencies
    }

    var isReleased: Bool { deps.isReleased }
    private var resolver: ActionsWriterResolver {
        ActionsWriterResolver(settings: deps.settings, isReleased: deps.isReleased, modelFile: deps.modelFile)
    }
    var waitingMeetings: [Int64] { waiting.keys.sorted() }
    var isBusy: Bool { current != nil || !queue.isEmpty }
    /// A job runs, also one an earlier start left behind.
    var isRunningAnyJob: Bool { !running.isEmpty }
    var queuedMeetings: [Int64] { queue.map(\.meetingID) }
    /// Meetings whose job waits for a late one to end.
    var parkedMeetings: [Int64] { Array(behindLateJob.keys) }
    var isLookingAtTheLibrary: Bool { looks > 0 }

    // MARK: Lifecycle

    func start() async {
        accepting = true
        starts.open()
        guard deps.isReleased, let store = deps.library.store else { return }
        let epoch = epoch
        let stored = await ActionsIO.statuses(in: store, asked: deps.settings.actionsWriterAsked)
        await deps.statusesReadPause()
        // The library closed (or opened again) while the read ran: what the old store said belongs to no open one.
        guard epoch == self.epoch, deps.library.store === store else { return }
        board.fill(stored)
    }

    /// Nothing is queued or started from now on; what runs ends in `shutDown()`.
    func stopAccepting() {
        accepting = false
        starts.close()
        queue = []
        again = nil
        behindLateJob = [:]
        endWaiting()
    }

    /// Queued jobs are dropped; the running one is cancelled and has put its status back when this returns. One that
    /// does not stop within `shutdownLimit` finds the library closed and writes nothing; `ActionsRecovery` settles it.
    func shutDown() async {
        accepting = false
        epoch += 1
        queue = []
        again = nil
        behindLateJob = [:]
        endWaiting()
        liveCheck?.cancel()
        liveCheck = nil
        lookAgain = nil
        lookSerial += 1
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
        behindLateJob = [:]
        endWaiting()
        liveCheck?.cancel()
        liveCheck = nil
        lookAgain = nil
        lookSerial += 1
        jobTask?.cancel()
        board.removeAll()
    }

    // MARK: Requests

    /// `NotesService` stored the notes of a meeting (`ok` or `partial`, not stale).
    func notesStored(_ meetingID: Int64, origin: StoredNotesOrigin) {
        switch origin {
        case .builtIn:
            enqueue(Job(meetingID: meetingID, notes: .local, choice: resolver.choice(for: .local)))
        case .provider(let selection):
            guard selection.provider == .claudeCode else { return }
            enqueue(Job(meetingID: meetingID, notes: .claude, choice: .init(claude: selection)))
        }
    }

    /// "Try Again" on a failed detection. `false` when it cannot run now: the meeting did not fail, its notes by Claude
    /// were written by somebody else than the writer chosen now, or a condition of every job is missing. With no
    /// writer for it the job ends at once and the meeting says `needsWriter`.
    func retry(_ meetingID: Int64) async -> Bool {
        guard let store = deps.library.store, let state = await ActionsIO.state(meetingID, in: store),
            let notes = ActionsWriterResolver.notes(provider: state.notesProvider)
        else { return false }
        let job = Job(meetingID: meetingID, notes: notes, choice: resolver.choice(for: notes), expected: .failed)
        guard mayRun(job), ActionsIO.fits(state, expected: job.expected, notes: notes) else { return false }
        return enqueue(job)
    }

    /// The provider choice changed: a running job for the earlier one is stopped (its process gets SIGTERM). Notes
    /// written on this Mac have their writer in the settings of the actions, so their jobs take the new one.
    func selectionChanged() {
        renewLocalJobs()
        if let current, !mayRun(current) { jobTask?.cancel() }
    }

    /// A job of notes written on this Mac that waits takes the writer the user chose meanwhile, and the running one is
    /// queued again with it, so a change of the writer loses no meeting.
    private func renewLocalJobs() {
        let resolver = resolver
        func renewed(_ job: Job) -> Job {
            var job = job
            if job.notes == .local { job.choice = resolver.choice(for: .local) }
            return job
        }
        queue = queue.map(renewed)
        again = again.map(renewed)
        behindLateJob = behindLateJob.mapValues(renewed)
        if let current, current.notes == .local, !mayRun(current) { enqueue(renewed(current)) }
    }

    /// The user chose a writer for actions, or answered "Not now" (I7): a running job of the earlier choice is stopped,
    /// and the meetings that wait are looked at with the writer the policy gives now.
    func writerChanged() async {
        selectionChanged()
        board.setWriterAsked(deps.settings.actionsWriterAsked)
        deps.boardChanged()
        for id in waiting.keys { waiting[id]?.failed = nil }
        await releaseWaiting()
    }

    // MARK: Waiting for a writer

    private func wait(for meetingID: Int64, failed: ActionsWriterResolver.Choice? = nil) {
        guard accepting else { return }
        waiting[meetingID] = Waiting(failed: failed, number: nextNumber())
        watchForWriter()
    }

    private func endWaiting() {
        waiting = [:]
        watch?.cancel()
        watch = nil
    }

    private func watchForWriter() {
        guard watch == nil, accepting else { return }
        let epoch = epoch
        let interval = deps.modelWatchInterval
        let sleep = deps.sleep
        watch = Task { [weak self] in
            while !Task.isCancelled {
                do { try await sleep(interval) } catch { return }
                guard let self, epoch == self.epoch else { return }
                await self.releaseWaiting()
                guard epoch == self.epoch, !Task.isCancelled else { return }
                if self.waiting.isEmpty {
                    self.watch = nil
                    return
                }
            }
        }
    }

    /// Queues each waiting meeting the policy has a writer for. It stays in `waiting` until its job claims it, so a job
    /// dropped before that is queued again at the next look.
    private func releaseWaiting() async {
        guard let store = deps.library.store else { return }
        let epoch = epoch
        let resolver = resolver
        for id in waiting.keys.sorted() {
            let look = await ActionsIO.look(id, in: store)
            guard epoch == self.epoch, deps.library.store === store else { return }
            // A read that failed says nothing of the meeting: it waits for the next look.
            if case .unknown = look { continue }
            guard case .found(let state) = look, state.isLive,
                state.status == .needsWriter || state.status == .running,
                let notes = ActionsWriterResolver.notes(provider: state.notesProvider)
            else {
                waiting[id] = nil
                continue
            }
            // Notes being written again, or stale: their result queues the meeting by itself.
            guard state.hasCurrentNotes else { continue }
            let decision = await resolver.decision(for: notes)
            guard epoch == self.epoch, deps.library.store === store else { return }
            if decision == .noProcess { waiting[id] = nil }
            guard let entry = waiting[id], resolver.writer(for: decision, notes: notes) != nil else { continue }
            let choice = resolver.choice(for: notes)
            let isUnderWay = current?.meetingID == id || queuedMeetings.contains(id) || behindLateJob[id] != nil
            guard !isUnderWay, entry.failed != choice else { continue }
            enqueue(Job(meetingID: id, notes: notes, choice: choice, expected: .needsWriter))
        }
    }

    /// A meeting may have been deleted or moved to Recently deleted: its jobs end, with or without a running one, and
    /// its entry leaves the board, so nothing says `ready` or `failed` for it any more. The look that began last
    /// replaces an earlier one, so it always sees the latest change; a job queued after it is checked when it starts.
    func libraryChanged() {
        // Not while off: a late job's end is ignored then (`show`), so a board filled now would keep a `finding` that the
        // database no longer says, and `start()` only adds the entries that are missing.
        guard accepting, let store = deps.library.store else { return }
        let ids = Set(
            queue.map(\.meetingID) + [current?.meetingID, again?.meetingID].compactMap { $0 } + parkedMeetings
                + waiting.keys)
        let shown = board.meetings
        guard liveCheck == nil else {
            lookAgain = (ids, shown)
            return
        }
        startLook(ids: ids, shown: shown, store: store)
    }

    /// One look at the library, then the change that came while it read it, in that order: a later look cannot
    /// supersede the result of one that already read a meeting in Recently deleted.
    private func startLook(ids: Set<Int64>, shown: Set<String>, store: MeetingsStore) {
        looks += 1
        lookSerial += 1
        let serial = lookSerial
        let pause = deps.statusesReadPause
        let asked = deps.settings.actionsWriterAsked
        // What is queued after this is not what this look reads about.
        let last = lastNumber
        liveCheck = Task { [weak self] in
            async let liveIDs = ActionsIO.live(ids, in: store)
            async let liveUUIDs = ActionsIO.live(uuids: shown, in: store)
            async let stored = ActionsIO.statuses(in: store, asked: asked)
            let (live, alive, statuses) = await (liveIDs, liveUUIDs, stored)
            await pause()
            guard let self else { return }
            self.looks -= 1
            guard self.lookSerial == serial else { return }
            self.liveCheck = nil
            if !Task.isCancelled, self.deps.library.store === store {
                let before = self.board.snapshot
                if let live { self.drop(ids.subtracting(live), upTo: last) }
                if let alive { self.board.remove(shown.subtracting(alive)) }
                // What the database says now, for a meeting that came back from Recently deleted. A status the
                // service has set stays. `boardChanged`, not `changed`: that one calls this method again.
                self.board.fill(statuses)
                if self.board.snapshot != before { self.deps.boardChanged() }
            }
            if let next = self.lookAgain {
                self.lookAgain = nil
                if self.accepting, self.deps.library.store === store {
                    self.startLook(ids: next.ids, shown: next.shown, store: store)
                }
            }
        }
    }

    /// Forgets the jobs of meetings a look read as gone, and only those numbered up to `last`: a meeting may have come
    /// back from Recently deleted while the look read, with new notes and a job of their own.
    private func drop(_ gone: Set<Int64>, upTo last: Int) {
        func isDropped(_ job: Job) -> Bool { gone.contains(job.meetingID) && job.number <= last }
        queue.removeAll(where: isDropped)
        if let current, isDropped(current) { jobTask?.cancel() }
        if let again, isDropped(again) { self.again = nil }
        for id in gone {
            if behindLateJob[id].map(isDropped) == true { behindLateJob[id] = nil }
            if let entry = waiting[id], entry.number <= last { waiting[id] = nil }
        }
    }

    private func nextNumber() -> Int {
        lastNumber += 1
        return lastNumber
    }

    /// What can stop a job without a look at the database or the disk.
    private func mayRun(_ job: Job) -> Bool {
        accepting && deps.isReleased && deps.detector != nil && Self.isWanted(job, resolver: resolver)
    }

    /// The switch is on, the settings name the writer they named when the job was queued, and for notes by Claude
    /// that choice, which is the consent, is still there.
    private nonisolated static func isWanted(_ job: Job, resolver: ActionsWriterResolver) -> Bool {
        resolver.isReleased && resolver.settings.actionsEnabled && resolver.choice(for: job.notes) == job.choice
            && (job.notes == .local || job.choice.claude?.provider == .claudeCode)
    }

    /// One job per meeting: a newer one takes the place of the one that waits.
    @discardableResult
    private func enqueue(_ job: Job) -> Bool {
        guard mayRun(job) else { return false }
        var job = job
        // Also the number of a job merged with an earlier one: what is wanted now was asked for now.
        job.number = nextNumber()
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
        let resolver = resolver
        let decision = await resolver.decision(for: job.notes)
        // The look for the model suspended: what stops a job is asked again.
        guard !Task.isCancelled, epoch == self.epoch, mayRun(job), decision != .noProcess else { return }
        let writer = resolver.writer(for: decision, notes: job.notes)
        guard let claim = await ActionsIO.claim(id, expected: job.expected, notes: job.notes, in: store) else {
            await deps.pause(.claimFailed)
            return
        }
        let isWanted: @Sendable () -> Bool = { Self.isWanted(job, resolver: resolver) }
        guard let writer else {
            let end = await ActionsIO.waitForWriter(claim, in: store, isWanted: isWanted)
            log(end)
            show(shown(end.status), of: claim, in: store)
            if epoch == self.epoch, end.status == .needsWriter(asked: false) { wait(for: id) }
            return
        }
        waiting[id] = nil
        show(.finding, of: claim, in: store)
        deps.changed()

        let settings = deps.settings
        let isReleased = deps.isReleased
        let notes = job.notes
        let outcome: Result<ActionsDetection, ActionsDetectionFailure>
        if Task.isCancelled || !mayRun(job) {
            outcome = .failure(.cancelled)
        } else {
            outcome = await ActionsIO.detect(
                with: detector, ActionsMaterial(document: claim.document, selfName: settings.selfName),
                authorization: ActionsAuthorization(
                    writer: writer, isOn: { isReleased && settings.actionsEnabled },
                    currentWriter: { await resolver.writer(for: notes) },
                    isMeetingLive: { await ActionsIO.isLive(id, in: store) },
                    mayStart: { [starts] in starts.isOpen }))
        }
        // Whether the result is still wanted is asked at the write, not here: it may wait for the database.
        let end = await ActionsIO.conclude(
            outcome, of: claim, writer: writer, at: deps.now(), in: store, isWanted: isWanted)
        log(end)
        show(shown(end.status), of: claim, in: store)
        // Also a waiting meeting whose job was stopped. A model that went away may come back; settings a writer could
        // not work with are not tried again by themselves.
        if epoch == self.epoch, end.status == .needsWriter(asked: false) {
            if case .needsWriter = end.outcome, case .server = writer {
                wait(for: id, failed: job.choice)
            } else {
                wait(for: id)
            }
        }
        // A job an earlier start left behind: nobody else announces its end.
        if epoch == self.epoch { lastEnd = (id, claim.notes, hasResult: end.hasResult) }
        if epoch != self.epoch, accepting { deps.changed() }
    }

    /// `needsWriter` says whether "Not now" was answered (I7).
    private func shown(_ status: ActionDetectionStatus) -> ActionDetectionStatus {
        if case .needsWriter = status { .needsWriter(asked: deps.settings.actionsWriterAsked) } else { status }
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
        case .needsWriter: deps.logger.notice("Actions: no writer, the meeting waits")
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
            case needsWriter
            /// A closed code, never an error's text.
            case failed(String)
        }

        var outcome: Outcome
        var status: ActionDetectionStatus

        /// The run stored its actions or settled `failed`: the notes it read have their answer.
        var hasResult: Bool {
            switch outcome {
            case .stored, .failed: true
            case .putBack, .nothingToAsk, .needsWriter: false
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

    @concurrent static func statuses(
        in store: MeetingsStore, asked: Bool
    ) async -> [String: ActionDetectionStatus] {
        let stored = await database { (try? store.detectionSummaries()) ?? [] }
        return Dictionary(
            stored.map { item in
                let shown = status(item.status, count: item.count)
                return (item.uuid, item.status == .needsWriter ? .needsWriter(asked: asked) : shown)
            }
        ) { first, _ in first }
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

    /// `nil` when the meeting is gone or the library cannot say.
    @concurrent static func state(_ id: Int64, in store: MeetingsStore) async -> DetectionState? {
        await database { try? store.detectionState(id) }
    }

    /// `state` for a caller that forgets a meeting that is gone and must keep one the library cannot say anything of.
    enum Look: Sendable {
        case found(DetectionState)
        case gone
        case unknown
    }

    @concurrent static func look(_ id: Int64, in store: MeetingsStore) async -> Look {
        await database {
            do {
                return try store.detectionState(id).map(Look.found) ?? .gone
            } catch {
                return .unknown
            }
        }
    }

    static func fits(
        _ state: DetectionState, expected: ActionsStatus, notes: ActionsWriterPolicy.NotesSource
    ) -> Bool {
        state.isLive && state.hasCurrentNotes && ActionsWriterResolver.notes(provider: state.notesProvider) == notes
            && (state.status == expected || expected == .none && state.status == .needsWriter)
    }

    /// The notes of the meeting as they are now; `nil` when the library cannot say.
    @concurrent static func notes(of id: Int64, in store: MeetingsStore) async -> NotesIdentity? {
        await database { try? store.read { try MeetingsStore.notesIdentity(id, in: $0) } }
    }

    /// Checks the meeting and marks it `running`; `nil` when the job must not start, and then nothing was written. A
    /// retry also starts from `none`: a run that ended with nothing to ask put the meeting back while it waited.
    @concurrent static func claim(
        _ id: Int64, expected: ActionsStatus, notes: ActionsWriterPolicy.NotesSource, in store: MeetingsStore
    ) async -> DetectionClaim? {
        guard !Task.isCancelled else { return nil }
        return await database {
            try? store.claimDetection(id) { state, document in
                (fits(state, expected: expected, notes: notes)
                    || expected == .failed && fits(state, expected: .none, notes: notes))
                    && !document.segments.isEmpty
            }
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

    /// Settles a claimed meeting that has no writer to `needsWriter`; back to where it was when `isWanted` says no.
    @concurrent static func waitForWriter(
        _ claim: DetectionClaim, in store: MeetingsStore, isWanted: @escaping @Sendable () -> Bool
    ) async -> End {
        await database {
            var end = putBack(claim, as: .needsWriter, in: store, isWanted: isWanted)
            end.outcome = .needsWriter
            return end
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
                    claim, actions: detection.actions, writer: writer.mark(served: detection.servedModel),
                    promptVersion: detection.promptVersion, at: date, isWanted: isWanted)
                // `nil`: the meeting is gone, its notes changed or the job was stopped.
                guard let stored else {
                    return putBack(claim, as: settlement(claim.previous), in: store, isWanted: isWanted)
                }
                return End(
                    outcome: .stored(stored.count, isPartial: detection.isPartial),
                    status: status(stored.isEmpty ? .empty : .ok, count: stored.count))
            } catch ActionStoreError.evidenceNotOfMeeting {
                // The speakers were assigned again while the job ran: the result points at speakers that are gone.
                return fail("evidenceChanged", claim, in: store, isWanted: isWanted)
            } catch {
                return fail("notStored", claim, in: store, isWanted: isWanted)
            }
        case .failure(.cancelled), .failure(.notAuthorized):
            return putBack(claim, as: settlement(claim.previous), in: store, isWanted: isWanted)
        case .failure(.nothingToAsk):
            var end = putBack(claim, as: .none, in: store, isWanted: isWanted)
            end.outcome = .nothingToAsk
            return end
        case .failure(.writerMissing):
            var end = putBack(claim, as: .needsWriter, in: store, isWanted: isWanted)
            if end.status == .needsWriter(asked: false) { end.outcome = .needsWriter }
            return end
        case .failure(let failure): return fail(failure.rawValue, claim, in: store, isWanted: isWanted)
        }
    }

    private static func putBack(
        _ claim: DetectionClaim, as settlement: DetectionSettlement, in store: MeetingsStore,
        isWanted: () -> Bool
    ) -> End {
        let settled: ActionsStatus?
        do { settled = try store.settleDetection(claim, as: settlement, isWanted: isWanted) } catch {
            // What the transaction decided, also for a write that failed before its commit.
            settled = store.unsettledStatus(of: claim.meetingID) ?? settlement.status
        }
        return End(outcome: .putBack, status: status(settled ?? .none, count: 0))
    }

    private static func fail(
        _ code: String, _ claim: DetectionClaim, in store: MeetingsStore, isWanted: () -> Bool
    ) -> End {
        let settled: ActionsStatus?
        do {
            settled = try store.settleDetection(claim, as: .failed, isWanted: isWanted)
        } catch {
            // What the transaction decided, also for notes that changed; the store answers with it until the next open.
            settled = store.unsettledStatus(of: claim.meetingID) ?? (isWanted() ? .failed : claim.previous)
        }
        return End(outcome: settled == .failed ? .failed(code) : .putBack, status: status(settled ?? .none, count: 0))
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
