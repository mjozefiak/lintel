import Foundation
import LintelKit

/// The fields of a detected card, and the guarded action as the record the store takes. Pure.
///
/// The ids are Lintel's own names for the fields of its native kinds. A connector offers its native fields
/// (`ActionConnectors.fieldSpecs`) under the same ids, or a detected value has no place on its card. `assignee` and `due`
/// wait for the first tracker.
enum ActionCardContent {
    static let to = ActionFieldID(rawValue: "to")
    static let subject = ActionFieldID(rawValue: "subject")
    static let body = ActionFieldID(rawValue: "body")
    static let title = ActionFieldID(rawValue: "title")
    static let when = ActionFieldID(rawValue: "when")
    static let guests = ActionFieldID(rawValue: "guests")
    static let description = ActionFieldID(rawValue: "description")
    static let assignee = ActionFieldID(rawValue: "assignee")
    static let due = ActionFieldID(rawValue: "due")

    /// `nil` for a proposal without a target or of a kind the prompt does not offer: there is no card for it.
    static func content(of action: ActionGuard.Guarded, timeZone: TimeZone) -> NewActionContent? {
        let proposal = action.proposal
        guard let target = proposal.target else { return nil }
        let fields: [StoredActionField]
        /// Nothing the card cannot do without is empty.
        let isComplete: Bool
        switch proposal.kind {
        case .mail:
            fields = [
                people(to, proposal.to), text(subject, proposal.title), longText(body, proposal.description),
            ]
            isComplete = !proposal.to.isEmpty
        case .message:
            fields = [people(to, proposal.to), longText(body, proposal.description)]
            isComplete = !proposal.to.isEmpty && !proposal.description.isEmpty
        case .event:
            let moment = moment(of: proposal, timeZone: timeZone)
            fields = [
                text(title, proposal.title), moment, people(guests, proposal.participants),
                longText(description, proposal.description),
            ]
            // A calendar takes a start with an end and nothing less, so a day or a start alone asks for the rest.
            isComplete = moment.type == .timeRange && moment.value != .empty
        case .task:
            fields = [
                text(title, proposal.title), people(assignee, proposal.assignee.map { [$0] } ?? []),
                StoredActionField(
                    id: due, type: .date, value: proposal.date.map { .date($0.actionDate) } ?? .empty),
                longText(description, proposal.description),
            ]
            isComplete = !proposal.title.isEmpty
        default:
            return nil
        }
        return NewActionContent(
            kind: proposal.kind, connector: target,
            // A row of the list needs words; the field keeps what was found.
            title: action.shownTitle,
            fields: fields, flags: flags(of: action),
            // A text that says a file is attached, or an action done, is for the user to read before anything.
            readiness: isComplete && proposal.unreadable.isEmpty && action.speaker.role != .unsure
                && claims(of: proposal).isEmpty ? .ready : .needsYou)
    }

    static func claims(of proposal: ActionGuard.Proposal) -> Set<ActionTextClaim> {
        ActionTextClaim.found(in: [proposal.title, proposal.description], kind: proposal.kind)
    }

    private static func flags(of action: ActionGuard.Guarded) -> ActionFlags {
        ActionFlags(
            otherSpeakerAddress: action.speaker.role == .other && action.hadContact,
            // The words for the day are known and the day is not: they have more than one reading, or none. Only for a
            // card that has a day to fill in.
            ambiguousDate: [.event, .task].contains(action.proposal.kind) && action.proposal.date == nil
                && action.proposal.datePhrase != nil,
            conditional: action.isConditional,
            withdrawalReported: action.proposal.question == .withdrawalReported,
            needsFile: action.proposal.attachment != nil, fileName: action.proposal.attachment?.name)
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
    private static func moment(of proposal: ActionGuard.Proposal, timeZone: TimeZone) -> StoredActionField {
        guard let day = proposal.date else { return StoredActionField(id: when, type: .timeRange, value: .empty) }
        guard let minutes = proposal.time.flatMap(ActionDateResolver.minutes),
            let start = start(on: day, minutes: minutes, timeZone: timeZone)
        else { return StoredActionField(id: when, type: .date, value: .date(day.actionDate)) }
        guard let length = proposal.durationMinutes else {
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
