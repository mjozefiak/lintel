import Foundation
import LintelKit

/// What the recording panel says (LIN-145). Pure: the recorder's status, its details and the last refused start in;
/// words and one button out. The view only draws it. Nothing the status and the details do not say is claimed here.
struct RecordingPanelContent: Equatable {
    enum Ring: Equatable {
        case live, warning, error, work
    }

    enum Action: Equatable {
        case fixCallAudio
        case retryMicrophone
        case microphoneSettings
        case models
        case tryAgain
    }

    struct Fix: Equatable {
        var action: Action
        var title: String
    }

    /// The meeting once it is saved: what has a row and My notes. While it records it also has an end button.
    struct Recording: Equatable {
        var key: NoteKey
        /// When it started; `nil` when this window did not see it record.
        var since: Date?
        var remindsToTellOthers: Bool
        /// `nil` once the recording has ended.
        var endTitle: String?
    }

    var ring: Ring
    var title: String
    var detail: String?
    var fix: Fix?
    /// The line about the microphone used in place of the chosen one.
    var microphoneFallback: String?
    /// Why the recording ended by itself (a disk that ran low).
    var diskLine: String?
    var recording: Recording?
    /// What stands for the title while only a number in it changes, so VoiceOver does not read every number.
    var steadyTitle: String?

    /// What VoiceOver is told; a change of it is a change of the panel's state.
    var spoken: String { [steadyTitle ?? title, detail, diskLine].compactMap { $0 }.joined(separator: " ") }

    /// - Parameters:
    ///   - details: `nil` until the recorder said them.
    ///   - failure: why the last start that had no note was refused; a recording that runs or starts outranks it.
    ///   - since: when the recording now being processed started, if this window saw it.
    ///   - recordingRemoved: of a `discarded` failure, whether the removal of the recording is confirmed.
    static func make(
        status: LiveRecordingStatus, details: LiveRecordingDetails?, failure: LiveRecordingFailure?,
        since started: Date? = nil, recordingRemoved: Bool = false
    ) -> RecordingPanelContent? {
        switch status {
        case .starting:
            return RecordingPanelContent(ring: .work, title: starting)
        case .recording(let key, let since, let hearing, let warning):
            var content = live(
                hearing: hearing, warning: warning, microphoneLeftOut: details?.microphoneLeftOut == true)
            content.microphoneFallback = details?.microphoneFallback.map { fallbackLine(used: $0.used) }
            content.recording = Recording(
                key: key, since: since, remindsToTellOthers: details?.remindsToTellOthers == true,
                // Without the details nothing says that notes follow, so the button only says what it surely does.
                endTitle: details?.writesNotes == true ? stopAndWriteNotes : stopRecording)
            return content
        // The recording has ended: no reminder and no end button, My notes stay until the meeting is ready.
        case .processing(let key, _):
            var content = processing(details?.stage)
            if details?.endedForLowDisk == true { content.diskLine = endedForLowDisk }
            content.recording = Recording(key: key, since: started, remindsToTellOthers: false, endTitle: nil)
            return content
        case .idle, .failed:
            return failure.flatMap { refused($0, recordingRemoved: recordingRemoved) }
        }
    }

    /// What is being done with the recording. The number of pieces left comes from the details alone; without the
    /// details it is the first stage.
    private static func processing(_ stage: LiveRecordingDetails.Stage?) -> RecordingPanelContent {
        switch stage {
        case .saving?, nil:
            return RecordingPanelContent(ring: .work, title: saving)
        case .transcribing(let remaining)?:
            let steady = String(
                localized: "Transcribing",
                comment: "Recording panel: the recording is being transcribed, how much is left is not known")
            guard remaining > 0 else { return RecordingPanelContent(ring: .work, title: steady) }
            return RecordingPanelContent(
                ring: .work,
                title: String(
                    localized: "Transcribing, \(remaining) left",
                    comment: "Recording panel: the recording is being transcribed; the number of pieces left"),
                steadyTitle: steady)
        case .recognisingSpeakers?:
            return RecordingPanelContent(
                ring: .work,
                title: String(
                    localized: "Processing: recognising speakers…",
                    comment: "Meeting HUD while the speakers are recognised after the meeting"))
        }
    }

    private static func live(
        hearing: LiveRecordingStatus.Hearing, warning: LiveRecordingStatus.Warning?, microphoneLeftOut: Bool
    ) -> RecordingPanelContent {
        let callWorks = hearing != .microphoneOnly && warning != .callAudioMissing && warning != .silence
        let othersOnly = callWorks ? keepsRecordingTheOthers : nil
        switch warning {
        case .microphoneLost:
            return RecordingPanelContent(
                ring: .warning, title: microphoneDisconnected, detail: othersOnly,
                fix: Fix(action: .retryMicrophone, title: tryAgain))
        case .callAudioMissing:
            return cannotHearTheOthers
        case .microphoneSilent:
            return RecordingPanelContent(
                ring: .warning, title: noMicrophoneAudio, detail: othersOnly,
                fix: Fix(action: .microphoneSettings, title: openPrivacySettings))
        case .silence, nil:
            break
        }
        // A microphone that records nothing is said before a quiet call. One the user left out records nothing
        // on purpose.
        if hearing == .callOnly, !microphoneLeftOut {
            return RecordingPanelContent(
                ring: .warning, title: microphoneNotRecorded, detail: othersOnly,
                fix: Fix(action: .retryMicrophone, title: tryAgain))
        }
        if !callWorks { return cannotHearTheOthers }
        return RecordingPanelContent(ring: .live, title: hearing == .callOnly ? recordsOnlyTheOthers : hearsEveryone)
    }

    /// Why nothing records, with the one button that leads out of it.
    private static func refused(
        _ failure: LiveRecordingFailure, recordingRemoved: Bool
    ) -> RecordingPanelContent? {
        func content(_ title: String, _ fix: Fix?, detail: String? = nil) -> RecordingPanelContent {
            RecordingPanelContent(ring: .error, title: title, detail: detail, fix: fix)
        }
        let again = Fix(action: .tryAgain, title: tryAgain)
        switch failure {
        case .microphoneDenied:
            return content(
                String(
                    localized: "Lintel needs the microphone to record.",
                    comment: "Recording panel: nothing records, the microphone is not allowed"),
                Fix(
                    action: .microphoneSettings,
                    title: String(localized: "Allow Microphone", comment: "Button that asks for microphone access")))
        case .libraryUnavailable:
            return content(
                String(
                    localized: "Lintel can’t open your meetings right now.",
                    comment: "Recording panel: nothing records, the meetings library cannot be opened"),
                again,
                detail: String(
                    localized: "Nothing was deleted.", comment: "Settings banner detail: the plugin failed to start"))
        case .modelMissing:
            return content(
                String(
                    localized: "Lintel has to download speech recognition first.",
                    comment: "Recording panel: nothing records, no speech model is installed"),
                Fix(
                    action: .models,
                    title: String(
                        localized: "Download",
                        comment: "HUD pill: the missing-model pill's button; Models pane: downloads a model")),
                detail: String(
                    localized: "About 600 MB.", comment: "Recording panel: the size of the speech model to download"))
        case .lowDisk:
            return content(
                String(
                    localized: "Not enough free disk space to record",
                    comment: "Meeting HUD when the disk has less than 1.5 GB free"),
                again)
        case .stillProcessing:
            return content(
                String(
                    localized: "The previous meeting is still being processed",
                    comment: "Meeting HUD when a new recording is requested while one is being processed"),
                again)
        case .noAudioInput:
            return content(
                String(localized: "No audio source could be started", comment: "Meeting HUD when no track could start"),
                again)
        case .modelBusy:
            return content(
                String(
                    localized: "A speech model is being removed – try again in a moment",
                    comment: "Meeting HUD when a recording is requested while a model is being removed in Settings"),
                again)
        case .alreadyRecording:
            return content(
                String(
                    localized: "A recording is already running",
                    comment: "Main window sidebar: Record while something records"),
                nil)
        case .other:
            return content(
                String(localized: "The recording could not start", comment: "Meeting HUD when starting failed"), again)
        case .noteRecording:
            return content(
                String(localized: "A note is being recorded", comment: "HUD pill: a voice note is recording"),
                again)
        // Said about a recording that ran and was thrown away: nothing to do about it.
        case .discarded:
            return RecordingPanelContent(
                ring: .warning, title: recordingRemoved ? nothingHeardAndRemoved : nothingHeard)
        }
    }

    private static var cannotHearTheOthers: RecordingPanelContent {
        RecordingPanelContent(
            ring: .warning,
            title: String(
                localized: "Lintel can’t hear the other people in this call.",
                comment: "Recording panel: the call audio is not recorded"),
            detail: String(
                localized: "Allow call audio, or check that the call isn’t muted.",
                comment: "Recording panel: what to do when the other people are not heard"),
            fix: Fix(
                action: .fixCallAudio,
                title: String(
                    localized: "Fix Call Audio",
                    comment: "Recording panel button: opens where recording call audio is allowed")))
    }

    // MARK: Words

    private static var nothingHeard: String {
        String(localized: "Nothing heard", comment: "Meeting HUD when nothing was heard and nothing saved")
    }

    private static var nothingHeardAndRemoved: String {
        String(
            localized: "Nothing was heard, so the recording was removed.",
            comment: "Recording panel and Notes strip: a short silent recording whose removal is confirmed")
    }

    private static var saving: String {
        String(localized: "Saving the meeting", comment: "Recording panel: the recording ended and is being saved")
    }

    private static var endedForLowDisk: String {
        String(
            localized: "Disk space ran low, so the recording ended.",
            comment: "Recording panel: why the recording ended by itself, under Saving the meeting")
    }

    private static var starting: String {
        String(localized: "Starting the recording…", comment: "Recording panel: the recording is being started")
    }

    private static var hearsEveryone: String {
        String(
            localized: "Lintel hears you and the other people in this call.",
            comment: "Recording panel: everyone is recorded")
    }

    private static var recordsOnlyTheOthers: String {
        String(
            localized: "Lintel records only the others.",
            comment: "Recording panel: the user chose to record the other people without their microphone")
    }

    private static var keepsRecordingTheOthers: String {
        String(
            localized: "Lintel keeps recording only the others.",
            comment: "Recording panel: the microphone records nothing, the call is still recorded")
    }

    private static var microphoneDisconnected: String {
        String(localized: "Microphone disconnected", comment: "Meeting HUD notice when the microphone track ended")
    }

    private static var microphoneNotRecorded: String {
        String(
            localized: "Your microphone is not being recorded",
            comment: "Meeting HUD notice when the microphone could not be started, only the system audio is recorded")
    }

    private static var noMicrophoneAudio: String {
        String(
            localized: "No microphone audio – check the microphone permission and input",
            comment: "Meeting HUD notice when the microphone delivers only digital silence for about 10 seconds")
    }

    private static var openPrivacySettings: String {
        String(localized: "Open Privacy settings", comment: "Meeting HUD button that opens the microphone privacy pane")
    }

    private static var tryAgain: String {
        String(localized: "Try Again", comment: "Notes: tries the failed step again")
    }

    private static var stopAndWriteNotes: String {
        String(localized: "Stop and Write Notes", comment: "Recording panel button: ends the recording, notes follow")
    }

    private static var stopRecording: String {
        String(localized: "Stop Recording", comment: "Recording panel button: ends the recording, notes are off")
    }

    /// The same sentences as the pill's (`InputFallback`).
    private static func fallbackLine(used: String?) -> String {
        guard let used else {
            return String(
                localized: "Chosen microphone unavailable – using the system input",
                comment: "Recording panel: the chosen microphone is missing, the system's input records")
        }
        return String(
            localized: "Chosen microphone unavailable – using “\(used)”",
            comment: "Recording panel: the chosen microphone is missing, the named one records")
    }
}
