import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// A card made of mentions whose lists of people differ (decision of 2026-12-29): its people field has only who is on
/// every list, it asks whether these are two things and names everybody, and it is never ready. Every case goes the
/// whole way. Every sentence is made up.
@Suite(.serialized)
struct ActionTwoListsTests {
    private typealias Fixture = PipelineFixtures

    /// One action the writer makes, of the line of the same text unless it is given other lines.
    struct Said: Sendable {
        var text: String
        var people: [String]
        var body = ""
        var date: String?
        var phrase: String?
        var time: String?
        var hourPhrase: String?
        /// The day of a mail or a task; an event has `date`.
        var due: String?
    }

    struct Card: Equatable, CustomStringConvertible {
        var people: [String]
        /// The day, or the day and hour, in Warsaw; empty for none.
        var when: String = ""
        var body: String
        /// Everybody the question whether these are two things names; `nil` where it is not asked.
        var warned: [String]?
        /// It asks whether it still holds.
        var stillHolds = false
        /// It says that somebody was left out, and names these.
        var leftOut: [String]?

        var description: String {
            "\(people) [\(when)] '\(body)' warned \(warned.map { "\($0)" } ?? "-")"
                + (stillHolds ? " still holds?" : "") + (leftOut.map { " left out \($0)" } ?? "")
        }
    }

    private static let names = ["Tomek", "Ola", "Tom", "Anna", "Darek", "Iga"]
    static func speakers(_ people: [String]) -> [MeetingDocument.Speaker] {
        [.init(id: 1, label: "Marta", isSelf: true, channel: .mic)]
            + people.enumerated().map {
                .init(id: Int64($0.offset + 2), label: $0.element, isSelf: false, channel: .system)
            }
    }
    static func guests(_ people: [String]) -> [ActionGuard.Guest] {
        people.map { name in
            let address = name.lowercased().replacingOccurrences(of: " ", with: ".")
            return ActionGuard.Guest(name: name, address: address + "@firma.example")
        }
    }

    /// `people`: who is in the meeting besides Marta, where it is not the usual six.
    static func actions(
        _ type: String, _ said: [Said], lines: [String]? = nil, people: [String]? = nil, takenBack: String? = nil
    ) throws -> [DetectedAction] {
        let here = people ?? names
        let document = Fixture.document(
            (lines ?? said.map(\.text)).map { (Fixture.marta, $0) }, speakers: speakers(here))
        let actions = said.map { line in
            var more: [String: Any] = ["text": line.body]
            if type == "event" {
                more["participants"] = line.people
                more["date"] = line.date
                more["time"] = line.time
                more["time_phrase"] = line.hourPhrase
                more["duration_min"] = 30
            } else if type == "task" {
                more["assignee"] = line.people.first
            } else {
                more["to"] = line.people
            }
            if type != "event" { more["due"] = line.due }
            more["date_phrase"] = line.phrase
            let target = type == "task" ? "jira" : type == "message" ? "slack" : "google"
            return Fixture.action(type, target, String(line.text.dropLast()), title: "Oferta", more)
        }
        let withdrawals = takenBack.map { [Fixture.withdrawal(type, "Oferta", String($0.dropLast()))] } ?? []
        return try Fixture.pipeline(document, guests: guests(here))
            .detect([Fixture.answer(actions, withdrawals: withdrawals)]).actions
    }

    private static func card(_ action: DetectedAction) -> Card {
        let isEvent = action.content.kind == .event
        func hour(_ start: Date) -> String {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = Fixture.warsaw
            let parts = calendar.dateComponents([.month, .day, .hour], from: start)
            return "\(parts.day ?? 0).\(parts.month ?? 0) \(parts.hour ?? 0):00"
        }
        // An event whose length nobody said has a start alone.
        var when = ""
        switch action.value("when") {
        case .timeRange(let range)?: when = hour(range.start)
        case .date(.dateTime(let start))?: when = hour(start)
        case .date?: when = "day"
        default: break
        }
        var body = ""
        if case .longText(let text)? = action.value(isEvent ? "description" : "body") { body = text }
        let flags = action.content.flags
        return Card(
            people: action.names(isEvent ? "guests" : "to"), when: when, body: body, warned: flags.mergedPeople,
            stillHolds: flags.withdrawalReported, leftOut: flags.leftOut)
    }

    private static func cards(_ type: String, _ said: [Said], lines: [String]? = nil) throws -> [Card] {
        try actions(type, said, lines: lines).map(card)
    }

    // MARK: Two things said one after the other stay two cards, each with its own

    @Test func twoMailsAreTwoCardsEachWithItsOwnPeopleAndText() throws {
        let found = try Self.cards(
            "mail",
            [
                Said(text: "Wyślę ofertę Tomkowi i Oli.", people: ["Tomek", "Ola"], body: "Oferta dla obojga."),
                Said(text: "W osobnym mailu wyślę ofertę wyłącznie Tomkowi.", people: ["Tomek"], body: "Dla Tomka."),
            ])
        #expect(
            found == [
                Card(
                    people: ["Tomek", "Ola"], body: "Oferta dla obojga.", warned: ["Tomek", "Ola"], stillHolds: true),
                Card(people: ["Tomek"], body: "Dla Tomka.", stillHolds: true),
            ])
    }

    @Test func inEnglishToo() throws {
        let found = try Self.cards(
            "mail",
            [
                Said(text: "I'll send the offer to Tom.", people: ["Tom"], body: "The offer for Tom."),
                Said(
                    text: "As Tom requested, I'll also send the offer to Anna in a separate email.", people: ["Anna"],
                    body: "The offer for Anna."),
            ])
        #expect(
            found == [
                Card(people: ["Tom"], body: "The offer for Tom.", stillHolds: true),
                Card(people: ["Anna"], body: "The offer for Anna.", warned: ["Tom", "Anna"], stillHolds: true),
            ])
    }

    private static let friday = Said(
        text: "Umówię przegląd z Darkiem w piątek o 10.", people: ["Darek"], body: "Przegląd z Darkiem.",
        date: "2026-12-11", phrase: "w piątek", time: "10:00", hourPhrase: "o 10")

    @Test(arguments: [
        ("Na prośbę Darka umówię też przegląd z Igą.", "Przegląd z Igą."),
        ("Na ten przegląd zaproszę też Igę.", "Zaproszenie dla Igi."),
    ])
    func anEventForSomebodyElseTakesNoDayAndNoGuest(text: String, body: String) throws {
        let found = try Self.cards("event", [Self.friday, Said(text: text, people: ["Iga"], body: body)])
        // A quote that names Darek too makes its card ask about both (decision 200).
        let warned = text.contains("Darka") ? ["Darek", "Iga"] : nil
        #expect(
            found == [
                Card(people: ["Darek"], when: "11.12 10:00", body: "Przegląd z Darkiem.", stillHolds: true),
                Card(people: ["Iga"], body: body, warned: warned, stillHolds: true),
            ])
    }

    // MARK: One sentence, two days: each card has its own list alone

    @Test(arguments: [false, true]) func oneQuoteWithTwoDaysTakesNoListAcross(_ isEnglish: Bool) throws {
        let line =
            isEnglish
            ? "I'll send the offer to Tom and Anna on Friday and on Monday."
            : "Wyślę ofertę Tomkowi i Oli w piątek i w poniedziałek."
        let (both, one) = isEnglish ? (["Tom", "Anna"], ["Tom"]) : (["Tomek", "Ola"], ["Tomek"])
        let (friday, monday) = isEnglish ? ("on Friday", "on Monday") : ("w piątek", "w poniedziałek")
        for swapped in [false, true] {
            let found = try Self.cards(
                "mail",
                [
                    Said(text: line, people: swapped ? one : both, body: "Oferta.", phrase: friday, due: "2026-12-11"),
                    Said(text: line, people: swapped ? both : one, body: "Oferta.", phrase: monday, due: "2026-12-14"),
                ], lines: [line])
            #expect(found.count == 2, "\(found)")
            #expect(Set(found.map(\.people)) == [both, one], "\(found)")
            // Neither takes the other's list; both ask about the two their quote names (decision 200).
            #expect(found.allSatisfy { $0.stillHolds && $0.warned == both }, "\(found)")
        }
    }

    // MARK: Mentions put together at random, with two days and a first name two people carry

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

    /// What a mention puts in the field on its own is the measure: nobody comes from nowhere, nobody stands on more
    /// cards than there are mentions that put them there, and no card is ready where the mentions differ. With two
    /// days, a correction to somebody else, a promise taken back, a name two people carry and a pair of names.
    @Test func noCardTakesAPersonFromAnotherMention() throws {
        let environment = ProcessInfo.processInfo.environment
        var random = Seeded(state: environment["LINTEL_LISTS_SEED"].flatMap(UInt64.init) ?? 1229)
        let count = environment["LINTEL_LISTS_STORIES"].flatMap(Int.init) ?? 300
        var failures: [String: [String]] = [:]
        for _ in 0..<count {
            let isEnglish = Bool.random(using: &random)
            let type = ["mail", "mail", "mail", "event", "task"][Int.random(in: 0..<5, using: &random)]
            let here =
                (isEnglish ? ["Tom Fox", "Tom Reed", "Anna", "Kate"] : ["Tomek Lis", "Tomek Nowak", "Ola", "Kuba"])
                + ["Daniel", "Daniela"]
            let pool =
                (isEnglish
                    ? [("Tom Fox", "Tom Fox"), ("Tom", "Tom"), ("Anna", "Anna"), ("Kate", "Kate")]
                    : [("Tomek Lis", "Tomkowi Lisowi"), ("Tomek", "Tomkowi"), ("Ola", "Oli"), ("Kuba", "Kubie")])
                + (isEnglish
                    ? [("Daniel", "Daniel"), ("Daniela", "Daniela")]
                    : [("Daniel", "Danielowi"), ("Daniela", "Danieli")])
            let days =
                isEnglish
                ? [("2026-12-11", "on Friday"), ("2026-12-14", "on Monday")]
                : [("2026-12-11", "w piątek"), ("2026-12-14", "w poniedziałek")]
            func line(_ people: [(String, String)], _ used: [Int], opener: String = "") -> String {
                let who = people.map(\.1).joined(separator: isEnglish ? " and " : " i ")
                let when = used.map { " " + days[$0].1 }.joined(separator: isEnglish ? " and" : " i")
                let what = isEnglish ? "I'll send the offer to " : "Wyślę ofertę "
                return opener + what + who + when + "."
            }
            func someone(_ size: Int) -> [(String, String)] {
                Array(pool.shuffled(using: &random).prefix(type == "task" ? 1 : size))
            }
            func day() -> Int? {
                Int.random(in: 0..<2, using: &random) == 0 ? nil : Int.random(in: 0..<2, using: &random)
            }
            // Two proposals, of one sentence or of two; the second list is often a part of the first.
            var mentions = [(people: someone(Int.random(in: 1...2, using: &random)), day: day())]
            let part = Array(mentions[0].people.shuffled(using: &random).prefix(1))
            mentions.append(
                (
                    people: Bool.random(using: &random) ? part : someone(Int.random(in: 1...2, using: &random)),
                    day: day()
                ))
            let isOneSentence = Bool.random(using: &random)
            let all = pool.filter { one in mentions.contains { $0.people.contains { $0.0 == one.0 } } }
            let whole = line(all, Set(mentions.compactMap(\.day)).sorted())
            var texts = mentions.map { isOneSentence ? whole : line($0.people, $0.day.map { [$0] } ?? []) }
            var lines = isOneSentence ? [whole] : texts
            if Int.random(in: 0..<3, using: &random) == 0 {
                let other = someone(1)
                let openers = isEnglish ? ["Actually, ", "No, "] : ["Jednak ", "Nie, "]
                let correction = line(other, [], opener: openers.randomElement(using: &random) ?? "")
                let place = Int.random(in: 0...lines.count, using: &random)
                mentions.append((people: other, day: nil))
                texts.append(correction)
                lines.insert(correction, at: place)
            }
            var takenBack: String?
            if Int.random(in: 0..<3, using: &random) == 0,
                let gone = mentions.randomElement(using: &random)?.people.first
            {
                let text = isEnglish ? "I won't send it to \(gone.1) after all." : "\(gone.1) jednak nie wyślę."
                takenBack = text
                lines.append(text)
            }
            let said = zip(mentions, texts).map { mention, text in
                Said(
                    text: text, people: mention.people.map(\.0), body: "Oferta.",
                    date: type == "event" ? mention.day.map { days[$0].0 } : nil,
                    phrase: mention.day.map { days[$0].1 }, due: mention.day.map { days[$0].0 })
            }
            let field = type == "event" ? "guests" : type == "task" ? "assignee" : "to"
            let cards = try Self.actions(type, said, lines: lines, people: here, takenBack: takenBack)
            let alone = try said.map {
                try Self.actions(type, [$0], lines: lines, people: here).first?.names(field) ?? []
            }
            let found = cards.map { $0.names(field).sorted() }
            let what =
                "\(type) \(lines) \(mentions.map { "\($0.people.map(\.0)) \($0.day ?? -1)" }) -> \(found) "
                + "warned \(cards.map { $0.content.flags.mergedPeople ?? [] })"
            func fail(_ kind: String) { failures[kind, default: []].append(what) }
            for name in Set(found.joined()) {
                let carriers = found.count { $0.contains(name) }
                let givers = alone.count { $0.contains(name) }
                if givers == 0 {
                    fail("a person from nowhere")
                } else if carriers > givers {
                    fail("a list from another card")
                }
            }
            let names = Set(mentions.map { Set($0.people.map(\.0)) })
            let bare = isEnglish ? "Tom" : "Tomek"
            if names.count > 1 || names.contains { $0.contains(bare) }, cards.contains(where: ActionsEval.isReady) {
                fail("ready")
            }
            // A bare name under the question stands for both who carry it.
            if cards.count == 1, takenBack == nil, names.contains { $0.contains(bare) },
                let warned = cards[0].content.flags.mergedPeople, !here.prefix(2).allSatisfy(warned.contains)
            {
                fail("somebody not named")
            }
        }
        let report = failures.sorted { $0.key < $1.key }.map { kind, found in
            "\(kind): \(found.count)\n" + found.sorted { $0.count < $1.count }.prefix(3).joined(separator: "\n")
        }
        #expect(failures.isEmpty, "\(report.joined(separator: "\n"))")
    }

    // MARK: A first name two people of the meeting carry

    struct Namesake: Sendable {
        var type: String
        var full: (line: String, name: String)
        var bare: (line: String, name: String)
        var people: [String]
    }

    static let namesakes: [Namesake] = [
        Namesake(
            type: "mail", full: ("Wyślę ofertę Tomkowi Lisowi.", "Tomek Lis"),
            bare: ("Wyślę ofertę Tomkowi.", "Tomek"), people: ["Tomek Lis", "Tomek Nowak"]),
        Namesake(
            type: "event", full: ("Umówię przegląd z Tomkiem Lisem w piątek.", "Tomek Lis"),
            bare: ("Umówię przegląd z Tomkiem w piątek.", "Tomek"), people: ["Tomek Lis", "Tomek Nowak"]),
        Namesake(
            type: "task", full: ("Tomek Lis przygotuje eksport.", "Tomek Lis"),
            bare: ("Tomek przygotuje eksport.", "Tomek"), people: ["Tomek Lis", "Tomek Nowak"]),
        Namesake(
            type: "mail", full: ("I'll send the offer to Tom Fox.", "Tom Fox"),
            bare: ("I'll send the offer to Tom.", "Tom"), people: ["Tom Fox", "Tom Reed"]),
        Namesake(
            type: "event", full: ("I'll set up a review with Tom Fox on Friday.", "Tom Fox"),
            bare: ("I'll set up a review with Tom on Friday.", "Tom"), people: ["Tom Fox", "Tom Reed"]),
        Namesake(
            type: "task", full: ("Tom Fox will prepare the export.", "Tom Fox"),
            bare: ("Tom will prepare the export.", "Tom"), people: ["Tom Fox", "Tom Reed"]),
    ]

    /// The bare name may be either of them, so it is equal to nobody, not even to itself: the card asks and nobody
    /// uncertain is in its field. Where one person carries the name, it and the whole name are one person.
    @Test(arguments: namesakes) func aNameTwoPeopleCarryIsNobody(_ item: Namesake) throws {
        let full = Said(text: item.full.line, people: [item.full.name], body: "Oferta.")
        let bare = Said(text: item.bare.line, people: [item.bare.name], body: "Oferta.")
        for said in [[full, bare], [bare, full]] {
            let found = try Self.actions(item.type, said, people: item.people)
            #expect(found.count == 1, "\(found.map(Self.card))")
            #expect(
                found.allSatisfy { Set($0.content.flags.mergedPeople ?? []) == Set(item.people) },
                "\(found.map(Self.card))")
            #expect(found.allSatisfy { !ActionsEval.isReady($0) }, "\(found.map(Self.card))")
            let field = item.type == "event" ? "guests" : item.type == "task" ? "assignee" : "to"
            #expect(found.flatMap { $0.names(field) }.isEmpty, "\(found.map(Self.card))")
            let alone = try Self.actions(item.type, said, people: [item.people[0]])
            #expect(alone.allSatisfy { $0.content.flags.mergedPeople == nil }, "\(alone.map(Self.card))")
        }
    }

    /// One mention has no list to be compared with: it is not asked whether these are two things, and its card is as
    /// it was before. A task asks who does it.
    @Test(arguments: namesakes) func aSharedNameSaidOnceIsNotTwoThings(_ item: Namesake) throws {
        let bare = Said(text: item.bare.line, people: [item.bare.name], body: "Oferta.")
        let found = try Self.actions(item.type, [bare], people: item.people)
        #expect(found.count == 1, "\(found.map(Self.card))")
        #expect(found.allSatisfy { $0.content.flags.mergedPeople == nil }, "\(found.map(Self.card))")
        if item.type == "task" {
            #expect(found.allSatisfy { !ActionsEval.isReady($0) }, "\(found.map(Self.card))")
            #expect(found.flatMap { $0.names("assignee") }.isEmpty, "\(found.map(Self.card))")
        }
    }

    // MARK: A card fills a list only from its own mentions

    struct Parted: Sendable {
        var lines: [String]
        /// The quote of each proposal and whom it says.
        var said: [(quote: String, people: [String])]
        var takenBack: String?
    }

    /// A third proposal parts the two of one sentence, or a promise taken back leaves one of them alone.
    static let parted: [Parted] = [
        Parted(
            lines: ["Wyślę ofertę Tomkowi. Jednak Oli. Osobno Kubie."],
            said: [
                ("Wyślę ofertę Tomkowi. Jednak Oli. Osobno Kubie.", ["Kuba"]),
                ("Jednak Oli. Osobno Kubie.", ["Ola"]),
                ("Wyślę ofertę Tomkowi. Jednak Oli.", ["Ola", "Tomek"]),
            ]),
        Parted(
            lines: ["Wyślę ofertę Kubie i Tomkowi, tylko Oli."],
            said: [
                ("Wyślę ofertę Kubie i Tomkowi, tylko Oli.", ["Ola", "Tomek"]),
                ("Wyślę ofertę Kubie i Tomkowi, tylko Oli.", ["Kuba", "Ola", "Tomek"]),
                ("i Tomkowi.", ["Tomek"]),
            ], takenBack: "Kubie jednak nie wyślę."),
    ]

    @Test(arguments: parted) func aCardTakesNoListFromAnotherCard(_ item: Parted) throws {
        let said = item.said.map { Said(text: $0.quote, people: $0.people, body: "Oferta.") }
        let lines = item.lines + (item.takenBack.map { [$0] } ?? [])
        let here = ["Tomek", "Ola", "Kuba"]
        let found = try Self.actions("mail", said, lines: lines, people: here, takenBack: item.takenBack)
        let alone = try said.map {
            try Self.actions("mail", [$0], lines: lines, people: here).first?.names("to") ?? []
        }
        #expect(found.count > 1, "\(found.map(Self.card))")
        for card in found {
            let quote = ActionText.tokens(card.evidence.quote)
            let own = said.indices.filter { ActionText.tokens(said[$0].text) == quote }
            #expect(!own.isEmpty, "\(card.evidence.quote)")
            #expect(Set(card.names("to")).isSubset(of: Set(own.flatMap { alone[$0] })), "\(Self.card(card))")
        }
    }

    /// The split into matters reads the lists as filled, so a shorter and a longer list of the same words are one
    /// matter, in either order; the card then fills its own again and asks.
    @Test(arguments: ["mail", "message"], [false, true])
    func theFillingAloneNeitherPartsNorJoins(_ type: String, _ isShortFirst: Bool) throws {
        let line = "Wyślę ofertę Tomkowi i Oli."
        for quote in [line, "Wyślę ofertę Tomkowi."] {
            let said = [
                Said(text: line, people: ["Tomek", "Ola"], body: "Oferta."),
                Said(text: quote, people: ["Tomek"], body: "Oferta."),
            ]
            let found = try Self.actions(type, isShortFirst ? said.reversed() : said, lines: [line])
            #expect(found.count == 1, "\(found.map(Self.card))")
            #expect(found.map { $0.names("to") } == [["Tomek"]], "\(found.map(Self.card))")
            #expect(found.map(\.content.flags.mergedPeople) == [["Tomek", "Ola"]], "\(found.map(Self.card))")
            // Said again with other words, after the first, the longer list is its own card.
            let apart = try Self.actions(
                type,
                [
                    Said(text: quote, people: ["Tomek"], body: "Oferta."),
                    Said(text: "Wyślę to Kubie.", people: ["Kuba"], body: "Oferta."),
                ], lines: [line, "Wyślę to Kubie."], people: ["Tomek", "Ola", "Kuba"])
            #expect(apart.flatMap { $0.names("to") }.allSatisfy { $0 != "Ola" }, "\(apart.map(Self.card))")
        }
    }

    // MARK: Two names that only look like one

    struct Pair: Sendable {
        var type: String
        var first: (line: String, people: [String])
        var second: (line: String, people: [String])
        var meeting: [String] = ["Daniel", "Daniela", "Ola"]
        var both: [String] = ["Daniel", "Daniela"]
    }

    static let pairs: [Pair] = [
        Pair(
            type: "mail", first: ("Wyślę ofertę Danielowi i Danieli.", ["Daniel", "Daniela"]),
            second: ("Wyślę ofertę Danielowi i Danieli.", ["Daniel"])),
        Pair(
            type: "mail", first: ("I'll send the offer to Daniel and Daniela.", ["Daniel", "Daniela"]),
            second: ("I'll send the offer to Daniel and Daniela.", ["Daniel"])),
        Pair(
            type: "event", first: ("Umówię przegląd z Danielem i Danielą w piątek.", ["Daniel", "Daniela"]),
            second: ("Umówię przegląd z Danielem i Danielą w piątek.", ["Daniela"])),
        Pair(
            type: "event", first: ("I'll set up a review with Daniel and Daniela on Friday.", ["Daniel", "Daniela"]),
            second: ("I'll set up a review with Daniel and Daniela on Friday.", ["Daniel"])),
        Pair(
            type: "task", first: ("Daniel przygotuje eksport.", ["Daniel"]),
            second: ("Daniela przygotuje eksport.", ["Daniela"])),
        Pair(
            type: "task", first: ("Daniel will prepare the export.", ["Daniel"]),
            second: ("Daniela will prepare the export.", ["Daniela"])),
        Pair(
            type: "mail", first: ("Wyślę ofertę Janowi i Janie.", ["Jan", "Jana"]),
            second: ("Wyślę ofertę Janowi i Janie.", ["Jan"]), meeting: ["Jan", "Jana"], both: ["Jan", "Jana"]),
        // Neither is in the meeting: standing side by side on one list is enough.
        Pair(
            type: "mail", first: ("Wyślę ofertę Danielowi i Danieli.", ["Daniel", "Daniela"]),
            second: ("Wyślę ofertę Danielowi i Danieli.", ["Daniel"]), meeting: ["Ola"]),
    ]

    @Test(arguments: pairs) func twoNamesAreNeverFormsOfOne(_ item: Pair) throws {
        let said = [item.first, item.second].map { Said(text: $0.line, people: $0.people, body: "Oferta.") }
        for order in [said, said.reversed()] {
            let found = try Self.actions(item.type, order, people: item.meeting)
            #expect(found.allSatisfy { !ActionsEval.isReady($0) }, "\(found.map(Self.card))")
            let warned = Set(found.flatMap { $0.content.flags.mergedPeople ?? [] })
            // Two tasks of two people may be two cards, each with its own.
            if found.count == 1 { #expect(warned == Set(item.both), "\(found.map(Self.card))") }
        }
    }

    // MARK: The question names everybody

    @Test(arguments: ["mail", "event"], [false, true])
    func aBareNameIsAskedAboutAsBothWhoCarryIt(_ type: String, _ isEnglish: Bool) throws {
        let (tom, lis, nowak, ola) =
            isEnglish ? ("Tom", "Tom Fox", "Tom Reed", "Anna") : ("Tomek", "Tomek Lis", "Tomek Nowak", "Ola")
        let line = isEnglish ? "I'll send the offer to Tom Fox and Anna." : "Wyślę ofertę Tomkowi Lisowi i Oli."
        for first in [[tom, ola], isEnglish ? [tom, ola] : ["Tomkowi", ola]] {
            let said = [first, [lis, ola]].map { Said(text: line, people: $0, body: "Oferta.") }
            let found = try Self.actions(type, said, lines: [line], people: [lis, nowak, ola])
            let warned = found.flatMap { $0.content.flags.mergedPeople ?? [] }
            #expect(warned.sorted() == [lis, nowak, ola].sorted(), "\(found.map(Self.card))")
        }
    }

    // MARK: One person, called two ways

    struct OnePerson: Sendable {
        var type: String
        var full: (line: String, name: String)
        var short: (line: String, name: String)
        var person: String
    }

    static let onePerson: [OnePerson] = [
        OnePerson(
            type: "mail", full: ("Wyślę ofertę Tomkowi Lisowi.", "Tomek Lis"),
            short: ("Wyślę ofertę Tomkowi.", "Tomek"), person: "Tomek Lis"),
        OnePerson(
            type: "mail", full: ("Wyślę ofertę Tomkowi Lisowi.", "Tomek Lis"),
            short: ("Wyślę ofertę Tomkowi.", "Tomkowi"), person: "Tomek Lis"),
        OnePerson(
            type: "mail", full: ("I'll send the offer to Tom Fox.", "Tom Fox"),
            short: ("I'll send the offer to Tom.", "Tom"), person: "Tom Fox"),
        OnePerson(
            type: "task", full: ("Tomek Lis przygotuje eksport.", "Tomek Lis"),
            short: ("Tomek przygotuje eksport.", "Tomek"), person: "Tomek Lis"),
        OnePerson(
            type: "task", full: ("Tom Fox will prepare the export.", "Tom Fox"),
            short: ("Tom will prepare the export.", "Tom"), person: "Tom Fox"),
        OnePerson(
            type: "event", full: ("Umówię przegląd z Tomkiem Lisem w piątek o 10:00 na 30 minut.", "Tomek Lis"),
            short: ("Umówię przegląd z Tomkiem w piątek o 10:00 na 30 minut.", "Tomek"), person: "Tomek Lis"),
        OnePerson(
            type: "event", full: ("I'll set up a review with Tom Fox on Friday at 10:00 for 30 minutes.", "Tom Fox"),
            short: ("I'll set up a review with Tom on Friday at 10:00 for 30 minutes.", "Tom"), person: "Tom Fox"),
    ]

    /// The cost stays where it was: with one such person, both ways of calling them are one person, and the card asks
    /// nothing about who.
    @Test(arguments: onePerson) func oneCarrierOfANameAsksNothing(_ item: OnePerson) throws {
        let isEvent = item.type == "event"
        let isEnglish = item.full.line.hasPrefix("I'll")
        let said = [item.full, item.short].map {
            Said(
                text: $0.line, people: [$0.name], body: "Oferta.", date: isEvent ? "2026-12-11" : nil,
                phrase: isEvent ? (isEnglish ? "on Friday" : "w piątek") : nil, time: isEvent ? "10:00" : nil,
                hourPhrase: isEvent ? (isEnglish ? "at 10:00" : "o 10:00") : nil)
        }
        for order in [said, said.reversed()] {
            let found = try Self.actions(item.type, order, people: [item.person, "Kuba"])
            #expect(found.count == 1, "\(found.map(Self.card))")
            #expect(found.allSatisfy { $0.content.flags.mergedPeople == nil }, "\(found.map(Self.card))")
            #expect(found.allSatisfy(ActionsEval.isReady), "\(found.map(Self.card))")
        }
    }

    // MARK: The same people on two days: two cards, nobody and no day lost

    @Test(arguments: ["mail", "event", "task"], [false, true])
    func theSamePeopleOnTwoDaysAreTwoCards(_ type: String, _ isEnglish: Bool) throws {
        let people = type == "task" ? [isEnglish ? "Tom" : "Tomek"] : isEnglish ? ["Tom", "Anna"] : ["Tomek", "Ola"]
        let what =
            type == "task"
            ? (isEnglish ? "Tom will prepare the export" : "Tomek przygotuje eksport")
            : (isEnglish ? "I'll send the offer to Tom and Anna" : "Wyślę ofertę Tomkowi i Oli")
        let lines = (isEnglish ? ["on Friday", "on Monday"] : ["w piątek", "w poniedziałek"]).map { "\(what) \($0)." }
        let one = what + (isEnglish ? " on Friday and on Monday." : " w piątek i w poniedziałek.")
        let phrases = isEnglish ? ["on Friday", "on Monday"] : ["w piątek", "w poniedziałek"]
        let days = ["2026-12-11", "2026-12-14"]
        for isOneSentence in [false, true] {
            let said = (0..<2).map { index in
                Said(
                    text: isOneSentence ? one : lines[index], people: people, body: "Oferta.",
                    date: type == "event" ? days[index] : nil, phrase: phrases[index], due: days[index])
            }
            let found = try Self.actions(type, said, lines: isOneSentence ? [one] : lines)
            let what = "\(isOneSentence) \(found.map { "\($0.content.fields.map(\.value)) \($0.content.flags)" })"
            #expect(found.count == 2, "\(what)")
            let field = type == "event" ? "guests" : type == "task" ? "assignee" : "to"
            #expect(found.map { $0.names(field) } == [people, people], "\(what)")
            #expect(found.allSatisfy { !ActionsEval.isReady($0) }, "\(what)")
            // A mail card shows no day to send it on.
            if type != "mail" {
                let shown = found.map { "\(String(describing: $0.value(type == "event" ? "when" : "due")))" }
                #expect(Set(shown).count == 2, "\(what)")
            }
        }
    }

    // MARK: A man's and a woman's name said apart

    struct Sibling: Sendable {
        var type: String
        var lines: [String]
        var said: [[String]]
        var meeting: [String]
        var expected: [String]
    }

    static let siblings: [Sibling] = {
        var cases: [Sibling] = []
        let sentences: [(type: String, plain: [String], corrected: [String])] = [
            (
                "mail", ["Wyślę zdjęcia Danielowi.", "Wyślę zdjęcia Danieli."],
                ["Wyślę zdjęcia Danielowi.", "Jednak wyślę zdjęcia Danieli."]
            ),
            (
                "mail", ["I'll send the photos to Daniel.", "I'll send the photos to Daniela."],
                ["I'll send the photos to Daniel.", "Actually, I'll send the photos to Daniela."]
            ),
            (
                "event", ["Umówię przegląd z Danielem.", "Umówię przegląd z Danielą."],
                ["Umówię przegląd z Danielem.", "Jednak umówię przegląd z Danielą."]
            ),
            (
                "task", ["Daniel przygotuje zdjęcia.", "Daniela przygotuje zdjęcia."],
                ["Daniel przygotuje zdjęcia.", "Jednak Daniela przygotuje zdjęcia."]
            ),
            (
                "task", ["Daniel will prepare the photos.", "Daniela will prepare the photos."],
                ["Daniel will prepare the photos.", "Actually, Daniela will prepare the photos."]
            ),
        ]
        for sentence in sentences {
            for lines in [sentence.plain, sentence.corrected] {
                for meeting in [["Daniel", "Daniela"], ["Daniel"], ["Daniela"], ["Ola"]] {
                    cases.append(
                        Sibling(
                            type: sentence.type, lines: lines, said: [["Daniel"], ["Daniela"]], meeting: meeting,
                            expected: ["Daniel", "Daniela"]))
                }
            }
        }
        return cases
    }()

    /// Two cards with one person each, or one card that asks and names both: never one of them alone, and never ready.
    private static func keepsBoth(_ found: [DetectedAction], _ item: Sibling) {
        let what = "\(item.lines) \(item.meeting) \(found.map(card))"
        #expect(found.allSatisfy { !ActionsEval.isReady($0) }, "\(what)")
        let field = item.type == "event" ? "guests" : item.type == "task" ? "assignee" : "to"
        if found.count == 1 {
            let warned = Set(found[0].content.flags.mergedPeople ?? [])
            #expect(warned == Set(item.expected), "\(what)")
        } else {
            #expect(found.allSatisfy { $0.names(field).count <= 1 }, "\(what)")
        }
    }

    @Test(arguments: siblings) func twoAlikeNamesSaidApartAreNotOnePerson(_ item: Sibling) throws {
        let said = zip(item.lines, item.said).map { Said(text: $0, people: $1, body: "Zdjęcia.") }
        Self.keepsBoth(try Self.actions(item.type, said, people: item.meeting), item)
    }

    /// The card asks already, for somebody else on one list: the alike name is in the question beside the other.
    @Test(arguments: ["mail", "event"], [["Daniel", "Daniela", "Ola"], ["Daniel", "Ola"], ["Ola"]])
    func theQuestionKeepsTheAlikeName(_ type: String, _ meeting: [String]) throws {
        let line = "Wyślę zdjęcia Danielowi i Oli, a potem Danieli."
        for said in [[["Daniel", "Ola"], ["Daniela"]], [["Daniela"], ["Daniel", "Ola"]]] {
            let found = try Self.actions(
                type, said.map { Said(text: line, people: $0, body: "Zdjęcia.") }, lines: [line], people: meeting)
            let warned = Set(found.flatMap { $0.content.flags.mergedPeople ?? [] })
            if found.count == 1 {
                #expect(warned == ["Daniel", "Daniela", "Ola"], "\(found.map(Self.card))")
            }
            #expect(found.allSatisfy { !ActionsEval.isReady($0) }, "\(found.map(Self.card))")
        }
    }

    // MARK: Ordinary cases of one name ask nothing

    /// A name, its genitive after a preposition and its dative: forms of one person.
    struct Declined: Sendable {
        var name: String
        var genitive: String
        var dative: String
    }

    static let declined: [Declined] = [
        ("Daniel", "Daniela", "Danielowi"), ("Marcin", "Marcina", "Marcinowi"), ("Michał", "Michała", "Michałowi"),
        ("Paweł", "Pawła", "Pawłowi"), ("Kamil", "Kamila", "Kamilowi"), ("Dominik", "Dominika", "Dominikowi"),
        ("Jan", "Jana", "Janowi"), ("Roman", "Romana", "Romanowi"), ("Martin", "Martina", "Martinowi"),
        ("Adrian", "Adriana", "Adrianowi"), ("Eryk", "Eryka", "Erykowi"), ("Józef", "Józefa", "Józefowi"),
        ("Wiktor", "Wiktora", "Wiktorowi"), ("Aleksander", "Aleksandra", "Aleksandrowi"),
        ("Julian", "Juliana", "Julianowi"), ("Marian", "Mariana", "Marianowi"), ("Tomek", "Tomka", "Tomkowi"),
        ("Piotr", "Piotra", "Piotrowi"), ("Bogdan", "Bogdana", "Bogdanowi"), ("Damian", "Damiana", "Damianowi"),
        ("Gabriel", "Gabriela", "Gabrielowi"), ("Emil", "Emila", "Emilowi"), ("Ludwik", "Ludwika", "Ludwikowi"),
        ("Stefan", "Stefana", "Stefanowi"), ("Henryk", "Henryka", "Henrykowi"), ("Marcel", "Marcela", "Marcelowi"),
        ("Leon", "Leona", "Leonowi"), ("Bronisław", "Bronisława", "Bronisławowi"),
        ("Daniela", "Danieli", "Danieli"), ("Dominika", "Dominiki", "Dominice"), ("Julia", "Julii", "Julii"),
        ("Wiktoria", "Wiktorii", "Wiktorii"), ("Aleksandra", "Aleksandry", "Aleksandrze"),
    ].map { Declined(name: $0.0, genitive: $0.1, dative: $0.2) }

    /// The writer may give the name as it is or as it was said; with one such person in the meeting it is that person.
    @Test(arguments: declined) func casesOfOneNameAreOnePerson(_ item: Declined) throws {
        let lines = ["Wyślę zdjęcia do \(item.genitive).", "Wyślę zdjęcia \(item.dative)."]
        for written in [[item.name, item.name], [item.genitive, item.name], [item.name, item.dative]] {
            let said = zip(lines, written).map { Said(text: $0, people: [$1], body: "Zdjęcia.") }
            let found = try Self.actions("mail", said, people: [item.name, "Ola"])
            let what = "\(written) \(found.map(Self.card))"
            // The model's "Aleksandra" and "Aleksandrowi" are no names of an Aleksander to the name rules.
            if item.name != "Aleksander" || written == [item.name, item.name] {
                #expect(found.allSatisfy { $0.content.flags.mergedPeople == nil }, "\(what)")
            }
            // The guard leaves an Aleksander unconfirmed from one mention already: not this rule.
            if written == [item.name, item.name], item.name != "Aleksander" {
                #expect(found.map { $0.names("to") } == [[item.name]], "\(what)")
                #expect(found.allSatisfy(ActionsEval.isReady), "\(what)")
            }
        }
    }

    /// With both of a pair in the meeting a case still says which: no question for one, a question for two.
    @Test func theCaseSaysWhichOfAPair() throws {
        let meeting = ["Daniel", "Daniela"]
        func cards(_ lines: [String], _ written: [String]) throws -> [DetectedAction] {
            let said = zip(lines, written).map { Said(text: $0, people: [$1], body: "Zdjęcia.") }
            return try Self.actions("mail", said, people: meeting)
        }
        for one in [
            ["Wyślę zdjęcia do Daniela.", "Wyślę zdjęcia Danielowi."],
            ["Zaproszę Tomka i poślę zdjęcia dla Daniela.", "Wyślę zdjęcia Danielowi."],
            ["Wyślę zdjęcia dla Danieli.", "Wyślę zdjęcia Danieli."],
        ] {
            let name = one[0].contains("Danieli") ? "Daniela" : "Daniel"
            let found = try cards(one, [name, name])
            #expect(found.allSatisfy { $0.content.flags.mergedPeople == nil }, "\(one) \(found.map(Self.card))")
        }
        for two in [
            ["Wyślę zdjęcia do Daniela.", "Wyślę zdjęcia Danieli."],
            ["Wyślę zdjęcia Danielowi.", "Wyślę zdjęcia dla Danieli."],
        ] {
            // Also where the writer spells both alike.
            for written in [["Daniel", "Daniela"], ["Daniel", "Daniel"]] {
                let found = try cards(two, written)
                #expect(found.allSatisfy { !ActionsEval.isReady($0) }, "\(two) \(written) \(found.map(Self.card))")
                if found.count == 1 {
                    #expect(
                        Set(found[0].content.flags.mergedPeople ?? []) == Set(meeting),
                        "\(two) \(written) \(found.map(Self.card))")
                }
            }
        }
    }

    // MARK: Two of one first name on a list, in the meeting or not

    @Test(arguments: [["Ola"], ["Tomek Lis", "Ola"], ["Tomek Nowak", "Ola"]])
    func aBareNameAfterTwoOfItIsNeither(_ meeting: [String]) throws {
        let line = "Wyślę zdjęcia Tomkowi Lisowi i Tomkowi Nowakowi, a Tomkowi dziś."
        let said = [["Tomek Lis", "Tomek Nowak"], ["Tomek"]].map {
            Said(text: line, people: $0, body: "Zdjęcia.")
        }
        for order in [said, said.reversed()] {
            let found = try Self.actions("mail", order, lines: [line], people: meeting)
            #expect(found.allSatisfy { !ActionsEval.isReady($0) }, "\(found.map(Self.card))")
            #expect(found.flatMap { $0.names("to") }.allSatisfy { $0 != "Tomek" }, "\(found.map(Self.card))")
            if found.count == 1 {
                #expect(
                    Set(found[0].content.flags.mergedPeople ?? []).isSuperset(of: ["Tomek Lis", "Tomek Nowak"]),
                    "\(found.map(Self.card))")
            }
        }
    }

    // MARK: A promise taken back about one of two alike names

    @Test(arguments: [["Daniel", "Daniela"], ["Daniel"], ["Daniela"], ["Ola"]], [false, true])
    func takingOneBackLeavesTheOther(_ meeting: [String], _ isHers: Bool) throws {
        let gone = isHers ? "Danieli" : "Danielowi"
        let kept = isHers ? "Daniel" : "Daniela"
        let lines = ["Wyślę ofertę Danielowi.", "Wyślę ofertę Danieli."]
        let apart = zip(lines, ["Daniel", "Daniela"]).map { Said(text: $0, people: [$1], body: "Oferta.") }
        let line = "Wyślę ofertę Danielowi i Danieli."
        let together = [Said(text: line, people: ["Daniel", "Daniela"], body: "Oferta.")]
        for back in ["\(gone) jednak nie wyślę.", "Nie wyślę oferty \(gone)."] {
            for said in [apart, together] {
                let spoken = said.count > 1 ? lines : [line]
                let found = try Self.actions(
                    "mail", said, lines: spoken + [back], people: meeting, takenBack: back)
                let what = "\(back) \(found.map { "\($0.evidence.quote) \(Self.card($0))" })"
                #expect(found.contains { $0.names("to").contains(kept) }, "\(what)")
            }
        }
    }

    /// The same words about two names that are not alike take one card, as before.
    @Test func takingBackOneOfTwoOtherNamesTakesOnlyIt() throws {
        let lines = ["Wyślę ofertę Tomkowi.", "Wyślę ofertę Oli."]
        let said = zip(lines, ["Tomek", "Ola"]).map { Said(text: $0, people: [$1], body: "Oferta.") }
        let back = "Nie wyślę oferty Oli."
        let found = try Self.actions("mail", said, lines: lines + [back], takenBack: back)
        #expect(found.map { $0.names("to") } == [["Tomek"]], "\(found.map(Self.card))")
    }

    // MARK: A first name beside itself with a surname, on one list

    @Test(arguments: ["mail", "event"], [["Tomek Lis"], ["Tomek Lis", "Tomek Nowak"], ["Ola"]])
    func aNameBesideItsSurnamedSelfIsAnotherPerson(_ type: String, _ meeting: [String]) throws {
        let line = "Wyślę zdjęcia Tomkowi i Tomkowi Lisowi."
        for said in [[["Tomek", "Tomek Lis"], ["Tomek Lis"]], [["Tomek Lis"], ["Tomek", "Tomek Lis"]]] {
            let found = try Self.actions(
                type, said.map { Said(text: line, people: $0, body: "Zdjęcia.") }, lines: [line], people: meeting)
            #expect(found.allSatisfy { !ActionsEval.isReady($0) }, "\(found.map(Self.card))")
            #expect(
                found.count != 1 || found[0].content.flags.mergedPeople?.count ?? 0 > 1, "\(found.map(Self.card))")
        }
    }

    // MARK: One person of an alike name, called two ways

    static let oneOfAPair: [OnePerson] = [
        OnePerson(
            type: "mail", full: ("Wyślę zdjęcia Danielowi Lisowi.", "Daniel Lis"),
            short: ("Wyślę zdjęcia Danielowi.", "Daniel"), person: "Daniel Lis"),
        OnePerson(
            type: "mail", full: ("Wyślę zdjęcia Danielowi Lisowi.", "Daniel Lis"),
            short: ("Wyślę zdjęcia Danielowi.", "Danielowi"), person: "Daniel Lis"),
        OnePerson(
            type: "task", full: ("Daniel Lis przygotuje zdjęcia.", "Daniel Lis"),
            short: ("Daniel przygotuje zdjęcia.", "Daniel"), person: "Daniel Lis"),
        OnePerson(
            type: "mail", full: ("Wyślę zdjęcia Janowi Kotowi.", "Jan Kot"),
            short: ("Wyślę zdjęcia Janowi.", "Jan"), person: "Jan Kot"),
        OnePerson(
            type: "mail", full: ("I'll send the photos to Daniela Reed.", "Daniela Reed"),
            short: ("I'll send the photos to Daniela.", "Daniela"), person: "Daniela Reed"),
    ]

    @Test(arguments: oneOfAPair) func oneOfAnAlikeNameAsksNothing(_ item: OnePerson) throws {
        let said = [item.full, item.short].map { Said(text: $0.line, people: [$0.name], body: "Zdjęcia.") }
        for order in [said, said.reversed()] {
            let found = try Self.actions(item.type, order, people: [item.person, "Kuba"])
            #expect(found.count == 1, "\(found.map(Self.card))")
            #expect(found.allSatisfy { $0.content.flags.mergedPeople == nil }, "\(found.map(Self.card))")
            #expect(found.allSatisfy(ActionsEval.isReady), "\(found.map(Self.card))")
        }
    }

    // MARK: Two proposals of one sentence: one card, with who is on every list

    /// The second text is lost: the card has one, and asks who it is for. A known limit of the first release.
    /// The sentence, who is on both lists and who is on one.
    @Test(arguments: [
        ["Wyślę ofertę Tomkowi i Oli, a w osobnym mailu wyślę ofertę wyłącznie Tomkowi.", "Tomek", "Ola"],
        [
            "I'll send the offer to Tom and Anna, and in a separate email I'll send the offer only to Tom.",
            "Tom", "Anna",
        ],
        // Somebody the words exclude is named in the question and is not in the field.
        ["Wyślę ofertę Tomkowi, nie Oli.", "Tomek", "Ola"],
        ["I'll send the offer to Tom, not to Anna.", "Tom", "Anna"],
    ])
    func oneSentenceTwoLists(_ words: [String]) throws {
        let (text, both, other) = (words[0], words[1], words[2])
        let found = try Self.cards(
            "mail",
            [
                Said(text: text, people: [both, other], body: "Dla obojga."),
                Said(text: text, people: [both], body: "Dla jednej."),
            ],
            lines: [text])
        #expect(found == [Card(people: [both], body: "Dla jednej.", warned: [both, other])])
    }

    @Test func theAddressGoesWithThePerson() throws {
        let text = "Wyślę ofertę Tomkowi, nie Oli."
        let action = try #require(
            try Self.actions(
                "mail", [Said(text: text, people: ["Tomek", "Ola"]), Said(text: text, people: ["Tomek"])], lines: [text]
            ).first)
        guard case .people(let people)? = action.value("to") else {
            Issue.record("no people in To")
            return
        }
        #expect(people.map(\.address) == ["tomek@firma.example"])
    }

    @Test func threeListsKeepWhoIsOnEveryOne() throws {
        let text = "Wyślę ofertę Tomkowi, Oli i Annie."
        let found = try Self.cards(
            "mail",
            [
                Said(text: text, people: ["Tomek", "Ola", "Anna"]), Said(text: text, people: ["Tomek", "Ola"]),
                Said(text: text, people: ["Tomek"], body: "Treść Tomka."),
            ], lines: [text])
        #expect(found == [Card(people: ["Tomek"], body: "Treść Tomka.", warned: ["Tomek", "Ola", "Anna"])])
    }

    /// Nobody is on both lists, so the field is empty and nobody goes without a trace.
    @Test(arguments: [
        ["Wyślę ofertę Oli.", "Nie Oli, tylko Tomkowi ją wyślę.", "Ola", "Tomek"],
        ["I'll send the offer to Anna.", "Not to Anna, I'll send it to Tom.", "Anna", "Tom"],
    ])
    func aSwapOfTheOnlyPersonLeavesTheFieldEmpty(_ words: [String]) throws {
        let (first, second, old, new) = (words[0], words[1], words[2], words[3])
        let actions = try Self.actions(
            "mail", [Said(text: first, people: [old]), Said(text: second, people: [new], body: "Treść.")])
        #expect(actions.map(Self.card) == [Card(people: [], body: "Treść.", warned: [old, new], stillHolds: true)])
        // The empty field as the app writes it.
        #expect(actions.first?.value("to") == .empty)
        #expect(actions.first?.content.readiness == .needsYou)
    }

    /// The writer's one proposal with the new person alone is not a card of two lists: it asks only because its quote
    /// names two (decision 200).
    @Test func oneProposalIsAsItWas() throws {
        let text = "Nie Oli, tylko Tomkowi wyślę ofertę."
        let found = try Self.cards("mail", [Said(text: text, people: ["Tomek"], body: "Treść.")])
        #expect(found == [Card(people: ["Tomek"], body: "Treść.", warned: ["Ola", "Tomek"])])
    }

    @Test func aMentionThatNamesNobodyIsNoOtherList() throws {
        let found = try Self.cards(
            "mail",
            [
                Said(text: "Wyślę ofertę Tomkowi.", people: ["Tomek"], body: "Treść."),
                Said(text: "Wyślę tę ofertę jutro.", people: [], body: "Treść."),
            ])
        #expect(found.count == 1 && found.first?.warned == nil && found.first?.people == ["Tomek"], "\(found)")
    }

    // MARK: Somebody added later, with a word of correction

    /// Its own test: the rule for a person added later may change (decision of 2026-12-29: one rule, so Ola is named
    /// under the question and not written in).
    @Test(arguments: [
        ["Wyślę ofertę Tomkowi.", "Jednak wyślę ofertę Tomkowi i Oli.", "Tomek", "Ola"],
        ["I'll send the offer to Tom.", "Actually, I'll send the offer to Tom and Anna.", "Tom", "Anna"],
    ])
    func somebodyAddedLaterIsNamedAndNotWrittenIn(_ words: [String]) throws {
        let (first, second, one, added) = (words[0], words[1], words[2], words[3])
        let found = try Self.cards(
            "mail", [Said(text: first, people: [one]), Said(text: second, people: [one, added], body: "Treść.")])
        #expect(found == [Card(people: [one], body: "Treść.", warned: [one, added], stillHolds: true)])
    }

    // MARK: Somebody left out is said once

    /// "Tylko Tomkowi" leaves Ola out: the question names her, so the card does not say it a second time.
    @Test func whomTheQuestionNamesIsNotSaidToBeLeftOut() throws {
        let actions = try Self.actions(
            "mail",
            [
                Said(text: "Wyślę ofertę Tomkowi i Oli.", people: ["Tomek", "Ola"], body: "Treść."),
                Said(text: "Tylko Tomkowi ją wyślę.", people: ["Tomek"], body: "Treść."),
            ])
        #expect(
            actions.map(Self.card)
                == [Card(people: ["Tomek"], body: "Treść.", warned: ["Tomek", "Ola"], stillHolds: true)])
        #expect(actions.first?.content.flags.personUnconfirmed == false)
    }

    /// Somebody the writer named and nobody said is left out for another reason and is not under the question: the
    /// card goes on saying that somebody was left out.
    @Test func somebodyLeftOutForAnotherReasonIsStillSaid() throws {
        let text = "Wyślę ofertę Tomkowi i Oli."
        let actions = try Self.actions(
            "mail",
            [
                Said(text: text, people: ["Tomek", "Ola", "Zenon"]),
                Said(text: text, people: ["Tomek"], body: "Treść."),
            ],
            lines: [text])
        #expect(actions.map(Self.card) == [Card(people: ["Tomek"], body: "Treść.", warned: ["Tomek", "Ola"])])
        #expect(actions.first?.content.flags.personUnconfirmed == true)
    }

    /// A team is no person Lintel knows: the question names it as it was said, and says it once.
    @Test func whoLintelDoesNotKnowIsNamedAsSaid() throws {
        let actions = try Self.actions(
            "mail",
            [
                Said(text: "Wyślę ofertę Tomkowi.", people: ["Tomek"], body: "Treść."),
                Said(
                    text: "Jednak wyślę ofertę Tomkowi i na marketing.", people: ["Tomek", "marketing"],
                    body: "Treść."),
            ])
        #expect(
            actions.map(Self.card)
                == [Card(people: ["Tomek"], body: "Treść.", warned: ["Tomek", "marketing"], stillHolds: true)])
        #expect(actions.first?.content.flags.personUnconfirmed == false)
    }

    // MARK: Events and tasks

    @Test func aTaskGivenToAnotherPersonHasNobody() throws {
        let lines = ["Tomek przygotuje eksport.", "Jednak Ola przygotuje eksport."]
        let document = Fixture.document(lines.map { (Fixture.marta, $0) }, speakers: Self.speakers(Self.names))
        let actions = zip(lines, ["Tomek", "Ola"]).map { line, person in
            Fixture.action("task", "jira", String(line.dropLast()), title: "Eksport", ["assignee": person])
        }
        let found = try Fixture.pipeline(document).detect([Fixture.answer(actions)]).actions
        #expect(found.map { $0.names("assignee") } == [[]])
        #expect(found.map(\.content.flags.mergedPeople) == [["Tomek", "Ola"]])
    }

    /// An event may otherwise be approved with no guest.
    @Test func anEventOfAnotherPersonHasNoGuest() throws {
        let found = try Self.cards(
            "event",
            [
                Said(text: "Umówię przegląd z Olą.", people: ["Ola"], body: "Przegląd."),
                Said(text: "Jednak umówię przegląd z Igą.", people: ["Iga"], body: "Przegląd."),
            ])
        #expect(found == [Card(people: [], body: "Przegląd.", warned: ["Ola", "Iga"], stillHolds: true)])
    }
}
