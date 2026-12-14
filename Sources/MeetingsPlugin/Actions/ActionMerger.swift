import Foundation
import LintelKit

/// Merges the actions one meeting promised into one action per task (spec `.ai/specs/2026-12-09-post-meeting-actions.md`,
/// "Detection guard" rule 7, and the spike's §4.4–4.5, the local model's main weakness).
///
/// The key is `(kind, the speaker's stored id, folded title)`: the same promise restated keeps one card, whatever the
/// model proposed, and two speakers with the same label stay two people. A promise whose speaker is not certain, or
/// one without a title, is merged only with the same quote found twice (overlapping windows).
///
/// **Different recipients stay different cards**, also with the same title: "Oferta" for Ola and "Oferta" for Tomek are
/// two emails. A mention that names no recipient belongs to the one said last before it. A withdrawal takes all of them
/// back, unless it names people: then it goes only for what they were promised, and nothing when they are on no card.
///
/// The latest mention wins. A field it does not speak about comes from the mention before it, together with its source
/// phrase; a field the guard refused there stays empty, because an older value is no longer what was said. The person
/// named earlier stays the assignee until a later quote gives the task to somebody, its own speaker included. A
/// withdrawal that begins after the end of a promise and is about it removes that mention and every one before it, so a
/// promise made again later starts from nothing.
///
/// Pure: it works on guarded proposals and withdrawals the guard found in the transcript
/// (`ActionGuard.withdrawal(kind:title:quote:people:)`), and calls no store or clock.
struct ActionMerger: Sendable {
    struct Outcome: Sendable, Equatable {
        /// One action per key, in the order of each group's latest mention.
        var actions: [ActionGuard.Guarded] = []
        /// Mentions that became part of another card.
        var joined = 0
        /// Mentions a withdrawal took back.
        var takenBack = 0
        /// Withdrawals that took nothing back: their promise is on no card, or their words do not say which it is.
        var idleWithdrawals = 0
    }

    static func merge(
        _ actions: [ActionGuard.Guarded], withdrawing withdrawals: [ActionGuard.Withdrawal] = []
    ) -> [ActionGuard.Guarded] {
        outcome(of: actions, withdrawing: withdrawals).actions
    }

    static func outcome(
        of actions: [ActionGuard.Guarded], withdrawing withdrawals: [ActionGuard.Withdrawal] = []
    ) -> Outcome {
        var all: [Key: [Mention]] = [:]
        for (offset, action) in actions.enumerated() { all[key(of: action), default: []].append((offset, action)) }
        var used: Set<Int> = []
        var groups: [[Mention]] = []
        for mentions in all.values {
            let cards = byRecipients(mentions)
            for card in cards {
                let left = remaining(of: card, among: cards, withdrawals: withdrawals, used: &used)
                if !left.isEmpty { groups.append(left) }
            }
        }
        let merged = groups.compactMap { group -> Mention? in
            // Latest first; of one quote proposed twice, the later proposal.
            let mentions = group.sorted {
                let (left, right) = (Moment(of: $0.action), Moment(of: $1.action))
                return left == right ? $0.offset > $1.offset : left > right
            }
            guard var result = mentions.first else { return nil }
            for mention in mentions.dropFirst() { fill(&result.action, from: mention.action) }
            return result
        }
        let kept = groups.reduce(0) { $0 + $1.count }
        return Outcome(
            actions: merged.sorted { $0.offset < $1.offset }.map(\.action), joined: kept - merged.count,
            takenBack: actions.count - kept, idleWithdrawals: withdrawals.count - used.count)
    }

    private typealias Mention = (offset: Int, action: ActionGuard.Guarded)

    // MARK: Withdrawals

    /// The mentions of one card that no withdrawal took back. A withdrawal goes for every mention that ended before it,
    /// when it is about one of them.
    ///
    /// One that names people goes only for what was promised to them. Of a promise to others too ("Tomkowi i Oli") it
    /// takes the people its own words name, and the rest stays.
    private static func remaining(
        of card: [Mention], among cards: [[Mention]], withdrawals: [ActionGuard.Withdrawal], used: inout Set<Int>
    ) -> [Mention] {
        var left = zip(card, people(of: card)).map { (mention: $0, people: $1) }
        for (index, withdrawal) in withdrawals.enumerated() {
            guard card.contains(where: { withdrawal.takesBack($0.action) }) else { continue }
            if withdrawal.people.isEmpty {
                // Without names of its own, the words may still say the recipient of some of the cards.
                let named = cards.count > 1 ? cards.filter { withdrawal.names(oneOf: recipients(of: $0)) } : []
                guard named.isEmpty || withdrawal.names(oneOf: recipients(of: card)) else { continue }
            }
            let moment = Moment(of: withdrawal)
            left = left.compactMap { item in
                guard Moment(after: item.mention.action) <= moment else { return item }
                if !withdrawal.people.isEmpty {
                    guard !item.people.isEmpty else { return item }
                    if !isInside(item.people, withdrawal.people) {
                        let gone = withdrawal.namedPeople
                        guard item.people.contains(where: { holds(gone, $0) }) else { return item }
                        used.insert(index)
                        return (without(gone, item.mention), item.people.filter { !holds(gone, $0) })
                    }
                }
                used.insert(index)
                return nil
            }
        }
        return left.map(\.mention)
    }

    /// Whom each mention of a card is for: its own people, or those of the mention before it; before the first ones,
    /// theirs.
    private static func people(of card: [Mention]) -> [[ActionPerson]] {
        var result = card.map { mention -> [ActionPerson] in
            let proposal = mention.action.proposal
            return switch proposal.kind {
            case .event: proposal.participants
            case .task: proposal.assignee.map { [$0] } ?? []
            default: proposal.to
            }
        }
        var last = result.first { !$0.isEmpty } ?? []
        for index in result.indices {
            if result[index].isEmpty { result[index] = last } else { last = result[index] }
        }
        return result
    }

    private static func without(_ people: [ActionPerson], _ mention: Mention) -> Mention {
        var mention = mention
        let gone = mention.action.proposal.to.filter { holds(people, $0) }.compactMap(\.address)
        mention.action.proposal.to.removeAll { holds(people, $0) }
        mention.action.proposal.toEmails.removeAll(where: gone.contains)
        mention.action.proposal.participants.removeAll { holds(people, $0) }
        return mention
    }

    // MARK: Recipients

    /// The mentions of one title, a list per card: those with the same recipients, each with the mentions after it that
    /// name none. Mentions before the first recipient go to that one's card.
    private static func byRecipients(_ mentions: [Mention]) -> [[Mention]] {
        let ordered = withWholeLists(mentions).sorted {
            let (left, right) = (Moment(of: $0.action), Moment(of: $1.action))
            return left == right ? $0.offset < $1.offset : left < right
        }
        var cards: [[Mention]] = []
        var current = 0
        for mention in ordered {
            let people = mention.action.proposal.to
            if cards.isEmpty {
                cards.append([mention])
            } else if people.isEmpty {
                cards[current].append(mention)
            } else if let card = cards.firstIndex(where: {
                let known = recipients(of: $0)
                return known.isEmpty || areSame(known, people)
            }) {
                cards[card].append(mention)
                current = card
            } else {
                cards.append([mention])
                current = cards.count - 1
            }
        }
        return cards
    }

    /// The same words proposed twice, once for "Tomek, Ola" and once for "Tomek": one promise, to both.
    private static func withWholeLists(_ mentions: [Mention]) -> [Mention] {
        mentions.map { mention in
            let people = mention.action.proposal.to
            guard !people.isEmpty,
                let whole = mentions.first(where: { other in
                    let list = other.action.proposal.to
                    return list.count > people.count && other.action.utterance == mention.action.utterance
                        && words(of: other.action).overlaps(words(of: mention.action)) && isInside(people, list)
                })
            else { return mention }
            var mention = mention
            mention.action.proposal.to = whole.action.proposal.to
            mention.action.proposal.toEmails = whole.action.proposal.toEmails
            return mention
        }
    }

    private static func words(of action: ActionGuard.Guarded) -> Range<Int> {
        action.position..<action.position + action.length
    }

    private static func recipients(of card: [Mention]) -> [ActionPerson] {
        card.first { !$0.action.proposal.to.isEmpty }?.action.proposal.to ?? []
    }

    /// Every person of one list is in the other.
    private static func areSame(_ first: [ActionPerson], _ second: [ActionPerson]) -> Bool {
        isInside(first, second) && isInside(second, first)
    }

    private static func isInside(_ people: [ActionPerson], _ list: [ActionPerson]) -> Bool {
        people.allSatisfy { holds(list, $0) }
    }

    private static func holds(_ people: [ActionPerson], _ person: ActionPerson) -> Bool {
        let name = ActionText.fullName(person.name)
        return people.contains { other in
            if let id = person.speakerID, let otherID = other.speakerID { return id == otherID }
            let otherName = ActionText.fullName(other.name)
            // "Ola" and "Ola Nowak", "Tomek" and "Tomkowi".
            return ActionText.couldName(name, otherName) || ActionText.couldName(otherName, name)
        }
    }

    // MARK: Fields

    /// Takes what the later mention does not speak about from an earlier one.
    private static func fill(_ later: inout ActionGuard.Guarded, from earlier: ActionGuard.Guarded) {
        /// Copies a field with the fact that it was refused: that also stops the mentions before it.
        func take(_ field: ActionGuard.Field, ifMissing isMissing: Bool, _ copy: (inout ActionGuard.Proposal) -> Void) {
            guard isMissing, !later.refused.contains(field) else { return }
            copy(&later.proposal)
            if earlier.refused.contains(field) { later.refused.insert(field) }
        }
        let old = earlier.proposal
        take(.date, ifMissing: later.proposal.date == nil) {
            $0.date = old.date
            $0.datePhrase = old.datePhrase
        }
        take(.time, ifMissing: later.proposal.time == nil) {
            $0.time = old.time
            $0.timePhrase = old.timePhrase
        }
        take(.duration, ifMissing: later.proposal.durationMinutes == nil) {
            $0.durationMinutes = old.durationMinutes
        }
        take(.to, ifMissing: later.proposal.to.isEmpty) {
            $0.to = old.to
            $0.toEmails = old.toEmails
        }
        take(.participants, ifMissing: later.proposal.participants.isEmpty) { $0.participants = old.participants }
        take(.links, ifMissing: later.proposal.links.isEmpty) { $0.links = old.links }
        take(.condition, ifMissing: later.proposal.condition == nil) { $0.condition = old.condition }
        // A promise that depended on something still does, whether its words could be kept or not.
        if earlier.isConditional { later.isConditional = true }
        if earlier.hadContact { later.hadContact = true }
        take(.description, ifMissing: later.proposal.description.isEmpty) { $0.description = old.description }
        // The speaker by default is no news: a person named earlier is still the one who does it.
        take(.assignee, ifMissing: !later.isAssigneeNamed) {
            if earlier.isAssigneeNamed { $0.assignee = old.assignee }
        }
        if !later.refused.contains(.assignee), earlier.isAssigneeNamed { later.isAssigneeNamed = true }
        if later.proposal.task == nil { later.proposal.task = old.task }
    }

    /// When something was said: the line, then the word in it.
    private struct Moment: Comparable {
        var line: Int
        var position: Int

        init(line: Int, position: Int) {
            self.line = line
            self.position = position
        }

        init(of action: ActionGuard.Guarded) {
            self.init(line: action.utterance, position: action.position)
        }

        /// The first word after the quote: what begins here is strictly later.
        init(after action: ActionGuard.Guarded) {
            self.init(line: action.utterance, position: action.position + action.length)
        }

        init(of withdrawal: ActionGuard.Withdrawal) {
            self.init(line: withdrawal.utterance, position: withdrawal.position)
        }

        static func < (lhs: Moment, rhs: Moment) -> Bool {
            (lhs.line, lhs.position) < (rhs.line, rhs.position)
        }
    }

    private struct Key: Hashable {
        enum Owner: Hashable {
            case speaker(String)
            /// The speaker is not certain: only the same place in the transcript is the same promise.
            case place(line: Int, position: Int)
        }

        var kind: String
        var owner: Owner
        var title: String
    }

    private static func key(of action: ActionGuard.Guarded) -> Key {
        let title = ActionText.fold(action.proposal.title)
        guard let owner = action.ownerID, !title.isEmpty else {
            return Key(
                kind: action.proposal.kind.rawValue, owner: .place(line: action.utterance, position: action.position),
                title: title)
        }
        return Key(kind: action.proposal.kind.rawValue, owner: .speaker(owner), title: title)
    }
}
