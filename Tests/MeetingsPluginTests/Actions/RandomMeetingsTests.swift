import Foundation
import Testing

@testable import MeetingsPlugin

/// Short meetings put together at random from the sentences of the reviews of PR #418: two or three promises of one
/// title, each its own action, with one or two withdrawals between and after them. The seed is fixed, so every run reads
/// the same meetings. Marta says every line, and the model's list of a withdrawal is often not what the words say.
///
/// Two things are held against every card that is ready:
/// - **What was said.** It is known from how the meeting was put together (`RandomMeeting.isWrong(_:)`): nobody on the
///   card was taken back for good, and its day is one of a promise that still holds.
/// - **The list of the cards that were ready on `1194ca65`**, the head after the second review
///   (`Fixtures/actions/random-meetings-ready.json`). The rules for withdrawals that came later only ask more.
@Suite(.ownThread) struct RandomMeetingsTests {
    typealias Card = GuardRegressionTests.Card

    private static let count = 1500
    /// How many cards are ready. With fewer the rules ask more than they did, and with none these tests say nothing.
    private static let ready = 381

    @Test func noCardIsReadyAgainstTheWordsOrNewly() throws {
        let listed = try Self.listed()
        var random = RandomMeeting.Numbers(seed: 418)
        var ready = 0
        for index in 0..<Self.count {
            let meeting = RandomMeeting(&random)
            let cards = try GuardRegressionTests.cards(of: meeting.item(index)).filter(\.isReady)
            ready += cards.count
            #expect(!cards.contains(where: meeting.isWrong), "\(index): \(meeting.lines) \(cards)")
            var old = listed[String(index)] ?? []
            for card in cards.map(Self.text) {
                let place = old.firstIndex(of: card)
                #expect(place != nil, "\(index), not ready before: \(meeting.lines) \(card)")
                if let place { old.remove(at: place) }
            }
        }
        #expect(ready >= Self.ready)
    }

    @Test func theWordsSayWhoIsStillPromised() {
        func card(_ people: Set<String>, _ when: String = "") -> Card {
            Card(people: people, isReady: true, when: when)
        }
        let friday = "2026-12-11 10:00-11:00"
        var meeting = RandomMeeting(kind: .event)
        meeting.promise(["Tomek", "Ola"], when: friday)
        #expect(!meeting.isWrong(card(["Tomek", "Ola"], friday)))
        meeting.takeBack(["Tomek"])
        #expect(meeting.isWrong(card(["Tomek", "Ola"], friday)) && !meeting.isWrong(card(["Ola"], friday)))
        meeting.promise(["Tomek"], when: "")
        #expect(meeting.isWrong(card(["Tomek"], friday)) && !meeting.isWrong(card(["Tomek"])))
        meeting.takeBack([])
        #expect(meeting.isWrong(card(["Ola"])) && meeting.isWrong(card(["Tomek"])))

        // "Założę ticket" leaves it with the one named before, or with Marta, until it is called off.
        var ticket = RandomMeeting(kind: .task)
        ticket.promise(["Tomek"], when: "")
        ticket.promise([], when: "")
        #expect(!ticket.isWrong(card(["Tomek"])) && !ticket.isWrong(card(["Marta"])) && ticket.isWrong(card(["Ola"])))
        ticket.promise(["Ola"], when: "")
        #expect(ticket.isWrong(card(["Tomek"])) && !ticket.isWrong(card(["Ola"])))
        ticket.takeBack([])
        ticket.promise([], when: "")
        #expect(ticket.isWrong(card(["Ola"])) && !ticket.isWrong(card(["Marta"])))
    }

    static func text(_ card: Card) -> String {
        card.people.sorted().joined(separator: "+") + (card.when.isEmpty ? "" : " " + card.when)
    }

    private static func listed() throws -> [String: [String]] {
        let url = try #require(Bundle.module.url(forResource: "Fixtures/actions", withExtension: nil))
            .appending(path: "random-meetings-ready.json")
        return try JSONDecoder().decode([String: [String]].self, from: Data(contentsOf: url))
    }
}

/// One of them, with what its words leave promised.
struct RandomMeeting {
    enum Kind: String, CaseIterable {
        case mail, event, task

        var title: String {
            switch self {
            case .mail: "Oferta"
            case .event: "Warsztat"
            case .task: "Eksport"
            }
        }
    }

    /// SplitMix64. The numbers of the standard library may change with its version, and the meetings with them.
    struct Numbers {
        private var state: UInt64

        init(seed: UInt64) { state = seed }

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var mixed = state
            mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
            mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
            return mixed ^ (mixed >> 31)
        }

        mutating func one<Element>(of list: [Element]) -> Element { list[Int(next() % UInt64(list.count))] }
        mutating func isTrue(_ percent: UInt64) -> Bool { next() % 100 < percent }
    }

    let kind: Kind
    private(set) var lines: [String] = []
    private var actions: [[String: Any]] = []
    private var withdrawals: [[String: Any]] = []
    /// Who is still promised, with the days that were said for them; an empty one for a promise without a day.
    private var promised: [String: Set<String>] = [:]

    init(kind: Kind) { self.kind = kind }

    init(_ random: inout Numbers) {
        self.init(kind: random.one(of: Kind.allCases))
        for step in random.one(of: ["PWP", "PWP", "WPW", "PWPW", "PPW", "PWWP", "PPWP"]) {
            let people = random.one(of: [["Tomek"], ["Ola"], ["Tomek", "Ola"]])
            let before = random.one(
                of: ["", "", "Rozmawiałam z Tomkiem i ", "Po rozmowie z Olą ", "Dobra, ", "Ola dzwoniła, więc "])
            let words = step == "P" ? addPromise(to: people, &random) : addWithdrawal(for: people, &random)
            let line = before + words
            lines.append(line.prefix(1).uppercased() + line.dropFirst() + ".")
        }
    }

    // MARK: Sentences

    private static func dative(_ people: [String], _ and: String = " i ") -> String {
        people.map { $0 == "Ola" ? "Oli" : "Tomkowi" }.joined(separator: and)
    }

    private static func instrumental(_ people: [String]) -> String {
        people.map { $0 == "Ola" ? "Olą" : "Tomkiem" }.joined(separator: " i ")
    }

    private mutating func addPromise(to people: [String], _ random: inout Numbers) -> String {
        var action: [String: Any] = ["type": kind.rawValue, "title": kind.title]
        var words: String
        var named = people
        var when = ""
        switch kind {
        case .mail:
            words = "wyślę ofertę " + Self.dative(people)
            action["to"] = people
        case .event:
            words = random.one(of: ["umówię warsztat z ", "umówię nowy warsztat z "]) + Self.instrumental(people)
            action["participants"] = people
            if random.isTrue(50) {
                words += " w piątek o 10 na godzinę"
                when = "2026-12-11 10:00-11:00"
                action.merge([
                    "date": "2026-12-11", "date_phrase": "w piątek", "time": "10:00", "time_phrase": "o 10",
                    "duration_min": 60,
                ]) { $1 }
            }
        case .task:
            named = random.isTrue(50) ? [people[0]] : []
            words = named.isEmpty ? "założę ticket na eksport" : "przypiszę eksport " + Self.dative(named)
            action["assignee"] = named.first
            if random.isTrue(40) {
                words += " na piątek"
                when = "2026-12-11"
                action.merge(["due": when, "date_phrase": "na piątek"]) { $1 }
            }
        }
        action["quote"] = words
        actions.append(action)
        promise(named, when: when)
        return words
    }

    private mutating func addWithdrawal(for people: [String], _ random: inout Numbers) -> String {
        let short: String
        var words: String
        var named = random.isTrue(75) ? people : []
        switch kind {
        case .mail:
            short = "nie wyślę oferty"
            words = named.isEmpty ? short : short + " " + Self.dative(named, random.one(of: [" i ", " ani "]))
        case .event:
            short = "nie umówię warsztatu"
            words = named.isEmpty ? short : short + " z " + Self.instrumental(named)
        case .task:
            short = "anuluję ticket na eksport"
            words = short
            named = []
        }
        withdrawals.append([
            "type": kind.rawValue, "title": kind.title, "quote": random.one(of: [short, words]),
            "to": random.one(of: [people, people, ["Tomek"], ["Ola"], []]),
        ])
        takeBack(named)
        return words
    }

    // MARK: What is still promised

    /// `people` is empty for a ticket that names nobody: its speaker does it, or who was named before.
    mutating func promise(_ people: [String], when: String) {
        if kind == .task, !people.isEmpty {
            // A ticket has one assignee, the last one named. Its day may come from an earlier promise.
            let days = promised.values.reduce(into: Set<String>()) { $0.formUnion($1) }
            promised = [people[0]: days]
        }
        let all = people.isEmpty ? Set(promised.keys).union(["Marta"]) : Set(people)
        for person in all { promised[person, default: []].insert(when) }
    }

    /// Nobody named: everything is off.
    mutating func takeBack(_ people: [String]) {
        for person in people.isEmpty ? Array(promised.keys) : people { promised[person] = nil }
    }

    /// Somebody on the card was taken back and not promised again, or its day was.
    func isWrong(_ card: GuardRegressionTests.Card) -> Bool {
        guard card.people.allSatisfy({ promised[$0] != nil }) else { return true }
        return !card.when.isEmpty && !card.people.contains { promised[$0]?.contains(card.when) == true }
    }

    func item(_ index: Int) -> GuardRegressionTests.Case {
        GuardRegressionTests.Case(
            id: "r\(index)", group: "random", lines: lines, speakers: ["Marta", "Tomek", "Ola"], guests: [],
            answer: GuardRegressionTests.answer(actions, withdrawals: withdrawals), expected: nil, notReadyFor: [],
            said: "", isAcceptedCost: false)
    }
}
