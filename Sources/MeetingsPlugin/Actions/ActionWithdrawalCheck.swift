import Foundation

/// Which cards stop asking about a promise that was taken back, from the answers to the second, short question (LIN-54):
/// one question per withdrawal, "which promise does it take back, and which cards come from it?". Pure: no store, clock,
/// network or log.
///
/// The answers only ever take the withdrawal's question off a card that the rule of `ActionMerger` already asks; they
/// put a question on none. They do so when every reported withdrawal has an answer that says `other` for the card and
/// holds up against the transcript and the first answer; anything else (no answer, a cut one, `same`, `unsure`, a line
/// or words that are not there, two answers that contradict each other) leaves the card asking. What a withdrawal that
/// does not say what is taken back (`isVague`) does is the `Variant`.
enum ActionWithdrawalCheck {
    /// A line of the transcript as it was sent, numbered from 1.
    struct Line: Sendable, Equatable {
        /// The voice that said it; `nil` when that is not certain.
        var speaker: String?
        var text: String
    }

    /// One reported withdrawal, as the first answer and the transcript give it.
    struct Withdrawal: Sendable, Equatable {
        /// Every line with the words that took the promise back; empty when the transcript does not have them.
        var lines: [Int]
        /// The words that took it back.
        var quote: String
        /// The words of every line of the first answer's `promise`.
        var promise: [String] = []
        /// Every line with those words.
        var promised: Set<Int> = []
        /// The titles the first answer names for it (`ActionsParser.Report.titles`).
        var titles: Set<String> = []
    }

    /// A card of the meeting. Its place in the list is its number in the question: the first is `K1`.
    struct Card: Sendable, Equatable {
        /// Every line any of its quotes may stand on; empty when a quote may stand anywhere.
        var lines: Set<Int>
        /// The voices that said them or are to do it; `nil` when one is not certain.
        var people: Set<String>?
        /// The titles it shows and was given, folded (`ActionText.title`).
        var titles: Set<String>
        /// A withdrawal took somebody off it.
        var tookSomebodyOff = false
        /// The withdrawal's caution kept something an earlier mention said off the card (`ActionMerger.Facts`).
        var leftSomethingOut = false
        /// It asks because of a withdrawal, among other things or alone.
        var asks = true
    }

    /// What happens with a withdrawal that does not say what is taken back. The one switch between the two rules.
    enum Variant: Sendable, Equatable {
        /// It holds the cards of its persons (`persons`) that stand before it, whatever an answer says. The more
        /// cautious rule.
        case vagueHolds
        /// The conditions on the answer alone, as for every withdrawal. What the app uses, chosen on 2026-12-24 after a
        /// measurement.
        case conditionsOnly
    }

    struct Meeting: Sendable, Equatable {
        var lines: [Line]
        var withdrawals: [Withdrawal]
        var cards: [Card]
        /// The words of the people's names, left out of what a line is about.
        var names: Set<String> = []
        var variant = Variant.conditionsOnly
        /// `false` when the first answer was cut by the token limit, or an entry of its list of withdrawals could not be
        /// read: a withdrawal may be missing, so nothing is asked and every card keeps its question.
        var isListComplete = true
    }

    /// What the writer answered about one withdrawal.
    struct Answer: Sendable, Equatable {
        var text: String
        /// `GenerationResult.stoppedByTokenLimit`.
        var stoppedByTokenLimit = false
    }

    static let maxAnswerLength = 20_000
    /// Every question carries the whole transcript, and a part of the answers frees nothing, so past this many
    /// withdrawals none is asked. The consent says the number (`ActionsClaudeConsent.secondQuestion`).
    static let maxAsked = 4

    /// The places of the withdrawals to ask about; empty when no answer could take a question off a card, and with more
    /// than `maxAsked` of them.
    static func questions(_ meeting: Meeting) -> [Int] {
        guard meeting.withdrawals.count <= maxAsked, !freeable(meeting).isEmpty, couldHoldUp(meeting) else {
            return []
        }
        return Array(meeting.withdrawals.indices)
    }

    /// The places of the cards that stop asking about the withdrawals, among those that ask. `answers`: by the place of
    /// the withdrawal, every answer about it.
    static func cleared(_ meeting: Meeting, answers: [Int: [Answer]]) -> Set<Int> {
        let cards = freeable(meeting)
        guard !cards.isEmpty else { return [] }
        var replies: [(withdrawal: Withdrawal, reply: Reply, lines: Set<Int>)] = []
        for (index, withdrawal) in meeting.withdrawals.enumerated() {
            let given = answers[index] ?? []
            guard !given.isEmpty else { return [] }
            var about: [Reply] = []
            for answer in given {
                guard let reply = reply(answer, in: meeting), holdsUp(reply, for: withdrawal, in: meeting),
                    // Two answers about one withdrawal name one promise.
                    about.allSatisfy({ !$0.lines.isDisjoint(with: reply.lines) })
                else { return [] }
                about.append(reply)
            }
            replies += about.map { (withdrawal, $0, $0.lines) }
        }
        // Two withdrawals that are said to take back one promise: one of the answers is wrong.
        for (place, first) in replies.enumerated() {
            for second in replies[(place + 1)...]
            where !isOne(first.withdrawal, second.withdrawal) && !first.lines.isDisjoint(with: second.lines) {
                return []
            }
        }
        return Set(
            cards.filter { index in
                replies.allSatisfy { _, reply, lines in
                    reply.verdicts[key(index)] == "other" && meeting.cards[index].lines.isDisjoint(with: lines)
                }
            })
    }

    /// No word of the taken back quote that says what it is about is said in the first answer's `promise`: "then I will
    /// not do it". The one definition.
    static func isVague(_ withdrawal: Withdrawal, names: Set<String>) -> Bool {
        let promised = withdrawal.promise.reduce(into: Set<String>()) {
            $0.formUnion(ActionAssignment.subjectWords($1, names: names))
        }
        return !ActionAssignment.subjectWords(withdrawal.quote, names: names).contains { word in
            promised.contains { ActionAssignment.isSameSubject($0, word) }
        }
    }

    // MARK: Before any answer

    /// The cards an answer could take the question off: nothing the first answer and the transcript say holds them.
    private static func freeable(_ meeting: Meeting) -> [Int] {
        // A withdrawal nobody can find in the transcript cannot be asked about.
        guard meeting.isListComplete, !meeting.withdrawals.isEmpty,
            meeting.withdrawals.allSatisfy({ !$0.lines.isEmpty })
        else { return [] }
        return meeting.cards.indices.filter { index in
            let card = meeting.cards[index]
            guard card.asks, !card.tookSomebodyOff, !card.leftSomethingOut, !card.lines.isEmpty else { return false }
            return meeting.withdrawals.allSatisfy { withdrawal in
                card.lines.isDisjoint(with: withdrawal.promised) && card.titles.isDisjoint(with: withdrawal.titles)
                    && !holds(withdrawal, card, in: meeting)
            }
        }
    }

    /// Whether a vague withdrawal keeps a card asking before any answer.
    private static func holds(_ withdrawal: Withdrawal, _ card: Card, in meeting: Meeting) -> Bool {
        guard meeting.variant == .vagueHolds, isVague(withdrawal, names: meeting.names) else { return false }
        // Said before the card: a newer promise.
        if let first = card.lines.min(), let last = withdrawal.lines.max(), first > last { return false }
        guard let persons = persons(of: withdrawal, in: meeting), let people = card.people else { return true }
        return !people.isDisjoint(with: persons)
    }

    /// Whose cards a withdrawal that names nothing is about: who said it and who said a line of the first answer's
    /// `promise`. `nil`, everybody's, without such a line or when one of those voices is not certain.
    static func persons(of withdrawal: Withdrawal, in meeting: Meeting) -> Set<String>? {
        guard !withdrawal.promised.isEmpty, let said = voices(withdrawal.lines, in: meeting),
            let promised = voices(withdrawal.promised, in: meeting)
        else { return nil }
        return said.union(promised)
    }

    /// Who said these lines; `nil` when that is not certain.
    private static func voices(_ lines: some Sequence<Int>, in meeting: Meeting) -> Set<String>? {
        var voices: Set<String> = []
        for line in lines {
            guard meeting.lines.indices.contains(line - 1), let voice = meeting.lines[line - 1].speaker else {
                return nil
            }
            voices.insert(voice)
        }
        return voices
    }

    /// Whether some answers could pass `holdsUp` and not cross each other; a request that could change nothing is not
    /// sent.
    private static func couldHoldUp(_ meeting: Meeting) -> Bool {
        var promises: [(withdrawal: Withdrawal, lines: Set<Int>)] = []
        for withdrawal in meeting.withdrawals {
            guard let taken = withdrawal.lines.min(), let who = voices(withdrawal.lines, in: meeting) else {
                return false
            }
            // The lines an answer may quote.
            let before = meeting.lines.indices.map { $0 + 1 }.filter {
                $0 < taken && !ActionText.title(meeting.lines[$0 - 1].text).isEmpty
            }
            let promised = withdrawal.promised.intersection(before)
            guard !promised.isEmpty,
                before.contains(where: {
                    !ActionAssignment.subjectWords(meeting.lines[$0 - 1].text, names: meeting.names).isEmpty
                }),
                before.contains(where: { meeting.lines[$0 - 1].speaker.map(who.contains) ?? false })
            else { return false }
            promises.append((withdrawal, promised))
        }
        // Two withdrawals with one promised line between them would always be said to take back one promise.
        return !promises.contains { first in
            promises.contains {
                !isOne($0.withdrawal, first.withdrawal) && $0.lines.union(first.lines).count == 1
            }
        }
    }

    /// Reported twice, not two withdrawals that one line says: the same lines, words (symbols too), titles and
    /// promised lines. Any difference makes them two, and then the card asks.
    private static func isOne(_ first: Withdrawal, _ second: Withdrawal) -> Bool {
        first.lines == second.lines && ActionText.titleKey(first.quote) == ActionText.titleKey(second.quote)
            && first.titles == second.titles && first.promised == second.promised
    }

    // MARK: One answer

    private struct Reply {
        var promise: [(line: Int, words: String)]
        var verdicts: [String: String]
        var lines: Set<Int> { Set(promise.map(\.line)) }
    }

    private static func key(_ index: Int) -> String { "K\(index + 1)" }

    /// `nil` for a cut or unreadable answer, and for one that does not give every card exactly once.
    private static func reply(_ answer: Answer, in meeting: Meeting) -> Reply? {
        guard !answer.stoppedByTokenLimit, answer.text.utf8.count <= maxAnswerLength,
            let data = ActionsAnswer.object(in: answer.text, maxDepth: 4),
            case .object(let root)? = try? ActionsValue(json: data),
            case .array(let entries)? = root["promise"], case .object(let given)? = root["cards"]
        else { return nil }
        let keys = meeting.cards.indices.map(key)
        let text = String(decoding: data, as: UTF8.self)
        // A repeated key would be read once, so a card could be both "other" and "same".
        guard Set(given.keys) == Set(keys), keys.allSatisfy({ text.components(separatedBy: "\"\($0)\"").count == 2 })
        else { return nil }
        var verdicts: [String: String] = [:]
        for (card, value) in given {
            guard case .string(let verdict) = value else { return nil }
            verdicts[card] = verdict
        }
        var promise: [(line: Int, words: String)] = []
        for entry in entries {
            guard case .object(let fields) = entry, case .number(let number)? = fields["line"],
                case .string(let words)? = fields["words"], let line = Int(exactly: (number as NSDecimalNumber)),
                meeting.lines.indices.contains(line - 1)
            else { return nil }
            promise.append((line, words))
        }
        return Reply(promise: promise, verdicts: verdicts)
    }

    /// What the answer says about the promise is in the transcript and agrees with the first answer.
    private static func holdsUp(_ reply: Reply, for withdrawal: Withdrawal, in meeting: Meeting) -> Bool {
        guard !reply.promise.isEmpty, let taken = withdrawal.lines.min(),
            let who = voices(withdrawal.lines, in: meeting)
        else { return false }
        let isThere = reply.promise.allSatisfy { line, words in
            let said = ActionText.title(meeting.lines[line - 1].text)
            let quoted = ActionText.title(words)
            return line < taken && !quoted.isEmpty && " \(said) ".contains(" \(quoted) ")
        }
        guard isThere else { return false }
        // Both answers name a line of this promise.
        return !reply.lines.isDisjoint(with: withdrawal.promised)
            // The promise itself says what it is about: "I will take care of it" could be any.
            && reply.lines.contains { line in
                !ActionAssignment.subjectWords(meeting.lines[line - 1].text, names: meeting.names).isEmpty
            }
            // Who takes it back promised it, at least in one of its lines.
            && reply.lines.contains { line in meeting.lines[line - 1].speaker.map(who.contains) ?? false }
    }
}

extension Int {
    fileprivate init?(exactly number: NSDecimalNumber) {
        let value = number.intValue
        guard NSDecimalNumber(value: value) == number else { return nil }
        self = value
    }
}
