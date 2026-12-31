import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// LIN-124: a mail or an event must not go to somebody whose name is only like the one the words say. The card asks,
/// without their address and without offering them. Marta is the user; no name or address is real.
struct ActionSimilarRecipientsTests {
    private typealias Fixture = PipelineFixtures

    struct Said: Sendable, CustomTestStringConvertible {
        var line: String
        /// Whom the writer names, and the guests with an invitation.
        var proposed: [String]
        var guests: [String]
        /// Who stays on the card.
        var stays: [String]
        var testDescription: String { "\(line) \(proposed) \(guests)" }

        init(_ line: String, _ proposed: String, _ guests: [String]? = nil) {
            self.init(line, [proposed], guests ?? [proposed], stays: [])
        }

        init(_ line: String, _ proposed: [String], _ guests: [String], stays: [String]) {
            (self.line, self.proposed, self.guests, self.stays) = (line, proposed, guests, stays)
        }
    }

    private static func address(_ name: String) -> String {
        name.lowercased().replacingOccurrences(of: " ", with: ".") + "@example.com"
    }

    /// The mail or event card for `said`, said by Marta; `nil` when there is none.
    /// `mentioning`: a later line names the writer's people, so that they stand on the card and are no mere
    /// suggestion.
    private func card(
        _ said: Said, event: Bool = false, speakers: [String] = [], withdrawing: String? = nil,
        mentioning: Bool = false, trusts: Bool
    ) throws -> DetectedAction? {
        let everybody =
            [MeetingDocument.Speaker(id: 1, label: "Marta", isSelf: true, channel: .mic)]
            + speakers.enumerated().map { .init(id: Int64($0 + 2), label: $1, isSelf: false, channel: .system) }
        let type = event ? "event" : "mail"
        let task = Fixture.action(
            type, "google", String(said.line.dropLast()), title: "Oferta",
            [(event ? "participants" : "to"): said.proposed])
        var lines: [(Int64?, String)] = [(1, said.line)]
        if let withdrawing { lines.append((1, withdrawing)) }
        if mentioning { lines.append((1, "Temat: \(said.proposed.joined(separator: ", ")).")) }
        let document = Fixture.document(lines, speakers: everybody)
        let guests = said.guests.map { ActionGuard.Guest(name: $0, address: Self.address($0)) }
        let taken = withdrawing.map { [Fixture.withdrawal(type, "Oferta", $0)] } ?? []
        return try Fixture.pipeline(document, guests: guests, trustsNameInQuote: trusts)
            .detect([Fixture.answer([task], withdrawals: taken)]).actions.first
    }

    private func people(_ card: DetectedAction?) -> [ActionPerson] {
        for field in card?.content.fields ?? [] {
            if case .people(let people) = field.value { return people }
        }
        return []
    }

    static let similar: [Said] = [
        Said("Wyślę Simonowi ofertę.", "Simone"),
        Said("Wyślę Danieli ofertę.", "Daniel"),
        Said("Wyślę Paulowi ofertę.", "Paula"),
        Said("Wyślę ofertę do Dominiki.", "Dominik"),
        Said("I'll send Simon the offer.", "Simone"),
        Said("I'll send the offer to Daniel.", "Daniela"),
        // Nobody is invited: the name alone would be on a ready card.
        Said("Wyślę Simonowi ofertę.", "Simone", []),
    ]

    @Test(arguments: similar, [true, false])
    func aSimilarNameAsksAndGivesNoAddress(_ said: Said, trusts: Bool) throws {
        let card = try #require(try card(said, trusts: trusts), "\(said)")
        #expect(people(card) == [], "\(said)")
        #expect(card.content.readiness == .needsYou, "\(said)")
        #expect(card.content.flags.personUnconfirmed == true, "\(said)")
        #expect(card.content.flags.suggestedPeople == nil, "\(said)")
        #expect(card.content.flags.leftOut == nil, "\(said)")
    }

    /// Simone speaks in the meeting, so without the rule the event is ready and goes to them.
    @Test(arguments: [true, false])
    func anEventAsksToo(trusts: Bool) throws {
        let said = Said("Umówię spotkanie z Simonem w piątek o 10 na godzinę.", "Simone")
        let card = try #require(try card(said, event: true, speakers: ["Simone"], trusts: trusts))
        #expect(people(card) == [])
        #expect(card.content.readiness == .needsYou)
        #expect(card.content.flags.suggestedPeople == nil)
    }

    /// The words certainly mean the other name of a pair than the one the writer named.
    struct Case: Sendable, CustomTestStringConvertible {
        var line: String
        var named: String
        var event: Bool
        var testDescription: String { "\(line) \(named)" }

        init(_ line: String, _ named: String, event: Bool = false) {
            (self.line, self.named, self.event) = (line, named, event)
        }
    }

    static let ordinaryCases: [Case] = [
        // A man's name in the words, a woman's on the card.
        Case("Wyślę Simonowi ofertę.", "Simone"),
        Case("Umówię spotkanie z Simonem.", "Simone", event: true),
        Case("Zaproszę Simona na spotkanie.", "Simone", event: true),
        Case("Wyślę ofertę do Simona.", "Simone"),
        Case("Wyślę ofertę dla Simona.", "Simone"),
        Case("Wyślę ofertę i cennik Simonowi.", "Simone"),
        Case("Simonowi jutro wyślę ofertę.", "Simone"),
        Case("Skontaktuję się z Simonem.", "Simone"),
        Case("Wyślę Paulowi ofertę.", "Paula"),
        Case("Umówię spotkanie z Paulem.", "Paula", event: true),
        Case("Wyślę Danielowi ofertę.", "Daniela"),
        Case("Umówię spotkanie z Danielem.", "Daniela", event: true),
        Case("Umówię spotkanie z Danielem.", "Danielle", event: true),
        Case("Wyślę Dominikowi ofertę.", "Dominika"),
        Case("Umówię spotkanie z Dominikiem.", "Dominika", event: true),
        Case("Wyślę Aleksandrowi ofertę.", "Aleksandra"),
        Case("Umówię spotkanie z Aleksandrem.", "Aleksandra", event: true),
        Case("Wyślę Julianowi ofertę.", "Julia"),
        Case("Spotkam się z Julianem.", "Julia", event: true),
        Case("Wyślę Emilowi ofertę.", "Emilia"),
        Case("Wyślę Stanisławowi ofertę.", "Stanisława"),
        Case("Wyślę Danowi ofertę.", "Dana"),
        // A woman's name in the words, a man's on the card.
        Case("Wyślę Danieli ofertę.", "Daniel"),
        Case("Umówię spotkanie z Danielą.", "Daniel", event: true),
        Case("Zaproszę Danielę na spotkanie.", "Daniel", event: true),
        Case("Wyślę ofertę dla Danieli.", "Daniel"),
        Case("Danieli wyślę ofertę jutro.", "Daniel"),
        Case("Wyślę Pauli ofertę.", "Paul"),
        Case("Umówię spotkanie z Paulą.", "Paul", event: true),
        Case("Wyślę Dominice ofertę.", "Dominik"),
        Case("Umówię spotkanie z Dominiką.", "Dominik", event: true),
        Case("Wyślę ofertę do Dominiki.", "Dominik"),
        Case("Wyślę Emilii ofertę.", "Emil"),
        Case("Wyślę Adrianie ofertę.", "Adrian"),
        Case("Wyślę Simone ofertę.", "Simon"),
        Case("Wyślę Simonie ofertę.", "Simon"),
        Case("Wyślę Julii ofertę.", "Julian"),
        Case("Wyślę ofertę do Dany.", "Dan"),
        // English.
        Case("I'll send Simon the offer.", "Simone"),
        Case("I'll send the offer to Daniel.", "Daniela"),
        Case("I'll invite Simone to the call.", "Simon", event: true),
        Case("I'll set up a meeting with Paul.", "Paula", event: true),
    ]

    /// The person speaks in the meeting, so without the rule the card has them.
    @Test(arguments: ordinaryCases, [true, false])
    func theOtherNameOfThePairInAnyOrdinaryCaseAsks(_ said: Case, trusts: Bool) throws {
        let card = try #require(
            try card(Said(said.line, said.named), event: said.event, speakers: [said.named], trusts: trusts),
            "\(said)")
        #expect(people(card) == [], "\(said)")
        #expect(card.content.readiness == .needsYou, "\(said)")
    }

    /// A guest who did not speak would be named as left out; one who spoke would be suggested with their address.
    @Test(arguments: [true, false], [[], ["Simone Kowal"]])
    func aFullNameIsNotOfferedAfterTheQuestion(event: Bool, speakers: [String]) throws {
        let line = event ? "Umówię spotkanie z Simonem." : "Wyślę Simonowi ofertę."
        let card = try #require(
            try card(Said(line, "Simone Kowal"), event: event, speakers: speakers, trusts: false))
        #expect(people(card) == [])
        #expect(card.content.readiness == .needsYou)
        #expect(card.content.flags.suggestedPeople == nil)
        #expect(card.content.flags.leftOut == nil)
    }

    /// Said twice, the two forms are two names: two cards that ask, and only the one that says their own name has the
    /// person. Two different names in the words are two people, also when one of them is in the meeting
    /// (decision of 2026-12-29).
    @Test(arguments: [true, false])
    func anotherMentionDoesNotBearOutTheOtherName(trusts: Bool) throws {
        let lines = ["Wyślę Simonowi ofertę.", "Wyślę Simone ofertę."]
        let document = Fixture.document(
            lines.map { (1, $0) },
            speakers: [
                .init(id: 1, label: "Marta", isSelf: true, channel: .mic),
                .init(id: 2, label: "Simone", isSelf: false, channel: .system),
            ])
        let actions = lines.map {
            Fixture.action("mail", "google", String($0.dropLast()), title: "Oferta", ["to": ["Simone"]])
        }
        let cards = try Fixture.pipeline(document, trustsNameInQuote: trusts)
            .detect([Fixture.answer(actions)]).actions
        #expect(cards.map { people($0).map(\.name) } == [[], ["Simone"]])
        #expect(cards.allSatisfy { $0.content.readiness == .needsYou })
    }

    @Test(arguments: [true, false])
    func theOthersOfTheListStay(trusts: Bool) throws {
        let said = Said("Wyślę Annie i Simonowi ofertę.", ["Anna", "Simone"], ["Anna", "Simone"], stays: ["Anna"])
        let card = try #require(try card(said, trusts: trusts))
        #expect(people(card).map(\.name) == ["Anna"])
        #expect(people(card).compactMap(\.address) == [Self.address("Anna")])
        #expect(card.content.readiness == .needsYou)
        #expect(card.content.flags.leftOut == nil)
    }

    /// The word is a case of "Simon", who is here and is not the one the card names in full.
    @Test(arguments: [true, false])
    func aNameOfAnotherPersonHereKeepsTheFullNameOnTheCard(trusts: Bool) throws {
        let said = Said("Wyślę Simonowi ofertę.", ["Simone Kowal"], ["Simone Kowal", "Simon"], stays: [])
        let card = try card(said, speakers: ["Simon"], mentioning: true, trusts: trusts)
        #expect(people(card).map(\.name) == ["Simone Kowal"])
    }

    /// The card stays where a withdrawal of somebody else left it before.
    @Test(arguments: [true, false])
    func aWithdrawalForSomebodyElseKeepsTheCard(trusts: Bool) throws {
        let said = Said("Wyślę Simonowi ofertę.", "Simone")
        let card = try card(said, speakers: ["Kuba"], withdrawing: "Jednak nie wyślę Kubie oferty.", trusts: trusts)
        #expect(card != nil)
    }

    /// Nothing is certain here, so these stay as they were: a case, a genitive the writer gave, a similar name that is
    /// somebody else's, the right name beside it, a call by name, a pet form.
    static let unchanged: [Said] = [
        Said("Wyślę Markowi ofertę.", ["Marek"], ["Marek"], stays: ["Marek"]),
        Said("Wyślę ofertę dla Marka.", ["Marka"], ["Marek"], stays: ["Marka"]),
        Said("Wyślę Markowi ofertę.", ["Marka"], [], stays: ["Marka"]),
        Said("Wyślę Danielowi ofertę.", ["Daniela"], [], stays: ["Daniela"]),
        Said("Wyślę Danielowi ofertę.", ["Daniel"], ["Daniel"], stays: ["Daniel"]),
        Said("Wyślę Simonowi ofertę, o którą pytała Simone.", ["Simone"], ["Simone"], stays: ["Simone"]),
        Said("Michale, wyślę tobie ofertę.", ["Michał"], ["Michał"], stays: ["Michał"]),
        Said("I'll send the offer to Annie.", ["Anna"], ["Anna"], stays: ["Anna"]),
    ]

    @Test(arguments: unchanged, [true, false])
    func nothingChangesWithoutACertainOtherName(_ said: Said, trusts: Bool) throws {
        #expect(people(try card(said, trusts: trusts)).map(\.name) == said.stays, "\(said)")
    }

    @Test(arguments: [true, false])
    func theSimilarNameOfAnotherPersonHereChangesNothing(trusts: Bool) throws {
        let said = Said("Wyślę Danieli ofertę.", ["Daniel"], ["Daniel", "Daniela"], stays: ["Daniel"])
        #expect(people(try card(said, speakers: ["Daniela"], trusts: trusts)).map(\.name) == ["Daniel"])
    }

    // MARK: A doubt keeps the person

    /// An ordinary sentence with a second person in it, and whoever is in the meeting. The one the writer named stays.
    struct Kept: Sendable, CustomTestStringConvertible {
        var line: String
        var named: String
        var present: [String]
        var event: Bool
        var testDescription: String { "\(line) \(present)" }

        init(_ line: String, _ named: String, also: [String] = [], event: Bool = false) {
            (self.line, self.named, present, self.event) = (line, named, [named] + also, event)
        }
    }

    static let kept: [Kept] = [
        // Another name altogether.
        Kept("Wyślę ci raport Kasi.", "Anna", also: ["Kasia"]),
        Kept("Wyślę ci ofertę dla Tomka.", "Anna", also: ["Tomek"]),
        Kept("Dam znać Kasi i wyślę ci raport.", "Anna", also: ["Kasia"]),
        Kept("Umówię nam spotkanie w sprawie projektu Tomka.", "Anna", event: true),
        Kept("I'll send you the report for Kate.", "Anna", also: ["Kate"]),
        // A similar name that owns something.
        Kept("Wyślę ci prezentację Simona.", "Simone"),
        Kept("Wyślę raport Danieli.", "Daniel"),
        Kept("Wyślę prezentację Simona.", "Simone"),
        Kept("Wyślę ofertę dla klienta od Danieli.", "Daniel"),
        Kept("Umówię spotkanie w sprawie projektu Pauli.", "Paul", event: true),
        // In another role.
        Kept("Wyślę ofertę od Simona.", "Simone"),
        Kept("Po rozmowie z Simonem wyślę ofertę.", "Simone"),
        Kept("Rozmawiałam z Danielem i wyślę ofertę.", "Daniela"),
        Kept("Wyślę ofertę razem z Simonem.", "Simone"),
        Kept("Wyślę ofertę, o którą prosił Paul.", "Paula"),
        Kept("Wyślę notatki, które zrobił Julian.", "Julia"),
        Kept("Dzięki Dominikowi wyślę ofertę dzisiaj.", "Dominika"),
        // Told something else.
        Kept("Dam znać Danielowi i wyślę ofertę.", "Daniela"),
        Kept("Wyślę ofertę i dam znać Danielowi.", "Daniela"),
        Kept("Obiecałam Simonowi, że wyślę ofertę.", "Simone"),
        // Said to the one it goes to.
        Kept("Wyślę ci ofertę dla Simona.", "Simone"),
        Kept("Prześlę ci notatki Dominiki.", "Dominik"),
        Kept("Zaproszę cię na spotkanie z Paulem.", "Paula", event: true),
        Kept("Wyślę tobie umowę Emilii.", "Emil"),
        // A word the recognition got wrong.
        Kept("Wyślę Ann ofertę.", "Anna"),
        Kept("Wyślę Michały ofertę.", "Michał"),
        Kept("Wyślę Marki ofertę.", "Marek"),
        Kept("Wyślę Daniele ofertę.", "Daniel"),
        Kept("Wyślę Agat ofertę.", "Agata"),
        Kept("Wyślę Paul ofertę.", "Paula"),
        Kept("Spotkanie z Simonem przełożone, wyślę ofertę.", "Simone"),
        Kept("Wyślę link do prezentacji Simona.", "Simone"),
        Kept("Wyślę ofertę na adres Dominiki.", "Dominik"),
        Kept("Umówię spotkanie z zespołem Danieli.", "Daniel", event: true),
        Kept("Wyślę ofertę od pana Simona.", "Simone"),
        Kept("Wyślę jutro Simona prezentację.", "Simone"),
        Kept("Zaraz wyślę Emila notatki.", "Emilia"),
        // A call by name, also when the comma was not written down.
        Kept("Adrianie wyślę ofertę.", "Adrian"),
        Kept("Janie, wyślę ofertę.", "Jan"),
        Kept("Romanie, wyślę ofertę jutro.", "Roman"),
        // A pet form beside the full name.
        Kept("Wyślę Aleksandrze, czyli Oli, ofertę.", "Aleksandra"),
        Kept("Wyślę Danielkowi ofertę.", "Daniel"),
        Kept("Wyślę Julce ofertę.", "Julia"),
        Kept("Wyślę Jankowi ofertę.", "Jan", also: ["Janek"]),
        Kept("Wyślę Paulinie ofertę.", "Paul"),
        // Both of a pair are in the meeting.
        Kept("Wyślę Danieli ofertę.", "Daniel", also: ["Daniela"]),
        Kept("Wyślę Simonowi ofertę.", "Simone", also: ["Simon"]),
        Kept("Wyślę Paulowi umowę.", "Paul", also: ["Paula"]),
        // Their own name beside the other one.
        Kept("Wyślę ofertę Simone, a Simonowi dam znać.", "Simone"),
        Kept("Przygotuję dla Simona zestawienie i wyślę je Simone.", "Simone"),
        // English.
        Kept("I'll send the offer Simon asked for.", "Simone"),
        Kept("I'll send you Simon's notes.", "Simone"),
        Kept("I'll send the report from Daniel to the client.", "Daniela"),
        Kept("I'll send you the invoice and tell Paul.", "Paula"),
        // The one it goes to is spoken to in another clause than the similar name, or is one of "us".
        Kept("Skontaktuję się z Danielem i wyślę ci podsumowanie.", "Daniela"),
        Kept("Wyślę Danielowi umowę, a tobie ofertę.", "Daniela"),
        Kept("Napiszę do Simona i wyślę ci jego odpowiedź.", "Simone"),
        Kept("Umówię się z Kamilem i podeślę ci notatki.", "Kamila"),
        Kept("Zadzwonię do Dominika, a potem wyślę ci podsumowanie.", "Dominika"),
        Kept("Porozmawiam z Paulem i wyślę ci wycenę.", "Paula"),
        Kept("Porozmawiam z Danielą i wyślę ci wycenę.", "Daniel"),
        Kept("Napiszę do Danieli i dam ci znać mailem.", "Daniel"),
        Kept("I'll email Simon and send you the numbers.", "Simone"),
        Kept("I'll write to Paul and then send you a summary.", "Paula"),
        Kept("I'll send Danielle the invoice and email you a copy.", "Daniel"),
        Kept("Zadzwonię do Daniela i umówię nam spotkanie na środę o 10.", "Daniela", event: true),
        Kept("Porozmawiam z Danielem i umówię nam spotkanie w środę o 10.", "Daniela", event: true),
        Kept("Napiszę do Simona i umówię nas na czwartek o 11.", "Simone", event: true),
        Kept("I'll email Simon and book us a call on Tuesday at 3 pm.", "Simone", event: true),
        Kept("Umówię nam spotkanie z Paulem w środę o 10.", "Paula", event: true),
        Kept("I'll set up a meeting for us with Paul on Monday at 2 pm.", "Paula", event: true),
        Kept("Wyślę Kamilowi umowę i tobie też ją podeślę.", "Kamila"),
        Kept("Pokażę Gabrielowi projekt i wyślę ci jego uwagi.", "Gabriela"),
        Kept("Przekażę Aleksandrowi uwagi i wyślę ci poprawioną wersję.", "Aleksandra"),
        // The price of it: the words mean the other name, and the card does not ask.
        Kept("Umówię nas z Dominikiem na 15 w środę.", "Dominika", event: true),
        Kept("Mówiłam ci już, że wyślę Danielowi umowę.", "Daniela"),
    ]

    @Test(arguments: kept, [true, false])
    func anOrdinarySentenceKeepsTheGoodPerson(_ said: Kept, trusts: Bool) throws {
        let card = try card(
            Said(said.line, said.named), event: said.event, speakers: said.present, mentioning: true,
            trusts: trusts)
        #expect(people(card).map(\.name) == [said.named], "\(said)")
    }
}
