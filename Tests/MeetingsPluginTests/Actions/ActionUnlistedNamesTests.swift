import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// Two alike names that stand on no list are two people by what the words say (decision of 2026-12-29), and the
/// cases of one name stay one person.
@Suite(.serialized)
struct ActionUnlistedNamesTests {
    private typealias Fixture = PipelineFixtures
    typealias Said = ActionTwoListsTests.Said

    /// SplitMix64: the same made-up names on every run.
    private struct Seeded: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
            return value ^ (value >> 31)
        }
    }

    static func actions(
        _ type: String, _ said: [Said], lines: [String]? = nil, people: [String], takenBack: String? = nil
    ) throws -> [DetectedAction] {
        try ActionTwoListsTests.actions(type, said, lines: lines, people: people, takenBack: takenBack)
    }

    static func field(_ type: String) -> String {
        type == "event" ? "guests" : type == "task" ? "assignee" : "to"
    }

    /// Everybody the cards still speak of: in a field, under the question, or named as left out.
    static func spokenOf(_ found: [DetectedAction], _ type: String) -> Set<String> {
        Set(
            found.flatMap {
                $0.names(field(type)) + ($0.content.flags.mergedPeople ?? []) + ($0.content.flags.leftOut ?? [])
            })
    }

    static func shown(_ found: [DetectedAction], _ type: String) -> String {
        found.map {
            "[\($0.evidence.quote): \($0.names(field(type))) two=\($0.content.flags.mergedPeople ?? []) "
                + "out=\($0.content.flags.leftOut ?? []) ready=\(ActionsEval.isReady($0))]"
        }
        .joined(separator: " ")
    }

    // MARK: Two alike names that are on no list

    struct Pair: Sendable, CustomTestStringConvertible {
        var man: String
        var woman: String
        /// "do Marcina", "Marcinowi", "z Marcinem"; "dla Marciny", "z Marciną", "Marcinę".
        var his: (genitive: String, dative: String, instrumental: String)
        var hers: (genitive: String, accusative: String, instrumental: String)
        var testDescription: String { man + "/" + woman }
    }

    /// Stems made at random with a fixed seed, and a few real ones: all end so that the woman's cases are regular.
    static let pairs: [Pair] = {
        var random = Seeded(state: 2912)
        var stems = ["Marcin", "Janusz", "Kryspin", "Zenon"]
        let openings = ["B", "D", "G", "L", "M", "R", "T", "W", "Z"]
        let vowels = ["a", "e", "i", "o", "u"]
        let middles = ["b", "d", "l", "r", "s", "z"]
        while stems.count < 12 {
            let stem =
                openings.randomElement(using: &random)! + vowels.randomElement(using: &random)!
                + middles.randomElement(using: &random)! + vowels.randomElement(using: &random)!
                + ["n", "m", "w"].randomElement(using: &random)!
            if !stems.contains(stem) { stems.append(stem) }
        }
        return stems.map { stem in
            let isHard = !stem.hasSuffix("sz")
            return Pair(
                man: stem, woman: stem + "a",
                his: (stem + "a", stem + "owi", stem + "em"),
                hers: (stem + (isHard ? "y" : "y"), stem + "ę", stem + "ą"))
        }
    }()

    static func sentences(_ type: String, _ pair: Pair) -> [(his: String, hers: String)] {
        switch type {
        case "mail":
            [
                ("Wyślę zdjęcia do \(pair.his.genitive).", "Wyślę zdjęcia dla \(pair.hers.genitive)."),
                ("Wyślę zdjęcia \(pair.his.dative).", "Wyślę zdjęcia do \(pair.hers.genitive)."),
            ]
        case "event":
            [
                (
                    "Umówię przegląd z \(pair.his.instrumental).",
                    "Umówię przegląd z \(pair.hers.instrumental)."
                ),
                // "Zaproszę Marcina" may be either of them, so the man is said after a preposition.
                (
                    "Umówię przegląd dla \(pair.his.genitive).",
                    "Zaproszę \(pair.hers.accusative) na przegląd."
                ),
            ]
        default: [("\(pair.man) przygotuje zdjęcia.", "\(pair.woman) przygotuje zdjęcia.")]
        }
    }

    @Test(arguments: pairs, ["mail", "event", "task"])
    func twoAlikeNamesAreNeverOneReadyCard(_ pair: Pair, _ type: String) throws {
        var wrong: [String] = []
        for (his, hers) in Self.sentences(type, pair) {
            // The writer spells them as they are, or both the man's way, or both the woman's.
            for written in [[pair.man, pair.woman], [pair.man, pair.man], [pair.woman, pair.woman]] {
                for meeting in [[pair.man], [pair.woman], [pair.man, pair.woman], ["Ola"]] {
                    let said = zip([his, hers], written).map { Said(text: $0, people: [$1], body: "Zdjęcia.") }
                    let found = try Self.actions(type, said, people: meeting)
                    let what = "\(his) \(hers) \(written) \(meeting) \(Self.shown(found, type))"
                    if found.count == 1, found.allSatisfy(ActionsEval.isReady) { wrong.append("ready " + what) }
                    if !Self.spokenOf(found, type).isSuperset(of: [pair.man, pair.woman]) {
                        wrong.append("lost " + what)
                    }
                }
            }
        }
        #expect(wrong.isEmpty, "\(wrong.count): \(wrong.prefix(4))")
    }

    @Test(arguments: pairs, ["mail", "event", "task"])
    func twoAlikeEnglishNamesAreNeverOneReadyCard(_ pair: Pair, _ type: String) throws {
        var wrong: [String] = []
        let line: (String) -> String = {
            type == "mail"
                ? "I'll send the photos to \($0)."
                : type == "event"
                    ? "I'll set up a review with \($0)." : "\($0) will prepare the photos."
        }
        for written in [[pair.man, pair.woman], [pair.man, pair.man], [pair.woman, pair.woman]] {
            for meeting in [[pair.man], [pair.woman], [pair.man, pair.woman], ["Ola"]] {
                let said = zip([line(pair.man), line(pair.woman)], written).map {
                    Said(text: $0, people: [$1], body: "Zdjęcia.")
                }
                let found = try Self.actions(type, said, people: meeting)
                let what = "\(written) \(meeting) \(Self.shown(found, type))"
                if found.count == 1, found.allSatisfy(ActionsEval.isReady) { wrong.append("ready " + what) }
                if !Self.spokenOf(found, type).isSuperset(of: [pair.man, pair.woman]) { wrong.append("lost " + what) }
            }
        }
        #expect(wrong.isEmpty, "\(wrong.count): \(wrong.prefix(4))")
    }

    @Test(arguments: pairs)
    func takingOneUnlistedBackLeavesTheOther(_ pair: Pair) throws {
        let lines = ["Wyślę ofertę \(pair.his.dative).", "Wyślę ofertę dla \(pair.hers.genitive)."]
        let said = zip(lines, [pair.man, pair.woman]).map { Said(text: $0, people: [$1], body: "Oferta.") }
        var wrong: [String] = []
        for (back, kept) in [
            ("Nie wyślę oferty \(pair.his.dative).", pair.woman),
            ("Nie wyślę oferty dla \(pair.hers.genitive).", pair.man),
        ] {
            for meeting in [[pair.man, pair.woman], [pair.man], [pair.woman], ["Ola"]] {
                let found = try Self.actions(
                    "mail", said, lines: lines + [back], people: meeting, takenBack: back)
                if !Self.spokenOf(found, "mail").contains(kept) {
                    wrong.append("\(back) \(meeting) \(Self.shown(found, "mail"))")
                }
            }
        }
        #expect(wrong.isEmpty, "\(wrong.count): \(wrong.prefix(4))")
    }

    // MARK: The cases of one name ask nothing new

    struct Name: Sendable, CustomTestStringConvertible {
        var nominative, genitive, dative, accusative, instrumental: String
        var testDescription: String { nominative }
    }

    static let names: [Name] = [
        ("Marcin", "Marcina", "Marcinowi", "Marcina", "Marcinem"),
        ("Paweł", "Pawła", "Pawłowi", "Pawła", "Pawłem"),
        ("Michał", "Michała", "Michałowi", "Michała", "Michałem"),
        ("Piotr", "Piotra", "Piotrowi", "Piotra", "Piotrem"),
        ("Tomek", "Tomka", "Tomkowi", "Tomka", "Tomkiem"),
        ("Marek", "Marka", "Markowi", "Marka", "Markiem"),
        ("Jacek", "Jacka", "Jackowi", "Jacka", "Jackiem"),
        ("Łukasz", "Łukasza", "Łukaszowi", "Łukasza", "Łukaszem"),
        ("Grzegorz", "Grzegorza", "Grzegorzowi", "Grzegorza", "Grzegorzem"),
        ("Andrzej", "Andrzeja", "Andrzejowi", "Andrzeja", "Andrzejem"),
        ("Rafał", "Rafała", "Rafałowi", "Rafała", "Rafałem"),
        ("Krzysztof", "Krzysztofa", "Krzysztofowi", "Krzysztofa", "Krzysztofem"),
        ("Adam", "Adama", "Adamowi", "Adama", "Adamem"),
        ("Jakub", "Jakuba", "Jakubowi", "Jakuba", "Jakubem"),
        ("Kuba", "Kuby", "Kubie", "Kubę", "Kubą"),
        ("Jerzy", "Jerzego", "Jerzemu", "Jerzego", "Jerzym"),
        ("Janek", "Janka", "Jankowi", "Janka", "Jankiem"),
        ("Staś", "Stasia", "Stasiowi", "Stasia", "Stasiem"),
        ("Ola", "Oli", "Oli", "Olę", "Olą"),
        ("Anna", "Anny", "Annie", "Annę", "Anną"),
        ("Ewa", "Ewy", "Ewie", "Ewę", "Ewą"),
        ("Marta", "Marty", "Marcie", "Martę", "Martą"),
        ("Magda", "Magdy", "Magdzie", "Magdę", "Magdą"),
        ("Agnieszka", "Agnieszki", "Agnieszce", "Agnieszkę", "Agnieszką"),
        ("Kasia", "Kasi", "Kasi", "Kasię", "Kasią"),
        ("Zofia", "Zofii", "Zofii", "Zofię", "Zofią"),
        ("Barbara", "Barbary", "Barbarze", "Barbarę", "Barbarą"),
        ("Olga", "Olgi", "Oldze", "Olgę", "Olgą"),
        ("Joanna", "Joanny", "Joannie", "Joannę", "Joanną"),
        ("Iza", "Izy", "Izie", "Izę", "Izą"),
    ].map { Name(nominative: $0.0, genitive: $0.1, dative: $0.2, accusative: $0.3, instrumental: $0.4) }

    static func forms(_ type: String, _ name: Name) -> [String] {
        switch type {
        case "mail":
            [
                "Wyślę zdjęcia do \(name.genitive).", "Wyślę zdjęcia \(name.dative).",
                "Wyślę zdjęcia dla \(name.genitive).", "\(name.dative) wyślę zdjęcia.",
            ]
        case "event":
            [
                "Umówię przegląd z \(name.instrumental).", "Zaproszę \(name.accusative) na przegląd.",
                "\(name.accusative) zaproszę na przegląd.", "Na przegląd zaproszę \(name.accusative).",
            ]
        default:
            [
                "\(name.nominative) przygotuje zdjęcia.", "Zdjęcia przygotuje \(name.nominative).",
                "Jednak \(name.nominative) przygotuje zdjęcia.",
            ]
        }
    }

    /// The writer gives the name as it is, or once as it was said.
    @Test(arguments: names, ["mail", "event", "task"])
    func theCasesOfOneNameAreOnePerson(_ name: Name, _ type: String) throws {
        let forms = Self.forms(type, name)
        var wrong: [String] = []
        for first in forms {
            for second in forms where second != first {
                let said = [first, second].map { Said(text: $0, people: [name.nominative], body: "Zdjęcia.") }
                let found = try Self.actions(type, said, people: [name.nominative, "Zenon"])
                if found.count != 1 || found.contains(where: { $0.content.flags.mergedPeople != nil }) {
                    wrong.append("\(first) \(second) \(Self.shown(found, type))")
                }
            }
        }
        #expect(wrong.isEmpty, "\(wrong.count): \(wrong.prefix(3))")
    }

    // MARK: A word that reads two ways never alone decides for one person

    /// The mail cards of these sentences, the writer spelling every name as `written`.
    private static func mails(
        _ said: [(String, [String])], meeting: [String], takenBack: String? = nil
    ) throws -> [DetectedAction] {
        try ActionTwoListsTests.actions(
            "mail", said.map { Said(text: $0.0, people: $0.1, body: "Oferta.") },
            lines: said.map(\.0) + (takenBack.map { [$0] } ?? []), people: meeting, takenBack: takenBack)
    }

    private static func isReady(_ found: [DetectedAction], naming name: String) -> Bool {
        found.contains { ActionsEval.isReady($0) && $0.names("to") == [name] }
    }

    @Test(arguments: [
        "Daniela zaproszę na demo.", "Daniela poproszę o ofertę.", "Umówię demo z Daniela.",
        "Ofertę wyślę za Daniela.", "Zaproszę Daniele na demo.",
    ])
    func aWordThatReadsTwoWaysIsNeverOneReadyCardBetweenTwoWhoAreHere(sentence: String) throws {
        for written in ["Daniel", "Daniela"] {
            let found = try Self.mails([(sentence, [written])], meeting: ["Daniel", "Daniela"])
            #expect(
                found.allSatisfy { !ActionsEval.isReady($0) }, "\(sentence) \(written): \(Self.shown(found, "mail"))")
        }
    }

    /// The other quote is certainly about one of the two, so that one is never lost to the word that reads two ways.
    @Test(arguments: [
        ("Daniela zaproszę na demo.", "Wyślę ofertę Danieli.", "Daniela", ["Daniel"]),
        ("Umówię demo z Daniela.", "Wyślę ofertę Danielowi.", "Daniel", ["Daniel", "Daniela"]),
        ("Umówię demo z Marcina.", "Wyślę ofertę Marcinowi.", "Marcin", ["Marcin"]),
        ("Marcina zaproszę na demo.", "Wyślę ofertę Marcinowi.", "Marcin", ["Marcin"]),
    ])
    func theCertainQuoteKeepsItsPerson(first: String, second: String, certain: String, meeting: [String]) throws {
        for written in [certain, meeting.last ?? certain] {
            let found = try Self.mails([(first, [written]), (second, [written])], meeting: meeting)
            #expect(Self.spokenOf(found, "mail").contains(certain), "\(first) \(written): \(Self.shown(found, "mail"))")
        }
    }

    /// Three mentions: the middle word reads two ways, the others are certain and name two people.
    @Test(arguments: ["Zaproszę Marcina na demo.", "Umówię demo z Marcina."])
    func aDoubtfulMentionDoesNotJoinTwoPeople(sentence: String) throws {
        for order in [[0, 1, 2], [1, 0, 2], [2, 0, 1], [0, 2, 1]] {
            let said = [
                (sentence, ["Marcin"]), ("Wyślę ofertę Marcinowi.", ["Marcin"]),
                ("Wyślę ofertę dla Marciny.", ["Marcina"]),
            ]
            let found = try Self.mails(order.map { said[$0] }, meeting: ["Marcin"])
            let spoken = Self.spokenOf(found, "mail")
            #expect(spoken.isSuperset(of: ["Marcin", "Marcina"]), "\(order): \(Self.shown(found, "mail"))")
            #expect(found.allSatisfy { !ActionsEval.isReady($0) }, "\(order): \(Self.shown(found, "mail"))")
        }
    }

    /// The writer's spelling is not the words'.
    @Test(arguments: [
        ("Wyślę zdjęcia dla Zenony.", "Zenon", "Zenona"),
        ("Wyślę zdjęcia Zenonowi.", "Zenona", "Zenon"),
        ("Wyślę zdjęcia z Kryspiną dla Kryspiny.", "Kryspin", "Kryspina"),
        ("I will send the photos to Zenona.", "Zenon", "Zenona"),
        // Beside a second woman's form on the list ("Simone", "Danielle"), "-ą" is still no man's case.
        ("Wyślę zdjęcia z Simoną.", "Simon", "Simona"),
        ("Wyślę zdjęcia z Danielą.", "Daniel", "Daniela"),
    ])
    func theWordsNameAnotherThanTheWriter(sentence: String, written: String, said: String) throws {
        let found = try Self.mails([(sentence, [written])], meeting: [written])
        #expect(!Self.isReady(found, naming: written), "\(sentence): \(Self.shown(found, "mail"))")
        #expect(Self.spokenOf(found, "mail").contains(said), "\(sentence): \(Self.shown(found, "mail"))")
    }

    // MARK: Who the words say something is from is not whom it is for

    @Test(arguments: [
        ("Wyślę Danieli ofertę od Daniela.", "Daniela"), ("Wyślę Marcinowi ofertę od Marciny.", "Marcin"),
        ("Od Zenona mam ofertę i wyślę ją Zenonie.", "Zenona"),
    ])
    func theOneItComesFromIsNotAskedAbout(sentence: String, addressee: String) throws {
        let found = try Self.mails([(sentence, [addressee]), (sentence, [addressee])], meeting: [addressee])
        #expect(Self.spokenOf(found, "mail") == [addressee], "\(sentence): \(Self.shown(found, "mail"))")
    }

    // MARK: A withdrawal takes off only whom it is certainly about

    struct Two: Sendable {
        var goes, stays: String
        var dative, genitive: (String, String)
    }

    static let twos = [
        Two(goes: "Marcin", stays: "Marcina", dative: ("Marcinowi", "Marcinie"), genitive: ("Marcina", "Marciny")),
        Two(goes: "Marcina", stays: "Marcin", dative: ("Marcinie", "Marcinowi"), genitive: ("Marciny", "Marcina")),
        Two(goes: "Daniel", stays: "Daniela", dative: ("Danielowi", "Danieli"), genitive: ("Daniela", "Danieli")),
        Two(goes: "Daniela", stays: "Daniel", dative: ("Danieli", "Danielowi"), genitive: ("Danieli", "Daniela")),
        Two(goes: "Zenon", stays: "Zenona", dative: ("Zenonowi", "Zenonie"), genitive: ("Zenona", "Zenony")),
        Two(goes: "Tomek", stays: "Ola", dative: ("Tomkowi", "Oli"), genitive: ("Tomka", "Oli")),
    ]

    private static func expectStays(_ two: Two, _ found: [DetectedAction], _ what: String) {
        #expect(spokenOf(found, "mail").contains(two.stays), "\(what): \(shown(found, "mail"))")
        #expect(found.allSatisfy { !ActionsEval.isReady($0) }, "\(what): \(shown(found, "mail"))")
    }

    @Test(arguments: twos)
    func theOtherMatterStaysAndAsks(two: Two) throws {
        let cards = [
            ("Wyślę ofertę dla \(two.genitive.0).", [two.goes]),
            ("Wyślę ofertę dla \(two.genitive.1).", [two.stays]),
        ]
        let list = [("Wyślę ofertę dla \(two.genitive.0) i dla \(two.genitive.1).", [two.goes, two.stays])]
        let backs = [
            "Nie wyślę oferty \(two.dative.0), tylko \(two.dative.1) tak.",
            "\(two.dative.0) nie wyślę oferty, ale \(two.dative.1) tak.",
            "Oferty dla \(two.genitive.0) nie wyślę, ale dla \(two.genitive.1) tak.",
            "Jednak nie wyślę oferty \(two.dative.0).",
        ]
        for said in [cards, list] {
            for back in backs {
                let found = try Self.mails(said, meeting: [two.goes, two.stays], takenBack: back)
                Self.expectStays(two, found, "\(said.count) \(back)")
            }
        }
    }

    /// A short meeting in English: the language of a sentence is its own.
    @Test(arguments: [
        ("Marcin", "Marcina"), ("Marcina", "Marcin"), ("Daniel", "Daniela"), ("Zenon", "Zenona"), ("Tom", "Ola"),
    ])
    func anEnglishWithdrawalOfOneLeavesTheOther(goes: String, stays: String) throws {
        let two = Two(goes: goes, stays: stays, dative: (goes, stays), genitive: (goes, stays))
        let cards = [("Offer to \(goes).", [goes]), ("Offer to \(stays).", [stays])]
        let list = [("Offer to \(goes) and \(stays).", [goes, stays])]
        let backs = [
            "I won't send the offer to \(goes) after all.", "Not \(goes), no offer for \(goes).",
            "I won't send \(goes) the offer, but \(stays) still gets it.",
        ]
        for said in [cards, list] {
            for back in backs {
                let found = try Self.mails(said, meeting: [goes, stays], takenBack: back)
                Self.expectStays(two, found, "\(said.count) \(back)")
            }
        }
    }

    /// The same first name alone and with a surname on one list are two entries, and two people.
    @Test func aNameBesideItselfWithASurnameIsTwoOnOneList() {
        let lists: [[Set<String>]] = [[["marcin"], ["marcin", "nowak"]]]
        #expect(!ActionNames.areSame(["marcin"], ["marcin", "nowak"], apart: lists))
        #expect(ActionNames.areSame(["marcin"], ["marcin", "nowak"], apart: []))
    }

    /// The writer lists one name under the withdrawal, or gives its sentence as a promise to the other one too.
    @Test(arguments: twos, [false, true])
    func theOtherStaysWhateverTheWriterListsUnderTheWithdrawal(two: Two, isPromisedAgain: Bool) throws {
        let promises = [
            ("Wyślę ofertę dla \(two.genitive.0).", two.goes), ("Wyślę ofertę dla \(two.genitive.1).", two.stays),
        ]
        let back = "Nie wyślę oferty \(two.dative.0), tylko \(two.dative.1) tak."
        let document = Fixture.document(
            (promises.map(\.0) + [back]).map { (Fixture.marta, $0) },
            speakers: ActionTwoListsTests.speakers([two.goes, two.stays]))
        var actions = promises.map {
            Fixture.action("mail", "google", String($0.0.dropLast()), title: "Oferta", ["to": [$0.1]])
        }
        if isPromisedAgain {
            actions.append(
                Fixture.action("mail", "google", String(back.dropLast()), title: "Oferta", ["to": [two.stays]]))
        }
        for listed in [two.goes, two.stays] {
            var withdrawal = Fixture.withdrawal("mail", "Oferta", String(back.dropLast()))
            withdrawal["to"] = [listed]
            let found = try Fixture.pipeline(document, guests: ActionTwoListsTests.guests([two.goes, two.stays]))
                .detect([Fixture.answer(actions, withdrawals: [withdrawal])]).actions
            #expect(Self.spokenOf(found, "mail").contains(two.stays), "\(listed): \(Self.shown(found, "mail"))")
        }
    }

    /// "Janie" after "oferty" may be Jan or Jana, so it takes nothing off Jan, also with neither in the meeting.
    @Test func aWordThatReadsTwoWaysTakesNothingBack() throws {
        let found = try Self.mails(
            [("Wyślę ofertę Janowi.", ["Jan"])], meeting: ["Ola"], takenBack: "Nie wyślę oferty Janie.")
        #expect(found.flatMap { $0.names("to") } == ["Jan"], "\(Self.shown(found, "mail"))")
    }

    /// The one who is here says a doubtful word, but not against the writer: then the card asks and names both.
    @Test(arguments: [("Daniel", "Daniela"), ("Daniela", "Daniel")])
    func aDoubtfulWordAgainstTheWriterAsks(here: String, written: String) throws {
        let found = try Self.mails([("Daniela zaproszę na demo.", [written])], meeting: [here])
        #expect(found.allSatisfy { !ActionsEval.isReady($0) }, "\(Self.shown(found, "mail"))")
        #expect(Self.spokenOf(found, "mail").isSuperset(of: [here, written]), "\(Self.shown(found, "mail"))")
        let honest = try Self.mails([("Daniela zaproszę na demo.", [here])], meeting: [here])
        #expect(Self.isReady(honest, naming: here), "\(Self.shown(honest, "mail"))")
    }

    /// The writer spells the man twice: the woman of the second quote is not lost behind his name.
    @Test func theWomanOfTheSecondQuoteIsNotLostBehindTheMansName() throws {
        let said = ["Umówię przegląd z Danielem w piątek o 10.", "Umówię przegląd z Danielą w piątek o 10."].map {
            Said(
                text: $0, people: ["Daniel"], body: "Przegląd.", date: "2026-12-11", phrase: "w piątek",
                time: "10:00", hourPhrase: "o 10")
        }
        let found = try ActionTwoListsTests.actions("event", said, people: ["Daniela"])
        #expect(Self.spokenOf(found, "event").contains("Daniela"), "\(Self.shown(found, "event"))")
    }

    /// After a preposition of the genitive "Daniela" is Daniel, with both in the meeting.
    @Test(arguments: ["do", "dla", "u", "na", "po", "obok", "koło", "według"])
    func afterAPrepositionOfTheGenitiveTheNameIsTheMans(lead: String) throws {
        let line = "Wyślę ofertę \(lead) Daniela."
        let his = try Self.mails([(line, ["Daniel"])], meeting: ["Daniel", "Daniela"])
        #expect(Self.isReady(his, naming: "Daniel"), "\(Self.shown(his, "mail"))")
        let hers = try Self.mails([(line, ["Daniela"])], meeting: ["Daniel", "Daniela"])
        #expect(!Self.isReady(hers, naming: "Daniela"), "\(Self.shown(hers, "mail"))")
    }

    // MARK: In English two different words are two people

    @Test(arguments: [("Kate", "Katie"), ("Dan", "Daniel"), ("Jen", "Jennifer"), ("Sam", "Samantha")])
    func aShortAndALongNameAreTwoPeople(short: String, long: String) throws {
        let lines = ["I will send the offer to \(short).", "I will send the offer to \(long)."]
        for written in [[short, long], [short, short], [long, long]] {
            let said = zip(lines, written).map { ($0, [$1]) }
            let found = try Self.mails(said, meeting: [long])
            #expect(
                Self.spokenOf(found, "mail").isSuperset(of: [short, long]), "\(written): \(Self.shown(found, "mail"))"
            )
            #expect(found.allSatisfy { !ActionsEval.isReady($0) }, "\(written): \(Self.shown(found, "mail"))")
        }
    }

    @Test func theSameSurnamePointsToOnePerson() throws {
        let found = try Self.mails(
            [
                ("I will send the offer to Kate Smith.", ["Kate Smith"]),
                ("I will send the offer to Katie Smith.", ["Katie Smith"]),
            ], meeting: ["Kate Smith"])
        #expect(found.count == 1 && found.allSatisfy { $0.content.flags.mergedPeople == nil }, "\(found)")
    }

    @Test(arguments: [
        ("Marc", "I will send the offer to Marc in March."), ("Dan", "I will send Dan the offer and the data."),
        ("Jun", "I will send the offer to Jun in June."), ("Kate", "Kate, I will send the offer to Kate."),
    ])
    func oneNameSaidInEnglishIsOnePerson(name: String, line: String) throws {
        let found = try Self.mails([(line, [name]), (line, [name])], meeting: [name])
        #expect(Self.isReady(found, naming: name), "\(line): \(Self.shown(found, "mail"))")
    }

    /// One sentence for each of two alike people; the writer spells the same one for both, so the guard takes a name
    /// off the field or cannot confirm it (brief of 2026-12-29).
    struct TakenOff: Sendable, CustomTestStringConvertible {
        var type, his, hers, man, woman: String
        var testDescription: String { "\(type) \(his) \(hers)" }
    }

    static let takenOff: [TakenOff] = [
        .init(
            type: "mail", his: "Wyślę ofertę do Daniela.", hers: "Wyślę ofertę do Danieli.", man: "Daniel",
            woman: "Daniela"),
        .init(
            type: "event", his: "Umówię przegląd z Danielem w piątek o 10.",
            hers: "Umówię przegląd z Danielą w piątek o 10.", man: "Daniel", woman: "Daniela"),
        .init(
            type: "task", his: "Daniel przygotuje ofertę.", hers: "Daniela przygotuje ofertę.", man: "Daniel",
            woman: "Daniela"),
        .init(
            type: "mail", his: "I will send the offer to Simon.", hers: "I will send the offer to Simone.",
            man: "Simon", woman: "Simone"),
        .init(
            type: "event", his: "I will set up the review with Simon on Friday at 10.",
            hers: "I will set up the review with Simone on Friday at 10.", man: "Simon", woman: "Simone"),
        .init(
            type: "task", his: "Simon will prepare the offer.", hers: "Simone will prepare the offer.",
            man: "Simon", woman: "Simone"),
        .init(
            type: "mail", his: "Wyślę ofertę do Aleksandra.", hers: "Wyślę ofertę do Aleksandry.",
            man: "Aleksander", woman: "Aleksandra"),
        .init(
            type: "event", his: "Umówię przegląd z Aleksandrem w piątek o 10.",
            hers: "Umówię przegląd z Aleksandrą w piątek o 10.", man: "Aleksander", woman: "Aleksandra"),
    ]

    private static func line(_ type: String, _ text: String, _ written: String) -> Said {
        var said = Said(text: text, people: [written], body: "Oferta.")
        if type == "event" {
            (said.date, said.phrase, said.time, said.hourPhrase) = ("2026-12-11", "w piątek", "10:00", "o 10")
        }
        return said
    }

    private static func everybody(_ found: [DetectedAction], _ type: String) -> Set<String> {
        let field = type == "event" ? "guests" : type == "task" ? "assignee" : "to"
        return found.reduce(into: Set<String>()) { spoken, card in
            spoken.formUnion(card.names(field))
            spoken.formUnion(card.content.flags.mergedPeople ?? [])
            spoken.formUnion(card.content.flags.leftOut ?? [])
            spoken.formUnion(card.content.flags.suggestedPeople ?? [])
        }
    }

    @Test(arguments: takenOff) func whomTheGuardTookOffIsNamedToo(_ row: TakenOff) throws {
        for meeting in [[row.man], [row.woman], [row.man, row.woman], ["Ola"]] {
            for written in [row.man, row.woman] {
                let said = [Self.line(row.type, row.his, written), Self.line(row.type, row.hers, written)]
                for turned in [said, said.reversed()] {
                    let found = try ActionTwoListsTests.actions(row.type, Array(turned), people: meeting)
                    let spoken = Self.everybody(found, row.type)
                    #expect(
                        spoken.isSuperset(of: [row.man, row.woman]),
                        "\(meeting) writer \(written): \(Self.shown(found, row.type))")
                    #expect(!found.contains(where: ActionsEval.isReady), "\(meeting) \(written)")
                }
            }
        }
    }

    /// Taking one of the two back leaves the other named, whoever the writer spelled.
    @Test(arguments: [
        ("Daniel", "Daniela", "Wyślę ofertę do Daniela.", "Wyślę ofertę do Danieli.", "Nie wyślę oferty Danieli."),
        (
            "Simon", "Simone", "I will send the offer to Simon.", "I will send the offer to Simone.",
            "I will not send the offer to Simone."
        ),
    ]) func theOneNotTakenBackIsStillNamed(
        _ man: String, _ woman: String, _ his: String, _ hers: String, _ back: String
    ) throws {
        for meeting in [[man], [woman], [man, woman], ["Ola"]] {
            for written in [man, woman] {
                let said = [Self.line("mail", his, written), Self.line("mail", hers, written)]
                let found = try ActionTwoListsTests.actions(
                    "mail", said, lines: [his, hers, back], people: meeting, takenBack: back)
                #expect(
                    Self.everybody(found, "mail").contains(man),
                    "\(meeting) writer \(written): \(Self.shown(found, "mail"))")
                #expect(!found.contains(where: ActionsEval.isReady), "\(meeting) \(written)")
            }
        }
    }

    /// Two people whose cases lose an "e" or change the consonant: each sentence says its own (brief of 2026-12-29).
    struct Lost: Sendable, CustomTestStringConvertible {
        var type, his, hers, man, woman: String
        var meeting: [String] = ["Ola"]
        var testDescription: String { "\(type) \(his) \(hers)" }
    }

    static let lost: [Lost] = [
        .init(
            type: "mail", his: "Wyślę ofertę do Janka.", hers: "Wyślę ofertę do Janki.", man: "Janek",
            woman: "Janka"),
        .init(
            type: "mail", his: "Wyślę ofertę razem z Olkiem.", hers: "Wyślę ofertę do Olki.", man: "Olek",
            woman: "Olka"),
        .init(
            type: "mail", his: "Wyślę ofertę Maćkowi.", hers: "Wyślę ofertę Maćce.", man: "Maciek",
            woman: "Maćka"),
        .init(
            type: "mail", his: "Wyślę ofertę do Kacpra.", hers: "Wyślę ofertę Kacprze.", man: "Kacper",
            woman: "Kacpra"),
        .init(
            type: "mail", his: "Wyślę ofertę Aleksandrowi.", hers: "Wyślę ofertę Aleksandrze.",
            man: "Aleksander", woman: "Aleksandra"),
        .init(
            type: "mail", his: "Poinformuję Zenona mailem.", hers: "Wyślę ofertę Zenonie.", man: "Zenon",
            woman: "Zenona"),
    ]

    @Test(arguments: lost) func aLostVowelDoesNotMakeTwoPeopleOne(_ row: Lost) throws {
        for meeting in [[row.man], [row.woman], [row.man, row.woman], ["Ola"]] {
            for writers in [(row.man, row.man), (row.man, row.woman), (row.woman, row.woman)] {
                let said = [
                    Self.line(row.type, row.his, writers.0), Self.line(row.type, row.hers, writers.1),
                ]
                for turned in [said, said.reversed()] {
                    let found = try ActionTwoListsTests.actions(row.type, Array(turned), people: meeting)
                    let spoken = Set(Self.everybody(found, row.type).map(ActionText.fullName))
                    let her = ActionText.fullName(row.woman)
                    #expect(spoken.contains(her), "\(meeting) \(writers): \(Self.shown(found, row.type))")
                    // The man's accusative reads as her nominative: only who is named is certain then.
                    if row.his.hasPrefix("Poinformuję") { continue }
                    #expect(
                        spoken.contains(ActionText.fullName(row.man)),
                        "\(meeting) \(writers): \(Self.shown(found, row.type))")
                    #expect(!found.contains(where: ActionsEval.isReady), "\(meeting) \(writers)")
                }
            }
        }
    }

    /// The woman of the certain word is not behind the man of the meeting.
    @Test func theManOfTheMeetingDoesNotStandForHer() throws {
        let said = [
            Self.line("task", "Poproszę od razu Zenona o ofertę.", "Zenona"),
            Self.line("task", "Zlecę Zenonie przygotowanie oferty.", "Zenonie"),
        ]
        let found = try ActionTwoListsTests.actions("task", said, people: ["Zenon"])
        #expect(!found.contains(where: ActionsEval.isReady), "\(Self.shown(found, "task"))")
        #expect(Self.everybody(found, "task").contains("Zenona"), "\(Self.shown(found, "task"))")
    }

    /// One person in two cases stays one, also where the writer copies the words.
    @Test(arguments: [
        ("Marcin", "Wyślę ofertę Marcinowi.", "Marcinowi", "Poinformuję Marcina mailem.", "Marcina"),
        ("Maciek", "Wyślę ofertę do Maćka.", "Maćka", "Wyślę ofertę Maćkowi.", "Maćkowi"),
        ("Kacper", "Wyślę ofertę do Kacpra.", "Kacpra", "Wyślę ofertę Kacprowi.", "Kacprowi"),
        ("Jacka", "Wyślę ofertę do Jacki.", "Jacki", "Poinformuję Jackę mailem.", "Jackę"),
    ]) func copiedCasesOfOnePersonAreOneCard(
        _ name: String, _ first: String, _ one: String, _ second: String, _ other: String
    ) throws {
        for meeting in [[name], ["Ola"]] {
            let said = [Self.line("mail", first, one), Self.line("mail", second, other)]
            let found = try ActionTwoListsTests.actions("mail", said, people: meeting)
            #expect(found.count == 1, "\(meeting): \(Self.shown(found, "mail"))")
            // "Jacki" is no form of "Jacka" to the name rules (the ending of an adjectival surname), so beside a
            // Jacka of the meeting the quotes can mean two people and the card asks (decision 200).
            let asks = meeting == ["Jacka"]
            #expect(found.allSatisfy { ActionsEval.isReady($0) != asks }, "\(meeting): \(Self.shown(found, "mail"))")
        }
    }
}
