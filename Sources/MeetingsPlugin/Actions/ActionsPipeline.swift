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
        tasks = ActionTaskLines.lines(in: material.document.notesMarkdown)
        let labels = NotesUtterance.speakerNames(in: material.document, selfName: material.selfName)
            .mapValues(ActionsPrompt.speakerLabel)
        self.labels = labels
        let own = material.document.speakers.first(where: \.isSelf).flatMap { labels[$0.id] }
        let name = own ?? ActionsPrompt.speakerLabel(material.selfName ?? "")
        userLabel = name.isEmpty ? SpeakerLabels.me : name
    }

    /// Nothing was said, or no connected app takes an action: there is nothing to ask the writer.
    var isEmpty: Bool { lines.isEmpty || ActionsPrompt.targetList(material.targets).isEmpty }

    /// How many lines the transcript has (`messages(lines:)`).
    var lineCount: Int { lines.count }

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
        var reported: [ActionsParser.Withdrawal] = []
        let names = Set(labels.values).union(material.guests.map(\.name))
        for answer in answers {
            let parsed = try ActionsParser.parse(
                answer.text, targets: material.targets, stoppedByTokenLimit: answer.stoppedByTokenLimit, names: names)
            proposals += parsed.proposals
            reported += parsed.withdrawals
            outcome.counts.unreadActions += parsed.rejected
            outcome.counts.cutActions += parsed.cut
            outcome.counts.withdrawals += parsed.withdrawals.count + parsed.rejectedWithdrawals
            if parsed.answerWasCut { outcome.isPartial = true }
        }

        let checker = ActionGuard(meeting: guardMeeting)
        let adapter = ActionsAdapter(
            userLabel: userLabel,
            otherLabels: material.document.speakers.filter { !$0.isSelf }.compactMap { labels[$0.id] },
            guests: material.guests.map(\.name), tasks: tasks)
        let withdrawals = reported.compactMap {
            checker.withdrawal(kind: $0.kind, title: $0.title, quote: $0.quote, people: $0.to)
        }
        let proposed = proposals.map(adapter.proposal)
        var checked = checker.check(proposed, withdrawing: withdrawals)
        Self.markUnreadable(in: &checked.kept, from: proposed, findings: checked.findings)
        confirmFileNames(in: &checked.kept)
        let trackers = Set(ActionsPrompt.trackers(material.targets))
        let kept = checked.kept.filter { Self.isAllowed($0, trackers: trackers) }
        // Both titles: the guard goes by the cut one, and that can be the whole title of another card.
        let titles = reported.flatMap {
            [ActionMerger.Reported($0.kind, $0.title), ActionMerger.Reported($0.kind, given: $0.givenTitle)]
        }
        let merged = ActionMerger.outcome(of: kept, withdrawing: withdrawals, reported: titles)

        for action in merged.actions {
            guard let record = record(action) else { continue }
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
        return outcome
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
            inviteGuests: material.guests)
    }

    /// The one value all parts of a line have. Two speakers with one name can share a line; then it is nobody's.
    private static func common<Value: Hashable>(_ values: [Value?]) -> Value? {
        let distinct = Set(values)
        return distinct.count == 1 ? distinct.first ?? nil : nil
    }

    // MARK: Records

    private func record(_ action: ActionGuard.Guarded) -> DetectedAction? {
        guard let content = ActionCardContent.content(of: action, timeZone: material.timeZone) else { return nil }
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

extension ActionGuard.Finding {
    /// The guard keeps no action with it.
    fileprivate var dropsTheAction: Bool {
        switch self {
        case .droppedQuote, .droppedTitleNumber, .droppedPromiser: true
        case .speakerFixed, .personRemoved, .emailRemoved, .linkRemoved, .dateFixed, .dateRemoved, .timeFixed,
            .timeRemoved, .durationRemoved, .descriptionNumber, .conditionUnquoted:
            false
        }
    }
}
