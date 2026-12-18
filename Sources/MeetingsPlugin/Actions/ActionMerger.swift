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
/// Its own words say who they are. The model's list chooses among several names, and counts alone when the words name
/// nobody who is on a card. Somebody taken off a card leaves it without the texts that name them, and when only the words
/// around the quote named them, the card asks whether it is still for the rest. It also asks when a withdrawal takes
/// nobody off it, although its words and the model both name somebody of it, or would take off only whom the thing is
/// for, beside the name of one who stays.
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
        for (offset, action) in actions.enumerated() {
            all[key(of: action), default: []].append(
                Mention(offset: offset, action: action, to: action.proposal.to.map(Recipient.init)))
        }
        var used: Set<Int> = []
        var groups: [Card] = []
        for mentions in all.values {
            let left = remaining(of: byRecipients(mentions), withdrawals: withdrawals, used: &used)
            groups += left.filter { !$0.mentions.isEmpty }
        }
        let merged = groups.compactMap { group -> Mention? in
            // Latest first; of one quote proposed twice, the later proposal.
            let mentions = group.mentions.sorted {
                let (left, right) = (Moment(of: $0.action), Moment(of: $1.action))
                return left == right ? $0.offset > $1.offset : left > right
            }
            guard var result = mentions.first else { return nil }
            for mention in mentions.dropFirst() { fill(&result.action, from: mention.action) }
            removeTexts(about: group.gone, from: &result.action)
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
    }

    /// Whom one withdrawal is for, of the people of all the cards it is about.
    private enum Reach {
        case everybody
        /// The words name these; `others` are the named ones who are on no card.
        case named(Set<[String]>, others: [[String]])
        /// The words name nobody who is on a card, and the model says these.
        case listed(Set<[String]>)

        init(_ withdrawal: ActionGuard.Withdrawal, known: [[String]]) {
            func meant(by names: [[String]]) -> Set<[String]> {
                Set(known.filter { person in names.contains { ActionNames.areSame($0, person) } })
            }
            let named = withdrawal.recipients(among: known)
            let onCards = meant(by: named)
            let listed = meant(by: withdrawal.people)
            if !named.isEmpty, !onCards.isEmpty || listed.isEmpty {
                let others = named.filter { name in !onCards.contains { ActionNames.areSame($0, name) } }
                self = .named(onCards, others: others)
            } else if !withdrawal.people.isEmpty {
                self = .listed(listed)
            } else {
                let owners = Set(withdrawal.names.owners(among: known).map { known[$0] })
                self = owners.isEmpty ? .everybody : .named(owners, others: [])
            }
        }
    }

    /// The mentions of one title that no withdrawal took back, card by card. A withdrawal goes for every mention of a
    /// card that ended before it, when it is about one of them. Of a promise to several people ("Tomkowi i Oli") it
    /// takes those its own words name, and the rest stays.
    private static func remaining(
        of cards: [[Mention]], withdrawals: [ActionGuard.Withdrawal], used: inout Set<Int>
    ) -> [Card] {
        var left = cards.map { card in
            zip(card, people(of: card)).map { (mention: $0, people: $1.map { ActionText.fullName($0.name) }) }
        }
        var gone = Array(repeating: Set<[String]>(), count: cards.count)
        let known = Array(Set(left.joined().flatMap(\.people)))
        for (index, withdrawal) in withdrawals.enumerated() {
            let about = cards.indices.filter { cards[$0].contains { withdrawal.takesBack($0.action) } }
            if about.isEmpty { continue }
            let reach = Reach(withdrawal, known: known)
            let moment = Moment(of: withdrawal)
            for card in about {
                left[card] = left[card].compactMap { item in
                    guard Moment(after: item.mention.action) <= moment else { return item }
                    let people = taken(from: item.mention.action, for: item.people, by: withdrawal, reach)
                    guard let people else {
                        guard withdrawal.mentions(oneOf: item.people) else { return item }
                        return (asking(item.mention), item.people)
                    }
                    let rest = item.people.filter { !people.contains($0) }
                    if withdrawal.isUnsure(taking: people, leaving: rest) {
                        return (asking(item.mention), item.people)
                    }
                    used.insert(index)
                    if rest.isEmpty || people.isEmpty { return nil }
                    gone[card].formUnion(people)
                    let mention = without(people, item.mention)
                    return (withdrawal.quotes(people) ? mention : asking(mention), rest)
                }
            }
        }
        return zip(left, gone).map { Card(mentions: $0.map(\.mention), gone: $1) }
    }

    /// Those of its people a withdrawal takes off a mention; nobody in particular (an empty set) when it takes the
    /// whole back, and `nil` when it is not about it.
    private static func taken(
        from action: ActionGuard.Guarded, for people: [[String]], by withdrawal: ActionGuard.Withdrawal, _ reach: Reach
    ) -> Set<[String]>? {
        switch reach {
        case .everybody: return []
        case .listed(let listed):
            return !people.isEmpty && people.allSatisfy(listed.contains) ? [] : nil
        case .named(let named, let others):
            let taken = named.intersection(people)
            if !taken.isEmpty { return taken }
            guard withdrawal.people.isEmpty else { return nil }
            // It names somebody who is not on the card: whom the thing is about, when the promise says so too ("ofertę
            // dla Oli"), or anybody, when the card is for nobody else than its speaker.
            let isForNobody = people.isEmpty || action.proposal.kind == .task && !action.isAssigneeNamed
            let isAbout =
                !others.isEmpty && !ActionNames(text: action.proposal.quote).subjects(among: others).isEmpty
            return isForNobody || isAbout ? [] : nil
        }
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

    /// The card asks for whom it still is.
    private static func asking(_ mention: Mention) -> Mention {
        var mention = mention
        mention.action.proposal.unreadable.insert(ActionGuard.peopleField(of: mention.action.proposal.kind))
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
            action.lacksText = true
        }
        if isAboutThem(action.proposal.description) {
            action.proposal.description = ""
            action.lacksText = true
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
            mention.action.proposal.unreadable = whole.action.proposal.unreadable
            mention.action.proposal.question = whole.action.proposal.question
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
            if old.unreadable.contains(.to) {
                $0.unreadable.insert(.to)
                $0.question = $0.question ?? old.question
            }
        }
        take(.participants, ifMissing: later.proposal.participants.isEmpty) {
            $0.participants = old.participants
            if old.unreadable.contains(.participants) {
                $0.unreadable.insert(.participants)
                $0.question = $0.question ?? old.question
            }
        }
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
