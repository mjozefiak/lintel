import Foundation
import Testing

@testable import MeetingsPlugin

/// The whole table of a man and a woman whose names differ by the "-a", built from the endings and not from names
/// picked by hand: every pair of cases, every way the writer spells them and both orders. Two alike people are never
/// on a ready card and both are named. `LINTEL_NAMES_TABLE=full` runs every type and every meeting; an ordinary run
/// takes the mails, each spelled as their own or as the sentence has it, in one order.
@Suite(.serialized)
struct ActionAlikeNamesTableTests {
    typealias Said = ActionTwoListsTests.Said

    /// The cases a sentence can say. A man's accusative reads as his genitive.
    enum Case: CaseIterable {
        case nominative, genitive, dative, accusative, instrumental
    }

    struct Person: Sendable {
        var name: String
        var forms: [Case: String]
    }

    struct Pair: Sendable, CustomTestStringConvertible {
        var man: Person
        var woman: Person
        var testDescription: String { man.name }

        /// `name`: the man's nominative; `stem`: what his other cases are built on ("Jank" of "Janek").
        init(_ name: String, _ stem: String) {
            let folded = stem.lowercased()
            let velar = folded.hasSuffix("k") || folded.hasSuffix("g")
            man = Person(
                name: name,
                forms: [
                    .nominative: name, .genitive: stem + "a", .dative: stem + "owi", .accusative: stem + "a",
                    .instrumental: stem + (velar ? "iem" : "em"),
                ])
            let genitive = velar || ["l", "j"].contains { folded.hasSuffix($0) } ? "i" : "y"
            var dative = stem + "ie"
            let softened = [("k", "ce"), ("g", "dze"), ("t", "cie"), ("d", "dzie"), ("r", "rze"), ("ł", "le")]
            if let (last, changed) = softened.first(where: { folded.hasSuffix($0.0) }) {
                dative = stem.dropLast(last.count) + changed
            } else if folded.hasSuffix("l") || folded.hasSuffix("j") {
                dative = stem + "i"
            } else if folded.hasSuffix("sz") || folded.hasSuffix("cz") || folded.hasSuffix("ż") {
                dative = stem + "y"
            }
            woman = Person(
                name: stem + "a",
                forms: [
                    .nominative: stem + "a", .genitive: stem + genitive, .dative: dative, .accusative: stem + "ę",
                    .instrumental: stem + "ą",
                ])
        }
    }

    /// One family per rule of the endings, the lost "e" and the soft stems: real and made-up.
    static let pairs: [Pair] = [
        // A hard consonant.
        .init("Zenon", "Zenon"), .init("Kryspin", "Kryspin"), .init("Adam", "Adam"), .init("Taziw", "Taziw"),
        .init("Gustaw", "Gustaw"), .init("Radosław", "Radosław"),
        // "-ek", which loses its "e".
        .init("Janek", "Jank"), .init("Olek", "Olk"), .init("Franek", "Frank"), .init("Bizek", "Bizk"),
        .init("Jacek", "Jack"), .init("Mutek", "Mutk"),
        // "-k" and "-g" that keep the stem.
        .init("Patryk", "Patryk"), .init("Mark", "Mark"), .init("Oleg", "Oleg"), .init("Tarog", "Tarog"),
        // "-ł", with and without the "e".
        .init("Paweł", "Pawł"), .init("Koweł", "Kowł"), .init("Michał", "Michał"),
        // "-r", after "d" with the "e".
        .init("Aleksander", "Aleksandr"), .init("Zander", "Zandr"), .init("Igor", "Igor"), .init("Piotr", "Piotr"),
        // "-t", "-d", "-l", "-sz", "-j".
        .init("Robert", "Robert"), .init("Balat", "Balat"), .init("Konrad", "Konrad"), .init("Rawod", "Rawod"),
        .init("Karol", "Karol"), .init("Daniel", "Daniel"), .init("Mateusz", "Mateusz"), .init("Borej", "Borej"),
        // The "e" falls and the consonant before it changes: "Maciek", "Maćka".
        .init("Maciek", "Maćk"), .init("Stasiek", "Staśk"), .init("Heniek", "Heńk"), .init("Józiek", "Jóźk"),
        .init("Bosiek", "Bośk"),
        // "-er", with and without the "e".
        .init("Kacper", "Kacpr"), .init("Sylwester", "Sylwestr"), .init("Roger", "Roger"),
    ]

    static func line(_ type: String, _ form: Case, _ word: String) -> String {
        switch type {
        case "event":
            switch form {
            case .nominative: "\(word) ustali termin przeglądu w piątek o 10."
            case .genitive: "Umówię przegląd dla \(word) w piątek o 10."
            case .dative: "Umówię \(word) przegląd w piątek o 10."
            case .accusative: "Zaproszę \(word) na przegląd w piątek o 10."
            case .instrumental: "Umówię przegląd z \(word) w piątek o 10."
            }
        case "task":
            switch form {
            case .nominative: "\(word) przygotuje ofertę."
            case .genitive: "Poproszę od razu \(word) o ofertę."
            case .dative: "Zlecę \(word) przygotowanie oferty."
            case .accusative: "Poproszę \(word) o ofertę."
            case .instrumental: "Ofertę przygotuję z \(word) razem."
            }
        default:
            switch form {
            case .nominative: "\(word) przygotuje ofertę."
            case .genitive: "Wyślę ofertę do \(word)."
            case .dative: "Wyślę ofertę \(word)."
            case .accusative: "Poinformuję \(word) mailem."
            case .instrumental: "Wyślę ofertę razem z \(word)."
            }
        }
    }

    /// A man's "-a" with no "do" or "dla" before it reads as the woman's nominative too: the words alone do not say
    /// that there are two. Every other word of the table says whom it is about.
    static func isCertain(_ type: String, _ form: Case, isMan: Bool) -> Bool {
        !isMan || form != .accusative && !(form == .genitive && type == "task")
    }

    static func said(_ type: String, _ form: Case, _ person: Person, written: String?) -> Said {
        let word = person.forms[form] ?? person.name
        var said = Said(text: line(type, form, word), people: [written ?? word], body: "Oferta.")
        if type == "event" {
            (said.date, said.phrase, said.time, said.hourPhrase) = ("2026-12-11", "w piątek", "10:00", "o 10")
        }
        return said
    }

    private static var isFull: Bool { ProcessInfo.processInfo.environment["LINTEL_NAMES_TABLE"] == "full" }

    private static var types: [String] { isFull ? ["mail", "event", "task"] : ["mail"] }

    /// One of the two, both and neither.
    private static func meetings(_ pair: Pair) -> [[String]] {
        [[pair.man.name], [pair.woman.name], [pair.man.name, pair.woman.name], ["Ola"]]
    }

    /// Everybody the cards of `said` hold or name.
    private static func spoken(_ found: [DetectedAction], _ type: String) -> Set<String> {
        let field = type == "event" ? "guests" : type == "task" ? "assignee" : "to"
        let names = found.reduce(into: Set<String>()) { spoken, card in
            spoken.formUnion(card.names(field))
            spoken.formUnion(card.content.flags.mergedPeople ?? [])
            spoken.formUnion(card.content.flags.leftOut ?? [])
            spoken.formUnion(card.content.flags.suggestedPeople ?? [])
            spoken.formUnion((card.content.flags.offeredPeople ?? []).map(\.name))
        }
        return Set(names.map(folded))
    }

    /// Without signs: a question built from a case has no "ł" to give back.
    private static func folded(_ name: String) -> String { ActionText.fullName(name).joined(separator: " ") }

    private static func shown(_ found: [DetectedAction], _ type: String) -> String {
        let field = type == "event" ? "guests" : type == "task" ? "assignee" : "to"
        return found.map {
            "[\($0.names(field)) two=\($0.content.flags.mergedPeople ?? []) "
                + "out=\($0.content.flags.leftOut ?? []) ready=\(ActionsEval.isReady($0))]"
        }.joined()
    }

    private static func shortest(_ list: [String]) -> String {
        list.sorted { $0.count < $1.count }.prefix(6).joined(separator: "\n")
    }

    @Test(arguments: pairs) func twoAlikeAreNeverOnAReadyCardAndBothAreNamed(_ pair: Pair) throws {
        var ready: [String] = []
        var lost: [String] = []
        /// Ready cards where one of the two words does not say whom it is about.
        var unclear = 0
        /// The woman of the certain word not named, beside such a word.
        var unclearLost = 0
        /// How the writer spells the man's and the woman's line; `nil`: the word of the sentence. An ordinary run
        /// takes each their own and the sentence's, in one order.
        let own: [(String?, String?)] = [(pair.man.name, pair.woman.name), (nil, nil)]
        let spellings =
            Self.isFull
            ? own + [(pair.man.name, pair.man.name), (pair.woman.name, pair.woman.name)] : own
        for type in Self.types {
            for meeting in Self.meetings(pair) {
                for his in Case.allCases {
                    for hers in Case.allCases {
                        for (first, second) in spellings {
                            var said = [
                                Self.said(type, his, pair.man, written: first),
                                Self.said(type, hers, pair.woman, written: second),
                            ]
                            // The same words for both say one thing, not two.
                            if said[0].text == said[1].text { continue }
                            for isTurned in Self.isFull ? [false, true] : [false] {
                                if isTurned { said.reverse() }
                                let found = try ActionTwoListsTests.actions(type, said, people: meeting)
                                let what = {
                                    "\(said.map { "\($0.text) \($0.people)" }) \(meeting) \(Self.shown(found, type))"
                                }
                                let spoken = Self.spoken(found, type)
                                // A copied case that is no nominative of the other is that person too.
                                func isNamed(_ person: Person, _ form: Case, beside other: Person) -> Bool {
                                    // "Markowi" is Mark's or Marek's: the words cannot tell.
                                    let names = [person.name] + (person.name == "Mark" ? ["Marek"] : [])
                                    return names.map(Self.folded).contains(where: spoken.contains)
                                        || person.forms[form].map {
                                            $0 != other.name && spoken.contains(Self.folded($0))
                                        } == true
                                }
                                let isReady = found.contains(where: ActionsEval.isReady)
                                let isHerNamed = isNamed(pair.woman, hers, beside: pair.man)
                                let isBothNamed = isHerNamed && isNamed(pair.man, his, beside: pair.woman)
                                guard Self.isCertain(type, his, isMan: true) else {
                                    unclear += isReady ? 1 : 0
                                    unclearLost += isHerNamed ? 0 : 1
                                    // Her word is certain all the same: no card is ready without her.
                                    if isReady, !isHerNamed { ready.append(what()) }
                                    continue
                                }
                                if isReady { ready.append(what()) }
                                if !isBothNamed { lost.append(what()) }
                            }
                        }
                    }
                }
            }
        }
        print("TABLE two \(pair.man.name): \(unclear) ready and \(unclearLost) unnamed beside an unclear word")
        #expect(ready.isEmpty, "\(pair.man.name) ready \(ready.count)\n\(Self.shortest(ready))")
        #expect(lost.isEmpty, "\(pair.man.name) lost \(lost.count)\n\(Self.shortest(lost))")
    }

    /// How the writer spells the two lines of one person: their own nominative, or the word of the sentence.
    private static func writers(_ name: String) -> [(String?, String?)] {
        isFull ? [(name, name), (name, nil), (nil, name), (nil, nil)] : [(name, name)]
    }

    /// One person in two cases: an ordinary declension is no question. Every case that asks is printed, so that two
    /// builds can be compared.
    @Test(arguments: pairs) func oneNameInTwoCasesIsOnePerson(_ pair: Pair) throws {
        var asked: [String] = []
        var count = 0
        for type in Self.types {
            for person in [pair.man, pair.woman] {
                for meeting in [[person.name], ["Ola"]] {
                    for one in Case.allCases {
                        for other in Case.allCases {
                            for (first, second) in Self.writers(person.name) {
                                let said = [
                                    Self.said(type, one, person, written: first),
                                    Self.said(type, other, person, written: second),
                                ]
                                if said[0].text == said[1].text { continue }
                                let found = try ActionTwoListsTests.actions(type, said, people: meeting)
                                count += 1
                                if found.count != 1 || !ActionsEval.isReady(found[0]) {
                                    asked.append(
                                        "\(person.name) \(type) \(one) \(other) \(meeting) "
                                            + "\(first == nil ? "copy" : "own") \(second == nil ? "copy" : "own")")
                                }
                            }
                        }
                    }
                }
            }
        }
        print("TABLE one person \(pair.man.name): \(asked.count) of \(count) ask")
        for line in asked { print("TABLE ask \(line)") }
    }
}
