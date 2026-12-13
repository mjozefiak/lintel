import Foundation
import LintelKit

/// The field guard of post-meeting actions, in the spirit of `NotesFactGuard` and a direct port of
/// `scripts/actions-eval/guard.py` (spec `.ai/specs/2026-12-09-post-meeting-actions.md`, "Detection guard").
///
/// Every proposed action is checked against the transcript before it could reach a card:
/// - `quote` must be a verbatim part of ONE utterance (folded: case, diacritics and punctuation ignored); otherwise
///   the action is dropped. The action's speaker is then the line's speaker, never the model's claim.
/// - persons (`to`, `participants`, `assignee`) must be named in the transcript (a speaker label or a word, in any
///   grammatical case); an unsupported person is removed. An address is filled only from the meeting invite's guests
///   (D1: matched by name, a unique match only), never from anyone's words.
/// - an e-mail address is kept only when it is one of the guests' addresses; an address said in the meeting, by anyone,
///   is never put in a field. A link is kept only when it appears in the user's own line (V5).
/// - the date must follow from `date_phrase` (or, without one, from the quote's line) by `ActionDateResolver`: a date
///   no reading allows is replaced by the only reading or removed. An ambiguous phrase leaves the field empty. The
///   model's own date is never invented when it gave none.
/// - the time must be said near the quote (digits or an hour word); otherwise removed.
/// - every number in `title` and `description` must be said in the transcript; a title with an unsupported number drops
///   the action, a description with one is emptied.
/// - the speaker's role is `self`, `other` or `unsure`; an `unsure` line carries the "Who will do it?" candidates.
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
        /// 1-based line number in the transcript.
        var id: Int
        var speakerID: String?
        var speaker: String
        var text: String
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
        /// The model's `date` (event) or `due` (mail, ticket); the guard keeps, corrects or removes it.
        var date: ActionDay?
        var datePhrase: String?
        var time: String?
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
            condition: String? = nil, links: [String] = [], task: Int? = nil, sourceIndex: Int? = nil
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
            self.condition = condition
            self.links = links
            self.task = task
            self.sourceIndex = sourceIndex
        }
    }

    /// A proposal that passed: its fields, the line's speaker and role, and that line.
    struct Guarded: Sendable, Equatable {
        var proposal: Proposal
        var speaker: ActionSpeaker
        /// The quote's 1-based line.
        var utterance: Int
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
            case .timeRemoved: timeRemoved += 1
            case .descriptionNumber: descriptionNumber += 1
            case .conditionUnquoted: conditionUnquoted += 1
            }
        }
    }

    let meeting: Meeting
    private let resolver: ActionDateResolver

    init(meeting: Meeting) {
        self.meeting = meeting
        resolver = ActionDateResolver(meetingDay: meeting.date)
    }

    // MARK: Checking

    /// (kept actions, report, per-action findings in input order).
    func check(_ proposals: [Proposal]) -> (kept: [Guarded], report: Report, findings: [[Finding]]) {
        var report = Report()
        let known = transcriptTokens()
        let numbers = ActionText.spokenNumbers(meeting.utterances.map(\.text).joined(separator: " "))
        var kept: [Guarded] = []
        var perAction: [[Finding]] = []
        for proposal in proposals {
            report.proposed += 1
            let result = checkAction(proposal, knownTokens: known, numbers: numbers)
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
    func checkAction(
        _ proposal: Proposal, knownTokens: [String]? = nil, numbers: Set<Double>? = nil
    ) -> (guarded: Guarded?, findings: [Finding]) {
        let known = knownTokens ?? transcriptTokens()
        let spokenNumbers =
            numbers ?? ActionText.spokenNumbers(meeting.utterances.map(\.text).joined(separator: " "))
        var findings: [Finding] = []
        var action = proposal

        guard let utterance = locateQuote(action.quote) else {
            return (nil, [.droppedQuote])
        }
        action.sourceIndex = utterance.id
        if action.speaker.trimmingCharacters(in: .whitespaces) != utterance.speaker {
            findings.append(.speakerFixed)
            action.speaker = utterance.speaker
        }
        let speaker = speakerInfo(for: utterance)

        action.to = filterPeople(action.to, known: known, findings: &findings)
        action.participants = filterPeople(action.participants, known: known, findings: &findings)
        if let assignee = action.assignee, !assignee.name.trimmingCharacters(in: .whitespaces).isEmpty {
            if ActionText.nameSupported(assignee.name, haystack: known) {
                action.assignee = person(named: assignee.name, speakerID: assignee.speakerID)
            } else {
                findings.append(.personRemoved)
                action.assignee = nil
            }
        }
        // An action promised by another speaker is theirs: the card names who said it (spike §4.6).
        if speaker.role == .other, action.kind == .task {
            action.assignee = person(named: utterance.speaker, speakerID: utterance.speakerID)
        }

        let guestAddresses = Set(
            meeting.inviteGuests.map { $0.address.trimmingCharacters(in: .whitespaces).lowercased() }
                .filter { !$0.isEmpty })
        var keptEmails: [String] = []
        for email in action.toEmails {
            if guestAddresses.contains(email.trimmingCharacters(in: .whitespaces).lowercased()) {
                keptEmails.append(email)
            } else {
                findings.append(.emailRemoved)
            }
        }
        action.toEmails = keptEmails

        // V5: a link comes only from the user's own lines or the user typing it.
        let ownWords = selfUtterances().map(\.text).joined(separator: " ").lowercased()
        var keptLinks: [String] = []
        for link in action.links {
            if ownWords.contains(link.lowercased()) {
                keptLinks.append(link)
            } else {
                findings.append(.linkRemoved)
            }
        }
        action.links = keptLinks

        if let given = action.date {
            var readings: Set<ActionDay> = []
            let phrase = action.datePhrase?.trimmingCharacters(in: .whitespaces) ?? ""
            if !phrase.isEmpty {
                let folded = ActionText.fold(phrase)
                let whole = ActionText.fold(meeting.utterances.map(\.text).joined(separator: " "))
                if !folded.isEmpty, whole.contains(folded) {
                    readings = resolver.resolve(phrase)
                }
            }
            if readings.isEmpty { readings = resolver.resolve(utterance.text) }
            let nearby = resolver.resolve(neighbourhood(of: utterance).map(\.text).joined(separator: " . "))
            if readings.contains(given) || (readings.isEmpty && nearby.contains(given)) {
                action.date = given
            } else if readings.count == 1, let only = readings.first {
                findings.append(.dateFixed)
                action.date = only
            } else {
                findings.append(.dateRemoved)
                action.date = nil
            }
        }

        if let time = action.time?.trimmingCharacters(in: .whitespaces), !time.isEmpty {
            if !Self.timeSupported(time, texts: neighbourhood(of: utterance).map(\.text)) {
                findings.append(.timeRemoved)
                action.time = nil
            }
        }

        if ActionText.digitNumbers(action.title).contains(where: { !spokenNumbers.contains($0) }) {
            return (nil, findings + [.droppedTitleNumber])
        }
        if ActionText.digitNumbers(action.description).contains(where: { !spokenNumbers.contains($0) }) {
            findings.append(.descriptionNumber)
            action.description = ""
        }

        if let condition = action.condition?.trimmingCharacters(in: .whitespaces), !condition.isEmpty {
            let words = Set(ActionText.tokens(condition))
            let heard = Set(known)
            if !words.isEmpty, Double(words.intersection(heard).count) / Double(words.count) < 0.6 {
                findings.append(.conditionUnquoted)
            }
        }
        return (Guarded(proposal: action, speaker: speaker, utterance: utterance.id), findings)
    }

    // MARK: Quote

    /// The utterance that holds the quote, or `nil`. `...` splits a quote into parts that must appear in order.
    func locateQuote(_ quote: String?) -> Utterance? {
        guard var text = quote?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        for speaker in speakerLabels {
            let prefix = speaker + ":"
            if text.hasPrefix(prefix) {
                text = String(text.dropFirst(prefix.count))
            }
        }
        let parts = text.components(separatedBy: "...").flatMap { $0.components(separatedBy: "…") }
            .map { ActionText.fold($0) }
            .filter { !$0.isEmpty }
        if parts.isEmpty { return nil }
        for utterance in meeting.utterances {
            let body = ActionText.fold(utterance.text)
            var position = body.startIndex
            var matches = true
            for part in parts {
                guard let found = body.range(of: part, range: position..<body.endIndex) else {
                    matches = false
                    break
                }
                let beforeIsSpace =
                    found.lowerBound == body.startIndex || body[body.index(before: found.lowerBound)] == " "
                let afterIsSpace = found.upperBound == body.endIndex || body[found.upperBound] == " "
                if !beforeIsSpace || !afterIsSpace {
                    matches = false
                    break
                }
                position = found.upperBound
            }
            if matches { return utterance }
        }
        return nil
    }

    private var speakerLabels: [String] {
        var seen: [String] = []
        for utterance in meeting.utterances where !seen.contains(utterance.speaker) {
            seen.append(utterance.speaker)
        }
        return seen
    }

    // MARK: Persons and addresses

    private func filterPeople(
        _ people: [ActionPerson], known: [String], findings: inout [Finding]
    ) -> [ActionPerson] {
        var kept: [ActionPerson] = []
        for person in people {
            let name = person.name.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, ActionText.nameSupported(name, haystack: known) else {
                findings.append(.personRemoved)
                continue
            }
            kept.append(self.person(named: name, speakerID: person.speakerID))
        }
        return kept
    }

    /// The person with the address D1 allows: a guest matched by name, a unique match only, never the transcript.
    private func person(named name: String, speakerID: String?) -> ActionPerson {
        ActionPerson(name: name, address: guestAddress(named: name), speakerID: speakerID)
    }

    private func guestAddress(named name: String) -> String? {
        let matches = meeting.inviteGuests.filter { ActionText.namesMatch(name, $0.name) }
        guard matches.count == 1 else { return nil }
        let address = matches[0].address.trimmingCharacters(in: .whitespaces)
        return address.isEmpty ? nil : address
    }

    // MARK: Speaker role

    private func speakerInfo(for utterance: Utterance) -> ActionSpeaker {
        guard let speaker = speakerRow(for: utterance) else {
            return ActionSpeaker(name: utterance.speaker, role: .unsure, candidates: candidates(channel: nil))
        }
        if speaker.isSelf { return ActionSpeaker(name: utterance.speaker, role: .self) }
        if NotesGuard.isGenericLabel(speaker.label), channelHasManyVoices() {
            return ActionSpeaker(
                name: utterance.speaker, role: .unsure, candidates: candidates(channel: speaker.channel))
        }
        return ActionSpeaker(name: utterance.speaker, role: .other)
    }

    private func speakerRow(for utterance: Utterance) -> Speaker? {
        if let id = utterance.speakerID, let row = meeting.speakers.first(where: { $0.id == id }) { return row }
        return meeting.speakers.first { $0.label == utterance.speaker }
    }

    /// A generic label names no one, and on a channel that carries several voices it cannot say which one spoke. In
    /// `channels` mode a track is not a person: the microphone may be the whole room and the system track is everyone.
    private func channelHasManyVoices() -> Bool {
        meeting.speakerMode == .channels
    }

    /// "Who will do it?": the user and at most two named speakers of that channel.
    private func candidates(channel: AudioChannel?) -> [ActionSpeaker.Candidate] {
        var result: [ActionSpeaker.Candidate] = []
        if let user = meeting.speakers.first(where: \.isSelf) {
            result.append(ActionSpeaker.Candidate(id: user.id, name: user.label, isSelf: true))
        }
        var named = 0
        for speaker in meeting.speakers where !speaker.isSelf {
            if let channel, speaker.channel != channel { continue }
            if NotesGuard.isGenericLabel(speaker.label) { continue }
            if named >= 2 { break }
            result.append(ActionSpeaker.Candidate(id: speaker.id, name: speaker.label))
            named += 1
        }
        return result
    }

    private func selfUtterances() -> [Utterance] {
        meeting.utterances.filter { utterance in
            if let row = speakerRow(for: utterance) { return row.isSelf }
            return false
        }
    }

    // MARK: Time

    private static let plHourStems: [Int: [String]] = [
        1: ["pierwsz"], 2: ["drug"], 3: ["trzeci"], 4: ["czwart"], 5: ["piat"], 6: ["szost"], 7: ["siodm"],
        8: ["osm"], 9: ["dziewiat"], 10: ["dziesiat"], 11: ["jedenast"], 12: ["dwunast", "poludni"],
        13: ["trzynast"], 14: ["czternast"], 15: ["pietnast"], 16: ["szesnast"], 17: ["siedemnast"],
        18: ["osiemnast"], 19: ["dziewietnast"], 20: ["dwudziest"], 21: ["dwudziest"], 22: ["dwudziest"],
        23: ["dwudziest"],
    ]
    private static let enHourStems: [Int: [String]] = [
        1: ["one"], 2: ["two"], 3: ["three"], 4: ["four"], 5: ["five"], 6: ["six"], 7: ["seven"], 8: ["eight"],
        9: ["nine"], 10: ["ten"], 11: ["eleven"], 12: ["twelve", "noon"],
    ]

    static func timeSupported(_ value: String, texts: [String]) -> Bool {
        guard let match = ActionRegex.fullMatch("(\\d{1,2}):(\\d{2})", value), match.count > 2,
            let hourText = match[1], let hour = Int(hourText), let minuteText = match[2], let minute = Int(minuteText)
        else { return false }
        let folded = " " + texts.map { ActionText.fold($0) }.joined(separator: " ") + " "
        let hours = Set([hour, hour > 12 ? hour - 12 : hour])
        if minute == 30 {
            // "wpół do trzeciej" is 2:30 (or 14:30).
            for index in hours {
                for stem in plHourStems[index + 1] ?? [] where ActionRegex.contains(" wpol do \(stem)\\w* ", in: folded)
                {
                    return true
                }
            }
        }
        var hourOK = false
        for index in hours {
            if ActionRegex.contains("(?<!\\d)0?\(index)(?:[:.]\\d{2})?(?!\\d)", in: folded) { hourOK = true }
            for stem in (plHourStems[index] ?? []) + (enHourStems[index] ?? []) {
                if ActionRegex.contains(" \(stem)\\w* ", in: folded) { hourOK = true }
            }
        }
        if !hourOK { return false }
        if minute == 0 { return true }
        if minute == 30, ActionRegex.contains(" (trzydziesci|thirty|half) ", in: folded) { return true }
        let minutePattern = String(format: "(?<!\\d)%02d(?!\\d)", minute)
        return ActionRegex.contains(minutePattern, in: folded)
            || ActionText.spokenNumbers(texts.joined(separator: " ")).contains(Double(minute))
    }

    // MARK: Material

    private func transcriptTokens() -> [String] {
        var result: [String] = []
        for utterance in meeting.utterances {
            result.append(contentsOf: ActionText.tokens(utterance.text))
            result.append(contentsOf: ActionText.tokens(utterance.speaker))
        }
        return result
    }

    private func neighbourhood(of utterance: Utterance) -> [Utterance] {
        let low = max(1, utterance.id - 2)
        let high = utterance.id + 2
        return meeting.utterances.filter { low...high ~= $0.id }
    }
}
