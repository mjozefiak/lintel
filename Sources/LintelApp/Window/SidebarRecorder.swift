import AppKit
import LintelKit
import LintelUI
import Observation
import SwiftUI

/// The state behind the sidebar's Record button (LIN-144): the first active plugin's `LiveRecorder`, what it is doing
/// and why it last refused to start. The shell knows no plugin: it sees only the contract. Nothing here logs.
@Observable
final class SidebarRecorderModel {
    /// Where the fix buttons of a refusal lead; the shell owns navigation.
    struct Navigation {
        /// Settings → Models, opened for the plugin that owns the recording.
        var openModels: (PluginID) -> Void = { _ in }
        /// A System Settings page.
        var openURL: (URL) -> Void = { _ in }
    }

    /// `nil`: no plugin records, so there is no button.
    private(set) var state: SidebarRecordState?
    /// Why the last press did not start a recording; `nil` once another press, a recording or the user ends it, or
    /// what it was about is over.
    private(set) var failure: LiveRecordingFailure?

    @ObservationIgnored private let provider: () -> (any LiveRecorder)?
    @ObservationIgnored private let navigation: Navigation
    @ObservationIgnored private let announce: (String) -> Void
    @ObservationIgnored private var recorder: (any LiveRecorder)?
    /// The last status the recorder sent (tests wait on it).
    @ObservationIgnored private(set) var status: LiveRecordingStatus = .idle
    @ObservationIgnored private var subscription: Task<Void, Never>?
    /// From the press until the recorder's status says what runs: a second press in between does nothing.
    @ObservationIgnored private var isStarting = false
    /// `start()` returned; the next status ends `isStarting`.
    @ObservationIgnored private var awaitsStatus = false
    /// The press that runs was asked to say its refusal, and it could.
    @ObservationIgnored private var isAskedToSay = false
    /// The press that runs (tests wait on it).
    @ObservationIgnored private(set) var attempt: Task<Void, Never>?
    /// Where a refusal is said (`SidebarRecordBlock` marks it).
    @ObservationIgnored let place = OnScreenPlace()
    @ObservationIgnored private let isOnScreen: (() -> Bool)?

    /// - Parameter isOnScreen: whether the refusal would be seen; `nil` asks `place` (tests answer themselves).
    init(
        recorder: @escaping () -> (any LiveRecorder)?, navigation: Navigation = Navigation(),
        announce: @escaping (String) -> Void = { AccessibilityNotification.Announcement($0).post() },
        isOnScreen: (() -> Bool)? = nil
    ) {
        provider = recorder
        self.navigation = navigation
        self.announce = announce
        self.isOnScreen = isOnScreen
    }

    deinit {
        subscription?.cancel()
    }

    /// Reads the recorder again (a plugin was switched on or off) and follows its status anew: a deactivated recorder
    /// finishes its streams.
    func refresh() {
        let found = provider()
        if found !== recorder {
            status = .idle
            failure = nil
        }
        recorder = found
        follow()
        update()
    }

    /// Starts a recording, once: a press while one is starting or running does nothing.
    func press() {
        guard let recorder, state == .ready else { return }
        failure = nil
        isAskedToSay = false
        isStarting = true
        awaitsStatus = false
        update()
        attempt = Task { [weak self] in
            var refusal: LiveRecordingFailure?
            do {
                // Asked when the recorder has a reason: with nobody to read it here, the pill says it.
                try await recorder.start(saysRefusal: { [weak self, weak recorder] in
                    guard let self, let recorder else { return false }
                    return self.says(refusalOf: recorder)
                })
            } catch let reason as LiveRecordingFailure {
                refusal = reason
            } catch is CancellationError {
            } catch {
                refusal = .other
            }
            self?.finishedStarting(refusal, by: recorder)
        }
    }

    func dismissFailure() {
        failure = nil
    }

    /// The button under a refusal that leads to the place that fixes it.
    func fixFailure() {
        guard let failure, let recorder, let fix = RecordFailureCopy.fix(failure) else { return }
        switch fix {
        case .models: navigation.openModels(recorder.pluginID)
        case .microphoneSettings: navigation.openURL(Permission.microphone.settingsURL)
        }
        self.failure = nil
    }

    #if DEBUG
    /// The design gallery's fixed picture of one state; it follows no stream and starts nothing.
    func preview(_ recorder: any LiveRecorder, status: LiveRecordingStatus, failure: LiveRecordingFailure?) {
        self.recorder = recorder
        self.status = status
        self.failure = failure
        update()
    }
    #endif

    /// The same condition as `finishedStarting`'s, plus the place being on screen.
    private func says(refusalOf starter: any LiveRecorder) -> Bool {
        isAskedToSay = starter === recorder && (isOnScreen?() ?? place.isOnScreen)
        return isAskedToSay
    }

    private func finishedStarting(_ refusal: LiveRecordingFailure?, by starter: any LiveRecorder) {
        // Only what it was asked to say: else the recording panel or the pill says it. A recorder that went away
        // meanwhile (its plugin was switched off) has nothing to say.
        if isAskedToSay, let refusal, starter === recorder {
            failure = refusal
            announce(RecordFailureCopy.sentence(refusal))
        }
        // What the recorder says now decides the button: without this, the status may still be on its way and the
        // button would offer a second start for a moment.
        awaitsStatus = true
        follow()
        if recorder == nil { apply(.idle) }
    }

    private func follow() {
        subscription?.cancel()
        subscription = nil
        guard let recorder else {
            isStarting = false
            return
        }
        let stream = recorder.status()
        subscription = Task { [weak self] in
            for await status in stream {
                guard !Task.isCancelled else { return }
                self?.apply(status)
            }
        }
    }

    private func apply(_ new: LiveRecordingStatus) {
        let old = status
        status = new
        if awaitsStatus {
            awaitsStatus = false
            isStarting = false
        }
        switch new {
        // A recording that runs after all (the shortcut, the pill) makes the last refusal old news.
        case .starting, .recording: failure = nil
        case .idle, .failed:
            // A refusal about what the recorder was doing goes once it stopped doing it. Only a change counts: one
            // given while the recorder says it is at rest keeps its reason.
            switch (failure, old) {
            case (.stillProcessing, .processing), (.alreadyRecording, .processing): failure = nil
            default: break
            }
        case .processing: break
        }
        update()
    }

    private func update() {
        let next: SidebarRecordState? =
            if recorder == nil {
                nil
            } else if isStarting {
                .recording
            } else {
                switch status {
                case .starting, .recording: .recording
                // A meeting being written, or one that failed: the recorder says on the press whether it can start.
                case .idle, .processing, .failed: .ready
                }
            }
        if next != state { state = next }
    }
}

/// The words of a refused start. The pill's own sentences where it has one, so the app says one thing one way.
enum RecordFailureCopy {
    enum Fix: Equatable {
        case models
        case microphoneSettings
    }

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
        // Short, so it stays on one line in the sidebar; `spokenTitle` names the page.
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
}

/// The Record button and, under it, why the last press did not start: the top of the main window's sidebar. In the
/// slim rail there is no room for a sentence, so it opens beside the button.
struct SidebarRecordBlock: View {
    let model: SidebarRecorderModel
    let state: SidebarRecordState
    @Environment(\.lintelSidebarRail) private var rail
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        VStack(alignment: .leading, spacing: LintelSpacing.s) {
            SidebarRecordButton(state: state) { model.press() }
                .accessibilityIdentifier("sidebar.record")
                .popover(isPresented: railNotice, arrowEdge: .trailing) {
                    // The popover is the box here.
                    notice(isBoxed: false)
                        .frame(width: (240 * textSize.scale).rounded())
                }
            if !rail, model.failure != nil {
                notice(isBoxed: true)
            }
        }
        .background(OnScreenMarker(model.place))
        // The rows keep this margin themselves, so the button and the card share the selected row's edges.
        .padding(.horizontal, rail ? 0 : SidebarRow.rowInset)
    }

    private var railNotice: Binding<Bool> {
        Binding(
            get: { rail && model.failure != nil },
            set: { if !$0 { model.dismissFailure() } })
    }

    @ViewBuilder private func notice(isBoxed: Bool) -> some View {
        if let failure = model.failure {
            SidebarRecordNotice(
                failure: failure, isBoxed: isBoxed, fix: { model.fixFailure() },
                dismiss: { model.dismissFailure() })
        }
    }
}

/// One refusal: the sentence, the button that leads to the fix where there is one, and a close button.
struct SidebarRecordNotice: View {
    let failure: LiveRecordingFailure
    /// A card of its own under the button; in a popover there is none.
    var isBoxed = true
    let fix: () -> Void
    let dismiss: () -> Void
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        VStack(alignment: .leading, spacing: LintelSpacing.s) {
            HStack(alignment: .top, spacing: LintelSpacing.xs) {
                Text(verbatim: RecordFailureCopy.sentence(failure))
                    .font(textSize.lintelFont(.supporting))
                    .foregroundStyle(LintelBrand.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // Level with the middle of the close button's circle.
                    .padding(.top, LintelSpacing.xs * textSize.scale)
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                }
                .buttonStyle(
                    LintelCircleButtonStyle(
                        accessibilityLabel: Text("Dismiss", comment: "Button that dismisses a notice")))
            }
            if let kind = RecordFailureCopy.fix(failure) {
                Button(action: fix) {
                    Text(verbatim: RecordFailureCopy.title(kind))
                }
                .buttonStyle(LintelSecondaryButtonStyle())
                .lintelCompactButtons()
                .accessibilityLabel(Text(verbatim: RecordFailureCopy.spokenTitle(kind)))
                // Voice Control also answers to the words on the button.
                .accessibilityInputLabels([
                    Text(verbatim: RecordFailureCopy.title(kind)), Text(verbatim: RecordFailureCopy.spokenTitle(kind)),
                ])
            }
        }
        .padding(LintelSpacing.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            isBoxed ? LintelBrand.card : Color.clear, in: RoundedRectangle(cornerRadius: LintelRadius.row)
        )
        .overlay(
            RoundedRectangle(cornerRadius: LintelRadius.row)
                .strokeBorder(isBoxed ? LintelBrand.hairline : Color.clear, lineWidth: 1))
    }
}
