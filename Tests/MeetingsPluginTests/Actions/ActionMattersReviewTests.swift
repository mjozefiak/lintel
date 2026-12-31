import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// Ways a second matter went wrong, found in review on 2026-12-29: what the cards should be. Every sentence is made up.
/// The meeting is on Wednesday 2026-12-09.
struct ActionMattersReviewTests {
    private typealias Line = ActionMattersTests.Line
    private static let friday = ("2026-12-11", "w piątek")
    private static let monday = ("2026-12-14", "w poniedziałek")
    private static let tuesday = ("2026-12-15", "we wtorek")
    private static let enFriday = ("2026-12-11", "on Friday")
    private static let enMonday = ("2026-12-14", "on Monday")
    private static let enTuesday = ("2026-12-15", "on Tuesday")

    private static func offer(_ text: String, _ people: [String]) -> Line { .mail(text, people, title: "Offer") }

    private static func demo(
        _ text: String, _ people: [String], _ day: (String, String)? = nil, _ hour: String? = nil, _ said: String? = nil
    ) -> Line {
        var line = Line.demo(text, people, day: day, hour: hour)
        line.hourPhrase = said
        return line
    }

    /// 1. One sign that is two words ("½") in a line between the two.
    @Test(arguments: ["Mamy jeszcze ½ godziny.", "We have 1½ hours left."])
    func aFractionBetweenTwoMattersStopsNothing(_ said: String) throws {
        let found = try ActionMattersTests.cards([
            .mail("Wyślę ofertę Tomkowi.", ["Tomek"]), .said(said), .mail("Osobno wyślę ofertę Oli.", ["Ola"]),
        ])
        #expect(found == [.asking(["Ola"]), .asking(["Tomek"])] || found == [.asking(["Tomek"]), .asking(["Ola"])])
    }

    /// 1. Every sign that reads as two words ("½", "℅"): their places overlap, so nothing stands between them.
    @Test(arguments: [false, true]) func everySignOfTwoWordsStopsNothing(_ isEnglish: Bool) throws {
        let signs = (0x80...0x1FFFF).compactMap(Unicode.Scalar.init).map { String($0) }
            .filter { ActionText.tokens($0).count > 1 }
        #expect(signs.contains("½") && signs.contains("℅"))
        let said = signs.joined(separator: " ")
        let found = try ActionMattersTests.cards(
            isEnglish
                ? [
                    Self.offer("I will send the offer to Tom.", ["Tom"]), .said("We have \(said) hours left."),
                    Self.offer("I will also send the offer to Anna.", ["Anna"]),
                ]
                : [
                    .mail("Wyślę ofertę Tomkowi.", ["Tomek"]), .said("Mamy jeszcze \(said) godziny."),
                    .mail("Osobno wyślę ofertę Oli.", ["Ola"]),
                ])
        #expect(Set(found.map(\.people)) == (isEnglish ? [["Tom"], ["Anna"]] : [["Tomek"], ["Ola"]]), "\(found)")
    }

    /// 2. Whom the words take off the list does not come back to it.
    @Test(arguments: [false, true]) func whoIsTakenOffTheListStaysOff(_ isEnglish: Bool) throws {
        let lines: [Line] =
            isEnglish
            ? [
                Self.offer("I will send the offer to Tom and Anna.", ["Tom", "Anna"]),
                Self.offer("I will send the offer to Tom, not to Anna.", ["Tom"]),
            ]
            : [
                .mail("Wyślę ofertę Tomkowi i Oli.", ["Tomek", "Ola"]),
                .mail("Wyślę ofertę Tomkowi, nie Oli.", ["Tomek"]),
            ]
        let found = try ActionMattersTests.cards(lines)
        #expect(found.map(\.people) == [isEnglish ? ["Tom"] : ["Tomek"]], "\(found)")
    }

    /// 2. Nor does a later, shorter mention bring back whom the words took off.
    @Test(arguments: [false, true]) func whoIsTakenOffStaysOffLaterToo(_ isEnglish: Bool) throws {
        let lines: [Line] =
            isEnglish
            ? [
                Self.offer("I will send the offer to Tom, Anna and Kate.", ["Tom", "Anna", "Kate"]),
                Self.offer("I will send the offer to Tom, not to Anna.", ["Tom"]),
                Self.offer("I will email the offer to Tom.", ["Tom"]),
            ]
            : [
                .mail("Wyślę ofertę Tomkowi, Oli i Kubie.", ["Tomek", "Ola", "Kuba"]),
                .mail("Wyślę ofertę Tomkowi, nie Oli.", ["Tomek"]),
                .mail("Ofertę wyślę Tomkowi.", ["Tomek"]),
            ]
        let found = try ActionMattersTests.cards(lines)
        #expect(found.map(\.people) == [isEnglish ? ["Tom"] : ["Tomek"]], "\(found)")
        let all = isEnglish ? ["Tom", "Anna", "Kate"] : ["Tomek", "Ola", "Kuba"]
        #expect(try ActionMattersTests.warned(lines) == [all])
    }

    /// 2. A writer who still names whom the words take off is at odds with them: the card asks and names everybody,
    /// also whom its field does not have.
    @Test(arguments: [false, true]) func aWriterWhoStillNamesThemLosesNobody(_ isEnglish: Bool) throws {
        let lines: [Line] =
            isEnglish
            ? [
                Self.offer("I will send the offer to Tom, Anna and Kate.", ["Tom", "Anna", "Kate"]),
                Self.offer("I will send the offer to Tom, not to Anna.", ["Tom", "Anna"]),
            ]
            : [
                .mail("Wyślę ofertę Tomkowi, Oli i Kubie.", ["Tomek", "Ola", "Kuba"]),
                .mail("Wyślę ofertę Tomkowi, nie Oli.", ["Tomek", "Ola"]),
            ]
        let found = try ActionMattersTests.cards(lines)
        #expect(found.map(\.people) == [isEnglish ? ["Tom", "Anna"] : ["Tomek", "Ola"]], "\(found)")
        let all = isEnglish ? ["Tom", "Anna", "Kate"] : ["Tomek", "Ola", "Kuba"]
        #expect(try ActionMattersTests.warned(lines) == [all])
        #expect(found.allSatisfy { !$0.isReady }, "\(found)")
    }

    /// 3. A correction of the list leaves in the field who is on both, and names everybody; a shorter mention after
    /// it is another card.
    @Test(arguments: [false, true]) func aShorterMentionKeepsTheCorrectedList(_ isEnglish: Bool) throws {
        let lines: [Line] =
            isEnglish
            ? [
                Self.offer("I will send the offer to Tom and Anna.", ["Tom", "Anna"]),
                Self.offer("Actually I will send the offer to Kate and Anna.", ["Kate", "Anna"]),
                Self.offer("I will email the offer to Kate.", ["Kate"]),
            ]
            : [
                .mail("Wyślę ofertę Tomkowi i Oli.", ["Tomek", "Ola"]),
                .mail("Jednak wyślę ofertę Kubie i Oli.", ["Kuba", "Ola"]),
                .mail("Ofertę wyślę Kubie.", ["Kuba"]),
            ]
        let found = try ActionMattersTests.cards(lines)
        #expect(found.map(\.people) == (isEnglish ? [["Anna"], ["Kate"]] : [["Ola"], ["Kuba"]]), "\(found)")
        let all = isEnglish ? ["Tom", "Anna", "Kate"] : ["Tomek", "Ola", "Kuba"]
        #expect(try ActionMattersTests.warned(lines) == [all, []])
    }

    /// 3. A list restricted on purpose has nobody of the longer one; a shorter mention after it is another card.
    @Test(arguments: [false, true]) func aShorterMentionKeepsTheRestrictedList(_ isEnglish: Bool) throws {
        let lines: [Line] =
            isEnglish
            ? [
                Self.offer("I will send the offer to Tom, Anna and Kate.", ["Tom", "Anna", "Kate"]),
                Self.offer("I will send the offer only to Tom and Anna.", ["Tom", "Anna"]),
                Self.offer("I will email the offer to Tom.", ["Tom"]),
            ]
            : [
                .mail("Wyślę ofertę Tomkowi, Oli i Kubie.", ["Tomek", "Ola", "Kuba"]),
                .mail("Wyślę ofertę tylko Tomkowi i Oli.", ["Tomek", "Ola"]),
                .mail("Ofertę wyślę Tomkowi.", ["Tomek"]),
            ]
        let found = try ActionMattersTests.cards(lines)
        let expected: [Set<String>] = isEnglish ? [["Tom", "Anna"], ["Tom"]] : [["Tomek", "Ola"], ["Tomek"]]
        #expect(found.map(\.people) == expected, "\(found)")
    }

    /// 4. A thing said to be the second one is a card of its own also when its guests include those of the first, and
    /// it does not take the first one's day and hour.
    @Test(arguments: [false, true]) func aSecondThingWithMorePeopleIsItsOwn(_ isEnglish: Bool) throws {
        let lines: [Line] =
            isEnglish
            ? [
                Self.demo(
                    "I'll set up a demo with Tom on Friday at 10 am.", ["Tom"], Self.enFriday, "10:00", "at 10 am"),
                Self.demo("I'll set up a second demo with Tom and Anna.", ["Tom", "Anna"]),
            ]
            : [
                Self.demo("Umówię demo z Tomkiem w piątek o 10:00.", ["Tomek"], Self.friday, "10:00", "o 10:00"),
                Self.demo("Osobno umówię drugie demo z Tomkiem i Olą.", ["Tomek", "Ola"]),
            ]
        let found = try ActionMattersTests.cards(lines)
        #expect(found.count == 2, "\(found)")
        #expect(found.first { $0.people.count == 2 }?.when == "", "\(found)")
        #expect(found.first { $0.people.count == 1 }?.when.isEmpty == false, "\(found)")
    }

    /// 4. Also when the first one has nobody on it: the second takes none of its day.
    @Test(arguments: [false, true]) func aSecondThingTakesNoDayOfOneWithNobody(_ isEnglish: Bool) throws {
        let lines: [Line] =
            isEnglish
            ? [
                Self.demo("I'll set up a demo on Friday.", [], Self.enFriday),
                Self.demo("I'll set up a second demo with Anna.", ["Anna"]),
            ]
            : [
                Self.demo("Umówię demo w piątek.", [], Self.friday),
                Self.demo("Osobno umówię drugie demo z Olą.", ["Ola"]),
            ]
        let found = try ActionMattersTests.cards(lines)
        #expect(found.count == 2, "\(found)")
        #expect(found.first { !$0.people.isEmpty }?.when == "", "\(found)")
    }

    /// 4. "Drugie" about the same people on the same day is the same thing said again.
    @Test(arguments: [false, true]) func theSecondThingSaidAgainIsOneCard(_ isEnglish: Bool) throws {
        let lines: [Line] =
            isEnglish
            ? [
                Self.demo("I'll set up a demo with Tom on Friday.", ["Tom"], Self.enFriday),
                Self.demo("So I'll set up that second demo with Tom on Friday.", ["Tom"], Self.enFriday),
            ]
            : [
                Self.demo("Umówię demo z Tomkiem w piątek.", ["Tomek"], Self.friday),
                Self.demo("To drugie demo z Tomkiem umówię w piątek.", ["Tomek"], Self.friday),
            ]
        let found = try ActionMattersTests.cards(lines)
        #expect(found.count == 1, "\(found)")
    }

    /// 4. With more people, and words that both correct and count a second thing, both cards ask.
    @Test(arguments: [false, true]) func aCorrectedSecondThingWithMorePeopleAsks(_ isEnglish: Bool) throws {
        let lines: [Line] =
            isEnglish
            ? [
                Self.demo(
                    "I'll set up a demo with Tom on Friday at 10 am.", ["Tom"], Self.enFriday, "10:00", "at 10 am"),
                Self.demo("Actually I'll set up a second demo with Tom and Anna.", ["Tom", "Anna"]),
            ]
            : [
                Self.demo("Umówię demo z Tomkiem w piątek o 10:00.", ["Tomek"], Self.friday, "10:00", "o 10:00"),
                Self.demo("Jednak umówię drugie demo z Tomkiem i Olą.", ["Tomek", "Ola"]),
            ]
        let found = try ActionMattersTests.cards(lines)
        #expect(found.count == 2 && found.allSatisfy { $0.asks && !$0.isReady }, "\(found)")
        #expect(found.first { $0.people.count == 2 }?.when == "", "\(found)")
    }

    /// 5. A correction that names a person changes that person's matter, not the latest one.
    @Test(arguments: [false, true]) func aCorrectionGoesToThePersonItNames(_ isEnglish: Bool) throws {
        let first: Line
        let second: Line
        let later: Line
        if isEnglish {
            first = Self.demo(
                "I'll set up a demo with Tom on Friday at 10 am.", ["Tom"], Self.enFriday, "10:00", "at 10 am")
            second = Self.demo(
                "I'll also set up a demo with Anna on Monday at 2 pm.", ["Anna"], Self.enMonday, "14:00", "at 2 pm")
            later = Self.demo("Actually, I'll set up the demo with Tom on Tuesday.", ["Tom"], Self.enTuesday)
        } else {
            first = Self.demo("Umówię demo z Tomkiem w piątek o 10:00.", ["Tomek"], Self.friday, "10:00", "o 10:00")
            second = Self.demo(
                "Osobno umówię demo z Olą w poniedziałek o 14:00.", ["Ola"], Self.monday, "14:00", "o 14:00")
            later = Self.demo("Demo z Tomkiem jednak umówię we wtorek.", ["Tomek"], Self.tuesday)
        }
        let found = try ActionMattersTests.cards([first, second, later])
        let before = try ActionMattersTests.cards([first, second])
        let (tom, other): (Set<String>, Set<String>) = isEnglish ? (["Tom"], ["Anna"]) : (["Tomek"], ["Ola"])
        #expect(found.count == 2, "\(found)")
        #expect(found.first { $0.people == other }?.when == before.first { $0.people == other }?.when, "\(found)")
        #expect(!found.contains { $0.people == tom && $0.when == before.first { $0.people == tom }?.when }, "\(found)")
    }

    /// 5. With the day or the hour of the latest matter it may be about that one too: no card is ready.
    @Test(arguments: [(false, false), (false, true), (true, false), (true, true)])
    func aCorrectionOntoTheLatestTimeAsksEverywhere(_ isEnglish: Bool, _ isHour: Bool) throws {
        let first: Line
        let second: Line
        let later: Line
        if isEnglish {
            first = Self.demo(
                "I'll set up a demo with Tom on Friday at 10 am.", ["Tom"], Self.enFriday, "10:00", "at 10 am")
            second = Self.demo(
                "I'll also set up a demo with Anna on Monday at 2 pm.", ["Anna"], Self.enMonday, "14:00", "at 2 pm")
            later =
                isHour
                ? Self.demo("Actually, I'll set up the demo with Tom at 2 pm.", ["Tom"], nil, "14:00", "at 2 pm")
                : Self.demo("Actually, I'll set up the demo with Tom on Monday.", ["Tom"], Self.enMonday)
        } else {
            first = Self.demo("Umówię demo z Tomkiem w piątek o 10:00.", ["Tomek"], Self.friday, "10:00", "o 10:00")
            second = Self.demo(
                "Osobno umówię demo z Olą w poniedziałek o 14:00.", ["Ola"], Self.monday, "14:00", "o 14:00")
            later =
                isHour
                ? Self.demo("Demo z Tomkiem jednak umówię o 14:00.", ["Tomek"], nil, "14:00", "o 14:00")
                : Self.demo("Demo z Tomkiem jednak umówię w poniedziałek.", ["Tomek"], Self.monday)
        }
        let found = try ActionMattersTests.cards([first, second, later])
        #expect(found.count == 3 && found.allSatisfy { $0.asks && !$0.isReady }, "\(found)")
    }

    /// 5. An hour both matters have says nothing about which is meant: the named person's one changes.
    @Test(arguments: [false, true]) func anHourOfBothMattersGoesWithThePerson(_ isEnglish: Bool) throws {
        let first: Line
        let second: Line
        let later: Line
        if isEnglish {
            first = Self.demo(
                "I'll set up a demo with Tom on Friday at 10 am.", ["Tom"], Self.enFriday, "10:00", "at 10 am")
            second = Self.demo(
                "I'll also set up a demo with Anna on Monday at 10 am.", ["Anna"], Self.enMonday, "10:00", "at 10 am")
            later = Self.demo(
                "Actually, I'll set up the demo with Tom on Tuesday at 10 am.", ["Tom"], Self.enTuesday, "10:00",
                "at 10 am")
        } else {
            first = Self.demo("Umówię demo z Tomkiem w piątek o 10:00.", ["Tomek"], Self.friday, "10:00", "o 10:00")
            second = Self.demo(
                "Osobno umówię demo z Olą w poniedziałek o 10:00.", ["Ola"], Self.monday, "10:00", "o 10:00")
            later = Self.demo(
                "Demo z Tomkiem jednak umówię we wtorek o 10:00.", ["Tomek"], Self.tuesday, "10:00", "o 10:00")
        }
        let found = try ActionMattersTests.cards([first, second, later])
        let before = try ActionMattersTests.cards([first, second])
        let other: Set<String> = isEnglish ? ["Anna"] : ["Ola"]
        #expect(found.count == 2, "\(found)")
        #expect(found.first { $0.people == other } == before.first { $0.people == other }, "\(found)")
    }

    /// 7. "Not Tom" in a sentence about another thing, inside the quote, takes nothing back.
    @Test(arguments: [false, true]) func notTomAboutAnotherThingTakesNothingBack(_ isEnglish: Bool) throws {
        let lines: [Line] =
            isEnglish
            ? [
                Self.offer("I will send the offer to Tom.", ["Tom"]),
                Self.offer("I will send the offer to Anna. Kate will write the report, not Tom.", ["Anna"]),
            ]
            : [
                .mail("Wyślę ofertę Tomkowi.", ["Tomek"]),
                .mail("Wyślę ofertę Oli. Raport przygotuje Kuba, nie Tomek.", ["Ola"]),
            ]
        let found = try ActionMattersTests.cards(lines)
        #expect(Set(found.map(\.people)) == (isEnglish ? [["Tom"], ["Anna"]] : [["Tomek"], ["Ola"]]), "\(found)")
    }

    /// 7. A sentence of the quote that only sets somebody aside still does.
    @Test(arguments: [false, true]) func aSentenceThatOnlySetsAsideStillDoes(_ isEnglish: Bool) throws {
        let lines: [Line] =
            isEnglish
            ? [
                Self.offer("I will send the offer to Tom.", ["Tom"]),
                Self.offer("I will send the offer to Anna. Not to Tom.", ["Anna"]),
            ]
            : [
                .mail("Wyślę ofertę Tomkowi.", ["Tomek"]),
                .mail("Wyślę ofertę Oli. Nie Tomkowi.", ["Ola"]),
            ]
        let found = try ActionMattersTests.cards(lines)
        // One card with nobody in its field, as the two mentions have nobody in common (decision of 2026-12-29).
        #expect(found.map(\.people) == [[]], "\(found)")
    }
}
