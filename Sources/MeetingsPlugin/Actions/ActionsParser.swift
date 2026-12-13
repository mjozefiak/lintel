import Foundation
import LintelKit

/// Reads what the model answered for actions detection (spec `2026-12-09-post-meeting-actions`, step 1.4). Pure and
/// strict about the format, tolerant about the wrapping (reasoning blocks, code fences, a sentence around the JSON):
///
/// - the answer is one JSON object `{"actions": [...]}`; anything else is the typed failure `.malformed`;
/// - an action with a type or a target the prompt did not list is rejected, and so is one without its quote or
///   speaker (a detected card always has both, `ActionItem`);
/// - every string is cut to its field's cap and every list to its count, so a model answer can never grow a card
///   without bound; unknown keys are ignored and a wrong-typed value leaves its field empty;
/// - an arbitrarily large or deeply nested answer is refused before it is parsed, so it cannot spend memory or
///   overflow the stack.
///
/// It never logs or keeps anything about the meeting beyond the values it returns.
enum ActionsParser {
    /// The caps of one answer. A field over its cap is cut at a word boundary (like the notes' guard); a list over
    /// its cap keeps the first entries; an answer over `maxActions` keeps the first actions and counts the rest.
    struct Limits: Equatable, Sendable {
        /// Bytes of the answer read at all (the model's own output, before cleaning).
        var maxAnswerLength = 200_000
        /// Brackets and braces nested deeper than this are refused; the format needs at most four levels.
        var maxDepth = 32
        var maxActions = 40
        var maxQuoteLength = 500
        var maxTitleLength = 200
        var maxTextLength = 2_000
        var maxNameLength = 100
        var maxNames = 20
        var maxPhraseLength = 200
        var maxConditionLength = 300
        var maxDurationMinutes = 24 * 60
        var maxTaskNumber = 999

        init() {}
    }

    /// One action as the model proposed it. The guard and the date resolver of step 1.3 turn it into a card: the
    /// values here are still the model's words, dates included.
    struct Proposal: Equatable, Sendable {
        var kind: ActionKind
        var target: ConnectorID
        var quote: String
        var speaker: String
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
    }

    struct Parsed: Equatable, Sendable {
        var proposals: [Proposal]
        /// Actions the format refused: unknown type or target, wrong shape, no quote or no speaker.
        var rejected = 0
        /// Actions past `Limits.maxActions`.
        var cut = 0
    }

    /// A closed set: the answer is unusable, not partly readable.
    enum Failure: Error, Equatable {
        case malformed
    }

    static func parse(
        _ raw: String, targets: [ActionPromptTarget], limits: Limits = Limits()
    ) throws(Failure) -> Parsed {
        guard raw.utf8.count <= limits.maxAnswerLength else { throw .malformed }
        let cleaned = NotesText.clean(raw)
        guard cleaned.utf8.count <= limits.maxAnswerLength else { throw .malformed }
        guard !exceedsDepth(cleaned, limits.maxDepth) else { throw .malformed }
        guard let start = cleaned.firstIndex(of: "{"), let end = cleaned.lastIndex(of: "}"), start < end
        else { throw .malformed }
        guard let data = String(cleaned[start...end]).data(using: .utf8) else { throw .malformed }
        let root: Any
        do {
            root = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw .malformed
        }
        guard let object = root as? [String: Any], let actions = object["actions"] as? [Any]
        else { throw .malformed }

        let allowed = ActionsPrompt.allowedTargets(targets)
        var parsed = Parsed(proposals: [])
        for value in actions {
            guard parsed.proposals.count < limits.maxActions else { break }
            if let proposal = proposal(from: value, allowed: allowed, limits: limits) {
                parsed.proposals.append(proposal)
            } else {
                parsed.rejected += 1
            }
        }
        parsed.cut = max(0, actions.count - limits.maxActions)
        return parsed
    }

    // MARK: One action

    private static func proposal(
        from value: Any, allowed: [ConnectorID: Set<ActionKind>], limits: Limits
    ) -> Proposal? {
        guard let object = value as? [String: Any] else { return nil }
        guard let kindText = string(object["type"]),
            let kind = ActionsPrompt.offeredKinds.first(where: { $0.rawValue == kindText })
        else { return nil }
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
            title: nonEmpty(object["title"], limit: limits.maxTitleLength) ?? "",
            text: nonEmpty(object["text"], limit: limits.maxTextLength), to: [], participants: [],
            assignee: nil, date: nil, due: nil, time: nil, durationMinutes: nil, datePhrase: nil,
            timePhrase: nil, peoplePhrase: nil, condition: nil, task: nil)
        switch kind {
        case .mail:
            proposal.to = names(object["to"], limit: limits.maxNames, nameLimit: limits.maxNameLength)
            proposal.due = nonEmpty(object["due"], limit: limits.maxPhraseLength)
        case .event:
            proposal.participants = names(
                object["participants"], limit: limits.maxNames, nameLimit: limits.maxNameLength)
            proposal.date = nonEmpty(object["date"], limit: limits.maxPhraseLength)
            proposal.time = nonEmpty(object["time"], limit: limits.maxPhraseLength)
            proposal.durationMinutes = duration(object["duration_min"], limit: limits.maxDurationMinutes)
        case .task:
            proposal.assignee = nonEmpty(object["assignee"], limit: limits.maxNameLength)
            proposal.due = nonEmpty(object["due"], limit: limits.maxPhraseLength)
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
        return proposal
    }

    // MARK: Values

    /// A JSON value as a trimmed single-line string. Anything but a JSON string (a number, an object, null) is not a
    /// string and gives `nil`; a string over its cap is cut at a word boundary.
    private static func string(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func nonEmpty(_ value: Any?, limit: Int) -> String? {
        guard let text = string(value) else { return nil }
        let cleaned = ActionsPrompt.safeLine(text, limit: limit)
        return cleaned.isEmpty ? nil : cleaned
    }

    /// The entries of a list of names: non-strings and empty entries are left out, and the first `limit` remain.
    private static func names(_ value: Any?, limit: Int, nameLimit: Int) -> [String] {
        guard let values = value as? [Any] else { return [] }
        return values.compactMap { nonEmpty($0, limit: nameLimit) }.prefix(limit).map { $0 }
    }

    /// A whole number in `range`; a boolean, a fraction or a value out of range is not one.
    private static func number(_ value: Any?, in range: ClosedRange<Int>) -> Int? {
        guard let number = value as? NSNumber, String(cString: number.objCType) != "c" else { return nil }
        let double = number.doubleValue
        guard double.isFinite, double.rounded() == double, double >= Double(range.lowerBound),
            double <= Double(range.upperBound)
        else { return nil }
        return Int(double)
    }

    private static func duration(_ value: Any?, limit: Int) -> Int? {
        number(value, in: 1...limit)
    }

    /// Brackets and braces outside JSON strings nested deeper than `maxDepth`.
    private static func exceedsDepth(_ text: String, _ maxDepth: Int) -> Bool {
        var depth = 0
        var inString = false
        var escaped = false
        for scalar in text.unicodeScalars {
            if inString {
                if escaped {
                    escaped = false
                } else if scalar == "\\" {
                    escaped = true
                } else if scalar == "\"" {
                    inString = false
                }
                continue
            }
            switch scalar {
            case "\"":
                inString = true
            case "{", "[":
                depth += 1
                if depth > maxDepth { return true }
            case "}", "]":
                depth = max(0, depth - 1)
            default:
                break
            }
        }
        return false
    }
}
