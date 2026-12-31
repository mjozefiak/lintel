import Foundation
import LintelSpeech

/// What the meeting HUD shows (spec: UI/UX → HUD recording). Pure data, so every state, its texts, its buttons
/// and its VoiceOver announcements are testable without a window. It carries counts, durations and levels,
/// never transcript text or audio.
enum MeetingHUDState: Equatable, Sendable {
    /// The microphone prompt is on screen.
    case allowMicrophone
    case recording(Recording)
    /// The recording ended and the transcript is being completed.
    case finishing
    case processing(Processing)
    /// The meeting is in the library.
    case saved
    /// The meeting is in the library but the transcript or the audio could not be finished; "Dokończ" can.
    case savedIncomplete
    /// Notes and actions are done and at least one action was found (actions step 2.8, Stage 1: on this pill).
    /// `ReadyActionsAnnouncer` says when, `MeetingController.showReadyActions` shows it.
    case ready(actions: Int)
    case problem(Problem)

    /// What the recording pill knows. Plain, it is the time, one wave of both tracks and the stop button.
    struct Recording: Equatable, Sendable {
        var elapsedSeconds = 0
        /// 0...1 loudness of the microphone ("Ja") and of the system audio.
        var micLevel: Float = 0
        var systemLevel: Float = 0
        /// Which tracks this recording has; a track that is off shows no meter.
        var recordsMicrophone = true
        var recordsSystem = true
        /// The speech model is still loading; recording already runs.
        var loadingModel = false
        /// The speech model could not be taken (`true`: another model is in use); the text comes after the
        /// meeting.
        var modelUnavailable: Bool?
        /// Seconds until the recording stops by itself, once the countdown has started.
        var secondsLeft: Int?
        /// The "tell the participants" line, shown in the first seconds only.
        var showsConsent = false
        /// No signal on the system track for the first 20 s.
        var noSystemAudio = false
        /// The microphone track, expected to record, delivered only digital silence (every sample zero) for
        /// about 10 s. Cleared as soon as any sound returns; never stored.
        var noMicrophoneAudio = false
        var lowDisk = false
        /// A track ended while recording (device unplugged, permission revoked, stalled).
        var lost: Set<AudioChannel> = []
        /// A track that could not be started at all.
        var unavailable: Set<AudioChannel> = []
        /// The library could not take a segment or the spool failed; the transcript may be incomplete.
        var writeProblem = false
        /// Speech detection stopped working: the audio is still recorded, the text is finished later.
        var detectionFailed = false
        /// The microphone chosen in Settings is not available and the system's input is recorded instead.
        var microphoneFallback: MicrophoneFallback?
        /// "Try again" was pressed and the microphone is being started again.
        var retryingMicrophone = false

        var notice: Notice? {
            if lowDisk { return .lowDisk }
            if writeProblem { return .writeProblem }
            if retryingMicrophone, recordsMicrophone, lost.contains(.mic) || unavailable.contains(.mic) {
                return .retryingMicrophone
            }
            if lost.contains(.mic) { return .deviceDisconnected }
            if lost.contains(.system) { return .systemAudioLost }
            if unavailable.contains(.mic), recordsMicrophone { return .microphoneNotRecorded }
            if detectionFailed { return .detectionFailed }
            if let microphoneFallback, recordsMicrophone, !showsConsent {
                return .microphoneFallback(microphoneFallback)
            }
            if noMicrophoneAudio, recordsMicrophone { return .noMicrophoneAudio }
            if unavailable.contains(.system) || noSystemAudio, recordsSystem { return .noSystemAudio }
            if let secondsLeft { return .limitCountdown(secondsLeft) }
            // The consent reminder has its window; a notice about the speech model, which is no problem, must not
            // hide it.
            if showsConsent { return .consent }
            if let busy = modelUnavailable { return .modelUnavailable(busy: busy) }
            if loadingModel { return .loadingModel }
            return nil
        }
    }

    /// The names for "“…” unavailable – using “…”"; either can be unknown. Never a UID.
    struct MicrophoneFallback: Equatable, Sendable {
        var requested: String?
        var using: String?
    }

    /// What the recording pill says besides the time: one line at a time.
    enum Notice: Equatable, Sendable {
        case lowDisk
        case writeProblem
        case detectionFailed
        case deviceDisconnected
        /// The microphone never started (and the automatic retries failed): only the system audio is recorded.
        case microphoneNotRecorded
        /// The chosen microphone is unavailable: the system's input is recorded instead.
        case microphoneFallback(MicrophoneFallback)
        case retryingMicrophone
        case systemAudioLost
        case noSystemAudio
        case noMicrophoneAudio
        case limitCountdown(Int)
        case modelUnavailable(busy: Bool)
        case loadingModel
        case consent
    }

    enum Processing: Equatable, Sendable {
        /// Speech is being turned into text from the spool (`remaining` segments left).
        case transcribing(remaining: Int)
        /// Speakers are being recognised and the meeting is being closed.
        case recognisingSpeakers
        /// Diarization is off: the meeting is only being closed.
        case closing
    }

    enum Problem: Equatable, Sendable {
        case modelMissing
        case modelUnavailable
        /// The Keychain refused (or the database failed): nothing can be recorded and nothing was deleted.
        case libraryUnavailable
        case microphoneDenied(offersSystemOnly: Bool)
        case noAudioInput
        case lowDiskAtStart
        /// A previous meeting is still being processed.
        case stillProcessing
        /// A model card is removing a model right now (`MeetingActivity.isRemovingModel`).
        case modelBeingRemoved
        /// A voice note records, and it records alone.
        case noteRecording
        case nothingHeard
        case couldNotStart
        case failed
    }

    /// A button of the pill.
    enum Action: String, Equatable, Sendable {
        case stop
        case openSettings
        /// The speech model is missing or unusable: `PluginContext.openModels`.
        case openModels
        case openMicrophoneSettings
        /// Starts a microphone that is not recording again (`MeetingSession.retryMicrophone`).
        case retryMicrophone
        case recordSystemAudioOnly
        case dismiss
        /// Opens the meeting whose actions are ready.
        case openMeeting
        /// The ✕ of the "Ready" pill: closes it before its time.
        case close
    }
}

extension MeetingHUDState {
    /// The full sentence of the state: what VoiceOver reads, the hover text after "End", and the pill's line where
    /// there is no shorter one.
    var title: String {
        switch self {
        case .allowMicrophone:
            String(
                localized: "Allow the microphone in the dialog",
                comment: "HUD pill: the system's microphone prompt is on screen")
        case .recording(let recording):
            recording.recordsSystem
                ? String(
                    localized: "Recording a meeting", comment: "HUD pill, VoiceOver: the meeting pill while recording")
                : String(
                    localized: "Recording a meeting, your microphone only",
                    comment: "HUD pill, VoiceOver: the meeting pill while only the microphone is recorded")
        case .finishing, .processing(.closing):
            String(localized: "Saving the meeting", comment: "HUD pill: hover, the recording is being saved")
        case .processing(.transcribing(let remaining)):
            String(
                localized: "Transcribing, \(remaining) left",
                comment: "HUD pill: hover, segments transcribed after the meeting; the number is what is left")
        case .processing(.recognisingSpeakers):
            String(localized: "Recognising speakers", comment: "HUD pill: hover, after the meeting")
        case .saved:
            String(localized: "Saved", comment: "HUD pill: the meeting was saved")
        case .savedIncomplete:
            String(localized: "Saved, incomplete", comment: "HUD pill: the meeting was saved without all of its text")
        case .ready(let actions):
            String(
                localized: "Ready · \(actions) actions",
                comment: "Meeting HUD after the notes and the actions are done; the number of actions found")
        case .problem(let problem):
            Self.problemTitle(problem)
        }
    }

    /// The pill's line: shorter than `title` after "End", where hovering gives the whole of it.
    var shortText: String {
        switch self {
        case .finishing, .processing(.closing):
            String(localized: "Saving", comment: "HUD pill: the recording is being saved")
        case .processing:
            String(localized: "Transcribing", comment: "HUD pill: the meeting is being turned into text")
        default:
            title
        }
    }

    private static func problemTitle(_ problem: Problem) -> String {
        switch problem {
        case .modelMissing:
            String(localized: "No speech model", comment: "HUD pill: no speech model is installed")
        case .modelUnavailable:
            String(
                localized: "Speech model isn't working",
                comment: "HUD pill: the speech model's folder is gone or loading it failed")
        case .libraryUnavailable:
            String(
                localized: "Meetings can't be saved now",
                comment: "HUD pill: the meetings library could not be opened")
        case .microphoneDenied:
            String(localized: "No microphone access", comment: "HUD pill: microphone access is denied")
        case .noAudioInput:
            String(localized: "No audio could be recorded", comment: "HUD pill: no track could start")
        case .lowDiskAtStart:
            String(localized: "Not enough disk space", comment: "HUD pill: the disk is too full to record a meeting")
        case .stillProcessing:
            String(
                localized: "Previous meeting still saving",
                comment: "HUD pill: a new recording was asked for while the last one is processed")
        case .modelBeingRemoved:
            String(
                localized: "Model is being removed, try soon",
                comment: "HUD pill: a recording was asked for while a speech model is removed")
        case .noteRecording:
            String(localized: "A note is being recorded", comment: "HUD pill: a voice note is recording")
        case .nothingHeard:
            String(localized: "Nothing heard", comment: "Meeting HUD when the meeting was too short and silent")
        case .couldNotStart:
            String(localized: "Recording didn't start", comment: "HUD pill: starting a meeting recording failed")
        case .failed:
            String(localized: "The meeting couldn't be saved", comment: "HUD pill: nothing of the meeting was kept")
        }
    }

    /// The line of a notice; `nil` for the countdown, which is the clock.
    static func lineText(_ notice: Notice) -> String? {
        switch notice {
        case .lowDisk:
            String(localized: "Low disk, ends soon", comment: "HUD pill: meeting, free disk space runs low")
        case .writeProblem:
            String(
                localized: "Saving problem, fix it later",
                comment: "HUD pill: meeting, text could not be saved while recording")
        case .detectionFailed:
            String(
                localized: "Still recording, finish the text later",
                comment: "HUD pill: meeting, text is no longer written while recording; it can be finished afterwards")
        case .deviceDisconnected:
            String(localized: "Microphone disconnected", comment: "HUD pill: meeting, the microphone went away")
        case .microphoneNotRecorded:
            String(localized: "Your mic isn't recording", comment: "HUD pill: meeting, the microphone did not start")
        case .microphoneFallback(let fallback):
            InputFallback(requestedName: fallback.requested, usingName: fallback.using).pillLine
        case .retryingMicrophone:
            String(localized: "Reconnecting the mic…", comment: "HUD pill: meeting, the microphone is started again")
        case .systemAudioLost:
            String(localized: "Others' audio stopped", comment: "HUD pill: meeting, the system audio stopped")
        case .noSystemAudio:
            String(localized: "Can't hear the others", comment: "HUD pill: meeting, the system audio is silent")
        case .noMicrophoneAudio:
            String(localized: "Can't hear your microphone", comment: "HUD pill: meeting, the microphone is silent")
        case .limitCountdown:
            nil
        case .modelUnavailable, .loadingModel:
            String(
                localized: "Text comes after the meeting",
                comment: "HUD pill: meeting, the text is not written while recording")
        case .consent:
            String(localized: "Tell people you are recording", comment: "HUD pill: meeting, reminder at the start")
        }
    }

    /// What VoiceOver reads for a notice: the line, but for a replaced microphone with both devices' names.
    private static func spokenText(_ notice: Notice) -> String? {
        if case .microphoneFallback(let fallback) = notice {
            return InputFallback(requestedName: fallback.requested, usingName: fallback.using).message
        }
        return lineText(notice)
    }

    /// Every button of the pill, hover-only ones included.
    var actions: [Action] {
        switch self {
        case .recording(let recording):
            switch recording.notice {
            case .noSystemAudio?, .systemAudioLost?: [.openSettings, .stop]
            case .noMicrophoneAudio?: [.openMicrophoneSettings, .stop]
            case .microphoneNotRecorded?, .deviceDisconnected?: [.retryMicrophone, .stop]
            default: [.stop]
            }
        case .saved, .savedIncomplete:
            [.openMeeting]
        case .ready:
            [.openMeeting, .close]
        case .problem(.modelMissing), .problem(.modelUnavailable):
            [.openModels]
        case .problem(.libraryUnavailable):
            [.openSettings]
        case .problem(.microphoneDenied(let offersSystemOnly)):
            offersSystemOnly ? [.openMicrophoneSettings, .recordSystemAudioOnly, .dismiss] : [.openMicrophoneSettings]
        default:
            // The system's prompt decides about the microphone: the pill asking for it has no button.
            []
        }
    }

    /// What a button shows (the stop button and the ✕ show no text: this is what they are called).
    func title(for action: Action) -> String {
        switch action {
        case .stop:
            String(localized: "End recording", comment: "Meeting HUD button that ends the recording")
        case .openSettings:
            String(localized: "Fix", comment: "HUD pill: button that opens the place that fixes it")
        case .openModels:
            self == .problem(.modelMissing)
                ? String(localized: "Download", comment: "HUD pill: the missing-model pill's button")
                : String(localized: "Fix", comment: "HUD pill: button that opens the place that fixes it")
        case .openMicrophoneSettings:
            if case .problem = self {
                String(localized: "Allow", comment: "HUD pill: button that opens a privacy pane")
            } else {
                String(localized: "Fix", comment: "HUD pill: button that opens the place that fixes it")
            }
        case .retryMicrophone:
            String(localized: "Try again", comment: "Meeting HUD button that starts the microphone again")
        case .recordSystemAudioOnly:
            String(localized: "Only the others", comment: "HUD pill: record the other people without your microphone")
        case .dismiss:
            String(localized: "Cancel", comment: "Meeting HUD button that dismisses the message")
        case .openMeeting:
            String(localized: "Open", comment: "Meeting HUD button that opens the saved meeting")
        case .close:
            String(localized: "Close", comment: "Meeting HUD button that closes the pill (read by VoiceOver)")
        }
    }

    /// What VoiceOver calls the button, when its title is the short form.
    func accessibilityName(for action: Action) -> String {
        guard action == .recordSystemAudioOnly else { return title(for: action) }
        return String(localized: "Record others only", comment: "HUD pill, VoiceOver: the full name of the button")
    }

    var isRecording: Bool {
        if case .recording = self { return true }
        return false
    }

    /// How long a final state stays before the HUD disappears; `nil` while the state is live. A message with
    /// a decision in it stays longer.
    var hidesAfter: Duration? {
        switch self {
        case .saved: .seconds(3)
        case .savedIncomplete: .seconds(6)
        case .ready: .seconds(8)
        case .problem(.microphoneDenied(offersSystemOnly: true)): .seconds(20)
        case .problem: .seconds(5)
        default: nil
        }
    }

    /// `hidesAfter`, but at least 20 s for a pill with a button when `assisted` (VoiceOver or Switch Control runs).
    func hidesAfter(assisted: Bool) -> Duration? {
        guard assisted, !actions.isEmpty, let delay = hidesAfter else { return hidesAfter }
        return max(delay, .seconds(20))
    }

    /// What VoiceOver says when the state appears (spec: announcements on start and stop). Levels, the clock
    /// and the countdown's ticks stay silent; a new notice is read once.
    var announcement: String? {
        switch self {
        case .recording(let recording):
            if let notice = recording.notice, notice != .consent, notice != .loadingModel {
                return Self.spokenText(notice)
            }
            return String(
                localized: "Meeting recording started",
                comment: "VoiceOver announcement when a meeting recording starts")
        case .finishing:
            return String(
                localized: "Meeting recording stopped",
                comment: "VoiceOver announcement when a meeting recording stops")
        case .saved, .savedIncomplete, .ready, .problem:
            return title
        default:
            return nil
        }
    }

    /// What VoiceOver says once, when the countdown before the recording limit begins; `nil` outside it.
    var countdownAnnouncement: String? {
        guard case .recording(let recording) = self else { return nil }
        return recording.countdownLine
    }

    /// The label of the whole pill for VoiceOver: the state, the time, the notice and the countdown.
    var accessibilityLabel: String {
        guard case .recording(let recording) = self else { return title }
        return [
            title, Self.clock(recording.elapsedSeconds), recording.notice.flatMap(Self.spokenText),
            recording.countdownLine,
        ].compactMap { $0 }.joined(separator: ". ")
    }

    /// `m:ss`, or `h:mm:ss` from an hour on.
    static func clock(_ seconds: Int) -> String {
        let total = max(0, seconds)
        if total >= 3_600 {
            return String(format: "%d:%02d:%02d", total / 3_600, (total % 3_600) / 60, total % 60)
        }
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
