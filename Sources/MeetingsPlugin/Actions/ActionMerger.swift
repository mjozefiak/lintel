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
/// back, unless its words name the recipient of some.
///
/// The latest mention wins. A field it does not speak about comes from the mention before it, together with its source
/// phrase; a field the guard refused there stays empty, because an older value is no longer what was said. The person
/// named earlier stays the assignee until a later quote gives the task to somebody, its own speaker included. A
/// withdrawal that begins after the end of a promise and is about it removes that mention and every one before it, so a
/// promise made again later starts from nothing.
///
/// Pure: it works on guarded proposals and withdrawals the guard found in the transcript
/// (`ActionGuard.withdrawal(kind:title:quote:)`), and calls no store or clock.
struct ActionMerger: Sendable {
    /// One action per key, in the order of each group's latest mention.
    static func merge(
        _ actions: [ActionGuard.Guarded], withdrawing withdrawals: [ActionGuard.Withdrawal] = []
    ) -> [ActionGuard.Guarded] {
        var withdrawn: [Key: [ActionGuard.Withdrawal]] = [:]
        for withdrawal in withdrawals {
            let key = Key(
                kind: withdrawal.kind.rawValue, owner: .speaker(withdrawal.ownerID),
                title: ActionText.fold(withdrawal.title))
            withdrawn[key, default: []].append(withdrawal)
        }
        var all: [Key: [Mention]] = [:]
        for (offset, action) in actions.enumerated() { all[key(of: action), default: []].append((offset, action)) }
        var groups: [[Mention]] = []
        for (key, mentions) in all {
            let cards = byRecipients(mentions)
            for card in cards {
                // The last words that took one of the mentions back; every mention that ended before them went with it.
                let end = (withdrawn[key] ?? []).filter { withdrawal in
                    let named = cards.count > 1 ? cards.filter { withdrawal.names(oneOf: recipients(of: $0)) } : []
                    guard named.isEmpty || withdrawal.names(oneOf: recipients(of: card)) else { return false }
                    return card.contains {
                        Moment(after: $0.action) <= Moment(of: withdrawal) && withdrawal.refers(to: $0.action)
                    }
                }.map(Moment.init(of:)).max()
                let left = card.filter { mention in end.map { Moment(after: mention.action) > $0 } ?? true }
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
        return merged.sorted { $0.offset < $1.offset }.map(\.action)
    }

    private typealias Mention = (offset: Int, action: ActionGuard.Guarded)

    // MARK: Recipients

    /// The mentions of one title, a list per card: those with the same recipients, each with the mentions after it that
    /// name none. Mentions before the first recipient go to that one's card.
    private static func byRecipients(_ mentions: [Mention]) -> [[Mention]] {
        let ordered = mentions.sorted {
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

    private static func recipients(of card: [Mention]) -> [ActionPerson] {
        card.first { !$0.action.proposal.to.isEmpty }?.action.proposal.to ?? []
    }

    /// Every person of one list is in the other.
    private static func areSame(_ first: [ActionPerson], _ second: [ActionPerson]) -> Bool {
        func holds(_ people: [ActionPerson], _ person: ActionPerson) -> Bool {
            let name = ActionText.fullName(person.name)
            return people.contains { other in
                if let id = person.speakerID, let otherID = other.speakerID { return id == otherID }
                let otherName = ActionText.fullName(other.name)
                // "Ola" and "Ola Nowak", "Tomek" and "Tomkowi".
                return ActionText.couldName(name, otherName) || ActionText.couldName(otherName, name)
            }
        }
        return first.allSatisfy { holds(second, $0) } && second.allSatisfy { holds(first, $0) }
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
