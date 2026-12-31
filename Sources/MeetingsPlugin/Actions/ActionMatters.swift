import Foundation
import LintelKit

/// Which mentions of one kind, voice and title are one matter (spec `2026-12-09-post-meeting-actions`, "Detection
/// guard" rule 7; decision of 2026-12-28).
///
/// Mentions that name other people, another day or another hour are other matters, each a card of its own with its own
/// person and day. A correction keeps one card with the later value. Where somebody comes in whom the matter does not
/// have, the words that correct count only beside that name: elsewhere they are talk about something else. A list of the
/// same people, shortened, is the same matter and keeps everybody.
///
/// Where a mention goes is all the words decide here. Whether a card is ready is one rule: it is the one card of its
/// title and every mention says the same (decision of 2026-12-29).
///
/// Pure: it reads the mentions and the transcript they carry.
struct ActionMatters {
    /// The transcript as a mention carries it to `ActionMerger`.
    struct Spoken: Sendable, Equatable {
        /// Its speakers and the guests of its invite, without a name that only begins another.
        var people: [String] = []
        /// Names of one list with one first name: two people, in the meeting or not, so a bare name of theirs is either.
        var listed: [String] = []
        /// Lists of names whose entries are different people: the meeting's people, and every list a mention gave.
        var lists: [[Set<String>]] = []

        /// Whom of the meeting a name may mean: who carries its words as they are, else who may be called so.
        func carriers(of name: String) -> [String] {
            let words = ActionText.fullName(name)
            guard !words.isEmpty else { return [] }
            var known = people
            for name in listed where !known.contains(where: { ActionText.fullName($0) == ActionText.fullName(name) }) {
                known.append(name)
            }
            let exact = known.filter { Set(words).isSubset(of: ActionText.fullName($0)) }
            return exact.isEmpty ? known.filter { ActionText.couldName(words, ActionText.fullName($0)) } : exact
        }
        var meetingDay: ActionDay
        /// The text of each line by its number (`ActionGuard.Guarded.utterance`).
        var lines: [Int: String]
        /// The words of the names of its speakers and of the guests of its invite.
        var names: [String] = []
        /// "No" stands for itself only in an English meeting: in Polish it is a filler.
        var isEnglish = false
    }

    struct Matter {
        /// Places in the list of mentions, in the order they were said.
        var members: [Int]
        /// Its card asks whether it still holds: it may be another card's matter, or gone.
        var isUnsettled = false
    }

    private struct Person {
        var speakerID: String?
        var name: [String]
        /// `ActionSiblingNames.Read.forms`.
        var forms: Set<String> = []
        /// `ActionSiblingNames.Read.isDerived`.
        var isDerived = false
        /// `ActionSiblingNames.Read.isCalled`.
        var isCalled = false
        /// `ActionSiblingNames.Read.isSurnameInCase`.
        var isSurnameInCase = false
        /// The guard put it on the card or suggests it, rather than only the writer naming it.
        var isTaken: Bool
        /// `Spoken.lists`.
        var lists: [[Set<String>]] = []

        private var read: ActionSiblingNames.Read {
            ActionSiblingNames.Read(
                name: name, forms: forms, isDerived: isDerived, isCalled: isCalled, isSurnameInCase: isSurnameInCase)
        }

        func isSame(as other: Person) -> Bool {
            if read.isAnother(than: other.read) { return false }
            if let speakerID, let otherID = other.speakerID { return speakerID == otherID }
            return read.calls(other.read) || other.read.calls(read)
                || ActionSiblingNames.areOneName(name, other.name, apart: lists)
        }
    }

    /// The day or the hour a mention speaks of. `day` is `nil` for words no day could be read from.
    private struct Term {
        var day: ActionDay?
        var words: String
        /// The day is read from the words, not only suggested or left open.
        var isRead: Bool

        func differs(from other: Term) -> Bool {
            // "Za tydzień w piontek" and "za tydzień": one of them was not read, and one begins the other.
            if !isRead || !other.isRead, !words.isEmpty, !other.words.isEmpty,
                (words + " ").hasPrefix(other.words + " ") || (other.words + " ").hasPrefix(words + " ")
            {
                return false
            }
            if let day, let otherDay = other.day { return day != otherDay }
            return words != other.words
        }
    }

    private struct Values {
        var people: [Person] = []
        var term: Term?
        var time: String?

        var isBare: Bool { people.isEmpty && term == nil && time == nil }
    }

    private struct Word {
        var line: Int
        var index: Int
        /// Folded, and as it was said in lower case.
        var text: String
        var startsClause: Bool
        var startsSentence: Bool
        var isCapitalised: Bool
    }

    private struct Group {
        var matter: Matter
        /// What is now said of it: everybody, and the latest day and hour.
        var values: Values
        /// The place among all mentions of the latest one that said something of it.
        var said: Int
        /// The one of its mentions whose list of people the matter has now.
        var listed: Int
    }

    private var actions: [ActionGuard.Guarded]
    private let values: [Values]
    /// The words of the names of the meeting and of those the mentions speak of.
    private let names: Set<String>
    private let withdrawals: [ActionGuard.Withdrawal]
    private var groups: [Group] = []
    /// The words of each line read so far.
    private var read: [Int: [Word]] = [:]
    /// A correction stands at most this many lines before the mention that carries it.
    private static let reach = 5

    /// `actions`: the mentions of one kind, voice and title, in the order they were said. A withdrawal between two
    /// mentions makes the later one take the earlier one's place.
    static func matters(
        of actions: inout [ActionGuard.Guarded], withdrawals: [ActionGuard.Withdrawal]
    ) -> [Matter] {
        guard actions.count > 1 else { return actions.isEmpty ? [] : [Matter(members: [0])] }
        var reading = ActionMatters(actions, withdrawals: withdrawals)
        reading.place()
        reading.nameWhoWasLeftOut()
        reading.askUnlessAllSayTheSame()
        actions = reading.actions
        return reading.groups.map { group in
            var matter = group.matter
            matter.members.sort()
            return matter
        }
    }

    private init(_ actions: [ActionGuard.Guarded], withdrawals: [ActionGuard.Withdrawal]) {
        self.actions = actions
        self.withdrawals = withdrawals
        let values = actions.map(Self.values)
        self.values = values
        names = Set(
            values.flatMap { $0.people.flatMap(\.name) }
                + actions.flatMap { $0.named.flatMap { ActionText.fullName($0.name) } }
                + (actions.first?.spoken?.names ?? []))
    }

    private mutating func place() {
        for place in actions.indices where !values[place].isBare { add(place) }
        // What names nobody and no day belongs to the one matter there is; with more, nobody can say to which.
        for place in actions.indices where values[place].isBare { addBare(place) }
    }

    // MARK: The gate

    /// The one rule for every way of joining (decision of 2026-12-29): a card is ready only when it is the one card of
    /// its title and no mention of the title says other people, another day or another hour. One that names nobody or no
    /// day contradicts nothing; a shorter or a longer list does. Else every card of the title asks. "The same" does not
    /// carry over ("in a week" fits Friday and Monday alike), so every mention is held against every other.
    private mutating func askUnlessAllSayTheSame() {
        let known = values.flatMap(\.people)
        let said = actions.indices.map { whatWasSaid(in: $0, known: known) }
        let people = said.map(\.people).filter { !$0.isEmpty }
        let doers = actions.compactMap(Self.doer)
        let days = said.compactMap(\.day)
        let hours = said.map(\.hours).filter { !$0.isEmpty }
        let isTheSame =
            groups.count == 1 && people.allSatisfy { list in people.allSatisfy { isSameList(list, $0) } }
            && doers.allSatisfy { doer in doers.allSatisfy { doer.isSame(as: $0) } }
            && days.allSatisfy { day in days.allSatisfy { !day.differs(from: $0) } }
            && hours.allSatisfy { hour in hours.allSatisfy { Self.isSameHour(hour, $0) } }
        guard !isTheSame else { return }
        for index in groups.indices { groups[index].matter.isUnsettled = true }
    }

    /// What one mention says, for the gate alone: the writer's fields, and where one is missing, what the quote says.
    /// Nothing heard here reaches a card. A mention with no other beside it is not read again.
    private func whatWasSaid(in place: Int, known: [Person]) -> (people: [Person], day: Term?, hours: Set<Int>) {
        let action = actions[place]
        let proposal = action.proposal
        var people = values[place].people
        var day = Self.saidDay(proposal)
        // Only an event's card shows an hour.
        let hour = values[place].time.flatMap(ActionDateResolver.minutes)
        var hours: Set<Int> = hour.map { [$0] } ?? []
        guard actions.count > 1, let spoken = action.spoken else { return (people, day, hours) }
        let tokens = ActionText.tokens(proposal.quote)
        if people.isEmpty {
            people = known.filter { person in tokens.contains { isHeard($0, as: person) } }
            people += spoken.names
                .filter { name in
                    !known.contains { $0.name.contains(name) } && tokens.contains { ActionText.isForm($0, of: name) }
                }
                .map { Person(speakerID: nil, name: [$0], isTaken: false) }
        }
        // A message has no day.
        if day == nil, proposal.kind != .message {
            let read = ActionDateResolver(meetingDay: spoken.meetingDay).resolve(proposal.quote)
            if read.count == 1 {
                day = Term(day: read.first, words: "", isRead: true)
            } else if !read.isEmpty || tokens.contains(where: ActionDateResolver.isDay) {
                day = Term(day: nil, words: tokens.joined(separator: " "), isRead: false)
            }
        }
        if proposal.kind == .event, hour == nil {
            var words = proposal.quote
            // "11.12" given as the day is no hour.
            if let phrase = proposal.datePhrase, ActionRegex.contains("\\d{1,2}\\.\\d{1,2}", in: phrase) {
                words = words.replacingOccurrences(of: phrase, with: " ")
            }
            hours = ActionTimeHint.times(in: words, isStrict: true)
        }
        return (people, day, hours)
    }

    /// "O trzeciej" is 15:00 as well as 3:00, and neither is 10:00.
    private static func isSameHour(_ first: Set<Int>, _ second: Set<Int>) -> Bool {
        !first.isDisjoint(with: second) && Set(first.map { $0 % 720 }) == Set(second.map { $0 % 720 })
    }

    /// Who does a task, also when it is who speaks: a task taken over by or from them is another person's.
    private static func doer(of action: ActionGuard.Guarded) -> Person? {
        guard action.proposal.kind == .task, let person = action.proposal.assignee else { return nil }
        let read = action.compared(person.name)
        return Person(
            speakerID: person.speakerID, name: read.name, forms: read.forms, isDerived: read.isDerived,
            isCalled: read.isCalled, isSurnameInCase: read.isSurnameInCase,
            isTaken: true,
            lists: action.spoken?.lists ?? [])
    }

    /// Whom a mention of the matter names and its card no longer has, the card names: nobody goes without a trace. A task
    /// has one person and no list to say it of.
    private mutating func nameWhoWasLeftOut() {
        for group in groups
        where group.matter.members.contains(where: { !isInside(values[$0].people, group.values.people) }) {
            for place in group.matter.members where actions[place].proposal.kind != .task {
                actions[place].proposal.hasUnconfirmedPerson = true
            }
        }
    }

    /// The lines shortly before a mention up to the end of its sentence, in sentences, and those of its quote.
    private mutating func region(
        of action: ActionGuard.Guarded
    ) -> (words: [Word], sentences: [Range<Int>], quoted: [Int])? {
        guard let spoken = action.spoken else { return nil }
        let all = words(lines: max(1, action.utterance - Self.reach)...action.utterance, of: spoken)
        var end =
            all.firstIndex { ($0.line, $0.index) >= (action.utterance, action.position + action.length) }
            ?? all.count
        while end < all.count, !all[end].startsSentence { end += 1 }
        let region = Array(all[0..<end])
        let sentences = Between.parts(region, 0..<region.count) { $0.startsSentence }
        let quoted = sentences.indices.filter { sentence in
            sentences[sentence].contains { index in
                region[index].line == action.utterance && region[index].index >= action.position
                    && region[index].index < action.position + action.length
            }
        }
        return (region, sentences, quoted)
    }

    // MARK: Placing

    private mutating func add(_ place: Int) {
        let new = values[place]
        guard !groups.isEmpty else { return start(place) }
        let last = groups.indices.max { groups[$0].said < groups[$1].said } ?? 0
        let said = wordsSay(place)
        if said.isOneMore, !isProposedAlready(place) { return start(place) }
        // A second thing said by a strong word is one before anything the words put aside.
        if said.isStrong { return addSecond(place, isNumbered: said.isNumberedSecond) }
        // "Nie Tomek, tylko Anna", "nie w piątek": whose value the words put aside.
        if let found = putAside(by: place) {
            // Somebody else at a new day, with nobody set aside, takes nobody's place.
            if !found.isExcluding, isSomebodyElse(new.people, than: groups[found.group].values.people) {
                return start(place)
            }
            // Somebody set aside moves no mention away from the matter whose people and day it says.
            if let full = fullMatch(new), full != found.group { return join(place, to: full) }
            // Nor do the people of another matter take the place of somebody set aside, also with no day said. At
            // another day or hour than that matter's it is a card of its own.
            let others =
                isInside(groups[found.group].values.people, new.people)
                ? [] : groups.indices.filter { isSameList(new.people, groups[$0].values.people) }
            if !others.isEmpty {
                guard let other = others.last(where: { !isAtAnotherTime(new, groups[$0].values) }) else {
                    return start(place)
                }
                return join(place, to: other)
            }
            // Something was put aside, also where nothing takes its place: the card asks.
            groups[found.group].matter.isUnsettled = true
            return join(place, to: found.group)
        }
        // A correction that fits more than one matter is a card of its own, with no hour of any. Who names nobody fits
        // them all.
        let fits = groups.indices.filter { isInside(new.people, groups[$0].values.people) }
        let latest = fits.max { groups[$0].said < groups[$1].said }
        if let latest, fits.count > 1, fits.contains(where: { isAtAnotherTime(new, groups[$0].values) }),
            corrects(place, groups[latest], between(groups[latest], place))
        {
            return start(place)
        }
        var fitting: [Int] = []
        for index in groups.indices {
            let old = groups[index].values
            guard !differ(new, old, kind: actions[place].proposal.kind) else { continue }
            // Another list without words that correct it is another card.
            if new.people.isEmpty || old.people.isEmpty || isSameList(new.people, old.people)
                || restricts(place, of: old)
                || corrects(place, groups[index], between(groups[index], place))
            {
                fitting.append(index)
            }
        }
        if !fitting.isEmpty {
            let exact = fitting.filter { isSameList(new.people, groups[$0].values.people) }
            let pool = exact.isEmpty ? fitting : exact
            let picked = pool.max { groups[$0].said < groups[$1].said } ?? pool[0]
            // "Demo w piątek" after two demos: nobody can say which.
            if isAloneOfMany(place, in: groups[picked].values) { return start(place) }
            // A second thing with somebody the matter does not have takes none of its day and hour.
            let isMore = !isInside(new.people, groups[picked].values.people)
            if isMore, second(place, groups[picked]).isSaid { return start(place) }
            return join(place, to: picked)
        }
        if let target = groups.indices.reversed().first(where: { isTakenBack(groups[$0], before: place) }) {
            return join(place, to: target)
        }
        // A correction that names somebody of an earlier matter is about that one, not about the latest.
        let target = (new.people.isEmpty ? nil : latest) ?? last
        let words = between(groups[target], place)
        let isCorrection = corrects(place, groups[target], words)
        let isSecond = second(place, groups[target]).isSaid
        // With a day or hour of the latest matter it may be about that one as well.
        if isCorrection, !isSecond, !speaks(new, of: groups[last].values, not: groups[target].values) {
            // "Demo z Olą przesunę na środę" after Tomek's on Friday sets nobody aside.
            if isSomebodyElse(new.people, than: groups[target].values.people), movesOnlyTheTime(words) {
                return start(place)
            }
            return join(place, to: target)
        }
        start(place)
    }

    private func isSomebodyElse(_ new: [Person], than old: [Person]) -> Bool {
        !new.isEmpty && !old.isEmpty && !new.contains { isAmong($0, old) }
    }

    /// "Przesunę", "I'd rather": the words of its sentence move a time and say nothing of whose it is. "Jednak",
    /// "actually" or "instead" beside the new person change the person.
    private func movesOnlyTheTime(_ between: Between) -> Bool {
        let words = between.words[between.own].map(\.text)
        return words.contains { ActionDateResolver.isMoving($0) || $0 == "rather" }
            && !words.contains { $0 != "rather" && ActionDateResolver.takingBack.contains($0) }
    }

    /// The matter whose people, day and hour the mention says, all of them.
    private func fullMatch(_ new: Values) -> Int? {
        guard let term = new.term else { return nil }
        return groups.indices.last { index in
            let old = groups[index].values
            return isSameList(new.people, old.people) && old.term.map { !term.differs(from: $0) } == true
                && (new.time == nil || new.time == old.time)
        }
    }

    /// "Osobno", "drugie demo": a card of its own. With the people of a matter and nothing new said of it, it may be that
    /// one said again: one card, which asks, so the second thing does not go without a word.
    private mutating func addSecond(_ place: Int, isNumbered: Bool) {
        let new = values[place]
        let same = groups.indices.last { index in
            let old = groups[index].values
            return isSameList(new.people, old.people) && !isAtAnotherTime(new, old)
                && (new.term == nil || old.term != nil) && (new.time == nil || old.time != nil)
                // A list changed to these people is not the matter they were said of.
                && groups[index].matter.members.allSatisfy { isInside(values[$0].people, old.people) }
                // "Drugi przegląd" with no day or hour is not the only one said again, unless the words are the very
                // same; of a matter that is the second one already it is that one.
                && (!isNumbered || index > 0 || new.term != nil || new.time != nil
                    || groups[index].matter.members.contains { overlaps(actions[$0], actions[place]) })
        }
        guard let same else { return start(place) }
        groups[same].matter.isUnsettled = true
        join(place, to: same)
    }

    private mutating func addBare(_ place: Int) {
        guard !groups.isEmpty, !wordsSay(place).isOneMore || isProposedAlready(place) else { return start(place) }
        let action = actions[place]
        if let found = putAside(by: place) {
            groups[found.group].matter.isUnsettled = true
            return join(place, to: found.group)
        }
        // The same words proposed twice are one mention.
        if let same = groups.indices.first(where: { group in
            groups[group].matter.members.contains { overlaps(actions[$0], action) }
        }) {
            return join(place, to: same)
        }
        let before = groups.indices.filter { groups[$0].said < place }.max { groups[$0].said < groups[$1].said }
        join(place, to: before ?? 0)
    }

    private mutating func start(_ place: Int) {
        groups.append(Group(matter: Matter(members: [place]), values: values[place], said: place, listed: place))
    }

    private mutating func join(_ place: Int, to target: Int) {
        let new = values[place]
        let old = groups[target].values
        // "Też", "also" never takes somebody's place: another list is another card.
        let isDisjointPart =
            !new.people.isEmpty && !old.people.isEmpty && !isInside(new.people, old.people)
            && !isInside(old.people, new.people)
        if isDisjointPart && wordsSay(place).isAlso { return start(place) }
        groups[target].matter.members.append(place)
        // The card has the list of the latest mention that says one.
        if !new.people.isEmpty { groups[target].listed = place }
        if !new.people.isEmpty { groups[target].values.people = new.people }
        groups[target].values.term = new.term ?? groups[target].values.term
        groups[target].values.time = new.time ?? groups[target].values.time
        if !values[place].isBare { groups[target].said = max(groups[target].said, place) }
    }

    private func list(_ action: ActionGuard.Guarded) -> [ActionPerson] {
        switch action.proposal.kind {
        case .event: action.proposal.participants
        case .task: action.proposal.assignee.map { [$0] } ?? []
        default: action.proposal.to
        }
    }

    /// A reported withdrawal of the matter's latest mention, said before this one.
    private func isTakenBack(_ group: Group, before place: Int) -> Bool {
        let earlier = actions[group.said]
        let later = actions[place]
        return withdrawals.contains { withdrawal in
            (withdrawal.utterance, withdrawal.position) >= (earlier.utterance, earlier.position + earlier.length)
                && (withdrawal.utterance, withdrawal.position) < (later.utterance, later.position)
                && withdrawal.takesBack(earlier)
        }
    }

    // MARK: Values

    /// The people the words or the guard have for it, and its day and hour.
    private static func values(of action: ActionGuard.Guarded) -> Values {
        let proposal = action.proposal
        var values = Values()
        let kept: [ActionPerson] =
            switch proposal.kind {
            case .event: proposal.participants
            case .task: proposal.assignee.map { [$0] } ?? []
            default: proposal.to
            }
        let own = action.spoken.flatMap { $0.lines[action.utterance] }.map(ActionText.tokens) ?? []
        let written = action.named.filter { person in
            ActionText.fullName(person.name).contains { part in own.contains { ActionText.isForm($0, of: part) } }
        }
        let taken = (kept + proposal.suggestedPeople).count
        for (index, person) in (kept + proposal.suggestedPeople + written).enumerated() {
            let read = action.compared(person.name)
            let found = Person(
                speakerID: person.speakerID, name: read.name, forms: read.forms, isDerived: read.isDerived,
                isCalled: read.isCalled, isSurnameInCase: read.isSurnameInCase, isTaken: index < taken,
                lists: action.spoken?.lists ?? [])
            // The speaker doing it themselves says nothing about which matter it is.
            if proposal.kind == .task, isSpeaker(person, of: action) { continue }
            if !found.name.isEmpty, !values.people.contains(where: { $0.isSame(as: found) }) {
                values.people.append(found)
            }
        }
        // A day Lintel only suggests was not said, and two days nobody can choose between are dealt with elsewhere.
        if proposal.disputedDays.isEmpty, !proposal.isDateSuggested {
            let words = ActionText.tokens(proposal.datePhrase ?? "").joined(separator: " ")
            if let day = proposal.date {
                values.term = Term(day: day, words: words, isRead: true)
            } else if !words.isEmpty {
                values.term = Term(day: proposal.unconfirmedDate, words: words, isRead: false)
            }
        }
        if proposal.kind == .event { values.time = proposal.time ?? proposal.suggestedTime }
        return values
    }

    /// The day said, also where the card only suggests it or the words move it there.
    private static func saidDay(_ proposal: ActionGuard.Proposal) -> Term? {
        let words = ActionText.tokens(proposal.datePhrase ?? "").joined(separator: " ")
        if let day = proposal.date, !proposal.isDateSuggested { return Term(day: day, words: words, isRead: true) }
        return words.isEmpty ? nil : Term(day: proposal.unconfirmedDate, words: words, isRead: false)
    }

    private static func isSpeaker(_ person: ActionPerson, of action: ActionGuard.Guarded) -> Bool {
        if let id = person.speakerID, let owner = action.ownerID, id == owner { return true }
        return ActionText.fullName(person.name) == ActionText.fullName(action.speaker.name)
    }

    // MARK: Comparing

    private func isInside(_ people: [Person], _ list: [Person]) -> Bool {
        people.allSatisfy { person in list.contains { $0.isSame(as: person) } }
    }

    private func isSameList(_ first: [Person], _ second: [Person]) -> Bool {
        !first.isEmpty && isInside(first, second) && isInside(second, first)
    }

    /// Other people, another day or another hour.
    private func differ(_ new: Values, _ old: Values, kind: ActionKind) -> Bool {
        if !new.people.isEmpty, !old.people.isEmpty {
            let isShortened = isInside(new.people, old.people)
            // A mail to somebody more is another mail, unless the guard could take none of the others.
            let isLonger =
                isInside(old.people, new.people)
                && (kind != .mail && kind != .message
                    || new.people.allSatisfy { person in
                        !person.isTaken || old.people.contains { $0.isSame(as: person) }
                    })
            if !isShortened && !isLonger { return true }
        }
        return isAtAnotherTime(new, old)
    }

    /// It speaks of a day or an hour that the latest matter has and theirs has not.
    private func speaks(_ new: Values, of latest: Values, not theirs: Values) -> Bool {
        if let term = new.term, let other = latest.term, !term.differs(from: other),
            theirs.term.map({ term.differs(from: $0) }) != false
        {
            return true
        }
        return new.time != nil && new.time == latest.time && new.time != theirs.time
    }

    private func isAtAnotherTime(_ new: Values, _ old: Values) -> Bool {
        if let term = new.term, let other = old.term, term.differs(from: other) { return true }
        if let time = new.time, let other = old.time, time != other { return true }
        return false
    }

    /// Those of a mention whom the matter does not have. Somebody named where there was nobody comes in only with another
    /// day or hour: at the same one, or none, it is the same matter told more fully.
    private func newcomers(_ new: Values, to old: Values) -> [Person] {
        guard !old.people.isEmpty || isAtAnotherTime(new, old) else { return [] }
        return new.people.filter { person in !old.people.contains { $0.isSame(as: person) } }
    }

    private func overlaps(_ first: ActionGuard.Guarded, _ second: ActionGuard.Guarded) -> Bool {
        first.utterance == second.utterance
            && (first.position..<first.position + first.length)
                .overlaps(second.position..<second.position + second.length)
    }

    // MARK: The words

    /// The words of the lines from `first` to `last`, marked where a clause and a sentence begin.
    private mutating func words(lines: ClosedRange<Int>, of spoken: Spoken) -> [Word] {
        lines.flatMap { line -> [Word] in
            if let found = read[line] { return found }
            let found = spoken.lines[line].map { Self.words($0, line: line) } ?? []
            read[line] = found
            return found
        }
    }

    private static func words(_ text: String, line: Int) -> [Word] {
        let folded = ActionText.folded(text)
        return zip(folded.tokens, folded.ranges).enumerated().map { index, part in
            let gap = index == 0 ? "" : String(String.UnicodeScalarView(folded.gap(before: index, in: text)))
            let startsSentence = index == 0 || gap.contains { ".!?…".contains($0) }
            let startsClause = startsSentence || gap.contains { ",;:–—()".contains($0) } || gap.contains(" - ")
            return Word(
                line: line, index: index, text: part.0, startsClause: startsClause, startsSentence: startsSentence,
                isCapitalised: ActionNames.isCapitalised(String(text.unicodeScalars[part.1])))
        }
    }

    /// What was said from the end of the matter's latest mention to the end of the sentence of this one. `own`: the
    /// places of this mention's sentence among them.
    private struct Between {
        var words: [Word] = []
        var own: Range<Int> = 0..<0
        /// The words of its quote.
        var quote: Range<Int> = 0..<0

        func sentences() -> [Range<Int>] { Self.parts(words, 0..<words.count) { $0.startsSentence } }

        static func parts(_ words: [Word], _ range: Range<Int>, _ starts: (Word) -> Bool) -> [Range<Int>] {
            var result: [Range<Int>] = []
            var start = range.lowerBound
            for index in range.dropFirst() where starts(words[index]) {
                result.append(start..<index)
                start = index
            }
            if start < range.upperBound { result.append(start..<range.upperBound) }
            return result
        }

        func text(_ range: Range<Int>) -> String {
            range.map { words[$0].text }.joined(separator: " ")
        }
    }

    private mutating func between(_ group: Group, _ place: Int) -> Between {
        let action = actions[place]
        guard let spoken = action.spoken else { return Between() }
        let earlier = group.matter.members.map { actions[$0] }
            .filter { ($0.utterance, $0.position) < (action.utterance, action.position) }
            .max { ($0.utterance, $0.position) < ($1.utterance, $1.position) }
        let first = earlier?.utterance ?? action.utterance
        let all = words(lines: min(first, action.utterance)...action.utterance, of: spoken)
        let quote = all.indices.filter { index in
            all[index].line == action.utterance && all[index].index >= action.position
                && all[index].index < action.position + action.length
        }
        guard let lower = quote.first, let upper = quote.last else { return Between() }
        var start = lower
        while start > 0, !all[start].startsSentence { start -= 1 }
        var end = upper + 1
        while end < all.count, !all[end].startsSentence { end += 1 }
        let after =
            earlier.flatMap { earlier in
                all.firstIndex {
                    ($0.line, $0.index) >= (earlier.utterance, earlier.position + earlier.length)
                }
            } ?? start
        let from = min(after, start)
        let cut = Array(all[from..<end])
        return Between(words: cut, own: start - from..<end - from, quote: lower - from..<upper + 1 - from)
    }

    /// The clauses of its quote, and a word or two set before them ("Also, …").
    private func clauses(_ between: Between) -> [Range<Int>] {
        let all = Between.parts(between.words, between.own) { $0.startsClause }
        let touched = all.indices.filter { all[$0].overlaps(between.quote) }
        guard let first = touched.first else { return [] }
        let lead = first > 0 && all[first - 1].count <= 2 ? [all[first - 1]] : []
        return lead + touched.map { all[$0] }
    }

    // MARK: A second thing

    /// Words that say "also". Beside a person they are about who comes, not about one more thing.
    private static let also: Set<String> = ["tez", "takze", "rowniez", "also"]
    /// Words that count the thing: only before "one" or a word of the title, never before a day or an hour. The strong
    /// ones say a second thing also where the people would make it the same one.
    private static let strongCounting: Set<String> = [
        "drugi", "druga", "drugie", "drugiego", "drugiej", "drugim", "osobny", "osobna", "osobne", "osobnego",
        "osobnej", "osobnym", "oddzielny", "oddzielna", "oddzielne", "oddzielnego", "oddzielnej", "oddzielnym",
        "inny", "inna", "inne", "innego", "innej", "innym", "another", "separate", "second",
    ]
    private static let counting: Set<String> = strongCounting.union([
        "trzeci", "trzecia", "trzecie", "trzeciego", "trzeciej", "trzecim", "kolejny", "kolejna", "kolejne",
        "kolejnego", "kolejnej", "kolejnym", "dodatkowy", "dodatkowa", "dodatkowe", "dodatkowego", "dodatkowej",
        "dodatkowym", "third",
    ])
    /// Forms of "second": counted over a word before the thing, as if it stood right beside it.
    private static let secondWords: Set<String> = [
        "drugi", "druga", "drugie", "drugiego", "drugiej", "drugim", "second",
    ]
    /// "Another", "kolejny": one thing more, like "jeszcze jeden" and "one more".
    private static let oneMoreWords: Set<String> = [
        "another", "kolejny", "kolejna", "kolejne", "kolejnego", "kolejnej", "kolejnym", "kolejnemu", "kolejnych",
        "kolejnymi", "kolejni",
    ]
    private static let oneForms: Set<String> = [
        "jeden", "jedna", "jedno", "jednej", "jednego", "jednym", "jednemu",
    ]
    private static let strongApart: Set<String> = ["osobno", "oddzielnie", "separately"]
    private static let alsoApart: Set<String> = ["dodatkowo", "additionally"]
    /// Words that may stand between a name and the word beside it.
    private static let joining = ActionPersonHint.beforeName.union(["i", "and", "as"])
    private static let persons: Set<String> = ["ja", "ona", "oni", "me", "him", "her", "us"]
    /// What a counting word may not stand before: it then speaks of a day or an hour.
    private static let whenWords: Set<String> = [
        "termin", "terminie", "terminu", "dzien", "dnia", "dni", "tydzien", "tygodnia", "tygodniu", "godzina",
        "godzine", "godzinie", "day", "days", "time", "week", "weeks", "date", "month",
        // A repetition: "drugi raz", "another time".
        "raz", "razy", "times",
    ]
    /// An article or a pronoun after "second": "one second, our review" is a moment, it counts nothing.
    private static let determiners: Set<String> = [
        "a", "an", "the", "this", "that", "these", "those", "my", "your", "his", "her", "its", "our", "their", "i",
        "you",
        "he", "she", "it", "we", "they", "me", "him", "us", "them",
    ]

    /// The words of its title that name the thing: no day, hour or number.
    private func titleWords(_ place: Int) -> [String] {
        ActionText.titleKeyWords(actions[place].proposal.title).filter { word in
            !Self.whenWords.contains(word) && Temporal.group(of: word) == nil && !NotesText.isNumberWord(word)
                && !word.allSatisfy(\.isNumber)
        }
    }

    /// What the words of its quote say of one more thing. `isAlso`: a word like "also", wherever it stands.
    private struct Second {
        var isSaid = false
        var isStrong = false
        var isAlso = false
        /// "Jeszcze jeden", "one more", "another", "kolejny": a card of its own, whoever it is with.
        var isOneMore = false
        /// "Drugie", "second": the second of the thing.
        var isNumberedSecond = false
    }

    /// What the words of its quote say, whatever matters there are.
    private mutating func wordsSay(_ place: Int) -> Second {
        second(place, Group(matter: Matter(members: []), values: Values(), said: 0, listed: 0))
    }

    private mutating func second(_ place: Int, _ group: Group) -> Second {
        let between = between(group, place)
        let title = titleWords(place)
        var found = Second()
        for clause in clauses(between) {
            for index in clause {
                let word = between.words[index].text
                let next = index + 1 < clause.upperBound ? between.words[index + 1].text : ""
                func countsOn(_ following: String) -> Bool { isCounted(following, title: title) }
                // "Too late" and "too busy" are no second thing: only at the end of its clause.
                let isToo = word == "too" && index + 1 == clause.upperBound
                let isAsWell = word == "as" && next == "well"
                if Self.also.contains(word) || Self.alsoApart.contains(word) || isToo || isAsWell {
                    found.isAlso = true
                }
                if isStrong(word, next: next, title: title) { found.isStrong = true }
                if Self.strongApart.contains(word) || Self.alsoApart.contains(word) {
                    found.isSaid = true
                } else if Self.also.contains(word) || isToo {
                    if !isBesidePerson(index, index, in: between) { found.isSaid = true }
                } else if isAsWell {
                    if !isBesidePerson(index, index + 1, in: between) { found.isSaid = true }
                } else if Self.oneMoreWords.contains(word) {
                    if thingCounted(after: index, in: between, title: title) {
                        found.isSaid = true
                        found.isOneMore = true
                    }
                } else if Self.secondWords.contains(word) {
                    if thingCounted(after: index, in: between, title: title) {
                        found.isSaid = true
                        found.isStrong = true
                        found.isNumberedSecond = true
                    }
                } else if Self.counting.contains(word) {
                    if countsOn(next) { found.isSaid = true }
                } else {
                    let pair =
                        word == "jeszcze" && Self.oneForms.contains(next)
                        || word == "one" && next == "more"
                    if pair, thingCounted(after: index + 1, in: between, title: title) {
                        found.isSaid = true
                        found.isOneMore = true
                    }
                }
            }
        }
        return found
    }

    /// The thing within three words after a counting word, in its sentence: "jeszcze jeden, krótszy przegląd". Not
    /// over a preposition or a word of a day: "jeszcze jedno pytanie o demo" counts the question.
    private func thingCounted(after index: Int, in between: Between, title: [String]) -> Bool {
        let isSecond = between.words[index].text == "second"
        for word in between.words.dropFirst(index + 1).prefix(3) {
            if word.startsSentence || isSecond && Self.determiners.contains(word.text) { return false }
            if isCounted(word.text, title: title) { return true }
            if ActionAssignment.prepositions.contains(word.text) || Self.whenWords.contains(word.text) { return false }
        }
        return false
    }

    /// The same words proposed twice are one mention.
    private func isProposedAlready(_ place: Int) -> Bool {
        groups.contains { group in group.matter.members.contains { overlaps(actions[$0], actions[place]) } }
    }

    /// What a counting word stands before: "one" or a word of the title.
    private func isCounted(_ following: String, title: [String]) -> Bool {
        following == "one" || title.contains { ActionAssignment.isSameSubject($0, following) }
    }

    private func isStrong(_ word: String, next: String, title: [String]) -> Bool {
        Self.strongApart.contains(word) || Self.strongCounting.contains(word) && isCounted(next, title: title)
    }

    /// The word of the same sentence on either side, over prepositions, is a person.
    private func isBesidePerson(_ first: Int, _ last: Int, in between: Between) -> Bool {
        beside(first, last, in: between) { word in
            Self.persons.contains(word.text) || isName(word.text)
                || word.isCapitalised && !word.startsSentence && word.text != "i"
        }
    }

    private func beside(_ first: Int, _ last: Int, in between: Between, where matches: (Word) -> Bool) -> Bool {
        let words = between.words
        var before = first - 1
        while before >= 0, !words[before + 1].startsSentence, Self.joining.contains(words[before].text) { before -= 1 }
        if before >= 0, !words[before + 1].startsSentence, matches(words[before]) { return true }
        var after = last + 1
        while after < words.count, !words[after].startsSentence, Self.joining.contains(words[after].text) { after += 1 }
        return after < words.count && !words[after].startsSentence && matches(words[after])
    }

    /// A name of somebody a mention speaks of, or of somebody of the meeting.
    private func isName(_ word: String) -> Bool {
        names.contains { ActionText.isForm(word, of: $0) }
    }

    // MARK: A correction

    private static let restricting: Set<String> = ["tylko", "only", "bez", "without", "zamiast", "instead"]
    private static let alone: Set<String> = ["sam", "sama", "samym", "samej", "samemu", "alone"]

    /// "Tylko Tomkowi": the shorter list is meant as such. Only beside a name: "brakuje mi tylko podpisu" is not.
    private mutating func restricts(_ place: Int, of old: Values) -> Bool {
        let between = between(Group(matter: Matter(members: []), values: Values(), said: 0, listed: 0), place)
        let listed = (old.people + values[place].people).flatMap(\.name)
        return clauses(between).contains { clause in
            clause.contains { index in
                Self.restricting.contains(between.words[index].text)
                    && beside(index, index, in: between) { word in
                        listed.contains { ActionText.isForm(word.text, of: $0) }
                    }
            }
        }
    }

    /// "Samemu Tomkowi" after a mail to two: one more mail, or a correction.
    private mutating func isAloneOfMany(_ place: Int, in old: Values) -> Bool {
        values[place].people.count < old.people.count && !values[place].people.isEmpty && saysAlone(place, of: old)
    }

    /// "Samemu Tomkowi", "Tomek alone": only right beside a name of the list, not "ten sam" or "zrobię to sam".
    private mutating func saysAlone(_ place: Int, of old: Values) -> Bool {
        let between = between(Group(matter: Matter(members: []), values: Values(), said: 0, listed: 0), place)
        let listed = old.people.flatMap(\.name)
        return clauses(between).contains { clause in
            clause.contains { index in
                Self.alone.contains(between.words[index].text)
                    && beside(index, index, in: between) { word in
                        listed.contains { ActionText.isForm(word.text, of: $0) }
                    }
            }
        }
    }

    private mutating func ownClauses(_ place: Int) -> [String] {
        let between = between(Group(matter: Matter(members: []), values: Values(), said: 0, listed: 0), place)
        return clauses(between).flatMap { clause in clause.map { between.words[$0].text } }
    }

    /// The latest matter of which the words shortly before the mention, or its own sentence, put aside a day, an hour or
    /// a person the mention does not have itself. `gone`: the people taken off. `isExcluding`: the words set somebody
    /// aside. A day or an hour put aside is that of the matter whose person the sentence names; where it names nobody, of
    /// any that has it.
    private mutating func putAside(by place: Int) -> (group: Int, gone: [Person], isExcluding: Bool)? {
        let action = actions[place]
        guard let spoken = action.spoken, let found = self.region(of: action) else { return nil }
        let (region, sentences, quoted) = found
        let excluded = region.indices.filter { isExcluded($0, in: region) }
        let texts = sentences.map { range in range.map { region[$0].text }.joined(separator: " ") }
        // "Nie Tomkowi.": a sentence that only sets aside.
        let endsSettingAside =
            sentences.last.map { ActionPersonHint.excluding.contains(region[$0.lowerBound].text) } ?? false
        let resolver = ActionDateResolver(meetingDay: spoken.meetingDay)
        // The sentences that put each day and hour aside; asked once, however many matters have it.
        var days: [ActionDay: [Int]] = [:]
        var hours: [Int: [Int]] = [:]
        let new = values[place]
        let spokenNow = quoted.flatMap { number in sentences[number].map { region[$0].text } }
        let named = groups.indices.filter { index in
            groups[index].values.people.contains { person in spokenNow.contains { isHeard($0, as: person) } }
        }
        // "Na demo z Olą idę bez Kuby": of two matters with Kuba, the sentence that names who else is in one is about
        // that one.
        let own = quoted.flatMap { sentences[$0] }
        let meant = groups.indices.filter { index in
            let people = groups[index].values.people
            return people.contains { person in
                own.contains { excluded.contains($0) && isHeard(region[$0].text, as: person) }
            }
                && people.contains { person in
                    own.contains { !excluded.contains($0) && isHeard(region[$0].text, as: person) }
                }
        }
        for target in groups.indices.reversed() where meant.isEmpty || meant.contains(target) {
            let old = groups[target].values
            let said = actions[groups[target].said]
            let isMeant = named.isEmpty || named.contains(target)
            func isLater(_ word: Word) -> Bool {
                (word.line, word.index) >= (said.utterance, said.position + said.length)
            }
            // Where somebody comes in, another sentence than the mention's puts aside only if it names them. The
            // last one of a quote counts too, unless another names them and it does not open by setting aside.
            let newcomers = newcomers(new, to: old)
            func namesNewcomer(_ sentence: Int) -> Bool {
                sentences[sentence].contains { isHeard(region[$0].text, asOneOf: newcomers) }
            }
            let countsLast = endsSettingAside || !quoted.contains(where: namesNewcomer)
            let own = countsLast ? sentences.indices.last : nil
            let counted = sentences.indices.filter { sentence in
                newcomers.isEmpty || sentence == own || namesNewcomer(sentence)
            }
            func isLaterSentence(of found: [Int]) -> Bool {
                guard let last = found.last(where: counted.contains), let end = sentences[last].last else {
                    return false
                }
                return isLater(region[end])
            }
            var isAside = false
            if isMeant, let day = old.term?.day, new.term?.day != day {
                let found = days[day] ?? texts.indices.filter { resolver.replaces(day, in: texts[$0]) }
                days[day] = found
                if isLaterSentence(of: found) { isAside = true }
            }
            if isMeant, let time = old.time.flatMap(ActionDateResolver.minutes), new.time != old.time {
                let found = hours[time] ?? texts.indices.filter { ActionTimeHint.isRefused(time, in: texts[$0]) }
                hours[time] = found
                if isLaterSentence(of: found) { isAside = true }
            }
            let gone = old.people.filter { person in
                excluded.contains { index in
                    counted.contains { sentences[$0].contains(index) } && isLater(region[index])
                        && isHeard(region[index].text, as: person)
                }
            }
            guard isAside || !gone.isEmpty else { continue }
            // Off the list only by a sentence that names who stays, or one that opens by setting aside: "Raport robi
            // Bartek, nie Grażyna" is about the report. In a quote of several sentences nobody can say which is the
            // promise, so naming who stays is not enough there.
            let off = gone.filter { person in
                sentences.indices.contains { sentence in
                    sentences[sentence].contains { excluded.contains($0) && isHeard(region[$0].text, as: person) }
                        && (ActionPersonHint.excluding.contains(region[sentences[sentence].lowerBound].text)
                            || (quoted.count == 1 || !quoted.contains(sentence))
                                && sentences[sentence].contains { isHeard(region[$0].text, asOneOf: new.people) })
                }
            }
            return (target, off, !gone.isEmpty)
        }
        return nil
    }

    private func isAmong(_ person: Person, _ people: [Person]) -> Bool {
        people.contains { $0.isSame(as: person) }
    }

    private func isHeard(_ word: String, as person: Person) -> Bool {
        person.name.contains { ActionText.isForm(word, of: $0) }
    }

    private func isHeard(_ word: String, asOneOf people: [Person]) -> Bool {
        people.contains { isHeard(word, as: $0) }
    }

    private static let conjunctions: Set<String> = ["i", "oraz", "ani", "lub", "albo", "and", "or", "nor"]

    /// "Nie Tomek", "not with Tom", "zamiast Tomka", "Tomek odpada".
    private func isExcluded(_ name: Int, in words: [Word]) -> Bool {
        var index = name - 1
        while index >= 0, !words[index + 1].startsClause, ActionPersonHint.beforeName.contains(words[index].text) {
            index -= 1
        }
        if index >= 0, !words[index + 1].startsClause, ActionPersonHint.excluding.contains(words[index].text) {
            return true
        }
        // "Nie Oli ani Kubie": joined to a name that is set aside, where the clause ends or goes on with another. In
        // "not to Anna and Kate will get the report" Kate is not.
        let endsList =
            name + 1 >= words.count || words[name + 1].startsClause || Self.conjunctions.contains(words[name + 1].text)
        if endsList, index > 0, !words[index + 1].startsSentence, Self.conjunctions.contains(words[index].text),
            !words[index].startsSentence, isName(words[index - 1].text), isExcluded(index - 1, in: words)
        {
            return true
        }
        guard name + 1 < words.count, !words[name + 1].startsClause else { return false }
        return words[name + 1].text == "odpada"
    }

    /// The words say this mention takes the place of what was said before: "jednak", "zamiast", "przełóżmy", a "no"
    /// that stands by itself.
    private mutating func corrects(_ place: Int, _ group: Group, _ between: Between) -> Bool {
        let sentences = between.sentences()
        let quoted = sentences.indices.filter { sentences[$0].overlaps(between.quote) }
        guard let last = quoted.last, let spoken = actions[place].spoken else { return false }
        let newcomers = newcomers(values[place], to: group.values)
        if !newcomers.isEmpty { return corrects(beside: newcomers, in: between, isEnglish: spoken.isEnglish) }
        // A quote may take in a remark before the promise or after it. Its own sentence is one that says the new day or
        // hour, also in words the writer gave and nobody reads ("po świętach"): of several the last with a word of the
        // title, else the last. Without any it is the last of the quote.
        let new = values[place]
        let saying = quoted.filter {
            saysNewTime(sentences[$0], in: between, new, group.values, meetingDay: spoken.meetingDay)
                || holdsNewPhrase(sentences[$0], in: between, new, group.values)
        }
        // "A" and "do" of a title are words of any sentence.
        let title = titleWords(place).filter { $0.count > 2 && !ActionText.stopWords.contains($0) }
        let own =
            saying.last { sentence in
                sentences[sentence].contains { index in
                    title.contains { ActionAssignment.isSameSubject($0, between.words[index].text) }
                }
            } ?? saying.last ?? last
        // Its own sentence, and the one right before it where that one may take the matter back.
        var near = [(sentence: sentences[own], isOwnLine: true)]
        if own > 0 {
            let before = sentences[own - 1]
            let isOwnLine = between.words[before.lowerBound].line == between.words[sentences[own].lowerBound].line
            if mayCorrect(before, in: between, values[place], group.values, meetingDay: spoken.meetingDay) {
                near.append((before, isOwnLine))
            }
        }
        return near.contains { sentence, isOwnLine in
            sentence.contains { index in
                isWordOfCorrection(between.words[index].text)
                    || isOwnLine
                        && isLoneNo(index, of: between.words[..<sentence.upperBound], isEnglish: spoken.isEnglish)
            }
        }
    }

    /// Whether the sentence before the mention's may correct the matter: it says the new day or hour, moves it in a
    /// few words ("Przełóżmy to.") or is made of words of correction alone ("Jednak nie."), in another line too. A
    /// short remark does none of these and takes nothing back: "Sorry, przerwało mi."
    private func mayCorrect(
        _ sentence: Range<Int>, in between: Between, _ new: Values, _ old: Values, meetingDay: ActionDay
    ) -> Bool {
        let words = between.words[sentence]
        if words.allSatisfy({ isWordOfCorrection($0.text) || ["nie", "no"].contains($0.text) }) { return true }
        if words.count <= 4, words.contains(where: { ActionDateResolver.isMoving($0.text) }) { return true }
        return saysNewTime(sentence, in: between, new, old, meetingDay: meetingDay)
    }

    private func saysNewTime(
        _ sentence: Range<Int>, in between: Between, _ new: Values, _ old: Values, meetingDay: ActionDay
    ) -> Bool {
        if let day = new.term?.day, day != old.term?.day {
            let resolver = ActionDateResolver(meetingDay: meetingDay)
            // By clause: "Nie, w poniedziałek" read in one piece says no to Monday.
            let clauses = Between.parts(between.words, sentence) { $0.startsClause }
            if clauses.contains(where: { resolver.resolve(between.text($0)).contains(day) }) { return true }
        }
        guard new.time != old.time, let time = new.time.flatMap(ActionDateResolver.minutes) else { return false }
        return ActionTimeHint.times(in: between.text(sentence)).contains(time)
    }

    /// The sentence has the writer's words for a day, and they are not those of the matter.
    private func holdsNewPhrase(_ sentence: Range<Int>, in between: Between, _ new: Values, _ old: Values) -> Bool {
        guard let words = new.term?.words, !words.isEmpty, words != old.term?.words else { return false }
        return " \(between.text(sentence)) ".contains(" \(words) ")
    }

    /// The word stands in the last clause of the sentence that names who comes in, or the clause right before is made of
    /// such words alone: "Wyślę ją jednak Oli", "Actually, I'll send it to Anna". A sentence before says nothing.
    private func corrects(beside newcomers: [Person], in between: Between, isEnglish: Bool) -> Bool {
        let words = between.words
        let clauses = Between.parts(words, between.own) { $0.startsClause }
        let named = clauses.lastIndex { clause in clause.contains { isHeard(words[$0].text, asOneOf: newcomers) } }
        guard let named else { return false }
        func corrects(_ index: Int) -> Bool {
            isWordOfCorrection(words[index].text) || isLoneNo(index, of: words[...], isEnglish: isEnglish)
        }
        if clauses[named].contains(where: corrects) { return true }
        guard named > 0, !words[clauses[named].lowerBound].startsSentence else { return false }
        let before = clauses[named - 1]
        return before.contains(where: corrects)
            && before.allSatisfy { corrects($0) || ["nie", "no"].contains(words[$0].text) }
    }

    private func isWordOfCorrection(_ word: String) -> Bool {
        ActionDateResolver.takingBack.contains(word) || ActionDateResolver.isMoving(word)
    }

    /// "Nie, …" or "No, …", in Polish only "nie": a clause of its own with more after it.
    private func isLoneNo(_ index: Int, of words: ArraySlice<Word>, isEnglish: Bool) -> Bool {
        guard words[index].text == "nie" || words[index].text == "no" && isEnglish, words[index].startsClause
        else { return false }
        return index + 1 < words.endIndex && words[index + 1].startsClause
    }
}
