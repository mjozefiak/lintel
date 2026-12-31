import Foundation
import LintelKit

/// Merges the actions one meeting promised into one action per task (spec `.ai/specs/2026-12-09-post-meeting-actions.md`,
/// "Detection guard" rule 7, and the spike's §4.4–4.5, the local model's main weakness).
///
/// The key is `(kind, the speaker's stored id, folded title)`: the same promise restated keeps one card, whatever the
/// model proposed, and two speakers with the same label stay two people. A promise whose speaker is not certain, or
/// one without a title, is merged only with the same quote found twice (overlapping windows).
///
/// **Other people, another day or another hour are another matter** (`ActionMatters`), also with the same title: "Demo"
/// with Tomek on Friday and "Demo" with Anna are two cards. They are ready only when the words say it is a second thing;
/// when the words say neither that nor that one corrects the other, each asks whether it still holds.
///
/// **A withdrawal takes a card back when everybody on it is certainly taken off**
/// (`ActionGuard.Withdrawal.taken(from:among:)`). **Every card that is left beside a reported withdrawal asks**, whether
/// the guard believed it or not and whatever was said later: one with its title, or every card of its kind when no card
/// has that title or it has no word. The title is the one the card shows or the one the model gave, before it was cut or
/// anything was taken out of it. Somebody taken off a card leaves it without the texts that name them.
///
/// **A withdrawal that names a day keeps a card promised for another one**, and it asks. When its words name nobody and
/// it is about more than one card, none goes unless the day picks exactly one: every card it is about has a day nothing
/// doubts, and one of those days is the only one said (`heldByTheDay`).
///
/// **Which other cards ask goes by the place in the transcript** (`Trace`), because the model may give the withdrawal
/// the title of the card that replaced the promise, another kind or none. When the promise it takes back is proven
/// (`ActionGuard.reach(quote:promise:)`), a card of any kind asks when its quote stands at most `nearLines` from the
/// promise or the withdrawal, has a title the answer names, or shares a word that says what it is about with the
/// withdrawal or the promise (the list of its lines may miss one); the rule by kind above is then not used for it.
/// When it is not proven, every card of any kind asks whose quote is not later than the withdrawal or shares its word,
/// besides the rule by kind. A proven promise that points at no card said before the withdrawal asks both ways.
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
        /// What the second question about a withdrawal needs of each card, in the order of `actions`.
        var facts: [Facts] = []
        /// Mentions that became part of another card.
        var joined = 0
        /// Mentions a withdrawal took back.
        var takenBack = 0
        /// Withdrawals that took nothing back: their promise is on no card, or their words do not say which it is.
        var idleWithdrawals = 0
    }

    /// A card as the second question about a withdrawal judges it (`ActionWithdrawalCheck.Card`). Nothing here decides
    /// whether a card asks.
    struct Facts: Sendable, Equatable {
        /// Every line of every mention; empty when one of them may stand anywhere.
        var lines: Set<Int>
        /// The titles of its mentions, as given and as shown, folded.
        var titles: Set<String>
        var tookSomebodyOff: Bool
        /// An earlier mention said something the card did not take over because of the withdrawal (`fill`): without
        /// the question it would go without it.
        var leftSomethingOut = false
        /// The question put the card's people among what it cannot read, so taking the question off takes that back.
        var openedPeople = false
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

    /// One reported withdrawal by its place, also one that neither the parser nor the guard took.
    struct Trace: Sendable {
        var reach: ActionGuard.Reach
        /// The titles the answer names for it (`ActionsParser.Report.titles`).
        var titles: Set<String> = []
        /// What its titles, its words and the promise's are about (`ActionAssignment.subjectWords`), and the names
        /// that are left out of that.
        var subjects: Set<String> = []
        /// The same of the titles the answer names alone, compared with a card's titles without the lists of verbs.
        var titleSubjects: Set<String> = []
        var names: Set<String> = []
        /// The words that take it back do not say what is taken back, so the lines of a proven promise are all there is
        /// to go by, and the model may have listed the wrong one.
        var isVague = false
        /// Kind and title as the format took them: the rule by kind goes by these when the promise is not proven.
        var reported: [Reported] = []

        var isProven: Bool { !reach.promise.isEmpty }
        /// Whether it asks the way a withdrawal without a proven promise does: by kind and title, and about every card
        /// up to it.
        var asksWidely: Bool { !isProven || isVague }

        /// Whether a card, by its titles, its quotes and every line they stand on, asks because of this. `lines`: one
        /// list per mention, empty when the quote may stand anywhere.
        fileprivate func asks(titled own: Set<String>, quotes: [String], lines: [[Int]]) -> Bool {
            // A list with a line missing still proves what it names, so a card of the missing line shares its subject.
            // So does a promise told again after a withdrawal nobody can prove.
            func isShared(_ words: Set<String>, _ others: Set<String>) -> Bool {
                words.contains { word in others.contains { ActionAssignment.isSameSubject($0, word) } }
            }
            let words = (own.sorted() + quotes).reduce(into: Set<String>()) {
                $0.formUnion(ActionAssignment.subjectWords($1, names: names))
            }
            let titled = own.reduce(into: Set<String>()) {
                $0.formUnion(ActionAssignment.titleSubjects($1, names: names))
            }
            if isShared(words, subjects) || isShared(titled, titleSubjects) { return true }
            if isProven {
                let said = reach.promise + reach.withdrawal
                let isNear = lines.contains { places in
                    places.isEmpty
                        || places.contains { line in said.contains { abs($0 - line) <= ActionMerger.nearLines } }
                }
                if isNear || !own.isDisjoint(with: titles) { return true }
            }
            guard asksWidely else { return false }
            guard let last = reach.withdrawal.max() else { return true }
            return lines.contains { places in places.min().map { $0 <= last } ?? true }
        }
    }

    /// How many lines from a proven promise or its withdrawal a card still asks (LIN-54, measured on the tuning set).
    static let nearLines = 3

    static func merge(
        _ actions: [ActionGuard.Guarded], withdrawing withdrawals: [ActionGuard.Withdrawal] = []
    ) -> [ActionGuard.Guarded] {
        outcome(of: actions, withdrawing: withdrawals, reported: withdrawals.map { Reported($0.kind, $0.title) })
            .actions
    }

    /// `traces`: every reported withdrawal. `reported`: kind and title of those that are not among them.
    static func outcome(
        of actions: [ActionGuard.Guarded], withdrawing withdrawals: [ActionGuard.Withdrawal],
        reported: [Reported] = [],
        traces: [Trace] = []
    ) -> Outcome {
        let reported = reported + traces.filter(\.asksWidely).flatMap(\.reported)
        var all: [Key: [Mention]] = [:]
        // Names one mention puts side by side are two people in every comparison.
        let named = actions.map { $0.named.map(\.name) }.filter { $0.count > 1 }
        let lists = named.map { $0.map { Set(ActionText.fullName($0)) } }
        let alike = named.flatMap { list in
            let firsts = list.map { Array(ActionText.fullName($0).prefix(1)) }
            return list.indices.filter { place in
                list.indices.contains { $0 != place && ActionNames.areSame(firsts[$0], firsts[place]) }
            }
            .map { list[$0] }
        }
        for (offset, action) in actions.enumerated() {
            var action = action
            action.spoken?.lists += lists
            action.spoken?.listed += alike
            all[key(of: action), default: []].append(Mention(offset: offset, action: action))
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
            let parted = byMatter(mentions, withdrawals: withdrawals)
            var left = remaining(of: parted.cards, withdrawals: withdrawals, used: &used)
            for card in left.indices { left[card].isUnsettled = parted.unsettled.contains(card) }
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
            for card in left.indices {
                left[card].titles = own
                let quotes = left[card].mentions.map(\.action.proposal.quote)
                let lines = left[card].mentions.map(\.action.places)
                left[card].isOpen =
                    left[card].isOpen || isOpen || !left[card].gone.isEmpty
                    || traces.contains { $0.asks(titled: own, quotes: quotes, lines: lines) }
            }
            groups += left.filter { !$0.mentions.isEmpty }
        }
        let merged = groups.compactMap { group -> (mention: Mention, facts: Facts)? in
            // Latest first; of one quote proposed twice, the later proposal.
            let mentions = keepingDisputes(
                withWholeLists(group.mentions).sorted {
                    let (left, right) = (Moment(of: $0.action), Moment(of: $1.action))
                    return left == right ? $0.offset > $1.offset : left > right
                })
            guard var result = mentions.first else { return nil }
            var leftSomethingOut = false
            for mention in mentions.dropFirst()
            where fill(&result.action, from: mention.action, isOpen: group.isOpen) {
                leftSomethingOut = true
            }
            removeTexts(about: group.gone, from: &result.action)
            // Where somebody was taken off, no name is offered: it may be that one.
            if !group.gone.isEmpty { result.action.proposal.suggestedPeople = [] }
            result.action.proposal.offeredPeople =
                group.gone.isEmpty ? offeredPeople(of: mentions.reversed().map(\.action)) : []
            takeOff(group.mentions.map(\.action.similarName), from: &result.action)
            holdDifferentLists(mentions.reversed().map(\.action), in: &result.action)
            result.action.proposal.offerDayOfAnotherSentence()
            let places = group.mentions.map(\.action.places)
            var facts = Facts(
                lines: places.contains([]) ? [] : Set(places.joined()), titles: group.titles.subtracting([""]),
                tookSomebodyOff: !group.gone.isEmpty, leftSomethingOut: leftSomethingOut)
            if group.isOpen {
                // The day said for it is still offered, unconfirmed, with its hour: the card goes on asking about the
                // day when the other question is answered or taken off (LIN-124). One nobody said, or one the words
                // put aside, is not.
                // A kept day leaves nothing out, so the second question may take the other question off such a card.
                if result.action.proposal.isDayHeldBack, result.action.proposal.unconfirmedDate != nil {
                    result.action.proposal.unconfirmedDate = nil
                    facts.leftSomethingOut = true
                }
                result.action.asksBesides = !result.action.proposal.unreadable.isEmpty
                let people = ActionGuard.peopleField(of: result.action.proposal.kind)
                facts.openedPeople = result.action.proposal.unreadable.insert(people).inserted
                result.action.proposal.question = .withdrawalReported
            } else if group.isUnsettled {
                result.action.asksBesides = !result.action.proposal.unreadable.isEmpty
                result.action.proposal.question = .withdrawalReported
            }
            result.action.isUnsettled = group.isUnsettled
            return (result, facts)
        }
        var sorted = merged.sorted { $0.mention.offset < $1.mention.offset }
        for mentions in all.values { nameTheAlike(mentions.map(\.action), in: &sorted) }
        let kept = groups.reduce(0) { $0 + $1.mentions.count }
        return Outcome(
            actions: sorted.map(\.mention.action), facts: sorted.map(\.facts), joined: kept - merged.count,
            takenBack: actions.count - kept, idleWithdrawals: withdrawals.count - used.count)
    }

    /// Two alike names that are two people may end on two cards, one of them with nobody, or with the other's name,
    /// in its field: whoever of the two no card of the title shows, the card of those words names beside the other,
    /// under the question whether these are two things. Nobody goes without a trace (decision of 2026-12-29).
    private static func nameTheAlike(
        _ mentions: [ActionGuard.Guarded], in cards: inout [(mention: Mention, facts: Facts)]
    ) {
        typealias Said = (person: ActionPerson, read: ActionSiblingNames.Read, action: ActionGuard.Guarded)
        /// The cards of the title of `action`: the one of its words, and every one where no card is of them.
        func places(of action: ActionGuard.Guarded) -> [Int] {
            let titled = cards.indices.filter {
                let card = cards[$0].mention.action
                return card.proposal.kind == action.proposal.kind
                    && ActionText.titleKey(card.proposal.title) == ActionText.titleKey(action.proposal.title)
            }
            let own = titled.filter {
                cards[$0].mention.action.utterance == action.utterance
                    && cards[$0].mention.action.position == action.position
            }
            return own.isEmpty ? titled : own
        }
        func shown(on index: Int) -> [ActionPerson] {
            let card = cards[index].mention.action
            return card.proposal.to + card.proposal.participants + (card.proposal.assignee.map { [$0] } ?? [])
                + card.proposal.suggestedPeople + (card.mergedPeople ?? [])
        }
        func first(_ person: ActionPerson) -> String { ActionText.fullName(person.name).first ?? "" }
        func name(_ words: [String]) -> ActionPerson {
            ActionPerson(name: words.map(\.capitalized).joined(separator: " "))
        }
        func warn(_ index: Int, of people: [ActionPerson]) {
            var named = cards[index].mention.action.mergedPeople ?? []
            for person in people where !named.contains(where: { first($0) == first(person) }) {
                named.append(person)
            }
            cards[index].mention.action.mergedPeople = named
        }
        let written: [Said] = mentions.flatMap { action in
            action.named.map { (person: $0, read: action.compared($0.name), action: action) }
        }
        // Every man a card shows by his nominative ("Adamowi" beside "Adama" is one man), found once: a look through
        // the cards for every mention would grow with their square.
        let men = Set(cards.indices.flatMap(shown).map(first)).filter { ActionSiblingNames.bases($0) == [$0] }
        // Somebody the guard took off the field or could not confirm is named under the question too.
        for one in written where one.read.name.first?.first != "?" {
            let others = written.filter { $0.read.isAnother(than: one.read) }
            // A man a card shows where these words can only mean the woman of his name: "Zlecę Zenonie" beside "Zenon".
            let forms = one.read.forms
            let hers = forms.filter { $0.hasSuffix("a") }
            let his = men.filter { man in
                !forms.contains(man) && hers.contains { ActionSiblingNames.isOneFamily($0, man) }
            }
            let ruledOut =
                his.isEmpty ? [] : places(of: one.action).flatMap(shown).filter { his.contains(first($0)) }
            guard !others.isEmpty || !ruledOut.isEmpty else { continue }
            let isShown = places(of: one.action).contains { index in
                shown(on: index).contains {
                    first($0) == one.read.name.first || one.read.forms.contains(first($0))
                }
            }
            if isShown { continue }
            // As the writer spelled it, with its signs, where that is the name the words have.
            var people = ([one] + others).map { said in
                said.read.name == ActionText.fullName(said.person.name) ? said.person : name(said.read.name)
            }
            if others.isEmpty {
                // Her nominative, not the case the writer copied.
                let nominative = one.read.forms.sorted().first { $0.hasSuffix("a") }
                people = ruledOut + (nominative.map { [name([$0])] } ?? people)
            }
            for index in places(of: one.action) { warn(index, of: people) }
        }
        // A word that reads two ways, and one that names somebody the writer did not: whoever a card shows of the two,
        // it names the other beside them.
        let doubts = written.filter { $0.read.name.first?.first == "?" }.map { ($0.read.forms.sorted(), $0.action) }
        let unwritten = mentions.flatMap { action in
            ActionSiblingNames.unwritten(
                action.named.map { ActionText.fullName($0.name) }, words: action.sentence, quoted: action.quoted,
                meeting: (action.spoken?.people ?? []).map(ActionText.fullName),
                isEnglish: action.spoken?.isEnglish ?? false
            )
            .map { ([$0.name.joined(separator: " ")], action) }
        }
        for (said, action) in doubts + unwritten {
            for index in places(of: action) {
                let family = shown(on: index).filter { person in
                    said.contains {
                        ActionSiblingNames.isOneFamily($0, first(person))
                            || ActionSiblingNames.isShortFor($0, first(person))
                            || ActionNames.areOfAPair([$0], [first(person)])
                    }
                }
                // A card with neither asks whom it is for, or is of another matter.
                guard !family.isEmpty else { continue }
                let missing = said.filter { word in !family.contains { first($0) == word } }
                guard !missing.isEmpty else { continue }
                warn(index, of: family + missing.map { name([$0]) })
            }
        }
    }

    private static func first(of name: String) -> String { ActionText.fullName(name).first ?? "" }

    /// Whom the joined card offers under its question (LIN-54), in the order of the conversation: everybody a mention
    /// offers or only suggests, when every mention that names somebody does, and nobody otherwise. Nothing where no
    /// mention offers: the suggestion of a field stands as it did.
    private static func offeredPeople(of mentions: [ActionGuard.Guarded]) -> [ActionPerson] {
        guard mentions.contains(where: { !$0.proposal.offeredPeople.isEmpty }) else { return [] }
        var found: [ActionPerson] = []
        for mention in mentions where mention.namesSomebody {
            let own = mention.proposal.offeredPeople + mention.proposal.suggestedPeople
            guard !own.isEmpty else { return [] }
            for person in own where !found.contains(where: { ActionCardContent.isSame($0, person) }) {
                found.append(person)
            }
        }
        return found
    }

    /// A card made of mentions whose lists of people are not the same is never ready: it may be two things, and it has
    /// one text. It asks, naming everybody (`Guarded.mergedPeople`), and its people field has only who is certainly on
    /// every list, so nobody goes to the text of the other thing. Relaxed after the results for two matters from one
    /// sentence, where the second text is still lost: the card then always asks (decision of 2026-12-29). A mention
    /// that names nobody has no list. `mentions`: in the order they were said, with the writer's names, so also those
    /// the card does not have.
    private static func holdDifferentLists(_ mentions: [ActionGuard.Guarded], in action: inout ActionGuard.Guarded) {
        // A name two people of the meeting carry, said alone, may be either: it is equal to nobody, itself included.
        let spoken = action.spoken
        func isEither(_ person: ActionPerson) -> Bool { (spoken?.carriers(of: person.name).count ?? 0) > 1 }
        typealias Listed = (person: ActionPerson, read: ActionSiblingNames.Read)
        func isSame(_ first: Listed, _ second: Listed) -> Bool {
            if isEither(first.person) || isEither(second.person) { return false }
            if first.read.isAnother(than: second.read) { return false }
            if let one = first.person.speakerID, let other = second.person.speakerID { return one == other }
            return first.read.calls(second.read) || second.read.calls(first.read)
                || ActionSiblingNames.areOneName(first.read.name, second.read.name, apart: spoken?.lists ?? [])
        }
        func isInside(_ people: [Listed], _ list: [Listed]) -> Bool {
            people.allSatisfy { person in list.contains { isSame($0, person) } }
        }
        // Who does a task counts also when it is who speaks, whom the writer's names do not carry.
        let lists = mentions.map { mention -> [Listed] in
            let proposal = mention.proposal
            let people =
                if proposal.kind == .task, let person = proposal.assignee { [person] } else {
                    mention.named.filter { !ActionText.fullName($0.name).isEmpty }
                }
            return people.map { ($0, mention.compared($0.name)) }
        }
        .filter { !$0.isEmpty }
        // One list is compared with nothing.
        guard lists.count > 1, let first = lists.first,
            !lists.allSatisfy({ isInside($0, first) && isInside(first, $0) })
        else { return }
        var everybody: [Listed] = []
        for said in lists.joined() {
            let either = isEither(said.person) ? spoken?.carriers(of: said.person.name) : nil
            var people: [Listed] =
                either?.map { (ActionPerson(name: $0), ActionSiblingNames.Read(name: ActionText.fullName($0))) }
                ?? [said]
            // The words say another name than the writer spelled: it is named as the words have it.
            let name = said.read.name
            if either == nil, name != ActionText.fullName(said.person.name), name.first?.first != "?" {
                people = [(ActionPerson(name: name.map(\.capitalized).joined(separator: " ")), said.read)]
            }
            for one in people where !action.takenOffNames.contains(ActionText.fullName(one.person.name)) {
                if !everybody.contains(where: { $0.read.name == one.read.name && !$0.read.isAnother(than: one.read) })
                    && !everybody.contains(where: { isSame($0, one) })
                {
                    everybody.append(one)
                }
            }
        }
        action.mergedPeople = everybody.map(\.person)
        // A second person the writer's name cannot show is shown by the word of the quote.
        let firsts = everybody.compactMap(\.read.name.first)
        for mention in mentions {
            for first in mention.named.compactMap({ ActionText.fullName($0.name).first }) {
                action.mergedSaid[first] =
                    action.mergedSaid[first]
                    ?? ActionSiblingNames.saidWord(
                        for: first, besides: firsts.filter { $0 != first }, words: mention.sentence,
                        quoted: mention.quoted)
            }
        }
        // By the same voice or the same whole name, and never by a name two people carry.
        let latest = action
        func isCommon(_ person: ActionPerson) -> Bool {
            let read = latest.compared(person.name)
            return !isEither(person)
                && lists.allSatisfy { list in
                    list.contains { ActionCardContent.isSame($0.person, person) && !$0.read.isAnother(than: read) }
                }
        }
        let removed = action.proposal.to.filter { !isCommon($0) }.compactMap(\.address)
        action.proposal.to.removeAll { !isCommon($0) }
        let kept = action.proposal.to.compactMap(\.address)
        action.proposal.toEmails.removeAll { removed.contains($0) && !kept.contains($0) }
        action.proposal.participants.removeAll { !isCommon($0) }
        if let person = action.proposal.assignee, !isCommon(person) { action.proposal.assignee = nil }
        // A suggestion is not certain, so it is common to nothing. Where no mention has a person in its field, the
        // offers stay: the field has nobody either way, and the user picks (decision of 2026-12-29).
        let isCertain = mentions.contains { mention in
            let proposal = mention.proposal
            return proposal.assignee != nil || !proposal.to.isEmpty || !proposal.participants.isEmpty
        }
        guard isCertain else { return }
        action.proposal.suggestedPeople = []
        action.proposal.offeredPeople = []
        action.proposal.suggestedOwnerID = nil
    }

    /// A day the model and the words read differently stays open until words said later give one: a mention with no day,
    /// with one taken from elsewhere or only suggested, or whose quote begins inside the disputed one (the same words
    /// again), answers nothing (LIN-124).
    /// `mentions`: latest first.
    private static func keepingDisputes(_ mentions: [Mention]) -> [Mention] {
        var result = mentions
        var days: Set<ActionDay> = []
        var saidUntil: Moment?
        for index in result.indices.reversed() {
            let action = result[index].action
            if !action.proposal.disputedDays.isEmpty {
                days.formUnion(action.proposal.disputedDays)
                saidUntil = max(Moment(after: action), saidUntil ?? Moment(after: action))
                continue
            }
            guard let end = saidUntil else { continue }
            let proposal = action.proposal
            let givesADay =
                proposal.date != nil && !proposal.isDateFromWeeks && !proposal.isDateSuggested
                && !proposal.isDateFromAnotherSentence
            if givesADay, Moment(of: action) >= end {
                (days, saidUntil) = ([], nil)
            } else {
                result[index].action.proposal.dispute(days)
                result[index].action.refused.insert(.date)
            }
        }
        return result
    }

    private struct Mention {
        var offset: Int
        var action: ActionGuard.Guarded
    }

    private struct Recipient {
        var speakerID: String?
        var read: ActionSiblingNames.Read
    }

    // MARK: Withdrawals

    /// What is left of a card, and the names of those taken off it.
    private struct Card {
        var mentions: [Mention]
        var gone: Set<[String]> = []
        /// A withdrawal was reported for it; set by `remaining` for one that its day left to the user.
        var isOpen = false
        /// The titles of every mention of its title, as given and as shown.
        var titles: Set<String> = []
        /// Another card of its title may be the same matter (`ActionMatters`).
        var isUnsettled = false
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
        var held: Set<Int> = []
        let known = Array(Set(left.joined().flatMap(\.people)))
        for (index, withdrawal) in withdrawals.enumerated() {
            let moment = Moment(of: withdrawal)
            let about = cards.indices.filter { card in
                left[card].contains { withdrawal.takesBack($0.mention.action) }
            }
            let kept = heldByTheDay(about, of: left.map { $0.map(\.mention) }, by: withdrawal, known: known)
            held.formUnion(kept)
            for card in about where !kept.contains(card) {
                left[card] = left[card].compactMap { item in
                    let action = item.mention.action
                    // A ticket its speaker does is for nobody else.
                    let isOwn = action.proposal.kind == .task && !action.isAssigneeNamed
                    let promised = isOwn ? [] : item.people
                    guard Moment(after: action) <= moment,
                        let taken = withdrawal.taken(
                            from: promised, among: known,
                            mine: { action.compared($0.joined(separator: " ")) })
                    else { return item }
                    used.insert(index)
                    if taken.count == Set(promised).count { return nil }
                    gone[card].formUnion(taken)
                    return (without(taken, item.mention), item.people.filter { !taken.contains($0) })
                }
            }
        }
        return cards.indices.map {
            Card(mentions: left[$0].map(\.mention), gone: gone[$0], isOpen: held.contains($0))
        }
    }

    /// Which of the cards a withdrawal is about stay for the user to judge because of the day its words name. It only
    /// ever keeps a card that would have gone.
    private static func heldByTheDay(
        _ about: [Int], of cards: [[Mention]], by withdrawal: ActionGuard.Withdrawal, known: [[String]]
    ) -> [Int] {
        guard let named = withdrawal.days else { return [] }
        let days = about.map { day(of: cards[$0], before: Moment(of: withdrawal)) }
        let isPicked = !days.contains(nil) && days.compactMap { $0 }.filter { named == [$0] }.count == 1
        if about.count > 1, !isPicked, withdrawal.namesNobody(among: known) { return about }
        return zip(about, days).compactMap { card, day in
            guard let day, !named.isEmpty, named != [day] else { return nil }
            return card
        }
    }

    /// The day a card was promised for at that moment; `nil` when it has none, or its latest word of one leaves doubt.
    private static func day(of card: [Mention], before moment: Moment) -> ActionDay? {
        let dated = card.map(\.action).filter {
            Moment(after: $0) <= moment
                && ($0.proposal.date != nil || $0.proposal.unreadable.contains(.date) || $0.refused.contains(.date))
        }
        guard let last = dated.max(by: { Moment(of: $0) < Moment(of: $1) }) else { return nil }
        let proposal = last.proposal
        let isDoubted =
            proposal.isDateUnconfirmed || proposal.isDateSuggested || proposal.isDateFromAnotherSentence
            || proposal.unreadable.contains(.date) || last.refused.contains(.date)
        return isDoubted ? nil : proposal.date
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
        mention.action.proposal.suggestedPeople.removeAll(where: isGone)
        return mention
    }

    /// "Cześć Tomku i Olu, Ola ma rabat" must not go to Tomek alone. Nobody can say which of the words would be right
    /// without Ola, so the user writes the text.
    private static func removeTexts(about gone: Set<[String]>, from action: inout ActionGuard.Guarded) {
        let left = (action.proposal.to + action.proposal.participants).map { ActionText.fullName($0.name) }
        // Somebody promised it again after that is on the card.
        let lists = action.spoken?.lists ?? []
        let away = gone.filter { person in !left.contains { ActionNames.areSame($0, person, apart: lists) } }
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

    /// Takes off a mail or an event whom its words speak against (`ActionGuard.PeopleSaid`): the card asks, without
    /// their address and without offering them. Done on the joined card, so that which cards there are, and which a
    /// withdrawal takes back, does not change (LIN-124).
    private static func takeOff(_ said: [ActionGuard.PeopleSaid], from action: inout ActionGuard.Guarded) {
        let against = said.reduce(into: Set<[String]>()) { $0.formUnion($1.against) }
            .subtracting(said.reduce(into: Set<[String]>()) { $0.formUnion($1.backed) })
        guard !against.isEmpty else { return }
        // Also who is not on the card: naming them as left out would offer them.
        action.takenOffNames += against
        func isOff(_ person: ActionPerson) -> Bool { against.contains(ActionText.fullName(person.name)) }
        let isEvent = action.proposal.kind == .event
        let listed = isEvent ? action.proposal.participants : action.proposal.to
        // Also one only suggested: a full name the words did not bear out.
        let off = (listed + action.proposal.suggestedPeople).filter(isOff)
        guard !off.isEmpty else { return }
        if isEvent {
            action.proposal.participants.removeAll(where: isOff)
        } else {
            action.proposal.to.removeAll(where: isOff)
            let addresses = Set(action.proposal.to.compactMap(\.address))
            action.proposal.toEmails.removeAll { !addresses.contains($0) }
        }
        action.proposal.suggestedPeople.removeAll(where: isOff)
        action.proposal.unreadable.insert(ActionGuard.peopleField(of: action.proposal.kind))
        action.proposal.hasUnconfirmedPerson = true
    }

    // MARK: Matters

    /// The mentions of one title, a list per card (`ActionMatters`), each in the order they were said, and the places of
    /// the cards that ask whether they still hold.
    private static func byMatter(
        _ mentions: [Mention], withdrawals: [ActionGuard.Withdrawal]
    ) -> (cards: [[Mention]], unsettled: Set<Int>) {
        let ordered = mentions.sorted {
            let (left, right) = (Moment(of: $0.action), Moment(of: $1.action))
            return left == right ? $0.offset < $1.offset : left < right
        }
        // The split reads the lists as one promise has them; a card fills its own again, from its own mentions.
        var actions = withWholeLists(ordered).map(\.action)
        let matters = ActionMatters.matters(of: &actions, withdrawals: withdrawals)
        let cards = matters.map { matter in
            matter.members.map { place in
                var mention = ordered[place]
                if actions[place].proposal.hasUnconfirmedPerson { mention.action.proposal.hasUnconfirmedPerson = true }
                return mention
            }
        }
        return (cards, Set(matters.indices.filter { matters[$0].isUnsettled }))
    }

    /// The same words proposed twice, once for "Tomek, Ola" and once for "Tomek": one promise, to both. A card takes
    /// a list only from its own mentions, after the split into matters and the withdrawals.
    private static func withWholeLists(_ mentions: [Mention]) -> [Mention] {
        let lists = mentions.map { mention in
            mention.action.proposal.to.map {
                Recipient(speakerID: $0.speakerID, read: mention.action.compared($0.name))
            }
        }
        return zip(mentions, lists).map { mention, people in
            let apart = mention.action.spoken?.lists ?? []
            guard !people.isEmpty,
                let whole = zip(mentions, lists).first(where: { other, list in
                    list.count > people.count && other.action.utterance == mention.action.utterance
                        && words(of: other.action).overlaps(words(of: mention.action))
                        && isInside(people, list, apart: apart)
                })?.0
            else { return mention }
            var mention = mention
            mention.action.proposal.to = whole.action.proposal.to
            mention.action.proposal.toEmails = whole.action.proposal.toEmails
            // The title is the mention's own; only the list comes from the other one.
            let ownTitle = mention.action.proposal.unreadable.intersection([.title])
            mention.action.proposal.unreadable = whole.action.proposal.unreadable.subtracting([.title]).union(ownTitle)
            if whole.action.proposal.hasUnconfirmedPerson { mention.action.proposal.hasUnconfirmedPerson = true }
            return mention
        }
    }

    private static func words(of action: ActionGuard.Guarded) -> Range<Int> {
        action.position..<action.position + action.length
    }

    private static func isInside(_ people: [Recipient], _ list: [Recipient], apart: [[Set<String>]]) -> Bool {
        people.allSatisfy { person in
            list.contains { other in
                if person.read.isAnother(than: other.read) { return false }
                if let id = person.speakerID, let otherID = other.speakerID { return id == otherID }
                return person.read.calls(other.read) || other.read.calls(person.read)
                    || ActionSiblingNames.areOneName(person.read.name, other.read.name, apart: apart)
            }
        }
    }

    // MARK: Fields

    /// Takes what the later mention does not speak about from an earlier one. `isOpen`: a withdrawal was reported for
    /// the card. Nobody can say whether an earlier "Friday at 10" still holds, so only the people are taken over.
    /// Returns whether `isOpen` kept something of the earlier mention off the card.
    private static func fill(
        _ later: inout ActionGuard.Guarded, from earlier: ActionGuard.Guarded, isOpen: Bool
    ) -> Bool {
        var leftSomethingOut = false
        /// Copies a field with the fact that it was refused: that also stops the mentions before it.
        func take(_ field: ActionGuard.Field, ifMissing isMissing: Bool, _ copy: (inout ActionGuard.Proposal) -> Void) {
            guard isMissing, !later.refused.contains(field) else { return }
            if isOpen, ![.to, .participants, .assignee].contains(field) {
                var filled = later.proposal
                copy(&filled)
                if filled != later.proposal || earlier.refused.contains(field) { leftSomethingOut = true }
                return
            }
            copy(&later.proposal)
            if earlier.refused.contains(field) { later.refused.insert(field) }
        }
        let old = earlier.proposal
        // Whichever mention could not take somebody, the joined card still asks: its list may be the shorter one.
        if old.hasUnconfirmedPerson { later.proposal.hasUnconfirmedPerson = true }
        later.proposal.guestsMeant = max(later.proposal.guestsMeant, old.guestsMeant)
        if old.unreadable.contains(.title) { later.proposal.unreadable.insert(.title) }
        // "W czwartek" and later "do końca tygodnia": the Friday Lintel would suggest does not replace a day that was
        // said, and the user picks.
        if later.proposal.isDateSuggested, !old.isDateSuggested, let said = old.date, said != later.proposal.date {
            later.proposal.date = nil
            later.proposal.isDateSuggested = false
            later.proposal.isDateUnconfirmed = [.event, .task].contains(later.proposal.kind)
            later.refused.insert(.date)
        }
        // A day nobody could read stays a question until a later mention names one; a week counted again names none.
        if old.unreadable.contains(.date), later.proposal.date == nil || later.proposal.isDateFromWeeks {
            later.proposal.date = nil
            later.proposal.unreadable.insert(.date)
            later.proposal.isDateUnconfirmed = true
            // An older suggestion may be one of the two days a later mention disputes.
            if later.proposal.disputedDays.isEmpty, later.proposal.unconfirmedDate == nil,
                let day = old.unconfirmedDate
            {
                // Nobody can say whether an earlier mention's day still holds: an open card does not offer it.
                if isOpen {
                    leftSomethingOut = true
                } else {
                    later.proposal.unconfirmedDate = day
                }
            }
            later.refused.insert(.date)
        }
        take(.date, ifMissing: later.proposal.date == nil) {
            $0.isDateSuggested = old.isDateSuggested
            $0.date = old.date
            $0.datePhrase = old.datePhrase
            $0.isDateUnconfirmed = old.isDateUnconfirmed
            $0.unconfirmedDate = old.unconfirmedDate
            $0.isDateFromAnotherSentence = old.isDateFromAnotherSentence
        }
        later.proposal.suggestedOwnerID = later.proposal.suggestedOwnerID ?? old.suggestedOwnerID
        take(.time, ifMissing: later.proposal.time == nil) {
            $0.time = old.time
            $0.timePhrase = old.timePhrase
            $0.suggestedTime = old.suggestedTime
            $0.suggestedTimeLength = old.suggestedTimeLength
            $0.isSuggestedTimeLengthUnclear = old.isSuggestedTimeLengthUnclear
        }
        take(.duration, ifMissing: later.proposal.durationMinutes == nil) {
            $0.durationMinutes = old.durationMinutes
        }
        take(.to, ifMissing: later.proposal.to.isEmpty) {
            $0.to = old.to
            $0.toEmails = old.toEmails
            if $0.suggestedPeople.isEmpty { $0.suggestedPeople = old.suggestedPeople }
            if old.unreadable.contains(.to) { $0.unreadable.insert(.to) }
        }
        take(.participants, ifMissing: later.proposal.participants.isEmpty) {
            $0.participants = old.participants
            if $0.suggestedPeople.isEmpty { $0.suggestedPeople = old.suggestedPeople }
            if old.unreadable.contains(.participants) { $0.unreadable.insert(.participants) }
        }
        take(.links, ifMissing: later.proposal.links.isEmpty) { $0.links = old.links }
        take(.condition, ifMissing: later.proposal.condition == nil) { $0.condition = old.condition }
        // A promise that depended on something still does, whether its words could be kept or not.
        if earlier.isConditional { later.isConditional = true }
        if earlier.hadContact { later.hadContact = true }
        // A file the promise needs is needed whichever mention is quoted, and a name beats none.
        if later.proposal.attachment?.name == nil, let file = earlier.proposal.attachment {
            later.proposal.attachment = file
        }
        take(.description, ifMissing: later.proposal.description.isEmpty) {
            $0.description = old.description
            $0.uncheckedNumbers = old.uncheckedNumbers
        }
        // The speaker by default is no news: a person named earlier is still the one who does it.
        // "Ticket dla niego" stays a question while the later words name nobody.
        if earlier.asksWhoDoesIt, !later.isAssigneeNamed {
            // The name offered for it goes with the question, unless the later words gave one of their own.
            if !later.refused.contains(.assignee), later.proposal.suggestedPeople.isEmpty {
                later.proposal.suggestedPeople = old.suggestedPeople
            }
            later.proposal.assignee = nil
            later.proposal.unreadable.insert(.assignee)
            later.refused.insert(.assignee)
            later.asksWhoDoesIt = true
        }
        // The later words are the speaker's own, or the writer gives them to the speaker: whom an earlier mention names
        // does not fill them, and nobody can say whose the task is, so the card asks.
        let isNamedEarlier = earlier.isAssigneeNamed || later.isNobodysYet && !earlier.isNobodysYet
        let mayBeSpeakers = later.isOwnPromise || later.isSpeakersByWriter
        if mayBeSpeakers, !later.isAssigneeNamed, !later.refused.contains(.assignee), isNamedEarlier,
            let said = old.assignee, said.speakerID == nil || said.speakerID != later.ownerID
        {
            later.proposal.assignee = nil
            later.proposal.unreadable.insert(.assignee)
            later.refused.insert(.assignee)
            later.asksWhoDoesIt = true
            later.isNobodysYet = false
        }
        // Both stand through the mentions before them.
        if !later.isAssigneeNamed {
            later.isOwnPromise = later.isOwnPromise || earlier.isOwnPromise
            later.isSpeakersByWriter = later.isSpeakersByWriter || earlier.isSpeakersByWriter
        }
        // Where nobody was named, any mention that says who does it answers that.
        if later.isNobodysYet, !earlier.isNobodysYet, !later.refused.contains(.assignee), let said = old.assignee {
            later.proposal.assignee = said
            later.proposal.unreadable.remove(.assignee)
            later.isNobodysYet = false
        }
        take(.assignee, ifMissing: !later.isAssigneeNamed) {
            guard earlier.isAssigneeNamed else { return }
            $0.assignee = old.assignee
        }
        if !later.refused.contains(.assignee), earlier.isAssigneeNamed { later.isAssigneeNamed = true }
        if later.proposal.task == nil {
            if !isOpen { later.proposal.task = old.task } else if old.task != nil { leftSomethingOut = true }
        }
        return leftSomethingOut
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
        // A title taken from the quote says nothing of which matter it is: two of one sentence stay two by the model's.
        let named = action.proposal.isTitleFromQuote ? action.givenTitle : action.proposal.title
        let title = ActionText.titleKey(named)
        guard let owner = action.ownerID, !ActionText.title(named).isEmpty else {
            return Key(
                kind: action.proposal.kind.rawValue, owner: .place(line: action.utterance, position: action.position),
                title: title)
        }
        return Key(kind: action.proposal.kind.rawValue, owner: .speaker(owner), title: title)
    }
}
