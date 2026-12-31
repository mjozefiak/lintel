import Testing

@testable import MeetingsPlugin

/// A question about two people names two different people (brief of 2026-12-29): a call, a copied case or a name
/// written a little differently beside the same surname is the one person the card has.
struct ActionOnePersonWarningTests {
    typealias Said = ActionTwoListsTests.Said

    private static func mails(_ lines: [(String, String)], _ meeting: [String]) throws -> [DetectedAction] {
        try ActionTwoListsTests.actions(
            "mail", lines.map { Said(text: $0.0, people: [$0.1], body: "Oferta.") }, people: meeting)
    }

    private static func shown(_ found: [DetectedAction]) -> String {
        found.map {
            "[\($0.names("to")) two=\($0.content.flags.mergedPeople ?? []) ready=\(ActionsEval.isReady($0))]"
        }.joined()
    }

    private static func isAsked(_ found: [DetectedAction]) -> Bool {
        found.contains { $0.content.flags.mergedPeople != nil }
    }

    /// The name, how it is called, and its genitive.
    static let called: [(String, String, String)] = [
        ("Marcin", "Marcinie", "Marcina"), ("Adam", "Adamie", "Adama"), ("Piotr", "Piotrze", "Piotra"),
        ("Paweł", "Pawle", "Pawła"), ("Michał", "Michale", "Michała"), ("Robert", "Robercie", "Roberta"),
        ("Aleksander", "Aleksandrze", "Aleksandra"), ("Radosław", "Radosławie", "Radosława"),
        ("Konrad", "Konradzie", "Konrada"), ("Igor", "Igorze", "Igora"), ("Kacper", "Kacprze", "Kacpra"),
        ("Ola", "Olu", "Oli"), ("Jan", "Janie", "Jana"),
    ]

    @Test(arguments: called) func aCallWithoutACommaIsThePersonOnTheCard(
        _ name: String, _ call: String, _ genitive: String
    ) throws {
        for meeting in [[name], ["Ola Nowa"]] {
            for line in ["Jasne \(call) wyślę ofertę.", "Wyślę ci ofertę \(call)."] {
                let found = try Self.mails([(line, name), ("Wyślę ofertę do \(genitive).", name)], meeting)
                #expect(!Self.isAsked(found), "\(line) \(meeting): \(Self.shown(found))")
                if meeting == [name] {
                    #expect(
                        found.allSatisfy { $0.names("to") == [name] }, "\(line) \(meeting): \(Self.shown(found))")
                }
            }
        }
    }

    @Test(arguments: [
        ("Marcin", "Marcinie", "Marcina"), ("Maciek", "Maćku", "Maćka"), ("Kuba", "Kubo", "Kuby"),
        ("Anna", "Anno", "Anny"), ("Marek", "Marku", "Marka"), ("Olka", "Olko", "Olki"),
    ]) func aCopiedCallIsOneCard(_ name: String, _ call: String, _ genitive: String) throws {
        for line in ["Jasne \(call) wyślę ofertę.", "\(call), wyślę ci ofertę."] {
            let found = try Self.mails([(line, call), ("Wyślę ofertę do \(genitive).", name)], [name])
            #expect(found.count == 1, "\(line): \(Self.shown(found))")
            #expect(!Self.isAsked(found), "\(line): \(Self.shown(found))")
            #expect(
                found.allSatisfy { $0.content.flags.leftOut == nil },
                "\(line): \(Self.shown(found)) \(found.map { $0.content.flags.leftOut ?? [] })")
        }
    }

    /// A word that fits two who are both in the meeting still asks.
    @Test(arguments: [
        ("Marcin", "Marcina", "Jasne Marcinie wyślę ofertę.", "Marcina"),
        ("Jan", "Jana", "Jasne Janie wyślę ofertę.", "Jana"),
        ("Robert", "Roberta", "Jasne Robercie wyślę ofertę.", "Roberta"),
    ]) func aCallThatFitsTwoWhoAreHereAsks(_ man: String, _ woman: String, _ line: String, _ genitive: String)
        throws
    {
        let found = try Self.mails([(line, man), ("Wyślę ofertę do \(genitive).", man)], [man, woman])
        #expect(Self.isAsked(found), "\(Self.shown(found))")
        #expect(!found.contains(where: ActionsEval.isReady), "\(Self.shown(found))")
    }

    /// Given, not called: the dative stays hers.
    @Test(arguments: [
        ("Wyślę ofertę Marcinie.", "Marcin"), ("Tak, wyślę ofertę Zenonie.", "Zenon"),
        ("Dobra wyślę ofertę Robercie.", "Robert"), ("Dzięki, zlecę Zenonie przygotowanie oferty.", "Zenon"),
        ("Jasne wyślę ofertę Marcinie Nowak.", "Marcin Nowak"),
    ]) func aDativeAfterAVerbThatGivesIsHers(line: String, name: String) throws {
        let found = try Self.mails([("Wyślę cennik do \(name).", name), (line, name)], ["Ola Nowa"])
        #expect(Self.isAsked(found), "\(Self.shown(found))")
    }

    // MARK: The same surname

    @Test(arguments: [
        ("Wyślę ofertę Marcinie Nowakowi.", "Marcin Nowak"), ("Wyślę ofertę Marcinie Nowakowi.", "Marcin"),
        ("Wyślę ofertę Marcinowi Nowakowi.", "Marcinem Nowak"),
        ("Wyślę ofertę do Marcina Nowaka.", "Marcinem Nowak"),
    ]) func oneNameBesideItsSurnameIsOnePerson(line: String, written: String) throws {
        for meeting in [["Marcin Nowak"], ["Ola"]] {
            for lines in [
                [(line, written)], [("Wyślę cennik Marcinowi Nowakowi.", "Marcin Nowak"), (line, written)],
            ] {
                let found = try Self.mails(lines, meeting)
                #expect(!Self.isAsked(found), "\(meeting): \(Self.shown(found))")
            }
        }
    }

    @Test func aLetterLeftOutBesideTheSameSurnameIsOnePerson() throws {
        let found = try Self.mails(
            [
                ("Wyślę ofertę. Krzysztof Lis dostanie ofertę.", "Krzysztof Lis"),
                ("Wyślę cennik, Krzystof Lis dostanie cennik.", "Krzystof Lis"),
            ], ["Krzysztof Lis"])
        #expect(found.count == 1, "\(Self.shown(found))")
    }

    @Test(arguments: [
        ("Jan Nowak", "Jana Nowak"), ("Daniel Nowak", "Daniela Nowak"), ("Marta Lis", "Maria Lis"),
        ("Marta Lis", "Marka Lis"),
        ("Radosław Nowak", "Radosława Nowak"),
        ("Marcin Nowak", "Marin Nowak"), ("Diana Nowak", "Dana Nowak"),
        ("Daniele Nowak", "Danielle Nowak"),
    ]) func twoRealNamesBesideOneSurnameStayTwo(one: String, other: String) throws {
        for meeting in [[one], [other], ["Ola"]] {
            let found = try Self.mails(
                [
                    ("Wyślę ofertę. \(one) dostanie ofertę.", one),
                    ("Wyślę cennik, \(other) dostanie cennik.", other),
                ], meeting)
            #expect(found.count == 2, "\(meeting): \(Self.shown(found))")
        }
    }

    /// "Karola", "Mirka" and so "Marcina" may be a woman's own name beside the same surname.
    @Test(arguments: [("Karol", "Karola"), ("Mirek", "Mirka"), ("Marcin", "Marcina")]) func aNameOnAStillAsks(
        _ man: String, _ written: String
    ) throws {
        for meeting in [["\(man) Nowak"], ["Ola"]] {
            let found = try Self.mails(
                [("Wyślę ofertę \(man)owi Nowakowi.".replacing("Mirekowi", with: "Mirkowi"), "\(written) Nowak")],
                meeting)
            #expect(Self.isAsked(found), "\(meeting): \(Self.shown(found))")
            #expect(!found.contains(where: ActionsEval.isReady), "\(meeting): \(Self.shown(found))")
        }
    }

    /// Without the surname beside it, the words name somebody else than the writer spelled.
    @Test(arguments: [
        "Wyślę ofertę Marcinowi Nowakowi, a cennik Marcinowi.",
        "Wyślę ofertę Marcinowi Nowakowi, a cennik Marcinowi Lisowi.",
    ]) func aCaseWithoutTheSameSurnameStillAsks(line: String) throws {
        let found = try Self.mails([(line, "Marcinem Nowak")], ["Ola"])
        #expect(Self.isAsked(found), "\(Self.shown(found))")
        #expect(!found.contains(where: ActionsEval.isReady), "\(Self.shown(found))")
    }

    /// A call with another surname beside it is another person.
    @Test func aCallWithAnotherSurnameIsAnotherPerson() throws {
        let found = try Self.mails(
            [("Marku, wyślę ci ofertę.", "Marku Lis"), ("Wyślę ofertę. Marek Nowak dostanie ofertę.", "Marek Nowak")],
            ["Ola"])
        #expect(!found.contains(where: ActionsEval.isReady), "\(Self.shown(found))")
        #expect(found.count > 1 || Self.isAsked(found), "\(Self.shown(found))")
    }

    /// The word of the first is not shown as the second.
    @Test func theWordOfTheFirstIsNotShownForTheSecond() throws {
        let found = try Self.mails(
            [("Wyślę ofertę Markowi.", "Marek"), ("Wyślę Markowi cennik.", "Mariusz")], ["Ola Nowa"])
        let named = found.flatMap { $0.content.flags.mergedPeople ?? [] }
        #expect(!named.contains("Markowi"), "\(named.map { Array($0.unicodeScalars.map(\.value)) })")
    }

    /// The second person is another, and no name of theirs can be shown: the question stays, with the word said.
    @Test func aSecondWhoseNameCannotBeShownIsShownByTheWordSaid() throws {
        let found = try Self.mails(
            [("Wyślę ofertę Markowi.", "Marek"), ("Wyślę ofertę Radkowi.", "Radosław")], ["Ola Nowa"])
        #expect(found.first?.content.flags.mergedPeople == ["Marek", "Radkowi"], "\(Self.shown(found))")
        #expect(!found.contains(where: ActionsEval.isReady), "\(Self.shown(found))")
    }

    /// No word of the quote is the second: the question is not taken off for that.
    @Test func aQuestionStaysWithoutAWordForTheSecond() throws {
        let found = try Self.mails(
            [("Wyślę ofertę Markowi.", "Marek"), ("Wyślę mu ofertę.", "Radosław")], ["Ola Nowa"])
        #expect(Self.isAsked(found), "\(Self.shown(found))")
        #expect(!found.contains(where: ActionsEval.isReady), "\(Self.shown(found))")
    }
}
