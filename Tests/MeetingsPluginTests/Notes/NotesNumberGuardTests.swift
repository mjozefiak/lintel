import Foundation
import Testing

@testable import MeetingsPlugin

/// The numbers of the fact guard (`Fixtures/number-guard/`): true numbers said in other ways than the line writes
/// them, and planted false ones. Every meeting here is made up.
@Suite struct NotesNumberGuardTests {
    private struct Rule: Decodable {
        var rule: String
        var said: [String]
        var line: String
        var kept: Bool
    }

    private struct Planted: Decodable {
        var meetings: [String: [String]]
        /// Pairs of a meeting and a line.
        var fakes: [[String]]
        var units: [[String]]
    }

    private static func fixture<Value: Decodable>(_ name: String) throws -> Value {
        let url = try #require(Bundle.module.url(forResource: "Fixtures/number-guard", withExtension: nil))
        return try JSONDecoder().decode(Value.self, from: Data(contentsOf: url.appending(path: name)))
    }

    private static func guardian(_ said: [String]) -> NotesFactGuard {
        NotesFactGuard(
            utterances: said.enumerated().map { index, line in
                let parts = line.split(separator: ":", maxSplits: 1).map(String.init)
                return NotesUtterance(
                    startMs: index * 4000, speaker: parts[0], text: parts[1].trimmingCharacters(in: .whitespaces))
            })
    }

    /// The line as the guard leaves it, `nil` when it removed it.
    private static func kept(_ guardian: NotesFactGuard, _ line: String) -> String? {
        guardian.check(NotesDraftParser.parse("OPEN | \(line)").draft).draft.open.first
    }

    /// The reader of said numbers runs inside the guard, so it keeps the guard's two rules: no logging, no trap.
    @Test func theReaderNeverLogsAndNeverTraps() throws {
        let text = try String(contentsOf: TestPaths.meetingsSource(named: "NotesSaidFigures.swift"), encoding: .utf8)
        for forbidden in ["print(", "Logger", "os_log", "NSLog", "fatalError", "try!", "preconditionFailure"] {
            #expect(!text.contains(forbidden), "NotesSaidFigures.swift contains \(forbidden)")
        }
    }

    @Test func everyWayOfSayingANumberWorksOneWayOnly() throws {
        let rules: [Rule] = try Self.fixture("rules.json")
        #expect(rules.count >= 60)
        for rule in rules {
            let result = Self.kept(Self.guardian(rule.said), rule.line)
            #expect(result == (rule.kept ? rule.line : nil), "\(rule.rule): \(rule.line)")
        }
    }

    /// The words that may follow the second part of an amount without making it a count.
    @Test(arguments: ["more", "less", "per", "each", "a", "pence", "p", "cents", "groszy", "więcej", "mniej", "za"])
    func anAmountInTwoPartsMayBeFollowedBy(_ word: String) {
        let guardian = Self.guardian(["Ann: It costs five pounds eighty \(word)."])
        #expect(Self.kept(guardian, "It costs £5.80.") != nil)
    }

    /// Every colloquial word backs the thousand or the million a line writes for the number in front of it.
    @Test(arguments: [
        ("tys.", ["k", "tys", "kafel", "kafla", "kafle", "kafli", "koła", "tysiak", "tysiaka", "tysiaki", "tysiaków"]),
        ("mln", ["mil", "bańka", "bańkę", "bańki", "baniek"]),
    ])
    func aColloquialMagnitudeIsSaid(_ magnitude: String, _ words: [String]) {
        for word in words {
            let line = "Budżet to 15 \(magnitude) zł."
            #expect(Self.kept(Self.guardian(["Ola: Budżet to piętnaście \(word)."]), line) == line, "\(word)")
        }
    }

    @Test func everyPlantedFalseNumberIsRemoved() throws {
        let planted: Planted = try Self.fixture("cases.json")
        #expect(planted.fakes.count == 80)
        for fake in planted.fakes {
            let guardian = Self.guardian(try #require(planted.meetings[fake[0]]))
            #expect(Self.kept(guardian, fake[1]) == nil, "\(fake[0]): \(fake[1])")
        }
    }

    /// A wrong unit or currency is not looked for; none may pass that did not pass before the guard learned more
    /// ways of saying a number.
    @Test func noWrongUnitPassesThatWasRemovedBefore() throws {
        let planted: Planted = try Self.fixture("cases.json")
        let before: [[String]] = try Self.fixture("units-kept-before.json")
        for unit in planted.units where !before.contains(unit) {
            let guardian = Self.guardian(try #require(planted.meetings[unit[0]]))
            #expect(Self.kept(guardian, unit[1]) == nil, "\(unit[0]): \(unit[1])")
        }
    }

    /// A decimal with a unit written onto it is a measure, not an address: it stays in the line, and its number is
    /// checked like any other.
    @Test(arguments: [
        "The ramp needs a 3.5-inch lip.", "Order the 1.2-litre jugs.", "The 1.5-2.5-metre gap stays.",
    ])
    func aMeasureIsNoAddress(_ line: String) {
        let guardian = Self.guardian([
            "Ann: A three and a half inch lip, jugs of one point two litres, a gap of 1.5 to 2.5 metres."
        ])
        #expect(Self.kept(guardian, line) == line)
    }

    @Test func aMeasureNobodySaidIsStillRemoved() {
        let guardian = Self.guardian(["Ann: A three and a half inch lip."])
        #expect(Self.kept(guardian, "The ramp needs a 5.3-inch lip.") == nil)
    }

    /// An address nobody said still goes, with or without "www", and whatever stands before its last dot.
    @Test(arguments: [
        "example.com", "example.com/a-b", "2.example.com", "2.example.com/a-b", "www.example.com", "2.pl",
        "3.5-inch.example.com", "3.5-inch.pl/x", "1.2-litre.com", "3com.com",
    ])
    func anAddressNobodySaidIsRemoved(_ address: String) {
        let guardian = Self.guardian(["Ann: A three and a half inch lip and two more."])
        let result = Self.kept(guardian, "Send the plan to \(address) today.")
        #expect(result?.contains("example") != true)
        #expect(result?.contains(address) != true)
    }

    /// A due date is still read the plain way, so a task that stayed keeps the due date it had: none here, though
    /// the same "27" stands in a line of the notes.
    @Test func aDueDateIsReadThePlainWay() {
        let guardian = Self.guardian(["Ann: We close on the 27th, send the offer before that."])
        let checked = guardian.check(NotesDraftParser.parse("TASK | ~00:00 | - | 27 | Send the offer.").draft)
        #expect(checked.draft.tasks.map(\.text) == ["Send the offer."])
        #expect(checked.draft.tasks.first?.due == nil)
        #expect(Self.kept(guardian, "We close on the 27.") != nil)
    }
}
