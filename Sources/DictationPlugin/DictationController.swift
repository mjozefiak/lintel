import Foundation
import LintelCore
import LintelKit
import LintelSpeech
import os

/// Runs one dictation from the shortcut to the pasted text: the gesture, the microphone permission, the
/// model check, the session, Escape, the HUD and the paste (spec: Proposed Solution). Everything it touches
/// comes in through the initializer, so the whole flow runs in tests with fakes.
@MainActor
final class DictationController {
    struct Dependencies {
        var authorizer: any MicrophoneAuthorizer
        var models: ModelManager
        var package: () -> ModelPackage
        var customFolder: () -> URL?
        /// Builds the recording for the model folder to load from.
        var makeSession: (URL, @escaping @Sendable (DictationSession.Event) -> Void) -> DictationSession
        var lease: SpeechEngineLease
        var paster: TextPaster
        var hud: any HUDPresenter
        var claimEscape: (@escaping @MainActor @Sendable () -> Void) -> EscapeKeyClaim
        var openSettings: () -> Void
        var clock: any Clock<Duration>
        var now: () -> ContinuousClock.Instant = { ContinuousClock.now }
        /// Saves a finished dictation in the history (a no-op when it is off or unavailable). The result says whether
        /// the history took the text.
        var recordHistory: @MainActor (DictationEntry) -> Task<Bool, Never> = { _ in Task { false } }
        /// Whether the history is on and open: what a quit may still save a composed text to.
        var keepsHistory: @MainActor () -> Bool = { false }
        /// Whether the user cannot see the session (asleep, locked, another user on screen), and each change of that
        /// (`WorkspaceClient`).
        var isUserAway: @MainActor () -> Bool = { false }
        var observeUserAway: @MainActor (@escaping @MainActor @Sendable (Bool) -> Void) -> UserAwayObservation = { _ in
            .none
        }
        /// The bundle id of the app in front, read just before pasting.
        var frontmostBundleID: () -> String? = { nil }
        var formatMode: () -> FormatMode = { .raw }
        var speechModelID: () -> String = { "" }
        var formatterModel: () -> String? = { nil }
        /// The provider's name in a HUD line ("Claude"); read when the line is shown.
        var providerName: () -> String = { "Claude" }
        var wallClock: () -> Date = { Date() }
        /// `true` once: the line about a model outside this Mac is shown for this dictation (`OutsideModelNotice`).
        var takeOutsideNotice: () -> Bool = { false }
        /// Who is recording, app-wide: a dictation does not start while a voice note records.
        var claim: RecordingClaim = .shared
        /// Measures `closeLimit`.
        var closeClock: any Clock<Duration> = ContinuousClock()
    }

    /// How long switching off (also at quit) waits for a microphone that does not answer.
    static let closeLimit: Duration = .seconds(2)

    private let deps: Dependencies
    /// Where a finished dictation goes. Tests hand an entry to the plugin's own closure through it.
    @discardableResult
    func historyRecorder(_ entry: DictationEntry) -> Task<Bool, Never> { deps.recordHistory(entry) }
    private var gesture: RecordingGesture {
        // With a session the microphone may still be open: `dropSession` gives the claim back once it is closed.
        didSet { if gesture.state == .idle, session == nil { releaseClaim() } }
    }
    /// This dictation's place in the recording claim, from the key press until it is over.
    private var claimToken: RecordingClaim.Token?
    /// The microphones of dropped dictations that are still closing.
    private var closing: Task<Void, Never>?
    /// Over when every dropped session has given its model back. `shutDown()` waits.
    private var releasing: Task<Void, Never>?
    /// Set by `shutDown()`: a start still running its checks must not open the microphone any more.
    private(set) var isShutDown = false
    private var session: DictationSession?
    /// Counts the starts: one that a cancel and a new press overtook while it was checking gives up.
    private var attempt = 0
    /// The tidy-up model of THIS dictation, read when its session (and so its formatter) was built: the history says where
    /// the text went, even when the source is switched while the dictation runs.
    private var formatterModelAtStart: String?
    private var escapeClaim: EscapeKeyClaim?
    /// The screen locked, the Mac slept or another user took over during this dictation: nothing is pasted any more.
    private var interrupted = false
    /// The pill of an interrupted dictation, kept until the user is back.
    private var pendingNotice: HUDState?
    /// The app is quitting: nothing is pasted or copied any more.
    private var quitting = false
    /// The text of this dictation once it is composed, until the history has been handed it.
    private var composed: DictationSession.Output?
    /// The last hand-over to the history, which a quit waits for.
    private var saving: Task<Bool, Never>?
    private var presence = UserAwayObservation.none
    private(set) var finishTask: Task<Void, Never>?
    private let logger = Logger(subsystem: "com.lintelapp", category: "dictation")

    /// The raw transcript of the last dictation (before any formatting), kept in memory only, for "paste the
    /// raw version of the last dictation".
    private(set) var lastRawText: String?

    init(_ dependencies: Dependencies) {
        deps = dependencies
        gesture = RecordingGesture(now: dependencies.now)
        presence = dependencies.observeUserAway { [weak self] away in self?.userAwayChanged(away) }
    }

    var isBusy: Bool { gesture.state != .idle }

    /// `.recording` while the microphone is captured, `.processing` while the text is produced and pasted and
    /// until the previous clipboard has been put back (or the restore was skipped).
    var busyReason: BusyReason? {
        switch gesture.state {
        case .idle: deps.paster.isRestorePending ? .processing : nil
        case .finishing: .processing
        case .pressed, .toggle, .stopPressed: .recording
        }
    }

    // MARK: Input

    /// A phase of the shortcut.
    func keyEvent(_ phase: KeyPhase) {
        apply(gesture.handle(phase == .down ? .keyDown : .keyUp))
    }

    /// The menu item: starts a toggle recording, or ends the running one.
    func menu() {
        apply(gesture.handle(.menu))
    }

    /// Escape or the HUD's ✕.
    func cancel() {
        apply(gesture.handle(.cancel))
    }

    private func apply(_ action: RecordingGesture.Action) {
        switch action {
        case .none: break
        case .start: begin()
        case .finish: finish()
        case .cancel: abort()
        }
    }

    // MARK: Start

    private func begin() {
        guard !isShutDown else { return gesture.finished() }
        do throws(RecordingClaim.Refusal) {
            claimToken = try deps.claim.take(.dictation)
        } catch {
            // Only a voice note refuses a dictation.
            logger.notice("Dictation did not start: \(error.holder.rawValue, privacy: .public) is recording")
            deps.hud.show(.problem(.noteRecording))
            return gesture.finished()
        }
        attempt += 1
        let attempt = attempt
        interrupted = false
        pendingNotice = nil
        composed = nil
        finishTask = Task { [weak self] in await self?.prepareAndStart(attempt) }
    }

    private func prepareAndStart(_ attempt: Int) async {
        switch deps.authorizer.status() {
        case .granted: break
        case .denied:
            return fail(.microphoneDenied)
        case .notDetermined:
            // The key press is the user's action: the prompt is allowed now.
            deps.hud.show(.allowMicrophone)
            let granted = await deps.authorizer.requestAccess()
            guard attempt == self.attempt else { return }
            guard granted else { return fail(.microphoneDenied) }
        }
        guard gesture.isRecording, !isShutDown else { return deps.hud.hide() }

        let package = deps.package()
        let location = await deps.models.location(of: package, customFolder: deps.customFolder())
        // A newer start owns the pill, the claim and the session.
        guard attempt == self.attempt else { return }
        guard let folder = location.folder else {
            switch location {
            case .customFolderUnavailable: return fail(.modelUnavailable)
            default: return fail(.modelMissing)
            }
        }
        // The user may have cancelled or released the key while the checks ran.
        guard gesture.isRecording, !isShutDown else { return deps.hud.hide() }

        let claim = deps.claimEscape { [weak self] in self?.cancel() }
        escapeClaim = claim
        let session = deps.makeSession(folder) { [weak self] event in
            Task { @MainActor in self?.sessionEvent(event, of: attempt) }
        }
        self.session = session
        formatterModelAtStart = deps.formatterModel()
        var recording = HUDState.Recording()
        recording.escapeCancels = claim.isActive
        recordingState = recording
        deps.hud.show(.recording(recording))
        do {
            try await session.start()
        } catch {
            logger.error("Recording could not start: \(String(describing: error), privacy: .public)")
            // A dictation cancelled meanwhile, or a plugin switched off, has no pill to change.
            guard self.session === session, !isShutDown else { return }
            fail(.noMicrophone)
        }
    }

    private var recordingState = HUDState.Recording()

    private func sessionEvent(_ event: DictationSession.Event, of attempt: Int) {
        guard attempt == self.attempt, session != nil, gesture.isRecording else { return }
        switch event {
        case .level(let level):
            recordingState.level = level
        case .loadingModel:
            recordingState.loadingModel = true
        case .modelLoaded:
            recordingState.loadingModel = false
        case .limitApproaching(let seconds):
            recordingState.secondsLeft = seconds
        case .microphoneFallback(let fallback):
            recordingState.fallback = fallback
        case .loadFailed(let busy):
            // No point in recording for a model that will not come: tell the user now.
            fail(busy ? .speechModelBusy : .modelFailedToLoad)
            return
        case .limitReached, .audioLost:
            // What was said so far is still finished and pasted. The capture restarts itself after an audio
            // configuration change, so `audioLost` means no input could be started again.
            logger.notice(
                "Recording ended by \(event == .audioLost ? "the audio input being lost" : "the time limit", privacy: .public)"
            )
            menu()
            return
        }
        deps.hud.show(.recording(recordingState))
    }

    // MARK: Sleep, lock and user switch

    /// The user went away or came back. Going away ends a recording and keeps its words, without a paste; coming back
    /// shows what became of them.
    private func userAwayChanged(_ away: Bool) {
        guard !isShutDown else { return }
        if away {
            interrupt()
        } else if let notice = pendingNotice {
            pendingNotice = nil
            deps.hud.show(notice)
        }
    }

    private func interrupt() {
        switch gesture.state {
        case .idle: return
        case .finishing: interrupted = true
        case .pressed, .toggle, .stopPressed:
            interrupted = true
            // The microphone first, off the main actor: the Mac may be about to sleep. What was said is finished, now
            // or after the wake.
            if let session { Task.detached { await session.closeForInterruption() } }
            apply(gesture.handle(.menu))
        }
    }

    /// The end of an interrupted dictation. The history takes the text; when it does not (off, not open, a failed
    /// write), the pasteboard does, and what was on it is not put back, or the text would be gone.
    private func keepInterrupted(_ output: DictationSession.Output) async {
        session = nil
        let saved = await recordHistory(output, outcome: .withheld, target: nil).value
        guard !isShutDown, !quitting else { return }
        if !saved { deps.paster.copy(output.text) }
        gesture.finished()
        present(.interrupted(saved ? .inHistory : .copied))
    }

    /// Shows `state`; the pill of an interrupted dictation waits until the user can see it.
    private func present(_ state: HUDState) {
        guard interrupted, deps.isUserAway() else { return deps.hud.show(state) }
        deps.hud.hide()
        pendingNotice = state
    }

    // MARK: Finish

    private func finish() {
        // The text belongs to the app in front when the recording ends (Q6), wherever the user goes while it is
        // being transcribed.
        let target = deps.paster.frontmostApplication
        let targetBundleID = deps.frontmostBundleID()
        let previous = finishTask
        finishTask = Task { [weak self] in
            await previous?.value
            await self?.produceAndPaste(into: target, bundleID: targetBundleID)
        }
    }

    private func produceAndPaste(into target: RunningApplication?, bundleID: String?) async {
        guard let session else {
            gesture.finished()
            return
        }
        releaseEscape()
        deps.hud.show(.finishing)
        do {
            let output = try await session.finish()
            logger.info(
                "Dictated \(output.segmentCount, privacy: .public) segments, \(output.duration, privacy: .public) s")
            // The quit keeps it.
            guard !quitting else { return }
            composed = output
            lastRawText = output.rawText
            // Nothing pastes itself once the user was away: the app in front may be another one, or the lock screen.
            guard !interrupted else { return await keepInterrupted(output) }
            let outcome = await deps.paster.paste(
                output.text, into: target,
                mayPaste: { [weak self] in self?.interrupted == false && self?.quitting == false })
            if outcome == .withheld {
                guard !quitting else { return }
                return await keepInterrupted(output)
            }
            self.session = nil
            _ = recordHistory(output, outcome: outcome, target: bundleID)
            switch outcome {
            case .pasted:
                if let reason = output.formatting.notableReason,
                    let notice = HUDState.ProviderNotice(reason: reason, name: deps.providerName())
                {
                    deps.hud.show(.pastedAsSpoken(notice))
                } else if deps.takeOutsideNotice() {
                    // Once per launch, and ahead of "pasted without cleanup" (lead's decision): with a server that always
                    // fails it would otherwise never be shown, while a failed cleanup shows in the text and at the next
                    // dictation. A copy, a problem and the provider's line still come first.
                    deps.hud.show(.sentOutside)
                } else if output.formatting.isPartial {
                    deps.hud.show(
                        .pastedUnformatted(all: output.formatting.fellBack == output.formatting.chunks))
                } else {
                    deps.hud.show(.pasted)
                }
            case .copied(let reason): deps.hud.show(.copied(reason))
            case .withheld: break
            }
            gesture.finished()
        } catch DictationSession.Failure.silence {
            // Nothing was said before the user went away: there is nothing to tell.
            guard !interrupted else { return endQuietly() }
            end(with: .nothingHeard)
        } catch DictationSession.Failure.cancelled {
            self.session = nil
            gesture.finished()
        } catch DictationSession.Failure.busy {
            end(with: .speechModelBusy)
        } catch {
            end(with: .modelFailedToLoad)
        }
    }

    /// Saves the dictation after it was pasted (or copied, or neither: `.withheld`), with what became of it.
    private func recordHistory(
        _ output: DictationSession.Output, outcome: TextPaster.Outcome, target: String?
    ) -> Task<Bool, Never> {
        let mode = deps.formatMode()
        let summary = output.formatting
        let status: FormatStatus
        if mode == .raw || summary.chunks == 0 {
            status = .none
        } else if summary.fellBack == 0 {
            status = .ok
        } else if summary.fellBack == summary.chunks {
            status = .failed
        } else {
            status = .partial
        }
        let raw = output.rawText
        // The history keeps what was pasted: formatted text, or text the vocabulary changed.
        let cleaned = mode == .clean && status != .failed && status != .none
        let pastedTextDiffers = output.text != raw
        let languages: String
        switch Language.dominant(in: raw) {
        case .polish: languages = "pl"
        case .english: languages = "en"
        case .unknown: languages = ""
        }
        let pasteResult: PasteResult =
            switch outcome {
            case .pasted: .pasted
            case .copied: .copied
            case .withheld: .failed
            }
        composed = nil
        let saving = deps.recordHistory(
            DictationEntry(
                createdAt: deps.wallClock(), durationMs: Int(output.duration * 1000), rawText: raw,
                formattedText: cleaned || pastedTextDiffers ? output.text : nil,
                formatMode: mode, formatStatus: status, detectedLanguages: languages,
                speechModelID: deps.speechModelID(), formatterModel: mode == .clean ? formatterModelAtStart : nil,
                targetBundleID: pasteResult == .pasted ? target : nil, pasteResult: pasteResult))
        self.saving = saving
        return saving
    }

    /// Pastes text from the history into the app the panel was opened over (the panel has just closed).
    func pasteFromHistory(_ text: String, into previousApp: pid_t?) async {
        guard !isBusy else { return }
        try? await deps.clock.sleep(for: .milliseconds(200))
        let target = previousApp.flatMap { deps.paster.runningApplication(processIdentifier: $0) }
        switch await deps.paster.paste(text, into: target) {
        case .pasted: deps.hud.show(.pasted)
        case .copied(let reason): deps.hud.show(.copied(reason))
        case .withheld: break
        }
    }

    // MARK: Raw version

    /// "Paste the raw version of the last dictation": the transcript before formatting, into the app in front.
    func pasteLastRaw() {
        guard !isBusy, let text = lastRawText else {
            if !isBusy { deps.hud.show(.problem(.nothingToPaste)) }
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            switch await deps.paster.paste(text) {
            case .pasted: deps.hud.show(.pasted)
            case .copied(let reason): deps.hud.show(.copied(reason))
            case .withheld: break
            }
        }
    }

    // MARK: Cancel and errors

    private func abort() {
        finishTask?.cancel()
        finishTask = nil
        releaseEscape()
        deps.hud.hide()
        dropSession()
    }

    private func fail(_ problem: HUDState.Problem) {
        releaseEscape()
        deps.hud.show(.problem(problem))
        dropSession()
        gesture.finished()
    }

    /// Ends the session without its text. Its place in the claim is given back only when its microphone is closed.
    /// The model goes back on its own: a microphone that never answers must not keep it, and a model that is still
    /// loading must not keep the microphone open.
    private func dropSession() {
        guard let session else { return }
        // Before anything is awaited: the cancel below takes its turn later.
        session.abandon()
        self.session = nil
        let token = claimToken
        claimToken = nil
        let previous = closing
        closing = Task {
            await previous?.value
            await session.closeMicrophone()
            token?.release()
        }
        let released = releasing
        let releaseNow = Task { await session.giveBackModel() }
        releasing = Task {
            await released?.value
            await releaseNow.value
        }
        // Next to both, not after them: it drops what was recorded and heard.
        Task { await session.cancel() }
    }

    private func end(with problem: HUDState.Problem) {
        session = nil
        present(.problem(problem))
        gesture.finished()
    }

    /// Ends the session with no pill at all.
    private func endQuietly() {
        session = nil
        deps.hud.hide()
        gesture.finished()
    }

    private func releaseEscape() {
        escapeClaim?.release()
        escapeClaim = nil
    }

    private func releaseClaim() {
        claimToken?.release()
        claimToken = nil
    }

    /// Quitting: the microphone is closed now. A dictation is never written to disk, so nothing is left to save.
    func stopCapture() async {
        // Before the first suspension: from here a composed text is neither pasted nor copied.
        quitting = true
        if gesture.state == .finishing {
            releaseEscape()
            deps.hud.hide()
            let kept = Task { await keepForQuit() }
            _ = await withDeadline(Self.closeLimit, clock: deps.closeClock) { await kept.value }
        }
        drop()
        let closing = closing
        let saving = saving
        _ = await withDeadline(Self.closeLimit, clock: deps.closeClock) {
            await closing?.value
            _ = await saving?.value
        }
    }

    /// "Quit" while a dictation is composed, or ready and not yet pasted: its text goes to the history, as spoken when
    /// it is not composed yet. With the history off nothing is saved, as for a recording in progress.
    private func keepForQuit() async {
        guard deps.keepsHistory() else { return }
        if let composed {
            _ = await recordHistory(composed, outcome: .withheld, target: nil).value
        } else if let session, let output = await session.transcript() {
            _ = await recordHistory(output, outcome: .withheld, target: nil).value
        }
    }

    /// The plugin is being switched off: drop everything and put the speech model out of memory. A microphone or a
    /// model that does not answer holds this up for `closeLimit` only; both go on, so a microphone that opens later
    /// is closed again (and its place in the claim comes back then) and a model that loads later is given back and
    /// evicted.
    func shutDown() async {
        drop()
        let releasing = releasing
        let closing = closing
        let lease = deps.lease
        let evicted = Task {
            await releasing?.value
            await lease.evictIdle()
        }
        _ = await withDeadline(Self.closeLimit, clock: deps.closeClock) {
            await closing?.value
            await evicted.value
        }
    }

    private func drop() {
        isShutDown = true
        presence.cancel()
        pendingNotice = nil
        finishTask?.cancel()
        releaseEscape()
        deps.hud.hide()
        dropSession()
        // For a start that has no session yet: nothing else gives its place back.
        releaseClaim()
    }
}
