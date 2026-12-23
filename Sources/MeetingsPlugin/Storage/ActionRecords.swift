import Foundation
import LintelKit

// The rows of `meeting_action` as `MeetingsStore+Actions` reads and writes them, and the JSON of its `*_json`
// columns. That JSON is a persisted format of its own, not the shape of the `LintelKit` types (most of them are not
// `Codable`): additive only, and a row whose fields this build cannot read is left out, never drawn half filled.

/// `meeting.actions_status`.
enum ActionsStatus: String, Sendable, CaseIterable {
    case none
    case needsWriter
    case running
    case ok
    case empty
    case failed
}

/// Why the store refused an operation on a card (`MeetingsStore+Actions`), as opposed to a stale one that changes
/// nothing and gets `false`.
enum ActionStoreError: Error, Equatable {
    /// A detected action's speaker or quoted sentence belongs to another meeting (or to none): the whole detection
    /// result is refused, so no card can point at another meeting's text.
    case evidenceNotOfMeeting
    /// "Open as Draft" hands a card to the mail app; only a mail action can be finished that way.
    case notMail
    /// Undo from `done` deletes the event through EventKit; only an event this app created locally with no invited
    /// guests carries that proof in its receipt.
    case notALocalEvent
    /// An account id cannot hold a NUL.
    case accountWithNUL
    /// A finished card cannot both have gone to a webhook and be an event this app created locally.
    case contradictoryReceipt
}

/// How a detection that did not store a result ends (`MeetingsStore.settleDetection`).
enum DetectionSettlement: Sendable {
    case needsWriter
    case failed
    /// Cancelled: the meeting may be queued again.
    case none

    var status: ActionsStatus {
        switch self {
        case .needsWriter: .needsWriter
        case .failed: .failed
        case .none: .none
        }
    }
}

/// `meeting_action.state`. "Not connected" and "sign-in expired" are no states of their own here: the row is
/// `failed` with that failure, and the source maps it to the card's state.
enum StoredActionState: String, Sendable, CaseIterable {
    case ready
    case needsYou
    case holding
    case running
    case done
    case dismissed
    case failed
    case unknownOutcome
}

/// The two states the source chooses between for a card nothing has happened to yet.
enum ActionReadiness: Sendable {
    case ready
    case needsYou

    var state: StoredActionState { self == .ready ? .ready : .needsYou }
}

/// What a new action is made of, detected or made by the user.
struct NewActionContent: Equatable, Sendable {
    var kind: ActionKind
    var connector: ConnectorID
    var title: String
    var fields: [StoredActionField]
    var toolName: String?
    var schemaFingerprint: String?
    var flags = ActionFlags()
    var readiness = ActionReadiness.ready
}

/// The sentence a detected action came from and who said it.
struct ActionEvidence: Equatable, Sendable {
    var quote: String
    var segmentID: Int64?
    var speakerID: Int64?
    /// The name the card shows for the speaker when there is no speaker row to read it from: an unsure speaker
    /// without a `speakerID`, or one whose row is deleted later.
    var speakerName: String
    var speakerRole: ActionSpeaker.Role
}

/// One result of detection.
struct DetectedAction: Equatable, Sendable {
    var content: NewActionContent
    var evidence: ActionEvidence
    var taskRef: ActionTaskRef?
}

/// One action as the store holds it.
struct StoredAction: Equatable, Sendable {
    var id: Int64
    /// The id of the action's `ActionKey`.
    var uuid: String
    var meetingID: Int64
    var meetingUUID: String
    var meetingTitle: String?
    var meetingStartedAt: Date
    var ordinal: Int
    var kind: ActionKind
    var connector: ConnectorID
    var toolName: String?
    var schemaFingerprint: String?
    var origin: ActionOrigin
    var state: StoredActionState
    /// `nil` also for a code this build does not know, and always for a `running` or `done` card.
    var failure: ActionFailure?
    var title: String
    /// `nil` only for a manual card, like `speakerRole`.
    var quote: String?
    var quoteSegmentID: Int64?
    /// Where the quoted sentence is now; `nil` when the transcript no longer has it.
    var quoteStartMs: Int?
    /// The track the quoted sentence was heard on; `nil` like `quoteStartMs`.
    var quoteChannel: AudioChannel?
    /// The speaker the quoted segment names now; `nil` when the transcript no longer has it. An unsure card stores no
    /// `speakerID`, so the question "Who will do it?" takes the one who said it first from here.
    var quoteSpeakerID: Int64?
    var speakerID: Int64?
    /// The speaker's name now. Without a speaker row it is who the transcript gives the quoted sentence to, or else
    /// the name at detection; `nil` for a manual card.
    var speakerName: String?
    var speakerRole: ActionSpeaker.Role?
    /// The answer to "Who will do it?": a speaker id, or `self`.
    var chosenOwner: String?
    var taskRef: ActionTaskRef?
    /// The fields as detected and guarded.
    var proposed: [StoredActionField]
    var edits: ActionEdits
    var flags: ActionFlags
    var receipt: StoredActionReceipt?
    var holdUntil: Date?
    var startedAt: Date?
    var decidedAt: Date?
    var doneAt: Date?
    var createdAt: Date

    /// The card's "Edited" mark: the user changed a field. The account picked on it is kept in `edits` too and is no
    /// change to the content.
    var isEdited: Bool { !edits.values.isEmpty }

    /// The fields of the card: the proposed ones with the user's edits over them.
    var fields: [StoredActionField] {
        proposed.map { field in
            guard let edit = edits.values.first(where: { $0.id == field.id }) else { return field }
            var edited = field
            edited.value = edit.value
            return edited
        }
    }
}

// MARK: - JSON columns

/// A `*_json` value with its own version number; a version this build does not know is not read.
protocol VersionedActionJSON: Codable {
    var v: Int { get }
}

enum ActionJSON {
    static let version = 1

    static func encode<Value: Encodable>(_ value: Value) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    static func decode<Value: VersionedActionJSON>(_ type: Value.Type, from json: String) -> Value? {
        guard let value = try? JSONDecoder().decode(type, from: Data(json.utf8)), value.v == version else {
            return nil
        }
        return value
    }
}

/// `proposed_json`: the fields as detected, and nothing about the meeting. The speaker's name at detection lives in
/// `meeting_action.speaker_name`, never here, so what a connector reads is only the proposal.
struct ProposedActionFields: VersionedActionJSON, Equatable {
    var v = ActionJSON.version
    var fields: [StoredActionField]
}

/// `edited_json`: the fields the user changed on the card and the account picked on it. `NULL` when neither was;
/// only the fields make a card "Edited" (`StoredAction.isEdited`). An edit patches the stored text, so this type
/// reads it and writes only one entry at a time.
struct ActionEdits: VersionedActionJSON, Equatable, Sendable {
    struct Value: Codable, Equatable, Sendable {
        var id: ActionFieldID
        var value: ActionValue

        init(id: ActionFieldID, value: ActionValue) {
            self.id = id
            self.value = value
        }

        init(from decoder: any Decoder) throws {
            let field = try FieldJSON(from: decoder)
            id = field.id
            value = try field.value.actionValue()
        }

        func encode(to encoder: any Encoder) throws {
            try FieldJSON(id: id, type: nil, value: ValueJSON(value)).encode(to: encoder)
        }
    }

    var v = ActionJSON.version
    var values: [Value] = []
    /// The account picked on this card (`ActionAccount.id`).
    var account: String?
}

/// `flags_json`: what the guard and the connector noted about the card. `fileName` is the one value with words of the
/// meeting. A missing key is `false` or `nil`, a key this build does not know is ignored.
struct ActionFlags: Codable, Equatable, Sendable {
    var otherSpeakerAddress = false
    var ambiguousDate = false
    var conditional = false
    var fallbackLayout = false
    var vendorAIFields: [ActionFieldID] = []
    var notYetEnabled = false
    var enabledInZapier = false
    /// The model reported that this promise was taken back (`ActionGuard.Question.withdrawalReported`), and the user has
    /// not answered yet. Such a card is never `ready`: `state(_:)`.
    var withdrawalReported = false
    /// The mail or message is to carry a file, which Lintel cannot add (L0, 2026-12-18); the card says so (LIN-58).
    var needsFile = false
    /// The file as the sentence of the promise names it; `nil` when it does not.
    var fileName: String?
    /// The user answered that the card may go although Lintel adds no file (`MeetingActionSource.confirmNeededFile`).
    var fileConfirmed = false

    /// The card asks about its file (`needsYou`) on every read, until `fileConfirmed`. Unlike a reported withdrawal it
    /// is never written into the row's state: the answer then leaves what else the card asks as it was.
    var asksForFile: Bool { needsFile && !fileConfirmed }

    init(
        otherSpeakerAddress: Bool = false, ambiguousDate: Bool = false, conditional: Bool = false,
        fallbackLayout: Bool = false, vendorAIFields: [ActionFieldID] = [], notYetEnabled: Bool = false,
        enabledInZapier: Bool = false, withdrawalReported: Bool = false, needsFile: Bool = false,
        fileName: String? = nil, fileConfirmed: Bool = false
    ) {
        self.otherSpeakerAddress = otherSpeakerAddress
        self.ambiguousDate = ambiguousDate
        self.conditional = conditional
        self.fallbackLayout = fallbackLayout
        self.vendorAIFields = vendorAIFields
        self.notYetEnabled = notYetEnabled
        self.enabledInZapier = enabledInZapier
        self.withdrawalReported = withdrawalReported
        self.needsFile = needsFile
        self.fileName = fileName
        self.fileConfirmed = fileConfirmed
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func flag(_ key: CodingKeys) throws -> Bool { try values.decodeIfPresent(Bool.self, forKey: key) ?? false }
        otherSpeakerAddress = try flag(.otherSpeakerAddress)
        ambiguousDate = try flag(.ambiguousDate)
        conditional = try flag(.conditional)
        fallbackLayout = try flag(.fallbackLayout)
        vendorAIFields = try values.decodeIfPresent([ActionFieldID].self, forKey: .vendorAIFields) ?? []
        notYetEnabled = try flag(.notYetEnabled)
        enabledInZapier = try flag(.enabledInZapier)
        withdrawalReported = try flag(.withdrawalReported)
        needsFile = try flag(.needsFile)
        fileName = try values.decodeIfPresent(String.self, forKey: .fileName)
        fileConfirmed = try flag(.fileConfirmed)
    }

    /// The state of a card with these flags, where `state` is what its fields or its row say.
    func state(_ state: StoredActionState) -> StoredActionState {
        withdrawalReported && state == .ready ? .needsYou : state
    }
}

/// `receipt_json`: what the app answered. Never anything of what was sent.
struct StoredActionReceipt: VersionedActionJSON, Equatable, Sendable {
    var v = ActionJSON.version
    var remoteID: String?
    var link: URL?
    var completedAt: Date?
    /// The webhook the card went to ("Send to <automation>").
    var webhookID: String?
    /// The id of a run that may still go on after an unknown outcome (Make).
    var executionID: String?
    /// The card was handed to the mail app, not sent.
    var openedAsDraft: Bool?
    /// The card created an event in Calendar on this Mac with no invited guests. Only such an event can be undone
    /// from `done` (`reopenEventAction`); an event created elsewhere or with guests never carries it.
    var localEvent: Bool?
}

/// One field in `proposed_json`.
struct StoredActionField: Codable, Equatable, Sendable {
    var id: ActionFieldID
    var type: ActionFieldType
    var value: ActionValue

    init(id: ActionFieldID, type: ActionFieldType, value: ActionValue) {
        self.id = id
        self.type = type
        self.value = value
    }

    init(from decoder: any Decoder) throws {
        let field = try FieldJSON(from: decoder)
        guard let type = field.type else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "no type"))
        }
        id = field.id
        self.type = type
        value = try field.value.actionValue()
    }

    func encode(to encoder: any Encoder) throws {
        try FieldJSON(id: id, type: type, value: ValueJSON(value)).encode(to: encoder)
    }

    /// Whether this build knows both the type and the value. A field it does not know is read-only, whatever the app
    /// says of it: an edit would replace what a newer build stored.
    var isKnown: Bool {
        if case .unsupported = value { return false }
        return type.isKnown
    }
}

extension ActionFieldType {
    /// One this build has an editor for; `unsupported` and a type of a newer build have none.
    var isKnown: Bool {
        switch self {
        case .text, .longText, .people, .date, .dateTime, .timeRange, .choice, .choices, .number, .toggle, .textList:
            true
        default: false
        }
    }
}

private struct FieldJSON: Codable {
    var id: ActionFieldID
    var type: ActionFieldType?
    var value: ValueJSON
}

/// An `ActionValue` as `{"type": …}` plus the one key its type uses.
private struct ValueJSON: Codable {
    struct Person: Codable {
        var name: String
        var address: String?
        var speakerID: String?
    }

    /// A number is kept as text, so no digit is lost.
    struct Choice: Codable {
        var id: String
        var title: String
        var text: String?
        var number: String?

        init(_ choice: ActionChoice) {
            id = choice.id
            title = choice.title
            switch choice.value {
            case .text(let value): text = value
            case .number(let value): number = "\(value)"
            }
        }

        func actionChoice() throws -> ActionChoice {
            if let text { return ActionChoice(id: id, title: title, value: .text(text)) }
            return ActionChoice(id: id, title: title, value: .number(try ValueJSON.decimal(number)))
        }
    }

    struct Day: Codable {
        var year: Int
        var month: Int
        var day: Int

        var actionValue: ActionValue { .date(.day(year: year, month: month, day: day)) }
    }

    var type: String
    var text: String?
    var people: [Person]?
    var day: Day?
    var date: Date?
    var start: Date?
    var end: Date?
    var choices: [Choice]?
    var number: String?
    var toggle: Bool?
    var list: [String]?

    init(_ value: ActionValue) {
        switch value {
        case .text(let text):
            type = "text"
            self.text = text
        case .longText(let text):
            type = "longText"
            self.text = text
        case .people(let people):
            type = "people"
            self.people = people.map { Person(name: $0.name, address: $0.address, speakerID: $0.speakerID) }
        case .date(.day(let year, let month, let day)):
            type = "day"
            self.day = Day(year: year, month: month, day: day)
        case .date(.dateTime(let date)):
            type = "dateTime"
            self.date = date
        case .timeRange(let range):
            type = "timeRange"
            start = range.start
            end = range.end
        case .choice(let choice):
            type = "choice"
            choices = [Choice(choice)]
        case .choices(let choices):
            type = "choices"
            self.choices = choices.map(Choice.init)
        case .number(let number):
            type = "number"
            self.number = "\(number)"
        case .toggle(let toggle):
            type = "toggle"
            self.toggle = toggle
        case .textList(let list):
            type = "textList"
            self.list = list
        case .unsupported(let reason):
            type = "unsupported"
            text = reason
        case .empty:
            type = "empty"
        }
    }

    /// A type a newer build wrote reads as `unsupported`, so it is shown as such and never sent.
    func actionValue() throws -> ActionValue {
        switch type {
        case "text": .text(try required(text))
        case "longText": .longText(try required(text))
        case "people":
            .people(
                try required(people).map {
                    ActionPerson(name: $0.name, address: $0.address, speakerID: $0.speakerID)
                })
        case "day": try required(day).actionValue
        case "dateTime": .date(.dateTime(try required(date)))
        case "timeRange": .timeRange(ActionTimeRange(start: try required(start), end: try required(end)))
        case "choice": .choice(try required(choices?.first).actionChoice())
        case "choices": .choices(try required(choices).map { try $0.actionChoice() })
        case "number": .number(try Self.decimal(number))
        case "toggle": .toggle(try required(toggle))
        case "textList": .textList(try required(list))
        case "unsupported": .unsupported(reason: try required(text))
        case "empty": .empty
        default: .unsupported(reason: type)
        }
    }

    private static func decimal(_ text: String?) throws -> Decimal {
        guard let text, let number = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")) else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "not a number"))
        }
        return number
    }

    private func required<Payload>(_ payload: Payload?) throws -> Payload {
        guard let payload else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "a value without its payload"))
        }
        return payload
    }
}

// MARK: - `failure`

extension ActionFailure {
    /// The code in `meeting_action.failure`. The two cases that name a field carry it after a `:`; a server's
    /// message has no place here.
    var storedCode: String {
        switch self {
        case .offline: "offline"
        case .notConnected: "notConnected"
        case .signInExpired: "signInExpired"
        case .forbidden: "forbidden"
        case .notFound: "notFound"
        case .rateLimited: "rateLimited"
        case .timeout: "timeout"
        case .needsField(let field): "needsField:\(field.rawValue)"
        case .rejected: "rejected"
        case .serverError: "serverError"
        case .schemaChanged: "schemaChanged"
        case .unsupportedField(let name): "unsupportedField:\(name)"
        case .unknownOutcome: "unknownOutcome"
        case .unsupported: "unsupported"
        }
    }

    init?(storedCode: String) {
        let parts = storedCode.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        switch (parts[0], parts.count == 2 ? parts[1] : nil) {
        case ("offline", nil): self = .offline
        case ("notConnected", nil): self = .notConnected
        case ("signInExpired", nil): self = .signInExpired
        case ("forbidden", nil): self = .forbidden
        case ("notFound", nil): self = .notFound
        case ("rateLimited", nil): self = .rateLimited
        case ("timeout", nil): self = .timeout
        case ("needsField", let field?): self = .needsField(ActionFieldID(rawValue: field))
        case ("rejected", nil): self = .rejected
        case ("serverError", nil): self = .serverError
        case ("schemaChanged", nil): self = .schemaChanged
        case ("unsupportedField", let name?): self = .unsupportedField(name)
        case ("unknownOutcome", nil): self = .unknownOutcome
        case ("unsupported", nil): self = .unsupported
        default: return nil
        }
    }
}
