import Foundation
import LintelKit
import LintelSpeech

/// The detection of a meeting's actions without the model: what the writer is asked, and what its answer becomes (spec
/// `2026-12-09-post-meeting-actions`, step 1.5). `ActionsPrompt` → the writer, outside → `ActionsParser` →
/// `ActionsAdapter` → `ActionGuard` → `ActionMerger` → the records of `MeetingsStore.finishDetection`.
///
/// Pure: no store, clock, process, network or log, so a failure or a count can carry nothing of the meeting. It is not
/// bound to an actor, and checking a long meeting takes a while, so it never belongs on the main one.
///
/// **Another person's promise** stays only as their own task in a tracker the prompt listed (`ActionsPrompt.trackers`,
/// the one list); everything else they promised is dropped, whatever the model made of it.
struct ActionsPipeline: Sendable {
    struct Material: Sendable {
        var document: MeetingDocument
        /// "Your name" of the Meetings settings.
        var selfName: String?
        /// `ActionTarget.promptTarget` of every `connectors.targets()`.
        var targets: [ActionPromptTarget]
        /// The zone whose days and hours the meeting speaks in.
        var timeZone: TimeZone
        /// The guests of the meeting's invite (`MeetingInviteReader`, step 2.6), the user not among them.
        var guests: [ActionGuard.Guest] = []
        /// Whether this writer's name for who does a task stands when the quote says it (`ActionGuard.Meeting`).
        var trustsNameInQuote = false
    }

    /// What the writer answered to one request.
    struct Answer: Sendable {
        var text: String
        /// `GenerationResult.stoppedByTokenLimit`.
        var stoppedByTokenLimit = false
    }

    struct Outcome: Equatable, Sendable {
        var actions: [DetectedAction]
        /// What a card that is `needsYou` asks, by its place in `actions`, when the guard can say it. The card stores it
        /// as `ActionFlags.withdrawalReported`.
        var questions: [Int: ActionGuard.Question] = [:]
        /// An answer was cut by the token limit, so actions (or the words that took one back) may be missing.
        var isPartial = false
        var counts = Counts()
        /// The meeting as the judge of the second question sees it; `nil` when no withdrawal was reported.
        var withdrawalMeeting: ActionWithdrawalCheck.Meeting?
        /// The second question about the withdrawals, when a card asks because of one and an answer could change that.
        var second: SecondQuestion?
    }

    /// What is asked after the first answer, and the cards it can make stop asking (`ActionWithdrawalCheck`).
    struct SecondQuestion: Equatable, Sendable {
        var meeting: ActionWithdrawalCheck.Meeting
        /// The request about each withdrawal, by its place in `meeting.withdrawals`.
        var messages: [Int: [ChatMessage]]
        /// By the place of a card in `meeting.cards`: its place in `Outcome.actions`, and the card without the
        /// withdrawal's question.
        var cards: [(place: Int, freed: DetectedAction)]

        static func == (first: Self, second: Self) -> Bool {
            first.meeting == second.meeting && first.messages == second.messages
                && first.cards.map(\.place) == second.cards.map(\.place)
                && first.cards.map(\.freed) == second.cards.map(\.freed)
        }
    }

    /// Numbers only, so they can be logged.
    struct Counts: Equatable, Sendable {
        /// Actions whose shape the parser refused.
        var unreadActions = 0
        /// Actions past the cap of one answer.
        var cutActions = 0
        var withdrawals = 0
        /// Withdrawals the parser or the guard did not believe.
        var refusedWithdrawals = 0
        var report = ActionGuard.Report()
        /// Other people's promises that are no task of theirs in a listed tracker.
        var othersDropped = 0
        /// Mentions that became part of another card.
        var merged = 0
        /// Mentions a withdrawal took back.
        var takenBack = 0
        /// Withdrawals the guard believed and that took nothing back (`ActionMerger.Outcome`).
        var idleWithdrawals = 0
        /// Actions without an app or of a kind no card has; the parser lets none through.
        var withoutCard = 0
        /// Cards whose mail or message is to carry a file.
        var attachments = 0
        /// Cards whose text says a file is attached, and cards whose text says an action is done (`ActionTextClaim`).
        var attachmentClaims = 0
        var doneClaims = 0
    }

    private let material: Material
    private let lines: [NotesUtterance.Sourced]
    private let tasks: [String]
    /// The labels as the prompt writes them, so the model's copies compare equal.
    private let labels: [Int64: String]
    private let userLabel: String

    init(_ material: Material) {
        self.material = material
        lines = NotesUtterance.sourced(from: material.document, selfName: material.selfName).map { line in
            var line = line
            line.utterance.speaker = ActionsPrompt.speakerLabel(line.utterance.speaker)
            line.utterance.text = ActionsPrompt.withoutTasksTags(line.utterance.text)
            return line
        }
        tasks = ActionTaskLines.offered(
            in: material.document.notesMarkdown, writtenByProvider: material.document.notesProvider != nil)
        let labels = NotesUtterance.speakerNames(in: material.document, selfName: material.selfName)
            .mapValues(ActionsPrompt.speakerLabel)
        self.labels = labels
        let own = material.document.speakers.first(where: \.isSelf).flatMap { labels[$0.id] }
        let name = Self.spoken(own ?? ActionsPrompt.speakerLabel(material.selfName ?? ""), in: lines)
        userLabel = name.isEmpty ? SpeakerLabels.me : name
    }

    /// The words of the user's name that the transcript holds, in any grammatical case; the whole label when a line is
    /// the user's. The rest would tell the writer nothing about this meeting and is not on the list of what is sent, so
    /// it stays on this Mac. In the words said only one written like a name counts, and not "Ale", which begins many
    /// sentences and is a form of "Ala" (as in `ActionGuard.mentions`).
    private static func spoken(_ name: String, in lines: [NotesUtterance.Sourced]) -> String {
        if lines.contains(where: { $0.utterance.speaker == name }) { return name }
        let heard = Set(
            lines.flatMap { line in
                let named = line.utterance.text.split { !$0.isLetter }.map(String.init)
                    .filter(ActionNames.isCapitalised).flatMap(ActionText.tokens).filter { $0 != "ale" }
                return ActionText.tokens(line.utterance.speaker) + named
            })
        return name.split(separator: " ").filter { word in
            let parts = ActionText.tokens(String(word))
            return !parts.isEmpty && parts.allSatisfy { part in heard.contains { ActionText.isForm($0, of: part) } }
        }.joined(separator: " ")
    }

    /// Nothing was said, or no connected app takes an action: there is nothing to ask the writer.
    var isEmpty: Bool { lines.isEmpty || ActionsPrompt.targetList(material.targets).isEmpty }

    /// How many lines the transcript has (`messages(lines:)`).
    var lineCount: Int { lines.count }

    /// The lines of the request without their times, as the second question numbers them (`ActionWithdrawalPrompt`).
    var spokenLines: [String] { lines.map { "\($0.utterance.speaker): \($0.utterance.text)" } }

    // MARK: The request

    /// The request for the whole meeting, or for a part of its lines. **The local context variant of the spec
    /// ("Local context", windows of 8192 tokens against one request of 16384) is chosen here, by the caller:** one call
    /// without `lines`, or one per window. `detect` takes the answers of all of them either way, and every answer is
    /// checked against the whole transcript.
    func messages(lines range: Range<Int>? = nil) -> [ChatMessage] {
        let shown = range.map { lines[$0.clamped(to: lines.indices)] } ?? lines[...]
        return ActionsPrompt.messages(
            ActionsPrompt.Meeting(
                startedAt: material.document.startedAt, timeZone: material.timeZone, speakerLabel: userLabel,
                language: NotesLanguage.dominant(in: lines.map(\.utterance.text).joined(separator: " ")),
                tasks: tasks, targets: material.targets, utterances: shown.map(\.utterance)))
    }

    // MARK: The answer

    /// The cards of the meeting, from the answer to every request, in the order of the requests. One unusable answer
    /// fails the whole: a part of the meeting nobody looked at would look like one without actions.
    func detect(_ answers: [Answer]) throws(ActionsParser.Failure) -> Outcome {
        var outcome = Outcome(actions: [])
        var proposals: [ActionsParser.Proposal] = []
        var reported: [ActionsParser.Report] = []
        var isListComplete = true
        let names = Set(labels.values).union(material.guests.map(\.name))
        for answer in answers {
            let parsed = try ActionsParser.parse(
                answer.text, targets: material.targets, stoppedByTokenLimit: answer.stoppedByTokenLimit, names: names)
            proposals += parsed.proposals
            reported += parsed.reports
            outcome.counts.unreadActions += parsed.rejected
            outcome.counts.cutActions += parsed.cut
            outcome.counts.withdrawals += parsed.withdrawals.count + parsed.rejectedWithdrawals
            if parsed.answerWasCut { outcome.isPartial = true }
            if parsed.answerWasCut || answer.stoppedByTokenLimit || parsed.rejectedWithdrawals > 0
                || parsed.reports.contains(where: { $0.quote == nil })
            {
                isListComplete = false
            }
        }

        var checker = ActionGuard(meeting: guardMeeting)
        // Nobody a reported withdrawal names is suggested: whether it holds is what the card asks.
        checker.withdrawnWords = reported.compactMap(\.quote).map(ActionText.tokens)
        let adapter = ActionsAdapter(
            userLabel: userLabel,
            otherLabels: material.document.speakers.filter { !$0.isSelf }.compactMap { labels[$0.id] },
            guests: material.guests.map(\.name), tasks: tasks)
        let withdrawals = reported.compactMap(\.withdrawal).compactMap {
            checker.withdrawal(kind: $0.kind, title: $0.title, quote: $0.quote, people: $0.to)
        }
        let people = Set(names.flatMap { ActionText.titleKeyWords($0) })
        let traces = reported.map { report in
            let words = ([report.quote ?? ""] + report.promise + report.titles.sorted())
                .reduce(into: Set<String>()) { $0.formUnion(ActionAssignment.subjectWords($1, names: people)) }
            let titleWords = report.titles.reduce(into: Set<String>()) {
                $0.formUnion(ActionAssignment.titleSubjects($1, names: people))
            }
            // Both titles: the guard goes by the cut one, and that can be the whole title of another card.
            let titled = report.withdrawal.map {
                [ActionMerger.Reported($0.kind, $0.title), ActionMerger.Reported($0.kind, given: $0.givenTitle)]
            }
            return ActionMerger.Trace(
                reach: checker.reach(quote: report.quote, promise: report.promise), titles: report.titles,
                subjects: words, titleSubjects: titleWords, names: people,
                isVague: ActionAssignment.subjectWords(report.quote ?? "", names: people).isEmpty,
                reported: titled ?? [])
        }
        let proposed = proposals.map(adapter.proposal)
        var checked = checker.check(proposed, withdrawing: withdrawals)
        Self.markUnreadable(in: &checked.kept, from: proposed, findings: checked.findings)
        let passed = zip(proposed, checked.findings).filter { !$1.contains(where: \.dropsTheAction) }.map(\.0)
        let mentions: [Mention] = Array(zip(passed, checked.kept))
        confirmFileNames(in: &checked.kept)
        let trackers = Set(ActionsPrompt.trackers(material.targets))
        let kept = checked.kept.filter { Self.isAllowed($0, trackers: trackers) }
        let merged = ActionMerger.outcome(of: kept, withdrawing: withdrawals, traces: traces)

        var shown: [(action: ActionGuard.Guarded, facts: ActionMerger.Facts, place: Int)] = []
        let quoted = quotedPeople(proposals: proposals, reports: reported)
        var quotes: [Int: [String]] = [:]
        for (joined, facts) in zip(merged.actions, merged.facts) {
            var action = checker.withoutDisputedDays(joined)
            var outside = leftOut(of: joined, facts: facts, mentions: mentions)
            // Under the question whether these are two things everybody is named once: whom it names is not said to be
            // left out too, and a card that leaves out nobody else asks that question alone.
            if let warned = mergedPeople(of: action) {
                outside = outside?.filter { !Self.isNamed($0, among: warned) }
                if outside?.isEmpty == true { outside = nil }
                if action.takenOffNames.isEmpty, leavesOutOnly(warned, joined, facts: facts, mentions: mentions) {
                    action.proposal.hasUnconfirmedPerson = false
                    // A question about a withdrawal marked the field for itself.
                    if action.proposal.question == nil {
                        action.proposal.unreadable.remove(ActionGuard.peopleField(of: action.proposal.kind))
                    }
                }
            }
            guard var record = record(action) else { continue }
            // They compare titles, so they read the card as it was joined, before a disputed day left its texts.
            record.content.flags.said = said(about: joined, reports: reported, traces: traces, checker: checker)
            record.content.flags.leftOut = outside
            record.content.flags.spokenDay = spokenDay(of: joined, facts: facts, mentions: mentions, checker: checker)
            // Every quote the card was made of, and the words it shows as what took the promise back or set a condition.
            let own = Self.mentions(of: joined, facts: facts, in: mentions).map(\.kept.proposal.quote)
            quotes[outcome.actions.count] = own + [action.proposal.quote]
            let said = record.content.flags.said.map { [$0.words] } ?? []
            quoted.ask(about: own + [action.proposal.quote] + said, on: &record.content)
            shown.append((action, facts, outcome.actions.count))
            outcome.questions[outcome.actions.count] = action.proposal.question
            let claims = ActionCardContent.claims(of: action.proposal)
            if record.content.flags.needsFile { outcome.counts.attachments += 1 }
            if claims.contains(.attachment) { outcome.counts.attachmentClaims += 1 }
            if claims.contains(.done) { outcome.counts.doneClaims += 1 }
            outcome.actions.append(record)
        }
        outcome.counts.report = checked.report
        outcome.counts.othersDropped = checked.kept.count - kept.count
        outcome.counts.refusedWithdrawals = outcome.counts.withdrawals - withdrawals.count
        outcome.counts.merged = merged.joined
        outcome.counts.takenBack = merged.takenBack
        outcome.counts.idleWithdrawals = merged.idleWithdrawals
        outcome.counts.withoutCard = merged.actions.count - outcome.actions.count
        if !reported.isEmpty {
            // In the order of their quotes: the order of `K1`, `K2`, …
            let ordered = shown.sorted {
                ($0.action.utterance, $0.action.position) < ($1.action.utterance, $1.action.position)
            }
            let meeting = withdrawalMeeting(
                of: reported, cards: ordered, checker: checker, names: people, isListComplete: isListComplete)
            outcome.withdrawalMeeting = meeting
            outcome.second = secondQuestion(about: meeting, cards: ordered)
            // A card the second answer frees shows no such words.
            if var second = outcome.second {
                for index in second.cards.indices {
                    let place = second.cards[index].place
                    second.cards[index].freed.content.flags.leftOut = outcome.actions[place].content.flags.leftOut
                    quoted.ask(about: quotes[place] ?? [], on: &second.cards[index].freed.content)
                }
                outcome.second = second
            }
        }
        return outcome
    }

    /// Whom a card's quotes may mean: the people of the meeting and everybody the writer named as one.
    private func quotedPeople(
        proposals: [ActionsParser.Proposal], reports: [ActionsParser.Report]
    ) -> ActionQuotedPeople {
        let speakers = material.document.speakers
        let named = proposals.flatMap { $0.to + $0.participants + ($0.assignee.map { [$0] } ?? []) }
        let spoken = lines.map(\.utterance.text).joined(separator: " ")
        return ActionQuotedPeople(
            speakers: speakers.filter { !$0.isSelf }.map(\.label),
            guests: material.guests.map(\.name), written: named + reports.compactMap(\.withdrawal).flatMap(\.to),
            user: speakers.filter(\.isSelf).map(\.label) + [userLabel, material.selfName ?? ""],
            isEnglish: NotesLanguage.dominant(in: spoken) == .english)
    }

    // MARK: The second question (LIN-54)

    /// What `ActionWithdrawalCheck` judges for these answers, as a detection builds it, without any request: the way in
    /// for a measurement on saved answers. `nil` when no withdrawal was reported.
    func withdrawalMeeting(_ answers: [Answer]) throws(ActionsParser.Failure) -> ActionWithdrawalCheck.Meeting? {
        try detect(answers).withdrawalMeeting
    }

    private typealias Shown = (action: ActionGuard.Guarded, facts: ActionMerger.Facts, place: Int)

    /// The one place that puts the judge's meeting together from the answer and the transcript. `cards`: in the order
    /// of their numbers.
    private func withdrawalMeeting(
        of reports: [ActionsParser.Report], cards: [Shown], checker: ActionGuard, names: Set<String>,
        isListComplete: Bool
    ) -> ActionWithdrawalCheck.Meeting {
        let voices = lines.indices.map { checker.certainVoice(ofLine: $0 + 1) }
        return ActionWithdrawalCheck.Meeting(
            lines: zip(voices, lines).map { .init(speaker: $0, text: $1.utterance.text) },
            withdrawals: reports.map { report in
                let promised = report.promise.map { checker.lines(saying: $0) }
                return .init(
                    lines: report.quote.map { checker.lines(saying: $0) } ?? [], quote: report.quote ?? "",
                    promise: report.promise,
                    // All of them or none: the one nobody can find may be anybody's.
                    promised: promised.contains([]) ? [] : Set(promised.joined()), titles: report.titles)
            },
            cards: cards.map { card in
                .init(
                    lines: card.facts.lines, people: Self.people(of: card.action, lines: card.facts.lines, voices),
                    titles: card.facts.titles, tookSomebodyOff: card.facts.tookSomebodyOff,
                    leftSomethingOut: card.facts.leftSomethingOut,
                    // A conditional card asks whatever the answer (`ActionCardContent`): no question for it alone.
                    asks: card.action.proposal.question == .withdrawalReported && !card.action.isConditional
                        && !card.action.isUnsettled)
            },
            names: names, isListComplete: isListComplete)
    }

    /// `nil` when no answer could take a question off a card.
    private func secondQuestion(about meeting: ActionWithdrawalCheck.Meeting, cards: [Shown]) -> SecondQuestion? {
        let asked = ActionWithdrawalCheck.questions(meeting)
        guard !asked.isEmpty else { return nil }
        let listed = cards.map { card in
            ActionWithdrawalPrompt.Card(
                kind: card.action.proposal.kind.rawValue, title: card.action.shownTitle, line: card.action.utterance,
                quote: card.action.proposal.quote)
        }
        var messages: [Int: [ChatMessage]] = [:]
        for index in asked {
            let withdrawal = meeting.withdrawals[index]
            messages[index] = ActionWithdrawalPrompt.messages(
                lines: spokenLines, taken: (withdrawal.lines, withdrawal.quote), cards: listed)
        }
        let freed = cards.compactMap { card -> (place: Int, freed: DetectedAction)? in
            var action = card.action
            action.proposal.question = nil
            if card.facts.openedPeople {
                action.proposal.unreadable.remove(ActionGuard.peopleField(of: action.proposal.kind))
            }
            action.asksBesides = false
            return record(action).map { (card.place, $0) }
        }
        guard freed.count == cards.count else { return nil }
        return SecondQuestion(meeting: meeting, messages: messages, cards: freed)
    }

    /// The voices that said a card's quotes or are to do it; `nil` when one is not certain.
    private static func people(
        of action: ActionGuard.Guarded, lines: Set<Int>, _ voices: [String?]
    ) -> Set<String>? {
        guard action.speaker.role != .unsure else { return nil }
        var people: Set<String> = []
        for line in lines {
            guard voices.indices.contains(line - 1), let voice = voices[line - 1] else { return nil }
            people.insert(voice)
        }
        if action.proposal.kind == .task, let assignee = action.proposal.assignee {
            guard let voice = assignee.speakerID else { return nil }
            people.insert(voice)
        }
        return people
    }

    /// What the user promised, or somebody who may be the user: in a room nobody is marked, so nothing is dropped. Of
    /// another person only what they said they will do themselves, as a task in a tracker.
    private static func isAllowed(_ action: ActionGuard.Guarded, trackers: Set<ConnectorID>) -> Bool {
        guard action.speaker.role == .other else { return true }
        guard action.proposal.kind == .task, let target = action.proposal.target, trackers.contains(target) else {
            return false
        }
        return action.proposal.assignee.map { $0.speakerID != nil && $0.speakerID == action.ownerID } ?? true
    }

    /// The guard passes on the people it could confirm. That somebody else, or a title, was given and could not be read
    /// stays with the proposal, so that the card asks (`ActionCardContent`). `findings`: one list per proposal, in their order.
    private static func markUnreadable(
        in kept: inout [ActionGuard.Guarded], from proposed: [ActionGuard.Proposal], findings: [[ActionGuard.Finding]]
    ) {
        let passed = zip(proposed, findings).filter { !$1.contains(where: \.dropsTheAction) }.map(\.0)
        for (index, proposal) in zip(kept.indices, passed) {
            kept[index].proposal.unreadable.formUnion(proposal.unreadable.intersection([.title, .to, .participants]))
        }
    }

    /// A file's name is shown only as words of the sentence its promise was quoted from; otherwise the card says a
    /// file is needed and names none. Before the merge, because each mention has its own sentence.
    private func confirmFileNames(in kept: inout [ActionGuard.Guarded]) {
        for index in kept.indices {
            let action = kept[index]
            guard let claimed = action.proposal.attachment?.name else { continue }
            let name =
                lines.indices.contains(action.utterance - 1)
                ? ActionAttachment.confirmed(
                    claimed, line: lines[action.utterance - 1].utterance.text, position: action.position,
                    length: action.length)
                : nil
            kept[index].proposal.attachment?.name = name
        }
    }

    // MARK: The meeting for the guard

    private var guardMeeting: ActionGuard.Meeting {
        ActionGuard.Meeting(
            date: ActionDay.day(of: material.document.startedAt, timeZone: material.timeZone),
            speakerMode: material.document.speakerMode,
            speakers: material.document.speakers.map {
                ActionGuard.Speaker(
                    id: String($0.id), label: labels[$0.id] ?? "", isSelf: $0.isSelf, channel: $0.channel)
            },
            utterances: lines.enumerated().map { index, line in
                ActionGuard.Utterance(
                    id: index + 1, speakerID: Self.common(line.parts.map(\.speakerID)).map { String($0) },
                    speaker: line.utterance.speaker, text: line.utterance.text,
                    channel: Self.common(line.parts.map(\.channel)))
            },
            inviteGuests: material.guests, trustsNameInQuote: material.trustsNameInQuote)
    }

    /// The one value all parts of a line have. Two speakers with one name can share a line; then it is nobody's.
    private static func common<Value: Hashable>(_ values: [Value?]) -> Value? {
        let distinct = Set(values)
        return distinct.count == 1 ? distinct.first ?? nil : nil
    }

    // MARK: Records

    private func record(_ action: ActionGuard.Guarded) -> DetectedAction? {
        guard var content = ActionCardContent.content(of: action, timeZone: material.timeZone) else { return nil }
        content.flags.mergedPeople = mergedPeople(of: action)
        return DetectedAction(
            content: content,
            evidence: ActionEvidence(
                quote: action.proposal.quote, segmentID: segment(of: action),
                // Only a speaker who is certain: the row's name would answer "Who will do it?" by itself.
                speakerID: action.speaker.role == .unsure ? nil : action.ownerID.flatMap { Int64($0) },
                speakerName: action.speaker.name,
                speakerRole: action.speaker.role),
            taskRef: action.proposal.task.flatMap { ActionTaskLines.reference(to: $0, in: tasks) })
    }

    // MARK: Whom the card leaves out

    /// A proposal the guard kept, as it went in and as it came out.
    private typealias Mention = (given: ActionGuard.Proposal, kept: ActionGuard.Guarded)

    /// The mentions that were joined into a card.
    private static func mentions(
        of action: ActionGuard.Guarded, facts: ActionMerger.Facts, in mentions: [Mention]
    ) -> [Mention] {
        mentions.filter { mention in
            mention.kept.proposal.kind == action.proposal.kind
                && (facts.lines.contains(mention.kept.utterance) || mention.kept.utterance == action.utterance)
                && !facts.titles.isDisjoint(
                    with: [mention.kept.givenTitle, mention.kept.shownTitle].map { ActionText.title($0) })
        }
    }

    /// The day a mail's card names beside the mail, which has no field for one: the day the card carries, borne out the
    /// way a task's due day is. Every mention of this card that says anything about a day is checked as a task; one
    /// doubt or another day among them, a condition or a question about the promise, and the card says none.
    private func spokenDay(
        of action: ActionGuard.Guarded, facts: ActionMerger.Facts, mentions: [Mention], checker: ActionGuard
    ) -> ActionFlags.SpokenDay? {
        guard action.proposal.kind == .mail, !action.isConditional, action.proposal.question == nil,
            let day = action.proposal.date
        else { return nil }
        let dated = Self.mentions(of: action, facts: facts, in: mentions).map(\.given).filter {
            $0.date != nil || $0.unreadable.contains(.date) || $0.datePhrase?.isEmpty == false
        }
        let isBorneOut = dated.allSatisfy { mention in
            var task = mention
            task.kind = .task
            guard let checked = checker.checkAction(task).guarded?.proposal else { return false }
            return checked.date == day && !checked.isDateSuggested && !checked.isDateUnconfirmed
                && !checked.isDateFromAnotherSentence && !checked.unreadable.contains(.date)
        }
        guard !dated.isEmpty, isBorneOut else { return nil }
        return .init(year: day.year, month: day.month, day: day.day)
    }

    /// The people the writer named for this card who are not on it, by the words of their names the meeting has: a
    /// word the transcript writes with a capital, or a word of a speaker's or a guest's name. A word only the writer
    /// wrote is not shown, so a person of whom nothing was said stays without a name. The card's mentions are those
    /// of its kind on one of its lines under one of its titles.
    private func leftOut(
        of action: ActionGuard.Guarded, facts: ActionMerger.Facts, mentions: [Mention]
    ) -> [String]? {
        guard action.proposal.hasUnconfirmedPerson else { return nil }
        let isEvent = action.proposal.kind == .event
        let given = Self.mentions(of: action, facts: facts, in: mentions)
            .flatMap { isEvent ? $0.given.participants : $0.given.to }
        let shown = (isEvent ? action.proposal.participants : action.proposal.to)
        // Nor somebody taken off for a similar name: naming them would offer them.
        let onCard =
            (shown + ActionCardContent.suggestedPeople(of: action.proposal)).map { ActionText.fullName($0.name) }
            + action.takenOffNames
        let heard = namesHeard()
        var names: [String] = []
        for person in given {
            let name = Self.words(of: person.name, among: heard)
            let folded = ActionText.fullName(name)
            let lists = action.spoken?.lists ?? []
            guard !name.isEmpty, !onCard.contains(where: { ActionNames.areSame($0, folded, apart: lists) }),
                !onCard.contains(where: { ActionSiblingNames.isCall(folded, of: $0) }),
                !names.contains(name)
            else { continue }
            names.append(name)
        }
        return names.isEmpty ? nil : names
    }

    private static func isNamed(_ name: String, among names: [String]) -> Bool {
        names.contains { ActionNames.areSame(ActionText.fullName($0), ActionText.fullName(name)) }
    }

    /// The card leaves somebody out, and `warned` names everybody it leaves out: no name that cannot be shown and no
    /// list that cannot be read is among them.
    private func leavesOutOnly(
        _ warned: [String], _ action: ActionGuard.Guarded, facts: ActionMerger.Facts, mentions: [Mention]
    ) -> Bool {
        let heard = namesHeard(capitalised: false)
        let isEvent = action.proposal.kind == .event
        let field = ActionGuard.peopleField(of: action.proposal.kind)
        let own = Self.mentions(of: action, facts: facts, in: mentions)
        guard !own.contains(where: { $0.given.unreadable.contains(field) }) else { return false }
        let shown = isEvent ? action.proposal.participants : action.proposal.to
        let onCard = shown.map { ActionText.fullName($0.name) }
        let lists = action.spoken?.lists ?? []
        var isAnybodyOut = false
        for person in own.flatMap({ isEvent ? $0.given.participants : $0.given.to }) {
            let name = Self.words(of: person.name, among: heard)
            let folded = ActionText.fullName(name)
            if !folded.isEmpty, onCard.contains(where: { ActionNames.areSame($0, folded, apart: lists) }) { continue }
            guard !folded.isEmpty, Self.isNamed(name, among: warned) else { return false }
            isAnybodyOut = true
        }
        return isAnybodyOut
    }

    /// `capitalised`: only the words the transcript writes with a capital, besides the speakers' and guests' names.
    private func namesHeard(capitalised: Bool = true) -> Set<String> {
        let spoken = lines.flatMap { line in
            line.utterance.text.split { !$0.isLetter }
                .filter { !capitalised || $0.first?.isUppercase == true }.map(String.init)
        }
        let known = material.document.speakers.map(\.label) + material.guests.map(\.name)
        return Set((spoken + known).flatMap { ActionText.fullName($0) })
    }

    /// The words of a name the writer gave that are among those heard.
    private static func words(of name: String, among heard: Set<String>) -> String {
        name.split { !$0.isLetter }.map(String.init)
            .filter { word in
                ActionText.fullName(word).first.map { name in heard.contains { ActionText.isForm($0, of: name) } }
                    ?? false
            }
            .joined(separator: " ")
    }

    /// Everybody the mentions of a card name when their lists differ (`Guarded.mergedPeople`). A speaker's or a guest's
    /// name stays whole; of another the words that were said, in any case, since a person Lintel did not recognise is
    /// named as they were said; a name nobody said, or with an address or a link, is not shown. Empty, not `nil`, when
    /// no name can be shown: the card asks all the same.
    private func mergedPeople(of action: ActionGuard.Guarded) -> [String]? {
        guard let everybody = action.mergedPeople else { return nil }
        let known = Set(
            (material.document.speakers.map(\.label) + material.guests.map(\.name)).map { ActionText.fullName($0) })
        let heard = namesHeard(capitalised: false)
        var names: [String] = []
        for person in everybody where !ActionContacts.isPresent(in: person.name) {
            var name =
                known.contains(ActionText.fullName(person.name))
                ? ActionGuard.cleanName(person.name) : Self.words(of: person.name, among: heard)
            // Of two alike names both are shown, also one said only in a case that lost its "e" ("Aleksandra").
            if name.isEmpty, let first = ActionText.fullName(person.name).first,
                everybody.contains(where: { other in
                    other.name != person.name
                        && ActionText.fullName(other.name).first.map { ActionSiblingNames.isOneFamily($0, first) }
                            ?? false
                }),
                heard.contains(where: { ActionSiblingNames.bases($0).contains(first) })
            {
                name = ActionGuard.cleanName(person.name)
            }
            if name.isEmpty, let first = ActionText.fullName(person.name).first {
                name = action.mergedSaid[first] ?? ""
            }
            if !name.isEmpty, !names.contains(name) { names.append(name) }
        }
        return names
    }

    // MARK: The words a card's question is about

    /// What took the card's promise back, or its condition, with the line it was said on. `traces` are one to one with
    /// `reports`. A withdrawal is named only when it is clearly this card's: the only one whose titles name it, or the
    /// only one of the meeting; it has to stand in the transcript, at the promise or after it.
    private func said(
        about action: ActionGuard.Guarded, reports: [ActionsParser.Report], traces: [ActionMerger.Trace],
        checker: ActionGuard
    ) -> ActionFlags.Said? {
        if action.proposal.question == .withdrawalReported {
            let found = zip(reports, traces).compactMap { report, trace in
                trace.reach.withdrawal.first { $0 >= action.utterance }.flatMap { line in
                    report.quote.map { (line: line, quote: $0, titles: report.titles) }
                }
            }
            let titles: Set = [ActionText.title(action.givenTitle), ActionText.title(action.shownTitle)]
            let named = found.filter { !$0.titles.isDisjoint(with: titles) }
            // The one withdrawal of the meeting is not taken for a card that asks for another reason as well.
            let lone = reports.count == 1 && !action.isUnsettled ? found.first : nil
            guard let only = named.count == 1 ? named.first : lone else { return nil }
            return said(words(only.quote, ofLine: only.line), line: only.line, checker: checker)
        }
        guard action.isConditional, let condition = action.proposal.condition else { return nil }
        // The quote's own line where the condition is there too; said elsewhere, only one place is a proof.
        let places = checker.lines(saying: condition)
        let line = places.contains(action.utterance) ? action.utterance : places.count == 1 ? places.first : nil
        return line.flatMap { said(condition, line: $0, checker: checker) }
    }

    private func said(_ words: String, line: Int, checker: ActionGuard) -> ActionFlags.Said? {
        guard !words.isEmpty, lines.indices.contains(line - 1) else { return nil }
        return ActionFlags.Said(
            words: words, startMs: lines[line - 1].utterance.startMs,
            speakerID: checker.certainVoice(ofLine: line).flatMap { Int64($0) })
    }

    /// The words as the transcript has them, not as the writer copied them; the whole line where they differ.
    private func words(_ quote: String, ofLine line: Int) -> String {
        guard lines.indices.contains(line - 1) else { return "" }
        let text = ActionsPrompt.withoutTasksTags(lines[line - 1].utterance.text)
        if let range = text.range(of: quote, options: [.caseInsensitive, .diacriticInsensitive]) {
            return String(text[range])
        }
        return text.count <= ActionGuard.Caps.condition
            ? text : String(text.prefix(ActionGuard.Caps.condition - 1)) + "…"
    }

    /// The segment the quote begins in.
    private func segment(of action: ActionGuard.Guarded) -> Int64? {
        guard lines.indices.contains(action.utterance - 1) else { return nil }
        let parts = lines[action.utterance - 1].parts
        var end = 0
        for part in parts {
            end += ActionText.tokens(ActionsPrompt.withoutTasksTags(part.text)).count
            if action.position < end { return part.segmentID }
        }
        return parts.last?.segmentID
    }
}

extension ActionsPipeline.Outcome {
    /// The cards `ActionWithdrawalCheck.cleared` names lose the withdrawal's question; nothing else changes, and no
    /// card gets one.
    mutating func takeOffQuestion(of cleared: Set<Int>) {
        guard let second else { return }
        for index in cleared where second.cards.indices.contains(index) && second.meeting.cards[index].asks {
            let card = second.cards[index]
            actions[card.place] = card.freed
            questions[card.place] = nil
        }
    }
}

extension ActionGuard.Finding {
    /// The guard keeps no action with it.
    fileprivate var dropsTheAction: Bool {
        switch self {
        case .droppedQuote, .droppedPromiser: true
        case .speakerFixed, .personRemoved, .emailRemoved, .linkRemoved, .dateFixed, .dateRemoved, .timeFixed,
            .timeRemoved, .durationRemoved, .descriptionNumber, .conditionUnquoted, .quotedTitleNumber:
            false
        }
    }
}
