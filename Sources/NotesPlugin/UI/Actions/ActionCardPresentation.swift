import Foundation
import LintelKit
import LintelUI

/// The colour a state or notice may add to its words and symbol. The words always say it too.
enum ActionTone: Sendable, Equatable {
    case neutral
    case attention
    case error
    case ok
}

struct ActionStatus: Sendable, Equatable {
    var text: String
    var symbol: String
    var tone: ActionTone
}

struct ActionNotice: Sendable, Equatable, Identifiable {
    var id: String
    var symbol: String
    var title: String
    var text: String?
    var tone: ActionTone
    /// What VoiceOver says instead of the title and the text, where one sentence reads better than the two.
    var spoken: String?
}

struct ActionButton: Sendable, Equatable, Identifiable {
    enum ID: Sendable, Equatable, Hashable {
        case approve, openAsDraft, dismiss, tryAgain, openApp, copyText, connect, signIn, openSystemSettings
        case confirmNotSent
    }

    var id: ID
    var title: String
    var symbol: String?
    var isPrimary = false
    var isEnabled = true
    /// The field whose proposal this click also says is right (`ActionSource.approve(_:confirming:)`); the title names
    /// it. `nil` for every other button.
    var confirms: ActionFieldID?
}

/// What a card says, decided from the action and its context. Pure, so every state is tested without a view.
struct ActionCardPresentation: Sendable {
    let item: ActionItem
    let context: ActionCardContext
    /// Start's short card has no box for an address: its line lists a mail's recipients by name alone.
    let isOfStart: Bool

    init(_ item: ActionItem, _ context: ActionCardContext, isOfStart: Bool = false) {
        self.item = item
        self.context = context
        self.isOfStart = isOfStart
    }

    // MARK: - Connector

    private var connector: String { item.connectorID.rawValue }
    var isReminders: Bool { connector.hasPrefix("reminders") }
    /// The add failed for want of a default calendar. No field of the card answers that, also where it has one.
    var needsDefaultCalendar: Bool {
        if case .failed(.needsField(let id)) = item.state {
            item.kind == .event && connector == "calendar.mac" && id.rawValue == "calendar"
        } else {
            false
        }
    }
    /// Which of the words of `ActionStrings.TwoMatters` the card takes.
    var twoMattersCard: ActionStrings.TwoMattersCard {
        switch item.kind {
        case .event: .event
        case .task: isJira || isLinear ? .issue : .task
        case .message: .message
        default: .mail
        }
    }
    /// Everybody a mail's or a message's question names is in its "To" already, and its quote is known to name nobody
    /// else. Not said of one name or of none: somebody whose name cannot be shown may still be missing.
    private func isAllOnTo(_ people: [String]) -> Bool {
        guard item.kind == .mail || item.kind == .message, people.count > 1, context.quoteNamesNobodyElse,
            case .people(let listed)? = field("to")?.value
        else { return false }
        return people.allSatisfy { name in
            listed.contains { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        }
    }
    private var isJira: Bool { connector == "jira" }
    private var isLinear: Bool { connector == "linear" || connector == "mcp.linear" }
    private var isZapier: Bool { connector.hasPrefix("mcp.zapier") }

    var symbol: String {
        switch item.layout {
        case .zapierSuggestion: return "bolt"
        case .dynamic(_, replacesNative: false): return "bolt"
        default: break
        }
        switch item.kind {
        case .mail: return "envelope"
        case .event: return "calendar"
        case .task: return isReminders ? "checklist" : "ticket"
        case .message: return "bubble.left"
        case .record: return "briefcase"
        default: return "bolt"
        }
    }

    var typeName: String {
        switch item.layout {
        case .zapierSuggestion, .dynamic(_, replacesNative: false): return ActionStrings.typeTool
        default: break
        }
        switch item.kind {
        case .mail: return ActionStrings.typeMail
        case .event: return ActionStrings.typeEvent
        case .task:
            if isReminders { return ActionStrings.typeReminders }
            if isJira { return ActionStrings.typeJira }
            return isLinear ? ActionStrings.typeLinear : ActionStrings.typeTask
        default: return ActionStrings.typeOther
        }
    }

    // MARK: - Fields

    func field(_ id: String) -> ActionField? {
        item.fields.first { $0.id.rawValue == id }
    }

    /// The value as one line of text; `nil` when there is nothing to show.
    func display(_ value: ActionValue) -> String? {
        let format = context.format
        let text: String
        switch value {
        case .text(let value), .longText(let value): text = value
        case .people(let people): text = people.map(\.name).joined(separator: ", ")
        case .date(.day(let year, let month, let day)): text = format.day(year: year, month: month, day: day)
        case .date(.dateTime(let date)): text = "\(format.day(date)), \(format.time(date))"
        case .timeRange(let range): text = line(of: range)
        case .choice(let choice): text = choice.title
        case .choices(let choices): text = choices.map(\.title).joined(separator: ", ")
        case .number(let number): text = format.number(number)
        case .toggle(let isOn): text = isOn ? ActionStrings.fieldOn : ActionStrings.fieldOff
        case .textList(let list): text = list.joined(separator: ", ")
        case .unsupported, .empty: return nil
        }
        return text.isEmpty ? nil : text
    }

    /// The end of a range as its button and its line write it: with its day when that is not the start's.
    func endText(of range: ActionTimeRange) -> String {
        let format = context.format
        let time = format.time(range.end)
        return format.calendar.isDate(range.end, inSameDayAs: range.start) ? time : "\(format.day(range.end)), \(time)"
    }

    private func line(of range: ActionTimeRange) -> String {
        "\(context.format.day(range.start)), \(context.format.time(range.start))–\(endText(of: range))"
    }

    private func display(field id: String) -> String? {
        field(id).flatMap { display($0.value) }
    }

    /// The sentence at a required field that is filled outside the card (a tracker's project or team) and has nothing:
    /// it says where to pick one, and nothing on the card can.
    func pickNeeded(_ field: ActionField) -> String? {
        guard !field.isEditable, field.isRequired, field.value == .empty, let hint = field.hint else { return nil }
        return String(localized: hint)
    }

    /// The lists whose people each take their address in a box by them: a mail's, and the guests of an event.
    func takesAddresses(_ field: ActionField) -> Bool {
        guard field.type == .people, field.isEditable else { return false }
        return item.kind == .mail || item.kind == .event && field.id.rawValue == "guests"
    }

    /// Whose address the box among the people takes: the one the user went to, else the first who has none. `nil`
    /// where there is no such box.
    func addressBox(_ field: ActionField) -> ActionPersonSlot? {
        guard takesAddresses(field), case .people(let people) = field.value else { return nil }
        if let slot = context.entryTargets[field.id], slot.isOn(people) { return slot }
        return people.indices.first { !Self.hasAddress(people[$0]) }
            .map { ActionPersonSlot(index: $0, person: people[$0]) }
    }

    /// The line under a list of people. A mail's has a box by the person, so it only says that the draft takes the
    /// address too.
    func fieldNote(_ field: ActionField) -> String? {
        guard let note = addressNote(field) else { return nil }
        return item.kind == .mail && takesAddresses(field) ? ActionStrings.addressInDraft : note
    }

    /// Who of a mail's list has no address: a draft is opened without it, and the user adds it there. Start, which
    /// has no box, says it in these words.
    func addressNote(_ field: ActionField) -> String? {
        // A card that asks for the address says so as its question.
        guard case .people(let people) = field.value,
            !item.questions.contains(where: { $0.kind == .missingAddress && $0.field == field.id })
        else { return nil }
        let without = people.filter { !Self.hasAddress($0) }
        guard !without.isEmpty else { return nil }
        switch item.kind {
        case .mail: return ActionStrings.noAddress(without.map(\.name).joined(separator: ", "))
        // An event's guests are named above the button, and who gets none is said there, not a second time here
        // (LIN-57). Another list of people of an event has no such line.
        case .event
        where field.id.rawValue != "guests" && !context.hasCalendarAccount && without.count < people.count:
            return ActionStrings.noInvitation(ActionGuests(people: without).listed)
        default: return nil
        }
    }

    static func hasAddress(_ person: ActionPerson) -> Bool {
        !(person.address ?? "").allSatisfy(\.isWhitespace)
    }

    /// The guests an email draft of an invitation can go to.
    private var invitedCount: Int {
        guard item.kind == .event, case .people(let people)? = field("guests")?.value else { return 0 }
        return people.count(where: Self.hasAddress)
    }

    static func label(_ field: ActionField) -> String {
        switch field.label {
        case .localized(let resource): String(localized: resource)
        case .verbatim(let text): text
        }
    }

    var guestCount: Int { guests?.count ?? 0 }

    /// Who is on an event's card; `nil` for any other card, and for an event that has no list of guests.
    var guests: [ActionPerson]? {
        guard item.kind == .event, let value = field("guests")?.value else { return nil }
        switch value {
        case .people(let people): return people
        case .empty: return []
        default: return nil
        }
    }

    /// Calendar on this Mac drafts the invitation to those with an address: who gets none is said before the click,
    /// once, with the names above the button. With no address at all `viaText` says it.
    var guestsNote: String? {
        guard !context.hasCalendarAccount, let guests else { return nil }
        let without = guests.filter { !Self.hasAddress($0) }
        guard !without.isEmpty, without.count < guests.count else { return nil }
        return ActionStrings.noInvitation(ActionGuests(people: without).listed)
    }

    /// The card asks who its event is with, so it says "No guests" nowhere: that would answer it.
    var asksGuests: Bool { item.questions.contains { $0.kind == .emptyGuestList } }

    /// "Guests: Ola and Marek" above the button: every name, also where the list shows only some (LIN-57). None while
    /// the card asks who with.
    var guestsLine: String? { asksGuests ? nil : guestsLine(shortened: true) }

    /// What VoiceOver reads of the guests: no name loses its middle, and the question while the card asks it.
    var guestsSpoken: String? { asksGuests ? ActionStrings.guestsWhomShort : guestsLine(shortened: false) }

    private func guestsLine(shortened: Bool) -> String? {
        guard let guests else { return nil }
        guard !guests.isEmpty else { return ActionStrings.noGuests }
        // The line that goes into the description, word for word, when it names everybody; where it cannot, the card
        // still cuts no name that is written.
        let written = item.guestsInDescription
        if let written, written.isEveryone { return written.line }
        return ActionStrings.guestsLine(
            ActionGuests(people: guests).all(shortened: shortened && written == nil), count: guests.count)
    }

    /// What a finished card says of an event whose description names the guests: the names, and whom an invitation
    /// draft goes to or that nobody was invited. `nil` on every other card; no second sentence while the draft is
    /// missing, which the result line says.
    var doneGuests: (names: String, invitation: String?)? {
        guard case .done(let receipt) = item.state, let written = item.guestsInDescription else { return nil }
        var invitation: String?
        if receipt.draftButton == nil {
            let invited = (guests ?? []).filter(Self.hasAddress)
            invitation =
                invited.isEmpty
                ? ActionStrings.doneInvitedNoOne
                : ActionStrings.doneInvitationDraft(ActionGuests(people: invited).all(shortened: false))
        }
        return (ActionStrings.doneNamesInDescription(written.names), invitation)
    }

    // MARK: - Header

    /// The heading of the card, in every list and for VoiceOver: what will be sent, or was. That is an event's or a
    /// task's title field and a mail's subject; the title of the detection while that field has no words. A card of
    /// another kind has no such field.
    var title: String {
        let id: String? =
            switch item.kind {
            case .mail: "subject"
            case .event, .task: "title"
            default: nil
            }
        guard let id, case .text(let written)? = field(id)?.value, !written.allSatisfy(\.isWhitespace) else {
            return item.title
        }
        return written
    }

    var status: ActionStatus {
        if context.accessDenied { return attention(ActionStrings.statusNeedsAccess) }
        switch item.state {
        case .ready:
            if context.missingFile != nil && !isReadyWithFile
                || context.recipientChoice.map({ $0.chosen == nil }) == true
            {
                return attention(ActionStrings.statusNeedsYou)
            }
            if case .assumed? = context.speakerReview { return attention(ActionStrings.statusNeedsYou) }
            return ActionStatus(text: ActionStrings.statusReady, symbol: "", tone: .neutral)
        case .needsYou:
            return attention(ActionStrings.statusNeedsYou)
        case .holding, .running:
            let symbol = if case .holding = item.state { "clock" } else { "arrow.up.circle" }
            return ActionStatus(text: inFlightStatus, symbol: symbol, tone: .neutral)
        case .done:
            return ActionStatus(text: doneStatus, symbol: "checkmark", tone: .ok)
        case .dismissed:
            return ActionStatus(text: ActionStrings.statusDismissed, symbol: "minus.circle", tone: .neutral)
        case .failed(let failure):
            switch failure {
            case .notFound: return error(ActionStrings.statusNotAvailable)
            case .schemaChanged: return error(ActionStrings.statusChanged)
            case .unsupportedField: return attention(ActionStrings.statusCant)
            case .notConnected: return attention(ActionStrings.statusNotConnected)
            case .signInExpired: return attention(ActionStrings.statusSignIn)
            case .unknownOutcome: return error(ActionStrings.statusNotConfirmed)
            default: return error(ActionStrings.statusFailed)
            }
        case .unknownOutcome: return error(ActionStrings.statusNotConfirmed)
        case .notConnected: return attention(ActionStrings.statusNotConnected)
        case .signInExpired: return attention(ActionStrings.statusSignIn)
        }
    }

    private func attention(_ text: String) -> ActionStatus {
        ActionStatus(text: text, symbol: "exclamationmark.circle.fill", tone: .attention)
    }

    private func error(_ text: String) -> ActionStatus {
        ActionStatus(text: text, symbol: "exclamationmark.triangle.fill", tone: .error)
    }

    /// What happens to a card once it is approved.
    private enum InFlight { case send, create, add, run }

    private var inFlight: InFlight {
        if context.automationDestination != nil { return .send }
        switch item.layout {
        case .zapierSuggestion, .dynamic(_, replacesNative: false): return .run
        default: break
        }
        switch item.kind {
        case .mail, .message: return .send
        case .event: return .add
        case .task: return isReminders ? .add : .create
        case .tool: return .run
        default: return .create
        }
    }

    /// The word of a card that is counting down or running, every one of them here. While the countdown runs nothing
    /// has left the Mac, so the card says it is waiting (an assumption the owner has yet to confirm).
    private var inFlightStatus: String {
        let waits = if case .holding = item.state { true } else { false }
        return switch inFlight {
        case .send: waits ? ActionStrings.statusWaitingSend : ActionStrings.statusSending
        case .create: waits ? ActionStrings.statusWaitingCreate : ActionStrings.statusCreating
        case .add: waits ? ActionStrings.statusWaitingAdd : ActionStrings.statusAdding
        case .run: waits ? ActionStrings.statusWaitingRun : ActionStrings.statusRunning
        }
    }

    private var doneStatus: String {
        // A draft has left nothing: the card never says it was sent. The source says which it was by its result line.
        if case .done(let receipt) = item.state, receipt.line.key == "actions.done.draft" {
            return ActionStrings.statusDraft
        }
        if context.automationDestination != nil { return ActionStrings.statusSent }
        switch item.layout {
        case .zapierSuggestion, .dynamic(_, replacesNative: false): return ActionStrings.statusDone
        default: break
        }
        switch item.kind {
        case .mail, .message: return ActionStrings.statusSent
        case .event: return ActionStrings.statusAdded
        case .task: return isReminders ? ActionStrings.statusAdded : ActionStrings.statusCreated
        default: return ActionStrings.statusDone
        }
    }

    /// The line under the title in a list of actions.
    var subline: String { subline(guests: .short) }

    /// The same line as VoiceOver reads it: every guest, no name cut.
    var spokenSubline: String { subline(guests: .spoken) }

    /// The same line over an open card. Where the body names every guest above the button, none are cut here.
    func subline(open: Bool) -> String {
        switch item.state {
        case .holding, .running, .done, .dismissed: subline
        default: subline(guests: open ? .none : .short)
        }
    }

    private enum SublineGuests { case short, spoken, none }

    private func subline(guests shape: SublineGuests) -> String {
        if context.missingFile != nil { return ActionStrings.fileList }
        if let choice = context.recipientChoice, choice.chosen == nil { return ActionStrings.whichTitle(choice.name) }
        switch item.layout {
        case .zapierSuggestion(let app, _, _): return "Zapier · \(app)"
        case .dynamic(_, replacesNative: false): return context.appName
        default: break
        }
        switch item.kind {
        case .mail:
            let label = field("to").map(Self.label) ?? ""
            return "\(label): \((isOfStart ? display(field: "to") : recipientsLine) ?? "—")"
        case .event:
            var parts: [String] = []
            if case .timeRange(let range)? = field("when")?.value { parts.append(line(of: range)) }
            // A finished card that names them under its result does not name them beside the day too.
            if shape != .none, doneGuests == nil, let guests {
                let list = ActionGuests(people: guests)
                parts.append(
                    asksGuests
                        ? ActionStrings.guestsWhomShort
                        : guests.isEmpty
                            ? ActionStrings.noGuests : shape == .short ? list.short : list.all(shortened: false))
            }
            return parts.joined(separator: " · ")
        case .task:
            var parts = [context.appName]
            if isJira {
                let project = display(field: "project")?.components(separatedBy: " · ").first
                parts += [project, display(field: "assignee")].compactMap { $0 }
            } else if isReminders {
                parts += [display(field: "list"), display(field: "due")].compactMap { $0 }
            } else {
                parts += [display(field: "team"), isLinear ? knownPerson : nil].compactMap { $0 }
            }
            return parts.joined(separator: " · ")
        default:
            return context.appName
        }
    }

    /// A mail's recipients on one line: one with their address or that it is missing, more by name with how many are
    /// without one. A name that is the address is said once.
    private var recipientsLine: String? {
        guard let value = field("to")?.value else { return nil }
        guard case .people(let people) = value, !people.isEmpty else { return display(value) }
        let names = people.map { ActionGuests.name($0) ?? ActionStrings.guestsUnnamed(1) }
        let without = people.count { !Self.hasAddress($0) }
        guard people.count == 1, let only = people.first else {
            let list = GuestsText.list(names)
            return without == 0 ? list : ActionStrings.recipientsWithoutAddress(list, count: without)
        }
        guard Self.hasAddress(only), let address = only.address else {
            return ActionStrings.recipientNoAddress(names[0])
        }
        return names[0] == address ? address : "\(names[0]) · \(address)"
    }

    /// Who a Linear issue is about, as Jira's line says it; `nil` while the card asks about that person, whether
    /// Lintel only suggests them or the meeting's speakers changed under them.
    private var knownPerson: String? {
        let asks =
            field("assignee")?.isSuggested == true
            || item.questions.contains { $0.kind == .owner || $0.field?.rawValue == "assignee" }
        return asks ? nil : display(field: "assignee")
    }

    /// "Email, Email Ingrid a recap, ready": one row of the list for VoiceOver.
    var accessibilityRow: String {
        let guests = guestsSpoken.map { ", \($0)" } ?? ""
        let edited = item.isEdited ? ", \(ActionStrings.edited)" : ""
        return "\(typeName), \(title), \(status.text)\(guests)\(edited)"
    }

    // MARK: - Evidence

    /// "You:", "Ingrid Halvorsen:" or "You or Marek Lis:"; `nil` for a card the user made.
    var evidenceLabel: String? {
        guard let speaker = item.speaker else { return nil }
        switch speaker.role {
        case .`self`: return ActionStrings.evidenceYou
        case .other: return ActionStrings.evidenceSaid(speaker.name)
        case .unsure:
            if let chosen = speaker.candidates.first(where: { $0.id == speaker.chosenCandidateID }) {
                return chosen.isSelf ? ActionStrings.evidenceYou : ActionStrings.evidenceSaid(chosen.name)
            }
            let others = speaker.candidates.filter { !$0.isSelf }
            if speaker.candidates.contains(where: \.isSelf), let other = others.first {
                return ActionStrings.evidenceYouOr(other.name)
            }
            guard others.count > 1 else { return ActionStrings.evidenceSaid(speaker.name) }
            return ActionStrings.evidenceEitherOr(first: others[0].name, second: others[1].name)
        }
    }

    /// "12:41 · Marek: “…”" under a question about a taken back promise or a condition.
    var askedWordsLine: String? {
        guard let said = context.askedWords else { return nil }
        let speaker =
            said.isSelf ? ActionStrings.evidenceYou : said.speaker.map(ActionStrings.evidenceSaid)
        let words = [speaker, ActionStrings.evidenceQuote(said.quote.text)].compactMap(\.self).joined(separator: " ")
        guard let start = said.quote.startMs else { return words }
        return "\(NoteQuote.clock(milliseconds: start)) · \(words)"
    }

    /// What the link under the question leads to: the second sentence where it is known, else the card's own.
    var askedQuote: ActionQuote? { context.askedWords?.quote ?? item.quote }

    /// The transcript still has that sentence.
    var linksAskedWords: Bool { askedQuote?.startMs != nil }

    /// "Lintel isn't sure who said this" with its answers; `nil` only for a speaker Lintel knows, an assumed one, one
    /// nobody is asked about (`ActionSpeaker.isAsked`) and a dismissed card. Never `nil` for want of names: such a card
    /// cannot go before the answer, so it must show where to give it.
    var ownerQuestion: String? {
        // An assumed speaker has its own box, which asks in another way.
        guard context.speakerReview == nil, let speaker = item.speaker, speaker.role == .unsure, speaker.isAsked,
            item.state != .dismissed
        else { return nil }
        let others = speaker.candidates.filter { !$0.isSelf }
        if speaker.candidates.contains(where: \.isSelf), let other = others.first {
            return ActionStrings.unsureTextYou(other.name)
        }
        if others.count > 1 { return ActionStrings.unsureText(first: others[0].name, second: others[1].name) }
        // Nobody to set beside the user (a meeting on one microphone, nobody named yet), or no user among them.
        return speaker.candidates.contains(where: \.isSelf)
            ? ActionStrings.unsureTextSelf : ActionStrings.unsureTextAnyone
    }

    // MARK: - Notices

    /// What the card says above its form.
    var notices: [ActionNotice] {
        var notices: [ActionNotice] = []
        if let choice = context.recipientChoice, choice.chosen == nil {
            notices.append(
                ActionNotice(
                    id: "which", symbol: "person.2", title: ActionStrings.whichTitle(choice.name),
                    text: ActionStrings.whichText(choice.name), tone: .attention))
        }
        if context.promiseWithdrawn {
            notices.append(
                ActionNotice(
                    id: "withdrawn", symbol: "arrow.uturn.backward.circle", title: ActionStrings.withdrawnTitle,
                    text: ActionStrings.withdrawnText, tone: .attention))
        }
        if context.conditionUnconfirmed {
            notices.append(
                ActionNotice(
                    id: "condition", symbol: "questionmark.circle", title: ActionStrings.conditionTitle,
                    text: ActionStrings.conditionText, tone: .attention))
        }
        if let people = context.mergedPeople {
            let words = ActionStrings.twoMatters(
                twoMattersCard, people, isAllOnTo: isAllOnTo(people),
                isNamedInQuote: context.quoteNamesSomebodyElse)
            notices.append(
                ActionNotice(
                    id: "matters", symbol: "questionmark.circle", title: words.title, text: words.text,
                    tone: .attention, spoken: words.spoken))
        }
        if let file = context.missingFile {
            notices.append(
                ActionNotice(
                    id: "file", symbol: "paperclip",
                    title: file.isEmpty ? ActionStrings.fileUnnamedTitle : ActionStrings.fileTitle(file),
                    text: ActionStrings.fileText, tone: .attention))
        }
        if let model = context.uncheckedModel {
            notices.append(
                ActionNotice(
                    id: "model", symbol: "questionmark.circle", title: ActionStrings.modelText(model), text: nil,
                    tone: .attention))
        }
        if context.checkField != nil {
            notices.append(
                ActionNotice(
                    id: "check", symbol: "questionmark.circle", title: ActionStrings.checkTitle,
                    text: ActionStrings.checkText, tone: .attention))
        }
        if case .dynamic(_, replacesNative: true) = item.layout {
            notices.append(
                ActionNotice(
                    id: "schema", symbol: "info.circle", title: ActionStrings.schemaTitle(context.appName),
                    text: ActionStrings.schemaText, tone: .neutral))
        }
        if case .zapierSuggestion(let app, let action, notYetEnabled: true) = item.layout {
            notices.append(
                ActionNotice(
                    id: "enable", symbol: "info.circle", title: ActionStrings.zapierNotOnTitle,
                    text: ActionStrings.zapierNotOnText(action: action, app: app), tone: .neutral))
        }
        if item.kind == .mail, let speaker = item.speaker, speaker.role == .other {
            notices.append(
                ActionNotice(
                    id: "guard", symbol: "shield", title: ActionStrings.guardTitle(speaker.name),
                    text: ActionStrings.guardText, tone: .attention))
        }
        if let day = item.spokenDay, item.state != .dismissed, let said = display(.date(day)) {
            notices.append(
                ActionNotice(
                    id: "spokenDay", symbol: "calendar", title: ActionStrings.spokenDay(said), text: nil,
                    tone: .neutral))
        }
        // A try that may have gone through: whatever the card says now, another one could send twice.
        var state = stateNotice
        if awaitsSentCheck {
            // One notice says it all and names what to do; the sentence of the unknown outcome would repeat half of it.
            switch item.state {
            case .unknownOutcome, .failed(.unknownOutcome): state = nil
            default: break
            }
            let app = connector == "google" ? "Gmail" : context.appName
            notices.append(
                ActionNotice(
                    id: "sent", symbol: "exclamationmark.triangle.fill", title: ActionStrings.sentCheckTitle(app),
                    text: ActionStrings.sentCheckText, tone: .error))
        } else if awaitsIssueCheck {
            switch item.state {
            case .unknownOutcome, .failed(.unknownOutcome): state = nil
            default: break
            }
            notices.append(
                ActionNotice(
                    id: "earlier", symbol: "exclamationmark.triangle.fill",
                    title: ActionStrings.errorUnconfirmed(ActionAppName(name: context.appName).object),
                    text: ActionStrings.issueCheckText, tone: .error))
        } else if item.unconfirmedEarlierTry {
            let warning = ActionStrings.errorUnconfirmed(ActionAppName(name: context.appName).object)
            if state?.title != warning {
                notices.append(
                    ActionNotice(
                        id: "earlier", symbol: "exclamationmark.triangle.fill", title: warning, text: nil, tone: .error)
                )
            }
        }
        if let state { notices.append(state) }
        return notices
    }

    /// The connection, sign-in, access or failure sentence of the card's state.
    private var stateNotice: ActionNotice? {
        if context.accessDenied {
            let calendar = item.kind == .event
            return ActionNotice(
                id: "access", symbol: "lock",
                title: calendar ? ActionStrings.calendarDeniedTitle : ActionStrings.remindersDeniedTitle,
                text: calendar ? ActionStrings.calendarDeniedText : ActionStrings.remindersDeniedText,
                tone: .attention)
        }
        switch item.state {
        case .notConnected: return notConnectedNotice
        case .signInExpired: return signInNotice
        case .unknownOutcome: return failureNotice(.unknownOutcome)
        case .failed(let failure): return failureNotice(failure)
        default: return nil
        }
    }

    private var notConnectedNotice: ActionNotice {
        ActionNotice(
            id: "notConnected", symbol: "powerplug", title: ActionStrings.errorNotConnected(context.appName),
            text: item.kind == .task ? ActionStrings.errorConnectToCreate : ActionStrings.errorConnectToSend,
            tone: .attention)
    }

    private var signInNotice: ActionNotice {
        ActionNotice(
            id: "signIn", symbol: "lock",
            title: ActionStrings.errorExpired(ActionAppName(name: context.account?.appName ?? context.appName).of),
            text: ActionStrings.errorSignInText, tone: .attention)
    }

    private func failureNotice(_ failure: ActionFailure) -> ActionNotice {
        let app = context.appName
        let named = ActionAppName(name: app)
        func failed(_ title: String, _ text: String) -> ActionNotice {
            ActionNotice(
                id: "failure", symbol: "exclamationmark.triangle.fill", title: ActionStrings.errorPrefix(title),
                text: text, tone: .error)
        }
        switch failure {
        case .offline:
            return failed(
                ActionStrings.errorOffline,
                item.kind == .mail ? ActionStrings.errorOfflineMail : ActionStrings.errorOfflineOther)
        case .notConnected: return notConnectedNotice
        case .signInExpired: return signInNotice
        case .forbidden:
            return failed(ActionStrings.errorForbidden(app), ActionStrings.errorForbiddenText(named.within))
        case .notFound:
            if item.kind == .tool {
                return failed(ActionStrings.errorToolGone(app), ActionStrings.errorToolGoneText(named.within))
            }
            return failed(ActionStrings.errorNotFound(app), ActionStrings.errorNotFoundText)
        case .rateLimited: return failed(ActionStrings.errorBusy(app), ActionStrings.errorBusyText)
        case .timeout: return failed(ActionStrings.errorTimeout(app), ActionStrings.errorTimeoutText)
        case .needsField(let id):
            if needsDefaultCalendar {
                return failed(ActionStrings.errorNoCalendar, ActionStrings.errorNoCalendarText)
            }
            let name = item.fields.first { $0.id == id }.map(Self.label) ?? id.rawValue
            return failed(
                ActionStrings.errorNeedsField(app: app, field: name.lowercased(with: context.format.locale)),
                ActionStrings.errorPickBelow)
        case .rejected: return failed(ActionStrings.errorRejected(app), ActionStrings.errorRejectedText)
        case .serverError: return failed(ActionStrings.errorServer(app), ActionStrings.errorServerText)
        case .schemaChanged:
            return failed(named.schemaChangedTitle, ActionStrings.errorSchemaChangedText)
        case .unsupportedField(let name):
            return ActionNotice(
                id: "failure", symbol: "lock", title: ActionStrings.errorUnsupportedTitle,
                text: ActionStrings.errorUnsupportedText(app: app, field: name, appAgain: named.within),
                tone: .attention)
        case .unknownOutcome:
            return ActionNotice(
                id: "failure", symbol: "exclamationmark.triangle.fill",
                title: ActionStrings.errorUnconfirmed(named.object), text: nil, tone: .error)
        case .unsupported:
            return failed(ActionStrings.errorCantDo(app), ActionStrings.errorCantDoText(named.within))
        }
    }

    // MARK: - Buttons

    /// A mail of a try that got no answer: the card offers no way to send it until the user has said what the Sent
    /// folder shows.
    var awaitsSentCheck: Bool { item.questions.contains { $0.kind == .unconfirmedSend } }

    /// A tracker issue of a try that got no answer: trying again only looks for it, and the card also offers to say
    /// it is not there.
    var awaitsIssueCheck: Bool { item.questions.contains { $0.kind == .unconfirmedIssue } }

    var approveTitle: String {
        switch item.layout {
        case .zapierSuggestion(_, _, let notYetEnabled):
            return notYetEnabled
                ? ActionStrings.buttonEnableAndRun
                : ActionStrings.buttonRunIn(ActionAppName(name: "Zapier").within)
        case .dynamic(_, replacesNative: false):
            return ActionStrings.buttonRunIn(ActionAppName(name: isZapier ? "Zapier" : context.appName).within)
        default: break
        }
        switch item.kind {
        case .mail, .message: return ActionStrings.buttonSend
        case .event:
            guard guestCount > 0 else { return ActionStrings.buttonAddToCalendar }
            if context.hasCalendarAccount { return ActionStrings.buttonAddAndInvite(guestCount) }
            return invitedCount > 0 ? ActionStrings.buttonAddAndDraft : ActionStrings.buttonAddToCalendar
        case .task:
            if isJira { return ActionStrings.buttonCreateInJira }
            if isLinear { return ActionStrings.buttonCreateInLinear }
            if isReminders { return ActionStrings.buttonAddToReminders }
            return ActionStrings.buttonCreateIn(context.appName)
        case .record: return ActionStrings.buttonCreateIn(context.appName)
        default: return ActionStrings.buttonRunIn(ActionAppName(name: context.appName).within)
        }
    }

    /// No mail account: the email can only be opened as a draft.
    var isDraftOnly: Bool { item.kind == .mail && context.account == nil }

    /// Said only where it is true: the card offers the draft and no mail is connected. A card of an app whose sign-in
    /// ran out has no account either, and says its own.
    private var saysNoMailAccount: Bool {
        isDraftOnly && !context.hasMailAccount && buttons.contains { $0.id == .openAsDraft }
    }

    var offersGoogle: Bool { saysNoMailAccount && context.missingFile == nil && context.canConnectGoogle }

    /// A mail that is ready although the user still has to add a file: its button says so (the source decides which
    /// mails those are).
    var isReadyWithFile: Bool { item.state == .ready && item.questions.contains { $0.kind == .missingFile } }

    /// A field shows text that is not its value, or the card waits to be stored: no button may send it.
    var blocksSending: Bool { context.awaitsSave || !context.unreadableFields.isEmpty }

    /// A finished card whose app can remove what it created. A mail is never taken back, whatever a source says.
    var offersUndo: Bool {
        if case .done = item.state { item.canUndo && item.kind != .mail } else { false }
    }

    /// What "Try Again" repeats: exactly what failed, so a draft that did not open never turns into a send. A card
    /// with one way out has only that one. A mail with an account can leave both ways: not knowing which was asked
    /// for, it repeats neither, and the card offers each by its name instead.
    var retried: ActionSend? {
        if isDraftOnly || context.missingFile != nil { return .draft }
        if let lastSend = context.lastSend { return lastSend }
        return item.kind == .mail ? nil : .approve
    }

    var buttons: [ActionButton] {
        // An app with no address of its own has nothing to open.
        var offered = offeredButtons.filter { $0.id != .openApp || item.appLink != nil }
        // "Try Again" on a mail with nothing asked here would not say what it does: the ways out are named.
        if item.kind == .mail, context.lastSend == nil,
            let index = offered.firstIndex(where: { $0.id == .tryAgain })
        {
            var named = [
                ActionButton(
                    id: .openAsDraft, title: ActionStrings.buttonOpenAsDraft, symbol: "arrow.up.right.square")
            ]
            if retried != .draft { named.insert(ActionButton(id: .approve, title: approveTitle), at: 0) }
            named[0].isPrimary = offered[index].isPrimary
            offered.replaceSubrange(index...index, with: named)
        }
        // Not where nothing is offered: a card that counts down, runs, is done or was dismissed.
        if awaitsIssueCheck, let index = offered.firstIndex(where: { $0.id == .dismiss }) {
            offered.insert(ActionButton(id: .confirmNotSent, title: ActionStrings.buttonIssueNotThere), at: index)
        }
        guard blocksSending else { return offered }
        return offered.map { button in
            var button = button
            if [.approve, .openAsDraft, .tryAgain].contains(button.id) { button.isEnabled = false }
            return button
        }
    }

    private var offeredButtons: [ActionButton] {
        let dismiss = ActionButton(id: .dismiss, title: ActionStrings.buttonDismiss)
        let draft = ActionButton(
            id: .openAsDraft, title: ActionStrings.buttonOpenAsDraft, symbol: "arrow.up.right.square")
        let copy = ActionButton(id: .copyText, title: ActionStrings.buttonCopyText, symbol: "doc.on.doc")
        let retry = ActionButton(id: .tryAgain, title: ActionStrings.buttonTryAgain)
        let open = ActionButton(
            id: .openApp, title: ActionStrings.buttonOpenApp(ActionAppName(name: context.appName).object),
            symbol: "arrow.up.right.square")
        func primary(_ button: ActionButton) -> ActionButton {
            var button = button
            button.isPrimary = true
            return button
        }
        // Before every other way out: none of them may send this mail.
        if awaitsSentCheck {
            switch item.state {
            case .holding, .running, .done, .dismissed: return []
            default:
                // Not the primary button: Command-Return answers nothing here.
                let checked = ActionButton(id: .confirmNotSent, title: ActionStrings.buttonNotInSent)
                return [primary(open), checked, dismiss]
            }
        }
        if context.accessDenied {
            let settings = ActionButton(id: .openSystemSettings, title: ActionStrings.buttonOpenSystemSettings)
            return [primary(settings), copy, retry, dismiss]
        }
        switch item.state {
        case .ready, .needsYou:
            if isReadyWithFile {
                var addFile = primary(draft)
                addFile.title = ActionStrings.buttonDraftAddFile
                return [addFile, dismiss]
            }
            if isDraftOnly || context.missingFile != nil { return [confirming(primary(draft)), dismiss] }
            // Never off for what the card asks: the click says what is missing.
            let approve = confirming(ActionButton(id: .approve, title: approveTitle, isPrimary: true))
            return item.kind == .mail ? [approve, draft, dismiss] : [approve, dismiss]
        case .failed(let failure):
            switch failure {
            case .unsupportedField, .notFound, .schemaChanged: return [primary(copy), open, dismiss]
            case .forbidden: return [primary(open), copy, dismiss]
            case .rejected: return [primary(retry), copy, dismiss]
            case .unsupported: return [primary(copy), dismiss]
            case .unknownOutcome: return [primary(open), retry, dismiss]
            case .notConnected: return [primary(connectButton), copy, dismiss]
            case .signInExpired: return [primary(signInButton), dismiss]
            case .offline, .rateLimited, .timeout, .needsField, .serverError: return [primary(retry), dismiss]
            }
        case .unknownOutcome: return [primary(open), retry, dismiss]
        case .notConnected: return [primary(connectButton), copy, dismiss]
        case .signInExpired: return [primary(signInButton), dismiss]
        case .holding, .running, .done, .dismissed: return []
        }
    }

    /// The card's one question, when the main button answers it too (LIN-124): a proposal stands in the field, nothing
    /// else keeps the card back and the button's way out is open. An app known to be disconnected takes no approval;
    /// a draft goes to the mail app of this Mac and needs none.
    var oneClickField: ActionField? {
        guard let field = item.oneClickField, context.invalidFields.isEmpty, context.missingFile == nil,
            !context.accessDenied, isDraftOnly || !context.isDisconnected
        else { return nil }
        return field
    }

    private func confirming(_ button: ActionButton) -> ActionButton {
        guard let field = oneClickField else { return button }
        var button = button
        button.title = ActionStrings.buttonConfirm(field.value, then: button.title)
        button.confirms = field.id
        return button
    }

    private var connectButton: ActionButton {
        ActionButton(
            id: .connect,
            title: ActionStrings.buttonConnect(ActionAppName(name: context.appName).object))
    }

    private var signInButton: ActionButton {
        ActionButton(id: .signIn, title: ActionStrings.buttonSignIn)
    }

    /// The webhooks the card can go to instead of its app; empty when it cannot be sent at all.
    var webhooks: [ActionAutomation] {
        if awaitsSentCheck { return [] }
        return switch item.state {
        // A mail with a file leaves only as a draft, by no webhook either.
        case .ready, .needsYou:
            isDraftOnly || context.missingFile != nil || context.accessDenied ? [] : context.automations
        case .failed(.unsupportedField), .failed(.notFound), .failed(.schemaChanged): []
        case .failed: context.automations
        default: []
        }
    }

    // MARK: - How it is sent

    /// "Sends from …", or how the app gets it; `nil` where there is nothing true to say.
    var viaText: String? {
        if context.missingFile != nil { return ActionStrings.fileVia }
        if isDraftOnly { return saysNoMailAccount ? ActionStrings.viaDraftOnly : nil }
        if item.kind == .mail, let account = context.account {
            return ActionStrings.viaSendsFrom(address: account.address, app: account.appName)
        }
        if item.kind == .event, !context.hasCalendarAccount {
            if let written = item.guestsInDescription {
                return invitedCount > 0
                    ? ActionStrings.viaNamesIcs(written)
                    : ActionStrings.viaNamesNoOneInvited(written)
            }
            if invitedCount > 0 { return ActionStrings.viaIcsNoAccount }
            // With guests and no address among them, "nobody else is invited" would read as if there were none.
            return guestCount > 0 ? ActionStrings.viaNoOneInvited : ActionStrings.viaCalendarMac
        }
        return String(localized: item.viaLine)
    }

    /// Said over the button of every way that adds to the calendar of this Mac: the event goes to the default
    /// calendar, which may be a shared one, and Lintel may only add to it, so it cannot tell.
    var sharedCalendarLine: String? {
        guard item.kind == .event, connector == "calendar.mac",
            buttons.contains(where: { $0.id == .approve || $0.id == .tryAgain })
        else { return nil }
        return ActionStrings.viaSharedCalendar
    }

    // MARK: - Hold

    var secondsLeft: Int {
        guard case .holding(let until) = item.state else { return 0 }
        return max(0, Int(until.timeIntervalSince(context.now).rounded(.up)))
    }

    var holdText: String {
        let seconds = secondsLeft
        if let destination = context.automationDestination {
            return ActionStrings.holdWebhook(name: destination, seconds: seconds)
        }
        switch item.layout {
        case .zapierSuggestion(_, _, notYetEnabled: true): return ActionStrings.holdEnabling(seconds)
        case .zapierSuggestion:
            return ActionStrings.holdRunning(app: ActionAppName(name: "Zapier").within, seconds: seconds)
        case .dynamic(_, replacesNative: false):
            return ActionStrings.holdRunning(app: ActionAppName(name: context.appName).within, seconds: seconds)
        default: break
        }
        switch item.kind {
        case .mail, .message: return ActionStrings.holdSending(seconds)
        case .event:
            guard guestCount > 0, context.hasCalendarAccount else { return ActionStrings.holdCalendar(seconds) }
            return guestCount == 1
                ? ActionStrings.holdInviteOne(seconds) : ActionStrings.holdInvite(count: guestCount, seconds: seconds)
        case .task:
            if isJira { return ActionStrings.holdJira(seconds) }
            if isLinear { return ActionStrings.holdLinear(seconds) }
            return ActionStrings.holdCreating(app: context.appName, seconds: seconds)
        default: return ActionStrings.holdRunning(app: ActionAppName(name: context.appName).within, seconds: seconds)
        }
    }

    // MARK: - Keys

    /// "⌘↩ Send · ⌘⌫ Dismiss" under a card with an approve button: the buttons' own words, and no key for a button
    /// that is off.
    var keysLine: String? {
        let buttons = buttons
        guard let approve = buttons.first(where: { $0.id == .approve }) else { return nil }
        var keys: [String] = []
        if approve.isEnabled { keys.append("⌘↩ \(approve.title)") }
        if let dismiss = buttons.first(where: { $0.id == .dismiss }), dismiss.isEnabled {
            keys.append("⌘⌫ \(dismiss.title)")
        }
        return keys.isEmpty ? nil : keys.joined(separator: " · ")
    }

    // MARK: - Hover card

    /// The few lines of a card under a task of the notes.
    var keyLines: (lines: [(label: String, value: String)], preview: String?) {
        let ids: [String]
        let previewID: String?
        switch item.kind {
        case .mail: (ids, previewID) = (["to", "subject"], "body")
        case .event: (ids, previewID) = (["when", "guests"], nil)
        case .task:
            if isJira {
                (ids, previewID) = (["project", "assignee", "due"], "title")
            } else if isReminders {
                (ids, previewID) = (["list", "due"], "title")
            } else {
                (ids, previewID) = (["team", "priority"], "title")
            }
        default: (ids, previewID) = ([], nil)
        }
        var fields = ids.compactMap(field)
        if fields.isEmpty {
            fields = Array(item.fields.filter { $0.type != .longText && display($0.value) != nil }.prefix(2))
        }
        let lines = fields.map { (label: Self.label($0), value: display($0.value) ?? "—") }
        var preview = previewID.flatMap(display(field:))
        // A mail's greeting says nothing: the line after it does.
        if item.kind == .mail, let body = preview {
            let lines = body.split(separator: "\n").map(String.init)
            preview = lines.count > 1 ? lines[1] : lines.first
        }
        return (lines, preview)
    }
}
