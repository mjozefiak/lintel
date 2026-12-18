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
/// `known` are the cases read wrongly today (#416), and every one of them has to be. The list only gets shorter: a new
/// mistake is fixed, not added, and a case that is read right is taken off.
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

    /// Cases, known mistakes and the cost on the day the set was frozen. The 47 cases of the last review (`e001` to
    /// `e047`) came later, with 4 of the known mistakes, 40 of the questions and 2 of the lost cards. Then the card began
    /// to ask beside anybody else who is mentioned: 5 known mistakes became questions, 16 right cards ask (`accepted`),
    /// and the 6 sentences that led to it (`e048` to `e053`) ask too.
    private static let frozen = (cases: 507, known: 33, asks: 173, lost: 28)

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
        let isWrong = Self.grade(cards, item.expected) == .wrong
        // A known case that is read right now leaves the list, so it cannot break again unnoticed.
        #expect(isWrong == Self.corpus.known.contains(item.id), "\(cards)")
    }

    @Test func theKnownMistakesAndTheCostDoNotGrow() throws {
        let grades = try Self.corpus.cases.map { item -> Grade in
            let grade = Self.grade(try Self.reading(of: item), item.expected)
            return grade == .right && item.isAcceptedCost ? .asks : grade
        }
        func count(_ grade: Grade) -> Int { grades.count { $0 == grade } }
        #expect(count(.wrong) <= Self.frozen.known)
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
        #expect(corpus.known.count <= Self.frozen.known && corpus.known.isSubset(of: ids))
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
        let friday = [card(["Ola"], true, "2026-12-11 10:00-11:00")]
        #expect(Self.grade(friday, friday) == .right)
        #expect(Self.grade([card(["Ola"], true, "2026-12-18 10:00-11:00")], friday) == .wrong)
        #expect(Self.grade([card(["Ola"], false, "2026-12-11 15:00")], friday) == .wrong)
        // As much of it as was understood, on a card that asks for the rest.
        #expect(Self.grade([card(["Ola"], false, "2026-12-11")], friday) == .asks)
        #expect(Self.grade([card(["Ola"], true, "2026-12-11")], friday) == .wrong)
        #expect(Self.grade(friday, ola) == .wrong)
    }

    // MARK: Reading

    static func grade(_ cards: [Card], _ expected: [Card]?) -> Grade {
        guard let expected else { return .open }
        for card in cards {
            let near = expected.filter { card.people.isSubset(of: $0.people) }
            if card.isReady, !near.contains(where: { $0.isReady && $0.when == card.when }) { return .wrong }
            // Nor is a wrong day or hour filled in on a card that asks.
            if !card.isReady, !near.isEmpty, !near.contains(where: { $0.when.hasPrefix(card.when) }) { return .wrong }
        }
        let people = cards.reduce(into: Set<String>()) { $0.formUnion($1.people) }
        if !expected.isEmpty, cards.isEmpty || !expected.allSatisfy({ $0.people.isSubset(of: people) }) {
            return .lost
        }
        return cards.count == expected.count && expected.allSatisfy(cards.contains) ? .right : .asks
    }

    private static func cards(of item: Case) throws -> [Card] {
        let speakers = item.speakers.enumerated().map { index, label in
            MeetingDocument.Speaker(
                id: Int64(index + 1), label: label, isSelf: index == 0, channel: index == 0 ? .mic : .system)
        }
        let document = PipelineFixtures.document(
            item.lines.map { (PipelineFixtures.marta, $0) }, speakers: speakers)
        let guests = item.guests.map { ActionGuard.Guest(name: $0, address: "guest@example.com") }
        return try PipelineFixtures.pipeline(document, guests: guests).detect([item.answer]).actions.map { action in
            Card(
                people: Set(["to", "guests", "assignee"].flatMap(action.names)),
                isReady: action.content.readiness == .ready,
                when: when(action.value("when") ?? action.due))
        }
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

    /// What every answer has in common is not in the file: who says it, and the app for its kind.
    private static func item(_ object: [String: Any]) throws -> Case {
        let actions = try #require(object["actions"] as? [[String: Any]]).map { action -> [String: Any] in
            let target = action["type"] as? String == "task" ? "jira" : "google"
            return ["speaker": "Marta", "promised_by": "Marta", "target": target].merging(action) { $1 }
        }
        let expected = try (object["expect"] as? [[String: Any]])?.map { card in
            Card(
                people: Set(try #require(card["people"] as? [String])), isReady: card["state"] as? String == "ready",
                when: card["when"] as? String ?? "")
        }
        // A missing or misspelt key is no "nobody can tell".
        #expect(expected != nil || object["expect"] is NSNull)
        return Case(
            id: try #require(object["id"] as? String), group: try #require(object["group"] as? String),
            lines: try #require(object["lines"] as? [String]),
            speakers: object["speakers"] as? [String] ?? ["Marta", "Tomek", "Ola"],
            guests: object["guests"] as? [String] ?? [],
            answer: PipelineFixtures.answer(
                actions, withdrawals: try #require(object["withdrawals"] as? [[String: Any]])),
            expected: expected, isAcceptedCost: object["accepted"] != nil)
    }
}
