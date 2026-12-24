import Foundation
import LintelAudio
import LintelCore
import LintelKit
import LintelSpeech
import Synchronization
import os

/// What `MeetingController` needs from one recording. `MeetingSession` is the real one; tests script a fake.
protocol RecordingSession: Sendable {
    var events: AsyncStream<MeetingSessionEvent> { get }
    func start() async throws -> Int64
    func finish() async -> MeetingSessionOutcome
    /// Closes every input and writes the audio out, without waiting for the transcript.
    func stopCapture() async
    /// Starts a microphone that is not recording again. Returns whether it records now.
    @discardableResult func retryMicrophone() async -> Bool
}

extension RecordingSession {
    @discardableResult func retryMicrophone() async -> Bool { false }
    func stopCapture() async {}
}

extension MeetingSession: RecordingSession {}

/// Everything the factory needs to build a recording. Real audio sources, the lease and the finalizer hook are
/// chosen by the factory; the controller only decides what to record.
struct MeetingSessionRequest {
    let store: MeetingsStore
    let keys: MeetingKeys
    let spool: SpoolStorage
    let modelID: String
    let modelFolder: URL
    /// False records the system audio only (the microphone was denied and the user chose to go on).
    let recordsMicrophone: Bool
    let recordsSystemAudio: Bool
    /// The app whose suggestion the user accepted, stored as `meeting.source_bundle_id`. `nil` for a recording
    /// started any other way.
    var sourceBundleID: String?
}

/// Where the speech model for the next recording is.
enum SpeechModelLookup: Equatable, Sendable {
    case ready(modelID: String, folder: URL)
    case missing
    /// A folder the user chose is gone.
    case unavailable
}

/// Runs a recording from the shortcut to the saved meeting (spec: Proposed Solution): the library check, the
/// model check, the microphone permission, the session, the HUD and the bookkeeping around it. Everything it
/// touches comes in through `Dependencies`, so the whole flow runs in tests with fakes.
///
/// Guarantees when the app quits or the plugin is switched off while recording (`shutDown()`): the session is
/// asked to finish, which closes the spool and writes what was heard; the controller waits for it at most
/// `shutdownTimeout`. A meeting that was not finished in time stays `processing` (or `recording`, if the
/// process dies before even that) and its spool is kept; the next start of the library turns it into
/// `incomplete` or resumes it (`RecoveryJob`), so at most the last ~2 s of audio (one spool frame) and the
/// text of segments not yet written are lost.
@MainActor
final class MeetingController {
    struct Dependencies {
        var library: MeetingsLibrary
        var settings: MeetingsSettings
        var authorizer: any MicrophoneAuthorizer
        var activity: MeetingActivity
        var speechModel: @MainActor () async -> SpeechModelLookup
        var makeSession: @MainActor (MeetingSessionRequest) -> any RecordingSession
        var hud: any HUDPresenter
        var clock: any Clock<Duration>
        var openSettings: @MainActor () -> Void
        var openURL: @MainActor (URL) -> Void
        /// `PluginContext.openModels`: where the HUD's model problems lead (the speech model's download).
        var openModels: @MainActor (_ packageID: String?) -> Void = { _ in }
        var changed: @Sendable () -> Void = {}
        var logger = Logger(subsystem: "com.lintelapp", category: "meetings")
        /// How long the consent reminder stays on the HUD.
        var consentDuration: Duration = .seconds(8)
        /// Where "Copy message" puts the consent sentence (`PluginContext.pasteboard`); nil = nothing to copy to.
        var pasteboard: (any PasteboardClient)?
        /// The time stored when the sentence is copied.
        var now: @MainActor () -> Date = { Date() }
        /// How long the system track may stay silent before the HUD says so (spec: 20 s).
        var silentSystemAfter: Duration = .seconds(20)
        /// How long the microphone track may deliver only digital silence before the HUD says so.
        var silentMicrophoneAfter: Duration = .seconds(10)
        /// Measures how long switching off waits for the recording's inputs (`stopCapture(within:)`).
        var captureStopClock: any Clock<Duration> = ContinuousClock()
        /// How long `shutDown()` waits for a running recording to finish.
        var shutdownTimeout: Duration = .seconds(20)
        /// How long a stop waits for the session's own `.finished` event after `finish()` returned, before it
        /// concludes from the returned outcome.
        var finishGrace: Duration = .seconds(2)
        /// Told about every change of the phase and every ignored late `start()` (tests wait on it instead of
        /// polling).
        var stateChanged: @MainActor () -> Void = {}
        /// Told every state the HUD shows, and `nil` when it is hidden (the plugin's live recorder maps it to
        /// the Notes window's `LiveRecordingStatus`; it changes nothing here).
        var hudObserver: @MainActor (MeetingHUDState?) -> Void = { _ in }
        /// Told the meeting's row id once the recording really started (the session is up and the row is
        /// registered): the HUD shows `recording` before that, and a session whose start fails never gets here.
        var meetingRegistered: @MainActor (Int64) -> Void = { _ in }
        /// The meeting detector (Phase 3), told when a recording runs, how loud it is and when it ends.
        var recordingObserver: (any MeetingRecordingObserver)?
        /// Who is recording, app-wide. A meeting takes it with or without a microphone and is refused only while
        /// a voice note records.
        var claim: RecordingClaim = .shared
    }

    enum Phase: Equatable {
        case idle
        /// The checks run or the session is starting.
        case preparing
        /// The microphone is denied and the HUD asks whether to record the system audio only.
        case awaitingMicrophoneDecision
        case recording
        /// Stopping and processing; a new recording waits for it.
        case finishing
    }

    /// A level above this on the system track counts as sound (permission denied gives exact zeros).
    static let signalThreshold: Float = 0.0001
    private static let microphonePrivacyURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")

    private let deps: Dependencies
    private(set) var phase = Phase.idle {
        didSet { if phase != oldValue { deps.stateChanged() } }
    }
    /// One per recording attempt. A task of an earlier attempt (a slow `start()`, a permission prompt that
    /// returns late) must not touch the state of a later one.
    private var runToken = 0
    private var finishTask: Task<Void, Never>?
    /// Set by `stopCapture()`: nothing is recorded any more.
    private var isCaptureStopped = false
    /// How often a `start()` returned after its attempt was over (tests).
    private(set) var ignoredStaleStarts = 0
    /// How many watcher timers ran out (tests wait on it instead of sleeping).
    private(set) var watcherFirings = 0
    private var session: (any RecordingSession)?
    /// The row id of the running recording's meeting; `nil` until the session has one (the live recorder reads
    /// it for the meeting's Notes key).
    private(set) var meetingID: Int64?
    /// "Copy message" was pressed before the meeting had an id.
    private var pendingConsentCopy: Date?
    /// Writes that time: a queue of its own, because the write can wait for the database for a moment and neither
    /// the main thread nor a thread of Swift's pool may. `shutDown()` waits for it before the library can close.
    private let consentWrites = DispatchQueue(label: "com.lintelapp.meetings.consent", qos: .userInitiated)
    /// The app of the suggestion the user accepted for the attempt that is running; set by `begin` once its
    /// guards have passed, so a refused start never leaves it behind.
    private var sourceBundleID: String?
    /// Whether this controller holds one `MeetingActivity.begin()` (taken at the start, given back at the end).
    private var holdsActivity = false
    /// This meeting's place in the recording claim: from the start until the capture is over (processing).
    private var claimToken: RecordingClaim.Token?
    private var recording = MeetingHUDState.Recording()
    private var runTask: Task<Void, Never>?
    private var eventsTask: Task<Void, Never>?
    private var watchers: [Task<Void, Never>] = []
    private var sawSystemSignal = false
    /// Microphone watcher: any level arrived, and any level that was not digital silence since the last check.
    private var sawMicrophoneLevel = false
    private var sawMicrophoneSignal = false
    /// How many microphone checks ran (tests wait on it; not counted in `watcherFirings`).
    private(set) var microphoneChecks = 0
    private var lastShownLevels = (mic: Float(0), system: Float(0))

    init(_ dependencies: Dependencies) {
        deps = dependencies
    }

    /// Shows a HUD state and tells the observer (the live recorder) about it, in that order.
    private func showHUD(_ state: MeetingHUDState) {
        deps.hud.show(state)
        deps.hudObserver(state)
    }

    /// Hides the HUD and tells the observer.
    private func hideHUD() {
        deps.hud.hide()
        deps.hudObserver(nil)
    }

    var isBusy: Bool { phase != .idle }

    /// `.recording` while audio is captured, `.processing` for the checks and finishing. A pending microphone
    /// decision holds nothing (no audio, no activity) and outlives its HUD, which hides after 20 s, so it is not
    /// busy: otherwise an ignored decision would hold back an update until the next press of the shortcut.
    var busyReason: BusyReason? {
        switch phase {
        case .idle, .awaitingMicrophoneDecision: nil
        case .recording: .recording
        case .preparing, .finishing: .processing
        }
    }

    // MARK: Input

    /// The command: starts a recording, or ends the running one.
    func toggle() {
        switch phase {
        case .idle: start()
        case .recording, .preparing: stop()
        case .awaitingMicrophoneDecision:
            // Pressing again retries from the top (the permission may have been granted meanwhile).
            phase = .idle
            start()
        case .finishing: break
        }
    }

    /// Starts a recording. Ignored while one runs or is being processed.
    func start() {
        guard phase == .idle else { return }
        begin(systemOnly: false)
    }

    /// Starts a recording the user accepted from the meeting suggestion; `bundleID` is stored with the meeting
    /// (`meeting.source_bundle_id`) and nothing else is stored about the app. Ignored like `start()` while a
    /// recording runs or is being processed, and then nothing is stored.
    func start(fromSuggestionOf bundleID: String) {
        guard phase == .idle else { return }
        begin(systemOnly: false, source: bundleID)
    }

    /// Ends the recording; the meeting is processed and saved. While the recording is still being prepared
    /// (the checks, the microphone prompt) nothing exists yet and the attempt is cancelled; once the session
    /// exists, it is asked to finish (a session still starting finishes as soon as its start is done).
    func stop() {
        switch phase {
        case .recording: break
        case .preparing:
            guard session != nil else { return cancelPreparation() }
        default: return
        }
        guard let session else { return }
        phase = .finishing
        cancelWatchers()
        showHUD(.finishing)
        requestFinish(session, token: runToken)
    }

    /// Gives back an attempt that has no session yet.
    private func cancelPreparation() {
        runToken += 1
        runTask?.cancel()
        releaseActivity()
        sourceBundleID = nil
        phase = .idle
        hideHUD()
    }

    /// Asks the session to finish, once. When the session returns without having sent `.finished` (it never
    /// started, or the stream broke), the controller concludes from the returned outcome after a short grace.
    private func requestFinish(_ session: any RecordingSession, token: Int) {
        guard finishTask == nil else { return }
        let consumer = eventsTask
        finishTask = Task { [weak self] in
            let outcome = await session.finish()
            guard let self, self.runToken == token, self.session != nil else { return }
            if let consumer {
                await Self.wait(for: consumer, upTo: self.deps.finishGrace, on: self.deps.clock)
            }
            guard self.runToken == token, self.session != nil else { return }
            self.conclude(outcome)
        }
    }

    /// "Try again": the microphone is started again; the pill says so meanwhile. A second press while one runs
    /// does nothing.
    private func retryMicrophone() {
        guard phase == .recording, let session, !recording.retryingMicrophone else { return }
        recording.retryingMicrophone = true
        refresh()
        let token = runToken
        Task { [weak self] in
            let started = await session.retryMicrophone()
            guard let self, self.runToken == token, self.session != nil else { return }
            self.recording.retryingMicrophone = false
            if started {
                self.recording.unavailable.remove(.mic)
                self.recording.lost.remove(.mic)
            }
            self.refresh()
        }
    }

    /// "Copy message": the sentence goes to the pasteboard in the system language and the time is stored with the
    /// meeting (never the text). A click before the meeting has an id is stored as soon as it has one.
    private func copyConsentText() {
        guard let pasteboard = deps.pasteboard else { return }
        pasteboard.setString(MeetingConsentText.sentence)
        let now = deps.now()
        if let id = meetingID {
            storeConsentCopy(at: now, meetingID: id)
        } else if pendingConsentCopy == nil {
            pendingConsentCopy = now
        }
    }

    private func storeConsentCopy(at date: Date, meetingID id: Int64) {
        pendingConsentCopy = nil
        let store = deps.library.store
        let changed = deps.changed
        let logger = deps.logger
        // A recording that starts must not wait for the database.
        consentWrites.async {
            do {
                try store?.markConsentTextCopied(id, at: date)
                changed()
            } catch {
                logger.error("Could not store the consent copy time")
            }
        }
    }

    /// A button of the HUD.
    func perform(_ action: MeetingHUDState.Action) {
        switch action {
        case .stop: stop()
        case .openSettings: deps.openSettings()
        case .copyConsentText: copyConsentText()
        case .retryMicrophone: retryMicrophone()
        case .openModels: deps.openModels(deps.settings.speechModelID)
        case .openMicrophoneSettings:
            if let url = Self.microphonePrivacyURL { deps.openURL(url) }
        case .recordSystemAudioOnly:
            guard phase == .awaitingMicrophoneDecision else { return }
            phase = .idle
            // The app of the suggestion (if any) stays with a system-audio-only recording.
            begin(systemOnly: true, source: sourceBundleID)
        case .dismiss:
            if phase == .preparing, session == nil { return cancelPreparation() }
            guard phase == .awaitingMicrophoneDecision else { return }
            sourceBundleID = nil
            phase = .idle
            hideHUD()
        }
    }

    // MARK: Activity

    private func acquireActivity() {
        guard !holdsActivity else { return }
        holdsActivity = true
        deps.activity.begin()
    }

    private func releaseClaim() {
        claimToken?.release()
        claimToken = nil
    }

    /// Gives back the activity and, if the capture did not give it back already, the recording claim.
    private func releaseActivity() {
        releaseClaim()
        guard holdsActivity else { return }
        holdsActivity = false
        deps.activity.end()
    }

    // MARK: Start

    private func begin(systemOnly: Bool, source: String? = nil) {
        guard !isCaptureStopped else { return }
        // The activity is held from here until the meeting is over: before the model check, the spool folder,
        // the row and any lease exist (the contract of `MeetingActivity`).
        guard !deps.activity.isRemovingModel else { return fail(.modelBeingRemoved) }
        do throws(RecordingClaim.Refusal) {
            claimToken = try deps.claim.take(.meeting)
        } catch {
            return refused(by: error.holder)
        }
        acquireActivity()
        sourceBundleID = source
        phase = .preparing
        deps.recordingObserver?.recordingPreparing()
        runToken += 1
        let token = runToken
        runTask = Task { [weak self] in await self?.run(systemOnly: systemOnly, token: token) }
    }

    /// A voice note records: nothing starts. Hiding the HUD also answers a waiting `LiveRecorder.start()`. The
    /// pill that says who records comes with the voice note's recorder.
    private func refused(by holder: RecordingClaim.Holder) {
        deps.logger.notice("Meeting recording did not start: \(holder.rawValue, privacy: .public) is recording")
        phase = .idle
        hideHUD()
    }

    /// Whether the attempt `token` is still the one being prepared.
    private func isPreparing(_ token: Int) -> Bool { token == runToken && phase == .preparing }

    /// Whether the session of attempt `token` is still this controller's (not concluded, not replaced).
    private func holdsSession(_ token: Int) -> Bool { token == runToken && session != nil }

    private func run(systemOnly: Bool, token: Int) async {
        guard isPreparing(token) else { return }
        let library = deps.library
        // Read once: the same answer decides the denied-microphone offer, the request and the pill.
        let recordsSystem = deps.settings.systemAudio
        guard library.canRecord, let store = library.store, let keys = library.keys else {
            return fail(.libraryUnavailable)
        }
        let modelID: String
        let folder: URL
        let lookup = await deps.speechModel()
        guard isPreparing(token) else { return }
        switch lookup {
        case .ready(let id, let url):
            modelID = id
            folder = url
        case .missing: return fail(.modelMissing)
        case .unavailable: return fail(.modelUnavailable)
        }

        if !systemOnly {
            switch deps.authorizer.status() {
            case .granted: break
            case .denied: return microphoneDenied(offersSystemOnly: recordsSystem)
            case .notDetermined:
                // The shortcut is the user's action: the prompt is allowed now.
                showHUD(.allowMicrophone)
                let granted = await deps.authorizer.requestAccess()
                guard isPreparing(token) else { return }
                if !granted { return microphoneDenied(offersSystemOnly: recordsSystem) }
            }
        }

        let session = deps.makeSession(
            MeetingSessionRequest(
                store: store, keys: keys, spool: library.spoolStorage,
                modelID: modelID, modelFolder: folder, recordsMicrophone: !systemOnly,
                recordsSystemAudio: recordsSystem, sourceBundleID: sourceBundleID))
        self.session = session
        recording = MeetingHUDState.Recording()
        recording.recordsMicrophone = !systemOnly
        recording.recordsSystem = recordsSystem
        recording.showsConsent = deps.settings.consentReminder
        sawSystemSignal = false
        sawMicrophoneLevel = false
        sawMicrophoneSignal = false
        lastShownLevels = (0, 0)
        showHUD(.recording(recording))
        let consumer = Task { [weak self] in
            for await event in session.events {
                guard let self else { return }
                self.handle(event)
            }
        }
        eventsTask = consumer

        let id: Int64
        do {
            id = try await session.start()
        } catch {
            // A session that already concluded (or a newer attempt) is none of this task's business.
            guard holdsSession(token) else { return ignoredStaleStart() }
            consumer.cancel()
            return abortStart(error)
        }
        // The session may have finished while it was still starting: then nothing is registered.
        guard holdsSession(token) else { return ignoredStaleStart() }
        meetingID = id
        library.registerLive(meetingID: id)
        deps.meetingRegistered(id)
        if let copiedAt = pendingConsentCopy { storeConsentCopy(at: copiedAt, meetingID: id) }
        if phase == .preparing {
            phase = .recording
            startWatchers(recordsSystem: recordsSystem)
            deps.recordingObserver?.recordingStarted(sourceBundleID: sourceBundleID)
        }
        deps.logger.info("Meeting recording started")
        if !systemOnly { deps.logger.info("Microphone recording started") }
        // Until `.finished` arrives (or the stream is cancelled by a forced shutdown).
        await consumer.value
    }

    private func ignoredStaleStart() {
        ignoredStaleStarts += 1
        deps.stateChanged()
    }

    private func microphoneDenied(offersSystemOnly: Bool) {
        deps.logger.notice("Microphone permission denied")
        if offersSystemOnly {
            // Waiting for the user's decision holds nothing; `begin` takes the activity again.
            releaseActivity()
            phase = .awaitingMicrophoneDecision
            showHUD(.problem(.microphoneDenied(offersSystemOnly: true)))
        } else {
            fail(.microphoneDenied(offersSystemOnly: false))
        }
    }

    private func abortStart(_ error: Error) {
        deps.logger.error(
            "Meeting recording could not start: \(String(describing: type(of: error)), privacy: .public)")
        let problem: MeetingHUDState.Problem
        switch error {
        case MeetingSessionError.anotherSessionActive: problem = .stillProcessing
        case MeetingSessionError.noAudioInput: problem = .noAudioInput
        case SpoolError.insufficientDiskSpace: problem = .lowDiskAtStart
        default: problem = .couldNotStart
        }
        endSession()
        showHUD(.problem(problem))
    }

    private func fail(_ problem: MeetingHUDState.Problem) {
        releaseActivity()
        sourceBundleID = nil
        phase = .idle
        showHUD(.problem(problem))
    }

    // MARK: Events

    private func handle(_ event: MeetingSessionEvent) {
        guard session != nil else { return }
        switch event {
        case .stateChanged(.finishing):
            enterFinishing()
            showHUD(.finishing)
        case .stateChanged(.processing):
            // Both tracks are stopped and the spool is closed: what is left is text, not a recording.
            releaseClaim()
            enterFinishing()
            showHUD(.processing(deps.settings.diarization ? .recognisingSpeakers : .closing))
        case .stateChanged:
            break
        case .level(let channel, let level):
            handleLevel(channel, level)
        case .elapsed(let seconds):
            recording.elapsedSeconds = seconds
            refresh()
        case .loadingModel:
            recording.loadingModel = true
            refresh()
        case .modelLoaded:
            recording.loadingModel = false
            refresh()
        case .modelUnavailable(let busy):
            recording.loadingModel = false
            recording.modelUnavailable = busy
            refresh()
        case .trackUnavailable(let channel):
            recording.unavailable.insert(channel)
            refresh()
        case .microphoneFallback(let requested, let using):
            recording.microphoneFallback = MeetingHUDState.MicrophoneFallback(requested: requested, using: using)
            refresh()
        case .microphoneFallbackEnded:
            recording.microphoneFallback = nil
            refresh()
        case .trackLost(let channel):
            recording.lost.insert(channel)
            darken(channel)
            refresh()
        case .trackInterrupted(let channel):
            darken(channel)
            refresh()
        case .spoolFailed, .databaseWriteFailed:
            recording.writeProblem = true
            refresh()
        case .detectionFailed:
            recording.detectionFailed = true
            refresh()
        case .lowDisk:
            recording.lowDisk = true
            refresh()
        case .limitApproaching(let secondsLeft):
            recording.secondsLeft = secondsLeft
            refresh()
        case .replaying(let remaining):
            enterFinishing()
            showHUD(.processing(.transcribing(remaining: remaining)))
        case .trackResumed(let channel):
            // A track that was unavailable at the start or lost is recording again.
            recording.unavailable.remove(channel)
            recording.lost.remove(channel)
            // The session reports a fallback again right after this event when the input still is one.
            if channel == .mic { recording.microphoneFallback = nil }
            refresh()
        case .limitReached, .echoMayRemain, .segmentSaved, .nothingHeard:
            break
        case .finished(let outcome):
            conclude(outcome)
        }
    }

    private func enterFinishing() {
        if phase == .recording || phase == .preparing {
            phase = .finishing
            cancelWatchers()
        }
    }

    /// A track that is interrupted or lost shows no level; the meter must not keep moving.
    private func darken(_ channel: AudioChannel) {
        switch channel {
        case .mic: recording.micLevel = 0
        case .system: recording.systemLevel = 0
        }
        deps.recordingObserver?.recordingLevel(channel, 0)
    }

    private func handleLevel(_ channel: AudioChannel, _ level: Float) {
        deps.recordingObserver?.recordingLevel(channel, level)
        switch channel {
        case .mic:
            recording.micLevel = level
            sawMicrophoneLevel = true
            // Not `signalThreshold`: a working microphone in a quiet room, or a headset that gates its
            // microphone while the owner listens, can stay below -60 dBFS for a long time. Only exact zeros,
            // what a blocked or muted input delivers, count as "no microphone audio" (#90).
            if level > 0 {
                sawMicrophoneSignal = true
                if recording.noMicrophoneAudio {
                    recording.noMicrophoneAudio = false
                    refresh()
                }
            }
        case .system:
            recording.systemLevel = level
            if level > Self.signalThreshold {
                sawSystemSignal = true
                if recording.noSystemAudio { recording.noSystemAudio = false }
            }
        }
        // The meters are redrawn when they moved visibly, not on every chunk.
        let last = channel == .mic ? lastShownLevels.mic : lastShownLevels.system
        guard abs(level - last) >= 0.05 || (level == 0) != (last == 0) else { return }
        if channel == .mic { lastShownLevels.mic = level } else { lastShownLevels.system = level }
        refresh()
    }

    /// The recording pill shows the latest numbers, while the recording runs (or still starts).
    private func refresh() {
        guard session != nil, phase == .recording || phase == .preparing else { return }
        showHUD(.recording(recording))
    }

    // MARK: Watchers

    private func startWatchers(recordsSystem: Bool) {
        let clock = deps.clock
        if recording.showsConsent {
            let delay = deps.consentDuration
            watchers.append(
                Task { [weak self] in
                    try? await clock.sleep(for: delay)
                    guard !Task.isCancelled, let self else { return }
                    defer { self.watcherFired() }
                    guard self.phase == .recording else { return }
                    self.recording.showsConsent = false
                    self.refresh()
                })
        }
        if recording.recordsMicrophone {
            let delay = deps.silentMicrophoneAfter
            watchers.append(
                Task { [weak self] in
                    while !Task.isCancelled {
                        try? await clock.sleep(for: delay)
                        guard !Task.isCancelled, let self, self.phase == .recording else { return }
                        self.checkMicrophoneSilence()
                    }
                })
        }
        if recordsSystem {
            let delay = deps.silentSystemAfter
            watchers.append(
                Task { [weak self] in
                    try? await clock.sleep(for: delay)
                    guard !Task.isCancelled, let self else { return }
                    defer { self.watcherFired() }
                    guard self.phase == .recording, !self.sawSystemSignal, !self.recording.lost.contains(.system)
                    else { return }
                    self.recording.noSystemAudio = true
                    self.refresh()
                })
        }
    }

    /// Called every `silentMicrophoneAfter`: a track that delivered levels but only digital silence in the
    /// whole interval gets the notice. A track without any level (stalled, lost) is `trackLost`'s business.
    private func checkMicrophoneSilence() {
        defer {
            sawMicrophoneSignal = false
            microphoneChecks += 1
            deps.stateChanged()
        }
        guard phase == .recording, sawMicrophoneLevel, !sawMicrophoneSignal,
            !recording.lost.contains(.mic), !recording.unavailable.contains(.mic),
            !recording.noMicrophoneAudio
        else { return }
        recording.noMicrophoneAudio = true
        deps.logger.notice("Microphone track is silent")
        refresh()
    }

    private func watcherFired() {
        watcherFirings += 1
        deps.stateChanged()
    }

    private func cancelWatchers() {
        for watcher in watchers { watcher.cancel() }
        watchers = []
    }

    // MARK: End

    private func conclude(_ outcome: MeetingSessionOutcome) {
        guard session != nil else { return }
        // A meeting that ended before `start()` answered still keeps the time of a copy made meanwhile.
        if let copiedAt = pendingConsentCopy, let id = outcome.meetingID {
            storeConsentCopy(at: copiedAt, meetingID: id)
        }
        endSession()
        deps.library.refreshCount()
        deps.changed()
        deps.logger.info("Meeting recording ended")
        switch outcome.result {
        case .ready:
            showHUD(.saved)
            if let id = outcome.meetingID { deps.library.meetingReady(id) }
        case .incomplete: showHUD(.savedIncomplete)
        case .failed: showHUD(.problem(.failed))
        case .discarded: showHUD(.problem(.nothingHeard))
        case .notStarted: hideHUD()
        }
    }

    /// Everything a recording holds, given back.
    private func endSession() {
        cancelWatchers()
        if let id = meetingID { deps.library.unregisterLive(meetingID: id) }
        releaseActivity()
        deps.recordingObserver?.recordingEnded()
        meetingID = nil
        pendingConsentCopy = nil
        sourceBundleID = nil
        session = nil
        eventsTask?.cancel()
        eventsTask = nil
        finishTask = nil
        phase = .idle
    }

    // MARK: Shut down

    /// Quitting: sound stops being taken now and what was recorded is written to disk. The transcript comes with
    /// `shutDown()` or with the next launch.
    func stopCapture() async {
        // For good: the app is quitting, or this controller is about to be let go.
        isCaptureStopped = true
        guard let session else {
            // Nothing records yet: whatever was about to is called off.
            _ = await shutDown()
            return
        }
        enterFinishing()
        requestFinish(session, token: runToken)
        await session.stopCapture()
    }

    /// `stopCapture()` for a caller that has to go on: an input that does not answer holds it for `limit` at most.
    func stopCapture(within limit: Duration) async {
        _ = await withDeadline(limit, clock: deps.captureStopClock) { await self.stopCapture() }
    }

    /// The plugin is switched off or the app quits: a running recording is finished, bounded by
    /// `shutdownTimeout`; anything else is dropped. Returns whether nothing is left running.
    ///
    /// `false` means the session is still processing after the timeout. The controller does **not** forget it:
    /// the live meeting id and the activity stay until the session's own `.finished` arrives (so recovery,
    /// retention and Settings leave the meeting and its models alone), and `waitUntilEnded()` resolves then.
    /// The caller must keep the library open until that.
    @discardableResult
    func shutDown() async -> Bool {
        guard let session else {
            runToken += 1
            runTask?.cancel()
            runTask = nil
            releaseActivity()
            sourceBundleID = nil
            deps.recordingObserver?.recordingEnded()
            if phase != .idle {
                phase = .idle
                hideHUD()
            }
            await consentWritten()
            return true
        }
        cancelWatchers()
        enterFinishing()
        requestFinish(session, token: runToken)
        if let runTask {
            await Self.wait(for: runTask, upTo: deps.shutdownTimeout, on: deps.clock)
        }
        await consentWritten()
        if self.session != nil {
            deps.logger.notice("A meeting was still being finished at shutdown; it stays registered until it ends")
            return false
        }
        runTask = nil
        hideHUD()
        return true
    }

    /// Resolves when every consent copy time asked for so far is stored.
    private func consentWritten() async {
        await withCheckedContinuation { continuation in consentWrites.async { continuation.resume() } }
    }

    /// Resolves when the recording that is running (or being finished) is over.
    func waitUntilEnded() async {
        await runTask?.value
    }

    /// Waits for `task` or the timeout, whichever comes first. The task itself is not cancelled.
    private static func wait(for task: Task<Void, Never>, upTo timeout: Duration, on clock: any Clock<Duration>) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let once = OneShot(continuation)
            let sleeper = Task {
                try? await clock.sleep(for: timeout)
                once.fire()
            }
            Task {
                await task.value
                sleeper.cancel()
                once.fire()
            }
        }
    }
}

/// Resumes a continuation exactly once, from whichever caller gets there first.
private final class OneShot: Sendable {
    private let continuation: Mutex<CheckedContinuation<Void, Never>?>

    init(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation = Mutex(continuation)
    }

    func fire() {
        let taken = continuation.withLock { value -> CheckedContinuation<Void, Never>? in
            defer { value = nil }
            return value
        }
        taken?.resume()
    }
}

/// Lets the HUD's buttons and the command reach the controller, which exists while the plugin is active.
@MainActor
final class MeetingControllerRelay {
    var controller: MeetingController?
}
