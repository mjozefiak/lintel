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
///   claim. It is the evidence the card shows, so it is the one field an address said in the meeting may stand in.
/// - persons must be named in the transcript, in any grammatical case. An address comes only from the meeting's invite
///   (D1): the one guest whose full name is the person's, said in the meeting as one name. The model's own addresses
///   are never used, and no text field keeps one, however it is written (`ActionContacts`).
/// - a link is kept only when it is, whole, a link of a line whose resolved speaker is the user (V5).
/// - the date and the time are computed from `datePhrase` and `timePhrase`, which must stand in the transcript. The
///   model's date is never used; its time only tells 3:00 from 15:00 when the phrase leaves that open.
/// - every number in `title` and `description`, in digits or words, must be said; a title with another number drops
///   the action, a description with one is emptied.
/// - hidden and direction-changing characters are stripped and every field is capped (rule 8).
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
        var description: String = ""
        var assignee: ActionPerson?
        var to: [ActionPerson] = []
        var participants: [ActionPerson] = []
        var toEmails: [String] = []
        /// The model's `date` (event) or `due` (mail, ticket); the guard computes its own from `datePhrase`.
        var date: ActionDay?
        /// The words of the transcript that give the day.
        var datePhrase: String?
        /// `HH:MM`.
        var time: String?
        /// The words of the transcript that give the time.
        var timePhrase: String?
        var condition: String?
        /// Link values of the card; V5 keeps only those said by the user.
        var links: [String] = []
        /// The 1-based notes task this action belongs to, or `nil`.
        var task: Int?
        /// The quote's line, set by the guard.
        var sourceIndex: Int?

        init(
            kind: ActionKind, quote: String, speaker: String, title: String, description: String = "",
            assignee: ActionPerson? = nil, to: [ActionPerson] = [], participants: [ActionPerson] = [],
            toEmails: [String] = [], date: ActionDay? = nil, datePhrase: String? = nil, time: String? = nil,
            timePhrase: String? = nil, condition: String? = nil, links: [String] = [], task: Int? = nil,
            sourceIndex: Int? = nil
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
            self.condition = condition
            self.links = links
            self.task = task
            self.sourceIndex = sourceIndex
        }
    }

    /// A field the guard looked at and left empty, as opposed to one the model did not mention.
    enum Field: Sendable, Hashable {
        case description
        case assignee
        case to
        case participants
        case date
        case time
        case condition
        case links
    }

    /// A proposal that passed: its fields, the line's speaker and role, and that line.
    struct Guarded: Sendable, Equatable {
        var proposal: Proposal
        var speaker: ActionSpeaker
        /// The quote's 1-based line.
        var utterance: Int
        /// The quote's first word in that line, to order two promises of one line.
        var position = 0
        /// The store's id of the speaker, only when the speaker is certain (`self` or `other`).
        var ownerID: String?
        /// Fields given and refused, or ambiguous: an earlier mention must not fill them again (`ActionMerger`).
        var refused: Set<Field> = []
        /// The assignee is a person the quote names, not the line's speaker by default.
        var isAssigneeNamed = false
    }

    /// A promise taken back, with its evidence. Only `withdrawal(kind:title:quote:)` makes one, so `ActionMerger` never
    /// removes an action on a string the transcript does not have.
    struct Withdrawal: Sendable, Equatable {
        let kind: ActionKind
        let title: String
        let ownerID: String
        let utterance: Int
        let position: Int

        fileprivate init(kind: ActionKind, title: String, ownerID: String, utterance: Int, position: Int) {
            self.kind = kind
            self.title = title
            self.ownerID = ownerID
            self.utterance = utterance
            self.position = position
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
        static let people = 20
        static let links = 20
    }

    enum Finding: String, Sendable, CaseIterable {
        case droppedQuote = "dropped_quote"
        case droppedTitleNumber = "dropped_title_number"
        case speakerFixed = "speaker_fixed"
        case personRemoved = "person_removed"
        case emailRemoved = "email_removed"
        case linkRemoved = "link_removed"
        case dateFixed = "date_fixed"
        case dateRemoved = "date_removed"
        case timeFixed = "time_fixed"
        case timeRemoved = "time_removed"
        case descriptionNumber = "description_number"
        case conditionUnquoted = "condition_unquoted"
    }

    struct Report: Sendable, Equatable {
        var proposed = 0
        var kept = 0
        var droppedQuote = 0
        var droppedTitleNumber = 0
        var speakerFixed = 0
        var personRemoved = 0
        var emailRemoved = 0
        var linkRemoved = 0
        var dateFixed = 0
        var dateRemoved = 0
        var timeFixed = 0
        var timeRemoved = 0
        var descriptionNumber = 0
        var conditionUnquoted = 0

        mutating func count(_ finding: Finding) {
            switch finding {
            case .droppedQuote: droppedQuote += 1
            case .droppedTitleNumber: droppedTitleNumber += 1
            case .speakerFixed: speakerFixed += 1
            case .personRemoved: personRemoved += 1
            case .emailRemoved: emailRemoved += 1
            case .linkRemoved: linkRemoved += 1
            case .dateFixed: dateFixed += 1
            case .dateRemoved: dateRemoved += 1
            case .timeFixed: timeFixed += 1
            case .timeRemoved: timeRemoved += 1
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

    /// (kept actions, report, per-action findings in input order).
    func check(_ proposals: [Proposal]) -> (kept: [Guarded], report: Report, findings: [[Finding]]) {
        var report = Report()
        var kept: [Guarded] = []
        var perAction: [[Finding]] = []
        for proposal in proposals {
            report.proposed += 1
            let result = checkAction(proposal)
            perAction.append(result.findings)
            for finding in result.findings { report.count(finding) }
            if let guarded = result.guarded {
                report.kept += 1
                kept.append(guarded)
            }
        }
        return (kept, report, perAction)
    }

    /// (guarded action or nil, findings). Findings name the rule, never the text.
    func checkAction(_ proposal: Proposal) -> (guarded: Guarded?, findings: [Finding]) {
        guard let quote = matchQuote(proposal.quote) else { return (nil, [.droppedQuote]) }
        let line = material.lines[quote.line]
        let speaker = speakerInfo(for: quote)
        var findings: [Finding] = []
        var refused: Set<Field> = []
        if proposal.speaker.trimmingCharacters(in: .whitespacesAndNewlines) != line.utterance.speaker {
            findings.append(.speakerFixed)
        }

        var action = Proposal(
            kind: proposal.kind, quote: Self.capped(Self.oneLine(quote.text), Caps.quote), speaker: speaker.name,
            title: "", task: proposal.task.flatMap { $0 > 0 ? $0 : nil }, sourceIndex: line.utterance.id)

        action.title = clean(proposal.title, cap: Caps.title, findings: &findings)
        if !areNumbersSaid(in: action.title) { return (nil, findings + [.droppedTitleNumber]) }
        action.description = clean(
            proposal.description, cap: Caps.description, keepsLines: true, findings: &findings)
        if !areNumbersSaid(in: action.description) {
            findings.append(.descriptionNumber)
            action.description = ""
        }
        if action.description.isEmpty, !Self.isBlank(proposal.description) { refused.insert(.description) }

        action.to = people(proposal.to, findings: &findings)
        if action.to.isEmpty, !proposal.to.isEmpty || !proposal.toEmails.isEmpty { refused.insert(.to) }
        action.participants = people(proposal.participants, findings: &findings)
        if action.participants.isEmpty, !proposal.participants.isEmpty { refused.insert(.participants) }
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
        if assignee.isRefused {
            findings.append(.personRemoved)
            refused.insert(.assignee)
        }

        action.links = links(proposal.links, findings: &findings)
        if action.links.isEmpty, !proposal.links.isEmpty { refused.insert(.links) }

        setDate(of: &action, from: proposal, line: quote.line, findings: &findings, refused: &refused)
        setTime(of: &action, from: proposal, line: quote.line, findings: &findings, refused: &refused)

        if let condition = proposal.condition, !Self.isBlank(condition) {
            // In the speaker's own words or not at all: nobody else's condition is put on a card.
            if let said = saidPhrase(condition, cap: Caps.condition, line: quote.line) {
                let text = clean(said.text, cap: Caps.condition, findings: &findings)
                action.condition = text.isEmpty ? nil : text
            } else {
                findings.append(.conditionUnquoted)
            }
            if action.condition == nil { refused.insert(.condition) }
        }
        let guarded = Guarded(
            proposal: action, speaker: speaker, utterance: line.utterance.id, position: quote.position,
            ownerID: speaker.role == .unsure ? nil : line.speaker?.id, refused: refused,
            isAssigneeNamed: assignee.isNamed)
        return (guarded, findings)
    }

    /// A promise the meeting took back ("…jednak wyśle dział obsługi, nie ja"), when the quote is in the transcript and
    /// its speaker is certain; `nil` otherwise, and the card stays for the user to dismiss. `title` is the title of the
    /// promise.
    func withdrawal(kind: ActionKind, title: String, quote: String) -> Withdrawal? {
        var findings: [Finding] = []
        let title = clean(title, cap: Caps.title, findings: &findings)
        guard !ActionText.fold(title).isEmpty, let match = matchQuote(quote) else { return nil }
        let line = material.lines[match.line]
        guard speakerInfo(for: match).role != .unsure, let owner = line.speaker?.id else { return nil }
        return Withdrawal(
            kind: kind, title: title, ownerID: owner, utterance: line.utterance.id, position: match.position)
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
            keeping: Set(material.ownLinks.keys))
        findings.append(contentsOf: Array(repeating: .emailRemoved, count: scrubbed.addresses))
        findings.append(contentsOf: Array(repeating: .linkRemoved, count: scrubbed.links))
        let result = Self.capped(scrubbed.text, cap)
        if result.unicodeScalars.count == scrubbed.text.unicodeScalars.count { return result }
        // The cut may have gone through the user's own link, and half of a link is another link.
        return ActionContacts.scrubbed(result, keeping: Set(material.ownLinks.keys)).text
    }

    /// A speaker's label as a name to show.
    private static func cleanName(_ raw: String) -> String {
        capped(oneLine(stripped(raw, cap: Caps.name)), Caps.name)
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

    private func areNumbersSaid(in text: String) -> Bool {
        ActionText.claimedNumbers(text, isEnglish: material.isEnglish).allSatisfy(material.numbers.contains)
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
        /// The same words were said by another speaker too, so the line does not tell who promised.
        var isSharedBySpeakers = false
    }

    private func matchQuote(_ quote: String) -> QuoteMatch? {
        var text = Self.stripped(quote, cap: Caps.quote).trimmingCharacters(in: .whitespacesAndNewlines)
        if let label = material.labels.first(where: { !$0.isEmpty && text.hasPrefix($0 + ":") }) {
            text = String(text.dropFirst(label.count + 1))
        }
        let words = ActionText.tokens(text)
        let places = material.places(of: words)
        guard let first = places.first else { return nil }
        let voice = material.lines[first.line].voice
        return QuoteMatch(
            line: first.line, position: first.position, count: words.count,
            text: material.text(line: first.line, words: first.position..<first.position + words.count),
            isSharedBySpeakers: places.contains { material.lines[$0.line].voice != voice })
    }

    /// A source phrase as the transcript says it, and where. The quote's own line comes first: the other lines count
    /// only when it does not hold the phrase.
    private func saidPhrase(_ phrase: String?, cap: Int, line: Int) -> (text: String, places: [Place], count: Int)? {
        guard let phrase else { return nil }
        let words = ActionText.tokens(Self.stripped(phrase, cap: cap))
        let all = material.places(of: words)
        let own = all.filter { $0.line == line }
        let places = own.isEmpty ? all : own
        guard let first = places.first else { return nil }
        let text = material.text(line: first.line, words: first.position..<first.position + words.count)
        return (Self.capped(Self.oneLine(text), cap), places, words.count)
    }

    /// Everything the phrase is read as: by itself, and at each place together with the neighbours that belong to it,
    /// so that a phrase cut short ("wtorek" out of "w przyszły wtorek") does not hide a second reading.
    private func contexts(
        of phrase: (text: String, places: [Place], count: Int), belongs: (String) -> Bool
    ) -> Set<String> {
        let reach = 5
        var result: Set<String> = [phrase.text]
        for place in phrase.places {
            let line = material.lines[place.line]
            var low = place.position
            var high = place.position + phrase.count
            while low > 0, place.position - low < reach, belongs(line.folded.tokens[low - 1]),
                !material.isSentenceEnd(line: place.line, before: low)
            {
                low -= 1
            }
            while high < line.folded.tokens.count, high - place.position - phrase.count < reach,
                belongs(line.folded.tokens[high]), !material.isSentenceEnd(line: place.line, before: high)
            {
                high += 1
            }
            result.insert(material.text(line: place.line, words: low..<high))
            // A phrase said in this many ways ("w") is no evidence of one day.
            if result.count > 24 { return [] }
        }
        return result
    }

    private func setDate(
        of action: inout Proposal, from proposal: Proposal, line: Int, findings: inout [Finding],
        refused: inout Set<Field>
    ) {
        if let said = saidPhrase(proposal.datePhrase, cap: Caps.phrase, line: line),
            !ActionContacts.isPresent(in: said.text)
        {
            action.datePhrase = said.text
            var readings: Set<ActionDay> = []
            for context in contexts(of: said, belongs: ActionDateResolver.belongsToDate) {
                readings.formUnion(resolver.resolve(context))
            }
            if readings.count == 1 { action.date = readings.first }
        }
        if action.date == nil {
            if proposal.date != nil { findings.append(.dateRemoved) }
            if proposal.date != nil || proposal.datePhrase.map(Self.isBlank) == false { refused.insert(.date) }
        } else if action.date != proposal.date {
            findings.append(.dateFixed)
        }
    }

    private func setTime(
        of action: inout Proposal, from proposal: Proposal, line: Int, findings: inout [Finding],
        refused: inout Set<Field>
    ) {
        let given = proposal.time.flatMap { ActionDateResolver.minutes(Self.stripped($0, cap: Caps.phrase)) }
        let hasGiven = proposal.time.map(Self.isBlank) == false
        if let said = saidPhrase(proposal.timePhrase, cap: Caps.phrase, line: line),
            !ActionContacts.isPresent(in: said.text)
        {
            action.timePhrase = said.text
            let all = contexts(of: said, belongs: ActionDateResolver.belongsToClock).map(ActionDateResolver.clock)
            let readings = all.dropFirst().reduce(all.first ?? []) { $0.intersection($1) }
            if readings.count == 1, let only = readings.first {
                action.time = ActionDateResolver.time(only)
            } else if let given, readings.contains(given) {
                // The phrase names the hour; the model only says which half of the day.
                action.time = ActionDateResolver.time(given)
            }
        }
        if action.time == nil {
            if hasGiven { findings.append(.timeRemoved) }
            if hasGiven || proposal.timePhrase.map(Self.isBlank) == false { refused.insert(.time) }
        } else if given.map(ActionDateResolver.time) != action.time {
            findings.append(.timeFixed)
        }
    }

    // MARK: Links

    /// V5: only a whole link of the user's own line, and it is that line's text that is kept.
    private func links(_ proposed: [String], findings: inout [Finding]) -> [String] {
        var kept: [String] = []
        for link in proposed {
            let text = Self.stripped(link, cap: Caps.link).trimmingCharacters(in: .whitespacesAndNewlines)
            if let own = material.ownLinks[ActionContacts.canonical(text)], kept.count < Caps.links {
                if !kept.contains(own) { kept.append(own) }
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
        guard !ActionContacts.isPresent(in: name), ActionText.nameSupported(name, in: material.words),
            ActionText.tokens(name).allSatisfy({ !$0.contains(where: \.isNumber) || material.words.contains($0) })
        else { return nil }
        return name
    }

    /// The person from nothing but a name: the address D1 allows and the speaker that name is the label of.
    private func person(named name: String) -> ActionPerson {
        let words = ActionText.fullName(name)
        return ActionPerson(
            name: name, address: material.guestAddresses[words.sorted()],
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

    /// Who does it (rule 4): the person the quote itself names, when that is the full name of exactly one participant;
    /// else the line's speaker, and nobody when the speaker is not certain.
    private func assignee(
        _ proposed: ActionPerson?, kind: ActionKind, quote: QuoteMatch, speaker: ActionSpeaker
    ) -> (person: ActionPerson?, isNamed: Bool, isRefused: Bool) {
        let row = material.lines[quote.line].speaker
        var own: ActionPerson?
        if kind == .task, speaker.role != .unsure, let row {
            let label = ActionContacts.scrubbed(speaker.name).text
            if !label.isEmpty { own = person(named: label) }
            own?.speakerID = row.id
        }
        guard let proposed, !Self.isBlank(proposed.name) else { return (own, false, proposed?.address != nil) }
        let words = ActionText.fullName(Self.stripped(proposed.name, cap: Caps.name))
        if let row, Set(words) == Set(ActionText.fullName(row.label)), own != nil { return (own, false, false) }
        guard names(words, in: quote) else { return (own, false, true) }
        if let participant = Self.onlyMatch(words, in: material.namedSpeakers, name: { $0.label }) {
            var person = person(named: Self.cleanName(participant.label))
            person.speakerID = participant.id
            return (person, true, false)
        }
        // A guest of the invite who was never heard, unless the name could also be one of the speakers.
        let couldBeSpeaker = material.namedSpeakers.contains {
            !Set(words).isDisjoint(with: ActionText.fullName($0.label))
        }
        if !couldBeSpeaker, let guest = Self.onlyMatch(words, in: meeting.inviteGuests, name: { $0.name }),
            let name = supportedName(guest.name)
        {
            return (person(named: name), true, false)
        }
        return (own, false, true)
    }

    /// The quote says this name, word by word in some grammatical case, and not only to call the person ("Marta, założę
    /// ten ticket").
    private func names(_ name: [String], in quote: QuoteMatch) -> Bool {
        guard !name.isEmpty, name.count <= quote.count else { return false }
        let line = material.lines[quote.line]
        for start in quote.position...(quote.position + quote.count - name.count) {
            let heard = line.folded.tokens[start..<start + name.count]
            guard zip(heard, name).allSatisfy({ ActionText.isForm($0, of: $1) }) else { continue }
            let opensClause = start == 0 || !material.gap(line: quote.line, before: start).allSatisfy(\.isWhitespace)
            let isFollowedByComma = material.gap(line: quote.line, before: start + name.count).contains(",")
            if opensClause, isFollowedByComma { continue }
            return true
        }
        return false
    }

    // MARK: Speaker role

    private func speakerInfo(for quote: QuoteMatch) -> ActionSpeaker {
        let line = material.lines[quote.line]
        let name = Self.cleanName(line.utterance.speaker)
        guard let speaker = line.speaker, !quote.isSharedBySpeakers else {
            let channel = line.speaker?.channel ?? line.utterance.channel
            return ActionSpeaker(name: name, role: .unsure, candidates: candidates(channel: channel))
        }
        if speaker.isSelf { return ActionSpeaker(name: name, role: .self) }
        if NotesGuard.isGenericLabel(speaker.label), mayHaveManyVoices(speaker.channel) {
            return ActionSpeaker(name: name, role: .unsure, candidates: candidates(channel: speaker.channel))
        }
        return ActionSpeaker(name: name, role: .other)
    }

    /// Diarization gives every voice of a track its own speaker. Without it a track is one speaker however many people
    /// it carries, so nothing says that there is only one.
    private func mayHaveManyVoices(_ channel: AudioChannel) -> Bool {
        meeting.speakerMode != .diarized || meeting.speakers.count { $0.channel == channel } > 1
    }

    /// "Who will do it?": always the user, then at most two named speakers of that channel.
    private func candidates(channel: AudioChannel?) -> [ActionSpeaker.Candidate] {
        let user = meeting.speakers.first(where: \.isSelf)
        var result = [
            ActionSpeaker.Candidate(
                id: user?.id ?? Self.userCandidateID, name: user.map { Self.cleanName($0.label) } ?? SpeakerLabels.me,
                isSelf: true)
        ]
        guard let channel else { return result }
        for speaker in material.namedSpeakers.filter({ !$0.isSelf && $0.channel == channel }).prefix(2) {
            result.append(ActionSpeaker.Candidate(id: speaker.id, name: Self.cleanName(speaker.label)))
        }
        return result
    }

    /// The candidate for the user in a meeting where no speaker is marked as the user.
    static let userCandidateID = "self"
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
            /// The words as numbers, so that comparing a phrase is comparing integers.
            var ids: [Int]
            /// Only through the stored speaker id: a label alone identifies nobody.
            var speaker: Speaker?
            /// Tells voices apart; a line without a speaker is its own.
            var voice: String
        }

        let lines: [Line]
        let labels: [String]
        /// Every word said, speaker labels included.
        let words: ActionText.Vocabulary
        let isEnglish: Bool
        let numbers: Set<Double>
        /// Links of the user's own lines by their canonical form.
        let ownLinks: [String: String]
        /// Speakers whose label is a real name.
        let namedSpeakers: [Speaker]
        /// The address of a guest by the sorted words of the full name.
        let guestAddresses: [[String]: String]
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
                        utterance: utterance, text: text, folded: folded, ids: ids, speaker: speaker,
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
            // Line by line: "twenty" of one speaker and "five" of the next are not 25.
            numbers = lines.reduce(into: []) {
                $0.formUnion(ActionText.saidNumbers($1.text, isEnglish: isEnglish))
            }
            ownLinks = lines.reduce(into: [:]) { links, line in
                guard line.speaker?.isSelf == true, line.text.contains(".") || line.text.contains("://") else { return }
                for link in ActionContacts.webLinks(in: line.text) { links[ActionContacts.canonical(link)] = link }
            }
            namedSpeakers = meeting.speakers.filter { !NotesGuard.isGenericLabel($0.label) }
            let spoken = SpokenNames(wordIDs: wordIDs, occurrences: occurrences, lines: lines, labels: labelWords)
            guestAddresses = Self.addresses(of: meeting.inviteGuests, spoken: spoken)
        }

        /// D1: the address of each guest who can be meant by exactly one full name that was said.
        private static func addresses(of guests: [Guest], spoken: SpokenNames) -> [[String]: String] {
            var entries: [(words: [String], address: String)] = []
            for guest in guests {
                let entry = (ActionText.fullName(guest.name), guest.address.trimmingCharacters(in: .whitespaces))
                // The same guest listed twice is still one guest.
                let isKnown = entries.contains {
                    $0.words.sorted() == entry.0.sorted() && $0.address.lowercased() == entry.1.lowercased()
                }
                if !isKnown { entries.append(entry) }
            }
            var result: [[String]: String] = [:]
            for entry in entries where !entry.words.isEmpty && isPlainAddress(entry.address) {
                let wanted = Set(entry.words)
                guard entries.count(where: { wanted.isSubset(of: $0.words) }) == 1, spoken.contains(entry.words) else {
                    continue
                }
                result[entry.words.sorted()] = entry.address
            }
            return result
        }

        /// One visible address and nothing else.
        private static func isPlainAddress(_ text: String) -> Bool {
            let parts = text.split(separator: "@", omittingEmptySubsequences: false)
            return parts.count == 2 && parts.allSatisfy { !$0.isEmpty } && !text.contains(where: \.isWhitespace)
                && !text.contains(where: { ",;<>\"".contains($0) })
                && MarkdownText.strippingBidiAndControls(text) == text
        }

        /// The places where these words stand next to each other, in order. At most `limit`.
        func places(of words: [String], limit: Int = 1_000) -> [Place] {
            let ids = words.compactMap { wordIDs[$0] }
            guard !ids.isEmpty, ids.count == words.count,
                let rarest = ids.indices.min(by: { occurrences[ids[$0]].count < occurrences[ids[$1]].count })
            else { return [] }
            var result: [Place] = []
            for place in occurrences[ids[rarest]] {
                let start = place.position - rarest
                let line = lines[place.line].ids
                guard start >= 0, start + ids.count <= line.count,
                    ids.indices.allSatisfy({ line[start + $0] == ids[$0] })
                else { continue }
                result.append(Place(line: place.line, position: start))
                if result.count == limit { break }
            }
            return result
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
            let line = lines[line]
            let ranges = line.folded.ranges
            let start = word > 0 && word <= ranges.count ? ranges[word - 1].upperBound : line.text.startIndex
            let end = word < ranges.count ? ranges[word].lowerBound : line.text.endIndex
            return start < end ? String(line.text.unicodeScalars[start..<end]) : ""
        }

        func isSentenceEnd(line: Int, before word: Int) -> Bool {
            gap(line: line, before: word).contains { ".;!?…\n".contains($0) }
        }
    }

    /// Looks for full names said as one name, in any grammatical case.
    private struct SpokenNames {
        private let byInitial: [Character: [String]]
        private let wordIDs: [String: Int]
        private let occurrences: [[Place]]
        private let lines: [Material.Line]
        private let labels: [[String]]

        init(wordIDs: [String: Int], occurrences: [[Place]], lines: [Material.Line], labels: [[String]]) {
            self.wordIDs = wordIDs
            self.occurrences = occurrences
            self.lines = lines
            self.labels = labels
            byInitial = Dictionary(grouping: wordIDs.keys) { $0.first ?? " " }
        }

        /// "Anna Kowalska" was said ("Annie Kowalskiej", "Kowalska Anna"), or is a speaker's label.
        func contains(_ name: [String]) -> Bool {
            [name, Array(name.reversed())].contains { order in
                if labels.contains(where: { ActionText.fullName($0.joined(separator: " ")) == order }) { return true }
                let forms = order.map { part in
                    Set((part.first.flatMap { byInitial[$0] } ?? []).filter { ActionText.isForm($0, of: part) })
                }
                return (forms.first ?? []).contains { first in
                    guard let id = wordIDs[first] else { return false }
                    return occurrences[id].contains { place in
                        let words = lines[place.line].folded.tokens
                        guard place.position + forms.count <= words.count else { return false }
                        return forms.indices.allSatisfy { forms[$0].contains(words[place.position + $0]) }
                    }
                }
            }
        }
    }
}
