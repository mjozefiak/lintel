import Foundation
import Testing

@testable import MeetingsPlugin

/// Conversations put together at random about two alike names: of a listed pair, of no list, and made up. Whoever a
/// quote certainly names is in a field, in a question or among those left out, and two of them under one title never
/// make one ready card. `LINTEL_NAMES_STORIES` and `LINTEL_NAMES_SEED` run it longer.
struct ActionAlikeNamesStoryTests {
    typealias Said = ActionTwoListsTests.Said

    struct Person: Sendable {
        var name: String
        /// "Wyślę ofertę …", "Umówię przegląd …", "… przygotuje ofertę."
        var mail: [String]
        var event: String
    }

    private static func man(_ name: String, _ genitive: String, _ dative: String, _ instrumental: String) -> Person {
        Person(name: name, mail: ["do \(genitive)", dative], event: "z \(instrumental)")
    }

    private static func invented(_ stem: String) -> [Person] {
        [
            man(stem, stem + "a", stem + "owi", stem + "em"),
            man(stem + "a", stem + "y", stem + "ie", stem + "ą"),
        ]
    }

    static let pairs: [[Person]] = [
        [man("Daniel", "Daniela", "Danielowi", "Danielem"), man("Daniela", "Danieli", "Danieli", "Danielą")],
        [man("Paul", "Paula", "Paulowi", "Paulem"), man("Paula", "Pauli", "Pauli", "Paulą")],
        [man("Marcin", "Marcina", "Marcinowi", "Marcinem"), man("Marcina", "Marciny", "Marcinie", "Marciną")],
        invented("Zenon"), invented("Kryspin"), invented("Taziw"), invented("Kelan"),
    ]

    private struct Seeded: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var mixed = state
            mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
            mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
            return mixed ^ (mixed >> 31)
        }
    }

    private static func setting(_ key: String, _ otherwise: UInt64) -> UInt64 {
        ProcessInfo.processInfo.environment[key].flatMap(UInt64.init) ?? otherwise
    }

    private struct Story {
        var type: String
        var said: [Said]
        var meeting: [String]
        /// Those the quotes name, and the words that name each.
        var named: [String: Set<String>]
    }

    private static func story(_ random: inout Seeded) -> Story {
        let pair = pairs.randomElement(using: &random) ?? pairs[0]
        let type = ["mail", "event", "task"].randomElement(using: &random) ?? "mail"
        let meeting =
            [[pair[0].name], [pair[1].name], [pair[0].name, pair[1].name], ["Ola"]].randomElement(using: &random) ?? []
        var named: [String: Set<String>] = [:]
        var said: [Said] = []
        let count = Int.random(in: 1...3, using: &random)
        for _ in 0..<count {
            let index = Int.random(in: 0...1, using: &random)
            let person = pair[index]
            let words = person.mail + [person.event, person.name + " przygotuje"]
            // Sometimes the writer spells the other one.
            let written = Int.random(in: 0..<4, using: &random) == 0 ? pair[1 - index].name : person.name
            let opener = ["", "", "Jednak ", "Osobno "].randomElement(using: &random) ?? ""
            func opened(_ verb: String) -> String {
                opener.isEmpty ? verb.prefix(1).uppercased() + verb.dropFirst() : opener + verb
            }
            var line: Said
            switch type {
            case "event":
                line = Said(
                    text: "\(opened("umówię przegląd")) \(person.event) w piątek o 10.", people: [written],
                    body: "Przegląd.", date: "2026-12-11", phrase: "w piątek", time: "10:00", hourPhrase: "o 10")
            case "task":
                let subject = opener.isEmpty ? person.name : opener + person.name
                line = Said(text: "\(subject) przygotuje ofertę.", people: [written], body: "Oferta.")
            default:
                let phrase = person.mail.randomElement(using: &random) ?? ""
                line = Said(text: "\(opened("wyślę ofertę")) \(phrase).", people: [written], body: "Oferta.")
            }
            said.append(line)
            named[person.name, default: []].formUnion(words.filter { line.text.contains($0) })
        }
        return Story(type: type, said: said, meeting: meeting, named: named)
    }

    @Test func nobodyTheQuotesNameIsLostAndTwoAreNeverOneReadyCard() throws {
        var random = Seeded(state: Self.setting("LINTEL_NAMES_SEED", 2912))
        var lost: [String] = []
        var ready: [String] = []
        var readyCards = 0
        for _ in 0..<Self.setting("LINTEL_NAMES_STORIES", 600) {
            let story = Self.story(&random)
            let found = try ActionTwoListsTests.actions(story.type, story.said, people: story.meeting)
            let field = story.type == "event" ? "guests" : story.type == "task" ? "assignee" : "to"
            var spoken: Set<String> = []
            for card in found {
                // A man's genitive copied into the field, where nobody here is called just so, is him.
                spoken.formUnion(
                    card.names(field).compactMap { name in
                        name.hasSuffix("a") && !story.meeting.contains(name)
                            && card.evidence.quote.contains("do \(name)") ? String(name.dropLast()) : nil
                    })
                spoken.formUnion(card.names(field))
                spoken.formUnion(card.content.flags.mergedPeople ?? [])
                spoken.formUnion(card.content.flags.leftOut ?? [])
                spoken.formUnion(card.content.flags.suggestedPeople ?? [])
                spoken.formUnion((card.content.flags.offeredPeople ?? []).map(\.name))
            }
            let what =
                "\(story.said.map { "\($0.text) \($0.people)" }) \(story.meeting) "
                + found.map {
                    "[\($0.evidence.quote): \($0.names(field)) two=\($0.content.flags.mergedPeople ?? []) "
                        + "out=\($0.content.flags.leftOut ?? []) ready=\(ActionsEval.isReady($0))]"
                }.joined(separator: " ")
            readyCards += found.count { ActionsEval.isReady($0) }
            // Of one person alone, a card with an empty field may ask and show the words it is from. Of two alike,
            // both are in a field, in a question or left out, also where the guard took one off.
            let missing = story.named.filter { name, words in
                !spoken.contains(name)
                    && (story.named.count > 1
                        || !found.contains { card in
                            card.names(field).isEmpty && !ActionsEval.isReady(card)
                                && words.contains { card.evidence.quote.contains($0) }
                        })
            }
            if !missing.isEmpty { lost.append("\(missing.keys.sorted()): \(what)") }
            if story.named.count > 1, found.count == 1, ActionsEval.isReady(found[0]) { ready.append(what) }
        }
        let shortest = { (list: [String]) in list.sorted { $0.count < $1.count }.prefix(5).joined(separator: "\n") }
        #expect(ready.isEmpty, "\(ready.count)\n\(shortest(ready))")
        #expect(lost.isEmpty, "\(lost.count)\n\(shortest(lost))")
        // The stories are not all questions, so the two checks above can fail.
        #expect(readyCards > 100, "\(readyCards)")
    }
}
