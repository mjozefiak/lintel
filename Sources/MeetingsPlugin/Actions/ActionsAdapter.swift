import Foundation
import LintelKit

/// Turns what the parser read into what the guard checks (spec `2026-12-09-post-meeting-actions`, step 1.5, "From the
/// parser to the guard"). It decides nothing about the transcript: it only says which values were given and cannot be
/// read, and what the model's words for the user mean. Pure.
struct ActionsAdapter: Sendable {
    /// The user's own label, folded.
    private let userLabel: String
    /// The labels of everybody else, folded: a name that is somebody's label is that person.
    private let otherLabels: Set<String>
    /// The words of every other name of the meeting, the guests of the invite included.
    private let otherNames: Set<String>
    /// The numbers of the Tasks lines the prompt listed.
    private let sentTasks: Set<Int>

    /// `tasks` and the labels exactly as `ActionsPrompt` got them.
    init(userLabel: String, otherLabels: [String], guests: [String] = [], tasks: [String]) {
        self.userLabel = ActionText.fold(userLabel)
        otherNames = Set((otherLabels + guests).flatMap(ActionText.fullName))
        self.otherLabels = Set(otherLabels.map { ActionText.fold($0) })
        sentTasks = Set(ActionsPrompt.sentTasks(tasks).map(\.number))
    }

    func proposal(from parsed: ActionsParser.Proposal) -> ActionGuard.Proposal {
        var unreadable = parsed.unreadable
        var proposal = ActionGuard.Proposal(
            kind: parsed.kind, quote: parsed.quote, speaker: parsed.speaker, title: parsed.title,
            description: parsed.text ?? "", condition: parsed.condition,
            task: parsed.task.flatMap { sentTasks.contains($0) ? $0 : nil }, target: parsed.target,
            promisedBy: parsed.promisedBy)
        proposal.givenTitle = parsed.givenTitle

        // A message has neither a day nor an hour, and only an event has an hour.
        if parsed.kind != .message {
            let given = parsed.kind == .event ? parsed.date : parsed.due
            proposal.date = given.flatMap(Self.day)
            proposal.datePhrase = parsed.datePhrase
            if given != nil, proposal.date == nil { unreadable.insert(.date) }
        }
        if parsed.kind == .event {
            // The guard itself refuses an hour it cannot read.
            proposal.time = parsed.time
            proposal.timePhrase = parsed.timePhrase
            proposal.durationMinutes = parsed.durationMinutes
            // The user is at the meeting anyway, so their own name in the list says nothing about the guests.
            proposal.participants = people(
                parsed.participants.filter { !isUser($0) && !isUsersShortName($0, quote: parsed.quote) })
        }

        // Still the model's words: `ActionsPipeline` keeps a name only as words of the quote's sentence.
        proposal.attachment = parsed.file.map { ActionAttachment(name: $0.isEmpty ? nil : $0) }
        proposal.to = people(parsed.to.filter { !isUser($0) })
        // "Wyślę to sobie": nobody to send it to, and not the recipient of an older mention either.
        if proposal.to.isEmpty, !parsed.to.isEmpty { unreadable.insert(.to) }

        // "Ja" in a quote is the person who says it, and that is the guard's answer when no name is given. The user's
        // real name stays: Tomek's line may give the task to them.
        proposal.assignee = parsed.assignee.flatMap { isFirstPerson($0) ? nil : ActionPerson(name: $0) }
        // "The user" on another's line is not the one who says it.
        proposal.namesSpeaker =
            parsed.assignee.map {
                isFirstPerson($0) && !["user", "the user", "uzytkownik"].contains(ActionText.fold($0))
            } ?? false
        proposal.unreadable = unreadable
        return proposal
    }

    // MARK: Values

    /// A day written as `YYYY-MM-DD` that exists. Anything else was given and cannot be read.
    private static func day(_ text: String) -> ActionDay? {
        guard let match = text.wholeMatch(of: /([0-9]{4})-([0-9]{2})-([0-9]{2})/), let year = Int(match.1),
            let month = Int(match.2), let day = Int(match.3)
        else { return nil }
        return ActionDay(year: year, month: month, day: day)
    }

    private func people(_ names: [String]) -> [ActionPerson] { names.map { ActionPerson(name: $0) } }

    // MARK: The user

    private static let firstPerson: Set<String> = [
        "ja", "mnie", "mi", "mna", "sobie", "siebie", "i", "me", "myself", "user", "the user", "uzytkownik",
    ]

    /// "Ja", "me", "the user": the one who speaks, unless it is the label of somebody else.
    private func isFirstPerson(_ name: String) -> Bool {
        let folded = ActionText.fold(name)
        return Self.firstPerson.contains(folded) && !otherLabels.contains(folded)
    }

    private func isUser(_ name: String) -> Bool {
        let folded = ActionText.fold(name)
        return isFirstPerson(name) || !folded.isEmpty && folded == userLabel && !otherLabels.contains(folded)
    }

    /// "Marta" for a user called "Marta Kowalska", when nobody else has that name and the quote does not say it: "umówię
    /// nas z Martą" is about another one.
    private func isUsersShortName(_ name: String, quote: String) -> Bool {
        let words = ActionText.fullName(name)
        let own = Set(ActionText.fullName(userLabel))
        guard !words.isEmpty, words.count < own.count, own.isSuperset(of: words), otherNames.isDisjoint(with: words)
        else { return false }
        let said = ActionText.tokens(quote)
        return !words.contains { word in said.contains { ActionText.isForm($0, of: word) } }
    }
}
