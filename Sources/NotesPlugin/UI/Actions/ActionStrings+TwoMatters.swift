import Foundation

/// The question of a card that may be two things (`ActionQuestion.Kind.maybeTwoMatters`): every word of it is here.
extension ActionStrings {
    /// The card the words are about. A chat message takes the mail's words under its own title, and a tracker's issue
    /// the task's under its own.
    enum TwoMattersCard: CaseIterable {
        case mail, message, event, task, issue
    }

    static var twoMattersConfirm: String {
        String(localized: "actions.matters.confirm", defaultValue: "Checked", comment: "Post-meeting actions")
    }

    static func twoMattersConfirmSpoken(_ card: TwoMattersCard) -> String {
        switch card {
        case .mail, .message:
            String(
                localized: "actions.matters.confirm.spoken.send",
                defaultValue: "Checked who this text should go to", comment: "Post-meeting actions")
        case .event:
            String(
                localized: "actions.matters.confirm.spoken.invite", defaultValue: "Checked who to invite",
                comment: "Post-meeting actions")
        case .task:
            String(
                localized: "actions.matters.confirm.spoken.about",
                defaultValue: "Checked who this task is about", comment: "Post-meeting actions")
        case .issue:
            String(
                localized: "actions.matters.confirm.spoken.issue",
                defaultValue: "Checked who this issue is about", comment: "Post-meeting actions")
        }
    }

    /// The title and the text on the card, and what VoiceOver says: the same words in one go. Every name is listed;
    /// with none there is no line of people. `isAllOnTo`: everybody listed is in "To" of a mail or a message already
    /// and the quote names nobody else, so the card asks whether it goes to all of them instead of saying that somebody may be missing.
    /// `isNamedInQuote`: the quote on such a card names somebody of them who is not in "To"
    /// (`ActionQuestion.quoteNamesSomebodyElse`), and the title says so.
    static func twoMatters(
        _ card: TwoMattersCard, _ people: [String], isAllOnTo: Bool = false, isNamedInQuote: Bool = false
    ) -> (title: String, text: String, spoken: String) {
        let list = people.joined(separator: ", ")
        let names: String? =
            switch people.count {
            case 0: nil
            case 1:
                String(
                    localized: "actions.matters.person", defaultValue: "Person: \(list).",
                    comment: "Post-meeting actions")
            default:
                String(
                    localized: "actions.matters.people", defaultValue: "People: \(list).",
                    comment: "Post-meeting actions")
            }
        let isSent = card == .mail || card == .message
        let title = isSent && isNamedInQuote && !isAllOnTo ? twoMattersQuoted : twoMattersTitle(card)
        let sentences = isAllOnTo ? [names, twoMattersAll] : [twoMattersLead(card), names, twoMattersAsk(card)]
        let text = sentences.compactMap(\.self).joined(separator: " ")
        return (title, text, "\(title). \(text)")
    }

    private static var twoMattersQuoted: String {
        String(
            localized: "actions.matters.title.quoted",
            defaultValue: "The quote names someone else: check who this is for", comment: "Post-meeting actions")
    }

    private static var twoMattersAll: String {
        String(
            localized: "actions.matters.ask.all", defaultValue: "Check that it should go to all of these people.",
            comment: "Post-meeting actions")
    }

    private static func twoMattersTitle(_ card: TwoMattersCard) -> String {
        switch card {
        case .mail:
            String(
                localized: "actions.matters.title.mail", defaultValue: "These may be two separate emails",
                comment: "Post-meeting actions")
        case .message:
            String(
                localized: "actions.matters.title.message", defaultValue: "These may be two separate messages",
                comment: "Post-meeting actions")
        case .event:
            String(
                localized: "actions.matters.title.event", defaultValue: "These may be two separate events",
                comment: "Post-meeting actions")
        case .task:
            String(
                localized: "actions.matters.title.task", defaultValue: "These may be two separate tasks",
                comment: "Post-meeting actions")
        case .issue:
            String(
                localized: "actions.matters.title.issue", defaultValue: "These may be two separate issues",
                comment: "Post-meeting actions")
        }
    }

    private static func twoMattersLead(_ card: TwoMattersCard) -> String {
        switch card {
        case .mail:
            String(
                localized: "actions.matters.lead.mail",
                defaultValue: "This card has only one text, and someone may be missing from “To”.",
                comment: "Post-meeting actions")
        case .message:
            String(
                localized: "actions.matters.lead.message",
                defaultValue: "This card has only one text, and a recipient may be missing.",
                comment: "Post-meeting actions")
        case .event:
            String(
                localized: "actions.matters.lead.event",
                defaultValue: "This card has only one, and someone may be missing from “Guests”.",
                comment: "Post-meeting actions")
        case .task, .issue:
            String(
                localized: "actions.matters.lead.task",
                defaultValue: "This card has only one, and someone may be missing from its fields.",
                comment: "Post-meeting actions")
        }
    }

    private static func twoMattersAsk(_ card: TwoMattersCard) -> String {
        switch card {
        case .mail, .message:
            String(
                localized: "actions.matters.ask.send",
                defaultValue: "First check who it should go to, and add people if needed.",
                comment: "Post-meeting actions")
        case .event:
            String(
                localized: "actions.matters.ask.invite",
                defaultValue: "First check who to invite to it, and add people if needed.",
                comment: "Post-meeting actions")
        case .task, .issue:
            String(
                localized: "actions.matters.ask.about",
                defaultValue: "First check who it is about, and add people if needed.",
                comment: "Post-meeting actions")
        }
    }
}
