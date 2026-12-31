import Foundation
import LintelUI

/// The meeting pill (spec `2026-12-23-hum-pills`, and "Meeting recording" of `2026-11-25-minimal-hud`): the state
/// as a `PillContent`. `lineVisible` is the view model's answer for the recording pill's line: its first seconds,
/// or brought back by hover. While a line is shown the time, the wave and the meters step aside.
extension MeetingHUDState {
    func pill(lineVisible: Bool = true) -> PillContent {
        switch self {
        case .recording(let recording):
            return recordingPill(recording, lineVisible: lineVisible)
        case .allowMicrophone:
            return PillContent(glyph: .microphone, text: title, accessibilityLabel: title)
        case .finishing, .processing:
            return PillContent(
                glyph: .working(dot: true), text: shortText, hoverText: title, accessibilityLabel: title)
        case .saved, .savedIncomplete:
            return PillContent(
                glyph: self == .saved ? .done : .attention, text: title, action: button(.openMeeting),
                accessibilityLabel: title)
        case .ready:
            return PillContent(
                glyph: .done, text: title, action: button(.openMeeting), close: closeButton(.close),
                accessibilityLabel: title)
        case .problem(.microphoneDenied(offersSystemOnly: true)):
            // P2 = A: the short word on the button; the full name is in the tooltip, the label and for VoiceOver.
            var others = button(.recordSystemAudioOnly, style: .primary)
            others.tooltip = others.accessibilityName
            return PillContent(
                glyph: .microphone, text: title, action: others,
                hoverActions: [button(.openMicrophoneSettings)], close: closeButton(.dismiss, visibility: .onHover),
                accessibilityLabel: [title, others.accessibilityName].joined(separator: ". "))
        case .problem(let problem):
            return PillContent(
                glyph: Self.glyph(problem), text: title, action: actions.first.map { button($0) },
                accessibilityLabel: title)
        }
    }

    private static func glyph(_ problem: Problem) -> PillGlyph {
        switch problem {
        case .modelMissing, .modelUnavailable, .libraryUnavailable, .lowDiskAtStart, .couldNotStart, .failed:
            .error
        case .stillProcessing, .modelBeingRemoved, .noteRecording, .nothingHeard:
            .attention
        case .microphoneDenied, .noAudioInput:
            .microphone
        }
    }

    private func button(_ action: Action, style: PillAction.Style = .button) -> PillAction {
        PillAction(
            id: action.rawValue, title: title(for: action), accessibilityName: accessibilityName(for: action),
            style: style)
    }

    private func closeButton(_ action: Action, visibility: PillClose.Visibility = .always) -> PillClose {
        PillClose(id: action.rawValue, accessibilityName: title(for: action), visibility: visibility)
    }

    private func recordingPill(_ recording: Recording, lineVisible: Bool) -> PillContent {
        let notice = recording.notice
        let stop = PillAction(
            id: Action.stop.rawValue, title: title(for: .stop), accessibilityName: title(for: .stop), style: .stop)
        // The same action as the stop button, so VoiceOver hears it once.
        let end = PillAction(
            id: Action.stop.rawValue,
            title: String(localized: "End", comment: "HUD pill: the button that ends the recording"),
            accessibilityName: title(for: .stop))
        let fix = actions.first { $0 != .stop }.map { button($0) }
        var content = PillContent(
            glyph: .live(dot: true), stop: stop, accessibilityLabel: accessibilityLabel)

        // The reminder stands in the place of the time and is not a problem: the wave and the meters stay.
        if notice == .consent {
            content.live = [.words(Self.lineText(.consent) ?? ""), .wave(level: recording.level)]
            content.hoverLevels = recording.levels
            content.hoverActions = [end]
            return content
        }
        if let notice, let line = Self.lineText(notice), lineVisible {
            content.lineGlyph = Self.lineGlyph(notice)
            content.text = line
            if case .microphoneFallback = notice { content.truncation = .middle }
            content.action = fix
            content.hoverActions = [end]
            return content
        }
        content.badge = notice.map(Self.keepsDot) ?? false
        let time: PillLive =
            recording.countdownLine.map { .clock($0, amber: true) }
            ?? .clock(Self.clock(recording.elapsedSeconds), amber: false)
        content.live = [time, .wave(level: recording.level)]
        content.hoverLevels = recording.levels
        // The line is off the screen; its button stays for VoiceOver.
        content.hoverActions = [fix, end].compactMap { $0 }
        return content
    }

    private static func lineGlyph(_ notice: Notice) -> PillGlyph? {
        switch notice {
        case .deviceDisconnected, .microphoneNotRecorded, .noMicrophoneAudio: .microphone
        case .retryingMicrophone: .working(dot: false)
        case .lowDisk, .writeProblem, .detectionFailed, .systemAudioLost, .noSystemAudio: .attention
        case .microphoneFallback, .modelUnavailable, .loadingModel, .limitCountdown, .consent: nil
        }
    }

    /// The amber dot stays after the line of a problem has gone (OD-8, OD-11). The speech model's line is not one
    /// (OD-7).
    private static func keepsDot(_ notice: Notice) -> Bool {
        switch notice {
        case .modelUnavailable, .loadingModel, .limitCountdown, .consent: false
        case .lowDisk, .writeProblem, .detectionFailed, .deviceDisconnected, .microphoneNotRecorded,
            .microphoneFallback, .retryingMicrophone, .systemAudioLost, .noSystemAudio, .noMicrophoneAudio:
            true
        }
    }
}

extension MeetingHUDState.Recording {
    /// The one level of the wave: the louder of the tracks that are recorded.
    var level: Double {
        Double(max(recordsMicrophone ? micLevel : 0, recordsSystem ? systemLevel : 0))
    }

    /// The meters of the hovered pill.
    var levels: [PillLevel] {
        var levels: [PillLevel] = []
        if recordsMicrophone {
            levels.append(
                PillLevel(
                    name: String(
                        localized: "meeting.pill.you", defaultValue: "You",
                        comment: "HUD pill: the level meter of the user's microphone"),
                    level: Double(micLevel)))
        }
        if recordsSystem {
            levels.append(
                PillLevel(
                    name: String(localized: "Others", comment: "HUD pill: the level meter of the other people"),
                    level: Double(systemLevel)))
        }
        return levels
    }

    var countdownLine: String? {
        secondsLeft.map { seconds in
            let left = MeetingHUDState.clock(seconds)
            return String(
                localized: "Ends in \(left)",
                comment: "HUD pill: amber countdown before the recording limit; minutes and seconds")
        }
    }
}
