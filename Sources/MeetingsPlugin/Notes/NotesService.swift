import Foundation
import LintelProviders
import LintelSpeech
import Synchronization
import os

/// What a notes job is doing right now. In memory only: the database has `running`, this says more.
enum NotesJobPhase: Equatable, Sendable {
    /// Waiting for its turn (one notes job runs at a time).
    case queued
    /// Another model (dictation's, for example) holds the memory ("Czeka na model").
    case waitingForModel
    case mapping(done: Int, total: Int)
    case reducing
}

/// Why a job of the notes provider wrote nothing: a closed set (never text), sorted from `ProviderFailure`,
/// `ProviderError` and `NotesFailure`.
struct ProviderJobFailure: Equatable, Sendable {
    enum Reason: String, Sendable, Equatable {
        case notInstalled, notSignedIn, incompatibleVersion, modelNotAvailable, rateLimited, network, timedOut
        case tooLong, other
    }

    var reason: Reason
    var meetingID: Int64
    /// What "Last meeting" shows in Settings; in memory only, never logged.
    var title: String?
    var startedAt: Date
}

/// The persisted side of `NotesBoard.Snapshot.awaitingModel` (`meeting.notes_awaiting_model`, #295), off the main
/// actor. A database error only means the wait is not kept across a restart: it is logged nowhere with content and
/// never stops the notes.
enum AwaitingMarker {
    @concurrent static func read(_ store: MeetingsStore) async -> [Int64] {
        (try? store.meetingsAwaitingNotesModel()) ?? []
    }

    @concurrent static func mark(_ store: MeetingsStore, _ id: Int64) async {
        try? store.markNotesAwaitingModel(id)
    }

    @concurrent static func clear(_ store: MeetingsStore, _ id: Int64? = nil) async {
        try? store.clearNotesAwaitingModel(id)
    }

    @concurrent static func markOwed(_ store: MeetingsStore, _ id: Int64, mark: Int) async {
        try? store.markNotesOwed(id, mark: mark)
    }

    /// Nothing when the marks could not be cleared.
    @concurrent static func takeOwed(_ store: MeetingsStore, mark: Int?) async -> [Int64] {
        (try? store.takeMeetingsOwedNotes(mark: mark)) ?? []
    }
}

/// The value of `meeting.notes_awaiting_model` for notes a provider owes, one per provider: a mark is sent only to
/// the provider that was chosen when it was made.
enum NotesOwedMark {
    static func value(for provider: ProviderID) -> Int? { provider == .claudeCode ? 2 : nil }
}

/// What the library list, its actions and the meeting windows may read from any thread: whether notes are on,
/// whether their model is missing, and what each running job does. Written by `NotesService` on the main actor.
final class NotesBoard: Sendable {
    struct Snapshot: Equatable, Sendable {
        var enabled = false
        /// Notes are wanted but the chosen model is not downloaded.
        var modelMissing = false
        var phases: [Int64: NotesJobPhase] = [:]
        /// Meetings that became `ready` in this session while notes were on and the model was missing. Only they
        /// show "Notes model needed": older meetings and meetings recorded while notes were off show nothing. When
        /// the built-in model arrives (and no provider is chosen) they are queued and get their notes; notes switched
        /// off or a chosen provider end the wait. Also kept in `meeting.notes_awaiting_model` and read back when the
        /// service starts, so a restart (quit, crash, update) does not lose the wait (#295).
        var awaitingModel: Set<Int64> = []
        /// How the last job of the chosen provider ended when it did not write notes (Settings → Meetings shows it
        /// with "Try Again" and "Write on This Mac"). In memory: a restart forgets it. Cleared by the next job of that
        /// meeting, by a switch of the provider and by "Write on This Mac".
        var providerFailure: ProviderJobFailure?

        /// A job is past the queue (the provider may have the transcript). Decides D12's confirmation.
        var jobRunning: Bool { phases.values.contains { $0 != .queued } }

        /// Notes are wanted and their model is missing.
        var needsModel: Bool { enabled && modelMissing }

        /// "Pobierz model notatek" is offered for this meeting.
        func needsModel(for meetingID: Int64) -> Bool { needsModel && awaitingModel.contains(meetingID) }
    }

    private let state = Mutex(Snapshot())

    var snapshot: Snapshot { state.withLock { $0 } }

    func phase(of meetingID: Int64) -> NotesJobPhase? { state.withLock { $0.phases[meetingID] } }

    /// Applies `change`; true when the snapshot differs afterwards.
    @discardableResult
    func update(_ change: (inout Snapshot) -> Void) -> Bool {
        state.withLock { snapshot in
            let before = snapshot
            change(&snapshot)
            return before != snapshot
        }
    }
}

/// The one question before every start of a job: a provider's process, a lease or a call of a model on this Mac.
/// Closed from the moment the app begins to quit or the plugin is switched off. Closing and counting a start are one
/// step, so what had not been sent when it closed never is.
final class JobStartGate: Sendable {
    private struct State {
        var closed = false
        /// The meetings whose transcript a provider process was started with, since this object was made.
        var sent: Set<Int64> = []
    }

    private let state = Mutex(State())

    var isOpen: Bool { state.withLock { !$0.closed } }

    /// Asked directly before a process with the transcript starts; `true` counts it as sent.
    func send(_ meetingID: Int64) -> Bool {
        state.withLock { state in
            guard !state.closed else { return false }
            state.sent.insert(meetingID)
            return true
        }
    }

    /// Returns the meetings already sent.
    @discardableResult
    func close() -> Set<Int64> {
        state.withLock { state in
            state.closed = true
            return state.sent
        }
    }

    func open() { state.withLock { $0.closed = false } }
}

/// Writes the notes of finished meetings in the background (spec: Proposed Solution, step 4, and Phase 2).
///
/// - After a meeting becomes `ready` and only when `notesEnabled` was switched on by the user, the meeting is
///   queued; "Regenerate" queues it whatever the switch says (the user asked). One job runs at a time.
/// - A job loads nothing itself: it asks `NotesPipeline`, which takes the shared `LLMLease` at `background`
///   priority (dictation always goes first, also on the same model file at another context length: the notes'
///   lease is taken away and they continue after dictation; a different model file in use makes the job wait:
///   "Czeka na model").
/// - `notes_status` goes `none`/`ok`/`partial`/`failed`/`stale` → `running` → `ok`/`partial`/`failed`. The
///   transcript is never written. A cancelled job (the plugin is switched off, the app quits) puts the status
///   back as it was and writes nothing else; the one documented partial result is the pipeline's own `partial`.
/// - The model must be downloaded already; nothing is fetched here. A missing model leaves the notes as they
///   were and the board says so (the library offers "Download Notes Model"). While a meeting of this session waits
///   for the model, its file is looked for every `modelWatchInterval`, so a download from any screen (the setup
///   step, Settings, Models) writes the waiting notes without a restart.
/// - A crash while `running` is settled at the next open (`NotesRecovery`).
///
/// The transcript and the notes never reach a log: only counts and statuses do.
@MainActor
final class NotesService: ProviderNotesControl {
    struct Dependencies {
        var library: MeetingsLibrary
        var settings: MeetingsSettings
        var lease: LLMLease = .shared
        /// The installed file of a catalog model, or `nil` when it is not downloaded.
        var modelFile: @Sendable (LLMModel) async -> URL?
        var makeRuntime: @Sendable () -> any LLMRuntime = { LlamaRuntime(contextLength: NotesModel.contextLength) }
        /// Tests shorten the timeouts and the waiting for a busy model.
        var configure: @Sendable (inout NotesPipeline.Configuration) -> Void = { _ in }
        /// The only way a process with a transcript starts. `nil` in tests that never choose a provider; a job for a
        /// chosen provider without one ends `failed` and starts nothing.
        var providerRunner: ProviderRunner?
        /// Tests shorten the whole-transcript track's limits.
        var configureWhole: @Sendable (inout WholeNotesPipeline.Configuration) -> Void = { _ in }
        /// Writes `meeting.notes_awaiting_model` (#295). Tests hold it to let the model arrive while the wait is
        /// being saved (#308).
        var markAwaiting: @Sendable (MeetingsStore, Int64) async -> Void = { store, id in
            await AwaitingMarker.mark(store, id)
        }
        var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
        var now: @Sendable () -> Date = { Date() }
        /// Reads the meeting a job is about; tests hold it to quit before and after the read.
        var loadDocument: @Sendable (MeetingsStore, Int64) async throws -> MeetingDocument? = { store, id in
            try await MeetingLibraryIO.document(store: store, id: id)
        }
        /// How long `shutDown` waits for a job that does not stop (a model load cannot be cancelled).
        var shutdownLimit: Duration = .seconds(5)
        /// How often the model file is looked for while a meeting waits for it (a few file sizes are read).
        var modelWatchInterval: Duration = .seconds(15)
        /// Tests shorten the speaker names pass's time limit.
        var configureNames: @Sendable (inout SpeakerNamePass.Configuration) -> Void = { _ in }
        /// The clock the names pass's request time is measured on (`NotesTraceSpeakerNames.elapsedMs`).
        var namesNow: @Sendable () -> ContinuousClock.Instant = { .now }
        /// Where the speaker names counters go (`NotesTraceEvent.speakerNames`); `nil`, the product's, records
        /// nothing.
        var trace: NotesTraceSink?
        /// `PluginContext.openModels`: a "Regenerate" without the notes model leads to its download.
        var openModels: @MainActor (_ packageID: String?) -> Void = { _ in }
        var changed: @Sendable () -> Void = {}
        var logger = Logger(subsystem: "com.lintelapp", category: "meetings")
        /// Told after the notes of a meeting were stored as `ok` or `partial`, with who wrote them: not for a `stale`
        /// result, which is written again first, and not for one that was not stored.
        var notesStored: @MainActor (Int64, StoredNotesOrigin) -> Void = { _, _ in }
        /// Told when the user chose another provider, the built-in model or another model.
        var selectionChanged: @MainActor () -> Void = {}
    }

    private struct Job: Equatable {
        var meetingID: Int64
        /// Started by the user ("Regenerate"): runs even when automatic notes are off, and opens Settings when
        /// the model is missing.
        var requested: Bool
        /// "Write on This Mac" (owner decision D7=C): this job, and every run that follows from it, uses the built-in
        /// model and sends nothing, whatever the setting says. The setting itself is not changed.
        var local = false
        /// Lintel queued these notes by itself too, under or after the request: with no model at their turn the wait
        /// is recorded as if nobody had asked, so asking does not cost the notes that would have come later.
        var alsoAutomatic = false

        var isAutomatic: Bool { !requested || alsoAutomatic }
    }

    let board = NotesBoard()

    private let deps: Dependencies
    private var queue: [Job] = []
    private var current: Job?
    private var worker: Task<Void, Never>?
    private var jobTask: Task<Void, Never>?
    /// Looks for the model while a meeting waits for it (`watchForModel`).
    private var modelWatch: Task<Void, Never>?
    /// The provider choice the running job started with (`nil` for a built-in job).
    private var runningSelection: NotesProviderSelection?
    /// Meetings whose notes must be written again right after the running job (a regenerate request, a rename that
    /// made the finished notes `stale`, a changed choice or "Write on This Mac").
    private var rerun: [Int64: Rerun] = [:]

    private struct Rerun {
        var local = false
        /// The user asked for it; else it follows from the running job and is automatic when that job is.
        var asked = false
    }
    /// Meetings that were waiting for the notes model when it arrived while they were the running job (#308): the
    /// job is written again right after this one as an automatic job, so a wait that ended while it was being saved
    /// is not lost. Not a request: the re-run obeys the notes switch and the provider choice.
    private var rerunAutomatic: Set<Int64> = []
    /// Bumped by `shutDown`: a job that did not stop in time must not touch the state of a later start.
    private var epoch = 0
    private var accepting = false
    /// From `stopAccepting()` until the next `start()`: a meeting that becomes ready now is owed its notes.
    private var isStopped = false
    /// The marks of what is owed, one after another.
    private var owing: Task<Void, Never>?
    private let starts = JobStartGate()
    /// The running job stored its notes: nothing is owed for it.
    private var currentWrote = false

    init(_ dependencies: Dependencies) {
        deps = dependencies
    }

    // MARK: Lifecycle

    /// The plugin is active: jobs are accepted.
    func start() async {
        accepting = true
        isStopped = false
        starts.open()
        deps.providerRunner?.sweepStaleWorkspaces()
        await restoreAwaiting()
        await refreshAvailability()
        await queueOwed()
        if !board.snapshot.awaitingModel.isEmpty { watchForModel() }
    }

    /// The app is quitting or the plugin is being switched off: nothing is queued or started from now on, so no
    /// process gets a transcript whose answer would be lost. A process that already runs ends in `shutDown()`. An
    /// automatic job that has sent nothing, waiting or taken, is marked and queued again at the next start.
    func stopAccepting() {
        accepting = false
        modelWatch?.cancel()
        modelWatch = nil
        guard !isStopped else { return }
        isStopped = true
        let sent = starts.close()
        var owed = queue.filter { $0.isAutomatic && !$0.local }.map(\.meetingID)
        if let current, !currentWrote, current.isAutomatic || rerunAutomatic.contains(current.meetingID),
            !current.local, rerun[current.meetingID]?.local != true
        {
            owed.insert(current.meetingID, at: 0)
        }
        queue = []
        rerun = [:]
        rerunAutomatic = []
        for id in owed where !sent.contains(id) { owe(id) }
    }

    /// The mark follows the writer chosen now, so nothing meant for this Mac is later sent to a provider.
    private func owe(_ id: Int64) {
        guard deps.settings.notesEnabled, let store = deps.library.store else { return }
        let provider = deps.settings.notesProviderSelection?.provider
        let previous = owing
        let markModel = deps.markAwaiting
        owing = Task {
            await previous?.value
            guard let provider else { return await markModel(store, id) }
            if let mark = NotesOwedMark.value(for: provider) { await AwaitingMarker.markOwed(store, id, mark: mark) }
        }
    }

    /// A job that stored its notes after the mark was made: the mark goes.
    private func forgetOwed(_ id: Int64) {
        guard let store = deps.library.store else { return }
        let previous = owing
        owing = Task {
            await previous?.value
            await AwaitingMarker.clear(store, id)
        }
    }

    /// Returns when the marks are written: the library must not close before.
    func owedMarksWritten() async { await owing?.value }

    /// What providers owe is taken once, before any of it is queued: neither a quit nor a crash while a job runs
    /// sends a transcript a second time. Sent only while notes are on, to the provider that was chosen when the mark
    /// was made: the choice as it is now is the consent.
    private func queueOwed() async {
        guard let store = deps.library.store else { return }
        let provider = deps.settings.notesEnabled ? deps.settings.notesProviderSelection?.provider : nil
        let owed = await AwaitingMarker.takeOwed(store, mark: provider.flatMap(NotesOwedMark.value))
        for id in owed {
            // Quitting came while the marks were read: what is not queued is owed again.
            if isStopped { owe(id) } else { enqueueArrival(Job(meetingID: id, requested: false)) }
        }
    }

    /// #295: the meetings that were waiting for the notes model when the app last ran wait again. Read before
    /// `refreshAvailability`, which queues them at once when the model is already on this Mac and ends the wait when
    /// notes are off or a provider is chosen.
    private func restoreAwaiting() async {
        guard deps.settings.notesEnabled, deps.settings.notesProviderSelection == nil,
            let store = deps.library.store
        else { return }
        let ids = await AwaitingMarker.read(store)
        guard !ids.isEmpty else { return }
        board.update { $0.awaitingModel.formUnion(ids) }
    }

    /// The plugin is switched off or the app quits: queued jobs are dropped, the running one is cancelled and
    /// has put its status back when this returns. A job that does not stop within `shutdownLimit` (a model
    /// load cannot be cancelled) is left to finish by itself: it finds the library closed and writes nothing,
    /// and the status it left `running` becomes `failed` at the next open (`NotesRecovery`).
    func shutDown() async {
        accepting = false
        queue = []
        rerun = [:]
        rerunAutomatic = []
        epoch += 1
        modelWatch?.cancel()
        modelWatch = nil
        jobTask?.cancel()
        worker?.cancel()
        let worker = worker
        _ = await Self.within(deps.shutdownLimit, sleep: deps.sleep) {
            await worker?.value
        }
        self.worker = nil
        jobTask = nil
        current = nil
        board.update {
            $0.phases = [:]
            $0.awaitingModel = []
        }
    }

    /// The library is closing or erased: the queue is dropped and the running job is cancelled, but the service
    /// keeps accepting jobs (the plugin may stay on after "Erase Data").
    func cancelJobs() {
        let dropped = queue.map(\.meetingID)
        queue = []
        if !dropped.isEmpty {
            board.update { for id in dropped { $0.phases[id] = nil } }
            deps.changed()
        }
        rerun = [:]
        rerunAutomatic = []
        jobTask?.cancel()
    }

    /// True when `operation` finished within `limit`; false when the limit came first (the operation is
    /// not waited for).
    private static func within(
        _ limit: Duration, sleep: @escaping @Sendable (Duration) async throws -> Void,
        _ operation: @escaping @Sendable () async -> Void
    ) async -> Bool {
        let outcome: ()? = try? await NotesDeadline.run(limit: limit, sleep: sleep) { phase in
            phase(.running)
            await operation()
        }
        return outcome != nil
    }

    /// Whether any job is queued or running (the model's file is in use then).
    var isBusy: Bool { current != nil || !queue.isEmpty }

    /// Re-reads the notes switch and whether the chosen model is downloaded (Settings calls it after a
    /// download, a removal or a change of the switch or the model).
    /// A built-in model that arrived queues the meetings that waited for it (notes on, no provider chosen). Notes
    /// switched off or a chosen provider end the wait: those meetings are no longer written by themselves (as when a
    /// provider job runs), so the model watch stops at its next look.
    func refreshAvailability() async {
        let enabled = deps.settings.notesEnabled
        if !enabled { stopAutomaticJobs() }
        // A chosen provider writes the notes, so the built-in model is not missing.
        let provider = deps.settings.notesProviderSelection != nil
        var installed = provider
        if !installed { installed = await deps.modelFile(deps.settings.builtInLLMModel) != nil }
        // Read again after the wait: the switch or the provider may have changed meanwhile.
        let waits = deps.settings.notesEnabled && deps.settings.notesProviderSelection == nil
        var arrived: [Int64] = []
        let changed = board.update {
            $0.enabled = enabled
            $0.modelMissing = !installed
            if !waits {
                $0.awaitingModel = []
            } else if installed, enabled, !provider {
                arrived = $0.awaitingModel.sorted()
                $0.awaitingModel = []
            }
        }
        if changed { deps.changed() }
        // The wait is over for good (notes off, or a provider writes them): forget it on disk too.
        if !waits, let store = deps.library.store { await AwaitingMarker.clear(store) }
        queueArrivals(arrived)
    }

    /// Automatic notes are off: the automatic jobs that wait are dropped and the one that sends to the provider is
    /// stopped. A job the user asked for goes on, and so does a request made during the stopped one. Nothing comes back
    /// by itself when the switch is turned on again.
    private func stopAutomaticJobs() {
        let waiting = queue.filter { !$0.requested }.map(\.meetingID)
        queue.removeAll { !$0.requested }
        for index in queue.indices { queue[index].alsoAutomatic = false }
        rerunAutomatic = []
        if let current, !current.requested {
            if rerun[current.meetingID]?.asked != true { rerun[current.meetingID] = nil }
            if runningSelection != nil { jobTask?.cancel() }
        }
        if !waiting.isEmpty {
            board.update { for id in waiting { $0.phases[id] = nil } }
            deps.changed()
        }
    }

    /// The meetings that waited for the model get their notes, oldest first, as automatic jobs (so the switch is
    /// read again when each one runs).
    private func queueArrivals(_ ids: [Int64]) {
        guard !ids.isEmpty else { return }
        deps.logger.notice("Notes model arrived: \(ids.count, privacy: .public) meetings queued")
        for id in ids { enqueueArrival(Job(meetingID: id, requested: false)) }
    }

    /// While a meeting of this session waits for the model, looks for its file every `modelWatchInterval`; ends when
    /// nothing waits any more, or at `shutDown`.
    private func watchForModel() {
        guard modelWatch == nil, accepting else { return }
        let epoch = epoch
        let interval = deps.modelWatchInterval
        let sleep = deps.sleep
        modelWatch = Task { [weak self] in
            while !Task.isCancelled {
                do { try await sleep(interval) } catch { return }
                guard let self, epoch == self.epoch else { return }
                await self.refreshAvailability()
                guard epoch == self.epoch else { return }
                if self.board.snapshot.awaitingModel.isEmpty {
                    self.modelWatch = nil
                    return
                }
            }
        }
    }

    // MARK: Requests

    /// A meeting just became `ready`.
    func meetingBecameReady(_ id: Int64) {
        guard deps.settings.notesEnabled else { return }
        guard !isStopped else { return owe(id) }
        enqueue(Job(meetingID: id, requested: false))
    }

    /// "Regeneruj notatki" (⌘R, the button of the meeting window); also for stale and failed notes.
    func regenerate(_ id: Int64) {
        enqueue(Job(meetingID: id, requested: true))
    }

    /// "Write on This Mac" after a failed provider job: the built-in model writes the notes of this meeting once.
    func writeOnThisMac(_ id: Int64) {
        board.update { $0.providerFailure = nil }
        deps.changed()
        enqueue(Job(meetingID: id, requested: true, local: true))
    }

    /// Writes the meeting of the running job again after it. A decision for this Mac and a request of the user are
    /// never given back.
    private func runAgain(_ id: Int64, local: Bool = false, asked: Bool = false) {
        var again = rerun[id] ?? Rerun()
        again.local = again.local || local
        again.asked = again.asked || asked
        rerun[id] = again
    }

    /// The provider choice changed (Use Local, another model; spec: "Powrót na Lokalnie" and "Zmiana modelu w
    /// trakcie zadania"). The running provider job is cancelled (the process group gets SIGTERM), its result is
    /// dropped and the meeting is written again once, with the choice as it is now. Notes are never put together
    /// from two models. What was already sent stays with the provider.
    func selectionChanged() {
        deps.selectionChanged()
        guard let started = runningSelection, let running = current,
            deps.settings.notesProviderSelection != started
        else { return }
        runAgain(running.meetingID)
        jobTask?.cancel()
    }

    /// A meeting may have been deleted or moved to Recently deleted: what runs or waits for it ends, and a job of
    /// another meeting goes on. The delete does not wait for this. When the library cannot say, nothing is stopped
    /// here; the authorization still asks before the next process.
    func libraryChanged() {
        guard accepting, isBusy, let store = deps.library.store else { return }
        let ids = Set(queue.map(\.meetingID) + [current?.meetingID].compactMap { $0 })
        Task { [weak self] in
            guard let live = await NotesLiveness.live(ids, in: store), let self, self.deps.library.store === store
            else { return }
            self.drop(ids.subtracting(live))
        }
    }

    private func drop(_ gone: Set<Int64>) {
        let waiting = queue.map(\.meetingID).filter(gone.contains)
        queue.removeAll { gone.contains($0.meetingID) }
        for id in gone {
            rerun[id] = nil
            rerunAutomatic.remove(id)
        }
        if !waiting.isEmpty {
            board.update { for id in waiting { $0.phases[id] = nil } }
            deps.changed()
        }
        if let current, gone.contains(current.meetingID) { jobTask?.cancel() }
    }

    private func enqueue(_ job: Job) {
        guard accepting else { return }
        if current?.meetingID == job.meetingID {
            // The user asked while the job runs: it is not a no-op, the notes are written again right after.
            if job.requested { runAgain(job.meetingID, local: job.local, asked: true) }
            // "Write on This Mac" while the job may be sending: it stops here, and the run after it sends nothing.
            if job.local, current?.local == false,
                runningSelection != nil || deps.settings.notesProviderSelection != nil
            {
                jobTask?.cancel()
            }
            return
        }
        if let waiting = queue.firstIndex(where: { $0.meetingID == job.meetingID }) {
            // The waiting job keeps its place; what either of the two asked for holds.
            queue[waiting].alsoAutomatic = queue[waiting].isAutomatic || job.isAutomatic
            queue[waiting].requested = queue[waiting].requested || job.requested
            queue[waiting].local = queue[waiting].local || job.local
            return
        }
        queue.append(job)
        setPhase(.queued, for: job.meetingID)
        if worker == nil { worker = Task { await self.drain() } }
    }

    /// A meeting whose notes waited for the model and whose model just arrived. When it is the running job (the
    /// model came while that job was saving its wait, #308), the drop is not a duplicate: the job is written again
    /// right after this one, and its wait stays on disk until then.
    private func enqueueArrival(_ job: Job) {
        guard accepting else { return }
        if current?.meetingID == job.meetingID {
            rerunAutomatic.insert(job.meetingID)
            return
        }
        enqueue(job)
    }

    private func drain() async {
        let epoch = epoch
        while !Task.isCancelled, epoch == self.epoch, !queue.isEmpty {
            let job = queue.removeFirst()
            current = job
            currentWrote = false
            let task = Task { await self.process(job) }
            jobTask = task
            await withTaskCancellationHandler {
                await task.value
            } onCancel: {
                task.cancel()
            }
            guard epoch == self.epoch else { return }
            jobTask = nil
            current = nil
            board.update { $0.phases[job.meetingID] = nil }
            deps.changed()
            let again = rerun.removeValue(forKey: job.meetingID)
            let automatic = rerunAutomatic.remove(job.meetingID) != nil
            // What was decided for this Mac holds for every run that follows from this job.
            let local = job.local || again?.local == true
            if again != nil || (automatic && local) {
                let requested = job.requested || again?.asked == true
                enqueue(
                    Job(
                        meetingID: job.meetingID, requested: requested, local: local,
                        alsoAutomatic: job.isAutomatic || automatic))
            } else if automatic {
                enqueue(Job(meetingID: job.meetingID, requested: false))
            }
        }
        if epoch == self.epoch { worker = nil }
    }

    private func setPhase(_ phase: NotesJobPhase, for id: Int64) {
        if board.update({ $0.phases[id] = phase }) { deps.changed() }
    }

    // MARK: One job

    private func process(_ job: Job) async {
        let epoch = epoch
        await run(job)
        // A wait that this job did not end again is not kept on disk. Not after `shutDown`: the board was emptied
        // on purpose, the wait must survive the restart (#295). Not while this meeting is written again right after
        // this job (the model arrived as the wait was being saved, #308): the re-run ends the wait. Not after
        // `stopAccepting`: the mark it made is for the next start.
        guard epoch == self.epoch, !isStopped, !board.snapshot.awaitingModel.contains(job.meetingID),
            !rerunAutomatic.contains(job.meetingID), let store = deps.library.store
        else { return }
        await AwaitingMarker.clear(store, job.meetingID)
    }

    private func run(_ job: Job) async {
        let id = job.meetingID
        guard let store = deps.library.store else { return }
        if !job.requested, !deps.settings.notesEnabled { return }
        guard let loaded = try? await deps.loadDocument(store, id), loaded.status == .ready
        else { return }
        guard !NotesUtterance.make(from: loaded, selfName: deps.settings.selfName).isEmpty else { return }

        // The writer is chosen here, for this job, from the settings as they are now, and the speaker names pass uses
        // the same one. The provider's authorization reads them again before every process.
        if !job.local, let selection = deps.settings.notesProviderSelection {
            await processWithProvider(job, selection: selection, document: loaded, store: store)
            return
        }

        let model = deps.settings.builtInLLMModel
        guard let file = await deps.modelFile(model) else {
            // Nothing is written: the notes stay as they were, and the library offers the download. Not for "Write on
            // This Mac": the run that follows an arrival goes by the setting.
            let waits = !job.requested || (job.alsoAutomatic && !job.local)
            if board.update({
                $0.modelMissing = true
                if waits { $0.awaitingModel.insert(id) }
            }) {
                deps.changed()
            }
            if waits { await deps.markAwaiting(store, id) }
            if job.requested { deps.openModels(model.id) }
            if !board.snapshot.awaitingModel.isEmpty { watchForModel() }
            return
        }
        var arrived: [Int64] = []
        let enabled = deps.settings.notesEnabled && deps.settings.notesProviderSelection == nil
        board.update {
            $0.modelMissing = false
            $0.awaitingModel.remove(id)
            if enabled {
                arrived = $0.awaitingModel.sorted()
                $0.awaitingModel = []
            }
        }
        queueArrivals(arrived)

        var configuration = NotesPipeline.Configuration()
        configuration.chunkTokens = deps.settings.notesChunkTokens
        configuration.reduceInputTokens = deps.settings.notesReduceInputTokens
        deps.configure(&configuration)

        // The speaker names first, on the notes' own model (a lease of its own, released before the notes take one:
        // the warm model is shared), so the notes see the names as speaker labels.
        var names = NotesModel(lease: deps.lease, runtime: deps.makeRuntime(), modelURL: file)
        names.mayStart = { [starts] in starts.isOpen }
        let namesLease = NotesLease(
            model: names,
            configuration: configuration, sleep: deps.sleep,
            onEvent: { [weak self] event in Task { @MainActor in self?.apply(event, to: id) } })
        guard let document = await refreshNames(of: loaded, generator: namesLease, store: store) else { return }
        let utterances = NotesUtterance.make(from: document, selfName: deps.settings.selfName)
        guard !utterances.isEmpty else { return }

        guard let previous = try? store.beginNotes(id) else { return }
        setPhase(.queued, for: id)

        var notes = NotesModel(lease: deps.lease, runtime: deps.makeRuntime(), modelURL: file)
        notes.mayStart = { [starts] in starts.isOpen }
        let pipeline = NotesPipeline(
            model: notes,
            configuration: configuration, sleep: deps.sleep)

        let outcome: Result<NotesResult, any Error>
        do {
            outcome = .success(
                try await pipeline.run(utterances: utterances, durationMs: document.durationMs) { [weak self] event in
                    Task { @MainActor in self?.apply(event, to: id) }
                })
        } catch {
            outcome = .failure(error)
        }
        let epoch = epoch
        if conclude(outcome, job: job, previous: previous, origin: .builtIn(model), store: store),
            epoch == self.epoch
        {
            runAgain(id)
        }
    }

    /// The notes written by the chosen provider: the whole-transcript track over `ProviderNotesGenerator`. No
    /// model file is needed and nothing falls back to the built-in model; an error ends the job as `failed`.
    private func processWithProvider(
        _ job: Job, selection: NotesProviderSelection, document loaded: MeetingDocument, store: MeetingsStore
    ) async {
        let id = job.meetingID
        let title = loaded.title.map(MeetingLibraryPresentation.visible)
        let startedAt = loaded.startedAt
        let settings = deps.settings
        let runner = deps.providerRunner
        let descriptor = MeetingsSettings.knownProviders.first(where: { $0.id == selection.provider })
        runningSelection = selection
        defer { runningSelection = nil }

        // Asked before every process of this job, the names pass and the check of a hand-picked binary included: the
        // app is not quitting, the meeting is still there, and for an automatic job the switch is still on.
        let requested = job.requested
        let mayStillSend: @Sendable () async -> Bool = { [starts] in
            let live = await NotesLiveness.isLive(id, in: store)
            return live && starts.isOpen && (requested || settings.notesEnabled)
        }

        let mayStart: @Sendable () -> Bool = { [starts] in starts.send(id) }

        var document = loaded
        if let runner, let descriptor {
            // The speaker names first, through the provider the notes go to (the user chose it: that is the consent
            // for the transcript, and the pass sends only excerpts of it). A generator of its own, so a failed pass
            // never shows as the notes' failure or changes the model the notes are marked with.
            let namesGenerator = ProviderNotesGenerator(
                runner: runner, selection: selection,
                inputBudgetTokens: descriptor.inputBudgetTokens(forModel: selection.model),
                currentSelection: { settings.notesProviderSelection }, mayStillSend: mayStillSend,
                mayStart: mayStart)
            guard let named = await refreshNames(of: loaded, generator: namesGenerator, store: store) else { return }
            document = named
        }
        let utterances = NotesUtterance.make(from: document, selfName: settings.selfName)
        guard !utterances.isEmpty else { return }

        guard let previous = try? store.beginNotes(id) else { return }
        board.update {
            $0.modelMissing = false
            $0.awaitingModel = []
            if $0.providerFailure?.meetingID == id { $0.providerFailure = nil }
        }
        setPhase(.mapping(done: 0, total: 1), for: id)

        guard let runner, let descriptor else {
            _ = try? store.settleNotes(id, status: .failed)
            deps.logger.error("Notes failed: no provider runner")
            deps.library.refreshCount()
            return
        }
        let reasons = ProviderFailureSink()
        let generator = ProviderNotesGenerator(
            runner: runner, selection: selection,
            inputBudgetTokens: descriptor.inputBudgetTokens(forModel: selection.model),
            currentSelection: { settings.notesProviderSelection }, mayStillSend: mayStillSend, mayStart: mayStart,
            onFailure: { reasons.record($0) },
            onExactModel: { reasons.recordModel($0) })
        var configuration = WholeNotesPipeline.Configuration()
        deps.configureWhole(&configuration)
        let pipeline = WholeNotesPipeline(generator: generator, configuration: configuration, sleep: deps.sleep)

        let owner = NotesUtterance.ownerNames(in: document, selfName: settings.selfName)
        let outcome: Result<NotesResult, any Error>
        do {
            outcome = .success(
                try await pipeline.run(utterances: utterances, owner: owner) { [weak self] event in
                    Task { @MainActor in self?.apply(event, to: id) }
                })
        } catch {
            outcome = .failure(error)
        }
        let epoch = epoch
        // The mark keeps the exact model the CLI reported; the alias when it reported none.
        var marked = selection
        if let exact = reasons.exactModel { marked.model = exact }
        let origin = Origin.provider(chosen: selection, marked: marked, promptFormat: generator.profile.promptFormat)
        if conclude(outcome, job: job, previous: previous, origin: origin, store: store), epoch == self.epoch {
            runAgain(id)
        }
        recordProviderFailure(outcome, reason: reasons.last, id: id, title: title, startedAt: startedAt, epoch: epoch)
    }

    /// The speaker names step of a job (spec `2026-11-25-meeting-speaker-names`, step 1.4b): the pass over the job's
    /// writer, the resolution and its write, all before `beginNotes`, so a changed label never marks the notes being
    /// written `stale`. Returns the document to write the notes from (read again when a name was written), or `nil`
    /// when the job was cancelled meanwhile (nothing of the job is written then). A pass that fails, runs out of
    /// time or finds nothing never stops the notes.
    private func refreshNames(
        of document: MeetingDocument, generator: any NotesGenerating, store: MeetingsStore
    ) async -> MeetingDocument? {
        guard document.speakerMode == .diarized else { return document }
        let id = document.id
        let epoch = epoch
        let settings = deps.settings
        // `notesEnabled` is "a notes job runs", not the switch: this job loads the model anyway, also for a
        // "Regenerate" with the switch off (orchestrator decision 2026-11-26). With the switch off no automatic job
        // is queued, so no model is loaded for names alone.
        // A `channels` meeting never gets here: `refresh` names only a diarized one.
        let conditions = SpeakerNamePass.Conditions(
            notesEnabled: true, namesFromConversation: settings.namesFromConversation)
        var configuration = SpeakerNamePass.Configuration()
        deps.configureNames(&configuration)
        let pass = SpeakerNamePass(
            generator: generator, configuration: configuration, sleep: deps.sleep, now: deps.namesNow)
        if conditions.notesEnabled, conditions.namesFromConversation {
            // Past the queue: with a provider, the excerpts may be on their way to it (D12).
            setPhase(.mapping(done: 0, total: 1), for: id)
        }
        let report = await MeetingSpeakerNames.refresh(
            store: store, document: document, selfName: settings.selfName, pass: pass, conditions: conditions)
        guard !Task.isCancelled, epoch == self.epoch else { return nil }
        guard let report else { return document }
        deps.trace?(.speakerNames(report.trace))
        deps.logger.notice(
            "Speaker names: pass \(report.pass.status.rawValue, privacy: .public), \(report.applied.values.reduce(0, +), privacy: .public) applied, \(report.suggested.values.reduce(0, +), privacy: .public) suggested, \(report.pass.elapsedMs, privacy: .public) ms, write \(report.written ? "written" : report.writeFailure?.rawValue ?? "none", privacy: .public)"
        )
        guard report.written else { return document }
        return (try? await MeetingLibraryIO.document(store: store, id: id)) ?? document
    }

    /// Remembers why a provider job wrote nothing, for the banner. A success, a cancellation and a refusal (the
    /// provider is no longer chosen) leave nothing; a job that ended `failed` or threw keeps its closed reason.
    private func recordProviderFailure(
        _ outcome: Result<NotesResult, any Error>, reason: ProviderJobFailure.Reason?, id: Int64, title: String?,
        startedAt: Date, epoch: Int
    ) {
        guard epoch == self.epoch else { return }
        let failed: ProviderJobFailure.Reason?
        switch outcome {
        case .failure(let error):
            if error is CancellationError || error is NotesGenerationRefusal {
                failed = nil
            } else if let error = error as? NotesFailure, error == .transcriptTooLong {
                failed = .tooLong
            } else {
                failed = reason ?? .other
            }
        case .success(let result):
            failed = result.status == .failed ? (reason ?? .other) : nil
        }
        let record = failed.map {
            ProviderJobFailure(reason: $0, meetingID: id, title: title, startedAt: startedAt)
        }
        if board.update({
            $0.providerFailure = record ?? ($0.providerFailure?.meetingID == id ? nil : $0.providerFailure)
        }
        ) {
            deps.changed()
        }
    }

    /// Who wrote the notes, as `conclude` records it: taken from the generator that wrote them, not from the
    /// settings at the time of the write.
    private enum Origin {
        case builtIn(LLMModel)
        /// `marked` carries the exact model the CLI reported, `chosen` the alias the user picked.
        case provider(chosen: NotesProviderSelection, marked: NotesProviderSelection, promptFormat: String)

        var stored: StoredNotesOrigin {
            switch self {
            case .builtIn: .builtIn
            case .provider(let chosen, _, _): .provider(chosen)
            }
        }
    }

    private func apply(_ event: NotesEvent, to id: Int64) {
        // A late event of a finished job must not bring its phase back.
        guard current?.meetingID == id else { return }
        switch event {
        case .waitingForModel: setPhase(.waitingForModel, for: id)
        case .map(let done, let total): setPhase(.mapping(done: done, total: total), for: id)
        case .reduce, .finishing: setPhase(.reducing, for: id)
        }
    }

    /// Writes what the job ended with. True when the notes were stored `stale` (a rename came while they were
    /// written) and must be written again.
    private func conclude(
        _ outcome: Result<NotesResult, any Error>, job: Job, previous: NotesStatus, origin: Origin,
        store: MeetingsStore
    ) -> Bool {
        let id = job.meetingID
        var again = false
        let logger = deps.logger
        switch outcome {
        case .failure(let error):
            if error is CancellationError {
                // Back to what it was; nothing partial is kept.
                _ = try? store.settleNotes(id, status: previous)
                logger.notice("Notes cancelled")
            } else if error is NotesGenerationRefusal {
                // Sending is no longer allowed: no retry, no partial notes, the earlier text and mark stay.
                _ = try? store.settleNotes(id, status: previous)
                logger.notice("Notes stopped: sending is no longer allowed")
            } else {
                _ = try? store.settleNotes(id, status: .failed)
                logger.error("Notes failed: \(String(describing: error), privacy: .public)")
            }
        case .success(let result):
            let status: NotesStatus
            switch result.status {
            case .ok: status = .ok
            case .partial: status = .partial
            case .failed: status = .failed
            }
            if status == .failed || result.markdown == nil {
                _ = try? store.settleNotes(id, status: status == .failed ? .failed : previous)
            } else if status == .partial, previous == .ok {
                // A worse result never replaces complete notes: they stay, and the status says the new run failed
                // ("Writing the notes failed. The notes below are from an earlier run.").
                _ = try? store.settleNotes(id, status: .failed)
                logger.notice("Partial notes were not stored over complete ones")
            } else {
                let promptVersion: String
                let modelID: String?
                let provider: String?
                let providerModel: String?
                switch origin {
                case .builtIn(let model):
                    (promptVersion, modelID, provider, providerModel) = (result.promptVersion, model.id, nil, nil)
                case .provider(_, let selection, let promptFormat):
                    (promptVersion, modelID, provider, providerModel) =
                        (promptFormat, nil, selection.provider.rawValue, selection.model)
                }
                let outcome =
                    (try? store.finishNotes(
                        id, markdown: result.markdown, status: status, promptVersion: promptVersion,
                        model: modelID, provider: provider, providerModel: providerModel,
                        droppedCount: result.droppedCount, generatedAt: deps.now())) ?? .discarded
                if outcome != .discarded {
                    currentWrote = true
                    if isStopped { forgetOwed(id) }
                }
                switch outcome {
                case .stored: deps.notesStored(id, origin.stored)
                case .storedStale:
                    // A speaker was renamed while the notes were written: write them again with the new names.
                    again = true
                    logger.notice("Notes finished after a rename; they are written again")
                case .discarded: logger.notice("Notes finished after the meeting changed; they were not stored")
                }
            }
            logger.notice(
                "Notes \(String(describing: result.status), privacy: .public): \(result.chunkCount, privacy: .public) chunks, \(result.verifiedPointCount, privacy: .public) points, \(result.droppedCount, privacy: .public) dropped, \(result.cutFromOtherCount, privacy: .public) not shown (the closing topic's bound)"
            )
        }
        deps.library.refreshCount()
        return again
    }
}

/// Which meetings are there: not deleted and not in Recently deleted.
private enum NotesLiveness {
    /// `nil` when the library cannot say. The read waits on a queue of its own, not on a thread of the cooperative
    /// pool: the database may be busy.
    static func live(_ ids: Set<Int64>, in store: MeetingsStore) async -> Set<Int64>? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: try? store.liveMeetings(among: ids))
            }
        }
    }

    /// `false` also when the library cannot say.
    static func isLive(_ id: Int64, in store: MeetingsStore) async -> Bool {
        await live([id], in: store)?.contains(id) ?? false
    }
}

/// `NotesService.libraryChanged` for a closure that is made before the service and may be called on any thread.
final class NotesServiceRelay: Sendable {
    private let target = Mutex<(@MainActor @Sendable () -> Void)?>(nil)

    func connect(_ action: @escaping @MainActor @Sendable () -> Void) { target.withLock { $0 = action } }

    func notify() {
        guard let action = target.withLock({ $0 }) else { return }
        Task { @MainActor in action() }
    }
}

/// Who wrote the notes that were just stored, for `NotesService.Dependencies.notesStored`.
enum StoredNotesOrigin: Equatable, Sendable {
    case builtIn
    /// The provider with the model as the user chose it (the alias, not the exact model of the note's mark).
    case provider(NotesProviderSelection)
}

/// Where `ProviderNotesGenerator` leaves the closed reason of the last provider error of a job: the pipeline retries
/// and swallows a failed attempt, so the reason cannot come back through its result.
final class ProviderFailureSink: Sendable {
    private let value = Mutex<ProviderJobFailure.Reason?>(nil)

    private let model = Mutex<String?>(nil)

    func record(_ reason: ProviderJobFailure.Reason) { value.withLock { $0 = reason } }
    func recordModel(_ id: String) { model.withLock { $0 = id } }
    var exactModel: String? { model.withLock { $0 } }
    var last: ProviderJobFailure.Reason? { value.withLock { $0 } }
}
