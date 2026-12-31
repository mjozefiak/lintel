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
    /// Lintel proposed the value and nobody said it, so the card marks the field.
    public var isSuggested: Bool

    public init(
        id: ActionFieldID,
        label: ActionFieldLabel,
        type: ActionFieldType,
        value: ActionValue = .empty,
        isRequired: Bool = false,
        isEditable: Bool = true,
        isVendorAI: Bool = false,
        hint: LocalizedStringResource? = nil,
        constraints: ActionFieldConstraints = ActionFieldConstraints(),
        isSuggested: Bool = false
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
        self.isSuggested = isSuggested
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
    /// One sentence under the result that the user should know before trusting it. Added with LIN-61.
    public var note: LocalizedStringResource?

    public init(
        line: LocalizedStringResource, completedAt: Date, link: ActionLink? = nil,
        draftButton: LocalizedStringResource? = nil, note: LocalizedStringResource? = nil
    ) {
        self.note = note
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

/// An assistant the words of a meeting leave Lintel for. A closed set.
public enum ActionAssistant: Sendable, Equatable {
    /// Claude: the words go to Anthropic.
    case anthropic
    /// The user's own server on this Mac.
    case server
}

/// What a choice of the only assistant there is needs to say so. It carries no words of its own.
public struct ActionOnlyAssistant: Sendable, Equatable {
    /// The notes of new meetings are written on this Mac.
    public var notesOnThisMac: Bool
    /// Set where this Mac has too little memory for the model on it: the least it needs, in GB.
    public var memoryNeeded: Int?

    public init(notesOnThisMac: Bool, memoryNeeded: Int? = nil) {
        self.notesOnThisMac = notesOnThisMac
        self.memoryNeeded = memoryNeeded
    }
}

/// The model on this Mac as one of the ways the choice on a meeting's tab offers. Its only words are the source's own
/// `problem`.
public struct ActionModelChoice: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        /// Not on this Mac. `remaining` is what an interrupted download still has to fetch.
        case download(bytes: Int64, remaining: Int64?)
        case downloading(done: Int64, total: Int64)
        /// On this Mac, and not what finds the actions.
        case downloaded
        /// The disk has no room for the download.
        case noSpace(bytes: Int64)
    }

    public var state: State
    /// The notes of new meetings are written on this Mac.
    public var notesOnThisMac: Bool
    /// Why the download cannot start or stopped, in the source's own words.
    public var problem: String?

    public init(_ state: State, notesOnThisMac: Bool, problem: String? = nil) {
        self.state = state
        self.notesOnThisMac = notesOnThisMac
        self.problem = problem
    }
}

/// Why a meeting was not looked at by itself although an assistant is chosen: it ended too early. A closed set, with no
/// words of its own.
public enum ActionSearchWait: Sendable, Equatable {
    /// It ended before the user chose the model that finds actions.
    case olderThanChoice
    /// It ended before Lintel began to look for actions by itself.
    case olderThanAutomaticSearch
}

/// The search a meeting that was never looked at offers on its tab (`ActionSource.firstSearch`).
public struct ActionFirstSearch: Sendable, Equatable {
    /// Where the words would leave Lintel for; `nil` when they stay on this Mac.
    public var assistant: ActionAssistant?
    /// The user asked for it and it waits for its turn.
    public var isUnderWay: Bool

    public init(assistant: ActionAssistant? = nil, isUnderWay: Bool = false) {
        self.assistant = assistant
        self.isUnderWay = isUnderWay
    }
}

/// Why the assistant that finds actions cannot be used now. A closed set, with no words of its own: a screen has one
/// sentence for each, and a next step where Lintel can name one. The first four come from a look at its program, which
/// sends nothing of a meeting; the last two are its answer to a search, and nothing is tried again by itself.
public enum ActionAssistantProblem: Error, Equatable, Sendable {
    /// Its program is not on this Mac.
    case notInstalled
    /// The program is there, without a login.
    case notSignedIn
    /// The program is too old for this Lintel, or its answer could not be read.
    case outdated
    /// The program is newer than this Lintel supports.
    case tooNew
    /// The limit of the user's plan is reached; it renews by itself.
    case limitReached
    /// The user's plan or account cannot use the model Lintel asked for.
    case modelNotAvailable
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
    /// The transcript fragment the words are in, as `NoteBlockProvenance.segmentRef` of the meeting's transcript
    /// layer names it; `nil` when the source does not know one.
    public var segmentRef: String?

    public init(text: String, startMs: Int? = nil, segmentRef: String? = nil) {
        self.text = text
        self.startMs = startMs
        self.segmentRef = segmentRef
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
        /// The number of a voice the meeting has no name for, on the one voice the model gave as taking the task.
        public var unnamedVoice: Int?

        public init(id: String, name: String, isSelf: Bool = false, unnamedVoice: Int? = nil) {
            self.id = id
            self.name = name
            self.isSelf = isSelf
            self.unnamedVoice = unnamedVoice
        }
    }

    public var name: String
    public var role: Role
    /// Only for `unsure`.
    public var candidates: [Candidate]
    /// The user's answer (`ActionSource.chooseOwner`); `nil` until there is one.
    public var chosenCandidateID: String?
    /// `false` with `unsure`: the card asks about its people another way (a ticket with nobody on it asks whose it is,
    /// in its person field), so nobody is asked who said the words. Added 2026-12-26.
    public var isAsked: Bool

    /// The card still waits to hear who said the words.
    public var awaitsChoice: Bool { role == .unsure && isAsked && chosenCandidateID == nil }

    public init(
        name: String, role: Role, candidates: [Candidate] = [], chosenCandidateID: String? = nil, isAsked: Bool = true
    ) {
        self.name = name
        self.role = role
        self.candidates = candidates
        self.chosenCandidateID = chosenCandidateID
        self.isAsked = isAsked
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

/// One thing a card asks the user that its fields alone do not say (`ActionItem.questions`), so a screen can say why
/// the card needs them. It decides nothing: what may be sent is the source's to decide.
public struct ActionQuestion: Sendable, Equatable {
    /// An open set: a screen says of a kind it does not know only that the card asks something.
    public struct Kind: RawRepresentable, Hashable, Sendable {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        /// The promise has a condition and no withdrawal was reported: it may not hold. Answered by
        /// `ActionSource.confirmPromise` only, as `withdrawnPromise`, which wins where both apply.
        public static let unconfirmedCondition = Kind(rawValue: "unconfirmedCondition")
        /// The title in `field` is the quote, because the writer's title had a number nobody said. Answered by changing
        /// the text, or by sending it back as it is (`ActionSource.edit` with the field's value).
        public static let titleFromQuote = Kind(rawValue: "titleFromQuote")
        /// The text of `field` has numbers nobody said, `names`. Answered by changing the text, or by sending it back as
        /// it is (`ActionSource.edit` with the field's value).
        public static let uncheckedNumber = Kind(rawValue: "uncheckedNumber")
        /// The text of `field` still has a name its speaker no longer has; `names` are the words as the text has them.
        /// Answered by changing the text, or by sending it back as it is (`ActionSource.edit` with the field's value).
        public static let outdatedName = Kind(rawValue: "outdatedName")
        /// The card was written by a model on this Mac, which misses more than the one the cards are measured with: the
        /// user checks it first. Answered by `ActionSource.confirmChecked` only, as the two kinds below.
        public static let modelOnThisMac = Kind(rawValue: "modelOnThisMac")
        /// The same for a model on the user's own server.
        public static let modelOnServer = Kind(rawValue: "modelOnServer")
        /// The same for a card that does not say which model wrote it.
        public static let modelNotRecorded = Kind(rawValue: "modelNotRecorded")
        /// A mail whose earlier try got no answer may already be sent: nothing of the card goes until the user says it
        /// is not in the Sent folder. Answered by `ActionSource.confirmNotSent` only.
        public static let unconfirmedSend = Kind(rawValue: "unconfirmedSend")
        /// A tracker issue whose earlier try got no answer may be there: another try only looks for it, and no other
        /// one is made until the user says it is not there. Nothing waits for this answer, so the card can be tried
        /// again meanwhile. Answered by `ActionSource.confirmNotSent` only.
        public static let unconfirmedIssue = Kind(rawValue: "unconfirmedIssue")
        /// The card was made of mentions whose lists of people differ, so these may be two things with one card and one
        /// text; `names` has everybody they name. Answered by `ActionSource.confirmMergedPeople` only: no other
        /// confirmation and no change of the card answers it. Added 2026-12-29.
        public static let maybeTwoMatters = Kind(rawValue: "maybeTwoMatters")
        /// The promise may have been taken back. Answered by `ActionSource.confirmPromise` only.
        public static let withdrawnPromise = Kind(rawValue: "withdrawnPromise")
        /// A mail or message is to carry a file, which Lintel adds none of; `names` has the file's name when it was
        /// said. Answered by `ActionSource.confirmNeededFile`.
        public static let missingFile = Kind(rawValue: "missingFile")
        /// The card's text says a file is attached or an action done. Answered by another text.
        public static let textClaim = Kind(rawValue: "textClaim")
        /// Whose task it is. Without `field`: answered by `ActionSource.chooseOwner` with a candidate's id. With
        /// `field`: answered by an edit of that field, also one that leaves it empty; `candidates` are then only
        /// suggestions, none picked beforehand: the meeting's people, first who said the quote, then whom it names. A
        /// pick is an edit with `ActionPerson(name: candidate.name, speakerID: candidate.id)`; a name two people have is
        /// one candidate, whose id is no speaker's.
        public static let owner = Kind(rawValue: "owner")
        /// A guest or a recipient was named and the card could not take them (a team, a name nobody said). Answered
        /// by an edit of `field`. With `names`: the speaker those people of `field` were taken from is gone, or, with
        /// `isSuggestion`, those people are only suggested.
        public static let unconfirmedPerson = Kind(rawValue: "unconfirmedPerson")
        /// An event has nobody on its guest list and the user has not said that it has nobody: who is it with?
        /// `field` is the guests'. Answered by an edit of `field` that adds somebody, or by
        /// `ActionSource.answerNoGuests`. `leftOut`: who was named and could not be taken. Added 2026-12-26.
        public static let emptyGuestList = Kind(rawValue: "emptyGuestList")
        /// A day, or words for one, were said or given and none is borne out. `field` is the day's; a value in it is
        /// only a suggestion. Answered by an edit of `field`, with the same value to take it, or an empty one for no
        /// day.
        public static let unconfirmedDate = Kind(rawValue: "unconfirmedDate")
        /// A person of a mail or an invitation has no address, so nothing would reach them; `names` says who.
        /// Answered by an edit of `field`. Not asked for a mail that only opens as a draft on this Mac: a screen reads
        /// who has no address from the field's people (`ActionPerson.address`).
        public static let missingAddress = Kind(rawValue: "missingAddress")
        /// Which of the people with this name is meant.
        public static let whichPerson = Kind(rawValue: "whichPerson")
        /// Lintel took the speaker to be somebody and nobody said so.
        public static let assumedSpeaker = Kind(rawValue: "assumedSpeaker")
    }

    public var kind: Kind
    /// The field the question is about, `nil` for the card as a whole.
    public var field: ActionFieldID?
    /// Words of the meeting the sentence of the screen names (a file, people). Shown verbatim and never logged.
    public var names: [String]
    /// The answers to pick from, where the question has them.
    public var candidates: [ActionSpeaker.Candidate]
    /// The words the question is about (a taken back promise, a condition), where they are known. Added 2026-12-25.
    public var said: ActionSaid?
    /// With `unconfirmedPerson`: the people left off the field, where their names are known. Added 2026-12-25.
    public var leftOut: [String]
    /// With `unconfirmedPerson` or `owner`: `names` are people already in `field` whom Lintel only suggests, so the
    /// same value sent back confirms them. With `unconfirmedDate`: the hour in `field` is Lintel's suggestion too.
    /// Added 2026-12-25.
    public var isSuggestion: Bool
    /// With `owner` and `field`: the first so many `candidates` are whom Lintel suggests, none of them in the field;
    /// `names` are theirs. Two are suggested as equals. Added 2026-12-26.
    public var suggestedCandidates: Int
    /// With `owner` and `field`: the card may go with nobody there, and an empty edit of the field answers so. Added
    /// 2026-12-27.
    public var mayBeNobody: Bool
    /// With `maybeTwoMatters`: the quote the card shows names somebody of `names` who is not in the field of its
    /// people. `false` also where that is not known. Added 2026-12-31.
    public var quoteNamesSomebodyElse: Bool
    /// With `maybeTwoMatters`: every name in the quote the card shows is of somebody in the field of its people, of
    /// the user or of who speaks. `false` also where that is not known. Added 2026-12-31.
    public var quoteNamesNobodyElse: Bool

    public init(
        kind: Kind, field: ActionFieldID? = nil, names: [String] = [], candidates: [ActionSpeaker.Candidate] = [],
        said: ActionSaid? = nil, leftOut: [String] = [], isSuggestion: Bool = false, suggestedCandidates: Int = 0,
        mayBeNobody: Bool = false, quoteNamesSomebodyElse: Bool = false, quoteNamesNobodyElse: Bool = false
    ) {
        self.kind = kind
        self.field = field
        self.names = names
        self.candidates = candidates
        self.said = said
        self.leftOut = leftOut
        self.isSuggestion = isSuggestion
        self.suggestedCandidates = suggestedCandidates
        self.mayBeNobody = mayBeNobody
        self.quoteNamesSomebodyElse = quoteNamesSomebodyElse
        self.quoteNamesNobodyElse = quoteNamesNobodyElse
    }
}

/// Words of the meeting and who said them. Shown verbatim and never logged.
public struct ActionSaid: Sendable, Equatable {
    /// The speaker's name as it is now; `nil` when nobody knows who said it.
    public var speaker: String?
    /// The speaker is the user.
    public var isSelf: Bool
    public var quote: ActionQuote

    public init(speaker: String?, isSelf: Bool = false, quote: ActionQuote) {
        self.speaker = speaker
        self.isSelf = isSelf
        self.quote = quote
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
    /// The day of the promise where the card has no field for one (a mail), only one the source is sure of. The card
    /// says it beside the form; it is nothing that is sent.
    public var spokenDay: ActionDate? = nil
    /// A call of this card ended without an answer at some time, so it may have gone through. It stays through later
    /// tries, a failure that is certain, dismiss and restore: the card keeps its warning (spec C12).
    public var unconfirmedEarlierTry = false
    /// Why the card needs the user, beyond what its fields show; empty when it asks nothing, and on a card that is
    /// past asking (under way, done, dismissed). In the order a screen offers them: a source may refuse an answer to a
    /// later one while an earlier one is open.
    public var questions: [ActionQuestion] = []
    /// `ConnectionStatusSummary.needsSystemSettings` of the card's app, on a `notConnected` card: the screen offers
    /// System Settings, not "Connect". Added with LIN-59.
    public var needsSystemSettings = false
    /// "Open <App>" outside a receipt, which has its own link; `nil` when the app has no address, and then the screen
    /// offers no such button. Added with LIN-59.
    public var appLink: ActionLink?
    /// One sentence about the card that is no question: the account it goes with changed since it was shown or
    /// approved, so it waits for a new approval. Added with LIN-59.
    public var notice: LocalizedStringResource?
    /// What a finished card created can be removed: a screen offers Undo (`ActionSource.undo`) only when this says
    /// so. `false` by default, and never for a mail or a draft. Added with LIN-59.
    public var canUndo = false
    /// The user said this event has nobody to invite (`ActionSource.answerNoGuests`): a screen shows that answer in
    /// the guests' field, with a way to take it back. Added 2026-12-26.
    public var hasNoGuestsAnswer = false
    /// For an event of an app that invites nobody and writes no guests: the names it writes into the description at the
    /// approval, or wrote on a finished card. The card says so before the click. `nil` when it writes none. Set by the
    /// source; never a field of the card.
    public var guestsInDescription: ActionGuestsInDescription?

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

/// The guests named in the description of an event.
public struct ActionGuestsInDescription: Sendable, Equatable {
    /// The line as it is written ("Guests: Ola and Marek"), and as a card shows it.
    public var line: String
    /// The same names without the word before them.
    public var names: String
    /// `false` when somebody on the card is not named (known only by an address, by a phone number or as "Speaker 2").
    public var isEveryone: Bool

    public init(line: String, names: String, isEveryone: Bool) {
        self.line = line
        self.names = names
        self.isEveryone = isEveryone
    }
}

// MARK: - One click

extension ActionItem {
    /// The one field whose proposal a single click may confirm and approve (`ActionSource.approve(_:confirming:)`),
    /// or `nil`. The card waits for one thing only, a day, a time or a person that already stands in that field, and
    /// every required field has a value. A day with no hour on an event, a person with no address or with several
    /// people, somebody who was left out and every other question have no such click.
    public var oneClickField: ActionField? {
        guard state == .needsYou, questions.count == 1, let question = questions.first,
            let field = fields.first(where: { $0.id == question.field }), field.isEditable,
            fields.allSatisfy({ !$0.isRequired || !$0.value.isBlank })
        else { return nil }
        switch question.kind {
        case .unconfirmedDate:
            return switch (field.type, field.value) {
            case (.date, .date(.day)), (.dateTime, .date(.dateTime)), (.timeRange, .timeRange): field
            default: nil
            }
        case .unconfirmedPerson:
            // With no name the question is about somebody who is not on the card.
            guard !question.names.isEmpty, question.leftOut.isEmpty, case .people(let people) = field.value,
                people.count == 1, let address = people[0].address, !address.allSatisfy(\.isWhitespace)
            else { return nil }
            return field
        default:
            return nil
        }
    }
}

extension ActionValue {
    fileprivate var isBlank: Bool {
        switch self {
        case .empty, .unsupported: true
        case .text(let text), .longText(let text): text.allSatisfy(\.isWhitespace)
        case .people(let people): people.isEmpty
        case .choices(let choices): choices.isEmpty
        case .textList(let list): list.isEmpty
        case .date, .timeRange, .choice, .number, .toggle: false
        }
    }
}

// MARK: - Source

/// The actions a plugin found, read and changed by the Notes section. The plugin keeps the data and runs the holds.
///
/// Rules:
///
/// - No action is run or handed over before `approve`, `sendToAutomation`, `openAsDraft` or `copyText`, each called
///   only from a click; the last two hand the text to the user's own mail app or clipboard and send nothing.
/// - A method that throws changed nothing (`undo` alone still gives the card a new revision, see there). The error
///   is the source's own: the UI shows that nothing happened, never the error's text.
/// - A click (`approve`, `openAsDraft`) holds only until the next decision: whatever the user or the Mac does after
///   it voids it (`approve`). A screen may still show the card as it was; its click then answers the card's state.
/// - Every change of an action or of a detection status is announced on `changes()`.
/// - An action found running after a quit becomes `unknownOutcome`; it is never run again by itself.
public protocol ActionSource: Sendable {
    var pluginID: PluginID { get }
    /// The assistant that finds actions now ("This Mac", "Claude"), for the Connected apps footer.
    var detectorName: String { get }
    /// Whether Lintel looks for actions in new meetings now. When it does not, an empty inbox means nobody looked, so
    /// a screen never says that everything is checked. The actions found before stay available. The default is `true`.
    var looksForActions: Bool { get }
    /// Whether the next meeting that ends is looked at by itself, so that a screen may promise its actions: somebody
    /// who can look is chosen and nothing holds the search back. In doubt `false`. Only words hang on it; the rows
    /// and counts of the actions follow `looksForActions`. The default is `looksForActions`.
    func findsActionsOfNewMeetings() async -> Bool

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
    /// A click holds only until the next decision. An Undo, a Dismiss or a Restore, a move to Recently deleted and
    /// back, and every change of the card give it a new revision, also when it looks as before, so a screen redraws
    /// from `changes()` after `undo` and does not keep the revision it had. Undo, the source being switched off or
    /// quit, and the Mac going to sleep also void clicks whose call has not returned yet. Of two clicks that wait on
    /// one card the later one counts. A card that asks something starts nothing, whatever its revision.
    ///
    /// The source cannot see a change that is still on its way to it. So a screen keeps every way to this call inactive
    /// (the button, its key, the VoiceOver action, and the same for `openAsDraft`) while a change of the card waits to
    /// be saved or failed to save: the click would send the card as it was before that change.
    ///
    /// `shownAccountID` is the account the card showed at the click (`ActionAccount.id`), `nil` for a card that shows
    /// none. The source sends from this one and never reads "last used" again. If the shown account is no longer
    /// connected, the source answers with the card's normal failure, never another account. A card that shows none
    /// goes with the account its app was connected with when the card was read, in `ActionDraft.account`: connect
    /// another one and the card has a new revision, and the app refuses a draft made for the former one.
    func approve(_ key: ActionKey, revision: String, shownAccountID: String?) async throws -> ActionState
    /// Cancels a hold: nothing is sent. For a finished card it removes what that card created, and only where the app
    /// offers that (`ActionConnectors.revert`); it never removes anything else, and a calendar event is never
    /// removed. Throws when there is nothing it can undo. The call counts as a decision even then: nothing of the
    /// action changes, but it has a new revision, announced on `changes()`.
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
    /// The user says a card that needs a file may go although Lintel adds none (`ActionQuestion.Kind.missingFile`);
    /// what else it asks stays. Throws for a card with no such question. Answers the card as it is now.
    @discardableResult
    func confirmNeededFile(_ key: ActionKey) async throws -> ActionItem
    /// The user says they checked a card that a model other than Claude wrote (`ActionQuestion.Kind.modelOnThisMac`,
    /// `modelOnServer`, `modelNotRecorded`). It answers that question and no other; returns the card as it is now.
    @discardableResult
    func confirmChecked(_ key: ActionKey) async throws -> ActionItem
    /// The answer to `ActionQuestion.Kind.emptyGuestList`: the event has nobody to invite (`true`), or takes that
    /// answer back (`false`), and then the card asks again. It sends nothing. Answers the card as it is now. Added
    /// 2026-12-26.
    @discardableResult
    func answerNoGuests(_ key: ActionKey, _ isNone: Bool) async throws -> ActionItem
    /// The user looked for what a try that got no answer may have sent or made, and it is not there
    /// (`unconfirmedSend`, `unconfirmedIssue`). It answers that only and sends nothing; the card then goes by the
    /// ordinary approval. The default throws `unsupported`.
    @discardableResult
    func confirmNotSent(_ key: ActionKey) async throws -> ActionItem
    /// The user checked a card that may be two things (`ActionQuestion.Kind.maybeTwoMatters`). It answers that question
    /// only, opens and sends nothing; returns the card as it is now. Added 2026-12-29. The default throws
    /// `unsupported`.
    @discardableResult
    func confirmMergedPeople(_ key: ActionKey) async throws -> ActionItem
    /// Hands the email to the mail app; the action is then done, and the answer is the state it is in then. The stale
    /// rule of `approve` holds: a click on a card the action has moved on from (two windows can show the same
    /// action) hands nothing to the mail app and marks nothing done, and the answer is the state the action is in. The
    /// call is a click like `approve`'s, in the same order, and a card that asks something is not handed over: the
    /// answer is `needsYou`.
    /// `shownAccountID` is the account the card showed at the click, as in `approve`, with one difference: the draft
    /// goes to the mail app of the Mac and needs no connected account, so a missing account does not stop it.
    /// A finished event whose summary has a `draftButton` also takes this call: it opens the invitation draft that is
    /// missing, adds no second event, and the card stays done.
    func openAsDraft(_ key: ActionKey, revision: String, shownAccountID: String?) async throws -> ActionState
    /// `approve` of a card whose only question is `field`, a day, a time or a person with one address that the card
    /// shows as a proposal (`ActionOneClick.field`): the one click says the value shown is right and approves it. Both
    /// happen together or not at all: a card that changed since `revision`, or that asks anything else, keeps its
    /// question, stores nothing and starts nothing, and the answer is the state it is in. A click like `approve`'s in
    /// every other way. The default throws `unsupported`.
    func approve(_ key: ActionKey, confirming field: ActionFieldID, revision: String, shownAccountID: String?)
        async throws -> ActionState
    /// The same for a card whose way out is `openAsDraft`.
    func openAsDraft(_ key: ActionKey, confirming field: ActionFieldID, revision: String, shownAccountID: String?)
        async throws -> ActionState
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

    /// Who would look for the actions of a meeting that waits for the user to ask: an assistant chosen outside this
    /// meeting's time does not take it by itself. `nil` for every other meeting. The default is `nil`.
    func searchOffer(for note: NoteKey) async -> ActionAssistant?
    /// The user's click on that offer: looks for the actions of this one meeting, with the assistant the button named.
    /// Throws when that one is not chosen any more or the meeting does not wait.
    func findActions(for note: NoteKey, with assistant: ActionAssistant) async throws

    /// The assistant that wrote this meeting's notes and may look for its actions only after the user says so: the
    /// choice for the notes covers the notes only. The tab asks once; `nil` for every other meeting. The default is
    /// `nil`.
    func consentOffer(for note: NoteKey) async -> ActionAssistant?
    /// The user's yes to that question: the consent for this meeting and every later one, and the search of this one.
    /// Throws, and stores nothing, when the question is not the meeting's any more; throws
    /// `ActionAssistantProblem` when the assistant cannot be used.
    func allowActions(for note: NoteKey, with assistant: ActionAssistant) async throws

    /// The assistant the user can choose for actions right here, on a meeting that waits while nothing was chosen for
    /// them yet. The tab shows the choice with what is sent; `nil` for every other meeting. The default is `nil`.
    func choiceOffer(for note: NoteKey) async -> ActionAssistant?
    /// Set while the assistant of `choiceOffer` is the only one there is to choose, so that the choice says so;
    /// `nil` while the user has other ways too, and the default.
    func onlyAssistant(for note: NoteKey) async -> ActionOnlyAssistant?
    /// The user's choice of that assistant, after they were shown what is sent: it is checked first, then stored for
    /// this meeting and every later one, and this meeting's actions are looked for. Throws, and stores nothing, when
    /// the choice is not the meeting's any more; throws `ActionAssistantProblem` when the assistant cannot be used.
    func chooseAssistant(_ assistant: ActionAssistant, for note: NoteKey) async throws
    /// "Not now" on that choice: Lintel does not ask again.
    func declineAssistantChoice(for note: NoteKey) async
    /// The same "Not now", stored before this returns: a screen calls it at the click, so that nothing chosen or sent
    /// after the click gets ahead of it. The returned task ends when the rest has heard of it. `nil`, the default, where
    /// the source cannot store at once: the screen calls `declineAssistantChoice` then.
    @MainActor func declineAssistantChoiceAtOnce(for note: NoteKey) -> Task<Void, Never>?
    /// The model on this Mac as a way the meeting's tab offers beside `choiceOffer`, and its download while it runs;
    /// `nil` where it is no way, and the default. Reading it downloads and stores nothing.
    func modelChoice(for note: NoteKey) async -> ActionModelChoice?
    /// The user's click on "Download" there: the only click that downloads. Nothing when it is not offered any more.
    func downloadModel(for note: NoteKey) async
    /// Stops that download.
    func cancelModelDownload() async
    /// The user's choice of the downloaded model. Nothing when it is not offered any more.
    func useModel(for note: NoteKey) async
    /// The model on this Mac looked for this meeting's actions.
    func searchedByTheModelOnThisMac(_ note: NoteKey) async -> Bool
    /// Why the meeting's search could not start or failed, when the assistant could not be used; `nil` otherwise and
    /// after a restart. The default is `nil`.
    func assistantProblem(for note: NoteKey) async -> ActionAssistantProblem?
    /// The first search of the meeting's actions began and Lintel closed, or the plugin went off, before it ended:
    /// `detectionStatus` says `none`, and `retryDetection` looks again. Nothing looks again by itself.
    func searchWasInterrupted(for note: NoteKey) -> Bool
    /// The assistant that looks for the actions of each new meeting because the user chose it for the notes, while that
    /// was never said to them and until they close it: a screen shows this as information, with no question. `nil` when
    /// there is nothing to tell, and the default. A change of it is signalled through `changes()`.
    func searchNotice() async -> ActionAssistant?
    /// That information is on screen, in a window that is shown. Until a screen says so, the source sends nothing for
    /// this choice.
    func searchNoticeWasShown() async
    /// The user closed the information: it does not come back.
    func dismissSearchNotice() async
    /// The search of a meeting that was never looked at (`detectionStatus` says `none`), or that waits
    /// (`needsWriter`) while the model on this Mac is chosen and does not take it by itself, while its notes are
    /// current and somebody chosen can look: its tab offers the click. `nil` for every other meeting, and the default.
    /// Reading it sends and stores nothing.
    func firstSearch(for note: NoteKey) async -> ActionFirstSearch?
    /// The user's click on that offer: looks once, with the one it named (`nil`: this Mac). Throws when that is not
    /// offered any more; throws `ActionAssistantProblem` when the assistant cannot be used.
    func findFirstActions(for note: NoteKey, with assistant: ActionAssistant?) async throws

    /// Why the meeting's search waits for the user's click (`searchOffer`, `firstSearch`), where the meeting's age is
    /// the reason. `nil` for every other meeting, and the default.
    func searchWait(for note: NoteKey) async -> ActionSearchWait?
}

extension ActionSource {
    public var looksForActions: Bool { true }
    public func findsActionsOfNewMeetings() async -> Bool { looksForActions }

    /// A source that never asks about a promise has none to confirm.
    @discardableResult
    public func confirmPromise(_ key: ActionKey) async throws -> ActionItem { throw ActionFailure.unsupported }
    public func confirmNeededFile(_ key: ActionKey) async throws -> ActionItem { throw ActionFailure.unsupported }
    public func approve(
        _ key: ActionKey, confirming field: ActionFieldID, revision: String, shownAccountID: String?
    ) async throws -> ActionState { throw ActionFailure.unsupported }
    public func openAsDraft(
        _ key: ActionKey, confirming field: ActionFieldID, revision: String, shownAccountID: String?
    ) async throws -> ActionState { throw ActionFailure.unsupported }
    public func confirmChecked(_ key: ActionKey) async throws -> ActionItem { throw ActionFailure.unsupported }
    public func answerNoGuests(_ key: ActionKey, _ isNone: Bool) async throws -> ActionItem {
        throw ActionFailure.unsupported
    }
    public func confirmNotSent(_ key: ActionKey) async throws -> ActionItem { throw ActionFailure.unsupported }
    public func confirmMergedPeople(_ key: ActionKey) async throws -> ActionItem { throw ActionFailure.unsupported }
    public func searchOffer(for note: NoteKey) async -> ActionAssistant? { nil }
    public func findActions(for note: NoteKey, with assistant: ActionAssistant) async throws {
        throw ActionFailure.unsupported
    }
    public func consentOffer(for note: NoteKey) async -> ActionAssistant? { nil }
    public func allowActions(for note: NoteKey, with assistant: ActionAssistant) async throws {
        throw ActionFailure.unsupported
    }
    public func choiceOffer(for note: NoteKey) async -> ActionAssistant? { nil }
    public func onlyAssistant(for note: NoteKey) async -> ActionOnlyAssistant? { nil }
    public func chooseAssistant(_ assistant: ActionAssistant, for note: NoteKey) async throws {
        throw ActionFailure.unsupported
    }
    public func declineAssistantChoice(for note: NoteKey) async {}
    @MainActor public func declineAssistantChoiceAtOnce(for note: NoteKey) -> Task<Void, Never>? { nil }
    public func modelChoice(for note: NoteKey) async -> ActionModelChoice? { nil }
    public func downloadModel(for note: NoteKey) async {}
    public func cancelModelDownload() async {}
    public func useModel(for note: NoteKey) async {}
    public func searchedByTheModelOnThisMac(_ note: NoteKey) async -> Bool { false }
    public func assistantProblem(for note: NoteKey) async -> ActionAssistantProblem? { nil }
    public func searchWasInterrupted(for note: NoteKey) -> Bool { false }
    public func searchNotice() async -> ActionAssistant? { nil }
    public func searchNoticeWasShown() async {}
    public func dismissSearchNotice() async {}
    public func searchWait(for note: NoteKey) async -> ActionSearchWait? { nil }
    public func firstSearch(for note: NoteKey) async -> ActionFirstSearch? { nil }
    public func findFirstActions(for note: NoteKey, with assistant: ActionAssistant?) async throws {
        throw ActionFailure.unsupported
    }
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

extension Sequence where Element == ActionTarget {
    /// Whether an app here takes a task. A screen speaks of tickets only then (LIN-124).
    public var takesTasks: Bool { contains { $0.content == .native(.task) } }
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
    /// A line the app adds at the end of the description of what it makes, as the card announced it
    /// (`ActionItem.guestsInDescription`). It is no value of a field, and a draft opened in the mail app has none of it.
    public var descriptionLine: String?

    public init(
        kind: ActionKind,
        connectorID: ConnectorID,
        target: Target,
        values: [FieldValue],
        account: ActionAccount? = nil,
        descriptionLine: String? = nil
    ) {
        self.descriptionLine = descriptionLine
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
    /// The address of the account it was made with (`ActionAccount.address`), which `revert` is then held to. `nil`
    /// for an app without accounts. A host that leaves it `nil` gets the draft's. Added with LIN-59.
    public var account: String?
    /// The thing is the one an earlier try made, with what the card held then: a change made to the card since may not
    /// be in it. Added with LIN-61.
    public var holdsEarlierContent: Bool
    /// `ActionDraft.descriptionLine` was written into what was made.
    public var wroteDescriptionLine: Bool

    public init(
        remoteID: String? = nil, link: URL? = nil, completedAt: Date, invitationMissing: Bool = false,
        account: String? = nil, holdsEarlierContent: Bool = false, wroteDescriptionLine: Bool = false
    ) {
        self.wroteDescriptionLine = wroteDescriptionLine
        self.holdsEarlierContent = holdsEarlierContent
        self.account = account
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

    /// The card's own id, the same at every try of it, also after the user changed it and after a restart, and never
    /// that of another card: what a connector can know an earlier try by, whatever the card says now. It is not sent to
    /// the app. `nil` for a call that is not a card's approval. Added with LIN-59.
    public var actionID: String?

    /// `true` only when a try of this card got no answer and the user has since said that what it was to make is not
    /// there (`ActionSource.confirmNotSent`); the default is `false`. A connector that makes nothing after such a try
    /// without this answer (Jira) may then make it. It is not sent to the app. Added with LIN-126.
    public var notThereConfirmed: Bool

    /// Without a receiver nothing is stored, so the answer is `false`; and nothing may be turned on.
    public init(
        reached: @escaping @Sendable (ActionCheckpoint) async -> Bool = { _ in false },
        mayEnable: Bool = false, actionID: String? = nil, notThereConfirmed: Bool = false
    ) {
        self.reached = reached
        self.mayEnable = mayEnable
        self.actionID = actionID
        self.notThereConfirmed = notThereConfirmed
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
    /// macOS refused Lintel the access the app needs: only System Settings changes that, no "Connect". Added with
    /// LIN-59.
    public var needsSystemSettings: Bool
    /// Where "Open <App>" leads; `nil` when the app has no such address. Added with LIN-59.
    public var appURL: URL?
    /// The app's sentence of how a card goes there (`ActionItem.viaLine`); `nil` when nobody knows the connector.
    /// Added 2026-12-25.
    public var sentNote: LocalizedStringResource?
    /// The same for the user's own task, where the app writes no person for them; `nil` for any other app.
    public var ownTaskNote: LocalizedStringResource?

    public init(
        state: State, appName: String? = nil, account: ActionAccount? = nil, needsSystemSettings: Bool = false,
        appURL: URL? = nil
    ) {
        self.state = state
        self.appName = appName
        self.account = account
        self.needsSystemSettings = needsSystemSettings
        self.appURL = appURL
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
    /// `revert` for a thing made with an account (`ActionReceipt.account`): with another account connected, or none,
    /// nothing is removed and the answer is `notConnected` (`signInExpired` for one that ran out). A `nil` account
    /// asks nothing of the connection. The default forwards to `revert(kind:connector:remoteID:)`.
    func revert(
        kind: ActionKind, connector: ConnectorID, remoteID: String, account: String?
    ) async throws(ActionFailure)
    /// `revert` for the Undo of a finished card, saying apart that the thing was left alone because it changed since
    /// it was made. The default forwards to `revert(kind:connector:remoteID:account:)`, which cannot say that.
    func removeUnlessChanged(
        kind: ActionKind, connector: ConnectorID, remoteID: String, account: String?
    ) async -> ActionRemoval
    /// "Erase Data" of the plugin that holds the cards: forgets what is written down about the things Lintel made in
    /// the apps, so none of them can be removed from Lintel afterwards. Connections, sign-ins and picks stay. The
    /// default does nothing.
    func eraseCreatedRecords() async throws
}

/// What became of an Undo of a finished card (`ActionConnectors.removeUnlessChanged`). A closed set.
public enum ActionRemoval: Sendable, Equatable {
    case removed
    /// Somebody did something with it since it was made (a comment, an edit, a guest), so nothing was removed.
    case changedSince
    case failed(ActionFailure)
}

/// What `ActionSource.undo` throws when the thing was left in its app because it changed since it was made: the card
/// stays finished, and the screen says that it can be removed in the app itself.
public struct ActionChangedSinceMade: Error, Sendable, Equatable {
    public init() {}
}

extension ActionConnectors {
    public func revert(
        kind: ActionKind, connector: ConnectorID, remoteID: String, account: String?
    ) async throws(ActionFailure) {
        try await revert(kind: kind, connector: connector, remoteID: remoteID)
    }

    public func removeUnlessChanged(
        kind: ActionKind, connector: ConnectorID, remoteID: String, account: String?
    ) async -> ActionRemoval {
        do throws(ActionFailure) {
            try await revert(kind: kind, connector: connector, remoteID: remoteID, account: account)
            return .removed
        } catch {
            return .failed(error)
        }
    }

    public func eraseCreatedRecords() async throws {}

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
