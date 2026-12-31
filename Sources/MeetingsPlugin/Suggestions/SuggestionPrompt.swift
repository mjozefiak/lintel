import Foundation
import LintelUI

/// A button of the suggestion HUD. The raw value is the button's `id` on the pill.
enum SuggestionAction: String, Equatable, Sendable {
    /// "Nagraj": the user's click starts the normal recording.
    case record
    /// The ✕ of the suggestion.
    case notNow
    /// "Nie pytaj więcej": mutes the app for good (`suggestMutedBundleIDs`).
    case muteApp
    /// The end-of-meeting question: stop the recording.
    case endRecording
    /// The ✕ of the end question: the recording goes on.
    case keepRecording
}

/// What the suggestion HUD shows. Pure data (texts, buttons, announcements), so it is testable without a
/// window. The only content is the name of an app: no meeting title, no transcript, no audio.
enum SuggestionPrompt: Equatable, Sendable {
    /// "Spotkanie w {aplikacja}". `bundleID` is the listed app's ID.
    case meeting(bundleID: String, appName: String)
    /// "Zakończyć nagrywanie?": the app stopped using the microphone and both tracks have been quiet.
    case endRecording(appName: String)

    /// The HUD disappears by itself after this long (spec: 15 s) and does nothing then.
    static let lifetime: Duration = .seconds(15)

    /// The pill's line, with the full name of the app (the pill shortens it, VoiceOver does not).
    var title: String {
        switch self {
        case .meeting(_, let appName):
            String(
                localized: "Meeting in \(appName)",
                comment: "HUD pill: meeting suggestion; the placeholder is the name of the app that uses the microphone"
            )
        case .endRecording:
            String(localized: "End the recording?", comment: "HUD pill: the meeting seems to be over")
        }
    }

    var actions: [SuggestionAction] {
        switch self {
        case .meeting: [.record, .notNow, .muteApp]
        case .endRecording: [.endRecording, .keepRecording]
        }
    }

    /// The button's text; for the two that are the ✕, its spoken name.
    func title(for action: SuggestionAction) -> String {
        switch action {
        case .record:
            String(localized: "Record", comment: "HUD pill: meeting suggestion, the button that starts a recording")
        case .notNow:
            String(
                localized: "Not now",
                comment: "HUD pill, VoiceOver: the ✕ of the meeting suggestion; also a button that postpones a choice")
        case .muteApp:
            // A key of its own: the plain "Don't ask again" belongs to another question and has other Polish words.
            String(
                localized: "Don't ask again (meeting suggestion)", defaultValue: "Don't ask again",
                comment: "HUD pill: link that stops suggestions for the app for good")
        case .endRecording:
            String(localized: "End", comment: "HUD pill: the button that ends the recording")
        case .keepRecording:
            String(
                localized: "Keep recording",
                comment: "HUD pill, VoiceOver: the ✕ of the end question; the recording goes on")
        }
    }

    /// Read by VoiceOver when the HUD appears.
    var announcement: String { title }

    var accessibilityLabel: String { title }

    /// The pill (spec `2026-11-25-minimal-hud`, "Meeting suggestions"): one line, one primary button and the ✕;
    /// "Don't ask again" is a link on hover.
    var pill: PillContent {
        switch self {
        case .meeting(_, let appName):
            PillContent(
                glyph: .person, text: title, action: primary(.record),
                hoverActions: [
                    PillAction(
                        id: SuggestionAction.muteApp.rawValue, title: title(for: .muteApp),
                        accessibilityName: String(
                            localized: "Don't ask again for \(appName)",
                            comment: "HUD pill, VoiceOver: the link that stops suggestions, with the app's name"),
                        style: .link)
                ],
                close: close(.notNow), accessibilityLabel: accessibilityLabel)
        case .endRecording:
            PillContent(
                glyph: .live(dot: true), text: title, action: primary(.endRecording), close: close(.keepRecording),
                accessibilityLabel: accessibilityLabel)
        }
    }

    private func primary(_ action: SuggestionAction) -> PillAction {
        PillAction(id: action.rawValue, title: title(for: action), style: .primary)
    }

    private func close(_ action: SuggestionAction) -> PillClose {
        PillClose(id: action.rawValue, accessibilityName: title(for: action))
    }
}
