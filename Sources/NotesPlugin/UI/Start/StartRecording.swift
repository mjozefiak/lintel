import LintelKit
import LintelUI
import Observation
import SwiftUI

/// "Record a meeting" of the first day. It only ever STARTS a recording, through the meetings plugin's
/// `LiveRecorder`: the record command also stops, so a second press would end what the first one began. One start at
/// a time, and a refused one is said under the row. Nothing here logs.
@MainActor @Observable
final class StartRecording {
    /// Why the last press did not start a recording; `nil` once another press, a recording or leaving Start ends it.
    private(set) var failure: LiveRecordingFailure?
    private var isStarting = false
    private var status: LiveRecordingStatus = .idle
    /// Bumped when the recorder may have come or gone: the provider is not observed, so the row is drawn again.
    private var recorderRevision = 0
    /// The last recording seen running, so it is read once.
    @ObservationIgnored private var seen: NoteKey?
    /// The press that runs (tests wait on it).
    @ObservationIgnored private(set) var attempt: Task<Void, Never>?
    /// The press that runs was asked to say its refusal, and it could.
    @ObservationIgnored private var isAskedToSay = false
    @ObservationIgnored private let provider: @MainActor () -> (any LiveRecorder)?
    @ObservationIgnored private let sourceSetChanges: @Sendable () -> AsyncStream<Void>
    @ObservationIgnored private let announce: (String) -> Void
    @ObservationIgnored private let openModels: @MainActor () -> Void
    @ObservationIgnored private let openURL: @MainActor (URL) -> Void
    /// Where a refusal is said (`StartFirstDay` marks the meeting row).
    @ObservationIgnored let place = OnScreenPlace()
    @ObservationIgnored private let isOnScreen: (@MainActor () -> Bool)?

    /// - Parameter isOnScreen: whether the refusal would be seen; `nil` asks `place` (tests answer themselves).
    init(
        recorder: @escaping @MainActor () -> (any LiveRecorder)?,
        changes: @escaping @Sendable () -> AsyncStream<Void> = { AsyncStream { $0.finish() } },
        announce: @escaping (String) -> Void = { AccessibilityNotification.Announcement($0).post() },
        openModels: @escaping @MainActor () -> Void = {},
        openURL: @escaping @MainActor (URL) -> Void = { _ in },
        isOnScreen: (@MainActor () -> Bool)? = nil
    ) {
        provider = recorder
        sourceSetChanges = changes
        self.announce = announce
        self.openModels = openModels
        self.openURL = openURL
        self.isOnScreen = isOnScreen
    }

    /// Whether a meetings recorder exists: without one the row is text.
    var isAvailable: Bool {
        _ = recorderRevision
        return provider() != nil
    }

    /// A recording is starting or running: the row is off (stopping stays with the pill and the shortcut).
    var isBusy: Bool {
        if isStarting { return true }
        switch status {
        case .starting, .recording: return true
        // A meeting being written, or one that failed: the recorder says on the press whether it can start.
        case .idle, .processing, .failed: return false
        }
    }

    func press() {
        guard !isBusy, let recorder = provider() else { return }
        failure = nil
        isAskedToSay = false
        isStarting = true
        attempt = Task { [weak self] in
            var refusal: LiveRecordingFailure?
            do {
                // Asked when the recorder has a reason: with nobody to read it here, the pill says it.
                try await recorder.start(saysRefusal: { [weak self] in self?.saysRefusal() ?? false })
            } catch let reason as LiveRecordingFailure {
                refusal = reason
            } catch is CancellationError {
                // The user ended it: nothing to say.
            } catch {
                refusal = .other
            }
            // What the recorder says now decides the row, so no second press slips in before its status arrives.
            var statuses = recorder.status().makeAsyncIterator()
            let now = await statuses.next()
            self?.finishedStarting(refusal, status: now ?? .idle)
        }
    }

    /// Follows the recorder while Start is on screen, so a recording started elsewhere turns the row off.
    /// `began` runs once for each recording it sees run: the meetings plugin signals no change at a start, so
    /// without a read of its own Start would not show the meeting until it ends. Each change of the plugins takes
    /// the recorder of then: Meetings may come up after the window, and a plugin switched off ends its streams.
    /// Returns when cancelled, or when there is nothing left to follow.
    func follow(began: @escaping @MainActor () async -> Void = {}) async {
        // Subscribed before the recorder is asked for, so a change made in between is not lost.
        let changes = sourceSetChanges()
        seen = nil
        var following = followRecorder(began)
        for await _ in changes {
            if Task.isCancelled { break }
            following.cancel()
            following = followRecorder(began)
        }
        let last = following
        if Task.isCancelled { last.cancel() }
        await withTaskCancellationHandler {
            await last.value
        } onCancel: {
            last.cancel()
        }
    }

    private func followRecorder(_ began: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        recorderRevision += 1
        guard let recorder = provider() else {
            // Nothing of a recorder that went away stands.
            status = .idle
            failure = nil
            return Task {}
        }
        let statuses = recorder.status()
        return Task { [weak self] in
            for await status in statuses {
                if Task.isCancelled { return }
                await self?.take(status, began: began)
            }
        }
    }

    private func take(_ status: LiveRecordingStatus, began: @MainActor () async -> Void) async {
        apply(status)
        guard case .recording(let key, _, _, _) = status, key != seen else { return }
        seen = key
        await began()
    }

    func dismissFailure() { failure = nil }

    /// Takes the user to where the refusal can be fixed: the same places as the sidebar's Record button
    /// (`RecordFailureCopy`, pinned by `StartRecordRefusalTests`).
    func fixFailure() {
        guard let failure, let fix = Self.fix(failure) else { return }
        switch fix {
        case .models: openModels()
        case .microphoneSettings:
            if let url = Self.microphoneSettings { openURL(url) }
        }
        self.failure = nil
    }

    #if DEBUG
    /// The design gallery's fixed picture of a refused start.
    func preview(failure: LiveRecordingFailure) { self.failure = failure }
    #endif

    /// The same condition as `finishedStarting`'s, plus the row being on screen.
    private func saysRefusal() -> Bool {
        isAskedToSay = provider() != nil && (isOnScreen?() ?? place.isOnScreen)
        return isAskedToSay
    }

    private func finishedStarting(_ refusal: LiveRecordingFailure?, status: LiveRecordingStatus) {
        isStarting = false
        apply(status)
        // Only what it was asked to say: else the recording panel or the pill says it. A recorder that went away
        // meanwhile (its plugin was switched off) has nothing to say.
        guard isAskedToSay, let refusal, provider() != nil else { return }
        failure = refusal
        announce(Self.sentence(refusal))
    }

    private func apply(_ new: LiveRecordingStatus) {
        status = new
        // A recording that runs after all (the shortcut, the pill) makes the last refusal old news.
        switch new {
        case .starting, .recording: failure = nil
        case .idle, .processing, .failed: break
        }
    }

    /// Where a refusal can be fixed, for the ones that can be.
    enum Fix: Equatable {
        case models
        case microphoneSettings
    }

    /// System Settings → Privacy & Security → Microphone (the shell's `Permission.microphone.settingsURL`).
    static let microphoneSettings = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")

    static func fix(_ failure: LiveRecordingFailure) -> Fix? {
        switch failure {
        case .modelMissing: .models
        case .microphoneDenied: .microphoneSettings
        case .alreadyRecording, .libraryUnavailable, .stillProcessing, .noAudioInput, .lowDisk, .modelBusy,
            .noteRecording, .discarded, .other:
            nil
        }
    }

    static func title(_ fix: Fix) -> String {
        switch fix {
        case .models:
            String(
                localized: "Get It in Models",
                comment: "Settings banner button: opens the Models pane on the missing model")
        case .microphoneSettings:
            String(localized: "Open Settings", comment: "Command palette: opens Settings")
        }
    }

    /// What VoiceOver and Voice Control call the button.
    static func spokenTitle(_ fix: Fix) -> String {
        switch fix {
        case .models: title(fix)
        case .microphoneSettings: String(localized: "Open Microphone Settings", comment: "Meeting HUD button")
        }
    }

    /// The words of a refused start: the pill's own sentences, so the app says one thing one way (the sidebar's
    /// Record button says the same ones, `RecordFailureCopy`).
    static func sentence(_ failure: LiveRecordingFailure) -> String {
        switch failure {
        case .microphoneDenied:
            String(localized: "Microphone not allowed", comment: "Meeting HUD when microphone access is denied")
        case .alreadyRecording:
            String(
                localized: "A recording is already running",
                comment: "Main window sidebar: Record while something records")
        case .libraryUnavailable:
            String(
                localized: "The meetings library is unavailable",
                comment: "Meeting HUD when the library could not be opened (Keychain or database)")
        case .modelMissing:
            String(
                localized: "Download a speech model in Settings",
                comment: "Meeting HUD when no speech model is installed")
        case .stillProcessing:
            String(
                localized: "The previous meeting is still being processed",
                comment: "Meeting HUD when a new recording is requested while one is being processed")
        case .noAudioInput:
            String(localized: "No audio source could be started", comment: "Meeting HUD when no track could start")
        case .lowDisk:
            String(
                localized: "Not enough free disk space to record",
                comment: "Meeting HUD when the disk has less than 1.5 GB free")
        case .modelBusy:
            String(
                localized: "A speech model is being removed – try again in a moment",
                comment: "Meeting HUD when a recording is requested while a model is being removed in Settings")
        case .noteRecording:
            String(localized: "A note is being recorded", comment: "HUD pill: a voice note is recording")
        case .discarded:
            String(localized: "Nothing heard", comment: "Meeting HUD when the meeting was too short and silent")
        case .other:
            String(localized: "The recording could not start", comment: "Meeting HUD when starting failed")
        }
    }
}
