import Foundation
import LintelSpeech
import LintelUI

/// The names the pill's buttons call back with.
enum VoicePillAction {
    static let stop = "stop"
    /// The ✕: the same as Escape.
    static let cancel = "cancel"
    static let keep = "keep"
    static let discard = "discard"
    static let open = "open"
    static let download = "download"
    static let allow = "allow"
}

extension VoicePillState {
    /// The limit of a note (`VoiceRecorder.Limits.longest`) and from when the pill counts down to it.
    static let longestMs = 20 * 60 * 1000
    static let countdownFromMs = 18 * 60 * 1000

    /// The pill this state is, in today's look of the shared `LintelPill`.
    var pill: PillContent {
        switch self {
        case .starting(let asksForMicrophone):
            return PillContent(
                glyph: asksForMicrophone ? .microphone : .working(dot: false), text: line,
                close: Self.cancelButton(visibility: .always), accessibilityLabel: accessibilityLabel)
        case .recording(let recording):
            return Self.recordingPill(recording, label: accessibilityLabel)
        case .question:
            return PillContent(
                glyph: .live(dot: false), text: line,
                action: PillAction(id: VoicePillAction.keep, title: Self.keepTitle),
                secondAction: PillAction(id: VoicePillAction.discard, title: Self.discardTitle),
                accessibilityLabel: accessibilityLabel)
        default:
            return PillContent(glyph: glyph, text: line, action: button, accessibilityLabel: accessibilityLabel)
        }
    }

    private static func recordingPill(_ recording: VoicePillRecording, label: String) -> PillContent {
        var live: [PillLive] = [.wave(level: Double(recording.level))]
        let countsDown = recording.elapsedMs >= countdownFromMs
        if countsDown {
            let left = clock(seconds: (max(0, longestMs - recording.elapsedMs) + 999) / 1000)
            live.append(
                .clock(
                    String(
                        localized: "Ends in \(left)",
                        comment: "HUD pill: voice note, amber countdown to the 20 minute limit; minutes and seconds"),
                    amber: true))
        } else {
            live.append(.clock(clock(seconds: recording.elapsedMs / 1000), amber: false))
        }
        // As in a meeting, a problem of the microphone takes the place of the wave and the time. The pill has no room
        // for the countdown and the name of the input both: the countdown wins, the amber dot stays.
        if recording.silent { live = [] }
        let line = recording.silent ? silentLine : countsDown ? nil : recording.fallback?.pillLine
        return PillContent(
            glyph: .live(dot: false), badge: recording.silent || recording.fallback != nil, live: live,
            lineGlyph: recording.silent ? .attention : nil, text: line, truncation: .middle,
            stop: PillAction(
                id: VoicePillAction.stop,
                title: String(
                    localized: "End Voice Note", comment: "Command and pill button: end the voice note and save it"),
                style: .stop),
            close: cancelButton(visibility: recording.escapes ? .onHover : .always),
            accessibilityLabel: label)
    }

    private static func cancelButton(visibility: PillClose.Visibility) -> PillClose {
        PillClose(
            id: VoicePillAction.cancel,
            accessibilityName: String(
                localized: "Discard Recording", comment: "HUD pill, VoiceOver: the name of the ✕ of a voice note"),
            visibility: visibility)
    }

    private var glyph: PillGlyph {
        switch self {
        case .starting, .saving, .discarding, .stillSaving, .stillWriting: .working(dot: false)
        case .recording, .question: .live(dot: false)
        case .ready, .wordsLater, .discarded: .done
        case .noWords, .partWords, .unreadable, .savedWith, .nothingHeard: .attention
        case .discardFailed, .notSaved: .error
        case .refused(let refusal):
            switch refusal {
            case .busy: .attention
            case .microphoneDenied, .microphoneUnavailable: .microphone
            case .noSpeechModel, .lowDisk, .libraryUnavailable, .timedOut: .error
            }
        }
    }

    /// The one button of a message.
    var button: PillAction? {
        switch self {
        case .ready, .noWords, .partWords, .unreadable, .wordsLater:
            return Self.openButton
        case .savedWith(_, let note), .discardFailed(let note):
            return note == nil ? nil : Self.openButton
        case .refused(.noSpeechModel):
            return PillAction(
                id: VoicePillAction.download,
                title: String(
                    localized: "Download",
                    comment: "HUD pill: the missing-model pill's button; Models pane: downloads a model"))
        case .refused(.microphoneDenied):
            return PillAction(
                id: VoicePillAction.allow,
                title: String(localized: "Allow", comment: "HUD pill: button that opens a privacy pane"))
        default:
            return nil
        }
    }

    private static var openButton: PillAction {
        PillAction(
            id: VoicePillAction.open,
            title: String(localized: "Open", comment: "HUD pill: button that opens the voice note"))
    }

    private static var keepTitle: String {
        String(localized: "Keep Recording", comment: "HUD pill: the voice note's question, do not discard")
    }

    private static var discardTitle: String {
        String(localized: "Discard", comment: "HUD pill: the voice note's question, throw the recording away")
    }

    private static var silentLine: String {
        String(localized: "The microphone hears nothing", comment: "HUD pill: a voice note records only silence")
    }

    /// The note an "Open" button opens.
    var openedNote: UUID? {
        switch self {
        case .ready(let note), .noWords(let note, _), .partWords(let note), .unreadable(let note),
            .wordsLater(let note):
            note
        case .savedWith(_, let note), .discardFailed(let note): note
        default: nil
        }
    }

    /// The visible line; `nil` for the recording, which shows its wave and time.
    var line: String? {
        switch self {
        case .starting(let asksForMicrophone):
            asksForMicrophone
                ? String(
                    localized: "Allow the microphone in the dialog",
                    comment: "HUD pill: dictation while the system's microphone prompt is on screen")
                : String(localized: "Starting…", comment: "HUD pill: a voice note is about to record")
        case .recording: nil
        case .question:
            String(localized: "Discard recording?", comment: "HUD pill: the question after Escape in a voice note")
        case .saving:
            String(localized: "Saving the words", comment: "HUD pill: a voice note is being saved and transcribed")
        case .discarding:
            String(localized: "Discarding…", comment: "HUD pill: a voice note is being discarded")
        case .stillSaving:
            String(
                localized: "Still finishing the last note",
                comment: "HUD pill: the shortcut was pressed while the last voice note was still being saved")
        case .ready:
            String(localized: "Note ready", comment: "HUD pill: the voice note and its words are saved")
        case .noWords(_, silent: false):
            String(localized: "No words recognised", comment: "HUD pill: the voice note is saved without words")
        case .noWords(_, silent: true):
            String(localized: "Only silence, note saved", comment: "HUD pill: the voice note is saved, but silent")
        case .partWords:
            String(
                localized: "Note saved, some words are missing",
                comment: "HUD pill: a part of the voice note's audio could not be read")
        case .unreadable:
            String(localized: "Recording can’t be read", comment: "Voice note: its row, no recording to read")
        case .wordsLater:
            String(
                localized: "Note saved, words come later",
                comment: "HUD pill: the voice note is saved and gets its words later")
        case .savedWith(let reason, _): Self.savedLine(reason)
        case .stillWriting:
            String(localized: "Still writing the words", comment: "HUD pill: the words of a voice note take long")
        case .nothingHeard:
            String(localized: "Nothing heard", comment: "HUD pill: the recording had no speech")
        case .discarded:
            String(localized: "Recording discarded", comment: "HUD pill: the voice note was thrown away")
        case .discardFailed:
            String(
                localized: "Couldn't discard, the note was kept",
                comment: "HUD pill: the voice note could not be thrown away and stays")
        case .notSaved:
            String(localized: "The note could not be saved", comment: "HUD pill: the voice note is not there")
        case .refused(let refusal): Self.refusalLine(refusal)
        }
    }

    private static func savedLine(_ reason: VoiceEndReason) -> String {
        switch reason {
        case .limit:
            String(
                localized: "20 minutes reached, note saved",
                comment: "HUD pill: the voice note ended at its length limit")
        case .microphoneLost:
            String(localized: "Microphone lost, note saved", comment: "HUD pill: the microphone went away")
        case .diskFull:
            String(localized: "Disk full, note saved", comment: "HUD pill: the voice note ended on a full disk")
        case .diskSlow:
            String(
                localized: "The disk is too slow, note saved",
                comment: "HUD pill: the voice note ended because the disk could not keep up")
        case .writeFailed, .stopped, .closed, .recovered:
            String(localized: "Writing failed, note saved", comment: "HUD pill: writing the voice note failed")
        }
    }

    private static func refusalLine(_ refusal: VoiceRecordingRefusal) -> String {
        switch refusal {
        case .busy(.meeting):
            String(localized: "A meeting is being recorded", comment: "HUD pill: no voice note during a meeting")
        case .busy(.dictation):
            String(localized: "Dictation is on", comment: "HUD pill: no voice note during a dictation")
        case .busy(.voiceNote):
            String(localized: "A note is being recorded", comment: "HUD pill: a voice note is recording")
        case .microphoneDenied:
            String(localized: "No microphone access", comment: "HUD pill: microphone access is denied")
        case .noSpeechModel:
            String(localized: "No speech model", comment: "HUD pill: no speech model is installed")
        case .lowDisk:
            String(localized: "Not enough disk space to record", comment: "HUD pill: no room for a voice note")
        case .libraryUnavailable:
            String(
                localized: "Voice notes library is unavailable",
                comment: "HUD pill: the voice notes database or its key cannot be used")
        case .microphoneUnavailable:
            String(localized: "The microphone did not start", comment: "HUD pill: the input could not be opened")
        case .timedOut:
            String(localized: "The recording could not start", comment: "HUD pill: a step of the start did not answer")
        }
    }

    /// Everything the pill says.
    var accessibilityLabel: String {
        switch self {
        case .recording(let recording):
            var parts = [Self.recordingLabel(recording)]
            if recording.silent { parts.append(Self.silentLine) }
            if let fallback = recording.fallback { parts.append(fallback.message) }
            parts.append(
                recording.escapes
                    ? String(localized: "Esc cancels", comment: "HUD pill, VoiceOver: how to cancel the dictation")
                    : String(
                        localized: "✕ cancels",
                        comment: "HUD pill, VoiceOver: how to cancel when Escape could not be claimed"))
            return parts.joined(separator: ". ") + "."
        case .question(let recording):
            return [line ?? "", Self.recordingLabel(recording)].joined(separator: " ")
        default:
            return line ?? ""
        }
    }

    private static func recordingLabel(_ recording: VoicePillRecording) -> String {
        String(
            localized: "Voice note, recording, \(clock(seconds: recording.elapsedMs / 1000))",
            comment: "HUD pill, VoiceOver: a voice note is recording, the placeholder is the running time")
    }

    /// What VoiceOver says when the pill goes from `previous` to this: the start, the end, the question and the
    /// result, and a problem of the microphone once. Never the running time.
    func announcement(after previous: VoicePillState?) -> String? {
        switch self {
        case .recording(let recording):
            var before: VoicePillRecording?
            if case .recording(let value)? = previous { before = value }
            if case .question? = previous { return nil }
            var parts: [String] = []
            if before == nil {
                parts.append(
                    String(localized: "Recording started", comment: "VoiceOver announcement when dictation starts"))
            }
            if recording.silent, before?.silent != true { parts.append(Self.silentLine) }
            if let fallback = recording.fallback, before?.fallback != fallback { parts.append(fallback.message) }
            return parts.isEmpty ? nil : parts.joined(separator: ". ")
        case .question:
            if case .question? = previous { return nil }
            return [line ?? "", Self.keepTitle, Self.discardTitle].joined(separator: ". ")
        case .saving:
            switch previous {
            case .recording?, .question?, .starting?:
                return String(localized: "Recording stopped", comment: "VoiceOver announcement when dictation stops")
            default: return nil
            }
        case .discarding, .starting(asksForMicrophone: false):
            return nil
        default:
            guard self != previous else { return nil }
            return [line, button?.title].compactMap { $0 }.joined(separator: ". ")
        }
    }

    /// How long a final state stays; `nil` while something is going on. Longer for a pill with a button, and longer
    /// still when `assisted` (VoiceOver or Switch Control runs).
    func hidesAfter(assisted: Bool) -> Duration? {
        switch self {
        case .starting, .recording, .question, .saving, .discarding, .stillSaving: nil
        case .discarded: .milliseconds(2_200)
        default:
            if button == nil { .seconds(3) } else if assisted { .seconds(20) } else { .seconds(6) }
        }
    }

    /// "0:12", "19:59".
    static func clock(seconds: Int) -> String {
        let total = max(0, seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
