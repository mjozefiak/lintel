import Foundation
import LintelKit
import LintelProviders
import LintelSpeech
import LintelUI
import Synchronization
import os

/// Where the detection of each meeting stands, by its uuid, for readers on any thread: `ActionSource` answers it
/// while a view is drawn. Written by `ActionsService`; a meeting that is not in it was never looked at.
final class ActionsBoard: Sendable {
    private let state = Mutex<[String: ActionDetectionStatus]>([:])
    /// Why the last run of a meeting could not use its assistant; in memory only, until its next status.
    private let problems = Mutex<[String: ActionAssistantProblem]>([:])

    /// Meetings whose first search an earlier run left without an end, until their next status.
    private let interrupted = Mutex<Set<String>>([])

    func status(of uuid: String) -> ActionDetectionStatus { state.withLock { $0[uuid] ?? .none } }

    func set(_ status: ActionDetectionStatus, for uuid: String) {
        state.withLock { $0[uuid] = status }
        problems.withLock { $0[uuid] = nil }
        interrupted.withLock { _ = $0.remove(uuid) }
    }

    func isInterrupted(_ uuid: String) -> Bool {
        interrupted.withLock { $0.contains(uuid) } && status(of: uuid) == .none
    }

    func setInterrupted(_ uuids: Set<String>) { interrupted.withLock { $0 = uuids } }

    func problem(of uuid: String) -> ActionAssistantProblem? { problems.withLock { $0[uuid] } }

    /// After `set`, which forgets the one of an earlier run.
    func setProblem(_ problem: ActionAssistantProblem, for uuid: String) {
        problems.withLock { $0[uuid] = problem }
    }

    /// Another writer or model was chosen, so no reason of the earlier one holds. Says whether there was any.
    func forgetProblems() -> Bool {
        problems.withLock { problems in
            defer { problems = [:] }
            return !problems.isEmpty
        }
    }

    /// What the database says at the start; a status the service has set since stays, `none` too.
    func fill(_ stored: [String: ActionDetectionStatus]) {
        state.withLock { $0.merge(stored) { current, _ in current } }
    }

    func removeAll() {
        state.withLock { $0 = [:] }
        problems.withLock { $0 = [:] }
        interrupted.withLock { $0 = [] }
    }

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
        problems.withLock { for uuid in uuids { $0[uuid] = nil } }
    }
}

/// Where a search for actions goes, as the settings have it at one moment. A click takes it before its first wait,
/// and nothing is ordered once it is another: what was chosen while the meeting was read is not what was clicked.
struct ActionsDestination: Equatable, Sendable {
    /// The one of the click under way; the search it orders is held against it.
    @TaskLocal static var atClick: ActionsDestination?

    private let local: ActionsWriterResolver.Choice
    private let claude: ActionsWriterResolver.Choice
    /// The choice of Claude for the notes is the consent: it counts where no choice for actions names the writer.
    private let notesChoiceCovers: Bool

    init(settings: MeetingsSettings) {
        // `choice(for:)` reads the settings only.
        let resolver = ActionsWriterResolver(settings: settings, isReleased: true, modelFile: { _ in nil })
        local = resolver.choice(for: .local)
        claude = resolver.choice(for: .claude)
        notesChoiceCovers = settings.notesChoiceCoversActions(.current)
    }

    func isSame(as other: Self, for notes: ActionsWriterPolicy.NotesSource) -> Bool {
        switch notes {
        case .local: local == other.local
        case .claude:
            claude == other.claude && (claude.writer != .none || notesChoiceCovers == other.notesChoiceCovers)
        }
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
/// - Once a choice for actions was made or taken back, Claude and the user's server take by themselves only meetings
///   that ended after the last such change (`holdsBack`), also Claude named by the notes alone: an earlier one stays
///   at `needsWriter` until the user asks for it on its Actions tab (`findActions`), also after a restart. The model
///   on this Mac takes every one that waits in this start, whatever its age; an older one waits for its click
///   (`firstSearch`).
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
        /// Why Claude's program cannot be used (`ProviderCheck`, the look the notes have), `nil` when it can. Asked
        /// before a choice of Claude is stored and before a search that goes to it; nothing of a meeting goes with it.
        var assistantProblem: @Sendable (ProviderLane) async -> ActionAssistantProblem? = { _ in nil }
        /// The program's version was read and is older than the model of the actions needs: nothing is sent to it.
        var isTooOldForModel: @Sendable (ProviderLane) async -> Bool = { _ in false }

        /// Both answers about Claude's program from the one look at it (`ProviderCheck.report`).
        mutating func looksAtProgram(_ report: @escaping @Sendable (ProviderLane) async -> ProviderStatusReport) {
            assistantProblem = { ProviderCheck.actionsProblem(of: await report($0)) }
            isTooOldForModel = { ProviderCheck.isTooOldForActions(await report($0)) }
        }
        /// How often the file of the model and the choice are looked for while a meeting waits for a writer.
        var modelWatchInterval: Duration = .seconds(15)
        var isReleased = ActionsReleaseGate.enabled
        /// `ActionsBacklog.sendsLastDay`; a test sets it to check both answers.
        var sendsLastDay = ActionsBacklog.sendsLastDay
        /// `ClaudeNotesConsent.current`; a test sets it to check every answer.
        var notesConsent = ClaudeNotesConsent.current
        var now: @Sendable () -> Date = { Date() }
        var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
        /// How long `shutDown` waits for a job that does not stop.
        var shutdownLimit: Duration = .seconds(5)
        var changed: @Sendable () -> Void = {}
        /// The board changed without a job: a meeting came back from Recently deleted, or one went. Not `changed`, which
        /// also tells the service that the library changed.
        var boardChanged: @Sendable () -> Void = {}
        /// A run of this start stored at least one action for the meeting.
        var actionsStored: @MainActor (Int64) -> Void = { _ in }
        /// Where a test holds a job; never set in the app.
        var pause: @Sendable (Pause) async -> Void = { _ in }
        /// Where a test holds a start or a look after it read the statuses and before it fills the board; never set in
        /// the app.
        var statusesReadPause: @Sendable () async -> Void = {}
        var logger = Logger(subsystem: "com.lintelapp", category: "meetings")
        /// `ActionsWriterPolicy.isMacModelReleased`; a test sets it to hold both.
        var isMacModelReleased = ActionsWriterPolicy.isMacModelReleased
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
        /// The user asked for this meeting on its tab, while the settings named this writer: it is not held back.
        var isAsked = false
        /// Set by `enqueue`, later for a later job; see `drop`.
        var number = 0
    }

    /// A meeting of this start at `needsWriter`.
    private struct Waiting {
        /// The settings a writer was tried with and could not work: they are not tried again by themselves.
        var failed: ActionsWriterResolver.Choice?
        /// Like `Job.number`.
        var number: Int
        /// The number of the job that found no writer, else its own; 0 for a wait that began while the notes were
        /// off. One no newer than the last switching off of the notes goes to no provider by itself.
        var asOf: Int
    }

    let board = ActionsBoard()

    private let starts = JobStartGate()
    private let deps: Dependencies
    private var queue: [Job] = []
    /// Numbered like a job, when the notes were last found switched off; 0 while they never were.
    private var notesOffNumber = 0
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
    /// The card of Settings and the tab offer the model by the same switch the writer is named by.
    var isMacModelReleased: Bool { deps.isMacModelReleased }
    private var resolver: ActionsWriterResolver {
        ActionsWriterResolver(
            settings: deps.settings, isReleased: deps.isReleased, modelFile: deps.modelFile,
            notesConsent: deps.notesConsent, isMacModelReleased: deps.isMacModelReleased)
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
        // Before anything waits: a meeting that ended before the first start with the actions never goes by itself.
        if deps.isReleased { deps.settings.startNotesActions() }
        guard deps.isReleased, let store = deps.library.store else { return }
        let epoch = epoch
        let stored = await ActionsIO.statuses(in: store, asked: deps.settings.actionsWriterAsked)
        await deps.statusesReadPause()
        // The library closed (or opened again) while the read ran: what the old store said belongs to no open one.
        guard epoch == self.epoch, deps.library.store === store else { return }
        board.fill(stored)
        board.setInterrupted(Set(deps.settings.actionsSearching))
        // The meetings that waited for a writer when the service last ended: they run once one is named.
        let left = await ActionsIO.waitingForWriter(
            in: store, endedSince: deps.now().addingTimeInterval(-Self.restoredAge))
        guard epoch == self.epoch, deps.library.store === store else { return }
        for id in left where waiting[id] == nil { wait(for: id) }
    }

    /// How long after its end a meeting that waits for a writer is taken up again after a restart (spec, "Trigger").
    static let restoredAge: TimeInterval = 24 * 60 * 60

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
        // First searches that wait for their turn end here without one.
        let unstarted = (queue + Array(behindLateJob.values)).filter { $0.expected == .none }.map(\.meetingID)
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
        if let store = deps.library.store {
            for id in unstarted {
                if let state = await ActionsIO.state(id, in: store), state.status == .none {
                    deps.settings.setActionsSearching(state.uuid, true)
                }
            }
        }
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
            // The notes' model says nothing about the actions: a choice for them, else Claude on their own model.
            enqueue(Job(meetingID: meetingID, notes: .claude, choice: resolver.choice(for: .claude)))
        }
    }

    /// "Try Again" on a failed detection. `false` when it cannot run now: the meeting did not fail, its notes by Claude
    /// were written by somebody else than the writer chosen now, or a condition of every job is missing. With no
    /// writer for it the job ends at once and the meeting says `needsWriter`.
    func retry(_ meetingID: Int64) async -> Bool {
        let clicked = clickedDestination
        // A search that was interrupted never failed: the meeting is where it was before it.
        var expected = ActionsStatus.failed
        if let store = deps.library.store, let state = await ActionsIO.state(meetingID, in: store),
            state.status == .none, board.isInterrupted(state.uuid)
        {
            expected = .none
        }
        return await ask(meetingID, expected: expected, clicked: clicked) != nil
    }

    /// Whether the next meeting that ends is looked at by itself (`ActionSource.findsActionsOfNewMeetings`): the job
    /// its notes of now would queue, the writer the policy gives it and the hold by age. It reads only.
    func searchesNewMeetings() async -> Bool {
        guard deps.settings.notesEnabled,
            let notes = ActionsWriterResolver.notes(
                provider: deps.settings.notesProviderSelection?.provider.rawValue)
        else { return false }
        let job = Job(meetingID: 0, notes: notes, choice: resolver.choice(for: notes))
        guard mayRun(job), await resolver.writer(for: notes) != nil else { return false }
        // Asked again: the look for the model suspended. A meeting that ends later than every choice stands for the
        // next one.
        return mayRun(job) && !holdsBack(endedAt: .greatestFiniteMagnitude, choice: job.choice)
    }

    /// Who would look for the actions of a meeting that waits, if the user asked for it now: Claude or the user's
    /// server, when chosen. `nil` for every other meeting.
    func searchOffer(_ meetingID: Int64) async -> ActionAssistant? {
        guard deps.isReleased, let store = deps.library.store,
            let state = await ActionsIO.state(meetingID, in: store),
            state.status == .needsWriter, let notes = ActionsWriterResolver.notes(provider: state.notesProvider)
        else { return nil }
        var job = Job(meetingID: meetingID, notes: notes, choice: resolver.choice(for: notes), expected: .needsWriter)
        // What a click would queue: the switch of the notes does not hold that back.
        job.isAsked = true
        guard let assistant = Self.assistant(job.choice), mayRun(job),
            ActionsIO.fits(state, expected: job.expected, notes: notes), await resolver.writer(for: notes) != nil
        else { return nil }
        return assistant
    }

    /// The user's click on a meeting's tab: looks for its actions with the assistant the button named. `false` when
    /// that one is not chosen any more or the meeting does not wait. Throws `ActionAssistantProblem`, and queues
    /// nothing, when it is Claude and its program cannot be used.
    func findActions(_ meetingID: Int64, with assistant: ActionAssistant) async throws -> Bool {
        let clicked = clickedDestination
        if assistant == .anthropic {
            guard await searchOffer(meetingID) == assistant else { return false }
            let problem = await deps.assistantProblem(.followUp)
            try Task.checkCancellation()
            if let problem { throw problem }
        }
        return await ask(meetingID, expected: .needsWriter, only: assistant, clicked: clicked) != nil
    }

    /// The search a meeting's tab offers where none starts by itself: of a meeting that was never looked at (`none`),
    /// and of one that waits while the model on this Mac is chosen, which takes by itself only those that wait in this
    /// start (after a restart, the ones that ended in the last 24 h). The same conditions as any job, a transcript to
    /// read and somebody chosen who can look. While a search of it is queued or runs nothing is offered; the user's
    /// own one is answered as under way, and for the model on this Mac any. It reads only: nothing is sent or stored.
    func firstSearch(_ meetingID: Int64) async -> ActionFirstSearch? {
        guard deps.isReleased, let store = deps.library.store,
            let state = await ActionsIO.state(meetingID, in: store), state.hasTranscript,
            let notes = ActionsWriterResolver.notes(provider: state.notesProvider),
            ActionsIO.fits(state, expected: .none, notes: notes)
        else { return nil }
        let waitsForThisMac = state.status == .needsWriter && resolver.choice(for: notes).writer == .thisMac
        guard state.status == .none || waitsForThisMac else { return nil }
        let hasWriter = await resolver.writer(for: notes) != nil
        // Looked at after the last wait: notes stored meanwhile have queued their job by now.
        if let job = job(of: meetingID) {
            guard job.isAsked || waitsForThisMac, mayRun(job) else { return nil }
            return ActionFirstSearch(assistant: Self.assistant(job.choice), isUnderWay: true)
        }
        var next = Job(meetingID: meetingID, notes: notes, choice: resolver.choice(for: notes))
        next.isAsked = true
        // A job an earlier start left behind may still read this meeting.
        guard hasWriter, !running.contains(meetingID), mayRun(next) else { return nil }
        return ActionFirstSearch(assistant: Self.assistant(next.choice))
    }

    /// The user's click on that offer: looks once, with the one the tab offered (`nil`: the model on this Mac). `false`
    /// when that is not offered any more. Throws like `findActions`.
    func findFirstActions(_ meetingID: Int64, with assistant: ActionAssistant?) async throws -> Bool {
        let clicked = clickedDestination
        let offered = ActionFirstSearch(assistant: assistant)
        guard await firstSearch(meetingID) == offered else { return false }
        if assistant == .anthropic {
            let problem = await deps.assistantProblem(.followUp)
            try Task.checkCancellation()
            if let problem { throw problem }
        }
        return await ask(meetingID, expected: .none, first: offered, clicked: clicked) != nil
    }

    /// Claude, when it wrote a waiting meeting's notes and only the user's yes is missing for it to find actions: the
    /// choice for the notes does not cover them (`ClaudeNotesConsent`), no choice for actions was made and "Not now"
    /// was not answered. `nil` for every other meeting.
    func consentOffer(_ meetingID: Int64) async -> ActionAssistant? {
        guard deps.isReleased, deps.detector != nil, let store = deps.library.store,
            let state = await ActionsIO.state(meetingID, in: store),
            state.status == .needsWriter, ActionsWriterResolver.notes(provider: state.notesProvider) == .claude,
            ActionsIO.fits(state, expected: .needsWriter, notes: .claude), asksForNotesConsent
        else { return nil }
        return .anthropic
    }

    /// The question is asked only where the choice for the notes covers the notes alone; where the choice of the model
    /// is the consent, `searchNotice` tells instead.
    private var asksForNotesConsent: Bool {
        let settings = deps.settings
        return deps.notesConsent == .notesOnly && accepting && settings.actionsEnabled
            && settings.actionsWriterChoice == .none && !settings.actionsWriterAsked
            && settings.notesProviderSelection?.provider == .claudeCode
    }

    // MARK: The information about Claude and the actions

    /// Claude, while the user is to be told that it finds actions too, and then until they close that: it was chosen
    /// for the notes without words that name the actions (an earlier build, or the actions switched off at the
    /// choice). `nil` otherwise. Until the information was on screen nothing of a meeting goes to it for the actions.
    var searchNotice: ActionAssistant? {
        let settings = deps.settings
        // With the notes off no transcript goes by itself, so the information would not be true.
        guard accepting, deps.isReleased, deps.detector != nil, deps.notesConsent == .newChoicesCoverActions,
            settings.actionsEnabled, settings.notesEnabled, settings.namesClaudeByNotesAlone
        else { return nil }
        return switch settings.actionsNotice {
        case .dismissed: nil
        case .shown: .anthropic
        // A choice that already covers the actions was made under words that named them.
        case nil: settings.notesChoiceCoversActions(deps.notesConsent) ? nil : .anthropic
        }
    }

    /// The information is on screen, in a window that is shown: from now on the choice for the notes covers the
    /// actions. Only a meeting that ends after this moment goes by itself (`waited: 0`, 2026-12-28); one that waited
    /// and ended before it, however shortly, stays for "Find Actions".
    func searchNoticeWasShown() async {
        guard searchNotice != nil, deps.settings.actionsNotice == nil else { return }
        deps.settings.recordActionsNoticeShown(waited: 0)
        await writerChanged()
    }

    func dismissSearchNotice() {
        guard searchNotice != nil, deps.settings.actionsNotice != nil else { return }
        deps.settings.dismissActionsNotice()
        deps.boardChanged()
    }

    /// The user's yes on that question: it is the choice of Claude for actions, for this meeting and every later one
    /// (earlier ones go on waiting for their own click). `false`, and nothing is stored, when the question is not the
    /// meeting's any more. Throws `ActionAssistantProblem`, and stores nothing, when Claude cannot be used. So `false`
    /// and a throw always mean "nothing changed", which the screen may say.
    func allowActions(_ meetingID: Int64, with assistant: ActionAssistant, click: Int? = nil) async throws -> Bool {
        try await choose(meetingID, assistant, click: click) { await self.consentOffer($0) }
    }

    /// Claude, on a waiting meeting's tab, while nothing was chosen for the actions: the user may choose it there, under
    /// the list of what is sent. `nil` where the question of the notes (`consentOffer`) is asked instead, after "Not
    /// now", while a writer could take the meeting and for every other meeting. Also `nil` while Claude is the chosen
    /// writer of the notes and that choice is the consent: there is no separate choice to make then.
    func choiceOffer(_ meetingID: Int64) async -> ActionAssistant? {
        let isNotesChoice =
            deps.notesConsent == .newChoicesCoverActions
            && deps.settings.notesProviderSelection?.provider == .claudeCode
        guard deps.isReleased, deps.detector != nil, asksForChoice, !isNotesChoice, let store = deps.library.store,
            let state = await ActionsIO.state(meetingID, in: store), state.status == .needsWriter,
            let notes = ActionsWriterResolver.notes(provider: state.notesProvider),
            ActionsIO.fits(state, expected: .needsWriter, notes: notes),
            await consentOffer(meetingID) == nil, await resolver.writer(for: notes) == nil, asksForChoice
        else { return nil }
        return .anthropic
    }

    /// The user's choice of Claude there. Like `allowActions`.
    func chooseAssistant(_ meetingID: Int64, _ assistant: ActionAssistant, click: Int? = nil) async throws -> Bool {
        try await choose(meetingID, assistant, click: click) { await self.choiceOffer($0) }
    }

    /// Set while Claude is the only assistant the choice can name: the model on this Mac is not released, or this Mac
    /// has not the memory it needs.
    var onlyAssistant: ActionOnlyAssistant? {
        let settings = deps.settings
        guard !deps.isMacModelReleased || !settings.canRunActionsModel else { return nil }
        return ActionOnlyAssistant(
            notesOnThisMac: settings.notesEnabled && settings.notesProviderSelection == nil,
            memoryNeeded: deps.isMacModelReleased ? settings.actionsModel.minimumMemoryBytes >> 30 : nil)
    }

    /// "Not now" on that choice (I7), the card's own rule: also from a tab drawn before a later choice.
    func declineChoice() async {
        await declineChoiceAtOnce().value
    }

    /// The same for the click itself: stored before this returns, so nothing gets ahead of it. The returned task ends
    /// when the jobs and the screens have heard of it.
    func declineChoiceAtOnce() -> Task<Void, Never> {
        deps.settings.declineActions()
        return Task { await writerChanged() }
    }

    private var asksForChoice: Bool {
        let settings = deps.settings
        return accepting && settings.actionsEnabled && settings.actionsWriterChoice == .none
            && !settings.actionsWriterAsked
    }

    /// Stores the choice of Claude and looks for the meeting's actions, when `offer` still asks and Claude's program
    /// can be used. Both are asked before anything is stored, and the offer again after the look at the program: Back,
    /// another choice or the plugin going off meanwhile store nothing. Once the choice is stored the answer is `true`,
    /// also when this meeting's search cannot be queued (its notes changed just now): the meeting then waits, and its
    /// tab offers the search.
    private func choose(
        _ meetingID: Int64, _ assistant: ActionAssistant, click taken: Int?,
        offer: (Int64) async -> ActionAssistant?
    ) async throws -> Bool {
        // `taken` is the number of the click where the caller waited before it came here; else this call is the click.
        let click = taken ?? deps.settings.actionsClicks.add()
        guard assistant == .anthropic, await offer(meetingID) == assistant else { return false }
        let problem = await deps.assistantProblem(.followUp)
        try Task.checkCancellation()
        if let problem { throw problem }
        guard await offer(meetingID) == assistant else { return false }
        try Task.checkCancellation()
        guard deps.settings.setActionsWriterChoice(.claude, of: click) else { return false }
        // The click that chose is the one the search is for.
        let chosen = ActionsDestination(settings: deps.settings)
        await writerChanged()
        _ = await ask(meetingID, expected: .needsWriter, only: assistant, clicked: chosen)
        return true
    }

    /// Of the click under way (`MeetingActionSource` takes it before it reads the meeting), else of now.
    private var clickedDestination: ActionsDestination {
        ActionsDestination.atClick ?? ActionsDestination(settings: deps.settings)
    }

    /// Queues the job the user asked for on one meeting, while its search goes where it went at the click (`clicked`).
    /// `first` is the offer of a meeting nobody searched: its job is queued only while the settings name that one and
    /// no other job of the meeting waits or runs.
    private func ask(
        _ meetingID: Int64, expected: ActionsStatus, only: ActionAssistant? = nil, first: ActionFirstSearch? = nil,
        clicked: ActionsDestination
    ) async -> Job? {
        guard let store = deps.library.store, let state = await ActionsIO.state(meetingID, in: store),
            let notes = ActionsWriterResolver.notes(provider: state.notesProvider)
        else { return nil }
        // A click that names an assistant is no consent: with no writer now there is nothing to click for.
        if only != nil || first != nil, await resolver.writer(for: notes) == nil { return nil }
        // Asked after the last wait.
        guard clicked.isSame(as: ActionsDestination(settings: deps.settings), for: notes) else { return nil }
        var job = Job(meetingID: meetingID, notes: notes, choice: resolver.choice(for: notes), expected: expected)
        job.isAsked = true
        if let first {
            guard Self.assistant(job.choice) == first.assistant, self.job(of: meetingID) == nil else { return nil }
        }
        guard only == nil || Self.assistant(job.choice) == only, mayRun(job),
            ActionsIO.fits(state, expected: job.expected, notes: notes), enqueue(job)
        else { return nil }
        return job
    }

    /// What Settings → Meetings may say about notes written on this Mac: the choice a job for them is queued with.
    var reach: ActionsReach {
        guard deps.isReleased, deps.settings.actionsEnabled else { return .off }
        return switch Self.assistant(resolver.choice(for: .local)) {
        case .anthropic: .claude
        case .server: .server
        case nil: .noWriterOutside
        }
    }

    /// What the notes provider's notice and its list say about the actions.
    var notesChoiceActions: NotesChoiceActions {
        guard deps.isReleased, deps.settings.actionsEnabled else { return NotesChoiceActions() }
        let covers = deps.settings.notesChoiceCoversActions(deps.notesConsent)
        let writer = deps.settings.actionsWriterChoice
        // An earlier choice that is still to be told of the actions covers them once it was.
        let willCover = deps.notesConsent == .newChoicesCoverActions && !deps.settings.actionsWriterAsked
        let findsByClaude = writer == .claude || writer == .none && (covers || willCover)
        return NotesChoiceActions(
            saysNotesOnly: deps.notesConsent == .notesOnly, listsWhatActionsSend: findsByClaude,
            noticeNamesActions: Self.noticeNamesActions(writer: writer, covers: covers))
    }

    /// `notesChoiceActions.noticeNamesActions` as it reads right after a provider that is not chosen now is chosen:
    /// the same rule over what that choice records (`recordNotesProviderChoice`).
    var newChoiceNamesActions: Bool {
        guard deps.isReleased, deps.settings.actionsEnabled else { return false }
        let covers =
            !deps.settings.actionsWriterAsked
            && (deps.notesConsent == .everyChoiceCoversActions || newChoiceCoversActions)
        return Self.noticeNamesActions(writer: deps.settings.actionsWriterChoice, covers: covers)
    }

    /// Claude chosen for the actions looks whatever the choice for the notes covers, so the notice always names them.
    private nonisolated static func noticeNamesActions(
        writer: ActionsWriterPolicy.UserChoice, covers: Bool
    ) -> Bool {
        writer == .claude || writer == .none && covers
    }

    /// A provider chosen now is the consent for actions too: only where new choices cover both and the notice shown
    /// with the choice says so, which it does not while another writer of the actions is chosen. Never after "Not now".
    var newChoiceCoversActions: Bool {
        let writer = deps.settings.actionsWriterChoice
        return deps.notesConsent == .newChoicesCoverActions && deps.isReleased && deps.settings.actionsEnabled
            && !deps.settings.actionsWriterAsked && (writer == .none || writer == .claude)
    }

    /// A provider is about to be chosen for the notes, under the notice of this build.
    func recordNotesProviderChoice() {
        deps.settings.recordNotesProviderChoice(
            coversActions: newChoiceCoversActions, actionsReleased: deps.isReleased)
    }

    /// Why a waiting meeting, or one nobody searched, was not looked at by itself, where its age is the reason: the
    /// tab of the meeting says so beside the click that looks for its actions.
    func searchWait(_ meetingID: Int64) async -> ActionSearchWait? {
        guard deps.isReleased, let store = deps.library.store,
            let state = await ActionsIO.state(meetingID, in: store),
            state.status == .needsWriter || state.status == .none,
            let notes = ActionsWriterResolver.notes(provider: state.notesProvider)
        else { return nil }
        let choice = resolver.choice(for: notes)
        // Said only of the choice for the notes: a choice made for actions keeps its own words.
        guard choice.writer == .none, deps.notesConsent == .newChoicesCoverActions else { return nil }
        return ageHold(endedAt: state.endedAt, choice: choice)
    }

    /// Where the words would leave Lintel to with these settings; `nil` for the model on this Mac.
    private nonisolated static func assistant(_ choice: ActionsWriterResolver.Choice) -> ActionAssistant? {
        switch choice.writer {
        case .claude: .anthropic
        case .server: .server
        case .thisMac: nil
        // Without a choice the settings name a model only for notes by Claude.
        case .none: choice.claude == nil ? nil : .anthropic
        }
    }

    /// Whether a meeting that ended then waits for the user's click instead of going by itself where `choice` leads
    /// out of Lintel.
    private func holdsBack(endedAt: Double, choice: ActionsWriterResolver.Choice) -> Bool {
        ageHold(endedAt: endedAt, choice: choice) != nil
    }

    /// Why the age of a meeting holds it back, `nil` when it does not. A choice for actions of unknown time holds every
    /// meeting. Claude named by the choice for the notes alone (`ClaudeNotesConsent.newChoicesCoverActions`) takes
    /// nothing that ended before that choice, before the first start with the actions, or before the user was told
    /// (`searchNoticeWasShown`); with no such moment stored it takes nothing.
    private func ageHold(endedAt: Double, choice: ActionsWriterResolver.Choice) -> ActionSearchWait? {
        guard Self.assistant(choice) != nil else { return nil }
        if choice.writer == .none, deps.notesConsent == .newChoicesCoverActions {
            if let chosenAt = deps.settings.notesProviderChosenAt, endedAt <= chosenAt.timeIntervalSince1970 {
                return .olderThanChoice
            }
            if endedAt <= deps.settings.notesActionsSince?.timeIntervalSince1970 ?? .infinity {
                return .olderThanAutomaticSearch
            }
        }
        guard let chosenAt = deps.settings.actionsWriterChosenAt?.timeIntervalSince1970 else {
            return choice.writer != .none ? .olderThanAutomaticSearch : nil
        }
        // The last day goes only with a choice made under the consent that says so, never with a removal.
        let takesLastDay = deps.sendsLastDay && choice.writer != .none
        let isEarlier = takesLastDay ? endedAt < chosenAt - Self.restoredAge : endedAt <= chosenAt
        return isEarlier ? .olderThanChoice : nil
    }

    /// The provider choice changed: a running job for the earlier one is stopped (its process gets SIGTERM). A job
    /// whose writer the settings of the actions name (notes written on this Mac, or a choice for actions) takes the
    /// new one.
    ///
    /// A tab that still says why the earlier choice failed says only that the search failed.
    func selectionChanged() {
        renewJobs()
        dropWhatTheNotesSwitchStops()
        if let current, !mayRun(current) { jobTask?.cancel() }
        _ = board.forgetProblems()
        // Also with nothing on the board: who looks at the next meeting may be another now.
        deps.boardChanged()
    }

    /// With the notes off the jobs that would go to a provider by themselves are dropped, not held: switching the
    /// notes on again sends none of them.
    private func dropWhatTheNotesSwitchStops() {
        let settings = deps.settings
        guard !settings.notesEnabled else { return }
        notesOffNumber = nextNumber()
        queue.removeAll { Self.isStoppedByNotes($0, settings: settings) }
        if let next = again, Self.isStoppedByNotes(next, settings: settings) { again = nil }
        behindLateJob = behindLateJob.filter { !Self.isStoppedByNotes($0.value, settings: settings) }
    }

    /// A job that waits takes the writer the user chose for actions meanwhile, and the running one is queued again
    /// with it, so a change of the writer loses no meeting.
    private func renewJobs() {
        let resolver = resolver
        let hasChoice = resolver.settings.actionsWriterChoice != .none
        func follows(_ job: Job) -> Bool { job.notes == .local || hasChoice || job.choice.writer != .none }
        func renewed(_ job: Job) -> Job {
            var job = job
            if follows(job) {
                let choice = resolver.choice(for: job.notes)
                // The click was for the writer of that moment, not for another one.
                if choice != job.choice { job.isAsked = false }
                job.choice = choice
            }
            return job
        }
        queue = queue.map(renewed)
        again = again.map(renewed)
        behindLateJob = behindLateJob.mapValues(renewed)
        if let current, follows(current), !mayRun(current) { enqueue(renewed(current)) }
        // After "Not now" the choice for the notes names Claude no more, which the job's settings do not show: a search
        // that runs by that choice stops, and its meeting waits like the others.
        if let current, current.notes == .claude, current.choice.writer == .none,
            !resolver.settings.notesChoiceCoversActions(resolver.notesConsent), mayRun(current)
        {
            jobTask?.cancel()
            // A later job of this meeting that waits keeps its own settings.
            if again == nil { enqueue(current) }
        }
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

    private func wait(for meetingID: Int64, failed: ActionsWriterResolver.Choice? = nil, asOf: Int? = nil) {
        guard accepting else { return }
        let number = nextNumber()
        waiting[meetingID] = Waiting(
            failed: failed, number: number, asOf: deps.settings.notesEnabled ? asOf ?? number : 0)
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
            // A meeting that waited while the notes were off goes to no provider by itself, also once they are on
            // again: its tab has the click. It goes on waiting for the model on this Mac.
            if let entry = waiting[id], entry.asOf <= notesOffNumber,
                Self.assistant(resolver.choice(for: notes)) != nil
            {
                continue
            }
            // Notes being written again, or stale: their result queues the meeting by itself.
            guard state.hasCurrentNotes,
                !holdsBack(endedAt: state.endedAt, choice: resolver.choice(for: notes))
            else { continue }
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

    /// The job of this meeting that waits for its turn, is parked behind a late one or runs.
    private func job(of meetingID: Int64) -> Job? {
        if current?.meetingID == meetingID { return again ?? current }
        return queue.first { $0.meetingID == meetingID } ?? behindLateJob[meetingID]
    }

    private func nextNumber() -> Int {
        lastNumber += 1
        return lastNumber
    }

    /// What can stop a job without a look at the database or the disk.
    private func mayRun(_ job: Job) -> Bool {
        accepting && deps.isReleased && deps.detector != nil && Self.isWanted(job, resolver: resolver)
    }

    /// With the notes off nothing of a meeting goes to a provider by itself, as with the notes (`NotesService`): only
    /// for a search the user asked for. The model on this Mac is not held by that switch.
    private nonisolated static func isStoppedByNotes(_ job: Job, settings: MeetingsSettings) -> Bool {
        !settings.notesEnabled && !job.isAsked && assistant(job.choice) != nil
    }

    /// The switch is on, the settings name the writer they named when the job was queued, the switch of the notes does
    /// not stop it, and for notes by Claude without a choice for actions that choice of Claude, which is the consent,
    /// is still there.
    private nonisolated static func isWanted(_ job: Job, resolver: ActionsWriterResolver) -> Bool {
        resolver.isReleased && resolver.settings.actionsEnabled && resolver.choice(for: job.notes) == job.choice
            && !isStoppedByNotes(job, settings: resolver.settings)
            && (job.notes == .local || job.choice.writer != .none || job.choice.claude?.provider == .claudeCode)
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
        if earlier.choice == job.choice { job.isAsked = job.isAsked || earlier.isAsked }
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
        guard let claim = await ActionsIO.claim(id, expected: job.expected, notes: job.notes, in: store) else {
            await deps.pause(.claimFailed)
            return
        }
        // The one place that keeps an earlier meeting from going by itself, directly before anything of it can.
        let isHeld = !job.isAsked && holdsBack(endedAt: claim.endedAt, choice: job.choice)
        let writer = isHeld ? nil : resolver.writer(for: decision, notes: job.notes)
        let isWanted: @Sendable () -> Bool = { Self.isWanted(job, resolver: resolver) }
        guard let writer else {
            let end = await ActionsIO.waitForWriter(claim, in: store, isWanted: isWanted)
            log(end)
            show(shown(end.status), of: claim, in: store)
            if epoch == self.epoch, end.status == .needsWriter(asked: false) { wait(for: id, asOf: job.number) }
            return
        }
        waiting[id] = nil
        // A first search that Lintel closes under would leave no trace: it is remembered until it ends.
        if claim.previous == .none || claim.previous == .needsWriter {
            deps.settings.setActionsSearching(claim.uuid, true)
        }
        show(.finding, of: claim, in: store)
        deps.changed()

        let settings = deps.settings
        let isReleased = deps.isReleased
        let notes = job.notes
        // A search that goes to Claude looks at its program first, the way the notes do.
        var problem: ActionAssistantProblem?
        var isTooOld = false
        if case .provider = writer, !Task.isCancelled, mayRun(job) {
            problem = await deps.assistantProblem(.background)
            // Also said of a version nobody can read, which runs as before: only a read one is too old.
            if problem == .outdated { isTooOld = await deps.isTooOldForModel(.background) }
        }
        let outcome: Result<ActionsDetection, ActionsDetectionFailure>
        if Task.isCancelled || !mayRun(job) {
            outcome = .failure(.cancelled)
        } else if problem == .notInstalled || problem == .notSignedIn || isTooOld {
            // Nothing of the meeting goes to a program that cannot answer.
            outcome = .failure(.writerUnavailable)
        } else {
            outcome = await ActionsIO.detect(
                with: detector, ActionsMaterial(document: claim.document, selfName: settings.selfName),
                authorization: ActionsAuthorization(
                    writer: writer,
                    isOn: {
                        isReleased && settings.actionsEnabled && !Self.isStoppedByNotes(job, settings: settings)
                    },
                    currentWriter: { await resolver.writer(for: notes) },
                    isMeetingLive: { await ActionsIO.isLive(id, in: store) },
                    mayStart: { [starts] in starts.isOpen },
                    hasSameNotes: { await ActionsIO.notes(of: id, in: store) == claim.notes }))
        }
        // Whether the result is still wanted is asked at the write, not here: it may wait for the database.
        let end = await ActionsIO.conclude(
            outcome, of: claim, writer: writer, at: deps.now(), in: store, isWanted: isWanted)
        log(end)
        show(shown(end.status), of: claim, in: store)
        // It ended here. A search that the shutdown or the closing of the library cut off did not.
        if epoch == self.epoch, deps.library.store === store { deps.settings.setActionsSearching(claim.uuid, false) }
        if end.status == .failed, accepting, deps.library.store === store, case .failure(let failure) = outcome,
            let reason = Self.reason(of: failure, programProblem: problem)
        {
            board.setProblem(reason, for: claim.uuid)
        }
        if epoch == self.epoch, accepting, case .stored(let count, _) = end.outcome, count > 0 {
            deps.actionsStored(id)
        }
        // Also a waiting meeting whose job was stopped. A model that went away may come back; settings a writer could
        // not work with are not tried again by themselves.
        if epoch == self.epoch, end.status == .needsWriter(asked: false) {
            if case .needsWriter = end.outcome, case .server = writer {
                wait(for: id, failed: job.choice, asOf: job.number)
            } else {
                wait(for: id, asOf: job.number)
            }
        }
        // A job an earlier start left behind: nobody else announces its end.
        if epoch == self.epoch { lastEnd = (id, claim.notes, hasResult: end.hasResult) }
        if epoch != self.epoch, accepting { deps.changed() }
    }

    /// What the tab says about a failed run: the writer's own reason, or else what the look at its program found.
    private static func reason(
        of failure: ActionsDetectionFailure, programProblem: ActionAssistantProblem?
    ) -> ActionAssistantProblem? {
        switch failure {
        case .writerLimitReached: .limitReached
        case .writerModelNotAvailable: .modelNotAvailable
        case .writerUnavailable, .writerFailed: programProblem
        case .nothingToAsk, .cancelled, .notAuthorized, .writerMissing, .serverSilent, .timedOut, .unusableAnswer: nil
        }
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
enum ActionsIO {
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

    /// Empty also when the library cannot say.
    @concurrent static func waitingForWriter(in store: MeetingsStore, endedSince: Date) async -> [Int64] {
        await database { (try? store.meetingsWaitingForWriter(endedSince: endedSince)) ?? [] }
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
