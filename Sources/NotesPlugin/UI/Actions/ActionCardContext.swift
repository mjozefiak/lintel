import Foundation
import LintelKit

/// The user's locale and time zone, for the dates and numbers of a card. The gallery fixes both.
struct ActionFormatting: Sendable, Equatable {
    var locale: Locale = .current
    var timeZone: TimeZone = .current

    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.locale = locale
        return calendar
    }

    private var dateStyle: Date.FormatStyle {
        Date.FormatStyle(locale: locale, calendar: calendar, timeZone: timeZone)
    }

    /// "Tue 12 Jan 2027".
    func day(_ date: Date) -> String {
        date.formatted(dateStyle.weekday(.abbreviated).day().month(.abbreviated).year())
    }

    /// The same for a calendar day, which has no time zone.
    func day(year: Int, month: Int, day: Int) -> String {
        let components = DateComponents(year: year, month: month, day: day, hour: 12)
        return calendar.date(from: components).map { self.day($0) } ?? ""
    }

    func time(_ date: Date) -> String {
        date.formatted(dateStyle.hour().minute())
    }

    func number(_ number: Decimal) -> String {
        // Every digit the value has: a rounded one would show something other than what is sent.
        number.formatted(Decimal.FormatStyle(locale: locale).precision(.fractionLength(0...38)))
    }
}

/// "Which Sigrid?": two people carry the name the conversation used, so the user picks one.
struct ActionRecipientChoice: Sendable, Equatable {
    var name: String
    var field: ActionFieldID
    var candidates: [ActionPerson]
    var chosen: ActionPerson?
}

/// A speaker Lintel assumed, until the user confirms it.
enum ActionSpeakerReview: Sendable, Equatable {
    case assumed(assignee: String)
    case confirmed
}

/// What a card shows besides its `ActionItem`. The views take it ready; the step that connects the section fills it
/// from the source and `ActionConnectors`. `recipientChoice`, `speakerReview`, `suggestedFields`, `missingFile`,
/// `accessDenied` and `automationDestination` have no place in `ActionContract` yet.
struct ActionCardContext: Sendable, Equatable {
    /// The app's or server's name ("Gmail", "Jira").
    var appName: String
    /// The account "Sends from" shows; `nil` when no mail account is connected.
    var account: ActionAccount?
    /// Whether Google can be connected: without a mail account the card then links to it.
    var canConnectGoogle = false
    /// Whether an account can send invitations; without one they open as a mail draft.
    var hasCalendarAccount = true
    var automations: [ActionAutomation] = []
    /// The entries of the pickers, by field.
    var choices: [ActionFieldID: [ActionChoice]] = [:]
    /// Fields an approval found empty.
    var invalidFields: Set<ActionFieldID> = []
    /// Fields that hold text Lintel cannot read as their value. While there is one, nothing is sent.
    var unreadableFields: Set<ActionFieldID> = []
    /// An approval found "Who will do it?" unanswered.
    var needsOwnerAnswer = false
    /// Values Lintel proposed, not heard in the meeting.
    var suggestedFields: Set<ActionFieldID> = []
    var recipientChoice: ActionRecipientChoice?
    var speakerReview: ActionSpeakerReview?
    /// The email says a file is attached: it can only be opened as a draft.
    var missingFile: String?
    /// macOS refused access to the app (Reminders).
    var accessDenied = false
    /// The webhook a holding or finished card went to; `nil` for the card's own app.
    var automationDestination: String?
    /// "Show N more fields" is open.
    var showsAllFields = false
    var now = Date()
    var format = ActionFormatting()
}

/// The card's buttons and edits. A view never changes an action by itself.
@MainActor
struct ActionCardHandlers {
    var edit: (ActionFieldID, ActionValue) -> Void = { _, _ in }
    var chooseOwner: (String) -> Void = { _ in }
    var chooseAccount: (String) -> Void = { _ in }
    var chooseRecipient: (ActionPerson) -> Void = { _ in }
    var confirmSpeaker: () -> Void = {}
    var approve: () -> Void = {}
    var openAsDraft: () -> Void = {}
    var dismiss: () -> Void = {}
    var restore: () -> Void = {}
    var undo: () -> Void = {}
    var tryAgain: () -> Void = {}
    var copyText: () -> Void = {}
    /// The contract has no address for "Open <App>" outside a receipt.
    var openApp: () -> Void = {}
    var connect: () -> Void = {}
    var signIn: () -> Void = {}
    var openSystemSettings: () -> Void = {}
    var sendToAutomation: (String) -> Void = { _ in }
    var showInTranscript: () -> Void = {}
    var openLink: (URL) -> Void = { _ in }
    var toggleFields: () -> Void = {}
}
