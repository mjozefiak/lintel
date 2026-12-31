import Foundation
import LintelKit
import LintelSpeech

/// Keeps the pill at what is true: it follows the recorder and the transcriber, and turns the pill's buttons into
/// commands. The state itself is `VoicePillFlow`.
@MainActor
final class VoicePillController {
    /// How long "Saving the words" waits before it stops claiming the screen. The words are still awaited.
    static let patience: Duration = .seconds(20)

    struct Parts {
        var recorder: VoiceRecorder
        var transcriber: VoiceTranscriber
        var presenter: any VoicePillPresenter
        var claim: RecordingClaim
        var claimEscape: (@escaping @MainActor @Sendable () -> Void) -> EscapeKeyClaim
        /// Whether the system's microphone prompt is about to be shown.
        var microphoneUndecided: () -> Bool
        var openNote: (UUID) -> Void
        var openModels: () -> Void
        var openMicrophoneSettings: () -> Void
        /// VoiceOver or Switch Control runs.
        var assisted: () -> Bool
        /// The system's double-click time: the question stands that long before "Discard" counts.
        var doubleClickInterval: () -> Duration
        var clock: any Clock<Duration>
    }

    private let parts: Parts
    private var flow = VoicePillFlow()
    /// What is on the screen; `nil` while the pill is hidden.
    private var shown: VoicePillState?
    private var observing: [Task<Void, Never>] = []
    private var hiding: Task<Void, Never>?
    private var waiting: Task<Void, Never>?
    /// Held while a recording is on the screen, also when the claim got nothing, so it is asked for once.
    private var escape: EscapeKeyClaim?
    private let uptime: @Sendable () -> Duration
    /// When the question on the screen was first shown; `nil` while there is none.
    private var askedAt: Duration?

    var state: VoicePillState? { flow.state }

    init(_ parts: Parts) {
        self.parts = parts
        uptime = VoiceRecorder.uptime(of: parts.clock)
        parts.presenter.onAction = { [weak self] id in self?.perform(id) }
    }

    func activate() {
        deactivate()
        // Taken here, not inside the tasks: nothing published from now on is missed.
        let statuses = parts.recorder.statuses.stream()
        let results = parts.transcriber.results.stream()
        let holders = parts.claim.changes()
        observing = [
            Task { [weak self] in
                for await status in statuses {
                    guard !Task.isCancelled else { return }
                    self?.recorderChanged(status)
                }
            },
            Task { [weak self] in
                for await result in results {
                    guard !Task.isCancelled else { return }
                    self?.wordsArrived(result)
                }
            },
            Task { [weak self] in
                for await holder in holders {
                    guard !Task.isCancelled else { return }
                    if holder == .dictation { self?.dictationStarted() }
                }
            },
        ]
    }

    /// The plugin stops: the pill goes and Escape is given back. The recording itself is the recorder's business.
    func deactivate() {
        for task in observing { task.cancel() }
        observing = []
        waiting?.cancel()
        waiting = nil
        flow = VoicePillFlow()
        render()
    }

    /// The shortcut and the menu.
    func toggle() async {
        guard await parts.recorder.toggle() else {
            flow.refusedWhileSaving()
            return render()
        }
    }

    func perform(_ id: String) {
        switch id {
        case VoicePillAction.stop:
            let recorder = parts.recorder
            Task { await recorder.stop() }
        case VoicePillAction.cancel:
            cancel()
        case VoicePillAction.keep:
            flow.keepRecording()
            render()
        case VoicePillAction.discard:
            // "Discard" appears under the pointer that pressed the ✕, so the second click of a double click would
            // delete the recording for good. A press that comes too early does nothing: the question stays.
            guard let askedAt, uptime() - askedAt >= parts.doubleClickInterval() else { return }
            if flow.discardChosen() { discard() }
            render()
        case VoicePillAction.open:
            guard let note = flow.state?.openedNote else { return }
            parts.openNote(note)
            dismiss()
        case VoicePillAction.download:
            parts.openModels()
            dismiss()
        case VoicePillAction.allow:
            parts.openMicrophoneSettings()
            dismiss()
        default:
            break
        }
    }

    /// Escape or the ✕.
    private func cancel() {
        if flow.cancel() { discard() }
        render()
    }

    private func discard() {
        let recorder = parts.recorder
        Task { await recorder.discard() }
    }

    private func dismiss() {
        flow.dismiss()
        render()
    }

    private func recorderChanged(_ status: VoiceRecordingStatus) {
        let awaited = flow.awaited
        flow.recorder(status, microphoneUndecided: status.phase == .starting && parts.microphoneUndecided())
        if flow.awaited != awaited { waitForWords() }
        render()
    }

    private func wordsArrived(_ result: VoiceTranscriber.Result) {
        let before = flow.state
        flow.result(note: result.note, result.outcome)
        guard flow.state != before else { return }
        // Late words do not cover the pill of a dictation that stands in the same place.
        if shown == nil, parts.claim.isHeld(by: .dictation) { flow.dismiss() }
        render()
    }

    /// A dictation's pill stands where this one does: a finished message gives way.
    private func dictationStarted() {
        switch flow.state {
        case nil, .starting, .recording, .question, .discarding, .refused: return
        default: dismiss()
        }
    }

    private func waitForWords() {
        waiting?.cancel()
        waiting = nil
        guard flow.awaited != nil else { return }
        let clock = parts.clock
        waiting = Task { [weak self] in
            do { try await clock.sleep(for: Self.patience) } catch { return }
            guard !Task.isCancelled, let self else { return }
            flow.patienceRanOut()
            render()
        }
    }

    /// Escape is the voice note's only while its recording is on the screen; every ending gives it back.
    private func holdEscape() {
        switch flow.state {
        case .recording, .question:
            guard escape == nil else { return }
            let claim = parts.claimEscape { [weak self] in self?.cancel() }
            escape = claim
            flow.escapeClaimed(claim.isActive)
        default:
            escape?.release()
            escape = nil
        }
    }

    private func render() {
        holdEscape()
        if case .question? = flow.state { askedAt = askedAt ?? uptime() } else { askedAt = nil }
        guard let state = flow.state else {
            hiding?.cancel()
            hiding = nil
            if shown != nil { parts.presenter.hide() }
            shown = nil
            return
        }
        let previous = shown
        shown = state
        parts.presenter.show(state, announcement: state.announcement(after: previous))
        // A level update of the same state restarts no timer.
        guard state != previous else { return }
        hiding?.cancel()
        hiding = nil
        guard let delay = state.hidesAfter(assisted: parts.assisted()) else { return }
        let clock = parts.clock
        hiding = Task { [weak self] in
            do { try await clock.sleep(for: delay) } catch { return }
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }
}
