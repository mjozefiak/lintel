import CryptoKit
import Foundation
import LintelKit

/// What a card needs from the connected app to be drawn. Empty while nothing is connected.
struct ActionCardContext: Sendable {
    var specs: [ActionFieldSpec] = []
    var appName: String?
    /// The mail accounts the connected apps name (`MeetingActionSource.context`): not every connected one, so a chosen
    /// account that is missing here may still be connected, unless this is empty.
    var accounts: [ActionAccount] = []
    /// Where the card's app stands; `nil` when nobody asked, and then the card is drawn as if connected.
    var connection: ConnectionStatusSummary.State?
}

/// Why a card asks, where its fields do not say (`ActionFlags`): a reason of the model, never a sentence of the UI. The
/// words come with the screen that shows it. A closed set a build adds a case to, never changes one of.
enum ActionAskReason: Sendable, Equatable {
    /// The promise was said to be taken back (`ActionFlags.withdrawalReported`) and the user has not answered yet.
    case withdrawalReported
}

/// Turns a stored action into the card the Notes section draws. Pure.
enum MeetingActionMapping {
    /// The reason the card asks that its row names, from the flag and so the same after every read. `nil` for a card the
    /// user has answered, and for one that is past asking (approved, running, finished, dismissed or failed).
    static func askReason(of action: StoredAction) -> ActionAskReason? {
        guard action.state == .ready || action.state == .needsYou, action.flags.withdrawalReported else { return nil }
        return .withdrawalReported
    }

    /// `changedByUser`: the card as it is right after the user's own change of it (`MeetingActionSource.change`), the
    /// only moment a stored `needsYou` may become `ready`.
    static func item(
        _ action: StoredAction, speakers: [MeetingsStore.SpeakerRow], context: ActionCardContext, selfName: String?,
        pluginID: PluginID, changedByUser: Bool = false
    ) -> ActionItem {
        let fields = fields(action, speakers: speakers, specs: context.specs)
        let speaker = speaker(action, speakers: speakers, selfName: selfName)
        let layout = layout(action)
        // The user's choice, whatever the preference says by now; an account the apps do not name is never replaced.
        let account = action.edits.account
        var state = state(
            action, fields: fields, speaker: speaker, context: context, changedByUser: changedByUser)
        // An app disconnected since the card was made says so on it (D16). A card that still asks keeps asking.
        if state == .ready {
            switch context.connection {
            case .notConnected, .needsUpdate: state = .notConnected
            case .expired: state = .signInExpired
            case .connected, nil: if account != nil, context.accounts.isEmpty { state = .notConnected }
            }
        }
        let revision = revision(action, fields: fields, speaker: speaker, account: account)
        let key = ActionKey(pluginID: pluginID, id: action.uuid)
        let noteKey = NoteKey(pluginID: pluginID, id: action.meetingUUID)
        let viaLine = verbatim(context.appName ?? action.connector.rawValue)
        var card: ActionItem
        if action.origin == .detected, let speaker, let quote = action.quote {
            card = ActionItem(
                key: key, noteKey: noteKey, kind: action.kind, connectorID: action.connector, title: action.title,
                quote: ActionQuote(text: quote, startMs: action.quoteStartMs), speaker: speaker, fields: fields,
                layout: layout, viaLine: viaLine, accountChoices: context.accounts, chosenAccountID: account,
                revision: revision, state: state, isEdited: action.isEdited, taskRef: action.taskRef,
                createdAt: action.createdAt)
        } else {
            card = .manual(
                key: key, noteKey: noteKey, kind: action.kind, connectorID: action.connector, title: action.title,
                fields: fields, layout: layout, viaLine: viaLine, accountChoices: context.accounts,
                chosenAccountID: account, revision: revision, state: state, isEdited: action.isEdited,
                createdAt: action.createdAt)
        }
        card.unconfirmedEarlierTry = action.flags.unconfirmedTry || action.failure == .unknownOutcome
        return card
    }

    /// `ready` or `needsYou` when the row says the other one of the two; `nil` for every other state.
    static func newReadiness(of action: StoredAction, shown state: ActionState) -> ActionReadiness? {
        switch (action.state, state) {
        case (.ready, .needsYou): .needsYou
        // An app that is not connected covers `ready`: the card itself lacks nothing.
        case (.needsYou, .ready), (.needsYou, .notConnected), (.needsYou, .signInExpired): .ready
        default: nil
        }
    }

    // MARK: Fields

    private static func fields(_ action: StoredAction, speakers: [MeetingsStore.SpeakerRow], specs: [ActionFieldSpec])
        -> [ActionField]
    {
        action.fields.map { field in
            let spec = specs.first(where: { $0.id == field.id })
            let value = shown(named(field.value, speakers: speakers), of: field, spec: spec)
            let isKnown = field.isKnown
            guard let spec else {
                return ActionField(
                    id: field.id, label: .verbatim(field.id.rawValue), type: field.type, value: value,
                    isEditable: isKnown)
            }
            return ActionField(
                id: field.id, label: spec.label, type: spec.type, value: value, isRequired: spec.isRequired,
                isEditable: spec.isEditable && spec.type.isKnown && isKnown, isVendorAI: spec.isVendorAI,
                hint: spec.hint,
                constraints: spec.constraints)
        }
    }

    /// A field this build does not know, by the type it was stored with, by the app's type or by its value, is reported
    /// as `unsupported` (the contract of `ActionValue`), never as the value it seems to carry: it is not shown, not sent
    /// and counts as missing. Its JSON stays as it was.
    private static func shown(_ value: ActionValue, of field: StoredActionField, spec: ActionFieldSpec?) -> ActionValue
    {
        if case .unsupported = value { return value }
        if !field.type.isKnown { return .unsupported(reason: field.type.rawValue) }
        if let spec, !spec.type.isKnown { return .unsupported(reason: spec.type.rawValue) }
        return value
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
        let all = speakers.map {
            ActionGuard.Speaker(id: String($0.id), label: $0.label, isSelf: $0.isSelf, channel: $0.channel)
        }
        // The one who said it comes first, as when the guard asked: with three named speakers on a track it must not
        // be left out of the two the question offers. An unsure card stores no speaker id (`ActionsPipeline.record`),
        // so the speaker of the quoted segment stands in; without the segment or its speaker it is as before.
        let preferred = action.speakerID ?? action.quoteSpeakerID
        let candidates = ActionGuard.owners(
            among: all, channel: speakers.first { $0.id == preferred }?.channel ?? action.quoteChannel,
            userName: selfName, first: all.first { $0.id == preferred.map(String.init) },
            keeping: action.chosenOwner)
        // "self" was the answer before a speaker was marked as the user.
        let user = candidates.first(where: \.isSelf)?.id
        let answer = action.chosenOwner == ActionGuard.userCandidateID ? user : action.chosenOwner
        return ActionSpeaker(
            name: name, role: role, candidates: candidates,
            // An answer that names nobody who can be chosen now (the speaker is gone) is no answer.
            chosenCandidateID: candidates.contains { $0.id == answer } ? answer : nil)
    }

    // MARK: State

    private static func state(
        _ action: StoredAction, fields: [ActionField], speaker: ActionSpeaker?, context: ActionCardContext,
        changedByUser: Bool
    ) -> ActionState {
        let specs = context.specs
        switch action.state {
        case .ready, .needsYou:
            // The flag decides, not the row: a card stored as `ready` with it asks, and so does one the user has
            // changed, until `answerReportedWithdrawal` has cleared it (`MeetingActionSource.change`).
            if action.flags.withdrawalReported { return .needsYou }
            if needsUser(fields: fields, speaker: speaker, specs: specs) { return .needsYou }
            // The detection may have asked about something no field shows (a person or a day it could not read,
            // see `ActionCardContent`): reading the card again does not answer that, only the user's own change of it does. And
            // without the app's fields nobody can say that nothing is missing any more.
            return action.state == .needsYou && (!changedByUser || specs.isEmpty) ? .needsYou : .ready
        case .holding: return .holding(until: action.holdUntil ?? action.decidedAt ?? action.createdAt)
        case .running: return .running
        case .done: return .done(summary(of: action, appName: context.appName))
        case .dismissed: return .dismissed
        case .unknownOutcome: return .unknownOutcome
        case .failed:
            switch action.failure {
            case .notConnected, .signInExpired:
                // The next connection answers it: the card is then what its fields make it, and where the app stands
                // now is said as for any card (`item`). Without that answer the stored failure stays.
                if context.connection != nil {
                    return needsUser(fields: fields, speaker: speaker, specs: specs) ? .needsYou : .ready
                }
                return action.failure == .notConnected ? .notConnected : .signInExpired
            // A code of a newer build: it may stand for a call that went through.
            case .unknownOutcome, nil: return .unknownOutcome
            case .some(let failure): return .failed(failure)
            }
        }
    }

    /// Whether the card as it is drawn still asks for something its fields show.
    static func needsUser(fields: [ActionField], speaker: ActionSpeaker?, specs: [ActionFieldSpec]) -> Bool {
        if let speaker, speaker.role == .unsure, speaker.chosenCandidateID == nil { return true }
        // Also in a field that may stay empty, and without the app's fields: what was said of the time must not be left
        // out without a word.
        if fields.contains(where: \.isUnfinishedTime) { return true }
        return specs.contains { spec in
            spec.isRequired && fields.first { $0.id == spec.id }?.value.isMissing ?? true
        }
    }

    /// The result line of a finished card. An app's own id is shown only where it is a name the user knows.
    private static func summary(of action: StoredAction, appName: String?) -> ActionReceiptSummary {
        let receipt = action.receipt
        let app = appName ?? action.connector.rawValue
        let isUninvited = receipt?.invitationMissing == true
        let line: LocalizedStringResource =
            if isUninvited {
                LocalizedStringResource(
                    "actions.done.invitationMissing",
                    defaultValue: "Added to Calendar, but the invitation draft didn't open",
                    comment: "Actions: the result line of an event that was added while its invitation draft was not")
            } else if receipt?.openedAsDraft == true || action.connector.rawValue == "mail.draft" {
                LocalizedStringResource(
                    "actions.done.draft", defaultValue: "Opened as a draft",
                    comment: "Actions: the result line of an email handed to the mail app")
            } else if action.connector.rawValue == "calendar.mac" {
                LocalizedStringResource(
                    "actions.done.calendarMac", defaultValue: "Added to Calendar on this Mac",
                    comment: "Actions: the result line of an event added to the calendar of this Mac")
            } else if action.kind == .event {
                LocalizedStringResource(
                    "actions.done.event", defaultValue: "Added to \(app)",
                    comment: "Actions: the result line of an event; %@ is the calendar app's name")
            } else {
                verbatim(receipt?.remoteID ?? "")
            }
        let link = receipt?.link.map { url in
            ActionLink(
                title: action.kind == .event
                    ? LocalizedStringResource(
                        "actions.done.openCalendar", defaultValue: "Open in Calendar",
                        comment: "Actions: the link of a finished event")
                    : LocalizedStringResource(
                        "actions.done.openApp", defaultValue: "Open in \(app)",
                        comment: "Actions: the link of a finished action; %@ is the app's name"),
                url: url)
        }
        let draftButton = LocalizedStringResource(
            "actions.done.openDraft", defaultValue: "Open Draft",
            comment: "Actions: the button that opens the invitation draft that did not open")
        return ActionReceiptSummary(
            line: line, completedAt: action.doneAt ?? action.createdAt, link: link,
            draftButton: isUninvited ? draftButton : nil)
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
        /// What the last call left on the card. Both are absent until one starts, so a click made before a try that
        /// failed cannot send a second time.
        var failure: String?
        var startedAt: Double?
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
            meetingStart: action.meetingStartedAt.timeIntervalSince1970,
            failure: action.failure?.storedCode, startedAt: action.startedAt?.timeIntervalSince1970)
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
