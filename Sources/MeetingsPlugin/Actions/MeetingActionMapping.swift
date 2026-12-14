import CryptoKit
import Foundation
import LintelKit

/// What a card needs from the connected app to be drawn. Empty while nothing is connected.
struct ActionCardContext: Sendable {
    var specs: [ActionFieldSpec] = []
    var appName: String?
    var accounts: [ActionAccount] = []
}

/// Turns a stored action into the card the Notes section draws. Pure.
enum MeetingActionMapping {
    /// The answer to "Who will do it?" that means the user, for a meeting in which no speaker is marked as them.
    static let selfCandidateID = "self"

    static func item(
        _ action: StoredAction, speakers: [MeetingsStore.SpeakerRow], context: ActionCardContext, selfName: String?,
        pluginID: PluginID
    ) -> ActionItem {
        let fields = fields(action, speakers: speakers, specs: context.specs)
        let speaker = speaker(action, speakers: speakers, selfName: selfName)
        let layout = layout(action)
        let state = state(action, fields: fields, speaker: speaker, specs: context.specs)
        let account = action.edits.account.flatMap { id in context.accounts.contains { $0.id == id } ? id : nil }
        let revision = revision(action, fields: fields, speaker: speaker, account: account)
        let key = ActionKey(pluginID: pluginID, id: action.uuid)
        let noteKey = NoteKey(pluginID: pluginID, id: action.meetingUUID)
        let viaLine = verbatim(context.appName ?? action.connector.rawValue)
        guard action.origin == .detected, let speaker, let quote = action.quote else {
            return .manual(
                key: key, noteKey: noteKey, kind: action.kind, connectorID: action.connector, title: action.title,
                fields: fields, layout: layout, viaLine: viaLine, accountChoices: context.accounts,
                chosenAccountID: account, revision: revision, state: state, isEdited: action.isEdited,
                createdAt: action.createdAt)
        }
        return ActionItem(
            key: key, noteKey: noteKey, kind: action.kind, connectorID: action.connector, title: action.title,
            quote: ActionQuote(text: quote, startMs: action.quoteStartMs), speaker: speaker, fields: fields,
            layout: layout, viaLine: viaLine, accountChoices: context.accounts, chosenAccountID: account,
            revision: revision, state: state, isEdited: action.isEdited, taskRef: action.taskRef,
            createdAt: action.createdAt)
    }

    /// `ready` or `needsYou` when the row says the other one of the two; `nil` for every other state.
    static func newReadiness(of action: StoredAction, shown state: ActionState) -> ActionReadiness? {
        switch (action.state, state) {
        case (.ready, .needsYou): .needsYou
        case (.needsYou, .ready): .ready
        default: nil
        }
    }

    // MARK: Fields

    private static func fields(_ action: StoredAction, speakers: [MeetingsStore.SpeakerRow], specs: [ActionFieldSpec])
        -> [ActionField]
    {
        action.fields.map { field in
            let value = named(field.value, speakers: speakers)
            guard let spec = specs.first(where: { $0.id == field.id }) else {
                return ActionField(
                    id: field.id, label: .verbatim(field.id.rawValue), type: field.type, value: value,
                    isEditable: field.type != .unsupported)
            }
            return ActionField(
                id: field.id, label: spec.label, type: spec.type, value: value, isRequired: spec.isRequired,
                isEditable: spec.isEditable, isVendorAI: spec.isVendorAI, hint: spec.hint,
                constraints: spec.constraints)
        }
    }

    /// A person who is a speaker of the meeting has that speaker's name as it is now. Without the speaker row the name
    /// in the field stays, and the reference that names nobody goes.
    private static func named(_ value: ActionValue, speakers: [MeetingsStore.SpeakerRow]) -> ActionValue {
        guard case .people(let people) = value else { return value }
        return .people(
            people.map { person in
                guard let id = person.speakerID else { return person }
                var person = person
                if let speaker = speakers.first(where: { String($0.id) == id }) {
                    person.name = speaker.label
                } else {
                    person.speakerID = nil
                }
                return person
            })
    }

    // MARK: Speaker

    private static func speaker(_ action: StoredAction, speakers: [MeetingsStore.SpeakerRow], selfName: String?)
        -> ActionSpeaker?
    {
        // A detected row without a readable role is from a newer build: ask, rather than take it for the user's words.
        guard let name = action.speakerName else { return nil }
        let role = action.speakerRole ?? .unsure
        guard role == .unsure else { return ActionSpeaker(name: name, role: role) }
        var candidates = speakers.map {
            ActionSpeaker.Candidate(id: String($0.id), name: $0.label, isSelf: $0.isSelf)
        }
        let marked = candidates.first(where: \.isSelf)
        if marked == nil {
            candidates.append(.init(id: selfCandidateID, name: selfName ?? SpeakerLabels.me, isSelf: true))
        }
        let answer = action.chosenOwner == selfCandidateID ? marked?.id ?? selfCandidateID : action.chosenOwner
        return ActionSpeaker(
            name: name, role: role, candidates: candidates,
            // An answer that names nobody of this meeting (the speaker is gone) is no answer.
            chosenCandidateID: candidates.contains { $0.id == answer } ? answer : nil)
    }

    // MARK: State

    private static func state(
        _ action: StoredAction, fields: [ActionField], speaker: ActionSpeaker?, specs: [ActionFieldSpec]
    ) -> ActionState {
        switch action.state {
        case .ready, .needsYou:
            if needsUser(fields: fields, speaker: speaker, specs: specs) { return .needsYou }
            // Without the app's fields nobody can say that nothing is missing any more.
            return action.state == .needsYou && specs.isEmpty ? .needsYou : .ready
        case .holding: return .holding(until: action.holdUntil ?? action.decidedAt ?? action.createdAt)
        case .running: return .running
        case .done:
            return .done(
                ActionReceiptSummary(
                    line: verbatim(action.receipt?.remoteID ?? ""), completedAt: action.doneAt ?? action.createdAt))
        case .dismissed: return .dismissed
        case .unknownOutcome: return .unknownOutcome
        case .failed:
            switch action.failure {
            case .notConnected: return .notConnected
            case .signInExpired: return .signInExpired
            // A code of a newer build: it may stand for a call that went through.
            case .unknownOutcome, nil: return .unknownOutcome
            case .some(let failure): return .failed(failure)
            }
        }
    }

    private static func needsUser(fields: [ActionField], speaker: ActionSpeaker?, specs: [ActionFieldSpec]) -> Bool {
        if let speaker, speaker.role == .unsure, speaker.chosenCandidateID == nil { return true }
        return specs.contains { spec in
            let field = fields.first { $0.id == spec.id }
            // Also in a field that may stay empty: what was said of the time must not be left out without a word.
            if field?.isUnfinishedTime == true { return true }
            return spec.isRequired && field?.value.isMissing ?? true
        }
    }

    private static func layout(_ action: StoredAction) -> ActionCardLayout {
        guard let tool = action.toolName else { return .native(action.kind) }
        return .dynamic(toolTitle: tool, replacesNative: action.flags.fallbackLayout)
    }

    /// A text that is data (an app's name, its id of a result), not one of Lintel's own sentences.
    private static func verbatim(_ text: String) -> LocalizedStringResource { "\(text)" }

    // MARK: Revision

    /// Everything the card shows and sends, and what a webhook also gets (`ActionItem.revision`). The names are the
    /// shown ones, so a speaker rename makes another revision.
    private struct RevisionContent: Encodable {
        var kind: ActionKind
        var connector: ConnectorID
        var tool: String?
        var schema: String?
        var fallbackLayout: Bool
        var title: String
        var fields: [StoredActionField]
        var speaker: String?
        var role: String?
        var owner: String?
        var ownerName: String?
        var account: String?
        var quote: String?
        var meetingTitle: String?
        var meetingStart: Double
    }

    private static func revision(
        _ action: StoredAction, fields: [ActionField], speaker: ActionSpeaker?, account: String?
    ) -> String {
        let content = RevisionContent(
            kind: action.kind, connector: action.connector, tool: action.toolName, schema: action.schemaFingerprint,
            fallbackLayout: action.flags.fallbackLayout, title: action.title,
            fields: fields.map { StoredActionField(id: $0.id, type: $0.type, value: $0.value) },
            speaker: speaker?.name, role: speaker?.role.rawValue, owner: speaker?.chosenCandidateID,
            ownerName: speaker?.candidates.first { $0.id == speaker?.chosenCandidateID }?.name, account: account,
            quote: action.quote, meetingTitle: action.meetingTitle,
            meetingStart: action.meetingStartedAt.timeIntervalSince1970)
        // Only a value JSON has no number for fails here (a date that is not finite). Such a card gets a revision no
        // click can repeat, so it is never approved.
        guard let json = try? ActionJSON.encode(content) else { return UUID().uuidString }
        return SHA256.hash(data: Data(json.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

extension StoredAction {
    /// From the approval on, what was approved stays (`MeetingsStore.editActionField` checks it again).
    var isEditable: Bool {
        switch state {
        case .ready, .needsYou, .failed, .unknownOutcome: true
        case .holding, .running, .done, .dismissed: false
        }
    }
}

extension ActionValue {
    /// Nothing a required field could be sent with.
    var isMissing: Bool {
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

extension ActionField {
    /// A time of which less was said than the app takes: a day or a start where it needs a start and an end, a day
    /// where it needs an hour. The card shows what is known, and it counts as missing.
    var isUnfinishedTime: Bool {
        switch (type, value) {
        case (.timeRange, .date), (.dateTime, .date(.day)): true
        default: false
        }
    }

    /// Whether the editor of this field can produce `value`: its own type within its limits, or nothing.
    func accepts(_ value: ActionValue) -> Bool {
        func fits(_ text: String) -> Bool { constraints.maxLength.map { text.count <= $0 } ?? true }
        func fits(count: Int) -> Bool { constraints.maxItems.map { count <= $0 } ?? true }
        return switch (type, value) {
        case (.unsupported, _): false
        case (_, .empty): true
        case (.text, .text(let text)), (.longText, .longText(let text)): fits(text)
        case (.people, .people(let people)): fits(count: people.count)
        case (.date, .date(.day)), (.dateTime, .date(.dateTime)), (.choice, .choice), (.toggle, .toggle): true
        case (.timeRange, .timeRange(let range)): range.start <= range.end
        case (.choices, .choices(let choices)): fits(count: choices.count)
        case (.number, .number(let number)): constraints.allows(number)
        case (.textList, .textList(let list)): fits(count: list.count)
        default: false
        }
    }
}
