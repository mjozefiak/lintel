import Foundation
import LintelKit

/// The fields of a detected card, and the guarded action as the record the store takes. Pure.
///
/// The ids are Lintel's own names for the fields of its native kinds. A connector offers its native fields
/// (`ActionConnectors.fieldSpecs`) under the same ids, or a detected value has no place on its card. `assignee` and `due`
/// wait for the first tracker.
enum ActionCardContent {
    static let to = ActionFieldID(rawValue: "to")
    /// No detected card has it yet; one the user or an app adds is read as `to` is.
    static let cc = ActionFieldID(rawValue: "cc")
    static let subject = ActionFieldID(rawValue: "subject")
    static let body = ActionFieldID(rawValue: "body")
    static let title = ActionFieldID(rawValue: "title")
    static let when = ActionFieldID(rawValue: "when")
    static let guests = ActionFieldID(rawValue: "guests")
    static let description = ActionFieldID(rawValue: "description")
    static let assignee = ActionFieldID(rawValue: "assignee")
    static let due = ActionFieldID(rawValue: "due")

    /// How long an event lasts when no length was said (owner decision, spec "Event with no length said").
    static let suggestedMinutes = 30

    /// `nil` for a proposal without a target or of a kind the prompt does not offer: there is no card for it.
    static func content(of action: ActionGuard.Guarded, timeZone: TimeZone) -> NewActionContent? {
        var action = action
        // An hour the guard did not take for said stands beside the day, and both are asked about (LIN-124).
        let suggestsTime = action.proposal.offerSuggestedTime()
        if suggestsTime, action.proposal.isSuggestedTimeLengthUnclear { action.refused.insert(.duration) }
        // "Wezmę go" with nobody on the card: it asks whom to invite (LIN-124).
        let missesGuest =
            action.proposal.kind == .event && action.proposal.participants.count < action.proposal.guestsMeant
        if missesGuest { action.proposal.hasUnconfirmedPerson = true }
        var proposal = action.proposal
        guard let target = proposal.target else { return nil }
        // A ticket with nobody in its person field asks who it is for, whatever left the field empty (LIN-54).
        if proposal.kind == .task, proposal.assignee == nil, MeetingActionMapping.writesPeopleAsText.contains(target) {
            proposal.unreadable.insert(.assignee)
            action.proposal.unreadable.insert(.assignee)
        }
        // A day that is only suggested stands in its field, where one click takes it.
        if proposal.date == nil { proposal.date = proposal.unconfirmedDate }
        // So does a name the guard could not confirm (LIN-124).
        var suggested = suggestedPeople(of: proposal)
        let offered = offeredPeople(of: proposal, connector: target, suggested: &suggested)
        let fields: [StoredActionField]
        /// Nothing the card cannot do without is empty.
        let isComplete: Bool
        /// The end of the event is Lintel's and not said.
        var suggestsLength = false
        switch proposal.kind {
        case .mail:
            fields = [
                people(to, proposal.to + suggested), text(subject, proposal.title),
                longText(body, proposal.description),
            ]
            // A mail without a subject or a text is not one to send as it is, whether the writer left it out or a
            // check emptied it (`MeetingActionMapping.isMailText` keeps it asking after a change).
            isComplete = !proposal.to.isEmpty && !proposal.title.isEmpty && !proposal.description.isEmpty
        case .message:
            fields = [people(to, proposal.to + suggested), longText(body, proposal.description)]
            isComplete = !proposal.to.isEmpty && !proposal.description.isEmpty
        case .event:
            // A length that was given and could not be confirmed is not replaced by another one: the card asks.
            let length = proposal.durationMinutes ?? (action.refused.contains(.duration) ? nil : suggestedMinutes)
            let moment = moment(of: proposal, length: length, timeZone: timeZone)
            suggestsLength = proposal.durationMinutes == nil && moment.type == .timeRange && moment.value != .empty
            fields = [
                text(title, proposal.title), moment, people(guests, proposal.participants + suggested),
                longText(description, proposal.description),
            ]
            // A calendar takes a start with an end and nothing less, so a day or a start alone asks for the rest.
            isComplete = moment.type == .timeRange && moment.value != .empty
        case .task:
            fields = [
                text(title, proposal.title),
                people(assignee, proposal.assignee.map { [$0] } ?? suggested),
                StoredActionField(
                    id: due, type: .date, value: proposal.date.map { .date($0.actionDate) } ?? .empty),
                longText(description, proposal.description),
            ]
            isComplete = !proposal.title.isEmpty
        default:
            return nil
        }
        // Whether anything but the person keeps the card from being ready.
        let isOtherwiseReady =
            isComplete && proposal.unreadable.isEmpty && !proposal.isDateUnconfirmed && !action.isConditional
            && !proposal.isTitleFromQuote && uncheckedNumbers(of: proposal).isEmpty && claims(of: proposal).isEmpty
            && suggested.isEmpty && !missesGuest
        let isUnsure = action.speaker.role == .unsure
        var flags = Self.flags(of: action, suggestsLength: suggestsLength)
        if isUnsure && action.ownerID != nil && isOtherwiseReady { flags.askedOnlyWho = true }
        if suggestsTime { flags.suggestedTime = true }
        // Every event found now asks with whom while nobody is on it (LIN-124). The question is asked on every read
        // and is no part of the readiness below, so its answer takes off nothing else.
        if proposal.kind == .event { flags.asksForGuests = true }
        if proposal.isTitleFromQuote { flags.titleFromQuote = true }
        let numbers = uncheckedNumbers(of: proposal)
        if !numbers.isEmpty { flags.uncheckedNumbers = numbers }
        if !suggested.isEmpty { flags.suggestedPeople = suggested.map(\.name) }
        if !offered.isEmpty { flags.offeredPeople = offered.map { .init(name: $0.name, speakerID: $0.speakerID) } }
        return NewActionContent(
            kind: proposal.kind, connector: target,
            // A row of the list needs words; the field keeps what was found.
            title: action.shownTitle,
            fields: fields, flags: flags,
            // A text that says a file is attached, or an action done, is for the user to read before anything.
            // Stored so too: "Still Holds" makes a card ready only when nothing else was asked beside that question.
            readiness: isOtherwiseReady && !isUnsure && action.proposal.question != .withdrawalReported
                ? .ready : .needsYou)
    }

    /// The names that stand in the people field as unconfirmed suggestions: only on a card that asks about that field
    /// anyway and never one already there.
    static func suggestedPeople(of proposal: ActionGuard.Proposal) -> [ActionPerson] {
        let present: [ActionPerson]
        switch proposal.kind {
        case .mail, .message:
            guard proposal.hasUnconfirmedPerson else { return [] }
            present = proposal.to
        case .event:
            guard proposal.hasUnconfirmedPerson else { return [] }
            present = proposal.participants
        case .task:
            guard proposal.assignee == nil, proposal.unreadable.contains(.assignee) else { return [] }
            present = []
        default:
            return []
        }
        let taken = Set(present.map { Set(ActionText.fullName($0.name)) })
        return proposal.suggestedPeople.filter { !taken.contains(Set(ActionText.fullName($0.name))) }
    }

    /// Whom a ticket with nobody on it offers under its question, never in the field (LIN-54). One name standing in the
    /// field as a suggestion keeps it as it is; with another person beside it there are two, so both go under the
    /// question and the field is empty. More than two are no choice to put forward.
    private static func offeredPeople(
        of proposal: ActionGuard.Proposal, connector: ConnectorID, suggested: inout [ActionPerson]
    ) -> [ActionPerson] {
        guard proposal.kind == .task, proposal.assignee == nil,
            MeetingActionMapping.writesPeopleAsText.contains(connector), !proposal.offeredPeople.isEmpty
        else { return [] }
        var offered = proposal.offeredPeople
        if let written = suggested.first {
            guard offered.contains(where: { !isSame($0, written) }) else { return [] }
            if !offered.contains(where: { isSame($0, written) }) { offered.insert(written, at: 0) }
            suggested = []
        }
        return offered.count > 2 ? [] : offered
    }

    /// One voice, or one name where either has no voice.
    static func isSame(_ first: ActionPerson, _ second: ActionPerson) -> Bool {
        if let one = first.speakerID, let other = second.speakerID { return one == other }
        return ActionText.fullName(first.name) == ActionText.fullName(second.name)
    }

    /// None for a text that was emptied for another reason since.
    private static func uncheckedNumbers(of proposal: ActionGuard.Proposal) -> [String] {
        proposal.description.isEmpty ? [] : proposal.uncheckedNumbers
    }

    static func claims(of proposal: ActionGuard.Proposal) -> Set<ActionTextClaim> {
        ActionTextClaim.found(in: [proposal.title, proposal.description], kind: proposal.kind)
    }

    private static func flags(of action: ActionGuard.Guarded, suggestsLength: Bool) -> ActionFlags {
        // A promise with a condition may not hold, so every such card asks whether it still does, with the question and
        // answer of a withdrawn one. It is read from the card itself, not from a question of the detection, so nothing
        // that takes a withdrawal's question off can take this one. A reported withdrawal wins as the reason.
        let asksForCondition = action.isConditional && action.proposal.question != .withdrawalReported
        return ActionFlags(
            otherSpeakerAddress: action.speaker.role == .other && action.hadContact,
            // The words for the day are known and the day is not: they have more than one reading, or none. Only for a
            // card that has a day to fill in.
            ambiguousDate: [.event, .task].contains(action.proposal.kind) && action.proposal.date == nil
                && action.proposal.datePhrase != nil,
            conditional: action.isConditional,
            withdrawalReported: action.proposal.question == .withdrawalReported || action.isConditional,
            suggestedDate: [.event, .task].contains(action.proposal.kind)
                && (action.proposal.date != nil && action.proposal.isDateSuggested
                    || action.proposal.date == nil && action.proposal.unconfirmedDate != nil),
            // "Still Holds" answers the condition and nothing else that could not be read.
            asksBesides: action.asksBesides || asksForCondition && !action.proposal.unreadable.isEmpty,
            needsFile: action.proposal.attachment != nil, fileName: action.proposal.attachment?.name,
            // Nobody is on the card because the words leave it open, not because nobody was named.
            ownerUnknown: action.proposal.kind == .task && action.proposal.assignee == nil
                && action.proposal.unreadable.contains(.assignee),
            suggestedLength: suggestsLength,
            personUnconfirmed: action.proposal.hasUnconfirmedPerson,
            unconfirmedDate: [.event, .task].contains(action.proposal.kind) && action.proposal.isDateUnconfirmed,
            suggestedOwnerID: action.proposal.suggestedOwnerID,
            asksForCondition: asksForCondition)
    }

    // MARK: Values

    private static func text(_ id: ActionFieldID, _ value: String) -> StoredActionField {
        StoredActionField(id: id, type: .text, value: value.isEmpty ? .empty : .text(value))
    }

    private static func longText(_ id: ActionFieldID, _ value: String) -> StoredActionField {
        StoredActionField(id: id, type: .longText, value: value.isEmpty ? .empty : .longText(value))
    }

    private static func people(_ id: ActionFieldID, _ value: [ActionPerson]) -> StoredActionField {
        StoredActionField(id: id, type: .people, value: value.isEmpty ? .empty : .people(value))
    }

    /// As much of "when" as was said, and nothing more: a start and an end, a start, or a day. Without a day the hour
    /// has no place and the field is empty.
    private static func moment(of proposal: ActionGuard.Proposal, length: Int?, timeZone: TimeZone)
        -> StoredActionField
    {
        guard let day = proposal.date else { return StoredActionField(id: when, type: .timeRange, value: .empty) }
        guard let minutes = proposal.time.flatMap(ActionDateResolver.minutes),
            let start = start(on: day, minutes: minutes, timeZone: timeZone)
        else { return StoredActionField(id: when, type: .date, value: .date(day.actionDate)) }
        guard let length else {
            return StoredActionField(id: when, type: .dateTime, value: .date(.dateTime(start)))
        }
        let end = start.addingTimeInterval(Double(length) * 60)
        return StoredActionField(id: when, type: .timeRange, value: .timeRange(ActionTimeRange(start: start, end: end)))
    }

    /// `nil` for an hour the clocks skip that day.
    private static func start(on day: ActionDay, minutes: Int, timeZone: TimeZone) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let wanted = DateComponents(
            year: day.year, month: day.month, day: day.day, hour: minutes / 60, minute: minutes % 60)
        guard let date = calendar.date(from: wanted) else { return nil }
        let got = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return got == wanted ? date : nil
    }
}
