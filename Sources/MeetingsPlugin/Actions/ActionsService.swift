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
        state.withLock { $0[uuid] = status == .none ? nil : status }
    }

    /// What the database says at the start; a status the service has set since stays.
    func fill(_ stored: [String: ActionDetectionStatus]) {
        state.withLock { $0.merge(stored) { current, _ in current } }
    }

    func removeAll() { state.withLock { $0 = [:] } }
}

/// Looks for the follow-ups of a meeting once its notes are stored (spec `2026-12-09-post-meeting-actions`,
/// Detection). It owns the queue; one job runs at a time.
///
/// - `notesStored` is the only automatic way in, and a job is queued only while the release gate and
///   `plugins.meetings.actionsEnabled` are on, a detector exists and the writer of the notes is the one chosen now.
///   Notes written on this Mac queue nothing: their writer policy is step 1.6.
/// - Before it starts, a job is checked again against the settings and the meeting's row: live, `ready`, notes
///   current, not detected yet. A job that fails a check is dropped and writes nothing.
/// - `actions_status` goes `none` (a retry: `failed`) → `running` → `ok` / `empty` / `failed`. A job that is
///   cancelled (the plugin goes off, the app quits, the meeting is deleted, the writer or the switch changes) puts the
///   earlier status back and stores no action.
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
        var logger = Logger(subsystem: "com.lintelapp", category: "meetings")
    }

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
    /// Notes stored again for the running job's meeting. The job after it ends at its first check when the running one
    /// stored a result.
    private var again: Job?
    /// Bumped by `shutDown`: a job that did not stop in time must not touch the state of a later start.
    private var epoch = 0
    private var accepting = false

    init(_ dependencies: Dependencies) {
        deps = dependencies
    }

    var isReleased: Bool { deps.isReleased }
    var isBusy: Bool { current != nil || !queue.isEmpty }
    var queuedMeetings: [Int64] { queue.map(\.meetingID) }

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

    /// A meeting may have been deleted or moved to Recently deleted: its jobs end. Without jobs it does nothing.
    /// The look that began last replaces an earlier one, so it always sees the latest change; a job queued after it
    /// is checked when it starts.
    func libraryChanged() {
        guard isBusy, let store = deps.library.store else { return }
        let ids = Set(queue.map(\.meetingID) + [current?.meetingID].compactMap { $0 })
        liveCheck?.cancel()
        liveCheck = Task { [weak self] in
            guard let live = await ActionsIO.live(ids, in: store), !Task.isCancelled else { return }
            self?.drop(ids.subtracting(live))
        }
    }

    private func drop(_ gone: Set<Int64>) {
        queue.removeAll { gone.contains($0.meetingID) }
        if let current, gone.contains(current.meetingID) { jobTask?.cancel() }
        if let again, gone.contains(again.meetingID) { self.again = nil }
    }

    /// What can stop a job without a look at the database.
    private func mayRun(_ job: Job) -> Bool {
        accepting && deps.isReleased && deps.detector != nil && deps.settings.actionsEnabled
            && deps.settings.notesProviderSelection == job.writer.selection
    }

    @discardableResult
    private func enqueue(_ job: Job) -> Bool {
        guard mayRun(job) else { return false }
        if current?.meetingID == job.meetingID {
            again = job
            return true
        }
        guard !queue.contains(where: { $0.meetingID == job.meetingID }) else { return true }
        queue.append(job)
        if worker == nil { worker = Task { await self.drain() } }
        return true
    }

    // MARK: One job

    private func drain() async {
        let epoch = epoch
        while epoch == self.epoch, !queue.isEmpty {
            let job = queue.removeFirst()
            current = job
            let task = Task { await self.process(job) }
            jobTask = task
            await task.value
            guard epoch == self.epoch else { return }
            jobTask = nil
            current = nil
            if let next = again {
                again = nil
                enqueue(next)
            }
            deps.changed()
        }
        if epoch == self.epoch { worker = nil }
    }

    private func process(_ job: Job) async {
        guard mayRun(job), let detector = deps.detector, let store = deps.library.store else { return }
        let epoch = epoch
        let id = job.meetingID
        guard let begun = await ActionsIO.begin(id, expected: job.expected, writer: job.writer, in: store) else {
            return
        }
        if epoch == self.epoch { board.set(.finding, for: begun.uuid) }
        deps.changed()

        let settings = deps.settings
        let isReleased = deps.isReleased
        let outcome: Result<ActionsDetection, ActionsDetectionFailure>
        if Task.isCancelled || !mayRun(job) {
            outcome = .failure(.cancelled)
        } else {
            outcome = await ActionsIO.detect(
                with: detector, ActionsMaterial(document: begun.document, selfName: settings.selfName),
                authorization: ActionsAuthorization(
                    writer: job.writer, isOn: { isReleased && settings.actionsEnabled },
                    currentSelection: { settings.notesProviderSelection },
                    isMeetingLive: { ((try? store.liveMeetings(among: [id])) ?? []).contains(id) }))
        }
        // A result that arrives after the job was stopped, or for another writer than the one chosen now, is dropped.
        let wanted = !Task.isCancelled && epoch == self.epoch && mayRun(job)
        let end = await ActionsIO.conclude(
            wanted ? outcome : .failure(.cancelled), of: id, begun: begun, writer: job.writer, at: deps.now(),
            in: store)
        log(end)
        guard epoch == self.epoch, deps.library.store === store else { return }
        board.set(end.status, for: begun.uuid)
    }

    private func log(_ end: ActionsIO.End) {
        switch end.outcome {
        case .stored(let count, let isPartial):
            deps.logger.notice("Actions found: \(count, privacy: .public)")
            if isPartial { deps.logger.notice("Actions: the answer was cut, some may be missing") }
        case .putBack: deps.logger.notice("Actions: the job was stopped")
        case .failed(let code): deps.logger.error("Actions failed: \(code, privacy: .public)")
        }
    }
}

/// The blocking parts of a job, off the main actor.
private enum ActionsIO {
    struct Begun: Sendable {
        var uuid: String
        var previous: ActionsStatus
        var document: MeetingDocument
    }

    struct End: Sendable {
        enum Outcome: Sendable {
            case stored(Int, isPartial: Bool)
            case putBack
            /// A closed code, never an error's text.
            case failed(String)
        }

        var outcome: Outcome
        var status: ActionDetectionStatus
    }

    @concurrent static func statuses(in store: MeetingsStore) async -> [String: ActionDetectionStatus] {
        let stored = (try? store.detectionSummaries()) ?? []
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
        try? store.liveMeetings(among: ids)
    }

    @concurrent static func canStart(
        _ id: Int64, expected: ActionsStatus, writer: ActionsWriter, in store: MeetingsStore
    ) async -> Bool {
        candidate(id, expected: expected, writer: writer, in: store) != nil
    }

    private static func candidate(
        _ id: Int64, expected: ActionsStatus, writer: ActionsWriter, in store: MeetingsStore
    ) -> DetectionCandidate? {
        guard let candidate = try? store.detectionCandidate(id), candidate.isLive, candidate.hasCurrentNotes,
            candidate.status == expected, candidate.notesProvider == writer.selection.provider.rawValue
        else { return nil }
        return candidate
    }

    /// Checks the meeting and marks it `running`; `nil` when the job must not start, and then nothing was written.
    @concurrent static func begin(
        _ id: Int64, expected: ActionsStatus, writer: ActionsWriter, in store: MeetingsStore
    ) async -> Begun? {
        guard !Task.isCancelled, let candidate = candidate(id, expected: expected, writer: writer, in: store),
            let document = try? store.loadDocument(id: id), !document.segments.isEmpty,
            let previous = try? store.beginDetection(id)
        else { return nil }
        return Begun(uuid: candidate.uuid, previous: previous, document: document)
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

    /// Settles the meeting whatever the job ended with, also in a cancelled task.
    @concurrent static func conclude(
        _ result: Result<ActionsDetection, ActionsDetectionFailure>, of id: Int64, begun: Begun, writer: ActionsWriter,
        at date: Date, in store: MeetingsStore
    ) async -> End {
        let outcome: End.Outcome
        switch result {
        case .success(let detection) where detection.isPartial && detection.actions.isEmpty:
            // "No actions" would be a claim about words nobody read; a failed detection can be tried again.
            outcome = .failed("answerCut")
        case .success(let detection):
            do {
                let stored = try store.finishDetection(
                    id, actions: detection.actions, writer: writer.mark, promptVersion: detection.promptVersion,
                    at: date)
                // `nil`: the meeting went away or to Recently deleted meanwhile.
                outcome = stored.map { .stored($0.count, isPartial: detection.isPartial) } ?? .putBack
            } catch ActionStoreError.evidenceNotOfMeeting {
                // The speakers were assigned again while the job ran: the result points at speakers that are gone.
                outcome = .failed("evidenceChanged")
            } catch {
                outcome = .failed("notStored")
            }
        case .failure(.cancelled), .failure(.notAuthorized): outcome = .putBack
        case .failure(let failure): outcome = .failed(failure.rawValue)
        }
        switch outcome {
        case .stored: break
        case .putBack: _ = try? store.settleDetection(id, as: settlement(begun.previous))
        case .failed: _ = try? store.settleDetection(id, as: .failed)
        }
        let now = (try? store.detectionSummaries(of: id))?.first
        return End(outcome: outcome, status: now.map { status($0.status, count: $0.count) } ?? .none)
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
