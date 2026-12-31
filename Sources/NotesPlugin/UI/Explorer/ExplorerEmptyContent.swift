import Foundation
import LintelUI

/// What the list says when it has nothing to list (spec "Layout", empty states, C13): a figure, one sentence, at most
/// one line of help, one action and one quiet action under it. Pure: the model gives the facts (which collection, which recording plugins are on, the
/// dictation shortcut as it is right now), the words are made here. The shortcut is read at render time; a shortcut
/// the user has not set reads as "your dictation shortcut".
struct ExplorerEmptyContent: Equatable {
    enum Action: Equatable {
        case openSettings
        case searchAllNotes
        case tryAgain
        case clearSearch
        case recordMeeting
    }

    var message: String
    var hint: String?
    var action: Action?
    var secondaryAction: Action?
    /// Hum asleep where there is simply nothing yet; no figure for a feature that is off, a symbol for a problem.
    var figure: EmptyStateView.Figure = .hum

    /// What a button of the action says.
    static func title(of action: Action) -> String {
        switch action {
        case .openSettings: String(localized: "Open Settings", comment: "Explorer empty state: opens Settings")
        case .searchAllNotes:
            String(localized: "Search All Notes", comment: "Explorer: a search in one collection found nothing")
        case .tryAgain: String(localized: "Try Again", comment: "Notes: tries the failed step again")
        case .clearSearch:
            String(localized: "Clear", comment: "Explorer: clears the search field after a search that found nothing")
        case .recordMeeting:
            String(localized: "Record Meeting", comment: "Explorer empty state of Meetings: starts a recording")
        }
    }

    /// The empty list without a search.
    /// - Parameters:
    ///   - dictationHistoryOff: dictation is on and keeps no history, so nothing says it is off, and nothing
    ///     promises that dictations appear here.
    ///   - canRecord: whether a meeting can be started from here now.
    ///   - actionsOn: whether actions are looked for after a meeting, so the help line may promise them.
    static func library(
        collection: NoteCollection, meetingsOn: Bool, dictationOn: Bool, dictationHistoryOff: Bool = false,
        shortcut: String?, canRecord: Bool = false, actionsOn: Bool = false
    ) -> ExplorerEmptyContent {
        let meetingsOnly = String(
            localized: "Your notes will appear here. Record a meeting and Lintel writes the notes.",
            comment: "Explorer empty state of All notes while dictation is off")
        if dictationHistoryOff, collection == .all || collection == .dictations {
            if collection == .all, meetingsOn { return ExplorerEmptyContent(message: meetingsOnly) }
            return ExplorerEmptyContent(
                message: String(
                    localized: "The dictation history is off. Turn it on in Settings → Dictation.",
                    comment: "Dictation history empty state when the history is off"),
                action: .openSettings, figure: .none)
        }
        let turnOnDictation = String(
            localized: "Turn on dictation in Settings.", comment: "Explorer empty state: dictation is switched off")
        switch collection {
        case .all:
            switch (meetingsOn, dictationOn) {
            case (true, true):
                return ExplorerEmptyContent(
                    message: shortcut.map {
                        String(
                            localized:
                                "Your notes will appear here. Record a meeting and Lintel writes the notes. Or hold \($0) to dictate in any app.",
                            comment: "Explorer empty state of All notes; the dictation shortcut")
                    }
                        ?? String(
                            localized:
                                "Your notes will appear here. Record a meeting and Lintel writes the notes. Or hold your dictation shortcut to dictate in any app.",
                            comment: "Explorer empty state of All notes, the shortcut is not known"))
            case (true, false):
                return ExplorerEmptyContent(message: meetingsOnly, hint: turnOnDictation, action: .openSettings)
            case (false, true):
                return ExplorerEmptyContent(
                    message: shortcut.map {
                        String(
                            localized: "Your notes will appear here. Hold \($0) to dictate in any app.",
                            comment: "Explorer empty state of All notes while meetings are off; the shortcut")
                    }
                        ?? String(
                            localized:
                                "Your notes will appear here. Hold your dictation shortcut to dictate in any app.",
                            comment: "Explorer empty state of All notes while meetings are off, no shortcut known"))
            case (false, false):
                return ExplorerEmptyContent(
                    message: String(
                        localized: "Your notes will appear here.", comment: "Explorer empty state, everything is off"),
                    hint: String(
                        localized: "Turn on meetings or dictation in Settings.",
                        comment: "Explorer empty state: both recording features are off"),
                    action: .openSettings)
            }
        case .meetings:
            guard meetingsOn else {
                return ExplorerEmptyContent(
                    message: String(localized: "Meetings are off.", comment: "Explorer empty state of Meetings, off"),
                    hint: String(
                        localized: "Turn on meetings in Settings.", comment: "Explorer empty state: meetings are off"),
                    action: .openSettings, figure: .none)
            }
            return ExplorerEmptyContent(
                message: String(
                    localized: "Your meetings will show up here",
                    comment: "Explorer empty state of Meetings: the sentence"),
                hint: actionsOn
                    ? String(
                        localized: "Record a conversation. Notes and actions follow a moment later.",
                        comment: "Explorer empty state of Meetings: the help line while actions are on")
                    : String(
                        localized: "Record a conversation. Notes follow a moment later.",
                        comment: "Explorer empty state of Meetings: the help line while actions are off"),
                action: canRecord ? .recordMeeting : nil)
        case .voice:
            return ExplorerEmptyContent(
                message: String(
                    localized: "Voice notes you record appear here.", comment: "Explorer empty state of Voice Notes"))
        case .dictations:
            guard dictationOn else {
                return ExplorerEmptyContent(
                    message: String(localized: "Dictation is off.", comment: "Explorer empty state of Dictations, off"),
                    hint: turnOnDictation, action: .openSettings, figure: .none)
            }
            return ExplorerEmptyContent(
                message: shortcut.map {
                    String(
                        localized: "Hold \($0) in any app and speak. Your dictations appear here.",
                        comment: "Explorer empty state of Dictations; the shortcut")
                }
                    ?? String(
                        localized: "Hold your dictation shortcut in any app and speak. Your dictations appear here.",
                        comment: "Explorer empty state of Dictations, the shortcut is not known"))
        }
    }

    /// A search that found nothing in the shown collection; the other collections may still have a match.
    static func noResults(collection: NoteCollection) -> ExplorerEmptyContent {
        ExplorerEmptyContent(
            message: String(localized: "Nothing matches this word", comment: "Explorer: a search found nothing"),
            hint: String(
                localized: "Try a shorter word or clear the field.",
                comment: "Explorer: help line of a search that found nothing"),
            action: .clearSearch, secondaryAction: collection == .all ? nil : .searchAllNotes)
    }

    /// `notes.sqlite` cannot be read and nothing else is listed.
    static var locked: ExplorerEmptyContent {
        ExplorerEmptyContent(
            message: String(
                localized: "Lintel can’t open your notes right now. Nothing was deleted.",
                comment: "Explorer: the notes cannot be opened"),
            action: .tryAgain, figure: .symbol("exclamationmark.triangle"))
    }
}
