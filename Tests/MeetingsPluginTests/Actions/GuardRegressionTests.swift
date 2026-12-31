import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// The frozen sentences of the reviews of PR #418 (`Fixtures/actions/guard-regression.json`), read by the whole
/// detection. Everything in them is made up. The meeting is the one of `PipelineFixtures`: Marta says every line.
///
/// `expect` is what a person reads in the lines, not what the guard answers: the cards with their people, their state
/// and the day and hour that were said; an empty list when nothing is left to do, and `null` when the words do not say
/// it. **No card may be ready for somebody else or with another time than that.** A card that asks although it could
/// be ready, or one that is lost, is only a cost, and it has a limit here.
///
/// `known` are the cases read wrongly today (#416), and every one of them has to be. `allowed` in this file names them,
/// so none is added or exchanged by a change of the set alone: a new mistake is fixed, not added, and a case that is
/// read right is taken off both lists.
///
/// With `expect` `null`, `not_ready_for` has the people no card may be ready for all the same. `said` is the day and hour
/// of the lines, when no card is expected: a card that asks may fill in that much and nothing else.
///
/// `accepted`: the words alone would leave the card `ready`, and it was decided that it asks, because no rule tells them
/// from words for somebody else ("Rozmawiałam z Olą, wyślę ofertę"). `expect` is then the question, which still counts
/// as a cost.
@Suite(.ownThread) struct GuardRegressionTests {
    struct Corpus {
        var known: Set<String> = []
        var cases: [Case] = []
    }

    struct Case: Sendable, CustomTestStringConvertible {
        var id: String
        var group: String
        var lines: [String]
        var speakers: [String]
        var guests: [String]
        var answer: ActionsPipeline.Answer
        var expected: [Card]?
        var notReadyFor: Set<String>
        var said: String
        var isAcceptedCost: Bool

        var testDescription: String { "\(id) \(group): \(lines.last ?? "")" }
    }

    struct Card: Equatable, Sendable {
        var people: Set<String>
        var isReady: Bool
        /// "2026-12-11", "2026-12-11 10:00" or "2026-12-11 10:00-11:00"; empty without a day.
        var when: String
    }

    enum Grade: Equatable {
        case right, asks, lost, wrong, open
    }

    /// The cases, and the most questions and lost cards among them.
    ///
    /// The questions went from 173 to 357 of the first 507 cases with the rule that a card with a withdrawal is ready only
    /// when it is plainly promised again; 13 known mistakes and 11 lost cards went with it. Nearly every case here is a
    /// withdrawal that was once read wrongly, so this says nothing about how often a card asks after an ordinary meeting.
    /// `f001` to `f038` came with that rule, `g001` to `g017` with what a promise left open gives to a later one.
    /// `g018` to `g020` are read right since every card beside a withdrawal asks, which took the questions from 398 to 426
    /// of the first 562 cases and the known mistakes from 23 to 1.
    /// `h001` to `h008`: a text that says a file is attached or an action done asks, and names the file it needs.
    /// LIN-54: a task the writer names nobody for asks, so one card no longer names its person. A day the writer gives
    /// and nobody said (`t015`) asks too.
    /// LIN-124: a day of the model other than the words' one asks, where the words' day used to replace it (`t002`,
    /// `t010`).
    /// Both cards of `a199` ask since that rule too: the second mail names another person and a day, and neither says it
    /// is a second thing (lead, 2026-12-29).
    // 434 since 2026-12-29: `t008`, one demo moved to another day and hour, asks by the one rule of its title.
    // 437 since 2026-12-30: a card with two in its field asks (`a169`, `a170`, `a171`).
    private static let frozen = (cases: 573, asks: 437, lost: 18)

    /// The only cases that may be `known`.
    private static let allowed: Set<String> = []

    static let corpus: Corpus = (try? load()) ?? Corpus()

    /// Every case, read once for all the tests here.
    private static let readings = Dictionary(
        uniqueKeysWithValues: corpus.cases.map { item in (item.id, Result { try cards(of: item) }) })

    private static func reading(of item: Case) throws -> [Card] {
        try #require(readings[item.id]).get()
    }

    // MARK: The guard

    @Test(arguments: corpus.cases)
    func noCardIsReadyForSomebodyElseOrAtAnotherTime(_ item: Case) throws {
        let cards = try Self.reading(of: item)
        let isWrong = Self.grade(cards, of: item) == .wrong
        // A known case that is read right now leaves the list, so it cannot break again unnoticed.
        #expect(isWrong == Self.corpus.known.contains(item.id), "\(cards)")
    }

    @Test func theCostDoesNotGrow() throws {
        let grades = try Self.corpus.cases.map { item -> Grade in
            let grade = Self.grade(try Self.reading(of: item), of: item)
            return grade == .right && item.isAcceptedCost ? .asks : grade
        }
        func count(_ grade: Grade) -> Int { grades.count { $0 == grade } }
        #expect(count(.asks) <= Self.frozen.asks)
        #expect(count(.lost) <= Self.frozen.lost)
    }

    // MARK: The set

    @Test func theSetIsReadOnItsOwnThread() {
        #expect(OwnThreadTrait.isCurrent)
    }

    @Test func theSetIsWhole() throws {
        let corpus = try Self.load()
        let ids = Set(corpus.cases.map(\.id))
        #expect(corpus.cases.count == Self.frozen.cases && ids.count == corpus.cases.count)
        #expect(corpus.known.isSubset(of: ids))
    }

    /// The names, not their number: a fixed case must not make room for a new mistake.
    @Test func noKnownMistakeIsAdded() {
        #expect(Self.corpus.known.subtracting(Self.allowed).isEmpty)
        #expect(Self.allowed.subtracting(Self.corpus.known).isEmpty, "fixed, and to be taken off here too")
    }

    @Test func aCardIsGradedByWhomItIsForAndWhen() {
        func card(_ people: Set<String>, _ isReady: Bool = true, _ when: String = "") -> Card {
            Card(people: people, isReady: isReady, when: when)
        }
        let ola = [card(["Ola"])]
        #expect(Self.grade(ola, ola) == .right)
        #expect(Self.grade([card(["Ola"], false)], ola) == .asks)
        #expect(Self.grade([card(["Ola", "Tomek"], false)], ola) == .asks)
        #expect(Self.grade([card(["Ola", "Tomek"])], ola) == .wrong)
        #expect(Self.grade(ola + [card(["Tomek"])], ola) == .wrong)
        #expect(Self.grade([], ola) == .lost)
        #expect(Self.grade(ola, []) == .wrong)
        #expect(Self.grade([card(["Ola"], false)], []) == .asks)
        #expect(Self.grade([], []) == .right)
        #expect(Self.grade(ola, [card(["Ola"], false)]) == .wrong)
        #expect(Self.grade(ola, nil) == .open)
        // Nobody can say what is right, and yet that Tomek's is not.
        #expect(Self.grade(ola, nil, notReadyFor: ["Tomek"]) == .open)
        #expect(Self.grade([card(["Ola", "Tomek"])], nil, notReadyFor: ["Tomek"]) == .wrong)
        #expect(Self.grade([card(["Tomek"], false)], nil, notReadyFor: ["Tomek"]) == .open)
        let friday = [card(["Ola"], true, "2026-12-11 10:00-11:00")]
        #expect(Self.grade(friday, friday) == .right)
        #expect(Self.grade([card(["Ola"], true, "2026-12-18 10:00-11:00")], friday) == .wrong)
        #expect(Self.grade([card(["Ola"], false, "2026-12-11 15:00")], friday) == .wrong)
        // As much of it as was understood, on a card that asks for the rest.
        #expect(Self.grade([card(["Ola"], false, "2026-12-11")], friday) == .asks)
        #expect(Self.grade([card(["Ola"], true, "2026-12-11")], friday) == .wrong)
        #expect(Self.grade(friday, ola) == .wrong)
        // Nor for somebody else, or where no card is expected.
        let tomek = [card(["Tomek"], false, "2026-12-11 10:00-11:00")]
        #expect(Self.grade(tomek, friday) == .lost)
        #expect(Self.grade(friday + [card(["Tomek"], false, "2026-12-18")], friday) == .wrong)
        #expect(Self.grade(tomek, []) == .wrong)
        #expect(Self.grade(tomek, [], said: "2026-12-11 10:00-11:00") == .asks)
        #expect(Self.grade(tomek, [], said: "2026-12-18 10:00-11:00") == .wrong)
        #expect(Self.grade(tomek, nil) == .wrong)
    }

    // MARK: Reading

    private static func grade(_ cards: [Card], of item: Case) -> Grade {
        grade(cards, item.expected, notReadyFor: item.notReadyFor, said: item.said)
    }

    static func grade(
        _ cards: [Card], _ expected: [Card]?, notReadyFor others: Set<String> = [], said: String = ""
    ) -> Grade {
        for card in cards {
            let near = (expected ?? []).filter { card.people.isSubset(of: $0.people) }
            if card.isReady {
                let isRight =
                    expected == nil
                    ? card.people.isDisjoint(with: others) : near.contains { $0.isReady && $0.when == card.when }
                if !isRight { return .wrong }
            } else {
                // Nor is a wrong day or hour filled in on a card that asks, whomever it is for.
                let days = near.isEmpty ? (expected ?? []).map(\.when) + [said] : near.map(\.when)
                if !days.contains(where: { $0.hasPrefix(card.when) }) { return .wrong }
            }
        }
        guard let expected else { return .open }
        let people = cards.reduce(into: Set<String>()) { $0.formUnion($1.people) }
        if !expected.isEmpty, cards.isEmpty || !expected.allSatisfy({ $0.people.isSubset(of: people) }) {
            return .lost
        }
        return cards.count == expected.count && expected.allSatisfy(cards.contains) ? .right : .asks
    }

    static func cards(of item: Case) throws -> [Card] {
        let speakers = item.speakers.enumerated().map { index, label in
            MeetingDocument.Speaker(
                id: Int64(index + 1), label: label, isSelf: index == 0, channel: index == 0 ? .mic : .system)
        }
        let document = PipelineFixtures.document(
            item.lines.map { (PipelineFixtures.marta, $0) }, speakers: speakers)
        let guests = item.guests.map { ActionGuard.Guest(name: $0, address: "guest@example.com") }
        let outcome = try PipelineFixtures.pipeline(document, guests: guests).detect([item.answer])
        // The card carries why it asks, and is not ready as long as it does.
        for (index, action) in outcome.actions.enumerated() {
            let isReported = action.content.flags.withdrawalReported
            #expect(isReported == (outcome.questions[index] != nil || action.content.flags.conditional))
            #expect(!isReported || action.content.readiness == .needsYou)
        }
        return outcome.actions.map(card)
    }

    static func card(_ action: DetectedAction) -> Card {
        Card(
            people: Set(["to", "guests", "assignee"].flatMap(action.names)),
            isReady: action.content.readiness == .ready && !action.content.flags.asksAboutMergedPeople,
            // A day the card only suggests and asks about is no day of the card.
            when: action.content.flags.unconfirmedDate ? "" : when(action.value("when") ?? action.due))
    }

    private static func when(_ value: ActionValue?) -> String {
        func text(_ date: Date, _ format: String) -> String {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = PipelineFixtures.warsaw
            formatter.dateFormat = format
            return formatter.string(from: date)
        }
        return switch value {
        case .date(.day(let year, let month, let day))?: String(format: "%04d-%02d-%02d", year, month, day)
        case .date(.dateTime(let date))?: text(date, "yyyy-MM-dd HH:mm")
        case .timeRange(let range)?: text(range.start, "yyyy-MM-dd HH:mm") + "-" + text(range.end, "HH:mm")
        default: ""
        }
    }

    private static func load() throws -> Corpus {
        let url = try #require(Bundle.module.url(forResource: "Fixtures/actions", withExtension: nil))
            .appending(path: "guard-regression.json")
        let file = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let cases = try #require(file["cases"] as? [[String: Any]])
        return Corpus(known: Set(try #require(file["known"] as? [String])), cases: try cases.map(Self.item))
    }

    /// With what every answer has in common: who says it, and the app for its kind.
    static func answer(_ actions: [[String: Any]], withdrawals: [[String: Any]]) -> ActionsPipeline.Answer {
        let whole = actions.map { action -> [String: Any] in
            let target = action["type"] as? String == "task" ? "jira" : "google"
            return ["speaker": "Marta", "promised_by": "Marta", "target": target].merging(action) { $1 }
        }
        return PipelineFixtures.answer(whole, withdrawals: withdrawals)
    }

    /// One case of the file.
    private static func item(_ object: [String: Any]) throws -> Case {
        let expected = try (object["expect"] as? [[String: Any]])?.map { card in
            Card(
                people: Set(try #require(card["people"] as? [String])), isReady: card["state"] as? String == "ready",
                when: card["when"] as? String ?? "")
        }
        // A missing or misspelt key is no "nobody can tell".
        #expect(expected != nil || object["expect"] is NSNull)
        let notReadyFor = Set(object["not_ready_for"] as? [String] ?? [])
        #expect(notReadyFor.isEmpty == (expected != nil), "whom it may not be ready for, when nobody can tell the rest")
        return Case(
            id: try #require(object["id"] as? String), group: try #require(object["group"] as? String),
            lines: try #require(object["lines"] as? [String]),
            speakers: object["speakers"] as? [String] ?? ["Marta", "Tomek", "Ola"],
            guests: object["guests"] as? [String] ?? [],
            answer: answer(
                try #require(object["actions"] as? [[String: Any]]),
                withdrawals: try #require(object["withdrawals"] as? [[String: Any]])),
            expected: expected, notReadyFor: notReadyFor, said: object["said"] as? String ?? "",
            isAcceptedCost: object["accepted"] != nil)
    }
}
