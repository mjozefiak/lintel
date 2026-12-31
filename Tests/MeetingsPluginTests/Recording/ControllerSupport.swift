import Foundation
import LintelKit
import LintelSpeech
import LintelTestSupport
import LintelUI
import Synchronization
import Testing

@testable import MeetingsPlugin

/// A clock that moves only when the test says so. Sleepers wake in the order of their deadlines.
final class ManualClock: Clock, @unchecked Sendable {
    struct Instant: InstantProtocol {
        var offset: Duration

        func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
        func duration(to other: Instant) -> Duration { other.offset - offset }
        static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
    }

    private struct Waiter {
        let id: Int
        let deadline: Duration
        let continuation: CheckedContinuation<Void, Error>
    }

    private struct State {
        var now = Duration.zero
        var nextID = 0
        var waiters: [Waiter] = []
        var cancelled: Set<Int> = []
    }

    private let state = Mutex(State())

    var now: Instant { Instant(offset: state.withLock { $0.now }) }
    var minimumResolution: Duration { .milliseconds(1) }

    /// How many tasks are waiting on the clock.
    var sleepers: Int { state.withLock { $0.waiters.count } }

    /// How many tasks wait on the clock until `duration` from now. For one timer among others: the watchers of a
    /// recording register one after another, so `sleepers` passes through every number on the way.
    func sleepers(for duration: Duration) -> Int {
        state.withLock { state in state.waiters.filter { $0.deadline == state.now + duration }.count }
    }

    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        try Task.checkCancellation()
        let id = state.withLock { state -> Int in
            state.nextID += 1
            return state.nextID
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let action = state.withLock { state -> Result<Void, CancellationError>? in
                    if state.cancelled.remove(id) != nil { return .failure(CancellationError()) }
                    if deadline.offset <= state.now { return .success(()) }
                    state.waiters.append(Waiter(id: id, deadline: deadline.offset, continuation: continuation))
                    return nil
                }
                switch action {
                case .success?: continuation.resume()
                case .failure(let error)?: continuation.resume(throwing: error)
                // A sleeper that registers (on whatever thread the clock's async hop lands) is a change a test
                // waits for through `sleepers`; nothing else would wake it.
                case nil: ChangeSignal.fireFromAnywhere()
                }
            }
        } onCancel: {
            let waiter = state.withLock { state -> Waiter? in
                guard let index = state.waiters.firstIndex(where: { $0.id == id }) else {
                    state.cancelled.insert(id)
                    return nil
                }
                return state.waiters.remove(at: index)
            }
            if let waiter {
                waiter.continuation.resume(throwing: CancellationError())
                ChangeSignal.fireFromAnywhere()
            }
        }
    }

    func advance(by duration: Duration) {
        let due = state.withLock { state -> [Waiter] in
            state.now += duration
            let ready = state.waiters.filter { $0.deadline <= state.now }.sorted { $0.deadline < $1.deadline }
            state.waiters.removeAll { $0.deadline <= state.now }
            return ready
        }
        for waiter in due { waiter.continuation.resume() }
        if !due.isEmpty { ChangeSignal.fireFromAnywhere() }
    }
}

/// Wakes tests that wait for a change instead of polling for it. Fired by the HUD, the controller's phase and
/// the scripted sessions; a woken test re-checks its condition.
@MainActor
final class ChangeSignal {
    static let shared = ChangeSignal()
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func fire() {
        let current = waiters
        waiters = []
        for waiter in current { waiter.resume() }
    }

    func wait() async {
        await withCheckedContinuation { waiters.append($0) }
    }

    nonisolated static func fireFromAnywhere() {
        Task { @MainActor in shared.fire() }
    }
}

/// A one-way latch a test opens to let a scripted session go on.
final class Latch: Sendable {
    private struct State {
        var open = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }
    private let state = Mutex(State())

    func open() {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.open = true
            defer { state.waiters = [] }
            return state.waiters
        }
        for waiter in waiters { waiter.resume() }
    }

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumeNow = state.withLock { state -> Bool in
                if state.open { return true }
                state.waiters.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }
}

extension MeetingHUDState {
    /// What the pill says in words besides its time: the reminder, the countdown or a problem's line.
    var line: String? {
        let pill = pill()
        switch pill.live.first {
        case .words(let words): return words
        case .clock(let text, amber: true): return text
        default: return pill.text
        }
    }
}

/// Records what the HUD was asked to show.
@MainActor
final class RecordingHUD: HUDPresenter {
    private(set) var states: [MeetingHUDState] = []
    private(set) var hides = 0
    /// Whether a state is on the screen: shown and not hidden since.
    private(set) var isShowing = false
    /// How often "Hide Recording Message" reached the pill.
    private(set) var dismissedMessages = 0

    var last: MeetingHUDState? { states.last }

    var lastRecording: MeetingHUDState.Recording? {
        for state in states.reversed() {
            if case .recording(let recording) = state { return recording }
        }
        return nil
    }

    func show(_ state: MeetingHUDState) {
        states.append(state)
        isShowing = true
        ChangeSignal.shared.fire()
    }

    func hide() {
        hides += 1
        isShowing = false
        ChangeSignal.shared.fire()
    }

    func dismissMessage() {
        dismissedMessages += 1
        ChangeSignal.shared.fire()
    }
}

/// A recording the test drives by hand: it sends events and decides how `start()` and `finish()` end.
final class ScriptedSession: RecordingSession {
    struct Behaviour {
        var startError: (any Error)?
        var meetingID: Int64 = 7
        var outcome = MeetingSessionOutcome(result: .ready, meetingID: 7)
        /// `finish()` waits forever (a shutdown that does not complete in time).
        var hangsOnFinish = false
        /// Sent before anything else in `start()`.
        var eventsBeforeStart: [MeetingSessionEvent] = []
        /// `start()` waits for this latch (a slow start: spool, row, audio).
        var startLatch: Latch?
        /// `finish()` waits for this latch, then finishes normally (a slow processing).
        var finishLatch: Latch?
        /// `start()` sends `.finished` (and ends the stream) before it returns: the session ended while starting.
        var finishesDuringStart = false
        /// `finish()` returns the outcome but sends no `.finished`.
        var omitsFinished = false
        /// With `omitsFinished`: the stream still ends.
        var endsStreamWithoutFinished = true
    }

    let events: AsyncStream<MeetingSessionEvent>
    private let continuation: AsyncStream<MeetingSessionEvent>.Continuation
    private let counts = Mutex((starts: 0, finishes: 0, retries: 0))
    private let behaviour: Behaviour
    private let startReturned = Latch()

    init(_ behaviour: Behaviour = Behaviour()) {
        self.behaviour = behaviour
        (events, continuation) = AsyncStream.makeStream(of: MeetingSessionEvent.self, bufferingPolicy: .unbounded)
    }

    var startCount: Int { counts.withLock { $0.starts } }
    var finishCount: Int { counts.withLock { $0.finishes } }

    /// What the session still opens; the test begins and ends it.
    let openings = InputOpenings()
    func whenNoInputOpens(_ action: @escaping @Sendable () -> Void) { openings.whenNone(action) }

    func send(_ event: MeetingSessionEvent) { continuation.yield(event) }

    /// How many times "Try again" reached the session, and what it answers.
    var retryCount: Int { counts.withLock { $0.retries } }
    func answerRetries(with value: Bool) { retryAnswer.withLock { $0 = value } }
    private let retryAnswer = Mutex(false)

    private let captureStops = Mutex(0)
    var captureStopCount: Int { captureStops.withLock { $0 } }
    func stopCapture() async {
        captureStops.withLock { $0 += 1 }
    }

    func retryMicrophone() async -> Bool {
        counts.withLock { $0.retries += 1 }
        ChangeSignal.fireFromAnywhere()
        return retryAnswer.withLock { $0 }
    }

    func waitForStartToReturn() async { await startReturned.wait() }

    func start() async throws -> Int64 {
        defer { startReturned.open() }
        counts.withLock { $0.starts += 1 }
        ChangeSignal.fireFromAnywhere()
        for event in behaviour.eventsBeforeStart { continuation.yield(event) }
        await behaviour.startLatch?.wait()
        if let error = behaviour.startError { throw error }
        if behaviour.finishesDuringStart {
            continuation.yield(.stateChanged(.finishing))
            continuation.yield(.finished(behaviour.outcome))
            continuation.finish()
            return behaviour.meetingID
        }
        continuation.yield(.stateChanged(.recording))
        return behaviour.meetingID
    }

    func finish() async -> MeetingSessionOutcome {
        counts.withLock { $0.finishes += 1 }
        ChangeSignal.fireFromAnywhere()
        if behaviour.hangsOnFinish {
            try? await Task.sleep(for: .seconds(3600))
            return behaviour.outcome
        }
        await behaviour.finishLatch?.wait()
        if behaviour.omitsFinished {
            if behaviour.endsStreamWithoutFinished { continuation.finish() }
            return behaviour.outcome
        }
        continuation.yield(.stateChanged(.finishing))
        continuation.yield(.stateChanged(.processing))
        continuation.yield(.finished(behaviour.outcome))
        continuation.finish()
        return behaviour.outcome
    }
}

/// Waits until `condition` holds, woken by the HUD, the phase and the sessions instead of polling. `HangGuard` only
/// keeps a broken test from hanging: it lets a starved runner finish the work that is still queued.
@MainActor
func eventually(
    _ message: Comment = "condition", timeout: Duration = HangGuard.limit,
    sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: @MainActor () -> Bool
) async {
    var isHung = false
    let timer = Task { @MainActor in
        do { try await HangGuard.expire(after: timeout) } catch { return }
        isHung = true
        ChangeSignal.shared.fire()
    }
    while !condition(), !isHung {
        await ChangeSignal.shared.wait()
    }
    timer.cancel()
    #expect(condition(), message, sourceLocation: sourceLocation)
}

/// `eventually` for a condition nothing signals (the plugin lets a lingering controller go in a task of its
/// own): it looks again every 10 ms instead of sleeping until the timeout.
@MainActor
func eventuallyPolling(
    _ message: Comment = "condition", timeout: Duration = HangGuard.limit,
    sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: @MainActor () -> Bool
) async {
    let poller = Task { @MainActor in
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(10))
            ChangeSignal.shared.fire()
        }
    }
    await eventually(message, timeout: timeout, sourceLocation: sourceLocation, condition)
    poller.cancel()
}

/// The rigs one test built, for the `.endsControllerRigs` trait. It holds them until then, so no library of a rig
/// is let go while its test still runs.
final class ControllerRigs: Sendable {
    @TaskLocal static var current: ControllerRigs?
    private let rigs = Mutex<[ControllerRig]>([])

    func add(_ rig: ControllerRig) { rigs.withLock { $0.append(rig) } }
    func take() -> [ControllerRig] {
        rigs.withLock {
            defer { $0 = [] }
            return $0
        }
    }
}

/// Ends the rigs a test built once its body returns or throws. A controller can outlive its test: the task that ends
/// a recording holds it until the event stream is read out. Its release then closed the library's database on that
/// task's thread, which crashes (signal 11) when the process is already exiting. Put it on every suite that builds a
/// `ControllerRig`.
struct EndsControllerRigs: TestTrait, SuiteTrait, TestScoping {
    var isRecursive: Bool { true }

    func provideScope(
        for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void
    ) async throws {
        guard testCase != nil else { return try await function() }
        let rigs = ControllerRigs()
        let failure: (any Error)?
        do {
            try await ControllerRigs.$current.withValue(rigs) { try await function() }
            failure = nil
        } catch {
            failure = error
        }
        await MainActor.run { for rig in rigs.take() { rig.end() } }
        if let failure { throw failure }
    }
}

extension Trait where Self == EndsControllerRigs {
    static var endsControllerRigs: Self { EndsControllerRigs() }
}

/// The controller with fakes for everything it touches. Nothing real is captured, shown or stored.
@MainActor
final class ControllerRig {
    let harness: MeetingsHarness
    let library: MeetingsLibrary
    let hud = RecordingHUD()
    let authorizer: FakeAuthorizer
    let clock = ManualClock()
    let activity = MeetingActivity()
    let claim: RecordingClaim
    var lookup = SpeechModelLookup.ready(modelID: "parakeet-ultra", folder: URL(filePath: "/tmp/lintel-test-model"))
    var behaviour = ScriptedSession.Behaviour()
    private(set) var sessions: [ScriptedSession] = []
    private(set) var requests: [MeetingSessionRequest] = []
    private(set) var openedURLs: [URL] = []
    private(set) var settingsOpened = 0
    /// The packages `openModels` was called with.
    private(set) var modelsOpened: [String?] = []
    private(set) var changes = Shared(0)
    private(set) var controller: MeetingController!
    private var markers = 0

    var session: ScriptedSession? { sessions.last }

    init(
        settings: [String: SettingValue] = [:], access: MicrophoneAccess = .granted,
        keychainError: KeychainError? = nil,
        shutdownTimeout: Duration = .seconds(5), observer: (any MeetingRecordingObserver)? = nil,
        hudObserver: @escaping @MainActor (MeetingHUDState?) -> Void = { _ in },
        meetingRegistered: @escaping @MainActor (Int64) -> Void = { _ in },
        userEnded: @escaping @MainActor () -> Void = {},
        recordingDiscarded: @escaping @MainActor (Bool) -> Void = { _ in },
        takesRefusal: @escaping @MainActor (MeetingHUDState.Problem) -> Bool = { _ in false },
        claim: RecordingClaim = RecordingClaim(), sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        self.claim = claim
        harness = try MeetingsHarness(settings: settings)
        library = harness.library()
        authorizer = FakeAuthorizer(access)
        harness.keychain.failReads(with: keychainError)
        library.open()
        let changes = changes
        controller = MeetingController(
            .init(
                library: library, settings: harness.meetingsSettings, authorizer: authorizer, activity: activity,
                speechModel: { [unowned self] in self.lookup },
                makeSession: { [unowned self] request in
                    let session = ScriptedSession(self.behaviour)
                    self.sessions.append(session)
                    self.requests.append(request)
                    return session
                }, hud: hud, clock: clock, usesAssistiveTechnology: { [unowned self] in self.assisted },
                openSettings: { [unowned self] in self.settingsOpened += 1 },
                openURL: { [unowned self] url in self.openedURLs.append(url) },
                openModels: { [unowned self] id in self.modelsOpened.append(id) },
                changed: { changes.update { $0 += 1 } }, shutdownTimeout: shutdownTimeout,
                stateChanged: { ChangeSignal.shared.fire() }, hudObserver: hudObserver,
                openMeeting: { [unowned self] id in self.opened.append(id) },
                userEnded: userEnded, recordingDiscarded: recordingDiscarded,
                meetingRegistered: meetingRegistered, takesRefusal: takesRefusal,
                recordingObserver: observer,
                claim: claim))
        if let rigs = ControllerRigs.current {
            rigs.add(self)
        } else {
            Issue.record(
                "A ControllerRig needs the .endsControllerRigs trait on its suite, which closes its library.",
                sourceLocation: sourceLocation)
        }
    }

    /// The end of the test. The database is closed here, on the test's own time: a task that still holds the
    /// controller releases a closed one, whenever it gets to it.
    func end() { library.close() }

    /// Starts and waits until the recording runs.
    /// The meetings a button of the pill asked to open.
    var opened: [Int64] = []
    /// VoiceOver or Switch Control "runs"; never asked of the test machine.
    var assisted = false

    func startRecording() async {
        controller.start()
        await eventually("recording") { controller.phase == .recording }
    }

    /// Sends a marker event and waits until the controller has shown it: everything the session sent before is
    /// handled by then (one ordered stream).
    func drainEvents(through session: ScriptedSession? = nil) async {
        markers += 1
        let marker = 100_000 + markers
        let target = session ?? self.session
        target?.send(.elapsed(seconds: marker))
        await eventually("the marker event") { hud.lastRecording?.elapsedSeconds == marker }
    }

    /// Advances the clock and waits until the microphone watcher has checked once more.
    func advanceMicrophoneCheck(by duration: Duration) async {
        let before = controller.microphoneChecks
        clock.advance(by: duration)
        await eventually("the microphone check") { controller.microphoneChecks > before }
    }

    /// Advances the clock and waits until `firing` controller timers have run out because of it.
    func advance(by duration: Duration, firing: Int) async {
        let before = controller.watcherFirings
        await eventually("the timers are waiting") { clock.sleepers >= firing }
        clock.advance(by: duration)
        await eventually("\(firing) timer(s) fire") { controller.watcherFirings >= before + firing }
    }
}
