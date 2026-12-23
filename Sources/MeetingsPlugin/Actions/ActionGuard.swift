import Foundation
import LintelCore
import LintelKit

/// The field guard of post-meeting actions, in the spirit of `NotesFactGuard`. It started as a port of
/// `scripts/actions-eval/guard.py`; where the spike and the spec differ
/// (`.ai/specs/2026-12-09-post-meeting-actions.md`, "Detection guard", rules 1–9), the spec is followed.
///
/// Every proposed action is checked against the transcript before it could reach a card. What cannot be confirmed is
/// left empty for the user, never replaced by the model's guess:
/// - `quote` must be one unbroken part of ONE utterance (case, diacritics and punctuation ignored), else the action is
///   dropped. The quote that is kept is the transcript's own text, and the speaker is that line's, never the model's
///   claim.
/// - persons must be named in the transcript, in any grammatical case. An address comes only from the meeting's invite
///   (D1): the one guest whose full name is the person's, said in the meeting as one name; or the one guest with that
///   first name, when only the first name was said and nobody else in the meeting has it (owner's decision of
///   2026-12-13). The model's own addresses are never used, and no text field keeps one, however it is written
///   (`ActionContacts`).
/// - who promised is the line's speaker. When the model says that another speaker did ("Ola założy ticket" in Tomek's
///   line), the quote is no promise of the person it is taken from, and the action is dropped.
/// - the assignee is the line's speaker, unless the quote itself gives the task to somebody (`ActionAssignment`).
/// - a link is kept only when it is, whole and character for character, a link of one line whose resolved speaker is the
///   user (V5). It is never shortened or rewritten.
/// - the date and the time are computed from `datePhrase` and `timePhrase`, which must stand in the transcript. The
///   model's date is never used: a phrase with two readings ("w przyszły wtorek") gives none. The model's time only
///   chooses between the readings of its phrase ("o trzeciej" is 3:00 or 15:00); any other time, or none, leaves the
///   field empty (owner's decision of 2026-12-13).
/// - the length of an event is kept only when it was said as a length ("na godzinę", "for 30 minutes", `ActionDuration`)
///   in the quote's sentence or in that of the line that gave the hour: an hour somebody waited for a courier is no length.
/// - a condition is kept only in the words of the transcript. One the model put in its own words is not shown, but the
///   action stays and is marked conditional: the card shows the quote (owner's decision of 2026-12-13).
/// - every number in `title` and `description`, in digits or words, must be said; a title with another number drops
///   the action, a description with one is emptied.
/// - a title that is nothing but an address or a link is replaced by the quote as the card shows it, cut to the title's
///   cap (owner's decision of 2026-12-13). The link rule holds there as in every title.
/// - hidden and direction-changing characters are stripped and every field is capped (rule 8). An address or a link over
///   its cap is refused whole, because half of one is another one.
///
/// Every returned text goes through the same address and link policy: titles, descriptions, conditions, source phrases
/// and all names, also those that come from the meeting's own speaker labels. The one exception is the quote. It is the
/// evidence the card shows, as it was said, stripped and capped: a link stays in it, and an address, written or spelled
/// out, is masked to "anna@…" (owner's decision of 2026-12-13). So it may differ from the transcript; its place there is
/// `Guarded.utterance`. It is never a field and must never become part of what a connector gets (`ActionDraft` has no
/// place for it).
///
/// The report counts what each rule did. Nothing here logs or stores text.
struct ActionGuard: Sendable {
    // MARK: Input

    /// One guest of the meeting's calendar invite (D1; `MeetingInviteReader`, step 2.6).
    struct Guest: Sendable, Equatable {
        var name: String
        var address: String
    }

    struct Speaker: Sendable, Equatable {
        /// The store's speaker id, so an edited name follows the speaker.
        var id: String
        var label: String
        var isSelf: Bool
        var channel: AudioChannel
    }

    struct Utterance: Sendable, Equatable {
        /// 1-based line number in the whole transcript, also when the meeting is a window of it.
        var id: Int
        var speakerID: String?
        var speaker: String
        var text: String
        /// The track the line was heard on; it finds the "Who will do it?" candidates of a line without a speaker.
        var channel: AudioChannel?
    }

    struct Meeting: Sendable {
        var date: ActionDay
        var speakerMode: SpeakerMode
        var speakers: [Speaker]
        var utterances: [Utterance]
        var inviteGuests: [Guest]

        init(
            date: ActionDay, speakerMode: SpeakerMode = .diarized, speakers: [Speaker] = [],
            utterances: [Utterance], inviteGuests: [Guest] = []
        ) {
            self.date = date
            self.speakerMode = speakerMode
            self.speakers = speakers
            self.utterances = utterances
            self.inviteGuests = inviteGuests
        }
    }

    /// What detection proposes for one action, before the guard. The names and text are the model's; every field is
    /// checked before it reaches a card.
    struct Proposal: Sendable, Equatable {
        var kind: ActionKind
        var quote: String
        /// The model's speaker claim; the guard replaces it with the quote's line.
        var speaker: String
        var title: String
        /// `title` before the parser cut it, folded.
        var givenTitle = ""
        var description: String = ""
        var assignee: ActionPerson?
        var to: [ActionPerson] = []
        var participants: [ActionPerson] = []
        var toEmails: [String] = []
        /// The model's `date` (event) or `due` (mail, ticket); the guard computes its own from `datePhrase`.
        var date: ActionDay?
        /// The words of the transcript that give the day.
        var datePhrase: String?
        /// Set by the guard: `date` was not said, Lintel suggests it (`ActionDateResolver.endOfWeek`).
        var isDateSuggested = false
        /// The model's `HH:MM`; it counts only as one of the readings of `timePhrase`.
        var time: String?
        /// The words of the transcript that give the time.
        var timePhrase: String?
        /// The length of an event.
        var durationMinutes: Int?
        var condition: String?
        /// Link values of the card; V5 keeps only those said by the user.
        var links: [String] = []
        /// The 1-based notes task this action belongs to, or `nil`.
        var task: Int?
        /// The quote's line, set by the guard.
        var sourceIndex: Int?
        /// The app the model chose for it, one of those the prompt listed (`ActionsParser`). The guard passes it on.
        var target: ConnectorID?
        /// The label of the person the model says has promised it. Only a reason to drop the action, never a name on it.
        var promisedBy: String?
        /// Fields that were given in a form nobody can read ("2026-11-31", a number for a phrase, the user as the
        /// recipient): empty here, and refused unless the transcript itself gives a value. Also the people the card is
        /// for, when the words leave it open whether it still is: then they stay, and the card asks.
        var unreadable: Set<Field> = []
        /// Why the card asks for whom it is, when the guard can say it; `unreadable` then has that field.
        var question: Question?

        init(
            kind: ActionKind, quote: String, speaker: String, title: String, description: String = "",
            assignee: ActionPerson? = nil, to: [ActionPerson] = [], participants: [ActionPerson] = [],
            toEmails: [String] = [], date: ActionDay? = nil, datePhrase: String? = nil, time: String? = nil,
            timePhrase: String? = nil, durationMinutes: Int? = nil, condition: String? = nil, links: [String] = [],
            task: Int? = nil, sourceIndex: Int? = nil, target: ConnectorID? = nil, promisedBy: String? = nil,
            unreadable: Set<Field> = []
        ) {
            self.kind = kind
            self.quote = quote
            self.speaker = speaker
            self.title = title
            self.description = description
            self.assignee = assignee
            self.to = to
            self.participants = participants
            self.toEmails = toEmails
            self.date = date
            self.datePhrase = datePhrase
            self.time = time
            self.timePhrase = timePhrase
            self.durationMinutes = durationMinutes
            self.condition = condition
            self.links = links
            self.task = task
            self.sourceIndex = sourceIndex
            self.target = target
            self.promisedBy = promisedBy
            self.unreadable = unreadable
        }
    }

    /// A field the guard looked at and left empty, as opposed to one the model did not mention.
    enum Field: Sendable, Hashable {
        case title
        case description
        case assignee
        case to
        case participants
        case date
        case time
        case duration
        case condition
        case links
    }

    /// What the user has to answer, for the card to say it in words.
    enum Question: Sendable, Hashable {
        /// A withdrawal was reported for it, so it may no longer hold.
        case withdrawalReported
    }

    /// A proposal that passed: its fields, the line's speaker and role, and that line.
    struct Guarded: Sendable, Equatable {
        var proposal: Proposal
        var speaker: ActionSpeaker
        /// The quote's 1-based line.
        var utterance: Int
        /// The quote's first word in that line, to order two promises of one line, and its number of words.
        var position = 0
        var length = 1
        /// The store's id of the voice that said it, when one voice did. Whether that is the user is `speaker.role`.
        var ownerID: String?
        /// Fields given and refused, or ambiguous: an earlier mention must not fill them again (`ActionMerger`).
        var refused: Set<Field> = []
        /// The quote itself says who does it: it gives the task to the assignee, or its speaker takes it over ("wezmę
        /// to sama"). `false` when the assignee is only the line's speaker by default.
        var isAssigneeNamed = false
        /// The promise depends on something. `condition` has the speaker's words for it, or is `nil` when the model gave
        /// only its own: then the quote shows it.
        var isConditional = false
        /// An address or a link was taken out of the fields.
        var hadContact = false
        /// The title as the model gave it, folded. The parser may cut one of two equal titles, and the guard may take a
        /// link out of it.
        var givenTitle = ""
        /// "Ticket dla niego", or a name two people carry: nobody is on the card, and a later mention that names
        /// nobody does not answer it (`ActionMerger`).
        var asksWhoDoesIt = false

        /// The title on the card: the quote when the model gave none.
        var shownTitle: String {
            proposal.title.isEmpty ? ActionGuard.capped(proposal.quote, Caps.title) : proposal.title
        }
    }

    /// A promise taken back, with its evidence. Only `withdrawal(kind:title:quote:people:)` makes one, so `ActionMerger`
    /// never removes an action on a string the transcript does not have, or on one that takes nothing back.
    struct Withdrawal: Sendable, Equatable {
        let kind: ActionKind
        let title: String
        let ownerID: String
        let utterance: Int
        let position: Int
        /// Whose promise the model says it was, as the words of each name. It counts only when the words of the
        /// transcript name nobody.
        let people: [[String]]
        /// The folded words of the quote that takes it back.
        private let evidence: [String]
        /// The quote with the rest of its clause ("Oli | jednak nie wyślę").
        private let names: ActionNames
        /// The quote with the rest of its sentence.
        private let sentence: ActionNames
        /// Everybody of the meeting but the one who speaks, as the words of each name.
        private let others: [[String]]
        /// The number of words of the quote, as the guard finds them in the line.
        let length: Int

        fileprivate init(
            kind: ActionKind, title: String, people: [[String]], ownerID: String, utterance: Int, position: Int,
            length: Int, evidence: [String], names: ActionNames, sentence: ActionNames, others: [[String]]
        ) {
            self.kind = kind
            self.title = title
            self.people = people
            self.ownerID = ownerID
            self.utterance = utterance
            self.position = position
            self.length = length
            self.evidence = evidence
            self.names = names
            self.sentence = sentence
            self.others = others
        }

        /// The promise is one of those this takes back: the same kind, voice and title, said before it.
        func takesBack(_ action: Guarded) -> Bool {
            isOfTheSameTitle(as: action)
                && (action.utterance, action.position + action.length) <= (utterance, position) && refers(to: action)
        }

        private func isOfTheSameTitle(as action: Guarded) -> Bool {
            kind == action.proposal.kind && ownerID == action.ownerID
                && ActionText.titleKey(title) == ActionText.titleKey(action.proposal.title)
        }

        /// The words are about this promise: they name what its title names, or they deny its own verb and say nothing
        /// but "it" ("Nie wyślę jej").
        func refers(to action: Guarded) -> Bool {
            ActionAssignment.refers(evidence, toTitle: action.proposal.title, quote: action.proposal.quote)
        }

        /// Those of `promised`, whom a promise was to, that this certainly takes off it: all of them, or the ones its words
        /// name. `nil` when that is not certain.
        ///
        /// The words say it, and the model's list never makes them mean fewer people: "ani Tomkowi, ani też Oli" is for
        /// both, whoever it lists. When it lists fewer than the words name, or the sentence mentions somebody else than
        /// those it is for, nobody is certain. The list counts alone only when the words name nobody.
        func taken(from promised: [[String]], among known: [[String]]) -> Set<[String]>? {
            let all = known + people + others
            let mentioned = sentence.mentioned(among: all).map { all[$0] }
            if promised.isEmpty || mentioned.isEmpty && people.isEmpty { return people.isEmpty ? Set(promised) : nil }
            func areAll(_ names: [[String]], in list: [[String]]) -> Bool {
                names.allSatisfy { name in list.contains { ActionNames.areSame($0, name) } }
            }
            let named = names.recipients(among: all).map { all[$0] }
            if areAll(promised, in: mentioned.isEmpty ? people : named) {
                return people.isEmpty || areAll(promised, in: people) ? Set(promised) : nil
            }
            let taken = promised.filter { areAll([$0], in: named) }
            return taken.isEmpty || !areAll(mentioned, in: named) ? nil : Set(taken)
        }

        /// The model's people are others than those the words are for.
        fileprivate var isForOthers: Bool {
            let all = people + others
            let named = names.recipients(among: all).map { all[$0] }
            return !people.isEmpty && !named.isEmpty
                && !named.contains { name in people.contains { ActionNames.areSame($0, name) } }
        }
    }

    /// The length caps of rule 8, in Unicode scalars (a letter can carry any number of marks).
    enum Caps {
        static let quote = 500
        static let title = 200
        static let description = 2_000
        static let name = 100
        static let phrase = 200
        static let condition = 300
        static let link = 2_000
        /// The longest address a mail server accepts.
        static let address = 254
        static let people = 20
        static let links = 20
    }

    enum Finding: String, Sendable, CaseIterable {
        case droppedQuote = "dropped_quote"
        case droppedTitleNumber = "dropped_title_number"
        case droppedPromiser = "dropped_promiser"
        case speakerFixed = "speaker_fixed"
        case personRemoved = "person_removed"
        case emailRemoved = "email_removed"
        case linkRemoved = "link_removed"
        case dateFixed = "date_fixed"
        case dateRemoved = "date_removed"
        case timeFixed = "time_fixed"
        case timeRemoved = "time_removed"
        case durationRemoved = "duration_removed"
        case descriptionNumber = "description_number"
        case conditionUnquoted = "condition_unquoted"
    }

    struct Report: Sendable, Equatable {
        var proposed = 0
        var kept = 0
        var droppedQuote = 0
        var droppedTitleNumber = 0
        var droppedPromiser = 0
        var speakerFixed = 0
        var personRemoved = 0
        var emailRemoved = 0
        var linkRemoved = 0
        var dateFixed = 0
        var dateRemoved = 0
        var timeFixed = 0
        var timeRemoved = 0
        var durationRemoved = 0
        var descriptionNumber = 0
        var conditionUnquoted = 0

        mutating func count(_ finding: Finding) {
            switch finding {
            case .droppedQuote: droppedQuote += 1
            case .droppedTitleNumber: droppedTitleNumber += 1
            case .droppedPromiser: droppedPromiser += 1
            case .speakerFixed: speakerFixed += 1
            case .personRemoved: personRemoved += 1
            case .emailRemoved: emailRemoved += 1
            case .linkRemoved: linkRemoved += 1
            case .dateFixed: dateFixed += 1
            case .dateRemoved: dateRemoved += 1
            case .timeFixed: timeFixed += 1
            case .timeRemoved: timeRemoved += 1
            case .durationRemoved: durationRemoved += 1
            case .descriptionNumber: descriptionNumber += 1
            case .conditionUnquoted: conditionUnquoted += 1
            }
        }
    }

    let meeting: Meeting
    private let resolver: ActionDateResolver
    private let material: Material

    /// Reads the whole transcript once; checking a proposal does not scan it again.
    init(meeting: Meeting) {
        self.meeting = meeting
        resolver = ActionDateResolver(meetingDay: meeting.date)
        material = Material(meeting: meeting)
    }

    // MARK: Checking

    /// (kept actions, report, per-action findings in input order). `withdrawals`: those of the same meeting, so that a
    /// promise made again after one in the same words is found there.
    func check(
        _ proposals: [Proposal], withdrawing withdrawals: [Withdrawal] = []
    ) -> (kept: [Guarded], report: Report, findings: [[Finding]]) {
        var report = Report()
        var kept: [Guarded] = []
        var perAction: [[Finding]] = []
        let others = withdrawals.isEmpty ? [] : Self.names(in: proposals) + withdrawals.flatMap(\.people)
        for proposal in proposals {
            report.proposed += 1
            let result = checkAction(proposal, withdrawing: withdrawals, others: others)
            perAction.append(result.findings)
            for finding in result.findings { report.count(finding) }
            if let guarded = result.guarded {
                report.kept += 1
                kept.append(guarded)
            }
        }
        return (kept, report, perAction)
    }

    /// (guarded action or nil, findings). Findings name the rule, never the text. `others`: names the answer gives
    /// beside this proposal.
    func checkAction(
        _ proposal: Proposal, withdrawing withdrawals: [Withdrawal] = [], others: [[String]] = []
    ) -> (guarded: Guarded?, findings: [Finding]) {
        guard let quote = matchQuote(proposal.quote) else { return (nil, [.droppedQuote]) }
        let result = checkAction(proposal, quote: quote)
        guard !withdrawals.isEmpty, let first = result.guarded else { return result }
        let people = people(of: first).map { ActionText.fullName($0.name) }.filter { !$0.isEmpty }
        let known = people + others + material.otherNames(than: material.lines[quote.line].speaker)
        return promisedAgain(first, quote: quote, after: withdrawals, people: people, known: known)
            .map { checkAction(proposal, quote: $0) } ?? result
    }

    /// Every different name of the proposals, as its words.
    private static func names(in proposals: [Proposal]) -> [[String]] {
        Array(
            Set(
                proposals.flatMap { $0.to + $0.participants + ($0.assignee.map { [$0] } ?? []) }
                    .map { ActionText.fullName(stripped($0.name, cap: Caps.name)) })
        ).filter { !$0.isEmpty }
    }

    // MARK: Which place counts

    /// The most places of one quote that are read for whom they are for.
    private static let readPlaces = 50

    /// **Of the places where one voice says the same words, a withdrawal counts at the last one that takes the promise
    /// back (`withdrawal(kind:title:quote:people:)`), and a promise at the first one after it whose own words name one
    /// of the action's people or nobody.** An action for nobody has nobody to be mistaken for somebody else.
    private func promisedAgain(
        _ action: Guarded, quote: QuoteMatch, after withdrawals: [Withdrawal], people: [[String]], known: [[String]]
    ) -> QuoteMatch? {
        let ends = withdrawals.filter { $0.takesBack(action) }.map { ($0.utterance, $0.position + $0.length) }
        guard let end = ends.max(by: <) else { return nil }
        return quote.places.lazy
            .filter { (material.lines[$0.line].utterance.id, $0.position) >= end }
            .prefix(Self.readPlaces)
            .first { place in
                isPromise(at: place, count: quote.count)
                    && !isForSomebodyElse(
                        place, count: quote.count, than: people, known: known, kind: action.proposal.kind)
            }
            .map { quote.moved(to: $0, in: material) }
    }

    /// Somebody is named, and none of `people`.
    private static func areOthers(_ named: [[String]], than people: [[String]]) -> Bool {
        !named.isEmpty && !named.contains { name in people.contains { ActionNames.areSame($0, name) } }
    }

    /// Where whom the action is for stands.
    static func peopleField(of kind: ActionKind) -> Field {
        switch kind {
        case .event: .participants
        case .task: .assignee
        default: .to
        }
    }

    /// Whom the action is for. A ticket its speaker does is for nobody else.
    private func people(of action: Guarded) -> [ActionPerson] {
        switch action.proposal.kind {
        case .event: action.proposal.participants
        case .task: action.isAssigneeNamed ? action.proposal.assignee.map { [$0] } ?? [] : []
        default: action.proposal.to
        }
    }

    /// The promise at this place is for other people and for none of these ("Wyślę ofertę | Oli").
    private func isForSomebodyElse(
        _ place: Place, count: Int, than people: [[String]], known: [[String]], kind: ActionKind
    ) -> Bool {
        guard !people.isEmpty else { return false }
        let words = place.position..<place.position + count
        var read = material.clause(around: words, line: place.line, reach: 40)
        let end = read.upperBound
        // The clause after it may be nothing but a name ("…, ale Oli").
        if end < material.lines[place.line].folded.tokens.count, !material.isSentenceEnd(line: place.line, before: end)
        {
            read = read.lowerBound..<material.clause(around: end..<end + 1, line: place.line, reach: 10).upperBound
        }
        let names = material.names(line: place.line, words: read, kind: kind)
        let quote = words.lowerBound - read.lowerBound..<words.upperBound - read.lowerBound
        let found = names.recipients(among: known, ofPromise: quote)
        if !found.isEmpty { return Self.areOthers(found.map { known[$0] }, than: people) }
        return isBeforeAStranger(words.upperBound, line: place.line, kind: kind)
            && names.mentioned(among: known).isEmpty
    }

    /// A name nobody here has stands where the recipient does: "Wyślę ofertę | Kasi", "I'll send it | to Kate".
    private func isBeforeAStranger(_ index: Int, line: Int, kind: ActionKind) -> Bool {
        let tokens = material.lines[line].folded.tokens
        let leads: Set<String> = kind == .event ? ["z", "ze", "with"] : ["do", "dla", "to", "for"]
        var index = index
        guard index < tokens.count, !material.startsClause(line: line, index) else { return false }
        if leads.contains(tokens[index]) {
            index += 1
            guard index < tokens.count, !material.startsClause(line: line, index) else { return false }
        } else if kind == .event {
            return false
        }
        let written = material.text(line: line, words: index..<index + 1)
        // "PDF", "Monday" and "I" are no people.
        return ActionNames.isCapitalised(written) && written != written.uppercased()
            && !ActionDateResolver.belongsToDate(tokens[index]) && !ActionDateResolver.isDay(tokens[index])
    }

    /// Not when the words before deny them or put a condition ("I won't | send the report", "jeśli | wyślę ofertę"), and
    /// not in a question.
    private func isPromise(at place: Place, count: Int) -> Bool {
        let tokens = material.lines[place.line].folded.tokens
        if place.position + count <= tokens.count,
            material.gap(line: place.line, before: place.position + count).contains("?")
        {
            return false
        }
        var index = place.position
        while index > 0, place.position - index < 3,
            material.gap(line: place.line, before: index).allSatisfy({ $0.isWhitespace || "'’".contains($0) })
        {
            index -= 1
            if ["nie", "not", "t", "never", "cannot"].contains(tokens[index])
                || ActionAssignment.conditionals.contains(tokens[index])
            {
                return false
            }
        }
        return true
    }

    private func checkAction(_ proposal: Proposal, quote: QuoteMatch) -> (guarded: Guarded?, findings: [Finding]) {
        let line = material.lines[quote.line]
        let speaker = speakerInfo(for: quote)
        if speaker.role != .unsure, isPromise(ofAnotherThan: line.speaker, claim: proposal.promisedBy) {
            return (nil, [.droppedPromiser])
        }
        var findings: [Finding] = []
        var refused: Set<Field> = []
        var isConditional = false
        if proposal.speaker.trimmingCharacters(in: .whitespacesAndNewlines) != line.utterance.speaker {
            findings.append(.speakerFixed)
        }

        var action = Proposal(
            kind: proposal.kind, quote: Self.capped(Self.oneLine(shownQuote(quote)), Caps.quote), speaker: speaker.name,
            title: "", task: proposal.task.flatMap { $0 > 0 ? $0 : nil }, sourceIndex: line.utterance.id,
            target: proposal.target)

        action.title = clean(proposal.title, cap: Caps.title, findings: &findings)
        if ActionContacts.isNothingElse(in: Self.stripped(proposal.title, cap: Caps.title)) {
            // The speaker's words, so there is no number to check; what is cleaned out of them is no finding about the
            // model.
            var ignored: [Finding] = []
            action.title = clean(action.quote, cap: Caps.title, findings: &ignored)
        } else if !areNumbersSaid(in: action.title) {
            return (nil, findings + [.droppedTitleNumber])
        }
        action.description = clean(
            proposal.description, cap: Caps.description, keepsLines: true, findings: &findings)
        if !areNumbersSaid(in: action.description) {
            findings.append(.descriptionNumber)
            action.description = ""
        }
        if action.description.isEmpty, !Self.isBlank(proposal.description) { refused.insert(.description) }

        action.to = people(proposal.to, findings: &findings)
        if action.to.isEmpty,
            !proposal.to.isEmpty || !proposal.toEmails.isEmpty || proposal.unreadable.contains(.to)
        {
            refused.insert(.to)
        }
        action.participants = people(proposal.participants, findings: &findings)
        if action.participants.isEmpty,
            !proposal.participants.isEmpty || proposal.unreadable.contains(.participants)
        {
            refused.insert(.participants)
        }
        // An address without its person says nothing about who it is (D1).
        for email in proposal.toEmails {
            let address = action.to.compactMap(\.address).first {
                $0.lowercased() == email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            }
            if let address, !action.toEmails.contains(address) {
                action.toEmails.append(address)
            } else if address == nil {
                findings.append(.emailRemoved)
            }
        }

        let assignee = assignee(proposal.assignee, kind: proposal.kind, quote: quote, speaker: speaker)
        action.assignee = assignee.person
        if assignee.isRefused || !assignee.isNamed && proposal.unreadable.contains(.assignee) {
            findings.append(.personRemoved)
            refused.insert(.assignee)
        }
        if assignee.asks { action.unreadable.insert(.assignee) }

        action.links = links(proposal.links, findings: &findings)
        if action.links.isEmpty, !proposal.links.isEmpty { refused.insert(.links) }

        setDate(of: &action, from: proposal, line: quote.line, findings: &findings, refused: &refused)
        setTime(of: &action, from: proposal, line: quote.line, findings: &findings, refused: &refused)
        if let minutes = proposal.durationMinutes,
            isLengthSaid(minutes, quote: quote, timePhrase: action.time == nil ? nil : proposal.timePhrase)
        {
            action.durationMinutes = minutes
        } else if proposal.durationMinutes != nil || proposal.unreadable.contains(.duration) {
            findings.append(.durationRemoved)
            refused.insert(.duration)
        }

        if let condition = proposal.condition, !Self.isBlank(condition) {
            // In the speaker's own words or not at all: the model's paraphrase is never put on a card.
            if let said = saidPhrase(condition, cap: Caps.condition, line: quote.line) {
                let text = clean(said.text, cap: Caps.condition, findings: &findings)
                action.condition = text.isEmpty ? nil : text
            } else {
                findings.append(.conditionUnquoted)
            }
            if action.condition == nil { refused.insert(.condition) }
            isConditional = true
        }
        let guarded = Guarded(
            proposal: action, speaker: speaker, utterance: line.utterance.id, position: quote.position,
            length: quote.count, ownerID: isOneVoice(quote) ? line.speaker?.id : nil, refused: refused,
            isAssigneeNamed: assignee.isNamed, isConditional: isConditional,
            hadContact: findings.contains { $0 == .emailRemoved || $0 == .linkRemoved },
            givenTitle: proposal.givenTitle, asksWhoDoesIt: assignee.asks)
        return (guarded, findings)
    }

    /// The claim names exactly another speaker of the meeting. One that names nobody here says nothing.
    private func isPromise(ofAnotherThan speaker: Speaker?, claim: String?) -> Bool {
        guard let speaker, let claim else { return false }
        let words = Set(ActionText.fullName(Self.stripped(claim, cap: Caps.name)))
        guard !words.isEmpty, words != Set(ActionText.fullName(speaker.label)) else { return false }
        return meeting.speakers.contains { Set(ActionText.fullName($0.label)) == words }
    }

    /// A promise the meeting took back ("…jednak wyśle dział obsługi, nie ja"), when the quote is in the transcript, its
    /// speaker is certain and its words do take something back; `nil` otherwise, and the card stays for the user to
    /// dismiss. `title` is the title of the promise. Whether the words are later than a promise and about it is decided
    /// for each promise (`ActionMerger`). `people` are the names the model gave for it.
    ///
    /// Said more than once, it counts the last time it takes the promise back, so that "Nie, nie wyślę oferty" also
    /// ends what was promised again in between; words that are for others than `people` count only when there are no
    /// better ones.
    func withdrawal(kind: ActionKind, title: String, quote: String, people: [String] = []) -> Withdrawal? {
        var findings: [Finding] = []
        let title = clean(title, cap: Caps.title, findings: &findings)
        // A title without a word names no promise: "___" is refused like an empty one.
        guard !ActionText.title(title).isEmpty, let match = matchQuote(quote) else { return nil }
        guard isOneVoice(match), let speaker = material.lines[match.line].speaker else { return nil }
        let names = people.prefix(Caps.people).map { ActionText.fullName(Self.stripped($0, cap: Caps.name)) }
            .filter { !$0.isEmpty }
        let others = material.otherNames(than: speaker)
        var last: Withdrawal?
        for place in match.places.suffix(Self.readPlaces).reversed() {
            guard assignment(in: match.moved(to: place, in: material)).takesBack else { continue }
            let line = material.lines[place.line]
            let words = place.position..<place.position + match.count
            let withdrawal = Withdrawal(
                kind: kind, title: title, people: names, ownerID: speaker.id, utterance: line.utterance.id,
                position: place.position, length: match.count,
                evidence: ActionText.titleKeyWords(material.text(line: place.line, words: words)),
                names: material.names(
                    line: place.line, words: material.clause(around: words, line: place.line), kind: kind),
                sentence: material.names(
                    line: place.line, words: material.sentence(around: words, line: place.line), kind: kind),
                others: others)
            if !withdrawal.isForOthers { return withdrawal }
            last = last ?? withdrawal
        }
        return last
    }

    // MARK: Text

    private static func isBlank(_ text: String) -> Bool {
        MarkdownText.strippingBidiAndControls(text).allSatisfy(\.isWhitespace)
    }

    /// Rule 8, then D1 and V5: hidden characters out, addresses and foreign links out, cut to the cap.
    private func clean(
        _ raw: String, cap: Int, keepsLines: Bool = false, findings: inout [Finding]
    ) -> String {
        let text = Self.stripped(raw, cap: cap)
        let scrubbed = ActionContacts.scrubbed(
            keepsLines ? text.trimmingCharacters(in: .whitespacesAndNewlines) : Self.oneLine(text),
            keeping: material.ownLinks)
        findings.append(contentsOf: Array(repeating: .emailRemoved, count: scrubbed.addresses))
        findings.append(contentsOf: Array(repeating: .linkRemoved, count: scrubbed.links))
        let result = Self.capped(scrubbed.text, cap)
        if result.unicodeScalars.count == scrubbed.text.unicodeScalars.count { return result }
        // The cut may have gone through the user's own link, and half of a link is another link.
        return ActionContacts.scrubbed(result, keeping: material.ownLinks).text
    }

    /// A name to show: one line, stripped and capped.
    private static func cleanName(_ raw: String) -> String {
        capped(oneLine(stripped(raw, cap: Caps.name)), Caps.name)
    }

    /// A speaker's label as a name to show, under the same policy as every other text: a label can be an address taken
    /// from a calendar. Empty when nothing else is in it.
    private static func displayName(_ label: String) -> String {
        ActionContacts.scrubbed(cleanName(ActionContacts.scrubbed(stripped(label, cap: Caps.name)).text)).text
    }

    /// Without bidi and control characters. Only a few caps' worth of a huge text is read at all.
    private static func stripped(_ raw: String, cap: Int) -> String {
        MarkdownText.strippingBidiAndControls(String(String.UnicodeScalarView(raw.unicodeScalars.prefix(cap * 8))))
    }

    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// At most `cap` scalars, cut at a space when there is one.
    static func capped(_ text: String, _ cap: Int) -> String {
        let scalars = text.unicodeScalars
        guard scalars.count > cap else { return text }
        let head = scalars.prefix(cap)
        let cut = head.lastIndex { $0.properties.isWhitespace } ?? head.endIndex
        return String(String.UnicodeScalarView(head[..<cut])).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A clock time in digits ("8:15", "o 8.15") is compared as a time, because "quarter past eight" says no fifteen.
    /// Every other number must be said as a number.
    private func areNumbersSaid(in text: String) -> Bool {
        let rest = NSMutableString(string: text)
        let written =
            "(?i)(?<![\\d:.,])\\d{1,2}:\\d{2}(?![\\d:])"
            + "|(?<=\\b(?:o|at|na) )\\d{1,2}\\.\\d{2}(?![\\d.])"
        // From the end, so that the ranges before stay where they are.
        for match in ActionRegex.ranges(written, in: text).reversed() {
            let time = (text as NSString).substring(with: match.range).replacingOccurrences(of: ".", with: ":")
            guard let minutes = ActionDateResolver.minutes(time), material.times.contains(minutes) else { continue }
            rest.replaceCharacters(in: match.range, with: " ")
        }
        let claimed = ActionText.claimedNumbers(
            Self.withoutShiftedHours(rest as String, keeping: material.times), isEnglish: material.isEnglish)
        return claimed.allSatisfy(material.numbers.contains)
    }

    /// "Wpół do trzeciej" is 2:30 and says no three, so its hour word is no number. A text of the model's own that has
    /// such a phrase is left without it only when its time was said (`times`); the transcript's lines pass none.
    private static func withoutShiftedHours(_ text: String, keeping times: Set<Int>? = nil) -> String {
        let folded = ActionText.folded(text)
        let places = ActionDateResolver.shiftedHours(folded.tokens).compactMap { phrase -> Range<String.Index>? in
            var words = phrase.hour
            if let times {
                guard !phrase.readings.isDisjoint(with: times) else { return nil }
                words = phrase.words
            }
            return folded.ranges[words.lowerBound].lowerBound..<folded.ranges[words.upperBound - 1].upperBound
        }
        var result = String.UnicodeScalarView()
        var index = text.unicodeScalars.startIndex
        for place in places where place.lowerBound >= index {
            result.append(contentsOf: text.unicodeScalars[index..<place.lowerBound])
            result.append(" ")
            index = place.upperBound
        }
        result.append(contentsOf: text.unicodeScalars[index...])
        return String(result)
    }

    // MARK: Quote and phrases

    /// The utterance that holds the quote, or `nil`.
    func locateQuote(_ quote: String?) -> Utterance? {
        quote.flatMap(matchQuote).map { material.lines[$0.line].utterance }
    }

    private struct QuoteMatch {
        var line: Int
        /// The first word in the line and the number of words.
        var position: Int
        var count: Int
        var text: String
        /// Every place with these words, in the order of the meeting.
        var places: [Place]
        /// The same words were said by another speaker too, or so often that not every place was looked at, so the line
        /// does not tell who promised.
        var isSharedBySpeakers = false

        /// The same words at another of their places.
        func moved(to place: Place, in material: Material) -> QuoteMatch {
            var match = self
            match.line = place.line
            match.position = place.position
            match.text = material.text(line: place.line, words: place.position..<place.position + count)
            return match
        }
    }

    private func matchQuote(_ quote: String) -> QuoteMatch? {
        var text = Self.stripped(quote, cap: Caps.quote).trimmingCharacters(in: .whitespacesAndNewlines)
        if let label = material.labels.first(where: { !$0.isEmpty && text.hasPrefix($0 + ":") }) {
            text = String(text.dropFirst(label.count + 1))
        }
        let words = ActionText.tokens(text)
        let (places, isComplete) = material.places(of: words)
        guard let first = places.first else { return nil }
        let voice = material.lines[first.line].voice
        return QuoteMatch(
            line: first.line, position: first.position, count: words.count,
            text: material.text(line: first.line, words: first.position..<first.position + words.count), places: places,
            isSharedBySpeakers: !isComplete || places.contains { material.lines[$0.line].voice != voice })
    }

    /// The quote for the card: the transcript's own text, with its addresses masked.
    private func shownQuote(_ quote: QuoteMatch) -> String {
        let line = material.lines[quote.line]
        let ranges = line.folded.ranges[quote.position..<quote.position + quote.count]
        guard !line.masks.isEmpty, let first = ranges.first, let last = ranges.last else { return quote.text }
        return ActionContacts.masked(line.text, part: first.lowerBound..<last.upperBound, masks: line.masks)
    }

    /// A source phrase where the transcript says it.
    private struct Said {
        var text: String
        var places: [Place]
        var count: Int
        /// Every place was looked at. Without that the phrase may mean something else somewhere.
        var isComplete: Bool
    }

    /// A source phrase as the transcript says it, and where. The quote's own line comes first: the other lines count
    /// only when it does not hold the phrase.
    private func saidPhrase(_ phrase: String?, cap: Int, line: Int) -> Said? {
        guard let phrase else { return nil }
        let words = ActionText.tokens(Self.stripped(phrase, cap: cap))
        let own = material.places(of: words, inLine: line)
        let (places, isComplete) = own.places.isEmpty ? material.places(of: words) : own
        guard let first = places.first else { return nil }
        let text = material.text(line: first.line, words: first.position..<first.position + words.count)
        return Said(
            text: Self.capped(Self.oneLine(text), cap), places: places, count: words.count, isComplete: isComplete)
    }

    /// What the phrase is read as at each place, together with the neighbours that belong to it, so that a phrase cut
    /// short ("wtorek" out of "w przyszły wtorek", "Friday" out of "Friday or Monday") does not hide a second reading.
    /// `isReading` is a word of the kind the phrase is looked for; it belongs only after an "or".
    /// Empty when the places are too many to be evidence of one reading.
    private func contexts(
        of phrase: Said, belongs: (String) -> Bool, isReading: (String) -> Bool = { _ in false },
        takesNext: (String) -> Bool = { _ in false }, takesPrevious: (String) -> Bool = { _ in false }
    ) -> Set<String> {
        guard phrase.isComplete else { return [] }
        let reach = 7
        var result: Set<String> = []
        for place in phrase.places {
            let line = material.lines[place.line]
            let tokens = line.folded.tokens
            var low = place.position
            var high = place.position + phrase.count
            func joins(_ word: String, _ hasAlternative: inout Bool) -> Bool {
                guard belongs(word) || (hasAlternative && isReading(word)) else { return false }
                if ActionDateResolver.alternatives.contains(word) { hasAlternative = true }
                return true
            }
            var hasAlternative = false
            while low > 0, place.position - low < reach, !material.isSentenceEnd(line: place.line, before: low),
                // "Nie, w piątek" answers a question; "nie w piątek" denies the day.
                !(["nie", "not", "no"].contains(tokens[low - 1])
                    && material.gap(line: place.line, before: low).contains(",")),
                joins(tokens[low - 1], &hasAlternative)
            {
                low -= 1
            }
            hasAlternative = false
            while high < tokens.count, high - place.position - phrase.count < reach,
                !material.isSentenceEnd(line: place.line, before: high), joins(tokens[high], &hasAlternative)
            {
                high += 1
            }
            // One or two more words, when nothing but a space or a hyphen stands before each: "after the release".
            for _ in 0..<2 {
                guard high > 0, high < tokens.count, takesNext(tokens[high - 1]),
                    material.gap(line: place.line, before: high).allSatisfy({ $0.isWhitespace || $0 == "-" })
                else { break }
                high += 1
            }
            if low > 0, takesPrevious(tokens[low]),
                material.gap(line: place.line, before: low).allSatisfy(\.isWhitespace)
            {
                low -= 1
            }
            result.insert(material.text(line: place.line, words: low..<high))
            // A phrase said in this many ways ("w") is no evidence of one day.
            if result.count > 24 { return [] }
        }
        return result
    }

    /// The sentences that hold the phrase, as they were said; of a line without punctuation, the words around it.
    /// With `joiningHalves` the dots of "2 p.m. to 3 p.m." end none.
    private func sentences(of phrase: Said, joiningHalves: Bool = false) -> Set<String> {
        let reach = 40
        func ends(_ line: Int, before word: Int) -> Bool {
            guard material.isSentenceEnd(line: line, before: word) else { return false }
            return !joiningHalves || !material.lines[line].isInHalfOfDay(before: word)
        }
        return Set(
            phrase.places.map { place in
                let end = material.lines[place.line].folded.tokens.count
                var low = place.position
                var high = place.position + phrase.count
                while low > 0, place.position - low < reach, !ends(place.line, before: low) {
                    low -= 1
                }
                while high < end, high - place.position < reach, !ends(place.line, before: high) {
                    high += 1
                }
                return material.text(line: place.line, words: low..<high)
            })
    }

    private func setDate(
        of action: inout Proposal, from proposal: Proposal, line: Int, findings: inout [Finding],
        refused: inout Set<Field>
    ) {
        if let said = saidPhrase(proposal.datePhrase, cap: Caps.phrase, line: line),
            !ActionContacts.isPresent(in: said.text)
        {
            action.datePhrase = said.text
            let phrases = contexts(
                of: said, belongs: ActionDateResolver.belongsToDate, isReading: ActionDateResolver.isDay,
                takesNext: ActionDateResolver.isReadWithTheNextWord,
                // "Wersję 2.1" is no date, and only the word before the number says it.
                takesPrevious: { ActionRegex.fullMatch("\\d{1,2}\\.\\d{1,2}", $0) != nil }
            )
            let readings = phrases.map(resolver.resolve)
            let days = readings.reduce(into: Set<ActionDay>()) { $0.formUnion($1) }
            // A place where the neighbours leave the day open ("nie w piątek") makes it open.
            if days.count == 1, !readings.contains([]), let day = days.first,
                !sentences(of: said).contains(where: { resolver.isDoubted(day, by: $0) })
            {
                action.date = day
            } else if let end = endOfWeek(phrases, readAs: days),
                !sentences(of: said).contains(where: {
                    resolver.isDoubted(end.friday, by: $0)
                        // "Do końca tygodnia, a właściwie do czwartku": no Friday is suggested beside another day.
                        || end.isSuggestion && resolver.namesAnotherDay(than: end.friday, in: $0)
                })
            {
                action.date = end.friday
                action.isDateSuggested = end.isSuggestion
            }
        }
        if action.date == nil {
            let hasGiven = proposal.date != nil || proposal.unreadable.contains(.date)
            if hasGiven { findings.append(.dateRemoved) }
            if hasGiven || proposal.datePhrase.map(Self.isBlank) == false { refused.insert(.date) }
        } else if action.date != proposal.date {
            findings.append(.dateFixed)
        }
    }

    /// The Friday of "do końca tygodnia" (`ActionDateResolver.endOfWeek`), when every place the phrase was said at
    /// reads so and nothing else gives a day.
    private func endOfWeek(_ phrases: Set<String>, readAs days: Set<ActionDay>) -> (
        friday: ActionDay, isSuggestion: Bool
    )? {
        let ends = phrases.compactMap(resolver.endOfWeek)
        guard let friday = ends.first?.friday, ends.count == phrases.count, days == [friday, friday.adding(days: 2)]
        else { return nil }
        return (friday, ends.allSatisfy(\.isSuggestion))
    }

    private func setTime(
        of action: inout Proposal, from proposal: Proposal, line: Int, findings: inout [Finding],
        refused: inout Set<Field>
    ) {
        let given = proposal.time.flatMap { ActionDateResolver.minutes(Self.stripped($0, cap: Caps.phrase)) }
        let hasGiven = proposal.time.map(Self.isBlank) == false || proposal.unreadable.contains(.time)
        if let said = saidPhrase(proposal.timePhrase, cap: Caps.phrase, line: line),
            !ActionContacts.isPresent(in: said.text)
        {
            action.timePhrase = said.text
            // What a number after the hour counts says whether it is minutes: "o dziesiątej dwie osoby".
            let around = contexts(
                of: said, belongs: ActionDateResolver.belongsToClock,
                takesNext: { $0.allSatisfy(\.isNumber) || ActionText.cardinal($0) != nil }
            ).map(ActionDateResolver.clock)
            if !around.isEmpty {
                let readings = around.reduce(ActionDateResolver.clock(said.text)) { $0.intersection($1) }
                if readings.count == 1 {
                    action.time = readings.first.map(ActionDateResolver.time)
                } else if let given, readings.contains(given) {
                    // "O trzeciej" is 3:00 or 15:00: the model may say which of them, and nothing else.
                    action.time = ActionDateResolver.time(given)
                }
            }
            // "From 2 to 3 pm" for 15:00: the model read the other end of what was said, so nothing says which.
            if let given, let time = action.time.flatMap(ActionDateResolver.minutes), time % 720 != given % 720,
                ActionDateResolver.saidTimes(said.text, rangeEnds: true).contains(given)
            {
                action.time = nil
            }
            // A sentence that moves a meeting says the old time too.
            if let time = action.time.flatMap(ActionDateResolver.minutes),
                sentences(of: said, joiningHalves: true).contains(where: {
                    ActionDateResolver.isOldTime(time, in: $0)
                })
            {
                action.time = nil
            }
        }
        if action.time == nil {
            if hasGiven { findings.append(.timeRemoved) }
            if hasGiven || proposal.timePhrase.map(Self.isBlank) == false { refused.insert(.time) }
        } else if given.map(ActionDateResolver.time) != action.time {
            findings.append(.timeFixed)
        }
    }

    /// The length was said where the event was: in the quote's sentence, or in that of the one line that gave the hour.
    private func isLengthSaid(_ minutes: Int, quote: QuoteMatch, timePhrase: String?) -> Bool {
        func isSaid(around words: Range<Int>, line: Int) -> Bool {
            let sentence = material.sentence(around: words, line: line)
            return ActionDuration.said(in: Array(material.lines[line].folded.tokens[sentence])).contains(minutes)
        }
        if isSaid(around: quote.position..<quote.position + quote.count, line: quote.line) { return true }
        guard let said = saidPhrase(timePhrase, cap: Caps.phrase, line: quote.line), said.isComplete,
            Set(said.places.map(\.line)).count == 1
        else { return false }
        return said.places.contains { isSaid(around: $0.position..<$0.position + said.count, line: $0.line) }
    }

    // MARK: Links

    /// V5: only a whole link of the user's own line, character for character, or nothing.
    private func links(_ proposed: [String], findings: inout [Finding]) -> [String] {
        var kept: [String] = []
        for link in proposed {
            let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
            if material.ownLinks.contains(text), kept.count < Caps.links {
                if !kept.contains(text) { kept.append(text) }
            } else {
                findings.append(.linkRemoved)
            }
        }
        return kept
    }

    // MARK: Persons and addresses

    private func people(_ proposed: [ActionPerson], findings: inout [Finding]) -> [ActionPerson] {
        var kept: [ActionPerson] = []
        for person in proposed {
            if kept.count < Caps.people, let name = supportedName(person.name) {
                kept.append(self.person(named: name))
            } else {
                findings.append(.personRemoved)
            }
        }
        return kept
    }

    /// The name when it was said in the meeting and is nothing but a name. A number in it ("Mówca 2", or a phone
    /// number) must have been said as well.
    private func supportedName(_ raw: String) -> String? {
        let name = Self.cleanName(raw)
        guard !ActionContacts.isPresent(in: name), material.isNamed(name),
            ActionText.tokens(name).allSatisfy({ !$0.contains(where: \.isNumber) || material.words.contains($0) })
        else { return nil }
        return name
    }

    /// The person from nothing but a name: the address D1 allows and the speaker that name is the label of.
    private func person(named name: String) -> ActionPerson {
        let words = ActionText.fullName(name)
        return ActionPerson(
            name: name, address: material.guestAddresses[words.sorted()] ?? material.address(ofFirstName: words),
            speakerID: Self.onlyMatch(words, in: material.namedSpeakers) { $0.label }?.id)
    }

    /// The one entry whose full name is `words`, when no other entry could be meant by them.
    private static func onlyMatch<Entry>(
        _ words: [String], in entries: [Entry], name: (Entry) -> String
    ) -> Entry? {
        let wanted = Set(words)
        guard !wanted.isEmpty else { return nil }
        let possible = entries.filter { wanted.isSubset(of: ActionText.fullName(name($0))) }
        guard possible.count == 1, let only = possible.first, Set(ActionText.fullName(name(only))) == wanted else {
            return nil
        }
        return only
    }

    /// Who does it (rule 4): what the words say of an assignment or a takeover (`statedAssignee`), else whom the
    /// speaker's ticket is for (`ticketFor`), else the line's speaker, and nobody when the speaker is not certain.
    private func assignee(
        _ proposed: ActionPerson?, kind: ActionKind, quote: QuoteMatch, speaker: ActionSpeaker
    ) -> (person: ActionPerson?, isNamed: Bool, isRefused: Bool, asks: Bool) {
        let stated = statedAssignee(proposed, kind: kind, quote: quote, speaker: speaker)
        if kind == .task, !stated.isNamed {
            switch ticketFor(quote) {
            case .person(let person): return (person, true, false, false)
            case .unclear: return (nil, false, true, true)
            case nil: break
            }
        }
        return (stated.person, stated.isNamed, stated.isRefused, false)
    }

    /// The person the quote gives the task to, when that is the full name of exactly one participant; else the line's
    /// speaker. A person the quote only mentions ("Ola o to prosiła") does not get the task.
    private func statedAssignee(
        _ proposed: ActionPerson?, kind: ActionKind, quote: QuoteMatch, speaker: ActionSpeaker
    ) -> (person: ActionPerson?, isNamed: Bool, isRefused: Bool) {
        let row = material.lines[quote.line].speaker
        var own: ActionPerson?
        if kind == .task, speaker.role != .unsure, let row {
            let label = Self.displayName(material.lines[quote.line].utterance.speaker)
            if !label.isEmpty { own = person(named: label) }
            own?.speakerID = row.id
        }
        let evidence = assignment(in: quote)
        let takesOver = own != nil && evidence.speakerTakesOver
        guard let proposed, !Self.isBlank(proposed.name) else { return (own, takesOver, proposed?.address != nil) }
        let words = ActionText.fullName(Self.stripped(proposed.name, cap: Caps.name))
        if let row, Set(words) == Set(ActionText.fullName(row.label)), own != nil { return (own, takesOver, false) }
        let heard = heardNames(words, in: quote).filter { evidence.assigns(to: $0) }
        guard !heard.isEmpty else { return (own, takesOver, true) }
        /// Somebody else these words could name just as well ("Anna" is Ann's name in another case too).
        func isShared(with names: [[String]]) -> Bool {
            names.contains { name in
                name.sorted() != words.sorted()
                    && heard.contains {
                        ActionText.couldName(Array(material.lines[quote.line].folded.tokens[$0]), name)
                    }
            }
        }
        let speakerNames = material.namedSpeakers.map { ActionText.fullName($0.label) }
        if let participant = Self.onlyMatch(words, in: material.namedSpeakers, name: { $0.label }) {
            let name = Self.displayName(participant.label)
            guard !name.isEmpty, !isShared(with: speakerNames) else { return (own, takesOver, true) }
            var person = person(named: name)
            person.speakerID = participant.id
            return (person, true, false)
        }
        // A guest of the invite who was never heard, unless the name could also be one of the speakers.
        let couldBeSpeaker = speakerNames.contains { !Set(words).isDisjoint(with: $0) }
        if !couldBeSpeaker, let guest = Self.onlyMatch(words, in: meeting.inviteGuests, name: { $0.name }),
            !isShared(with: speakerNames + meeting.inviteGuests.map { ActionText.fullName($0.name) }),
            let name = supportedName(guest.name)
        {
            return (person(named: name), true, false)
        }
        return (own, takesOver, true)
    }

    private enum TicketOwner {
        case person(ActionPerson)
        /// Nobody can tell who: the card asks.
        case unclear
    }

    /// "Założę ticket dla Marka" (`ActionTicketFor`): the one participant or guest the ticket is for. `nil` when the
    /// words say nothing about it or name the speaker. Unclear for a name that is nobody's here or two people's, for
    /// "dla niego", for two names, and when the sentence also names somebody else or hands the task on.
    private func ticketFor(_ quote: QuoteMatch) -> TicketOwner? {
        let line = material.lines[quote.line]
        let quoted = quote.position..<quote.position + quote.count
        let sentence = material.sentence(around: quoted, line: quote.line, reach: 40)
        let words = sentence.map { index in
            // The dot of "17.4" ends no clause.
            let isInNumber =
                index > 0 && material.gap(line: quote.line, before: index) == "."
                && line.folded.tokens[index].allSatisfy(\.isNumber)
                && line.folded.tokens[index - 1].allSatisfy(\.isNumber)
            return ActionTicketFor.Word(
                folded: line.folded.tokens[index], written: material.text(line: quote.line, words: index..<index + 1),
                startsClause: !isInNumber && material.startsClause(line: quote.line, index))
        }
        let targets = ActionTicketFor.targets(
            in: words, overlapping: quoted.lowerBound - sentence.lowerBound..<quoted.upperBound - sentence.lowerBound)
        var found: [ActionPerson] = []
        var named: Set<Int> = []
        var isUnclear = false
        for target in targets {
            guard case .name(let range) = target else {
                isUnclear = true
                continue
            }
            named.formUnion(range)
            let heard = words[range].map(\.folded)
            let people = participants(named: heard)
            // "For Friday" and "for May" name a day, unless somebody is called that.
            if people.isEmpty, heard.allSatisfy(Self.isDayName) { continue }
            guard people.count == 1, let person = people[0] else {
                isUnclear = true
                continue
            }
            if !found.contains(person) { found.append(person) }
        }
        guard isUnclear || !found.isEmpty else { return nil }
        if isUnclear || found.count > 1 || isAlsoSomebodyElses(words, beside: named, than: found, line: quote.line) {
            return .unclear
        }
        let isSpeaker = found[0].speakerID.map { $0 == line.speaker?.id } ?? false
        return isSpeaker ? nil : .person(found[0])
    }

    private static func isDayName(_ word: String) -> Bool {
        ActionDateResolver.isWeekday(word) || ActionDateResolver.isMonthName(word)
            || ["christmas", "easter"].contains(word)
    }

    /// The speakers and guests these words can name; `nil` for one with no name that can stand on a card. A guest whose
    /// name is the only one that holds a speaker's name is that speaker.
    private func participants(named heard: [String]) -> [ActionPerson?] {
        func isNamed(_ label: String) -> Bool {
            let name = ActionText.fullName(label)
            return heard.allSatisfy { word in name.contains { material.isHeard(word, as: $0) } }
        }
        let speakers = material.namedSpeakers.filter { isNamed($0.label) }
        var guests = meeting.inviteGuests.filter { isNamed($0.name) }
        for speaker in speakers {
            let own = Set(ActionText.fullName(speaker.label))
            let holding = guests.indices.filter { own.isSubset(of: ActionText.fullName(guests[$0].name)) }
            if holding.count == 1 { guests.remove(at: holding[0]) }
        }
        return speakers.map { speaker in
            let name = Self.displayName(speaker.label)
            guard !name.isEmpty else { return nil }
            var person = person(named: name)
            person.speakerID = speaker.id
            return person
        }
            + guests.map { guest in
                // A surname nobody said is not put on a card: the words of the name heard here stand on it then.
                let said = guest.name.split(whereSeparator: \.isWhitespace)
                    .map { $0.trimmingCharacters(in: .punctuationCharacters) }
                    .filter { part in
                        heard.contains { word in ActionText.fullName(part).contains { material.isHeard(word, as: $0) } }
                    }
                return (supportedName(guest.name) ?? supportedName(said.joined(separator: " "))).map(person(named:))
            }
    }

    /// The sentence also names another participant, or assigns or gives the task away ("…i przypiszę komuś").
    private func isAlsoSomebodyElses(
        _ words: [ActionTicketFor.Word], beside named: Set<Int>, than found: [ActionPerson], line: Int
    ) -> Bool {
        let own = material.lines[line].speaker.map { Set(ActionText.fullName($0.label)) } ?? []
        let others = (material.namedSpeakers.map(\.label) + meeting.inviteGuests.map(\.name))
            .map { Set(ActionText.fullName($0)) }
            .filter { name in
                name != own && !found.contains { !name.isDisjoint(with: ActionText.fullName($0.name)) }
            }
        return words.indices.contains { index in
            let word = words[index].folded
            if ActionAssignment.isAssignVerb(word) { return true }
            if ActionAssignment.giveVerbs.contains(word),
                words[(index + 1)...].prefix(2).contains(where: { ["go", "to", "it"].contains($0.folded) })
            {
                return true
            }
            guard !named.contains(index), words[index].written.first?.isUppercase == true else { return false }
            return others.contains { name in name.contains { material.isHeard(word, as: $0) } }
        }
    }

    /// Where the quote says this name, word by word in some grammatical case.
    private func heardNames(_ name: [String], in quote: QuoteMatch) -> [Range<Int>] {
        guard !name.isEmpty, name.count <= quote.count else { return [] }
        let tokens = material.lines[quote.line].folded.tokens
        return (quote.position...(quote.position + quote.count - name.count)).compactMap { start in
            let range = start..<start + name.count
            return zip(tokens[range], name).allSatisfy { material.isHeard($0, as: $1) } ? range : nil
        }
    }

    private func assignment(in quote: QuoteMatch) -> ActionAssignment {
        let line = material.lines[quote.line]
        // A few words around the quote are read too: "dam Oli" may go on with "znać".
        let low = max(0, quote.position - 1)
        let high = min(line.folded.tokens.count, quote.position + quote.count + 4)
        return ActionAssignment(
            words: Array(line.folded.tokens[low..<high]),
            written: (low..<high).map { material.text(line: quote.line, words: $0..<$0 + 1).lowercased() },
            breaks: (low..<high).map { material.startsClause(line: quote.line, $0) },
            quote: quote.position - low..<quote.position - low + quote.count, offset: low,
            isEnglish: material.isEnglish, isSupposed: isSupposed(before: quote))
    }

    /// One of the three words before the quote, in its clause, puts a condition: "Jeśli jednak | nie wyślę oferty".
    private func isSupposed(before quote: QuoteMatch) -> Bool {
        var index = quote.position
        while quote.position - index < 3, index > 0, !material.startsClause(line: quote.line, index) {
            index -= 1
            if ActionAssignment.conditionals.contains(material.lines[quote.line].folded.tokens[index]) { return true }
        }
        return false
    }

    // MARK: Speaker role

    /// One resolved voice said the words: not a line without a speaker, words two people said, or a generic label on a
    /// track that may carry several people.
    private func isOneVoice(_ quote: QuoteMatch) -> Bool {
        guard let speaker = material.lines[quote.line].speaker, !quote.isSharedBySpeakers else { return false }
        return speaker.isSelf || !NotesGuard.isGenericLabel(speaker.label) || !mayHaveManyVoices(speaker.channel)
    }

    /// `other` only in a meeting where some speaker is marked as the user. In a room nobody is until the user says so
    /// ("To ja"), and until then every voice may be theirs, also one with their name.
    private func speakerInfo(for quote: QuoteMatch) -> ActionSpeaker {
        let line = material.lines[quote.line]
        var name = Self.displayName(line.utterance.speaker)
        // Nothing but an address was in the label: the generic labels of the meeting stay.
        if name.isEmpty { name = line.speaker?.isSelf == true ? SpeakerLabels.me : SpeakerLabels.others }
        let isOneVoice = isOneVoice(quote)
        guard isOneVoice, let speaker = line.speaker, meeting.speakers.contains(where: \.isSelf) else {
            let channel = line.speaker?.channel ?? line.utterance.channel
            return ActionSpeaker(
                name: name, role: .unsure,
                candidates: candidates(channel: channel, first: isOneVoice ? line.speaker : nil))
        }
        return ActionSpeaker(name: name, role: speaker.isSelf ? .self : .other)
    }

    /// Diarization gives every voice of a track its own speaker. Without it a track is one speaker however many people
    /// it carries, so nothing says that there is only one.
    private func mayHaveManyVoices(_ channel: AudioChannel) -> Bool {
        meeting.speakerMode != .diarized || meeting.speakers.count { $0.channel == channel } > 1
    }

    private func candidates(channel: AudioChannel?, first: Speaker? = nil) -> [ActionSpeaker.Candidate] {
        Self.owners(among: meeting.speakers, channel: channel, first: first)
    }

    /// "Who will do it?": always the user, then at most two named speakers of that channel, the one who said it first.
    /// The one rule: a stored card (`MeetingActionMapping`) asks here too, with the speakers as they are called by
    /// then. `userName` is for a meeting in which no speaker is marked as the user. `chosen`, the answer a card has,
    /// stays one more entry after the two while that speaker has a name and is of that channel: naming somebody else
    /// must not take the user's answer away.
    static func owners(
        among speakers: [Speaker], channel: AudioChannel?, userName: String? = nil, first: Speaker? = nil,
        keeping chosen: String? = nil
    ) -> [ActionSpeaker.Candidate] {
        let user = speakers.first(where: \.isSelf)
        let name = user.map { displayName($0.label) } ?? userName ?? ""
        var result = [
            ActionSpeaker.Candidate(
                id: user?.id ?? userCandidateID, name: name.isEmpty ? SpeakerLabels.me : name, isSelf: true)
        ]
        guard let channel else { return result }
        func candidate(_ speaker: Speaker) -> ActionSpeaker.Candidate? {
            guard !speaker.isSelf, speaker.channel == channel, !NotesGuard.isGenericLabel(speaker.label) else {
                return nil
            }
            let name = displayName(speaker.label)
            // A label that is nothing but an address is no name to choose.
            return name.isEmpty ? nil : ActionSpeaker.Candidate(id: speaker.id, name: name)
        }
        for speaker in speakers.filter({ $0.id == first?.id }) + speakers.filter({ $0.id != first?.id }) {
            guard result.count < 3 else { break }
            if let candidate = candidate(speaker) { result.append(candidate) }
        }
        if let chosen, !result.contains(where: { $0.id == chosen }),
            let kept = speakers.first(where: { $0.id == chosen }).flatMap(candidate)
        {
            result.append(kept)
        }
        return result
    }

    /// The candidate for the user in a meeting where no speaker is marked as the user.
    static let userCandidateID = "self"

    /// English names that are ordinary words too.
    static var ordinaryNames: Set<String> { Material.wordNames }
}

// MARK: - Material

extension ActionGuard {
    fileprivate struct Place: Sendable {
        var line: Int
        var position: Int
    }

    /// What the rules compare with, computed once per meeting.
    fileprivate struct Material: Sendable {
        struct Line: Sendable {
            var utterance: Utterance
            /// The line's text without hidden characters; quotes and phrases are cut out of it.
            var text: String
            var folded: ActionText.Folded
            /// The addresses in `text`, for the quote.
            var masks: [ActionContacts.Mask]
            /// The words as numbers, so that comparing a phrase is comparing integers.
            var ids: [Int]
            /// Only through the stored speaker id: a label alone identifies nobody.
            var speaker: Speaker?
            /// Tells voices apart; a line without a speaker is its own.
            var voice: String

            /// The dot before the word at `index` is one of "a.m." or "p.m.": inside it, or after it with the sentence
            /// going on in small letters.
            func isInHalfOfDay(before index: Int) -> Bool {
                let tokens = folded.tokens
                func isHalf(_ last: Int) -> Bool {
                    last > 0 && tokens[last] == "m" && ["a", "p"].contains(tokens[last - 1])
                }
                return index < tokens.count && (isHalf(index) || isHalf(index - 1) && !isCapitalised(index))
            }

            func isCapitalised(_ word: Int) -> Bool {
                text.unicodeScalars[folded.ranges[word]].first?.properties.isUppercase == true
            }

            /// Whether an ordinary English word is written here as a name: with a capital letter and not as the first
            /// word of a clause ("email Mark", "Tell Grace"). At the start of one it is a name only when somebody is
            /// called ("Will, can you…", "Thanks, Will."), after a title, or before the rest of the name.
            func isUsedAsName(_ index: Int, of name: [String]) -> Bool {
                guard isCapitalised(index) else { return false }
                let before = String(folded.gap(before: index, in: text)).trimmingCharacters(in: .whitespaces)
                if index > 0, before.isEmpty || ["mr", "mrs", "ms", "dr"].contains(folded.tokens[index - 1]) {
                    return true
                }
                let isLast = index + 1 == folded.ranges.count
                let after = String(folded.gap(before: index + 1, in: text)).trimmingCharacters(in: .whitespaces)
                if after.hasPrefix(",") || before.hasSuffix(",") && after.first.map(".?!".contains) == true {
                    return true
                }
                return !isLast && after.isEmpty && isCapitalised(index + 1) && name.contains(folded.tokens[index + 1])
            }

            /// The word at `index` is written as one name with the word beside it: with a capital letter and only a
            /// space or a hyphen between them. The first word of a sentence has its capital letter from that.
            func isPartOfName(_ index: Int, beside word: Int) -> Bool {
                guard folded.ranges.indices.contains(index), isCapitalised(index), folded.tokens[index] != "i" else {
                    return false
                }
                let gap = folded.gap(before: max(index, word), in: text)
                guard gap.allSatisfy({ $0.properties.isWhitespace && $0 != "\n" || $0 == "-" }) else { return false }
                if index > word || gap.contains("-") { return true }
                let before = folded.gap(before: index, in: text)
                return index > 0 && !before.contains { ".!?…\n:".unicodeScalars.contains($0) }
            }
        }

        let lines: [Line]
        let labels: [String]
        /// Every word said, speaker labels included.
        let words: ActionText.Vocabulary
        /// The words a person's name can be among: those written with a capital letter, and the speaker labels.
        private let nameWords: ActionText.Vocabulary
        private let labelNames: Set<String>
        /// The words of every guest's name and every label, name by name.
        private let knownNames: [[String]]
        let isEnglish: Bool
        let numbers: Set<Double>
        /// Every clock time said, in minutes after midnight.
        let times: Set<Int>
        /// The links of the user's own lines, exactly as they stand there.
        let ownLinks: Set<String>
        /// Speakers whose label is a real name.
        let namedSpeakers: [Speaker]
        /// The words of every name of those and of the guests.
        private let peopleNames: [[String]]
        /// The address of a guest by the sorted words of the full name.
        let guestAddresses: [[String]: String]
        /// The guests who can be meant by their first name alone, with the address of each.
        let firstNameAddresses: [(firstName: String, address: String)]
        private let wordIDs: [String: Int]
        private let occurrences: [[Place]]

        init(meeting: Meeting) {
            let speakers = Dictionary(meeting.speakers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var wordIDs: [String: Int] = [:]
            var occurrences: [[Place]] = []
            var lines: [Line] = []
            for (index, utterance) in meeting.utterances.enumerated() {
                let text = MarkdownText.strippingBidiAndControls(utterance.text)
                let folded = ActionText.folded(text)
                var ids: [Int] = []
                ids.reserveCapacity(folded.tokens.count)
                for (position, token) in folded.tokens.enumerated() {
                    let id = wordIDs[token] ?? occurrences.count
                    if id == occurrences.count {
                        wordIDs[token] = id
                        occurrences.append([])
                    }
                    ids.append(id)
                    occurrences[id].append(Place(line: index, position: position))
                }
                let speaker = utterance.speakerID.flatMap { speakers[$0] }
                lines.append(
                    Line(
                        utterance: utterance, text: text, folded: folded, masks: ActionContacts.masks(in: text),
                        ids: ids,
                        speaker: speaker,
                        voice: speaker.map { "id:" + $0.id } ?? "line:\(index)"))
            }
            self.lines = lines
            self.wordIDs = wordIDs
            self.occurrences = occurrences
            var seen: Set<String> = []
            labels = meeting.utterances.map(\.speaker).filter { seen.insert($0).inserted }
            let labelWords = labels.map { ActionText.tokens($0) }
            words = ActionText.Vocabulary(Array(wordIDs.keys) + labelWords.flatMap { $0 })
            let isEnglish = NotesLanguage.dominant(in: lines.map(\.text).joined(separator: " ")) == .english
            self.isEnglish = isEnglish
            let capitalised = lines.flatMap { line in
                line.folded.tokens.indices.filter(line.isCapitalised).map { line.folded.tokens[$0] }
            }
            // "Ale" begins many sentences and is a form of "Ala".
            nameWords = ActionText.Vocabulary(capitalised.filter { $0 != "ale" } + labelWords.flatMap { $0 })
            labelNames = Set(labelWords.flatMap { $0 })
            knownNames = meeting.inviteGuests.map { ActionText.fullName($0.name) } + labelWords
            // Line by line: "twenty" of one speaker and "five" of the next are not 25.
            numbers = lines.reduce(into: []) {
                $0.formUnion(
                    ActionText.saidNumbers(ActionGuard.withoutShiftedHours($1.text), isEnglish: isEnglish))
            }
            times = lines.reduce(into: []) { $0.formUnion(ActionDateResolver.saidTimes($1.text)) }
            ownLinks = lines.reduce(into: []) { links, line in
                // The text as it is stored: a link with a hidden character in it is not the one without.
                let text = line.utterance.text
                guard line.speaker?.isSelf == true, text.contains(".") || text.contains("://") else { return }
                for link in ActionContacts.webLinks(in: text) where link.unicodeScalars.count <= Caps.link {
                    links.insert(link)
                }
            }
            let namedSpeakers = meeting.speakers.filter { !NotesGuard.isGenericLabel($0.label) }
            self.namedSpeakers = namedSpeakers
            peopleNames = (namedSpeakers.map(\.label) + meeting.inviteGuests.map(\.name)).map(ActionText.fullName)
                .filter { !$0.isEmpty }
            let spoken = SpokenNames(
                wordIDs: wordIDs, occurrences: occurrences, lines: lines, labels: labelWords, isEnglish: isEnglish)
            guestAddresses = Self.addresses(
                of: meeting.inviteGuests, speakers: namedSpeakers.map { ActionText.fullName($0.label) }, spoken: spoken)
            let speakerLabels = namedSpeakers.map(\.label) + labels.filter { !NotesGuard.isGenericLabel($0) }
            firstNameAddresses = Self.firstNameAddresses(
                of: meeting.inviteGuests, speakers: speakerLabels.map(ActionText.fullName), spoken: spoken)
        }

        /// The word heard is the name word: in an English meeting the same word, else also in another case.
        func isHeard(_ heard: String, as name: String) -> Bool {
            isEnglish ? heard == name : ActionText.isForm(heard, of: name)
        }

        /// Every word of the name was said: as it is, or in another case as a name is written. A role in small letters
        /// ("klientowi") counts too, but a short word only as a name, for "al" is not enough to mean "Ala".
        func isNamed(_ name: String) -> Bool {
            let parts = ActionText.tokens(name)
                .filter { !ActionText.stopWords.contains($0) && !$0.allSatisfy(\.isNumber) }
            guard !parts.isEmpty else { return false }
            // "The art director" is a role of two words said as one.
            let isSaidWhole = parts.count > 1 && !places(of: parts).places.isEmpty
            return parts.allSatisfy { part in
                if Self.wordNames.contains(part), !isSaidWhole { return isSaidAsName(part, of: parts) }
                return words.contains(part) || nameWords.contains(part)
                    || !isEnglish && (nameWords.hasForm(of: part) || part.count > 4 && words.hasForm(of: part))
            }
        }

        /// English names that are ordinary words too: "will", "mark my words", "grace period".
        static let wordNames: Set<String> = [
            "april", "art", "august", "bill", "chase", "dawn", "don", "drew", "faith", "frank", "glen", "grace",
            "grant", "guy", "hope", "joy", "june", "lane", "major", "mark", "max", "may", "miles", "norm", "page",
            "pat", "penny", "ray", "reed", "rich", "rob", "rose", "sue", "summer", "will",
        ]

        /// One of `wordNames` was said as a name: it is in a speaker's label, stands somewhere written as a name, or,
        /// outside English, was said with a case ending ("Markowi").
        private func isSaidAsName(_ part: String, of name: [String]) -> Bool {
            if labelNames.contains(part) { return true }
            // "Will Smith" begins with a name also when only "Will" is proposed.
            let whole = name + knownNames.filter { $0.contains(part) }.flatMap { $0 }
            if let id = wordIDs[part],
                occurrences[id].contains(where: { lines[$0.line].isUsedAsName($0.position, of: whole) })
            {
                return true
            }
            return !isEnglish
                && wordIDs.contains { form, id in
                    form != part && ActionText.isForm(form, of: part)
                        && (part.count > 4 || occurrences[id].contains { lines[$0.line].isCapitalised($0.position) })
                }
        }

        /// The address of the one guest with exactly this first name. Another case is allowed for the word that was
        /// heard, never for the name proposed: "Paula" is not Paul.
        func address(ofFirstName words: [String]) -> String? {
            guard words.count == 1, let name = words.first else { return nil }
            let possible = firstNameAddresses.filter { $0.firstName == name }
            return possible.count == 1 ? possible.first?.address : nil
        }

        /// "Wyślę to Annie": the guests whose first name was said and is nobody else's, neither of another guest nor of
        /// a speaker. A speaker labelled with the bare first name may be somebody else, so it is one.
        private static func firstNameAddresses(
            of guests: [Guest], speakers: [[String]], spoken: SpokenNames
        ) -> [(firstName: String, address: String)] {
            let names = guests.map { ActionText.fullName($0.name) }
            var result: [(firstName: String, address: String)] = []
            var seen: Set<[String]> = []
            for (guest, words) in zip(guests, names) where words.count > 1 && seen.insert(words.sorted()).inserted {
                let address = guest.address.trimmingCharacters(in: .whitespaces)
                // "Kowalska, Anna".
                let parts = guest.name.split(separator: ",", maxSplits: 1).map { ActionText.fullName(String($0)) }
                guard isPlainAddress(address), let first = parts.count == 2 ? parts[1].first : words.first,
                    // The same guest listed with two addresses.
                    !zip(guests, names).contains(where: { other, name in
                        name.sorted() == words.sorted()
                            && other.address.trimmingCharacters(in: .whitespaces).lowercased() != address.lowercased()
                    }),
                    let heard = spoken.forms(ofFirstName: first, of: words), !heard.isEmpty
                else { continue }
                let others = (names + speakers).filter { $0.sorted() != words.sorted() }
                let isShared = others.contains { name in
                    name.contains { word in
                        ActionText.isForm(first, of: word) || ActionText.isForm(word, of: first)
                            || heard.contains { ActionText.isForm($0, of: word) }
                    }
                }
                if !isShared { result.append((first, address)) }
            }
            return result
        }

        /// D1: the address of each guest who can be meant by exactly one full name that was said. Every way the name was
        /// said is held against all guests and speakers together: "Anna Lee" may be Anna Lee or a form of Ann Lee, so
        /// with both of them in the meeting neither gets an address.
        private static func addresses(
            of guests: [Guest], speakers: [[String]], spoken: SpokenNames
        ) -> [[String]: String] {
            var entries: [(words: [String], address: String)] = []
            for guest in guests {
                let entry = (ActionText.fullName(guest.name), guest.address.trimmingCharacters(in: .whitespaces))
                // The same guest listed twice is still one guest.
                let isKnown = entries.contains {
                    $0.words.sorted() == entry.0.sorted() && $0.address.lowercased() == entry.1.lowercased()
                }
                if !isKnown { entries.append(entry) }
            }
            let names = Set(entries.map(\.words) + speakers)
            var result: [[String]: String] = [:]
            // No name has this many words; a longer one is not compared word by word.
            for entry in entries where (1...8).contains(entry.words.count) && isPlainAddress(entry.address) {
                let wanted = Set(entry.words)
                guard entries.count(where: { wanted.isSubset(of: $0.words) }) == 1 else { continue }
                let heard = spoken.forms(of: entry.words)
                guard !heard.isEmpty || spoken.isLabel(entry.words) else { continue }
                // A guest listed as "Anna" is not the "Anna Nowak" who was spoken of.
                if entry.words.count == 1, spoken.forms(ofFirstName: entry.words[0], of: entry.words) == nil {
                    continue
                }
                let others = names.filter { $0.sorted() != entry.words.sorted() }
                if heard.contains(where: { words in others.contains { ActionText.couldName(words, $0) } }) { continue }
                result[entry.words.sorted()] = entry.address
            }
            return result
        }

        /// One visible address and nothing else.
        private static func isPlainAddress(_ text: String) -> Bool {
            let parts = text.split(separator: "@", omittingEmptySubsequences: false)
            return parts.count == 2 && parts.allSatisfy { !$0.isEmpty } && !text.contains(where: \.isWhitespace)
                && !text.contains(where: { ",;<>\"".contains($0) })
                && text.unicodeScalars.count <= Caps.address && MarkdownText.strippingBidiAndControls(text) == text
        }

        /// The most places one search returns, and the most it looks at.
        private static let placeLimit = 1_000
        private static let searchLimit = 5_000

        /// The places where these words stand next to each other, in order, in the whole meeting or in one line.
        /// `isComplete` is `false` when a limit stopped the search: then the places prove nothing about the others.
        func places(of words: [String], inLine only: Int? = nil) -> (places: [Place], isComplete: Bool) {
            let ids = words.compactMap { wordIDs[$0] }
            guard !ids.isEmpty, ids.count == words.count,
                let rarest = ids.indices.min(by: { occurrences[ids[$0]].count < occurrences[ids[$1]].count })
            else { return ([], true) }
            let all = occurrences[ids[rarest]]
            let range = only.map { line in
                Self.firstIndex(in: all, ofLine: line)..<Self.firstIndex(in: all, ofLine: line + 1)
            }
            var result: [Place] = []
            for (seen, place) in all[range ?? all.indices].enumerated() {
                if seen == Self.searchLimit || result.count == Self.placeLimit { return (result, false) }
                let start = place.position - rarest
                let line = lines[place.line].ids
                guard start >= 0, start + ids.count <= line.count,
                    ids.indices.allSatisfy({ line[start + $0] == ids[$0] })
                else { continue }
                result.append(Place(line: place.line, position: start))
            }
            return (result, true)
        }

        /// The places are in the order of the lines.
        private static func firstIndex(in places: [Place], ofLine line: Int) -> Int {
            var low = 0
            var high = places.count
            while low < high {
                let middle = (low + high) / 2
                if places[middle].line < line { low = middle + 1 } else { high = middle }
            }
            return low
        }

        /// The line's own text of these words.
        func text(line: Int, words: Range<Int>) -> String {
            let line = lines[line]
            guard words.lowerBound >= 0, words.upperBound <= line.folded.ranges.count, !words.isEmpty else { return "" }
            return String(
                line.text.unicodeScalars[
                    line.folded.ranges[words.lowerBound]
                        .lowerBound..<line.folded.ranges[words.upperBound - 1].upperBound])
        }

        /// What stands between a word and the one before it (or the end of the line).
        func gap(line: Int, before word: Int) -> String {
            String(lines[line].folded.gap(before: word, in: lines[line].text))
        }

        func isSentenceEnd(line: Int, before word: Int) -> Bool {
            gap(line: line, before: word).contains { ".;!?…\n".contains($0) }
        }

        /// Punctuation, or the beginning of the line, stands before the word.
        func startsClause(line: Int, _ word: Int) -> Bool {
            word == 0 || gap(line: line, before: word).contains { !$0.isWhitespace && !"'’-".contains($0) }
        }

        /// The words with the rest of their clause, at most `reach` words on each side.
        func clause(around words: Range<Int>, line: Int, reach: Int = .max) -> Range<Int> {
            extended(words, line: line, reach: reach) { startsClause(line: line, $0) }
        }

        /// The words with the rest of their sentence, at most `reach` words on each side. Inside a sentence the next
        /// word is small or a number: "o 10.30", "o godz. 10", "at 2 p.m. for an hour", "o 10… na godzinę".
        func sentence(around words: Range<Int>, line: Int, reach: Int = .max) -> Range<Int> {
            extended(words, line: line, reach: reach) { word in
                let gap = gap(line: line, before: word)
                if gap.contains("\n") { return true }
                return gap.contains { ".!?…".contains($0) } && lines[line].isCapitalised(word)
                    && !(word > 0 && ["mr", "mrs", "ms", "dr"].contains(lines[line].folded.tokens[word - 1]))
            }
        }

        private func extended(
            _ words: Range<Int>, line: Int, reach: Int = .max, isStart: (Int) -> Bool
        ) -> Range<Int> {
            let count = lines[line].folded.tokens.count
            var (low, high) = (words.lowerBound, words.upperBound)
            while low > 0, words.lowerBound - low < reach, !isStart(low) { low -= 1 }
            while high < count, high - words.upperBound < reach, !isStart(high) { high += 1 }
            return low..<high
        }

        /// The names in a stretch of a line.
        func names(line: Int, words: Range<Int>, kind: ActionKind) -> ActionNames {
            ActionNames(
                words: words.map { word in
                    ActionNames.Word(
                        text: lines[line].folded.tokens[word],
                        written: text(line: line, words: word..<word + 1).lowercased(),
                        isCapitalised: lines[line].isCapitalised(word), startsClause: startsClause(line: line, word))
                }, isEnglish: isEnglish, kind: kind)
        }

        /// The names of the other speakers and of the guests.
        func otherNames(than speaker: Speaker?) -> [[String]] {
            let own = speaker.map { ActionText.fullName($0.label) } ?? []
            return peopleNames.filter { $0 != own }
        }
    }

    /// Looks for full names said as one name, in any grammatical case.
    private struct SpokenNames {
        private let byInitial: [Character: [String]]
        private let wordIDs: [String: Int]
        private let occurrences: [[Place]]
        private let lines: [Material.Line]
        private let labels: [[String]]
        /// English has no case endings, so only the name itself counts.
        private let isEnglish: Bool

        init(
            wordIDs: [String: Int], occurrences: [[Place]], lines: [Material.Line], labels: [[String]], isEnglish: Bool
        ) {
            self.isEnglish = isEnglish
            self.wordIDs = wordIDs
            self.occurrences = occurrences
            self.lines = lines
            self.labels = labels
            byInitial = Dictionary(grouping: wordIDs.keys) { $0.first ?? " " }
        }

        /// The name is a speaker's label.
        func isLabel(_ name: [String]) -> Bool {
            labels.contains { label in
                let words = ActionText.fullName(label.joined(separator: " "))
                return words == name || words == name.reversed()
            }
        }

        /// The different ways this guest's first name was said, or `nil` when it was said at least once as somebody
        /// else's: with another surname ("Annie Nowak") or as a part of a longer name ("Anna-Maria"). Only words with a
        /// capital letter count, because some first names are ordinary words too ("Will").
        func forms(ofFirstName first: String, of name: [String]) -> Set<String>? {
            let surnames = name.filter { $0 != first }
            var result: Set<String> = []
            for form in first.first.flatMap({ byInitial[$0] }) ?? [] where isHeard(form, as: first) {
                for place in wordIDs[form].map({ occurrences[$0] }) ?? [] {
                    let line = lines[place.line]
                    guard line.isCapitalised(place.position) else { continue }
                    for neighbour in [place.position - 1, place.position + 1] {
                        guard line.isPartOfName(neighbour, beside: place.position) else { continue }
                        let word = line.folded.tokens[neighbour]
                        if !surnames.contains(where: { ActionText.isForm(word, of: $0) }) { return nil }
                    }
                    // "Will do" says no Will.
                    if form != first || !Material.wordNames.contains(first)
                        || line.isUsedAsName(place.position, of: name)
                    {
                        result.insert(form)
                    }
                }
            }
            return result
        }

        private func isHeard(_ heard: String, as name: String) -> Bool {
            isEnglish ? heard == name : ActionText.isForm(heard, of: name)
        }

        /// The different ways "Anna Kowalska" was said as one name: "Annie Kowalskiej", "Kowalska Anna".
        func forms(of name: [String]) -> Set<[String]> {
            var result: Set<[String]> = []
            for order in [name, Array(name.reversed())] {
                let forms = order.map { part in
                    Set((part.first.flatMap { byInitial[$0] } ?? []).filter { isHeard($0, as: part) })
                }
                for first in forms.first ?? [] {
                    for place in wordIDs[first].map({ occurrences[$0] }) ?? [] {
                        let words = lines[place.line].folded.tokens
                        guard place.position + forms.count <= words.count,
                            forms.indices.allSatisfy({ forms[$0].contains(words[place.position + $0]) })
                        else { continue }
                        result.insert(Array(words[place.position..<place.position + forms.count]))
                    }
                }
            }
            return result
        }
    }
}

// MARK: - Assignment

/// What a quote says about who does the task (spec rule 4, line 710), and whether it takes a promise back (rule 7). It
/// knows a closed list of Polish and English verbs, so it misses forms rather than inventing one: what it does not
/// recognise leaves the task with the line's speaker, and a promise on its card.
struct ActionAssignment {
    /// Folded words: those of the quote and a few around it.
    let words: [String]
    /// The same words in lower case as they stand in the transcript: "wyślę" (I) and "wyśle" (he or she) fold alike.
    let written: [String]
    /// Punctuation, or the beginning of the line, stands before the word.
    let breaks: [Bool]
    /// The quote among `words`.
    let quote: Range<Int>
    /// The place of the first word in its line.
    let offset: Int
    let isEnglish: Bool
    /// A condition stands before the quote, in its clause.
    let isSupposed: Bool

    // MARK: Who does it

    /// The quote gives the task to the person named at these words of the line: "przypiszę Oli", "give it to Leo", "Ola
    /// założy ticket", "Ola, możesz założyć ticket?". Being mentioned ("ticket dla Oli", "for Leo") is not enough, and a
    /// promise of the speaker's own ("założę ticket, Ola o to prosiła") keeps the task with the speaker.
    func assigns(to lineWords: Range<Int>) -> Bool {
        let name = lineWords.lowerBound - offset..<lineWords.upperBound - offset
        guard name.lowerBound >= quote.lowerBound, name.upperBound <= quote.upperBound else { return false }
        let isAsking = isQuestioned(name)
        if !isAsking, isGiven(to: name) { return true }
        return !speakerPromises && (!isAsking && isSubject(name) || isAsked(name))
    }

    /// "Nie wiem, czy Tomek założy ticket", "if Tomek files it", "Tomek założy ticket czy ja?": nobody was given
    /// the task.
    private func isQuestioned(_ name: Range<Int>) -> Bool {
        var index = name.lowerBound
        while index > 0, !breaks[index] {
            index -= 1
            if ["czy", "if", "whether"].contains(words[index]) { return true }
        }
        index = name.upperBound
        while index < words.count, !breaks[index] || words[index] == "czy" {
            if words[index] == "czy" { return true }
            index += 1
        }
        return false
    }

    /// The speaker takes the task over, in words that say so: "wezmę to", "założę go sama", "I'll take it", "assign it to
    /// me". An ordinary promise ("założę ticket jutro") does not say that it changes who does the task.
    var speakerTakesOver: Bool {
        quote.contains { index in
            if let verb = promise(at: index) {
                if !isEnglish, quote.contains(where: { ["sam", "sama", "samodzielnie"].contains(words[$0]) }) {
                    return true
                }
                if quote.contains(where: { words[$0] == "myself" }) { return true }
                return takes(at: verb)
            }
            guard Self.giveVerbs.contains(words[index]) || Self.isAssignVerb(words[index]), !isDenied(index) else {
                return false
            }
            return (index + 1..<min(index + 6, quote.upperBound)).contains { next in
                ["mi", "mnie", "sobie", "siebie", "me", "myself"].contains(words[next])
                    && !breaks[index + 1...next].contains(true)
            }
        }
    }

    /// A verb of taking a task, with the task as its object: "wezmę to", "I'll take that one", not "I'll take a look".
    private func takes(at verb: Int) -> Bool {
        let next = word(verb + 1)
        if ["wezme", "biore", "przejme", "przejmuje", "zajme", "zajmuje", "ogarne", "ogarniam"].contains(words[verb]) {
            return !["udzial", "urlop", "wolne", "pod", "ze", "sobie"].contains(next)
        }
        guard ["take", "do", "handle", "own", "keep"].contains(words[verb]) else { return false }
        return ["it", "this", "that", "the", "over", "on"].contains(next) && word(verb + 2) != "back"
            || next == "care" && word(verb + 2) == "of"
    }

    private func word(_ index: Int) -> String { words.indices.contains(index) ? words[index] : "" }

    /// "Nie przypiszę", "won't assign", "do not give".
    private func isDenied(_ index: Int) -> Bool {
        (max(0, index - 2)..<index).contains {
            ["nie", "not"].contains(words[$0]) || (words[$0] == "t" && $0 > 0 && !breaks[$0])
        }
    }

    // MARK: Promises

    /// The speaker promises something in the first person.
    private var speakerPromises: Bool { quote.contains { promise(at: $0) != nil } }

    /// The verb of a first-person promise that starts here ("założę", "I'll file", "let me check"), unless it is denied.
    private func promise(at index: Int) -> Int? {
        if Self.isTaskVerb(words[index]) || ["bede"].contains(words[index]) {
            let form = written[index]
            let isFirstPerson = form.hasSuffix("ę") || (form.hasSuffix("am") && !form.hasSuffix("łam"))
            return isFirstPerson && !isDenied(index) ? index : nil
        }
        var verb: Int
        if words[index] == "i", ["ll", "will", "shall", "can"].contains(word(index + 1)) {
            verb = index + 2
        } else if words[index] == "let", word(index + 1) == "me" {
            verb = index + 2
        } else if words[index] == "i", ["m", "am"].contains(word(index + 1)), word(index + 2) == "going" {
            verb = index + 4
        } else {
            return nil
        }
        while ["just", "probably", "actually", "then", "also", "have", "to", "definitely"].contains(word(verb)) {
            verb += 1
        }
        guard quote.contains(verb), words[verb] != "not" else { return nil }
        return verb
    }

    // MARK: Forms of assignment

    /// Before a name these make it something other than the person who gets the task.
    private static let prepositions: Set<String> = [
        "dla", "for", "z", "ze", "od", "do", "u", "o", "na", "po", "przez", "przed", "w", "we", "with", "from", "about",
        "by", "of", "to", "przy", "bez", "jak", "niz", "than", "like", "via", "at", "on",
    ]
    static let giveVerbs: Set<String> = [
        "dam", "daje", "damy", "dajemy", "dac", "daj", "dajmy", "dajcie", "oddam", "oddaje", "oddac", "oddaj",
        "przekaze",
        "przekazuje", "przekazac", "przekaz", "give", "giving", "hand", "handing", "pass", "passing", "delegate",
    ]
    /// The task as the thing that is given.
    private static let objects: Set<String> = [
        "go", "to", "ja", "je", "ten", "te", "it", "this", "that", "them", "one",
    ]
    private static func isTaskNoun(_ word: String) -> Bool {
        ["ticket", "zadani", "task", "zgloszeni", "temat", "spraw", "blad", "issue", "bug", "job"].contains {
            word.hasPrefix($0)
        }
    }
    static func isAssignVerb(_ word: String) -> Bool {
        ["przypis", "przypisz", "przydziel", "powierz", "zlec", "assign"].contains { word.hasPrefix($0) }
    }
    /// What may follow the name in "dam Oli, …" without being the thing that is given ("dam Oli znać", "give Leo access").
    private static let connectors: Set<String> = [
        "bo", "i", "a", "oraz", "albo", "lub", "zeby", "do", "na", "w", "od", "jutro", "dzis", "dzisiaj", "pojutrze",
        "skoro", "jak", "ze", "z", "termin", "po", "przed", "ale", "and", "because", "so", "on", "until", "tomorrow",
        "today", "as", "since", "next", "with", "but", "by", "then", "or",
    ]

    /// "Przypiszę Oli", "daję go Kubie", "ticket na eksport dam Uli", "give it to Leo", "assign Leo".
    private func isGiven(to name: Range<Int>) -> Bool {
        let before = word(name.lowerBound - 1)
        // "Leo's ticket" is a ticket, not Leo.
        if word(name.upperBound) == "s", !breaks[name.upperBound],
            !["going", "got"].contains(word(name.upperBound + 1))
        {
            return false
        }
        var verb = name.lowerBound - 1
        while verb >= quote.lowerBound, name.lowerBound - verb <= 8, !breaks[verb + 1] {
            defer { verb -= 1 }
            let isAssign = Self.isAssignVerb(words[verb])
            guard isAssign || Self.giveVerbs.contains(words[verb]) else { continue }
            if isDenied(verb) { return false }
            let isNext = verb == name.lowerBound - 1
            let between = words[(verb + 1)..<name.lowerBound]
            if isAssign { return isNext || ["to", "do", "na"].contains(before) || !Self.prepositions.contains(before) }
            let isPolish = !["give", "giving", "hand", "handing", "pass", "passing", "delegate"].contains(words[verb])
            let followed = word(name.upperBound)
            let gives: Bool
            if isPolish {
                // "To" is "it" here: "dam to Oli".
                guard before == "to" || !Self.prepositions.contains(before) else { return false }
                var clause = verb
                while clause > quote.lowerBound, !breaks[clause] { clause -= 1 }
                gives =
                    between.contains { Self.objects.contains($0) } || Self.isTaskNoun(followed)
                    || words[clause..<name.lowerBound].contains(where: Self.isTaskNoun)
                    || verb > clause && Self.objects.contains(words[verb - 1])
            } else if before == "to" {
                let object = between.dropLast().filter { $0 != "over" }
                gives =
                    object.contains(where: Self.isTaskNoun)
                    || (object.last.map(Self.objects.contains) == true && object.count <= 2)
            } else {
                return isNext && (Self.objects.contains(followed) || Self.isTaskNoun(word(name.upperBound + 1)))
            }
            return gives
                && (name.upperBound >= words.count || breaks[name.upperBound] || Self.connectors.contains(followed)
                    || Self.isTaskNoun(followed))
        }
        return false
    }

    /// The name is who will do it: "Ola założy ticket", "niech Ola to zrobi", "Leo will file it", "Leo is going to fix it".
    private func isSubject(_ name: Range<Int>) -> Bool {
        let before = word(name.lowerBound - 1)
        if !breaks[name.lowerBound], Self.prepositions.contains(before) { return false }
        let fillers: Set<String> = [
            "sie", "to", "go", "ja", "je", "tym", "tam", "tu", "juz", "nam", "mi", "ci", "tez", "wam", "im", "mu",
            "jej",
            "ten", "jutro", "dzis", "potem", "also", "just", "then", "probably",
        ]
        var next = name.upperBound
        while next < quote.upperBound, next - name.upperBound < 4, !breaks[next] {
            defer { next += 1 }
            let current = words[next]
            if current == "nie" || current == "not" { return false }
            if Self.isTaskVerb(current) { return isThirdPerson(written[next]) || isSecondPerson(current) }
            if ["ma", "musi", "powinien", "powinna", "moze", "bedzie"].contains(current) {
                return (next + 1..<min(next + 4, quote.upperBound)).contains {
                    Self.isTaskVerb(words[$0]) && words[$0].hasSuffix("c")
                } && !words[next..<min(next + 3, quote.upperBound)].contains("nie")
            }
            let isModal =
                ["will", "ll", "shall", "should", "must", "can"].contains(current)
                || (["is", "s"].contains(current) && word(next + 1) == "going")
                || (["has", "needs"].contains(current) && word(next + 1) == "to")
            if isModal {
                return (next + 1..<min(next + 5, quote.upperBound)).contains { Self.englishVerbs.contains(words[$0]) }
                    && !words[next..<min(next + 4, quote.upperBound)].contains("not")
            }
            if ["let", "have"].contains(before) { return Self.englishVerbs.contains(current) }
            if !fillers.contains(current) { return false }
        }
        return false
    }

    /// The name is called, and the same sentence asks: "Ola, możesz założyć ticket?", "Could you file it, Leo?".
    private func isAsked(_ name: Range<Int>) -> Bool {
        guard breaks[name.lowerBound], name.upperBound >= words.count || breaks[name.upperBound] else { return false }
        return quote.contains { index in
            guard !name.contains(index), !isDenied(index) else { return false }
            let current = words[index]
            if isSecondPerson(current) || ["mozesz", "moglbys", "moglabys"].contains(current) { return true }
            if Self.imperatives.contains(current) { return !written[index].hasSuffix("ę") }
            if ["could", "can", "would", "will"].contains(current) { return word(index + 1) == "you" }
            if current == "please" { return Self.englishVerbs.contains(word(index + 1)) }
            return index == name.upperBound && Self.englishVerbs.contains(current)
        }
    }

    /// "Założy", "zrobi", "wyśle", "zakłada": not "założę", and not the past "założyła".
    private func isThirdPerson(_ form: String) -> Bool {
        ["y", "i", "e", "a"].contains { form.hasSuffix($0) } && !form.hasSuffix("ła") && !form.hasSuffix("li")
            && !form.hasSuffix("ły")
    }

    private func isSecondPerson(_ word: String) -> Bool {
        Self.isTaskVerb(word) && word.hasSuffix("sz") && !Self.imperatives.contains(word)
    }

    /// The stems of the verbs a task is promised with.
    static func isTaskVerb(_ word: String) -> Bool { verbStem(word) != nil }

    private static func verbStem(_ word: String) -> String? {
        guard word.count >= 4 else { return nil }
        return verbStems.first { word.hasPrefix($0) }
    }

    private static let verbStems = [
        "zaloz", "zaklada", "zrob", "robi", "wysl", "wysyl", "przesl", "rozesl", "napisz", "napisa", "opisz", "opisa",
        "przygotuj", "przygotow", "popraw", "wpisz", "wpisa", "wpisuj", "dopisz", "dopisa", "utworz", "stworz",
        "zglosz",
        "zglosi", "zglasz", "sprawdz", "uzupeln", "zajm", "wezm", "wezmi", "biore", "bierz", "przejm", "dodam", "dodaj",
        "doda", "napraw", "umowi", "umawia", "dokoncz", "ogarn", "przejrz", "przetestuj", "wdroz", "zadzwon", "zaprosz",
        "zapros", "zarezerwuj", "zaplanuj", "ustaw", "ustal", "zorganizuj", "poprosz", "zmieni", "usun", "odnow",
    ]
    private static let imperatives: Set<String> = [
        "zaloz", "zrob", "wyslij", "przeslij", "napisz", "opisz", "przygotuj", "popraw", "wpisz", "dopisz", "utworz",
        "stworz", "zglos", "sprawdz", "uzupelnij", "zajmij", "wez", "przejmij", "dodaj", "napraw", "umow", "dokoncz",
        "ogarnij", "przejrzyj", "przetestuj", "wdroz", "zadzwon", "zapros", "zarezerwuj", "zaplanuj", "ustaw", "prosze",
    ]
    private static let englishVerbs: Set<String> = [
        "file", "open", "create", "take", "handle", "do", "write", "send", "make", "fix", "own", "add", "check",
        "prepare",
        "look", "set", "review", "update", "draft", "raise", "log", "pick", "follow", "finish", "schedule", "book",
        "call",
        "invite", "share", "email", "investigate", "put",
    ]

    // MARK: Taking back

    static let conditionals: Set<String> = ["jesli", "jezeli", "jak", "gdyby", "czy", "if", "unless", "whether"]

    /// "Jeśli nie wyślę oferty", "a co jak nie wyślę", "if I won't send it": a case that is thought of, not a decision.
    private func isSupposed(_ index: Int) -> Bool {
        if isSupposed, index == quote.lowerBound || !breaks[quote.lowerBound + 1...index].contains(true) { return true }
        var word = index
        while word > 0, index - word < 3, !breaks[word] {
            word -= 1
            if Self.conditionals.contains(words[word]) { return true }
        }
        return false
    }

    /// The words deny the speaker's own promise ("nie wyślę", "I won't send"), give it to somebody else ("jednak wyśle
    /// dział obsługi", "nie ja") or cancel it. Not when they promise something at the same time: "nie dziś, wyślę jutro"
    /// moves a promise.
    var takesBack: Bool {
        let cancels = quote.contains { index in
            if isSupposed(index) { return false }
            // "I'll drop the report in the folder" hands it over; only "drop it" and "drop that" give it up.
            if words[index] == "drop" {
                return !isDenied(index)
                    && (["it", "that"].contains(word(index + 1)) || index + 1 >= words.count || breaks[index + 1])
            }
            return !isDenied(index)
                && ([
                    "skresl", "wykresl", "anuluj", "odwoluj", "odwolam", "rezygnuj", "odpuszcz", "wycofuj", "zapomnij",
                ]
                .contains { words[index].hasPrefix($0) }
                    || ["cancel", "scrap", "forget"].contains(words[index]))
        }
        if cancels { return true }
        if speakerPromises { return false }
        return quote.contains { index in
            if isSupposed(index) { return false }
            let next = word(index + 1)
            switch words[index] {
            case "nie":
                if next == "ja" { return quote.contains(index + 1) }
                // "Nie mogę się doczekać" looks forward to it, and "nie wyślę dzisiaj" only moves it.
                if quote.contains(where: { words[$0].hasPrefix("doczek") }) || isDeferred(after: index) {
                    return false
                }
                // "Nie wyślę", "nie będę tego wysyłać", "nie dam rady", "nie mogę".
                return (index + 1..<min(index + 3, quote.upperBound)).contains { verb in
                    let isOwn = written[verb].hasSuffix("ę") || written[verb].hasSuffix("am")
                    return isOwn && !written[verb].hasSuffix("łam")
                        && (Self.isTaskVerb(words[verb]) || ["bede", "moge", "dam"].contains(words[verb]))
                }
            case "jednak":
                return (index + 1..<quote.upperBound).contains {
                    Self.isTaskVerb(words[$0]) && isThirdPerson(written[$0])
                }
            case "won", "can":
                return next == "t" && index > quote.lowerBound && words[index - 1] == "i" && !isDeferred(after: index)
            case "cannot":
                return index > quote.lowerBound && words[index - 1] == "i" && !isDeferred(after: index)
            case "not":
                let before = index > quote.lowerBound ? words[index - 1] : ""
                if next == "me" { return true }
                let isOwn =
                    (next == "going" && ["m", "am"].contains(before))
                    || (before == "will" && index > quote.lowerBound + 1 && words[index - 2] == "i")
                return isOwn && !isDeferred(after: index)
            default:
                return false
            }
        }
    }

    /// A refusal with a time or a condition after it keeps the promise: "not today", "nie wyślę bez twojej zgody".
    private func isDeferred(after index: Int) -> Bool {
        let limits: Set<String> = [
            "dzis", "dzisiaj", "jutro", "teraz", "jeszcze", "bez", "przed", "zanim", "dopoki", "poki", "today",
            "tonight", "tomorrow", "until", "till", "before", "without", "unless", "yet",
        ]
        // To the end of the quote, and on to the end of its clause.
        var next = index + 1
        while next < words.count, next < quote.upperBound || !breaks[next] {
            if limits.contains(words[next]) { return true }
            next += 1
        }
        return false
    }

    /// The words that take a promise back are about this one: they share a word of its title that tells it from others;
    /// or they say only "it" and deny the verb of its own quote.
    static func refers(_ evidence: [String], toTitle title: String, quote: String) -> Bool {
        // The title as promises are compared (`isOfTheSameTitle`), so signs around it do not hide its words.
        let subjects = ActionText.titleKeyWords(title).filter {
            $0.count > 2 && !ActionText.stopWords.contains($0) && !isTaskNoun($0) && !isTaskVerb($0)
                && !generalWords.contains($0) && !englishVerbs.contains($0)
        }
        func isSame(_ first: String, _ second: String) -> Bool {
            first == second || NotesText.wordsMatch(first, second) || NotesText.sharesStem(first, second)
        }
        if subjects.contains(where: { subject in evidence.contains { isSame($0, subject) } }) { return true }
        let promised = ActionText.titleKeyWords(quote)
        func isSharedVerb(_ word: String) -> Bool {
            if let stem = verbStem(word) { return promised.contains { verbStem($0) == stem } }
            return englishVerbs.contains(word) && promised.contains(word)
        }
        return evidence.contains(where: isSharedVerb) && evidence.contains(where: pronouns.contains)
            && evidence.allSatisfy { isSharedVerb($0) || pronouns.contains($0) || smallWords.contains($0) }
    }

    /// Words of a title that say the kind of the action, not what it is about.
    private static let generalWords: Set<String> = [
        "mail", "maila", "mailem", "email", "wiadomosc", "wiadomosci", "spotkanie", "spotkania", "meeting", "event",
        "kalendarz", "kalendarza", "nowy", "nowa", "nowe", "new", "for", "with", "about", "from", "dla", "przez",
        "oraz",
    ]
    private static let pronouns: Set<String> = [
        "go", "je", "jej", "to", "tego", "ten", "te", "tym", "niej", "nim", "ich", "it", "that", "this", "them", "ja",
    ]
    private static let smallWords: Set<String> = [
        "a", "i", "no", "nie", "jednak", "tak", "dobra", "dobrze", "ok", "okej", "wiec", "jako", "ze", "juz", "w",
        "takim", "razie", "niestety", "sam", "sama", "chyba", "raczej", "u", "siebie", "bede", "moge", "ll", "won", "t",
        "can", "cannot", "will", "not", "sorry", "well", "then", "so", "m", "am", "going", "actually", "after", "all",
        "na", "pewno", "teraz",
    ]
}
