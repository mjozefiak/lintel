import Testing

@testable import MeetingsPlugin

/// Beside one surname, first names a final "-a" apart ("Karol Nowak", "Karola Nowak") may be two people: the card
/// asks and nobody is lost. With the surname in the same case as the first name ("Karola Nowaka") they are one.
struct ActionFinalASurnameTests {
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

    private static func named(_ found: [DetectedAction]) -> Set<String> {
        Set(found.flatMap { $0.names("to") + ($0.content.flags.mergedPeople ?? []) })
    }

    @Test(arguments: [
        ("Karol Nowak", "Karola Nowak"), ("Mirek Nowak", "Mirka Nowak"), ("Karol Sikora", "Karola Sikora"),
        ("Carl Smith", "Carla Smith"),
    ]) func twoBesideOneSurnameAreNeverOnAReadyCard(one: String, other: String) throws {
        let isEnglish = one.hasSuffix("Smith")
        let first = isEnglish ? "I'll send the offer. \(one) gets the offer." : "Wyślę ofertę. \(one) dostanie ofertę."
        let second =
            isEnglish ? "I'll send the price list. \(other) gets it." : "Wyślę cennik, \(other) dostanie cennik."
        for meeting in [[one], [other], ["Ola"], [one, other]] {
            for lines in [[(first, one), (second, other)], [(second, other), (first, one)]] {
                let found = try Self.mails(lines, meeting)
                #expect(!found.contains(where: ActionsEval.isReady), "\(meeting): \(Self.shown(found))")
                #expect(Self.named(found).isSuperset(of: [one, other]), "\(meeting): \(Self.shown(found))")
            }
        }
    }

    /// The case is on the other one's surname: hers is still plain, so she may be somebody else.
    @Test func aCaseOfTheOtherSurnameDoesNotJoinThem() throws {
        let found = try Self.mails(
            [
                ("Poproszę Karola Nowaka o cennik.", "Karol Nowaka"),
                ("Wyślę cennik, Karola Nowak dostanie cennik.", "Karola Nowak"),
            ], ["Ola"])
        #expect(!found.contains(where: ActionsEval.isReady), "\(Self.shown(found))")
        #expect(found.contains { $0.content.flags.mergedPeople != nil } || found.count > 1, "\(Self.shown(found))")
    }

    @Test(arguments: [
        ("Karol Nowak", "Poproszę Karola Nowaka o cennik.", "Karola Nowak"),
        ("Karol Nowak", "Poproszę Karola Nowaka o cennik.", "Karola Nowaka"),
        ("Karol Nowak", "Wyślę cennik do Karola Nowaka.", "Karola Nowak"),
        ("Karol Nowak", "Poproszę Karola Nowaka o cennik.", "Karol Nowak"),
        ("Mirek Nowak", "Poproszę Mirka Nowaka o cennik.", "Mirka Nowak"),
        ("Karol Sikora", "Poproszę Karola Sikory o cennik.", "Karola Sikora"),
    ]) func aCaseOfBothNamesIsOnePerson(name: String, line: String, written: String) throws {
        for meeting in [[name], ["Ola"]] {
            let found = try Self.mails(
                [("Wyślę ofertę. \(name) dostanie ofertę.", name), (line, written)], meeting)
            #expect(found.count == 1, "\(meeting): \(Self.shown(found))")
            #expect(
                !found.contains { $0.content.flags.mergedPeople != nil }, "\(meeting): \(Self.shown(found))")
        }
    }
}
