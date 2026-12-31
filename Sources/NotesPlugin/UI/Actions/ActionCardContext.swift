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

/// The two ways a card leaves: the app does it, or its mail draft opens.
enum ActionSend: Sendable, Equatable {
    case approve, draft
}

/// "Speaker 3 · who is this?" in the place of the button that picks a voice nobody has named. Off: the words and the
/// look wait for Design and the owner.
enum ActionUnnamedVoice {
    static let isEnabled = false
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
    /// Whether any mail account is connected, also on a card that only ever opens a draft.
    var hasMailAccount = false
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
    /// The card needs a file Lintel cannot add, empty when it was not named: it can only be opened as a draft.
    var missingFile: String?
    /// Something said later may take the promise back.
    var promiseWithdrawn = false
    /// The promise has a condition, so the card asks whether it still holds.
    var conditionUnconfirmed = false
    /// The card may be two things (`ActionQuestion.Kind.maybeTwoMatters`): everybody to name under that question;
    /// `nil` where it is not asked.
    var mergedPeople: [String]?
    /// With `mergedPeople`: the quote on the card names one of them who is not in its people field
    /// (`ActionQuestion.quoteNamesSomebodyElse`).
    var quoteNamesSomebodyElse = false
    /// (`ActionQuestion.quoteNamesNobodyElse`).
    var quoteNamesNobodyElse = false
    /// The words one of the two is about (`ActionQuestion.said`); `nil` where they are not known.
    var askedWords: ActionSaid?
    /// A model other than Claude wrote the card, and the user has not checked it (`ActionQuestion.Kind.modelOnThisMac`,
    /// `modelOnServer` or `modelNotRecorded`).
    var uncheckedModel: ActionQuestion.Kind?
    /// What the card asks about one field, said under it.
    var fieldQuestions: [ActionFieldID: String] = [:]
    /// Fields whose question "List Is Right" answers.
    var confirmableFields: Set<ActionFieldID> = []
    /// Fields whose hour is only suggested: their button says it takes the time.
    var suggestedTimeFields: Set<ActionFieldID> = []
    /// Day fields the card asks about that may also be left without one.
    var noDayFields: Set<ActionFieldID> = []
    /// Fields the card asks about that may also be left with nobody.
    var noPersonFields: Set<ActionFieldID> = []
    /// The guests' field of an event that asks who it is with: "No Guests" stands under the question.
    var noGuestsFields: Set<ActionFieldID> = []
    /// People the card offers for a field, as buttons under its question. None is picked beforehand.
    var fieldCandidates: [ActionFieldID: [ActionSpeaker.Candidate]] = [:]
    /// How many of the first candidates of a field are suggested; the others follow as "Someone else".
    var suggestedCandidates: [ActionFieldID: Int] = [:]
    /// Whether the voice that took the task, with no name yet, is offered to be named (`ActionUnnamedVoice`).
    var namesVoices = ActionUnnamedVoice.isEnabled
    /// The card waits and nothing says why: confirming this field, as it reads, answers it.
    var checkField: ActionFieldID?
    /// A click the card could not take.
    var askedClick: ActionAskedClick?
    /// macOS refused access to the app (Reminders).
    var accessDenied = false
    /// The card's app is known not to be connected, so no click that approves is offered in one with a confirmation.
    var isDisconnected = false
    /// The webhook a holding or finished card went to; `nil` for the card's own app.
    var automationDestination: String?
    /// "Show N more fields" is open.
    var showsAllFields = false
    /// One sentence, shown over the buttons: a change of a field did not save.
    var saveFailure: String?
    /// The draft asked for did not open. It stays until the next click or change: the source stores nothing of it.
    var draftFailure: String?
    /// What the user last asked of the card here: what "Try Again" repeats. Nil when nothing was asked yet.
    var lastSend: ActionSend?
    /// The removal of what a finished card created is under way, or did not work.
    var isUndoing = false
    var undoFailure: String?
    /// A change of the card is not stored yet, or a click on it is under way: nothing of it can be sent.
    var awaitsSave = false
    /// What the user typed into the fields of `unreadableFields`, so the card shows it again when reopened.
    var typedText: [ActionFieldID: String] = [:]
    /// Text typed into the box that adds to a list field and not added yet. While there is any, or any in
    /// `addressEntries`, a click adds it and sends nothing.
    var pendingEntries: [ActionFieldID: String] = [:]
    /// Why such a text could not be added, by field.
    var entryProblems: [ActionFieldID: String] = [:]
    /// Whose box the user went to among the people of a list: it takes that person's address. Without one it stands
    /// by the first who has none (`ActionCardPresentation.addressBox`).
    var entryTargets: [ActionFieldID: ActionPersonSlot] = [:]
    /// What was typed into a person's box and is not their address yet, by person; empty where an address was cleared.
    var addressEntries: [ActionFieldID: [ActionPersonSlot: String]] = [:]
    /// Why such a text could not be their address.
    var addressProblems: [ActionFieldID: [ActionPersonSlot: String]] = [:]
    var now = Date()
    var format = ActionFormatting()
}

/// Somebody on a list of people, by their place on it: two may have one name, and a box belongs to one of them.
struct ActionPersonSlot: Sendable, Hashable {
    var index: Int
    var person: ActionPerson

    /// The same person still stands at that place.
    func isOn(_ people: [ActionPerson]) -> Bool { people.indices.contains(index) && people[index] == person }
}

/// Where the cursor goes after a click on a card that still asks; `count` grows with every such click.
struct ActionAskedClick: Sendable, Equatable {
    var field: ActionFieldID?
    var count: Int
}

/// The card's buttons and edits. A view never changes an action by itself.
@MainActor
struct ActionCardHandlers {
    var edit: (ActionFieldID, ActionValue) -> Void = { _, _ in }
    /// A field holds text that cannot be read as its value; `nil` once it can again.
    var unreadable: (ActionFieldID, String?) -> Void = { _, _ in }
    /// The text in the "add" box of a list field, as it is typed.
    var typeEntry: (ActionFieldID, String) -> Void = { _, _ in }
    /// Adds that text to the list: Return, or the cursor leaving the box.
    var addEntry: (ActionFieldID) -> Void = { _ in }
    /// The same two for the box by one person, which only ever takes that person's address.
    var typeAddress: (ActionFieldID, ActionPersonSlot, String) -> Void = { _, _, _ in }
    var addAddress: (ActionFieldID, ActionPersonSlot) -> Void = { _, _ in }
    /// The box by a person goes to this one: who has no address, or whose address is to be corrected.
    var aimEntry: (ActionFieldID, ActionPersonSlot) -> Void = { _, _ in }
    /// Escape in the box by a person: what was typed goes, and the address stands as it was.
    var cancelAddress: (ActionFieldID, ActionPersonSlot) -> Void = { _, _ in }
    /// The cross of a person, with their address and whatever was typed for them.
    var removePerson: (ActionFieldID, Int) -> Void = { _, _ in }
    /// One of the people offered under a field's question.
    var pickCandidate: (ActionFieldID, ActionSpeaker.Candidate) -> Void = { _, _ in }
    /// "Speaker 3 · who is this?": the speaker's id, to be named in the transcript.
    var nameSpeaker: (String) -> Void = { _ in }
    var chooseOwner: (String) -> Void = { _ in }
    var chooseAccount: (String) -> Void = { _ in }
    var chooseRecipient: (ActionPerson) -> Void = { _ in }
    var confirmSpeaker: () -> Void = {}
    var confirmPromise: () -> Void = {}
    /// The user checked a card that a model other than Claude wrote.
    var confirmChecked: () -> Void = {}
    /// The user checked a card that may be two things.
    var confirmMergedPeople: () -> Void = {}
    /// The event has nobody to invite, or that answer is taken back.
    var answerNoGuests: (Bool) -> Void = { _ in }
    var confirmNotSent: () -> Void = {}
    /// The user says the field reads right.
    var confirmField: (ActionFieldID) -> Void = { _ in }
    var approve: () -> Void = {}
    var openAsDraft: () -> Void = {}
    /// The main button of a card with one proposal (`ActionButton.confirms`): the field is right and the card goes, as
    /// a draft when the button opens one.
    var confirmAndRun: (ActionFieldID, _ asDraft: Bool) -> Void = { _, _ in }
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
    /// The transcript at the words the link stands beside.
    var showInTranscript: (ActionQuote?) -> Void = { _ in }
    var openLink: (URL) -> Void = { _ in }
    var toggleFields: () -> Void = {}
}
