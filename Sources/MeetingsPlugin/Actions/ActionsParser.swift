import Foundation
import LintelCore
import LintelKit

/// Reads what the model answered for actions detection (spec `2026-12-09-post-meeting-actions`, step 1.4). Pure and
/// strict about the format, tolerant about the wrapping (reasoning blocks, code fences, a sentence around the JSON,
/// see `ActionsAnswer`):
///
/// - the answer is one JSON object `{"actions": [...]}`; anything else is the typed failure `.malformed`;
/// - of an answer the token limit cut, the actions that are complete are read and the result says it was cut
///   (`Parsed.answerWasCut`, `ActionsAnswer.completeActions`); the unfinished one is left out whole;
/// - `"withdrawals"` lists the promises that were taken back. It may be missing, and a wrong entry costs only itself:
///   the actions are read without it. The parser believes none of them, `ActionGuard.withdrawal` decides;
/// - an action with a type or a target the prompt did not list is rejected, and so is one without its quote or
///   speaker (a detected card always has both, `ActionItem`);
/// - every string is one line, except `text`, which keeps its line breaks with at most one empty line in a row;
/// - every string is cut to its field's cap, every list and the actions themselves to their count, so a model answer
///   can never grow a card without bound; unknown keys are ignored and a wrong-typed value leaves its field empty (of
///   a day or a time the proposal says that something was given, `unreadable`);
/// - a day written with its weekday ("2026-11-27 Friday") is read as the day;
/// - an arbitrarily large or deeply nested answer is refused before it is parsed, so it cannot spend memory or
///   overflow the stack.
///
/// It never logs or keeps anything about the meeting beyond the values it returns.
enum ActionsParser {
    /// The caps of one answer (spec, step 1.4). A field over its cap is cut at a word boundary (like the notes'
    /// guard); a list over its cap keeps the first entries; past `maxActions` the actions are counted, not read.
    struct Limits: Equatable, Sendable {
        /// Bytes of the answer read at all.
        var maxAnswerLength = 200_000
        /// Brackets and braces nested deeper than this are refused; the format needs at most four levels.
        var maxDepth = 32
        var maxActions = 40
        var maxWithdrawals = 40
        var maxQuoteLength = 500
        var maxTitleLength = 200
        var maxTextLength = 2_000
        var maxNameLength = 100
        var maxNames = 20
        var maxPhraseLength = 200
        var maxConditionLength = 300
        var maxDurationMinutes = 24 * 60
        var maxTaskNumber = ActionsPrompt.maxTasks

        init() {}
    }

    /// One action as the model proposed it. The guard and the date resolver of step 1.3 turn it into a card: the
    /// values here are still the model's words, dates included.
    struct Proposal: Equatable, Sendable {
        var kind: ActionKind
        var target: ConnectorID
        var quote: String
        var speaker: String
        /// Who committed to it, when the model said so. A claim like `speaker`; the guard holds it against the line.
        var promisedBy: String?
        var title: String
        /// The body of a mail, the description of an event or task, or the text of a message.
        var text: String?
        /// Mail recipients, or the channel or person of a message.
        var to: [String]
        var participants: [String]
        var assignee: String?
        var date: String?
        var due: String?
        var time: String?
        var durationMinutes: Int?
        var datePhrase: String?
        var timePhrase: String?
        var peoplePhrase: String?
        var condition: String?
        /// The 1-based number of the notes' task the action belongs to.
        var task: Int?
        /// `date` (a day or its phrase) and `time` (an hour or its phrase) that were given as something else than text.
        var unreadable: Set<ActionGuard.Field> = []
    }

    /// A promise the model says was taken back: the words that did it, and the kind and title of the action.
    struct Withdrawal: Equatable, Sendable {
        var kind: ActionKind
        var title: String
        var quote: String
    }

    struct Parsed: Equatable, Sendable {
        var proposals: [Proposal]
        var withdrawals: [Withdrawal] = []
        /// Actions the format refused: unknown type or target, wrong shape, no quote or no speaker.
        var rejected = 0
        /// Actions not read because `Limits.maxActions` proposals were already kept.
        var cut = 0
        /// Withdrawals the format refused, or past `Limits.maxWithdrawals`.
        var rejectedWithdrawals = 0
        /// The token limit ended the answer before its object closed, so actions may be missing.
        var answerWasCut = false
    }

    /// A closed set: the answer is unusable, not partly readable.
    enum Failure: Error, Equatable {
        case malformed
    }

    /// `stoppedByTokenLimit`: the writer's flag for this answer (`GenerationResult`). Without it an unfinished
    /// answer is `.malformed`, and so is a cut one with no complete action.
    static func parse(
        _ raw: String, targets: [ActionPromptTarget], stoppedByTokenLimit: Bool = false, limits: Limits = Limits()
    ) throws(Failure) -> Parsed {
        guard raw.utf8.count <= limits.maxAnswerLength else { throw .malformed }
        var data = ActionsAnswer.object(in: raw, maxDepth: limits.maxDepth)
        let answerWasCut = data == nil && stoppedByTokenLimit
        if answerWasCut { data = ActionsAnswer.completeActions(in: raw, maxDepth: limits.maxDepth) }
        guard let data else { throw .malformed }
        guard let root = try? ActionsValue(json: data),
            case .object(let object) = root, case .array(let actions)? = object["actions"]
        else { throw .malformed }

        let allowed = ActionsPrompt.allowedTargets(targets)
        var parsed = Parsed(proposals: [], answerWasCut: answerWasCut)
        for (index, value) in actions.enumerated() {
            guard parsed.proposals.count < limits.maxActions else {
                parsed.cut = actions.count - index
                break
            }
            if let proposal = proposal(from: value, allowed: allowed, limits: limits) {
                parsed.proposals.append(proposal)
            } else {
                parsed.rejected += 1
            }
        }
        if case .array(let withdrawals)? = object["withdrawals"] {
            for value in withdrawals {
                if parsed.withdrawals.count < limits.maxWithdrawals,
                    let withdrawal = withdrawal(from: value, limits: limits)
                {
                    parsed.withdrawals.append(withdrawal)
                } else {
                    parsed.rejectedWithdrawals += 1
                }
            }
        }
        return parsed
    }

    // MARK: One withdrawal

    private static func withdrawal(from value: ActionsValue, limits: Limits) -> Withdrawal? {
        guard case .object(let object) = value, let kind = kind(object["type"]),
            let quote = nonEmpty(object["quote"], limit: limits.maxQuoteLength),
            let title = nonEmpty(object["title"], limit: limits.maxTitleLength)
        else { return nil }
        return Withdrawal(kind: kind, title: title, quote: quote)
    }

    // MARK: One action

    private static func kind(_ value: ActionsValue?) -> ActionKind? {
        guard let text = string(value) else { return nil }
        return ActionsPrompt.offeredKinds.first { $0.rawValue == text }
    }

    private static func proposal(
        from value: ActionsValue, allowed: [ConnectorID: Set<ActionKind>], limits: Limits
    ) -> Proposal? {
        guard case .object(let object) = value, let kind = kind(object["type"]) else { return nil }
        guard let targetText = string(object["target"]), ActionsPrompt.isConnectorID(targetText) else {
            return nil
        }
        let target = ConnectorID(rawValue: targetText)
        guard allowed[target]?.contains(kind) == true else { return nil }
        guard let quote = nonEmpty(object["quote"], limit: limits.maxQuoteLength),
            let speaker = nonEmpty(object["speaker"], limit: limits.maxNameLength)
        else { return nil }

        var proposal = Proposal(
            kind: kind, target: target, quote: quote, speaker: speaker,
            promisedBy: nonEmpty(object["promised_by"], limit: limits.maxNameLength),
            title: nonEmpty(object["title"], limit: limits.maxTitleLength) ?? "",
            text: body(object["text"], limit: limits.maxTextLength), to: [], participants: [],
            assignee: nil, date: nil, due: nil, time: nil, durationMinutes: nil, datePhrase: nil,
            timePhrase: nil, peoplePhrase: nil, condition: nil, task: nil)
        switch kind {
        case .mail:
            proposal.to = names(object["to"], limit: limits.maxNames, nameLimit: limits.maxNameLength)
            proposal.due = day(object["due"], limit: limits.maxPhraseLength)
        case .event:
            proposal.participants = names(
                object["participants"], limit: limits.maxNames, nameLimit: limits.maxNameLength)
            proposal.date = day(object["date"], limit: limits.maxPhraseLength)
            proposal.time = nonEmpty(object["time"], limit: limits.maxPhraseLength)
            proposal.durationMinutes = number(object["duration_min"], in: 1...limits.maxDurationMinutes)
        case .task:
            proposal.assignee = nonEmpty(object["assignee"], limit: limits.maxNameLength)
            proposal.due = day(object["due"], limit: limits.maxPhraseLength)
        case .message:
            proposal.to = names(object["to"], limit: limits.maxNames, nameLimit: limits.maxNameLength)
        default:
            return nil
        }
        proposal.datePhrase = nonEmpty(object["date_phrase"], limit: limits.maxPhraseLength)
        proposal.timePhrase = nonEmpty(object["time_phrase"], limit: limits.maxPhraseLength)
        proposal.peoplePhrase = nonEmpty(object["people_phrase"], limit: limits.maxPhraseLength)
        proposal.condition = nonEmpty(object["condition"], limit: limits.maxConditionLength)
        proposal.task = number(object["task"], in: 1...limits.maxTaskNumber)
        let dayKey = kind == .event ? "date" : "due"
        if isUnreadable(object[dayKey]) || isUnreadable(object["date_phrase"]) { proposal.unreadable.insert(.date) }
        if isUnreadable(object["time"]) || isUnreadable(object["time_phrase"]) { proposal.unreadable.insert(.time) }
        return proposal
    }

    // MARK: Values

    /// Something was given, and not as text. `null` and the two booleans say nothing.
    private static func isUnreadable(_ value: ActionsValue?) -> Bool {
        switch value {
        case .number, .array, .object: true
        case .string, .other, nil: false
        }
    }

    /// A JSON value as a trimmed string. Anything but a JSON string (a number, an object, null) is not a string and
    /// gives `nil`.
    private static func string(_ value: ActionsValue?) -> String? {
        guard case .string(let text)? = value else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func nonEmpty(_ value: ActionsValue?, limit: Int) -> String? {
        guard let text = string(value) else { return nil }
        // A value is card text and not prompt input, so a tag in it stays as written.
        let folded = MarkdownText.strippingBidiAndControls(text).split(whereSeparator: \.isWhitespace)
        let cleaned = NotesText.truncated(folded.joined(separator: " "), limit: limit)
        return cleaned.isEmpty ? nil : cleaned
    }

    /// The body of a mail, event, task or message: each line as `nonEmpty` folds a value, the lines kept, and at
    /// most one empty line in a row.
    private static func body(_ value: ActionsValue?, limit: Int) -> String? {
        guard let text = string(value) else { return nil }
        var lines: [String] = []
        // Every kind of line break is "\n" after the stripping.
        let cleanedText = MarkdownText.strippingBidiAndControls(text)
        for line in cleanedText.split(separator: "\n", omittingEmptySubsequences: false) {
            let folded = line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if !folded.isEmpty || lines.last?.isEmpty == false { lines.append(folded) }
        }
        let cleaned = NotesText.truncated(lines.joined(separator: "\n"), limit: limit)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    /// The weekdays a model may write after a day, Sunday first as `Calendar` counts them.
    private static let weekdayNames: [Set<String>] = [
        ["sunday", "sun", "niedziela", "niedz", "ndz", "nd"],
        ["monday", "mon", "poniedziałek", "pon", "pn"],
        ["tuesday", "tue", "tues", "wtorek", "wt"],
        ["wednesday", "wed", "środa", "śr"],
        ["thursday", "thu", "thur", "thurs", "czwartek", "czw"],
        ["friday", "fri", "piątek", "pt"],
        ["saturday", "sat", "sobota", "sob"],
    ]

    /// A day as the model wrote it, without a weekday that agrees with it: "2026-11-27 (piątek)" is "2026-11-27".
    /// Everything else stays as written, a weekday that contradicts its day too: which of the two is wrong is not
    /// guessed, and the parser judges no other date (step 1.3 computes the day from the phrase).
    private static func day(_ value: ActionsValue?, limit: Int) -> String? {
        guard let text = nonEmpty(value, limit: limit) else { return nil }
        let pattern = /(([0-9]{4})-([0-9]{2})-([0-9]{2}))(?:,? *\( *(\p{L}+)\.? *\)|,? +(\p{L}+)\.?)/
        guard let match = text.wholeMatch(of: pattern), let name = match.5 ?? match.6,
            let year = Int(match.2), let month = Int(match.3), let dayOfMonth = Int(match.4)
        else { return text }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let components = DateComponents(calendar: calendar, year: year, month: month, day: dayOfMonth)
        guard components.isValidDate, let date = calendar.date(from: components),
            weekdayNames[calendar.component(.weekday, from: date) - 1].contains(name.lowercased())
        else { return text }
        return String(match.1)
    }

    /// The entries of a list of names: non-strings and empty entries are left out, and the first `limit` remain.
    private static func names(_ value: ActionsValue?, limit: Int, nameLimit: Int) -> [String] {
        guard case .array(let values)? = value else { return [] }
        return values.compactMap { nonEmpty($0, limit: nameLimit) }.prefix(limit).map { $0 }
    }

    /// A whole number in `range`; a boolean, a fraction or a value out of range is not one.
    private static func number(_ value: ActionsValue?, in range: ClosedRange<Int>) -> Int? {
        guard case .number(var exact)? = value else { return nil }
        var whole = Decimal()
        NSDecimalRound(&whole, &exact, 0, .plain)
        guard whole == exact, whole >= Decimal(range.lowerBound), whole <= Decimal(range.upperBound) else {
            return nil
        }
        return Int(whole.description)
    }
}
