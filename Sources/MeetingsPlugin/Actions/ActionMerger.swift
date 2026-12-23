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
/// two emails. A mention that names no recipient belongs to the one said last before it.
///
/// **A withdrawal takes a card back when everybody on it is certainly taken off**
/// (`ActionGuard.Withdrawal.taken(from:among:)`). **Every card that is left beside a reported withdrawal asks**, whether
/// the guard believed it or not and whatever was said later: one with its title, or every card of its kind when no card
/// has that title or it has no word. The title is the one the card shows or the one the model gave, before it was cut or
/// anything was taken out of it. Somebody taken off a card leaves it without the texts that name them.
///
/// The latest mention wins. A field it does not speak about comes from the mention before it, together with its source
/// phrase; a field the guard refused there stays empty, because an older value is no longer what was said. Beside a
/// withdrawal only the people are taken over. The person named earlier stays the assignee until a later quote gives the
/// task to somebody, its own speaker included. A withdrawal that begins after the end of a promise and is about it
/// removes that mention and every one before it, so a promise made again later starts from nothing.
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

    /// What the model says was taken back, whether the guard believes it or not. Its title is compared by the words
    /// alone (`ActionText.title`): cards are joined and taken back strictly (`titleKey`), and asking is wide, so a
    /// withdrawal of "Raport" also asks about "Raport™".
    struct Reported: Hashable {
        var kind: String
        var title: String

        fileprivate init(kind: String, title: String) { (self.kind, self.title) = (kind, title) }

        init(_ kind: ActionKind, _ title: String) {
            self.init(kind: kind.rawValue, title: ActionText.title(title))
        }

        /// The title before the parser cut it (`ActionsParser.Withdrawal.givenTitle`).
        init(_ kind: ActionKind, given title: String) {
            self.init(kind: kind.rawValue, title: ActionText.title(title))
        }
    }

    static func merge(
        _ actions: [ActionGuard.Guarded], withdrawing withdrawals: [ActionGuard.Withdrawal] = []
    ) -> [ActionGuard.Guarded] {
        outcome(of: actions, withdrawing: withdrawals, reported: withdrawals.map { Reported($0.kind, $0.title) })
            .actions
    }

    static func outcome(
        of actions: [ActionGuard.Guarded], withdrawing withdrawals: [ActionGuard.Withdrawal], reported: [Reported]
    ) -> Outcome {
        var all: [Key: [Mention]] = [:]
        for (offset, action) in actions.enumerated() {
            all[key(of: action), default: []].append(
                Mention(offset: offset, action: action, to: action.proposal.to.map(Recipient.init)))
        }
        var used: Set<Int> = []
        var groups: [Card] = []
        let titles = Set(
            all.flatMap { key, mentions in
                [Reported(kind: key.kind, title: ActionText.title(key.title))]
                    + mentions.flatMap {
                        [
                            Reported(kind: key.kind, title: ActionText.title($0.action.givenTitle)),
                            Reported(kind: key.kind, title: ActionText.title($0.action.shownTitle)),
                        ]
                    }
            })
        for (key, mentions) in all {
            var left = remaining(of: byRecipients(mentions), withdrawals: withdrawals, used: &used)
            // As the model gave it and as the card shows it: a cut or the guard may take words out, and a quote stands
            // for no title.
            let own = Set(
                mentions.flatMap {
                    [ActionText.title($0.action.givenTitle), ActionText.title($0.action.shownTitle)]
                }
            )
            .union([ActionText.title(key.title)])
            // A title without a word says nothing about which card is meant.
            let isOpen = reported.contains {
                $0.kind == key.kind && ($0.title.isEmpty || own.contains($0.title) || !titles.contains($0))
            }
            // The guard goes by a title after the cut and the cleaning, so it can take somebody off a card with another
            // one, and the card may show its quote after that. It asks too.
            for card in left.indices { left[card].isOpen = isOpen || !left[card].gone.isEmpty }
            groups += left.filter { !$0.mentions.isEmpty }
        }
        let merged = groups.compactMap { group -> Mention? in
            // Latest first; of one quote proposed twice, the later proposal.
            let mentions = group.mentions.sorted {
                let (left, right) = (Moment(of: $0.action), Moment(of: $1.action))
                return left == right ? $0.offset > $1.offset : left > right
            }
            guard var result = mentions.first else { return nil }
            for mention in mentions.dropFirst() { fill(&result.action, from: mention.action, isOpen: group.isOpen) }
            removeTexts(about: group.gone, from: &result.action)
            if group.isOpen {
                result.action.proposal.unreadable.insert(ActionGuard.peopleField(of: result.action.proposal.kind))
                result.action.proposal.question = .withdrawalReported
            }
            return result
        }
        let kept = groups.reduce(0) { $0 + $1.mentions.count }
        return Outcome(
            actions: merged.sorted { $0.offset < $1.offset }.map(\.action), joined: kept - merged.count,
            takenBack: actions.count - kept, idleWithdrawals: withdrawals.count - used.count)
    }

    private struct Mention {
        var offset: Int
        var action: ActionGuard.Guarded
        /// `proposal.to` as it is compared, read once: the cards of a title are compared with each other.
        var to: [Recipient]
    }

    private struct Recipient {
        var speakerID: String?
        var name: [String]

        init(_ person: ActionPerson) {
            speakerID = person.speakerID
            name = ActionText.fullName(person.name)
        }
    }

    // MARK: Withdrawals

    /// What is left of a card, and the names of those taken off it.
    private struct Card {
        var mentions: [Mention]
        var gone: Set<[String]> = []
        /// A withdrawal was reported for it.
        var isOpen = false
    }

    /// The mentions of one title that no withdrawal took back, card by card. A withdrawal goes for every mention that ended
    /// before it, when it is about one of its card. A mention is gone only when everybody it is for is certainly taken
    /// off. What is left of it is without those the words name, or whole when they do not say who.
    private static func remaining(
        of cards: [[Mention]], withdrawals: [ActionGuard.Withdrawal], used: inout Set<Int>
    ) -> [Card] {
        var left = cards.map { card in
            zip(card, people(of: card)).map { (mention: $0, people: $1.map { ActionText.fullName($0.name) }) }
        }
        var gone = Array(repeating: Set<[String]>(), count: cards.count)
        let known = Array(Set(left.joined().flatMap(\.people)))
        for (index, withdrawal) in withdrawals.enumerated() {
            let moment = Moment(of: withdrawal)
            for card in cards.indices where cards[card].contains(where: { withdrawal.takesBack($0.action) }) {
                left[card] = left[card].compactMap { item in
                    let action = item.mention.action
                    // A ticket its speaker does is for nobody else.
                    let isOwn = action.proposal.kind == .task && !action.isAssigneeNamed
                    let promised = isOwn ? [] : item.people
                    guard Moment(after: action) <= moment,
                        let taken = withdrawal.taken(from: promised, among: known)
                    else { return item }
                    used.insert(index)
                    if taken.count == Set(promised).count { return nil }
                    gone[card].formUnion(taken)
                    return (without(taken, item.mention), item.people.filter { !taken.contains($0) })
                }
            }
        }
        return zip(left, gone).map { Card(mentions: $0.map(\.mention), gone: $1) }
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

    private static func without(_ people: Set<[String]>, _ mention: Mention) -> Mention {
        func isGone(_ person: ActionPerson) -> Bool { people.contains(ActionText.fullName(person.name)) }
        var mention = mention
        let gone = mention.action.proposal.to.filter(isGone).compactMap(\.address)
        mention.action.proposal.to.removeAll(where: isGone)
        mention.action.proposal.toEmails.removeAll(where: gone.contains)
        mention.action.proposal.participants.removeAll(where: isGone)
        return mention
    }

    /// "Cześć Tomku i Olu, Ola ma rabat" must not go to Tomek alone. Nobody can say which of the words would be right
    /// without Ola, so the user writes the text.
    private static func removeTexts(about gone: Set<[String]>, from action: inout ActionGuard.Guarded) {
        let left = (action.proposal.to + action.proposal.participants).map { ActionText.fullName($0.name) }
        // Somebody promised it again after that is on the card.
        let away = gone.filter { person in !left.contains { ActionNames.areSame($0, person) } }
        guard !away.isEmpty else { return }
        let people = Array(away) + left
        func isAboutThem(_ text: String) -> Bool {
            ActionNames(text: text).mentioned(among: people).contains { $0 < away.count }
        }
        if isAboutThem(action.proposal.title) {
            action.proposal.title = ""
        }
        if isAboutThem(action.proposal.description) {
            action.proposal.description = ""
        }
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
            let people = mention.to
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
            let people = mention.to
            guard !people.isEmpty,
                let whole = mentions.first(where: { other in
                    let list = other.to
                    return list.count > people.count && other.action.utterance == mention.action.utterance
                        && words(of: other.action).overlaps(words(of: mention.action)) && isInside(people, list)
                })
            else { return mention }
            var mention = mention
            mention.action.proposal.to = whole.action.proposal.to
            mention.action.proposal.toEmails = whole.action.proposal.toEmails
            // The title is the mention's own; only the list comes from the other one.
            let ownTitle = mention.action.proposal.unreadable.intersection([.title])
            mention.action.proposal.unreadable = whole.action.proposal.unreadable.subtracting([.title]).union(ownTitle)
            mention.to = whole.to
            return mention
        }
    }

    private static func words(of action: ActionGuard.Guarded) -> Range<Int> {
        action.position..<action.position + action.length
    }

    private static func recipients(of card: [Mention]) -> [Recipient] {
        card.first { !$0.to.isEmpty }?.to ?? []
    }

    /// Every person of one list is in the other.
    private static func areSame(_ first: [Recipient], _ second: [Recipient]) -> Bool {
        isInside(first, second) && isInside(second, first)
    }

    private static func isInside(_ people: [Recipient], _ list: [Recipient]) -> Bool {
        people.allSatisfy { person in
            list.contains { other in
                if let id = person.speakerID, let otherID = other.speakerID { return id == otherID }
                return ActionNames.areSame(person.name, other.name)
            }
        }
    }

    // MARK: Fields

    /// Takes what the later mention does not speak about from an earlier one. `isOpen`: a withdrawal was reported for
    /// the card. Nobody can say whether an earlier "Friday at 10" still holds, so only the people are taken over.
    private static func fill(_ later: inout ActionGuard.Guarded, from earlier: ActionGuard.Guarded, isOpen: Bool) {
        /// Copies a field with the fact that it was refused: that also stops the mentions before it.
        func take(_ field: ActionGuard.Field, ifMissing isMissing: Bool, _ copy: (inout ActionGuard.Proposal) -> Void) {
            guard isMissing, !later.refused.contains(field) else { return }
            if isOpen, ![.to, .participants, .assignee].contains(field) { return }
            copy(&later.proposal)
            if earlier.refused.contains(field) { later.refused.insert(field) }
        }
        let old = earlier.proposal
        if old.unreadable.contains(.title) { later.proposal.unreadable.insert(.title) }
        // "W czwartek" and later "do końca tygodnia": the Friday Lintel would suggest does not replace a day that was
        // said, and the user picks.
        if later.proposal.isDateSuggested, !old.isDateSuggested, let said = old.date, said != later.proposal.date {
            later.proposal.date = nil
            later.proposal.isDateSuggested = false
            later.refused.insert(.date)
        }
        take(.date, ifMissing: later.proposal.date == nil) {
            $0.isDateSuggested = old.isDateSuggested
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
            if old.unreadable.contains(.to) { $0.unreadable.insert(.to) }
        }
        take(.participants, ifMissing: later.proposal.participants.isEmpty) {
            $0.participants = old.participants
            if old.unreadable.contains(.participants) { $0.unreadable.insert(.participants) }
        }
        take(.links, ifMissing: later.proposal.links.isEmpty) { $0.links = old.links }
        take(.condition, ifMissing: later.proposal.condition == nil) { $0.condition = old.condition }
        // A promise that depended on something still does, whether its words could be kept or not.
        if earlier.isConditional { later.isConditional = true }
        if earlier.hadContact { later.hadContact = true }
        take(.description, ifMissing: later.proposal.description.isEmpty) { $0.description = old.description }
        // The speaker by default is no news: a person named earlier is still the one who does it.
        // "Ticket dla niego" stays a question while the later words name nobody.
        if earlier.asksWhoDoesIt, !later.isAssigneeNamed {
            later.proposal.assignee = nil
            later.proposal.unreadable.insert(.assignee)
            later.refused.insert(.assignee)
            later.asksWhoDoesIt = true
        }
        take(.assignee, ifMissing: !later.isAssigneeNamed) {
            guard earlier.isAssigneeNamed else { return }
            $0.assignee = old.assignee
        }
        if !later.refused.contains(.assignee), earlier.isAssigneeNamed { later.isAssigneeNamed = true }
        if !isOpen, later.proposal.task == nil { later.proposal.task = old.task }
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
        let title = ActionText.titleKey(action.proposal.title)
        guard let owner = action.ownerID, !ActionText.title(action.proposal.title).isEmpty else {
            return Key(
                kind: action.proposal.kind.rawValue, owner: .place(line: action.utterance, position: action.position),
                title: title)
        }
        return Key(kind: action.proposal.kind.rawValue, owner: .speaker(owner), title: title)
    }
}
