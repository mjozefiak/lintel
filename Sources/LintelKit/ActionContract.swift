import Foundation

// Contracts for post-meeting actions (spec `.ai/specs/2026-12-09-post-meeting-actions.md`, step 1.1). A plugin that
// finds actions (Meetings) offers them as an `ActionSource`, the Notes section draws and edits them, and the shell
// carries them out behind the port `ActionConnectors`. None of them imports another.
//
// All of it is additive: `LintelPlugin.actionSources`, `PluginContext.actionSources`, `connectors` and
// `setMenuBarAttention`, `WorkspaceRoute.showActions(_:)` and `KeychainClient.updateGenericPassword` have defaults, so
// a plugin written before them compiles unchanged.
//
// Titles, quotes, field values, addresses, names and tool text are the user's and other people's words: no
// implementation logs them.

// MARK: - Identifiers

/// Key of one action in the persisted format `<plugin id>:<id>` (`meetings:<uuid>`). The id never changes and is
/// never reused.
public struct ActionKey: RawRepresentable, Hashable, Sendable, Codable, CustomStringConvertible {
    public let rawValue: String

    /// Neither part may be empty, and the plugin id has no `:`. The separator is checked on Unicode scalars, so an
    /// id that begins with a combining mark or an emoji modifier cannot swallow the `:` into one Swift character, and
    /// a plugin id that hides a `:` in one is refused: whatever this builds is either readable by `init(rawValue:)`
    /// with the same parts or empty. Parts that break this give an empty key: it belongs to no plugin,
    /// `init(rawValue:)` refuses it and encoding it throws.
    public init(pluginID: PluginID, id: String) {
        let isValid =
            !pluginID.rawValue.isEmpty && !pluginID.rawValue.unicodeScalars.contains(":") && !id.isEmpty
        self.rawValue = isValid ? "\(pluginID.rawValue):\(id)" : ""
    }

    /// Parses `<plugin id>:<id>`; `nil` when there is no separator or either part is empty. Only the first `:`
    /// separates the parts, and the split is on Unicode scalars, like the check in `init(pluginID:id:)`. Decoding goes
    /// through it too.
    public init?(rawValue: String) {
        let scalars = rawValue.unicodeScalars
        guard let separator = scalars.firstIndex(of: ":"), separator != scalars.startIndex,
            scalars.index(after: separator) != scalars.endIndex
        else { return nil }
        self.rawValue = rawValue
    }

    public func encode(to encoder: any Encoder) throws {
        guard !rawValue.isEmpty else {
            throw EncodingError.invalidValue(
                self,
                .init(codingPath: encoder.codingPath, debugDescription: "An action key is \"<plugin id>:<id>\"."))
        }
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    /// The plugin that owns the action.
    public var pluginID: PluginID {
        guard let separator = rawValue.unicodeScalars.firstIndex(of: ":") else { return PluginID(rawValue: "") }
        return PluginID(rawValue: String(String.UnicodeScalarView(rawValue.unicodeScalars[..<separator])))
    }

    /// Everything after the first `:`.
    public var id: String {
        guard let separator = rawValue.unicodeScalars.firstIndex(of: ":") else { return "" }
        let scalars = rawValue.unicodeScalars
        return String(String.UnicodeScalarView(scalars[scalars.index(after: separator)...]))
    }

    public var description: String { rawValue }
}

/// What an action does. An open set: a reader draws an unknown kind with the dynamic layout or not at all.
public struct ActionKind: RawRepresentable, Hashable, Sendable, Codable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let mail = ActionKind(rawValue: "mail")
    public static let event = ActionKind(rawValue: "event")
    public static let task = ActionKind(rawValue: "task")
    /// A CRM record.
    public static let record = ActionKind(rawValue: "record")
    /// A chat message.
    public static let message = ActionKind(rawValue: "message")
    /// A tool drawn from its schema.
    public static let tool = ActionKind(rawValue: "tool")
}

/// Identifier of a connected app (`google`, `jira`, `mcp.linear`). It is stored with every action, so an existing
/// value never changes. The values belong to the connectors, not to this target.
public struct ConnectorID: RawRepresentable, Hashable, Sendable, Codable, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }
}

/// Identifier of one field of a card: a native field's name, or the property name of a tool's schema.
public struct ActionFieldID: RawRepresentable, Hashable, Sendable, Codable, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }
}

// MARK: - Fields

/// The person a field names.
public struct ActionPerson: Sendable, Hashable {
    public var name: String
    /// Only from the meeting invite's guests or typed by the user; `nil` until then, never from the conversation.
    public var address: String?
    /// The meeting's speaker the person came from, so a card that is not approved yet shows the current name.
    public var speakerID: String?

    public init(name: String, address: String? = nil, speakerID: String? = nil) {
        self.name = name
        self.address = address
        self.speakerID = speakerID
    }
}

/// One entry of a picker.
public struct ActionChoice: Sendable, Hashable, Identifiable {
    /// What is sent, in the type the schema lists: the number `1` and the text "1" are different values, and neither
    /// is ever turned into the other.
    public enum Scalar: Sendable, Hashable {
        case text(String)
        case number(Decimal)
    }

    /// Tells the entry apart from the others of the same picker.
    public var id: String
    public var title: String
    public var value: Scalar

    /// Without a `value` the id itself is sent, as text.
    public init(id: String, title: String, value: Scalar? = nil) {
        self.id = id
        self.title = title
        self.value = value ?? .text(id)
    }
}

/// A date on a card. A day has no time zone, so a due date never moves to the day before in another one.
public enum ActionDate: Sendable, Hashable {
    /// A calendar day (Gregorian).
    case day(year: Int, month: Int, day: Int)
    case dateTime(Date)
}

/// When an event starts and ends.
public struct ActionTimeRange: Sendable, Hashable {
    public var start: Date
    public var end: Date

    public init(start: Date, end: Date) {
        self.start = start
        self.end = end
    }
}

/// The value of a field. A reader shows a type it does not know as `unsupported`, and a source reports one that way,
/// so a new `ActionFieldType` that uses one of these cases is additive; a new case is not.
public enum ActionValue: Sendable, Hashable {
    case text(String)
    case longText(String)
    case people([ActionPerson])
    case date(ActionDate)
    case timeRange(ActionTimeRange)
    case choice(ActionChoice)
    case choices([ActionChoice])
    case number(Decimal)
    case toggle(Bool)
    case textList([String])
    /// Lintel cannot edit the field and never sends it; `reason` names the schema construct (`object`).
    case unsupported(reason: String)
    /// Nothing filled in; never sent, not even as an empty text.
    case empty
}

/// Which editor a field has. A field that is `ActionValue.empty` still needs one, and the value cannot say which. An
/// open set: a reader shows an unknown type as unsupported.
public struct ActionFieldType: RawRepresentable, Hashable, Sendable, Codable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let text = ActionFieldType(rawValue: "text")
    public static let longText = ActionFieldType(rawValue: "longText")
    public static let people = ActionFieldType(rawValue: "people")
    /// A calendar day (`ActionDate.day`).
    public static let date = ActionFieldType(rawValue: "date")
    /// A day and a time (`ActionDate.dateTime`).
    public static let dateTime = ActionFieldType(rawValue: "dateTime")
    public static let timeRange = ActionFieldType(rawValue: "timeRange")
    public static let choice = ActionFieldType(rawValue: "choice")
    public static let choices = ActionFieldType(rawValue: "choices")
    public static let number = ActionFieldType(rawValue: "number")
    public static let toggle = ActionFieldType(rawValue: "toggle")
    public static let textList = ActionFieldType(rawValue: "textList")
    public static let unsupported = ActionFieldType(rawValue: "unsupported")
}

/// A field's name on the card.
public enum ActionFieldLabel: Sendable, Equatable {
    /// Lintel's own words, for a native field.
    case localized(LocalizedStringResource)
    /// The schema's title or property name, shown as plain text and never translated.
    case verbatim(String)
}

/// Limits for the editor, and for what checks a value before it is sent; `nil` means no limit.
public struct ActionFieldConstraints: Sendable, Equatable {
    /// Characters of a text.
    public var maxLength: Int?
    public var minimum: Decimal?
    public var maximum: Decimal?
    /// Entries of a list.
    public var maxItems: Int?
    /// The app takes whole numbers only (a schema's `integer`); the field's type is `number` either way.
    public var integerOnly: Bool

    public init(
        maxLength: Int? = nil, minimum: Decimal? = nil, maximum: Decimal? = nil, maxItems: Int? = nil,
        integerOnly: Bool = false
    ) {
        self.maxLength = maxLength
        self.minimum = minimum
        self.maximum = maximum
        self.maxItems = maxItems
        self.integerOnly = integerOnly
    }

    /// Whether a `number` field takes this value as it is. A value it does not take is refused, never rounded or
    /// moved into the range.
    public func allows(_ number: Decimal) -> Bool {
        if number.isNaN { return false }
        if let minimum, number < minimum { return false }
        if let maximum, number > maximum { return false }
        guard integerOnly else { return true }
        var value = number
        var whole = Decimal()
        NSDecimalRound(&whole, &value, 0, .plain)
        return whole == number
    }
}

/// One field of a card, as it is drawn and, after the click, sent.
public struct ActionField: Sendable, Equatable, Identifiable {
    public var id: ActionFieldID
    public var label: ActionFieldLabel
    public var type: ActionFieldType
    public var value: ActionValue
    /// Approving is refused while a required field is empty or unsupported.
    public var isRequired: Bool
    /// `false` for a value the app fixes: shown, and sent as it is.
    public var isEditable: Bool
    /// The vendor's own AI interprets this text, so the card warns that Lintel cannot show the result.
    public var isVendorAI: Bool
    /// The line under the field, for example why it is empty.
    public var hint: LocalizedStringResource?
    public var constraints: ActionFieldConstraints

    public init(
        id: ActionFieldID,
        label: ActionFieldLabel,
        type: ActionFieldType,
        value: ActionValue = .empty,
        isRequired: Bool = false,
        isEditable: Bool = true,
        isVendorAI: Bool = false,
        hint: LocalizedStringResource? = nil,
        constraints: ActionFieldConstraints = ActionFieldConstraints()
    ) {
        self.id = id
        self.label = label
        self.type = type
        self.value = value
        self.isRequired = isRequired
        self.isEditable = isEditable
        self.isVendorAI = isVendorAI
        self.hint = hint
        self.constraints = constraints
    }
}

/// A field a connector offers, before an action fills it in.
public struct ActionFieldSpec: Sendable, Equatable, Identifiable {
    public var id: ActionFieldID
    public var label: ActionFieldLabel
    public var type: ActionFieldType
    /// What the schema says about the field, for detection; server text, already cut and cleaned.
    public var detail: String?
    /// The schema's default or fixed value; `.empty` when it has none. It never reaches a model (`ActionPromptTarget`).
    public var defaultValue: ActionValue
    /// The entries the schema lists itself. Empty when they are looked up (`ActionConnectors.choices`).
    public var listedChoices: [ActionChoice]
    public var isRequired: Bool
    public var isEditable: Bool
    public var isVendorAI: Bool
    public var hint: LocalizedStringResource?
    public var constraints: ActionFieldConstraints

    public init(
        id: ActionFieldID,
        label: ActionFieldLabel,
        type: ActionFieldType,
        detail: String? = nil,
        defaultValue: ActionValue = .empty,
        listedChoices: [ActionChoice] = [],
        isRequired: Bool = false,
        isEditable: Bool = true,
        isVendorAI: Bool = false,
        hint: LocalizedStringResource? = nil,
        constraints: ActionFieldConstraints = ActionFieldConstraints()
    ) {
        self.id = id
        self.label = label
        self.type = type
        self.detail = detail
        self.defaultValue = defaultValue
        self.listedChoices = listedChoices
        self.isRequired = isRequired
        self.isEditable = isEditable
        self.isVendorAI = isVendorAI
        self.hint = hint
        self.constraints = constraints
    }
}

// MARK: - State

/// Why an action did not go through. A closed set of codes, one per connector error the card has a sentence for:
/// adding a case needs the UI's sentence. It never carries a server's text.
public enum ActionFailure: Error, Sendable, Hashable {
    /// No connection; nothing was sent.
    case offline
    case notConnected
    case signInExpired
    case forbidden
    /// The tool, project, channel or person is gone; nothing was sent.
    case notFound
    case rateLimited
    /// The app did not answer and nothing of the request was sent. A write that was sent is `unknownOutcome`.
    case timeout
    /// The app requires a field the card left empty.
    case needsField(ActionFieldID)
    case rejected
    case serverError
    /// The tool's schema is not the one the card was drawn from; nothing was sent.
    case schemaChanged
    /// A required field Lintel cannot edit; the text is its name on the card.
    case unsupportedField(String)
    /// The request was sent and no answer came: it may have gone through.
    case unknownOutcome
    /// The app or its edition cannot do this.
    case unsupported
}

/// A link of a finished action ("Open in Gmail"). A source sets one only for a host the connector allows.
public struct ActionLink: Sendable, Equatable {
    public var title: LocalizedStringResource
    public var url: URL

    public init(title: LocalizedStringResource, url: URL) {
        self.title = title
        self.url = url
    }
}

/// What the card shows after an action went through ("Created SALES-142 · Open in Jira").
public struct ActionReceiptSummary: Sendable, Equatable {
    public var line: LocalizedStringResource
    public var completedAt: Date
    public var link: ActionLink?
    /// The words of a button that opens a draft the result still lacks (the invitation of an event); it calls
    /// `ActionSource.openAsDraft`. `nil` when nothing is missing. Added with LIN-59.
    public var draftButton: LocalizedStringResource?

    public init(
        line: LocalizedStringResource, completedAt: Date, link: ActionLink? = nil,
        draftButton: LocalizedStringResource? = nil
    ) {
        self.line = line
        self.completedAt = completedAt
        self.link = link
        self.draftButton = draftButton
    }
}

/// Where an action stands. A closed set: adding a case is a breaking change of this contract
/// (`BACKWARD_COMPATIBILITY.md` section 1).
public enum ActionState: Sendable, Equatable {
    case ready
    /// Something only the user can fill in or answer is missing.
    case needsYou
    /// Approved and waiting: nothing has left Lintel, and Undo cancels it.
    case holding(until: Date)
    case running
    case done(ActionReceiptSummary)
    case dismissed
    /// Never `notConnected`, `signInExpired` or `unknownOutcome`: those three have their own states.
    case failed(ActionFailure)
    /// The call may have reached the app. It is never tried again without a click.
    case unknownOutcome
    case notConnected
    case signInExpired
}

/// Where a meeting's detection stands. A closed set.
public enum ActionDetectionStatus: Sendable, Equatable {
    /// Detection never ran: the meeting has no Actions tab.
    case none
    case finding
    case ready(count: Int)
    case empty
    case failed
    /// No assistant is chosen to find actions; `asked` after the user answered "Not now".
    case needsWriter(asked: Bool)
}

/// What the menu bar item points at. A closed set.
public enum MenuBarAttention: Sendable, Hashable {
    case none
    case actionsWaiting
}

// MARK: - Item

/// Who made the card. A closed set.
public enum ActionOrigin: String, Sendable, CaseIterable {
    /// Found in the meeting, with a quote.
    case detected
    /// Made by the user ("Save to <CRM>…"): no quote, no speaker, and never counted as waiting.
    case manual
}

/// The sentence an action came from.
public struct ActionQuote: Sendable, Equatable {
    /// A verbatim part of one utterance.
    public var text: String
    /// Where Show in Transcript goes; `nil` when the transcript no longer has the sentence.
    public var startMs: Int?

    public init(text: String, startMs: Int? = nil) {
        self.text = text
        self.startMs = startMs
    }
}

/// Who said the quote.
public struct ActionSpeaker: Sendable, Equatable {
    /// A closed set.
    public enum Role: String, Sendable, CaseIterable {
        /// The user.
        case `self`
        /// Somebody else: no address or link from their words is on the card.
        case other
        /// Lintel cannot tell: the card asks "Who will do it?" and approving is refused until it is answered.
        case unsure
    }

    /// One answer to "Who will do it?".
    public struct Candidate: Sendable, Hashable, Identifiable {
        public var id: String
        public var name: String
        public var isSelf: Bool

        public init(id: String, name: String, isSelf: Bool = false) {
            self.id = id
            self.name = name
            self.isSelf = isSelf
        }
    }

    public var name: String
    public var role: Role
    /// Only for `unsure`.
    public var candidates: [Candidate]
    /// The user's answer (`ActionSource.chooseOwner`); `nil` until there is one.
    public var chosenCandidateID: String?

    public init(name: String, role: Role, candidates: [Candidate] = [], chosenCandidateID: String? = nil) {
        self.name = name
        self.role = role
        self.candidates = candidates
        self.chosenCandidateID = chosenCandidateID
    }
}

/// How a card is drawn. A closed set: a new look is a new case, and only with a design the owner accepted.
public enum ActionCardLayout: Sendable, Equatable {
    case native(ActionKind)
    /// The standard form from a tool's schema. `toolTitle` is server text, shown quoted. `replacesNative` when the
    /// app changed the form its native layout was made for: the card asks to check each field.
    case dynamic(toolTitle: String, replacesNative: Bool)
    /// A Zapier action the assistant suggested. `notYetEnabled`: approving turns it on and runs it.
    case zapierSuggestion(app: String, action: String, notYetEnabled: Bool)
}

/// An account an email can be sent from.
public struct ActionAccount: Sendable, Hashable, Identifiable {
    public var id: String
    public var connectorID: ConnectorID
    /// "Google".
    public var appName: String
    public var address: String

    public init(id: String, connectorID: ConnectorID, appName: String, address: String) {
        self.id = id
        self.connectorID = connectorID
        self.appName = appName
        self.address = address
    }
}

/// The task line of the meeting's notes an action belongs to.
public struct ActionTaskRef: Sendable, Hashable {
    /// 1 for the first task of the notes.
    public var ordinal: Int
    /// Hash of the line when the action was found. A different hash means the line changed: the link is dropped.
    public var textHash: String

    public init(ordinal: Int, textHash: String) {
        self.ordinal = ordinal
        self.textHash = textHash
    }
}

/// One action, ready to draw. A detected one always has its quote and speaker: only `manual(…)` makes a card without
/// them.
public struct ActionItem: Sendable, Equatable, Identifiable {
    public let key: ActionKey
    /// The meeting it came from.
    public let noteKey: NoteKey
    public var kind: ActionKind
    public let origin: ActionOrigin
    public var connectorID: ConnectorID
    public var title: String
    /// `nil` only for a manual card, like `speaker`.
    public let quote: ActionQuote?
    public let speaker: ActionSpeaker?
    /// In the order of the card.
    public var fields: [ActionField]
    public var layout: ActionCardLayout
    /// How it will be sent ("Through Linear's connector. Linear gets exactly these fields."). Every card has one.
    public var viaLine: LocalizedStringResource
    /// The accounts the email can be sent from; with two or more, "Sends from" is a menu.
    public var accountChoices: [ActionAccount]
    /// The account the user picked on this card. `nil` until then: the card shows
    /// `ActionConnectors.preferredMailAccount()` and never waits for a choice.
    public var chosenAccountID: String?
    /// The revision of this card. Opaque; it changes whenever anything the card shows and sends changes: a field, the
    /// title, the names as shown (a speaker rename changes them), the owner answer, the chosen account, the connector
    /// or layout, the schema, and what a webhook also gets (the quote, the meeting's title and date). The source
    /// derives it, so it need not be stored. The approval methods take it, so a click names the card the user saw.
    public var revision: String
    public var state: ActionState
    public var isEdited: Bool
    public var taskRef: ActionTaskRef?
    public var createdAt: Date
    /// A call of this card ended without an answer at some time, so it may have gone through. It stays through later
    /// tries, a failure that is certain, dismiss and restore: the card keeps its warning (spec C12).
    public var unconfirmedEarlierTry = false

    public var id: ActionKey { key }

    /// A detected action.
    public init(
        key: ActionKey,
        noteKey: NoteKey,
        kind: ActionKind,
        connectorID: ConnectorID,
        title: String,
        quote: ActionQuote,
        speaker: ActionSpeaker,
        fields: [ActionField],
        layout: ActionCardLayout,
        viaLine: LocalizedStringResource,
        accountChoices: [ActionAccount] = [],
        chosenAccountID: String? = nil,
        revision: String,
        state: ActionState,
        isEdited: Bool = false,
        taskRef: ActionTaskRef? = nil,
        createdAt: Date
    ) {
        self.init(
            origin: .detected, evidence: (quote, speaker), key: key, noteKey: noteKey, kind: kind,
            connectorID: connectorID, title: title, fields: fields, layout: layout, viaLine: viaLine,
            accountChoices: accountChoices, chosenAccountID: chosenAccountID, revision: revision, state: state,
            isEdited: isEdited, taskRef: taskRef, createdAt: createdAt)
    }

    /// A card the user made ("Save to <CRM>…"): no quote, no speaker and no task.
    public static func manual(
        key: ActionKey,
        noteKey: NoteKey,
        kind: ActionKind,
        connectorID: ConnectorID,
        title: String,
        fields: [ActionField],
        layout: ActionCardLayout,
        viaLine: LocalizedStringResource,
        accountChoices: [ActionAccount] = [],
        chosenAccountID: String? = nil,
        revision: String,
        state: ActionState,
        isEdited: Bool = false,
        createdAt: Date
    ) -> ActionItem {
        ActionItem(
            origin: .manual, evidence: nil, key: key, noteKey: noteKey, kind: kind, connectorID: connectorID,
            title: title, fields: fields, layout: layout, viaLine: viaLine, accountChoices: accountChoices,
            chosenAccountID: chosenAccountID, revision: revision, state: state, isEdited: isEdited, taskRef: nil,
            createdAt: createdAt)
    }

    private init(
        origin: ActionOrigin, evidence: (quote: ActionQuote, speaker: ActionSpeaker)?, key: ActionKey,
        noteKey: NoteKey, kind: ActionKind, connectorID: ConnectorID, title: String, fields: [ActionField],
        layout: ActionCardLayout, viaLine: LocalizedStringResource, accountChoices: [ActionAccount],
        chosenAccountID: String?, revision: String, state: ActionState, isEdited: Bool, taskRef: ActionTaskRef?,
        createdAt: Date
    ) {
        self.key = key
        self.noteKey = noteKey
        self.kind = kind
        self.origin = origin
        self.connectorID = connectorID
        self.title = title
        self.quote = evidence?.quote
        self.speaker = evidence?.speaker
        self.fields = fields
        self.layout = layout
        self.viaLine = viaLine
        self.accountChoices = accountChoices
        self.chosenAccountID = chosenAccountID
        self.revision = revision
        self.state = state
        self.isEdited = isEdited
        self.taskRef = taskRef
        self.createdAt = createdAt
    }
}

// MARK: - Source

/// The actions a plugin found, read and changed by the Notes section. The plugin keeps the data and runs the holds.
///
/// Rules:
///
/// - No action is run or handed over before `approve`, `sendToAutomation`, `openAsDraft` or `copyText`, each called
///   only from a click; the last two hand the text to the user's own mail app or clipboard and send nothing.
/// - A method that throws changed nothing. The error is the source's own: the UI shows that nothing happened, never
///   the error's text.
/// - Every change of an action or of a detection status is announced on `changes()`.
/// - An action found running after a quit becomes `unknownOutcome`; it is never run again by itself.
public protocol ActionSource: Sendable {
    var pluginID: PluginID { get }
    /// The assistant that finds actions now ("This Mac", "Claude"), for the Connected apps footer.
    var detectorName: String { get }

    /// The actions of one meeting in card order, finished and dismissed ones included.
    func actions(for note: NoteKey) async throws -> [ActionItem]
    /// The inbox, newest meeting first; `after` is the last action of the page before, `nil` for the first page.
    func inbox(after: ActionKey?, limit: Int) async throws -> [ActionItem]
    /// The actions that wait for the user. A manual card never counts.
    func waitingCount() async -> Int
    /// One stream per call, finished on `deactivate()`.
    func changes() -> AsyncStream<Void>

    /// Changes one field and answers the card as it is now, so the window that made the edit knows its new revision.
    @discardableResult
    func edit(_ key: ActionKey, field: ActionFieldID, value: ActionValue) async throws -> ActionItem
    /// Answers "Who will do it?" with the id of an `ActionSpeaker.Candidate`; "No one" is `dismiss`. Answers the card
    /// as it is now, so the window that answered knows its new revision.
    @discardableResult
    func chooseOwner(_ key: ActionKey, _ candidateID: String) async throws -> ActionItem
    /// Picks the account the email is sent from (`ActionAccount.id`). Answers the card as it is now, so the window
    /// that picked it knows its new revision.
    @discardableResult
    func chooseAccount(_ key: ActionKey, _ accountID: String) async throws -> ActionItem
    /// The entries of a picker that match `query`.
    func choices(_ key: ActionKey, field: ActionFieldID, query: String) async throws -> [ActionChoice]

    /// Checks the card and starts its hold, or runs it when it has none; returns the state it is in then. For a card
    /// with an empty required field or no answer to "Who will do it?" nothing starts and the answer is `needsYou`.
    ///
    /// `revision` is the revision of the card the user clicked (`ActionItem.revision`), and a view approves with the
    /// revision of the card it shows. When the action has another one by then (two windows can show the same
    /// action), nothing starts, nothing is held or sent, and the answer is the state the action is in; the card
    /// redraws from `changes()`. An action that is already holding, running, done or dismissed starts nothing, also
    /// with the current revision.
    ///
    /// `shownAccountID` is the account the card showed at the click (`ActionAccount.id`), `nil` for a card that shows
    /// none. The source sends from this one and never reads "last used" again. If the shown account is no longer
    /// connected, the source answers with the card's normal failure, never another account.
    func approve(_ key: ActionKey, revision: String, shownAccountID: String?) async throws -> ActionState
    /// Cancels a hold: nothing is sent. For a finished card it removes what that card created, and only where the app
    /// offers that (`ActionConnectors.revert`); it never removes anything else, and a calendar event is never
    /// removed. Throws, changing nothing, when there is nothing it can undo.
    func undo(_ key: ActionKey) async throws
    func dismiss(_ key: ActionKey) async throws
    /// Brings a dismissed action back.
    func restore(_ key: ActionKey) async throws
    /// "I confirm the promise": the answer to a card that asks because the meeting seemed to take the promise back. It
    /// clears that question and nothing else, so the card is then `ready`, or still `needsYou` when something else is
    /// missing. It starts and sends nothing, and `approve` of a card that asks does not do it. Throws, changing
    /// nothing, for a card with no such question.
    @discardableResult
    func confirmPromise(_ key: ActionKey) async throws -> ActionItem
    /// Hands the email to the mail app; the action is then done, and the answer is the state it is in then. The stale
    /// rule of `approve` holds: a click on a card the action has moved on from (two windows can show the same
    /// action) hands nothing to the mail app and marks nothing done, and the answer is the state the action is in.
    /// `shownAccountID` is the account the card showed at the click, as in `approve`, with one difference: the draft
    /// goes to the mail app of the Mac and needs no connected account, so a missing account does not stop it.
    /// A finished event whose summary has a `draftButton` also takes this call: it opens the invitation draft that is
    /// missing, adds no second event, and the card stays done.
    func openAsDraft(_ key: ActionKey, revision: String, shownAccountID: String?) async throws -> ActionState
    /// Copies the card's text.
    func copyText(_ key: ActionKey) async throws
    /// Sends the card to one of the user's webhooks (`ActionAutomation.id`) instead of its app; checks like `approve`
    /// (the revision the same way: a click on a card the action has moved on from sends nothing) and holds as the
    /// connectors host answers for an automation (`ActionConnectors.hold(for:automation:)`). The payload carries no
    /// account.
    func sendToAutomation(_ key: ActionKey, webhook: String, revision: String) async throws -> ActionState
    /// Makes the manual "Save to <CRM>…" card of a meeting, with the notes' summary as an editable field.
    func crmLogCard(for note: NoteKey, connector: ConnectorID) async throws -> ActionItem

    /// The user saw the meeting's actions: the menu bar stops pointing at them.
    func markSeen(_ note: NoteKey) async
    /// Read while a view is drawn, so it answers from memory.
    func detectionStatus(for note: NoteKey) -> ActionDetectionStatus
    /// Runs a failed detection again.
    func retryDetection(for note: NoteKey) async throws
}

extension ActionSource {
    /// A source that never asks about a promise has none to confirm.
    @discardableResult
    public func confirmPromise(_ key: ActionKey) async throws -> ActionItem { throw ActionFailure.unsupported }
}

// MARK: - Connectors

/// The fields of a tool as Lintel reads them from its schema, with the fingerprint that tells a later change.
public struct ActionToolSchema: Sendable, Equatable {
    /// In schema order; a property Lintel cannot edit is `ActionFieldType.unsupported`.
    public var fields: [ActionFieldSpec]
    public var fingerprint: String

    public init(fields: [ActionFieldSpec], fingerprint: String) {
        self.fields = fields
        self.fingerprint = fingerprint
    }
}

/// Something detection may propose, with everything needed to draw and check its card. A prompt is built from
/// `promptTarget`, never from this value: a schema's default or fixed value can hold an address or a secret link.
public struct ActionTarget: Sendable, Equatable {
    public enum Content: Sendable, Equatable {
        /// A card with a native layout; its fields are `ActionConnectors.fieldSpecs(kind:connector:)`.
        case native(ActionKind)
        /// One tool of a connected server. `title` and `detail` are server text, already cut and cleaned.
        case tool(name: String, title: String, detail: String?, schema: ActionToolSchema)
        /// The apps a suggestion may name (`ActionConnectors.prepareSuggestion`).
        case suggestions(apps: [String])
    }

    public var connectorID: ConnectorID
    /// The app's or server's name in Lintel's own list, never server text.
    public var appName: String
    public var content: Content

    public init(connectorID: ConnectorID, appName: String, content: Content) {
        self.connectorID = connectorID
        self.appName = appName
        self.content = content
    }
}

/// The part of an `ActionTarget` a model may read: names, types, listed entries, what is required and the cut
/// descriptions. It has no place for a default or fixed value, an account or a fingerprint.
public struct ActionPromptTarget: Sendable, Equatable {
    public struct Field: Sendable, Equatable {
        /// The property's name in the schema.
        public let id: ActionFieldID
        public let type: ActionFieldType
        public let detail: String?
        public let listedChoices: [ActionChoice]
        public let isRequired: Bool
        /// A schema's `integer`: the field's type is `number` either way, so this keeps the two apart for the model.
        public let integerOnly: Bool
    }

    public enum Content: Sendable, Equatable {
        case native(ActionKind)
        case tool(name: String, title: String, detail: String?, fields: [Field])
        case suggestions(apps: [String])
    }

    public let connectorID: ConnectorID
    public let appName: String
    public let content: Content
}

extension ActionTarget {
    /// The only way to make an `ActionPromptTarget`.
    public var promptTarget: ActionPromptTarget {
        let content: ActionPromptTarget.Content =
            switch content {
            case .native(let kind): .native(kind)
            case .suggestions(let apps): .suggestions(apps: apps)
            case .tool(let name, let title, let detail, let schema):
                .tool(
                    name: name, title: title, detail: detail,
                    fields: schema.fields.map {
                        ActionPromptTarget.Field(
                            id: $0.id, type: $0.type, detail: $0.detail, listedChoices: $0.listedChoices,
                            isRequired: $0.isRequired, integerOnly: $0.constraints.integerOnly)
                    })
            }
        return ActionPromptTarget(connectorID: connectorID, appName: appName, content: content)
    }
}

/// What the user approved: exactly what a connector sends. It has no place for anything about the meeting; what a
/// webhook also gets is `ActionAutomationContext`.
public struct ActionDraft: Sendable, Equatable {
    public enum Target: Sendable, Equatable {
        case native(ActionKind)
        /// The fingerprint of the schema the card was drawn from; a different one at the call is `schemaChanged`.
        case tool(name: String, schemaFingerprint: String)
    }

    public struct FieldValue: Sendable, Equatable {
        public let id: ActionFieldID
        public let value: ActionValue

        /// Approval freezes the names: a person loses the reference to the meeting's speaker here.
        public init(id: ActionFieldID, value: ActionValue) {
            self.id = id
            if case .people(let people) = value {
                self.value = .people(people.map { ActionPerson(name: $0.name, address: $0.address) })
            } else {
                self.value = value
            }
        }
    }

    public var kind: ActionKind
    public var connectorID: ConnectorID
    public var target: Target
    /// The values on the card, in its order.
    public var values: [FieldValue]
    /// The account the card showed at the click.
    public var account: ActionAccount?

    public init(
        kind: ActionKind,
        connectorID: ConnectorID,
        target: Target,
        values: [FieldValue],
        account: ActionAccount? = nil
    ) {
        self.kind = kind
        self.connectorID = connectorID
        self.target = target
        self.values = values
        self.account = account
    }
}

/// What a webhook gets about the meeting besides the draft. Only `ActionConnectors.sendToAutomation` takes it.
public struct ActionAutomationContext: Sendable, Equatable {
    public struct Source: Sendable, Equatable {
        public var quote: String
        public var speaker: String

        public init(quote: String, speaker: String) {
            self.quote = quote
            self.speaker = speaker
        }
    }

    public var actionTitle: String
    public var meetingTitle: String?
    public var meetingDate: Date
    /// `nil` for a manual card.
    public var source: Source?

    public init(actionTitle: String, meetingTitle: String?, meetingDate: Date, source: Source? = nil) {
        self.actionTitle = actionTitle
        self.meetingTitle = meetingTitle
        self.meetingDate = meetingDate
        self.source = source
    }
}

/// What an app answered. It carries no content of what was sent.
public struct ActionReceipt: Sendable, Equatable {
    /// The app's id for what was made (`SALES-142`, an event id).
    public var remoteID: String?
    /// Only a link whose host the connector allows.
    public var link: URL?
    public var completedAt: Date
    /// The event was added and the email draft that invites its guests did not open. Added with LIN-59.
    public var invitationMissing: Bool

    public init(remoteID: String? = nil, link: URL? = nil, completedAt: Date, invitationMissing: Bool = false) {
        self.remoteID = remoteID
        self.link = link
        self.completedAt = completedAt
        self.invitationMissing = invitationMissing
    }
}

/// What a call that did not finish left behind in the app.
public struct ActionFailureTrace: Sendable, Equatable {
    /// The app's id of a run that goes on after `unknownOutcome` (Make's execution id).
    public var remoteID: String?
    /// The suggested action was turned on in Zapier before its run failed: it stays on, and a retry must not turn it
    /// on again.
    public var enabledInZapier: Bool

    public init(remoteID: String? = nil, enabledInZapier: Bool = false) {
        self.remoteID = remoteID
        self.enabledInZapier = enabledInZapier
    }
}

/// Something a running call did in the app that stays, whatever happens next. An open set: a receiver ignores a
/// checkpoint it does not know.
public struct ActionCheckpoint: RawRepresentable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    /// Zapier confirmed that the suggested action is turned on; it has not run yet.
    public static let enabledInZapier = ActionCheckpoint(rawValue: "enabledInZapier")
}

/// What a caller gives a call besides the draft. Nothing in it is sent.
public struct ActionExecutionContext: Sendable {
    /// The answer of the receiver that stores the checkpoint: `true` when it is stored, `false` when it could not be.
    /// The connector waits for the answer before its next request. For `enabledInZapier` the run goes on also after
    /// `false`, because the next try inspects the action again before it turns anything on; a later checkpoint may
    /// require `true`. The trace of a failed run carries the flag again.
    public var reached: @Sendable (ActionCheckpoint) async -> Bool

    /// `true` only when the card the user approved said that running turns the action on ("Enable and Run in
    /// Zapier"); the default is `false`. When the inspection finds the action off and this is `false`, the connector
    /// turns nothing on, runs nothing and answers a failure; the card is prepared again and asks anew.
    public var mayEnable: Bool

    /// Without a receiver nothing is stored, so the answer is `false`; and nothing may be turned on.
    public init(
        reached: @escaping @Sendable (ActionCheckpoint) async -> Bool = { _ in false },
        mayEnable: Bool = false
    ) {
        self.reached = reached
        self.mayEnable = mayEnable
    }
}

/// How a call ended.
public enum ActionExecution: Sendable, Equatable {
    case done(ActionReceipt)
    case failed(ActionFailure, ActionFailureTrace = ActionFailureTrace())
}

/// The connection of one app.
public struct ConnectionStatusSummary: Sendable, Equatable {
    /// A closed set.
    public enum State: String, Sendable, CaseIterable {
        case notConnected
        case connected
        case expired
        case needsUpdate
    }

    public var state: State
    /// The app's name for "<App> isn't connected"; `nil` when nobody knows the connector.
    public var appName: String?
    public var account: ActionAccount?

    public init(state: State, appName: String? = nil, account: ActionAccount? = nil) {
        self.state = state
        self.appName = appName
        self.account = account
    }
}

/// One of the user's webhooks. Its URL is a secret and never leaves the shell.
public struct ActionAutomation: Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// An action the assistant suggests in an app the user connected elsewhere. Asking for its fields happens before any
/// click, so the app's and the action's name are all it carries: no value, quote or name of a person.
public struct ActionSuggestionProposal: Sendable, Equatable {
    public var app: String
    public var action: String

    public init(app: String, action: String) {
        self.app = app
        self.action = action
    }
}

/// A suggestion whose fields were read: its card can be shown.
public struct ActionPreparedSuggestion: Sendable, Equatable {
    /// The app's key of the action: the tool name of the draft.
    public var actionKey: String
    public var schema: ActionToolSchema
    /// Running it turns it on first.
    public var notYetEnabled: Bool

    public init(actionKey: String, schema: ActionToolSchema, notYetEnabled: Bool) {
        self.actionKey = actionKey
        self.schema = schema
        self.notYetEnabled = notYetEnabled
    }
}

/// What came of a suggestion before its card is shown.
public enum ActionSuggestionPreparation: Sendable, Equatable {
    /// Why no card is shown. A closed set, logged as a code.
    public enum DropReason: String, Sendable, CaseIterable {
        case notConnected
        /// It would delete something.
        case deleteRule
        /// Too many suggestions were checked for this meeting.
        case limit
        case notFound
        case failed
        /// Its schema has no field Lintel can edit.
        case noSupportedField
    }

    case ready(ActionPreparedSuggestion)
    case drop(DropReason)
}

/// What a picker asks a connector for. It is asked before any click, so besides what the user types into the picker it
/// carries only what was picked in other pickers of the card.
public struct ActionChoiceRequest: Sendable, Equatable {
    public var connectorID: ConnectorID
    public var kind: ActionKind
    /// The field whose picker asks.
    public var field: ActionFieldID
    /// What the user typed into the picker; it can be a person's name.
    public var query: String
    /// The entries already picked in the card's other `choice` fields, by field, for a list that depends on one (the
    /// components of the picked project); a `choices` field, with several picks, is not in it. Picked entries only,
    /// never a text, date, person or quote. A picked entry can itself name a person (an assignee).
    public var picked: [ActionFieldID: ActionChoice]

    public init(
        connectorID: ConnectorID, kind: ActionKind, field: ActionFieldID, query: String,
        picked: [ActionFieldID: ActionChoice] = [:]
    ) {
        self.connectorID = connectorID
        self.kind = kind
        self.field = field
        self.query = query
        self.picked = picked
    }
}

/// The connected apps, implemented by the shell. Plugins hand over a typed draft and get a typed result: no token,
/// address of a server or network code ever reaches them.
///
/// `execute` and `sendToAutomation` are called only after the user's click, when the hold has ended. `choices` sends its
/// query, which can be a person's name, and the entries picked in the card's other pickers; `openDraft` hands the card
/// to the mail app; every other method sends no content of a meeting.
public protocol ActionConnectors: Sendable {
    /// What detection may propose: connected apps only, never a webhook.
    func targets() async -> [ActionTarget]
    /// The fields of a native card, in its order; empty for a kind the connector does not have.
    func fieldSpecs(kind: ActionKind, connector: ConnectorID) async -> [ActionFieldSpec]
    /// The entries of a picker that match the request's query.
    func choices(_ request: ActionChoiceRequest) async throws(ActionFailure) -> [ActionChoice]
    /// How long this draft waits, with Undo, before it is sent; `nil` for no hold. `automation` is the id of the
    /// webhook the card goes to (`ActionAutomation.id`), `nil` for the card's own app. A send to an automation holds
    /// 10 s (spec I21, I24), whatever the card's own app holds. The lengths belong to the connector (`HoldPolicy` in the
    /// spec): a source asks here, and a plugin never keeps its own table of them.
    func hold(for draft: ActionDraft, automation: String?) async -> Duration?
    /// Sends what the user approved. A connector that changes something in the app before it runs the action awaits
    /// the answer of `context.reached` between the two.
    func execute(_ draft: ActionDraft, context: ActionExecutionContext) async -> ActionExecution
    func status(of connector: ConnectorID) async -> ConnectionStatusSummary
    /// One stream per call: yields when an app is connected, disconnected or expires.
    func changes() -> AsyncStream<Void>
    /// Opens the draft in the mail app. Nothing is sent.
    func openDraft(_ draft: ActionDraft) async -> ActionExecution
    /// The user's webhooks, by id and name only.
    func automations() async -> [ActionAutomation]
    /// The only call that also tells where the action came from.
    func sendToAutomation(
        _ draft: ActionDraft, context: ActionAutomationContext, automation: String
    ) async -> ActionExecution
    /// The account "Send emails from" gives now; `nil` when no mail account is connected.
    func preferredMailAccount() async -> ActionAccount?
    /// Asks for the fields of a suggested action before its card is shown. It turns nothing on and runs nothing.
    func prepareSuggestion(_ proposal: ActionSuggestionProposal) async -> ActionSuggestionPreparation
    /// Removes what `execute` created, for Undo of a finished card; `remoteID` is that receipt's. It removes only that
    /// one thing. An app that offers no such thing answers `unsupported`, the default, and the card stays done.
    /// Called only after the user's click.
    func revert(kind: ActionKind, connector: ConnectorID, remoteID: String) async throws(ActionFailure)
}

extension ActionConnectors {
    /// Nothing can be removed.
    public func revert(kind: ActionKind, connector: ConnectorID, remoteID: String) async throws(ActionFailure) {
        throw .unsupported
    }

    /// `execute(_:context:)` for a caller that stores nothing on the way: the answer of every checkpoint is `false`,
    /// and nothing may be turned on.
    public func execute(_ draft: ActionDraft) async -> ActionExecution {
        await execute(draft, context: ActionExecutionContext())
    }
}

/// The default of a context without a host: nothing is connected, and nothing is ever sent.
public struct NoConnectors: ActionConnectors {
    public init() {}

    public func targets() async -> [ActionTarget] { [] }
    public func fieldSpecs(kind: ActionKind, connector: ConnectorID) async -> [ActionFieldSpec] { [] }
    public func choices(_ request: ActionChoiceRequest) async throws(ActionFailure) -> [ActionChoice] {
        throw .notConnected
    }
    /// It runs nothing, so nothing waits.
    public func hold(for draft: ActionDraft, automation: String?) async -> Duration? { nil }
    public func execute(_ draft: ActionDraft, context: ActionExecutionContext) async -> ActionExecution {
        .failed(.notConnected)
    }
    public func status(of connector: ConnectorID) async -> ConnectionStatusSummary {
        ConnectionStatusSummary(state: .notConnected)
    }
    public func changes() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
    public func openDraft(_ draft: ActionDraft) async -> ActionExecution { .failed(.notConnected) }
    public func automations() async -> [ActionAutomation] { [] }
    public func sendToAutomation(
        _ draft: ActionDraft, context: ActionAutomationContext, automation: String
    ) async -> ActionExecution {
        .failed(.notConnected)
    }
    public func preferredMailAccount() async -> ActionAccount? { nil }
    public func prepareSuggestion(_ proposal: ActionSuggestionProposal) async -> ActionSuggestionPreparation {
        .drop(.notConnected)
    }
    public func revert(kind: ActionKind, connector: ConnectorID, remoteID: String) async throws(ActionFailure) {
        throw .notConnected
    }
}
