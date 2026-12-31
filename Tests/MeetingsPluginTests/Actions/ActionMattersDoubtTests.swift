import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// In doubt the card asks (decision of 2026-12-29): a card is ready only when its people, day and hour
/// follow from the talk without guessing. Every sentence is made up. The meeting is on Wednesday 2026-12-09.
struct ActionMattersDoubtTests {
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

    // MARK: 1. A list put together from several mentions asks

    /// A. "Not Ola" about the report, then a shorter mention: the field has who is on both lists, the card asks and
    /// names the other too.
    @Test(arguments: [false, true]) func aShorterListAfterTalkAboutAnotherThingAsks(_ isEnglish: Bool) throws {
        let lines: [Line] =
            isEnglish
            ? [
                Self.offer("I will send the offer to Tom and Anna.", ["Tom", "Anna"]),
                .said("Kate will write the report, not Anna."),
                Self.offer("I will email the offer to Tom.", ["Tom"]),
            ]
            : [
                .mail("Wyślę ofertę Tomkowi i Oli.", ["Tomek", "Ola"]),
                .said("Raport przygotuje Kuba, nie Ola."),
                .mail("Ofertę wyślę Tomkowi.", ["Tomek"]),
            ]
        let found = try ActionMattersTests.cards(lines)
        #expect(found.map(\.people) == [isEnglish ? ["Tom"] : ["Tomek"]], "\(found)")
        #expect(try ActionMattersTests.warned(lines) == [isEnglish ? ["Tom", "Anna"] : ["Tomek", "Ola"]])
        #expect(found.allSatisfy { !$0.isReady }, "\(found)")
    }

    /// B. "Tylko" about a signature restricts nothing: each list is a card of its own, and every card asks.
    @Test(arguments: [false, true]) func aWordAboutAnotherThingDoesNotRestrictTheList(_ isEnglish: Bool) throws {
        let lines: [Line] =
            isEnglish
            ? [
                Self.offer("I will send the offer to Tom, Anna and Kate.", ["Tom", "Anna", "Kate"]),
                Self.offer("I will send the offer to Tom and Anna. I only need the signature.", ["Tom", "Anna"]),
                Self.offer("I will email the offer to Tom.", ["Tom"]),
            ]
            : [
                .mail("Wyślę ofertę Tomkowi, Oli i Kubie.", ["Tomek", "Ola", "Kuba"]),
                .mail("Wyślę ofertę Tomkowi i Oli. Brakuje mi tylko podpisu.", ["Tomek", "Ola"]),
                .mail("Ofertę wyślę Tomkowi.", ["Tomek"]),
            ]
        let found = try ActionMattersTests.cards(lines)
        let expected: [Set<String>] =
            isEnglish
            ? [["Tom", "Anna", "Kate"], ["Tom", "Anna"], ["Tom"]]
            : [["Tomek", "Ola", "Kuba"], ["Tomek", "Ola"], ["Tomek"]]
        #expect(found.map(\.people) == expected, "\(found)")
        #expect(found.allSatisfy { !$0.isReady }, "\(found)")
    }

    /// A shorter list with no word that restricts is another card, and both ask.
    @Test(arguments: [false, true]) func aShortenedListAsks(_ isEnglish: Bool) throws {
        let lines: [Line] =
            isEnglish
            ? [
                Self.offer("I will send the offer to Tom and Anna.", ["Tom", "Anna"]),
                Self.offer("I will email the offer to Tom.", ["Tom"]),
            ]
            : [
                .mail("Wyślę ofertę Tomkowi i Oli.", ["Tomek", "Ola"]),
                .mail("Ofertę wyślę Tomkowi.", ["Tomek"]),
            ]
        let found = try ActionMattersTests.cards(lines)
        let expected: [Set<String>] = isEnglish ? [["Tom", "Anna"], ["Tom"]] : [["Tomek", "Ola"], ["Tomek"]]
        #expect(found.map(\.people) == expected, "\(found)")
        #expect(found.allSatisfy { !$0.isReady }, "\(found)")
    }

    /// Lists that differ keep in the field who is on each of them; the card asks and names everybody.
    @Test(arguments: [false, true]) func takenOffInAnotherSentenceAsks(_ isEnglish: Bool) throws {
        let lines: [Line] =
            isEnglish
            ? [
                Self.offer("I will send the offer to Tom, Anna and Kate.", ["Tom", "Anna", "Kate"]),
                Self.offer("I will send the offer to Tom, not to Anna.", ["Tom"]),
            ]
            : [
                .mail("Wyślę ofertę Tomkowi, Oli i Kubie.", ["Tomek", "Ola", "Kuba"]),
                .mail("Wyślę ofertę Tomkowi, nie Oli.", ["Tomek"]),
            ]
        let found = try ActionMattersTests.cards(lines)
        #expect(found.map(\.people) == [isEnglish ? ["Tom"] : ["Tomek"]], "\(found)")
        let all = isEnglish ? ["Tom", "Anna", "Kate"] : ["Tomek", "Ola", "Kuba"]
        #expect(try ActionMattersTests.warned(lines) == [all])
        #expect(found.allSatisfy { !$0.isReady }, "\(found)")
    }

    /// G. Whom a conjunction joins to the one taken off is taken off with them.
    @Test(arguments: [
        (true, "I will send the offer to Tom, not to Anna or Kate."),
        (true, "I will send the offer to Tom, not to Anna and Kate."),
        (false, "Wyślę ofertę Tomkowi, nie Oli ani Kubie."),
        (false, "Wyślę ofertę Tomkowi, nie Oli i Kubie."),
    ])
    func everybodyJoinedToTheOneTakenOffIsOff(_ isEnglish: Bool, _ said: String) throws {
        let lines: [Line] =
            isEnglish
            ? [
                Self.offer("I will send the offer to Tom, Anna and Kate.", ["Tom", "Anna", "Kate"]),
                Self.offer(said, ["Tom"]),
            ]
            : [
                .mail("Wyślę ofertę Tomkowi, Oli i Kubie.", ["Tomek", "Ola", "Kuba"]),
                .mail(said, ["Tomek"]),
            ]
        let found = try ActionMattersTests.cards(lines)
        #expect(found.map(\.people) == [isEnglish ? ["Tom"] : ["Tomek"]], "\(found)")
    }

    /// One person swapped for another is one card, which asks: a mail and an event.
    @Test(arguments: [(false, false), (false, true), (true, false), (true, true)])
    func aSwapOfTheOnlyPersonAsks(_ isEnglish: Bool, _ isEvent: Bool) throws {
        let lines: [Line] =
            switch (isEnglish, isEvent) {
            case (false, false):
                [.mail("Wyślę ofertę Tomkowi.", ["Tomek"]), .mail("Wyślę ofertę nie Tomkowi, tylko Oli.", ["Ola"])]
            case (true, false):
                [
                    Self.offer("I will send the offer to Tom.", ["Tom"]),
                    Self.offer("I will send the offer not to Tom, only to Anna.", ["Anna"]),
                ]
            case (false, true):
                [
                    Self.demo("Umówię demo z Tomkiem w piątek o 10:00.", ["Tomek"], Self.friday, "10:00", "o 10:00"),
                    Self.demo(
                        "Umówię demo nie z Tomkiem, tylko z Olą w piątek o 10:00.", ["Ola"], Self.friday, "10:00",
                        "o 10:00"),
                ]
            case (true, true):
                [
                    Self.demo(
                        "I'll set up a demo with Tom on Friday at 10 am.", ["Tom"], Self.enFriday, "10:00", "at 10 am"),
                    Self.demo(
                        "I'll set up a demo not with Tom, only with Anna on Friday at 10 am.", ["Anna"], Self.enFriday,
                        "10:00", "at 10 am"),
                ]
            }
        let found = try ActionMattersTests.cards(lines)
        // Nobody is in both mentions, so nobody is in the field (decision of 2026-12-29).
        #expect(found.map(\.people) == [[]], "\(found)")
        #expect(found.allSatisfy { !$0.isReady && $0.asks }, "\(found)")
    }

    /// Somebody else for one of two leaves it open what becomes of the other: the card asks.
    @Test(arguments: [(false, false), (false, true), (true, false), (true, true)])
    func aSwapThatLeavesSomebodyOpenAsks(_ isEnglish: Bool, _ isEvent: Bool) throws {
        let lines: [Line] =
            switch (isEnglish, isEvent) {
            case (false, false):
                [
                    .mail("Wyślę ofertę Tomkowi i Oli.", ["Tomek", "Ola"]),
                    .mail("Wyślę ofertę nie Oli, tylko Kubie.", ["Kuba"]),
                ]
            case (true, false):
                [
                    Self.offer("I will send the offer to Tom and Anna.", ["Tom", "Anna"]),
                    Self.offer("I will send the offer not to Anna, only to Kate.", ["Kate"]),
                ]
            case (false, true):
                [
                    Self.demo("Umówię demo z Tomkiem i Olą w piątek.", ["Tomek", "Ola"], Self.friday),
                    Self.demo("Umówię demo nie z Olą, tylko z Kubą.", ["Kuba"]),
                ]
            case (true, true):
                [
                    Self.demo("I'll set up a demo with Tom and Anna on Friday.", ["Tom", "Anna"], Self.enFriday),
                    Self.demo("I'll set up a demo not with Anna, only with Kate.", ["Kate"]),
                ]
            }
        let found = try ActionMattersTests.cards(lines)
        // Nobody is in both mentions, so nobody is in the field (decision of 2026-12-29).
        #expect(found.map(\.people) == [[]], "\(found)")
        #expect(found.allSatisfy { !$0.isReady && $0.asks }, "\(found)")
    }

    /// Nobody comes back from an earlier list: the card asks and names everybody.
    @Test(arguments: [false, true]) func whoComesBackMakesTheCardAsk(_ isEnglish: Bool) throws {
        let lines: [Line] =
            isEnglish
            ? [
                Self.offer("I will send the offer to Tom, Anna and Kate.", ["Tom", "Anna", "Kate"]),
                Self.offer("I will send the offer to Kate, not to Anna.", ["Kate"]),
            ]
            : [
                .mail("Wyślę ofertę Tomkowi, Oli i Kubie.", ["Tomek", "Ola", "Kuba"]),
                .mail("Wyślę ofertę Kubie, nie Oli.", ["Kuba"]),
            ]
        let found = try ActionMattersTests.cards(lines)
        #expect(found.map(\.people) == [isEnglish ? ["Kate"] : ["Kuba"]], "\(found)")
        let all = isEnglish ? ["Tom", "Anna", "Kate"] : ["Tomek", "Ola", "Kuba"]
        #expect(try ActionMattersTests.warned(lines) == [all])
        #expect(found.allSatisfy { !$0.isReady }, "\(found)")
    }

    /// Somebody excluded beside another sentence about the report: the field has the one both lists have.
    @Test(arguments: [false, true]) func whoIsJoinedToNobodyOffStays(_ isEnglish: Bool) throws {
        let lines: [Line] =
            isEnglish
            ? [
                Self.offer("I will send the offer to Tom, Anna and Kate.", ["Tom", "Anna", "Kate"]),
                Self.offer("I will send the offer to Tom, not to Anna and Kate will write the report.", ["Tom"]),
            ]
            : [
                .mail("Wyślę ofertę Tomkowi, Oli i Kubie.", ["Tomek", "Ola", "Kuba"]),
                .mail("Wyślę ofertę Tomkowi, nie Oli i Kuba napisze raport.", ["Tomek"]),
            ]
        let found = try ActionMattersTests.cards(lines)
        #expect(found.map(\.people) == [isEnglish ? ["Tom"] : ["Tomek"]], "\(found)")
        let all = isEnglish ? ["Tom", "Anna", "Kate"] : ["Tomek", "Ola", "Kuba"]
        #expect(try ActionMattersTests.warned(lines) == [all])
        #expect(found.allSatisfy { !$0.isReady }, "\(found)")
    }

    // MARK: 2. A strong word of a second thing

    /// E. A strong word wins over a shorter list: the second one is its own card and takes no day of the first.
    @Test(arguments: [false, true]) func aSecondThingWithFewerPeopleIsItsOwn(_ isEnglish: Bool) throws {
        let lines: [Line] =
            isEnglish
            ? [
                Self.demo(
                    "I'll set up a demo with Tom and Anna on Friday at 10 am.", ["Tom", "Anna"], Self.enFriday,
                    "10:00", "at 10 am"),
                Self.demo("I'll set up a second demo only with Tom.", ["Tom"]),
            ]
            : [
                Self.demo(
                    "Umówię demo z Tomkiem i Olą w piątek o 10:00.", ["Tomek", "Ola"], Self.friday, "10:00", "o 10:00"),
                Self.demo("Osobno umówię drugie demo tylko z Tomkiem.", ["Tomek"]),
            ]
        let found = try ActionMattersTests.cards(lines)
        #expect(found.count == 2, "\(found)")
        #expect(found.first { $0.people.count == 2 }?.when.isEmpty == false, "\(found)")
        #expect(found.first { $0.people.count == 1 }?.when == "", "\(found)")
    }

    /// F. "Not Tom" about another thing, in another sentence than the promise, does not beat a strong word.
    @Test(arguments: [false, true]) func aSecondThingBeatsAnExclusionOfAnotherSentence(_ isEnglish: Bool) throws {
        let lines: [Line] =
            isEnglish
            ? [
                Self.demo(
                    "I'll set up a demo with Tom on Friday at 10 am.", ["Tom"], Self.enFriday, "10:00", "at 10 am"),
                Self.demo("I'll set up a separate demo with Anna. Anna will write the report, not Tom.", ["Anna"]),
            ]
            : [
                Self.demo("Umówię demo z Tomkiem w piątek o 10:00.", ["Tomek"], Self.friday, "10:00", "o 10:00"),
                Self.demo("Osobno umówię demo z Olą. Raport przygotuje Ola, nie Tomek.", ["Ola"]),
            ]
        let found = try ActionMattersTests.cards(lines)
        #expect(found.count == 2, "\(found)")
        let (tom, other): (Set<String>, Set<String>) = isEnglish ? (["Tom"], ["Anna"]) : (["Tomek"], ["Ola"])
        #expect(found.first { $0.people == tom }?.when.isEmpty == false, "\(found)")
        #expect(found.first { $0.people == other }?.when == "", "\(found)")
    }

    // MARK: 3. A weak word with everybody of the first one

    /// A longer list with no word that corrects is another card, and both ask.
    @Test(arguments: [false, true]) func somebodyMoreWithNoCorrectionIsACardThatAsks(_ isEnglish: Bool) throws {
        let lines: [Line] =
            isEnglish
            ? [
                Self.demo("I'll set up the review with Anna on Friday.", ["Anna"], Self.enFriday),
                Self.demo("I'll also invite Tom to the review with Anna.", ["Anna", "Tom"]),
            ]
            : [
                Self.demo("Umówię przegląd z Olą w piątek.", ["Ola"], Self.friday),
                Self.demo("Dodatkowo na przegląd z Olą zaproszę Tomka.", ["Ola", "Tomek"]),
            ]
        let found = try ActionMattersTests.cards(lines)
        let expected: [Set<String>] = isEnglish ? [["Anna"], ["Anna", "Tom"]] : [["Ola"], ["Ola", "Tomek"]]
        #expect(found.map(\.people) == expected, "\(found)")
        #expect(found.allSatisfy { $0.asks && !$0.isReady }, "\(found)")
    }

    /// The words name the one the matter has, the writer only who comes: a card for each, both asking.
    @Test(arguments: [false, true]) func somebodyNamedOnlyByTheWriterHasACardOfTheirOwn(_ isEnglish: Bool) throws {
        let lines: [Line] =
            isEnglish
            ? [
                Self.demo("I'll set up the review with Anna on Friday.", ["Anna"], Self.enFriday),
                Self.demo("I'll additionally invite Tom to the review with Anna.", ["Tom"]),
            ]
            : [
                Self.demo("Umówię przegląd z Olą w piątek.", ["Ola"], Self.friday),
                Self.demo("Dodatkowo na przegląd z Olą zaproszę Tomka.", ["Tomek"]),
            ]
        let found = try ActionMattersTests.cards(lines)
        #expect(found.map(\.people) == (isEnglish ? [["Anna"], ["Tom"]] : [["Ola"], ["Tomek"]]), "\(found)")
        #expect(found.allSatisfy { $0.asks && !$0.isReady }, "\(found)")
        // The other card takes no day of the first.
        #expect(found.map(\.when.isEmpty) == [false, true], "\(found)")
    }

    /// Also a mail: one to somebody more, with no word that corrects, is another card.
    @Test(arguments: [false, true]) func alsoToOneMoreIsAnotherMailThatAsks(_ isEnglish: Bool) throws {
        let lines: [Line] =
            isEnglish
            ? [
                Self.offer("I will send the offer to Tom.", ["Tom"]),
                Self.offer("I will additionally send the offer to Tom and Anna.", ["Tom", "Anna"]),
            ]
            : [
                .mail("Wyślę ofertę Tomkowi.", ["Tomek"]),
                .mail("Dodatkowo wyślę ofertę Tomkowi i Oli.", ["Tomek", "Ola"]),
            ]
        let found = try ActionMattersTests.cards(lines)
        let expected: [Set<String>] = isEnglish ? [["Tom"], ["Tom", "Anna"]] : [["Tomek"], ["Tomek", "Ola"]]
        #expect(found.map(\.people) == expected, "\(found)")
        #expect(found.allSatisfy { !$0.isReady }, "\(found)")
    }

    /// At another day it is not the same thing: two cards.
    @Test(arguments: [false, true]) func somebodyMoreAtAnotherDayIsAnotherThing(_ isEnglish: Bool) throws {
        let lines: [Line] =
            isEnglish
            ? [
                Self.demo("I'll set up the review with Anna on Friday.", ["Anna"], Self.enFriday),
                Self.demo(
                    "I'll additionally set up a review with Anna and Tom on Monday.", ["Anna", "Tom"], Self.enMonday),
            ]
            : [
                Self.demo("Umówię przegląd z Olą w piątek.", ["Ola"], Self.friday),
                Self.demo("Dodatkowo umówię przegląd z Olą i Tomkiem w poniedziałek.", ["Ola", "Tomek"], Self.monday),
            ]
        let found = try ActionMattersTests.cards(lines)
        #expect(found.count == 2, "\(found)")
    }

    // MARK: 4. A correction that may be about more than one matter

    /// C. and D. Both demos have Tom: every one of them asks and no hour is carried over.
    @Test(arguments: [(false, false), (false, true), (true, false), (true, true)])
    func aCorrectionThatFitsTwoMattersAsksInBoth(_ isEnglish: Bool, _ hasTerm: Bool) throws {
        let first: Line
        let second: Line
        let later: Line
        if isEnglish {
            first = Self.demo(
                "I'll set up a demo with Tom on Friday at 10 am.", ["Tom"], Self.enFriday, "10:00", "at 10 am")
            second =
                hasTerm
                ? Self.demo(
                    "I'll set up a separate demo with Tom and Anna on Monday at 2 pm.", ["Tom", "Anna"], Self.enMonday,
                    "14:00", "at 2 pm")
                : Self.demo("I'll set up a separate second demo with Tom and Anna.", ["Tom", "Anna"])
            later = Self.demo("Actually, I'll set up the first demo only with Tom on Tuesday.", ["Tom"], Self.enTuesday)
        } else {
            first = Self.demo("Umówię demo z Tomkiem w piątek o 10:00.", ["Tomek"], Self.friday, "10:00", "o 10:00")
            second =
                hasTerm
                ? Self.demo(
                    "Osobno umówię demo z Tomkiem i Olą w poniedziałek o 14:00.", ["Tomek", "Ola"], Self.monday,
                    "14:00", "o 14:00")
                : Self.demo("Osobno umówię drugie demo z Tomkiem i Olą.", ["Tomek", "Ola"])
            later = Self.demo("Pierwsze demo tylko z Tomkiem jednak umówię we wtorek.", ["Tomek"], Self.tuesday)
        }
        let found = try ActionMattersTests.cards([first, second, later])
        #expect(found.allSatisfy { !$0.isReady && $0.asks }, "\(found)")
        #expect(found.contains { $0.people.count == 2 }, "\(found)")
        // The new day stands on a card with no hour: the one the later words give alone.
        let alone = try #require(try ActionMattersTests.cards([later]).first?.when)
        #expect(found.contains { $0.when == alone }, "\(found)")
    }

    /// A correction that names nobody may be about either matter: both ask and neither hour is taken over.
    @Test(arguments: [false, true]) func aCorrectionThatNamesNobodyAsksInBoth(_ isEnglish: Bool) throws {
        let lines: [Line] =
            isEnglish
            ? [
                Self.demo(
                    "I'll set up a demo with Tom on Friday at 10 am.", ["Tom"], Self.enFriday, "10:00", "at 10 am"),
                Self.demo(
                    "I'll set up a separate demo with Anna on Monday at 2 pm.", ["Anna"], Self.enMonday, "14:00",
                    "at 2 pm"),
                Self.demo("Actually, I'll set up the demo on Tuesday.", [], Self.enTuesday),
            ]
            : [
                Self.demo("Umówię demo z Tomkiem w piątek o 10:00.", ["Tomek"], Self.friday, "10:00", "o 10:00"),
                Self.demo(
                    "Osobno umówię demo z Olą w poniedziałek o 14:00.", ["Ola"], Self.monday, "14:00", "o 14:00"),
                Self.demo("Demo jednak umówię we wtorek.", [], Self.tuesday),
            ]
        let found = try ActionMattersTests.cards(lines)
        let alone = try #require(try ActionMattersTests.cards([lines[2]]).first?.when)
        #expect(found.count == 3 && found.allSatisfy { $0.asks && !$0.isReady }, "\(found)")
        #expect(found.contains { $0.when == alone && $0.people.isEmpty }, "\(found)")
    }

    // MARK: 5. Ordinary ways to a ready card (review of 5c56acd0)

    /// The people, day and hour a mention says go to the matter that has them, whomever it sets aside besides.
    @Test func whomAMentionSetsAsideTakesNoHourToIt() throws {
        let found = try ActionMattersTests.cards([
            Self.tomFriday,
            Self.demo("Osobno umówię demo z Olą w poniedziałek o 14:00.", ["Ola"], Self.monday, "14:00", "o 14:00"),
            Self.demo("W poniedziałek umówię demo z Olą, bez Tomka.", ["Ola"], Self.monday),
        ])
        #expect(found.map(\.people) == [["Tomek"], ["Ola"]], "\(found)")
        #expect(found.allSatisfy { !$0.isReady && $0.asks }, "\(found)")
        #expect(found.first?.when != found.last?.when, "\(found)")
    }

    /// "Tylko" of the next sentence is about the signature.
    @Test(arguments: [false, true]) func onlyAboutSomethingElseShortensNothing(_ isEnglish: Bool) throws {
        let lines: [Line] =
            isEnglish
            ? [
                Self.offer("I will send the offer to Tom, Anna and Kate.", ["Tom", "Anna", "Kate"]),
                Self.offer("I will send the offer to Tom and Anna. I only need the signature.", ["Tom", "Anna"]),
            ]
            : [
                .mail("Wyślę ofertę Tomkowi, Oli i Kubie.", ["Tomek", "Ola", "Kuba"]),
                .mail("Wyślę ofertę Tomkowi i Oli. Brakuje mi tylko podpisu.", ["Tomek", "Ola"]),
            ]
        let found = try ActionMattersTests.cards(lines)
        let expected: [Set<String>] =
            isEnglish
            ? [["Tom", "Anna", "Kate"], ["Tom", "Anna"]] : [["Tomek", "Ola", "Kuba"], ["Tomek", "Ola"]]
        #expect(found.map(\.people) == expected, "\(found)")
        #expect(found.allSatisfy { !$0.isReady }, "\(found)")
    }

    /// "Nie Ola" of the sentence about the report: the card asks whether these are two things and names Ola, whom
    /// the field does not have.
    @Test(arguments: [false, true]) func aSentenceAboutTheReportTakesNobodyOff(_ isEnglish: Bool) throws {
        let lines: [Line] =
            isEnglish
            ? [
                Self.offer("I will send the offer to Tom and Anna.", ["Tom", "Anna"]),
                Self.offer("I will email the offer to Tom. Tom will write the report, not Anna.", ["Tom"]),
            ]
            : [
                .mail("Wyślę ofertę Tomkowi i Oli.", ["Tomek", "Ola"]),
                .mail("Ofertę wyślę Tomkowi. Raport przygotuje Tomek, nie Ola.", ["Tomek"]),
            ]
        let found = try ActionMattersTests.cards(lines)
        #expect(found.map(\.people) == [isEnglish ? ["Tom"] : ["Tomek"]], "\(found)")
        #expect(try ActionMattersTests.warned(lines) == [isEnglish ? ["Tom", "Anna"] : ["Tomek", "Ola"]])
        #expect(found.allSatisfy { !$0.isReady }, "\(found)")
    }

    /// A second thing is one before "bez Oli" shortens anything: the first keeps both.
    @Test(arguments: [false, true]) func aSecondThingWithoutSomebodyLeavesTheFirst(_ isEnglish: Bool) throws {
        let lines: [Line] =
            isEnglish
            ? [
                Self.offer("I will send the offer to Tom and Anna.", ["Tom", "Anna"]),
                Self.offer("Separately, I will send another offer to Tom, without Anna.", ["Tom"]),
            ]
            : [
                .mail("Wyślę ofertę Tomkowi i Oli.", ["Tomek", "Ola"]),
                .mail("Osobno wyślę drugą ofertę Tomkowi, bez Oli.", ["Tomek"]),
            ]
        let found = try ActionMattersTests.cards(lines)
        let both: Set<String> = isEnglish ? ["Tom", "Anna"] : ["Tomek", "Ola"]
        #expect(found.map(\.people) == [both, [isEnglish ? "Tom" : "Tomek"]], "\(found)")
    }

    /// "Też" never takes the place of the list, also beside a word that corrects.
    @Test(arguments: [false, true]) func alsoNeverTakesThePlaceOfTheList(_ isEnglish: Bool) throws {
        let lines: [Line] =
            isEnglish
            ? [
                Self.offer("I will send the offer to Tom and Anna.", ["Tom", "Anna"]),
                Self.offer("Actually, I will send the offer to Kate too.", ["Kate"]),
            ]
            : [
                .mail("Wyślę ofertę Tomkowi i Oli.", ["Tomek", "Ola"]),
                .mail("Ofertę wyślę jednak też Kubie.", ["Kuba"]),
            ]
        let found = try ActionMattersTests.cards(lines)
        let expected: [Set<String>] = isEnglish ? [["Tom", "Anna"], ["Kate"]] : [["Tomek", "Ola"], ["Kuba"]]
        #expect(found.map(\.people) == expected, "\(found)")
        #expect(found.allSatisfy { !$0.isReady && $0.asks }, "\(found)")
    }

    /// Whom a shortened card leaves out without a word of it is named on the card.
    @Test func whomOnlyLeftOutIsNamed() throws {
        let lines: [Line] = [
            .mail("Wyślę ofertę Tomkowi i Oli.", ["Tomek", "Ola"]), .mail("Wyślę ofertę tylko Oli.", ["Ola"]),
        ]
        let document = PipelineFixtures.document(
            lines.map { (PipelineFixtures.marta, $0.text) }, speakers: ActionMattersTests.speakers)
        let outcome = try PipelineFixtures.pipeline(document).detect([
            PipelineFixtures.answer(lines.compactMap(\.action))
        ])
        // The question whether these are two things names him, so he is not said to be left out as well
        // (decision of 2026-12-29).
        #expect(outcome.actions.map(\.content.flags.leftOut) == [nil])
        #expect(outcome.actions.map(\.content.flags.mergedPeople) == [["Tomek", "Ola"]])
        #expect(outcome.actions.map(\.content.readiness) == [.needsYou])
    }

    /// Two cards for the same people and no other day would send the same twice: both ask.
    @Test func twoCardsForTheSameBothAsk() throws {
        let found = try ActionMattersTests.cards([
            .mail("Wyślę ofertę Tomkowi.", ["Tomek"]), .mail("Dodatkowo wyślę ofertę Oli.", ["Ola"]),
            .mail("Zamiast Tomka wyślę ofertę Oli.", ["Ola"]),
        ])
        #expect(found.map(\.people) == [["Tomek"], ["Ola"]], "\(found)")
        #expect(found.allSatisfy { !$0.isReady && $0.asks }, "\(found)")
    }

    /// Forty mentions of one title take about twice as long as twenty, the gate at the end included.
    @Test func theMentionsOfOneMatterAreJoinedInLinearTime() throws {
        try expectLinearTime("mentions of one matter", 20) { count in
            let offers = (0..<count).map { index in
                "Wyślę ofertę numer \(index) " + (index == 0 ? "Tomkowi i Oli." : "tylko Oli.")
            }
            let checker = ActionGuard(
                meeting: ActionGuard.Meeting(
                    date: ActionTestFixtures.day(2026, 12, 9),
                    speakers: [ActionGuard.Speaker(id: "1", label: "Marta", isSelf: true, channel: .mic)],
                    utterances: offers.enumerated().map { index, text in
                        ActionGuard.Utterance(id: index + 1, speakerID: "1", speaker: "Marta", text: text)
                    }))
            let kept = checker.check(
                offers.enumerated().map { index, text in
                    ActionGuard.Proposal(
                        kind: .mail, quote: String(text.dropLast()), speaker: "Marta", title: "Oferta",
                        to: (index == 0 ? ["Tomek", "Ola"] : ["Ola"]).map { ActionPerson(name: $0) })
                }
            ).kept
            return {
                let outcome = ActionMerger.outcome(of: kept, withdrawing: [], reported: [])
                #expect(outcome.actions.count == 1)
            }
        }
    }

    /// The hour said with one day does not come along to another without a word of the change.
    @Test(arguments: [false, true]) func anHourDoesNotComeAlongToAnotherDay(_ isEnglish: Bool) throws {
        let lines: [Line] =
            isEnglish
            ? [
                Self.demo(
                    "I'll set up a demo with Tom on Friday at 10 am.", ["Tom"], Self.enFriday, "10:00", "at 10 am"),
                Self.demo("On Monday I'll set up a demo with Anna, without Tom.", ["Anna"], Self.enMonday),
            ]
            : [Self.tomFriday, Self.demo("W poniedziałek umówię demo z Olą, bez Tomka.", ["Ola"], Self.monday)]
        let found = try ActionMattersTests.cards(lines)
        // Nobody is in both mentions, so nobody is in the field (decision of 2026-12-29).
        #expect(found.map(\.people) == [[]], "\(found)")
        #expect(found.allSatisfy { !$0.isReady && $0.asks }, "\(found)")
    }

    /// "Kate instead of Anna" after "only with Tom": nothing was said of Tom, so the card names him and asks.
    @Test func somebodyElseSetAsideDoesNotSetAsideTheOnlyOne() throws {
        let found = try ActionMattersTests.cards([
            Self.demo(
                "I'll set up a demo with Tom and Anna on Friday at 10 am.", ["Tom", "Anna"], Self.enFriday, "10:00",
                "at 10 am"),
            Self.demo("I'll set up a demo only with Tom.", ["Tom"]),
            Self.demo("I'll set up a demo with Kate instead of Anna.", ["Kate"]),
        ])
        // Nobody is in every mention, so nobody is in the field (decision of 2026-12-29).
        #expect(found.map(\.people) == [[]], "\(found)")
        #expect(found.allSatisfy { !$0.isReady && $0.asks }, "\(found)")
    }

    /// After two demos a sentence that shortens a list, sets somebody aside or adds with "also" may be about either.
    @Test(arguments: [
        "I'll set up a demo only with Anna.", "I'll set up a demo with Anna, without Tom.",
        "I'll also set up a demo with Tom and Anna.",
    ])
    func aChangeOfTheListThatFitsTwoMattersAsksInBoth(_ said: String) throws {
        let people = said.contains("also") ? ["Tom", "Anna"] : ["Anna"]
        let found = try ActionMattersTests.cards(Self.twoDemosWithAnna + [Self.demo(said, people)])
        #expect(found.count >= 2 && found.allSatisfy { !$0.isReady && $0.asks }, "\(said): \(found)")
    }

    /// With the whole day and hour of one of them it is about that one: it joins it, and both ask.
    @Test func aChangeOfTheListThatSaysTheDayAndHourOfOneMatterStaysWithIt() throws {
        let found = try ActionMattersTests.cards(
            Self.twoDemosWithAnna + [
                Self.demo(
                    "I'll set up a demo only with Anna on Monday at 2 pm.", ["Anna"], Self.enMonday, "14:00",
                    "at 2 pm")
            ])
        #expect(found.map(\.people) == [["Tom", "Anna"], ["Anna"]], "\(found)")
        #expect(found.allSatisfy { !$0.isReady && $0.asks }, "\(found)")
    }

    /// "In a week" says no day against either of the two, and they say two: every mention is held against every other.
    @Test(arguments: [false, true]) func twoDaysBesideOneThatFitsBothAsk(_ isEnglish: Bool) throws {
        let phrases =
            isEnglish
            ? ["in a week", "in a week on Friday", "in a week on Monday"]
            : ["za tydzień", "za tydzień w piątek", "za tydzień w poniedziałek"]
        let openers = isEnglish ? ["", "", "Actually, "] : ["", "", "Jednak "]
        let lines = zip(openers, phrases).map { opener, phrase in
            Line(
                text: opener
                    + (isEnglish ? "I will send the offer to Tom \(phrase)." : "wyślę ofertę Tomkowi \(phrase)."),
                type: "mail", title: isEnglish ? "Offer" : "Oferta", people: [isEnglish ? "Tom" : "Tomek"],
                phrase: phrase)
        }
        let found = try ActionMattersTests.cards(lines)
        #expect(!found.isEmpty && found.allSatisfy { !$0.isReady && $0.asks }, "\(found)")
    }

    /// A first name alone is either of two people with it, and the two are not one.
    @Test(arguments: [false, true]) func twoSurnamesBesideTheFirstNameAsk(_ isEnglish: Bool) throws {
        let lines: [Line] =
            isEnglish
            ? [
                Self.offer("I will send the offer to Anna.", ["Anna"]),
                Self.offer("I will send the offer to Anna Smith.", ["Anna Smith"]),
                Self.offer("Actually, I will send the offer to Anna Jones.", ["Anna Jones"]),
            ]
            : [
                .mail("Wyślę ofertę Oli.", ["Ola"]), .mail("Wyślę ofertę Oli Nowak.", ["Ola Nowak"]),
                .mail("Jednak wyślę ofertę Oli Kowalskiej.", ["Ola Kowalska"]),
            ]
        let found = try ActionMattersTests.cards(lines)
        #expect(!found.isEmpty && found.allSatisfy { !$0.isReady && $0.asks }, "\(found)")
    }

    /// Who does a task is a person also when it is who speaks.
    @Test(arguments: [(false, false), (false, true), (true, false), (true, true)])
    func aTaskTakenOverByOrFromTheSpeakerIsNotReady(_ isEnglish: Bool, _ isSpeakerFirst: Bool) throws {
        let other = isEnglish ? "Tom" : "Tomek"
        let title = isEnglish ? "Report" : "Raport"
        let theirs = isEnglish ? "Tom will do the report" : "Raport zrobi Tomek"
        let mine = isEnglish ? "I will do the report" : "Raport zrobię ja"
        let opener = isEnglish ? "Actually, " : "Jednak "
        var said = isSpeakerFirst ? [(mine, "Marta"), (theirs, other)] : [(theirs, other), (mine, "Marta")]
        said[1].0 = opener + (isEnglish && !isSpeakerFirst ? said[1].0 : said[1].0.lowercasedFirst)
        let found = try ActionMattersTests.cards(said.map { .task($0.0 + ".", [$0.1], title: title) })
        #expect(!found.isEmpty && found.allSatisfy { !$0.isReady }, "\(found)")
    }

    /// A demo with Tom on Friday at 10, then a second mention of it with its length said again.
    private static func demoAgain(_ isEnglish: Bool, _ second: String) throws -> [ActionMattersTests.Card] {
        let day = isEnglish ? Self.enFriday : Self.friday
        let person = isEnglish ? "Tom" : "Tomek"
        return try ActionMattersTests.cards([
            Self.demo(
                isEnglish
                    ? "I'll set up a demo with Tom on Friday at 10 for 30 minutes."
                    : "Umówię demo z Tomkiem w piątek o 10 na 30 minut.", [person], day, "10:00",
                isEnglish ? "at 10" : "o 10"),
            Self.demo(second.dropLast() + (isEnglish ? " for 30 minutes." : " na 30 minut."), [person]),
        ])
    }

    /// An hour the writer gave no field is heard in the quote all the same.
    @Test(arguments: [
        (false, "Umówię demo z Tomkiem w piątek o trzeciej."), (false, "Umówię demo z Tomkiem o wpół do ósmej."),
        (false, "Umówię demo z Tomkiem w piątek, o piętnastej."),
        (true, "I'll set up a demo with Tom on Friday at three."),
        (true, "I'll set up a demo with Tom at half past three."),
    ])
    func anotherHourInTheWordsAsks(_ isEnglish: Bool, _ second: String) throws {
        let found = try Self.demoAgain(isEnglish, second)
        #expect(found.count == 1 && found.allSatisfy { !$0.isReady && $0.asks }, "\(second): \(found)")
    }

    /// The same hour in other words, a length (every sentence here has one), "in an hour" and numbers that are no hour
    /// add no question.
    @Test(arguments: [
        (false, "Umówię demo z Tomkiem w piątek o dziesiątej."), (false, "Umówię demo z Tomkiem."),
        (false, "Umówię demo z Tomkiem, dam znać za godzinę."), (false, "Umówię demo z Tomkiem, 2 osoby od nas."),
        (false, "Umówię demo z Tomkiem, pokażę 3 rzeczy."), (false, "Umówię demo z Tomkiem, plan na 2030 rok."),
        (false, "Umówię demo z Tomkiem od 10 do 11."), (true, "I'll set up the demo with Tom at ten."),
        (true, "I'll set up the demo with Tom, more in an hour."),
        (true, "I'll set up the demo with Tom, 2 of us join."),
        (true, "I'll set up the demo with Tom, one of us shows 3 things."),
    ])
    func theSameMatterToldAgainAddsNoQuestion(_ isEnglish: Bool, _ second: String) throws {
        let found = try Self.demoAgain(isEnglish, second)
        #expect(found.count == 1 && found.allSatisfy { $0.isReady && !$0.asks }, "\(second): \(found)")
    }

    /// The hour that was not read may be the earlier one.
    @Test(arguments: [false, true]) func anEarlierUnreadHourAsks(_ isEnglish: Bool) throws {
        let day = isEnglish ? Self.enFriday : Self.friday
        let person = isEnglish ? "Tom" : "Tomek"
        let found = try ActionMattersTests.cards([
            Self.demo(
                isEnglish
                    ? "I'll set up a demo with Tom on Friday at three for 30 minutes."
                    : "Umówię demo z Tomkiem w piątek o trzeciej na 30 minut.", [person], day),
            Self.demo(
                isEnglish
                    ? "I'll set up the demo with Tom at 10 for 30 minutes." : "Umówię demo z Tomkiem o 10 na 30 minut.",
                [person], day, "10:00", isEnglish ? "at 10" : "o 10"),
        ])
        #expect(found.count == 1 && found.allSatisfy { !$0.isReady && $0.asks }, "\(found)")
    }

    /// The writer gave a mention nobody, and its quote names a list that is not the card's.
    @Test(arguments: [
        ["Wyślę ofertę Oli i Kubie.", "Ofertę dostanie tylko Ola.", "Ola", "Kuba"],
        ["Wyślę ofertę Oli.", "Ofertę dostanie jednak Kuba.", "Ola", ""],
        ["Wyślę ofertę Oli.", "Ofertę dostaną Ola i Tomek.", "Ola", ""],
        ["I will send the offer to Tom and Anna.", "Only Anna gets the offer.", "Tom", "Anna"],
        ["I will send the offer to Tom.", "The offer goes to Kate.", "Tom", ""],
    ])
    func anotherListHeardInTheQuoteAsks(_ said: [String]) throws {
        let people = said[3].isEmpty ? [said[2]] : [said[2], said[3]]
        let title = said[0].hasPrefix("I ") ? "Offer" : "Oferta"
        let found = try ActionMattersTests.cards([
            .mail(said[0], people, title: title), .mail(said[1], [], title: title),
        ])
        #expect(!found.isEmpty && found.allSatisfy { !$0.isReady && $0.asks }, "\(said[1]): \(found)")
    }

    /// Nobody named, or everybody of the card: nothing is contradicted.
    @Test(arguments: [
        ["Wyślę ofertę Oli i Kubie.", "Ofertę wyślę z cennikiem.", "Ola", "Kuba"],
        ["Wyślę ofertę Oli i Kubie.", "Ofertę dostaną Ola i Kuba.", "Ola", "Kuba"],
        ["I will send the offer to Tom and Anna.", "The offer comes with the price list.", "Tom", "Anna"],
        ["I will send the offer to Tom.", "Tom gets the offer.", "Tom", ""],
    ])
    func theSameListHeardInTheQuoteIsNoSecondMatter(_ said: [String]) throws {
        let people = said[3].isEmpty ? [said[2]] : [said[2], said[3]]
        let title = said[0].hasPrefix("I ") ? "Offer" : "Oferta"
        let found = try ActionMattersTests.cards([
            .mail(said[0], people, title: title), .mail(said[1], [], title: title),
        ])
        // Two people in the quote: the one card asks about them (decision 200).
        #expect(
            found == [.init(people: Set(people), isReady: people.count == 1, asks: false)], "\(said[1]): \(found)")
    }

    /// Set aside from one of two matters that both have them: the sentence names who else is in that one.
    @Test(arguments: [false, true]) func setAsideFromTheMatterTheSentenceNames(_ isEnglish: Bool) throws {
        let lines: [Line] =
            isEnglish
            ? [
                Self.demo(
                    "I'll set up a demo with Anna and Kate on Monday at 10 am.", ["Anna", "Kate"], Self.enMonday,
                    "10:00", "at 10 am"),
                Self.demo(
                    "Separately, I'll set up a second demo with Kate and Tom on Friday at 2 pm.", ["Kate", "Tom"],
                    Self.enFriday, "14:00", "at 2 pm"),
            ]
            : [
                Self.demo(
                    "Umówię demo z Olą i Kubą w poniedziałek o 10.", ["Ola", "Kuba"], Self.monday, "10:00", "o 10"),
                Self.demo(
                    "Osobno umówię drugie demo z Kubą i Tomkiem w piątek o 14.", ["Kuba", "Tomek"], Self.friday,
                    "14:00", "o 14"),
            ]
        let third = isEnglish ? "For the demo with Anna I'm going without Kate." : "Na demo z Olą idę bez Kuby."
        let kept = isEnglish ? "Anna" : "Ola"
        let before = try ActionMattersTests.cards(lines)
        let found = try ActionMattersTests.cards(lines + [Self.demo(third, [kept])])
        #expect(Set(found.map(\.people)) == [[kept], Set(lines[1].people)] && found.count == 2, "\(found)")
        for (people, card) in zip([[kept], Set(lines[1].people)], before) {
            #expect(found.first { $0.people == people }?.when == card.when, "\(found)")
        }
        #expect(found.allSatisfy { !$0.isReady && $0.asks }, "\(found)")
    }

    /// "One more, shorter demo" is a second thing: a card of its own, without the day of the first.
    @Test(arguments: [
        ["Umówię jeszcze jedno, krótsze demo z Olą na 30 minut.", "Demo"],
        ["Umówię jeszcze jeden, krótszy przegląd z Olą na 30 minut.", "Przegląd"],
        ["Umówię jeszcze jedno krótkie demo z Olą na 30 minut.", "Demo"],
        ["I'll set up another short demo with Tom for 30 minutes.", "Demo"],
        ["I'll set up one more, shorter review with Tom for 30 minutes.", "Review"],
    ])
    func oneMoreWithAWordBeforeTheThingIsASecondThing(_ said: [String]) throws {
        let isEnglish = said[0].hasPrefix("I'll")
        let thing = said[1].lowercased()
        let first =
            isEnglish
            ? "I'll set up a \(thing) with Tom on Friday at 10 for 30 minutes."
            : "Umówię \(thing) z Olą w piątek o 10 na 30 minut."
        let person = isEnglish ? "Tom" : "Ola"
        var lines = [
            Self.demo(first, [person], isEnglish ? Self.enFriday : Self.friday, "10:00", isEnglish ? "at 10" : "o 10"),
            Self.demo(said[0], [person]),
        ]
        for index in lines.indices { lines[index].title = said[1] }
        let found = try ActionMattersTests.cards(lines)
        #expect(found.map(\.people) == [[person], [person]], "\(said[0]): \(found)")
        #expect(found.last?.when.isEmpty == true, "\(said[0]): \(found)")
        #expect(found.allSatisfy { !$0.isReady && $0.asks }, "\(said[0]): \(found)")
    }

    /// "One more question about the demo" counts the question.
    @Test(arguments: [
        "Jeszcze jedno pytanie o demo, umówię je z Olą.", "Jeszcze jeden dzień i umówię demo z Olą.",
        "One more question about the demo with Tom.", "One more day and I'll set up the demo with Tom.",
    ])
    func oneMoreOfSomethingElseIsNoSecondThing(_ second: String) throws {
        let isEnglish = second.hasPrefix("One")
        let person = isEnglish ? "Tom" : "Ola"
        let found = try ActionMattersTests.cards([
            Self.demo(
                isEnglish
                    ? "I'll set up a demo with Tom on Friday at 10 for 30 minutes."
                    : "Umówię demo z Olą w piątek o 10 na 30 minut.", [person],
                isEnglish ? Self.enFriday : Self.friday, "10:00", isEnglish ? "at 10" : "o 10"),
            Self.demo(second, [person]),
        ])
        #expect(found.map(\.people) == [[person]], "\(second): \(found)")
    }

    /// The day a quote says and the writer gave no field for is a day for the gate, whichever of the two it is.
    @Test(arguments: [
        ("mail", false, true), ("mail", false, false), ("mail", true, true), ("event", false, false),
        ("event", true, true), ("task", false, true), ("task", true, false),
    ])
    func anotherDayOnlyInTheWordsAsks(_ type: String, _ isEnglish: Bool, _ isFirstWithoutField: Bool) throws {
        let person = isEnglish ? "Tom" : "Tomek"
        let days = isEnglish ? [Self.enFriday, Self.enMonday] : [Self.friday, Self.monday]
        let start = isEnglish ? "I will see it to Tom " : "Zajmę się ofertą dla Tomka "
        var lines = days.map { day in
            Line(
                text: start + day.1 + ".", type: type, title: isEnglish ? "Offer" : "Oferta", people: [person],
                date: day.0, phrase: day.1)
        }
        lines[isFirstWithoutField ? 0 : 1].date = nil
        lines[isFirstWithoutField ? 0 : 1].phrase = nil
        let found = try ActionMattersTests.cards(lines)
        #expect(!found.isEmpty && found.allSatisfy { !$0.isReady && $0.asks }, "\(found)")
    }

    /// Neither mention has a day field, and their words say two days.
    @Test(arguments: [false, true]) func twoDaysOnlyInTheWordsAsk(_ isEnglish: Bool) throws {
        let days = isEnglish ? ["on Friday", "on Monday"] : ["w piątek", "w poniedziałek"]
        let found = try ActionMattersTests.cards(
            days.map { day in
                Self.offer(
                    (isEnglish ? "I will send the offer to Anna " : "Wyślę ofertę Oli ") + day + ".",
                    [isEnglish ? "Anna" : "Ola"])
            })
        #expect(!found.isEmpty && found.allSatisfy { !$0.isReady && $0.asks }, "\(found)")
    }

    /// The same day said again without a field adds no question, and the heard day does not reach the card.
    @Test(arguments: [false, true]) func theSameDayOnlyInTheWordsAddsNoQuestion(_ isEnglish: Bool) throws {
        let day = isEnglish ? Self.enFriday : Self.friday
        let person = isEnglish ? "Anna" : "Ola"
        let said = (isEnglish ? "I will send the offer to Anna " : "Wyślę ofertę Oli ") + day.1 + "."
        var first = Self.offer(said, [person])
        first.date = day.0
        first.phrase = day.1
        let found = try ActionMattersTests.cards([first, Self.offer(said, [person])])
        #expect(found == [.ready([person])], "\(found)")
    }

    /// The list of the matter was changed to the one person, so "a second one" for them is not that matter said again.
    @Test(arguments: [
        [
            "Wyślę ofertę Tomkowi i Oli w piątek.", "Dobrze, zamiast Tomka wyślę ofertę Kubie.",
            "Więc, osobno wyślę drugą ofertę Kubie.", "Kuba",
        ],
        [
            "Wyślę ofertę Tomkowi i Oli.", "Dobrze, wyślę ofertę tylko Oli.", "Więc, osobno wyślę drugą ofertę Oli.",
            "Ola",
        ],
        [
            "I will send the offer to Tom and Anna on Friday.", "Right, I will send the offer to Kate instead of Tom.",
            "Well, separately, I will send a second offer to Kate.", "Kate",
        ],
        [
            "I will send the offer to Tom and Anna.", "Right, I will send the offer only to Anna.",
            "Well, separately, I will send a second offer to Anna.", "Anna",
        ],
    ])
    func aSecondOneAfterTheListWasChangedIsACardOfItsOwn(_ said: [String]) throws {
        let isEnglish = said[0].hasPrefix("I ")
        let both = isEnglish ? ["Tom", "Anna"] : ["Tomek", "Ola"]
        var first: Line = isEnglish ? Self.offer(said[0], both) : .mail(said[0], both)
        if said[0].contains(" on Friday") || said[0].contains(" w piątek") {
            (first.date, first.phrase) = isEnglish ? Self.enFriday : Self.friday
        }
        let later: [Line] = [said[1], said[2]].map { isEnglish ? Self.offer($0, [said[3]]) : .mail($0, [said[3]]) }
        let found = try ActionMattersTests.cards([first] + later)
        #expect(found.count == 2 && found.last?.people == [said[3]], "\(said[0]): \(found)")
        #expect(found.allSatisfy { !$0.isReady && $0.asks }, "\(said[0]): \(found)")
    }

    /// "That second demo" of a second matter nobody changed is that one: no third card.
    @Test(arguments: [false, true]) func thatSecondOneOfAnUnchangedMatterMakesNoThirdCard(_ isEnglish: Bool) throws {
        let lines: [Line] =
            isEnglish
            ? [
                Self.demo("I'll set up a demo with Tom on Friday.", ["Tom"], Self.enFriday),
                Self.demo("I'll set up a second demo with Anna on Monday.", ["Anna"], Self.enMonday),
                Self.demo("That second, shorter demo with Anna will be short.", ["Anna"]),
            ]
            : [
                Self.demo("Umówię demo z Tomkiem w piątek.", ["Tomek"], Self.friday),
                Self.demo("Umówię drugie demo z Olą w poniedziałek.", ["Ola"], Self.monday),
                Self.demo("To drugie, krótsze demo z Olą będzie w skrócie.", ["Ola"]),
            ]
        let found = try ActionMattersTests.cards(lines)
        #expect(found.map(\.people) == [Set(lines[0].people), Set(lines[1].people)], "\(found)")
    }

    /// An adjective before the thing and the form of the counting word change nothing: announced as one more, with the
    /// same people and no day or hour of its own, it is a card of its own without the first one's day.
    @Test(arguments: [
        ["Przegląd", "Umówię drugi przegląd z Olą"], ["Przegląd", "Umówię drugi, dłuższy przegląd z Olą"],
        ["Rozmowa", "Trzeba jeszcze jednej rozmowy z Olą"], ["Rozmowa", "Umówię jeszcze jedną rozmowę z Olą"],
        ["Spotkanie", "Nie ma jeszcze jednego spotkania z Olą, umówię je"],
        ["Warsztat", "Zaplanuję kolejny krótki warsztat z Olą"], ["Warsztat", "Zaplanuję kolejny warsztat z Olą"],
        ["Rozmowa", "Umówię kolejną rozmowę z Olą"], ["Call", "I will book a second quick call with Tom"],
        ["Call", "I will book a second, shorter call with Tom"],
        ["Call", "I will book a second call with Tom"], ["Call", "I will book another quick call with Tom"],
        ["Call", "I will book one more, shorter call with Tom"],
    ])
    func anAnnouncedOneMoreIsACardOfItsOwn(_ said: [String]) throws {
        let isEnglish = said[0] == "Call"
        let person = isEnglish ? "Tom" : "Ola"
        let thing = said[0].lowercased()
        var lines = [
            Self.demo(
                isEnglish
                    ? "I will book a \(thing) with Tom on Friday at 10 for 30 minutes."
                    : "Umówię \(thing) z Olą w piątek o 10 na 30 minut.", [person],
                isEnglish ? Self.enFriday : Self.friday, "10:00", isEnglish ? "at 10" : "o 10"),
            Self.demo(said[1] + (isEnglish ? " for 30 minutes." : " na 30 minut."), [person]),
        ]
        for index in lines.indices { lines[index].title = said[0] }
        let found = try ActionMattersTests.cards(lines)
        #expect(found.map(\.people) == [[person], [person]], "\(said[1]): \(found)")
        #expect(found.last?.when.isEmpty == true, "\(said[1]): \(found)")
        #expect(found.allSatisfy { !$0.isReady && $0.asks }, "\(said[1]): \(found)")
    }

    /// "A second" is a moment and "raz" or "time" a repetition: neither announces a thing of its own.
    @Test(arguments: [
        ["Przegląd", "Drugi raz mówię, przegląd z Olą w piątek o 10"],
        ["Przegląd", "Kolejny raz potwierdzam przegląd z Olą w piątek o 10"],
        ["Review", "Give me a second, the review with Anna is on Friday at 10"],
        ["Review", "One second, our review with Anna is on Friday at 10"],
        ["Review", "Another time: the review with Anna is on Friday at 10"],
    ])
    func aMomentOrARepetitionIsNoSecondThing(_ said: [String]) throws {
        let isEnglish = said[0] == "Review"
        let person = isEnglish ? "Anna" : "Ola"
        let first =
            isEnglish
            ? "I'll set up the review with Anna on Friday at 10 for 30 minutes."
            : "Umówię przegląd z Olą w piątek o 10 na 30 minut."
        // With the length said again the card is ready; without it, it is still the one card.
        for length in ["", isEnglish ? " for 30 minutes" : " na 30 minut"] {
            var lines = [first, said[1] + length + "."].map {
                Self.demo($0, [person], isEnglish ? Self.enFriday : Self.friday, "10:00", isEnglish ? "at 10" : "o 10")
            }
            for index in lines.indices { lines[index].title = said[0] }
            let found = try ActionMattersTests.cards(lines)
            #expect(found.map(\.people) == [[person]], "\(said[1] + length): \(found)")
            #expect(length.isEmpty || found.allSatisfy { $0.isReady && !$0.asks }, "\(said[1] + length): \(found)")
        }
    }

    /// What is counted is a day, a week or a question, not the thing.
    @Test(arguments: [
        "Kolejny dzień i umówię demo z Olą.", "Kolejny tydzień, a potem umówię demo z Olą.",
        "Drugie pytanie o demo, umówię je z Olą.", "Another day and I'll set up the demo with Tom.",
        "Second question about the demo with Tom.",
    ])
    func aCountedDayOrQuestionIsNoSecondThing(_ second: String) throws {
        let isEnglish = !second.contains("Olą")
        let person = isEnglish ? "Tom" : "Ola"
        let found = try ActionMattersTests.cards([
            Self.demo(
                isEnglish ? "I'll set up a demo with Tom on Friday." : "Umówię demo z Olą w piątek.", [person],
                isEnglish ? Self.enFriday : Self.friday),
            Self.demo(second, [person]),
        ])
        #expect(found.map(\.people) == [[person]], "\(second): \(found)")
    }

    /// The same words proposed twice are one mention, also when they announce one more.
    @Test(arguments: [
        "Umówię jeszcze jedno demo z Olą.", "Umówię drugie, krótsze demo z Olą.", "Umówię kolejne demo z Olą.",
    ])
    func oneMoreProposedTwiceIsOneCard(_ second: String) throws {
        let lines = [
            Self.demo("Umówię demo z Olą w piątek.", ["Ola"], Self.friday), Self.demo(second, ["Ola"]),
        ]
        let document = PipelineFixtures.document(
            lines.map { (PipelineFixtures.marta, $0.text) }, speakers: ActionMattersTests.speakers)
        let actions = (lines + [lines[1]]).compactMap(\.action)
        let outcome = try PipelineFixtures.pipeline(document).detect([PipelineFixtures.answer(actions)])
        #expect(outcome.actions.count == 2, "\(second): \(outcome.actions.map(\.content.fields))")
    }

    /// One sentence that gives two people a thing each stays two cards, though both quote the same words.
    @Test(arguments: [false, true]) func twoPeopleOfOneSentenceStayTwoCards(_ isEnglish: Bool) throws {
        let said =
            isEnglish
            ? "I will send the offer to Tom and separately to Anna." : "Wyślę ofertę Tomkowi i osobno Oli."
        let people = isEnglish ? ["Tom", "Anna"] : ["Tomek", "Ola"]
        let lines: [Line] = people.map { isEnglish ? Self.offer(said, [$0]) : .mail(said, [$0]) }
        let document = PipelineFixtures.document(
            [(PipelineFixtures.marta, said)], speakers: ActionMattersTests.speakers)
        let outcome = try PipelineFixtures.pipeline(document).detect([
            PipelineFixtures.answer(lines.compactMap(\.action))
        ])
        #expect(
            outcome.actions.map { $0.names("to") } == people.map { [$0] }, "\(outcome.actions.map(\.content.fields))")
    }

    private static let twoDemosWithAnna: [Line] = [
        demo(
            "I'll set up a demo with Tom and Anna on Friday at 10 am.", ["Tom", "Anna"], enFriday, "10:00", "at 10 am"),
        demo(
            "Separately, I'll set up a second demo with Anna on Monday at 2 pm.", ["Anna"], enMonday, "14:00",
            "at 2 pm"),
    ]

    /// "A demo with Anna, without Tom" after a demo with Tom and one with Anna is about Anna's: Tom's stays as it was.
    @Test(arguments: [
        ["Umówię demo z Olą, bez Tomka.", "Ola", "Tomek"],
        ["Dobrze, umówię demo nie z Tomkiem, tylko z Olą.", "Ola", "Tomek"],
        ["I'll set up a demo with Anna, without Tom.", "Anna", "Tom"],
        ["Right, I'll set up a demo not with Tom, only with Anna.", "Anna", "Tom"],
    ])
    func somebodyElsesDemoDoesNotTakeThePlaceOfThoseSetAside(_ said: [String]) throws {
        let isEnglish = said[2] == "Tom"
        let first =
            isEnglish
            ? Self.demo("I'll set up a demo with Tom on Friday at 10 am.", ["Tom"], Self.enFriday, "10:00", "at 10 am")
            : Self.tomFriday
        let second =
            isEnglish
            ? Self.demo(
                "Separately, I'll set up a second demo with Anna on Monday at 2 pm.", ["Anna"], Self.enMonday, "14:00",
                "at 2 pm")
            : Self.demo(
                "Osobno umówię drugie demo z Olą w poniedziałek o 14.", ["Ola"], Self.monday, "14:00", "o 14")
        let before = try ActionMattersTests.cards([first, second])
        let found = try ActionMattersTests.cards([first, second, Self.demo(said[0], [said[1]])])
        #expect(found.map(\.people) == [[said[2]], [said[1]]], "\(said[0]): \(found)")
        #expect(found.map(\.when) == before.map(\.when), "\(said[0]): \(found)")
        #expect(found.allSatisfy { !$0.isReady && $0.asks }, "\(said[0]): \(found)")
    }

    /// The same for a mail, which has no day of its own to tell the two apart.
    @Test(arguments: [
        ["Wyślę ofertę Oli, nie Tomkowi.", "Ola", "Tomek"],
        ["Nie Tomkowi, tylko Oli wyślę ofertę.", "Ola", "Tomek"],
        ["I will send the offer to Anna, not to Tom.", "Anna", "Tom"],
        ["Not to Tom, only to Anna I will send the offer.", "Anna", "Tom"],
    ])
    func somebodyElsesMailDoesNotTakeThePlaceOfThoseSetAside(_ said: [String]) throws {
        let isEnglish = said[2] == "Tom"
        let lines: [Line] =
            isEnglish
            ? [
                Self.offer("I will send the offer to Tom on Friday.", ["Tom"]),
                Self.offer("Separately, I will send a second offer to Anna on Monday.", ["Anna"]),
            ]
            : [
                .mail("Wyślę ofertę Tomkowi w piątek.", ["Tomek"]),
                .mail("Osobno wyślę drugą ofertę Oli w poniedziałek.", ["Ola"]),
            ]
        let third: Line = isEnglish ? Self.offer(said[0], [said[1]]) : .mail(said[0], [said[1]])
        let found = try ActionMattersTests.cards(lines + [third])
        #expect(found.map(\.people) == [[said[2]], [said[1]]], "\(said[0]): \(found)")
        #expect(found.allSatisfy { !$0.isReady && $0.asks }, "\(said[0]): \(found)")
    }

    /// At another day than the other matter's it is neither that one's nor in the place of those set aside: all ask.
    @Test(arguments: [false, true]) func anotherDayThanThatOfTheOtherMatterMakesACardOfItsOwn(_ isEnglish: Bool) throws
    {
        let lines: [Line] =
            isEnglish
            ? [
                Self.demo(
                    "I'll set up a demo with Tom on Friday at 10 am.", ["Tom"], Self.enFriday, "10:00", "at 10 am"),
                Self.demo(
                    "Separately, I'll set up a second demo with Anna on Monday at 2 pm.", ["Anna"], Self.enMonday,
                    "14:00", "at 2 pm"),
                Self.demo("I'll set up a demo with Anna on Tuesday, without Tom.", ["Anna"], Self.enTuesday),
            ]
            : [
                Self.tomFriday,
                Self.demo(
                    "Osobno umówię drugie demo z Olą w poniedziałek o 14.", ["Ola"], Self.monday, "14:00", "o 14"),
                Self.demo("Umówię demo z Olą we wtorek, bez Tomka.", ["Ola"], Self.tuesday),
            ]
        let other = isEnglish ? "Anna" : "Ola"
        let found = try ActionMattersTests.cards(lines)
        #expect(found.map(\.people) == [[isEnglish ? "Tom" : "Tomek"], [other], [other]], "\(found)")
        #expect(found.allSatisfy { !$0.isReady && $0.asks }, "\(found)")
    }

    /// "Not on Friday" about Tom's demo moves Tom's, not the later one of the same day.
    @Test(arguments: [false, true]) func aSentenceThatNamesSomebodyMovesTheirMatter(_ isEnglish: Bool) throws {
        let wednesday = isEnglish ? ("2026-12-16", "on Wednesday") : ("2026-12-16", "w środę")
        let lines: [Line] =
            isEnglish
            ? [
                Self.demo("I'll set up a demo with Tom on Friday at 9 am.", ["Tom"], Self.enFriday, "09:00", "at 9 am"),
                Self.demo(
                    "On Friday at 11 am I also have a demo with Anna.", ["Anna"], Self.enFriday, "11:00", "at 11 am"),
                Self.demo("The demo with Tom is not on Friday, only on Wednesday.", ["Tom"], wednesday),
            ]
            : [
                Self.demo("Umówię demo z Tomkiem w piątek o 9.", ["Tomek"], Self.friday, "09:00", "o 9"),
                Self.demo("W piątek o 11 mam też demo z Olą.", ["Ola"], Self.friday, "11:00", "o 11"),
                Self.demo("Demo z Tomkiem nie w piątek, tylko w środę.", ["Tomek"], wednesday),
            ]
        let before = try ActionMattersTests.cards(Array(lines.prefix(2)))
        let found = try ActionMattersTests.cards(lines)
        let tom: Set<String> = [isEnglish ? "Tom" : "Tomek"]
        let other: Set<String> = [isEnglish ? "Anna" : "Ola"]
        #expect(found.count == 2, "\(found)")
        #expect(found.first { $0.people == tom }?.when.contains("2026-12-16") == true, "\(found)")
        #expect(found.first { $0.people == other }?.when == before.last?.when, "\(found)")
    }

    /// Naming nobody, it may be about either: both ask.
    @Test func aDayPutAsideOfNobodyInParticularAsksInEveryMatterThatHasIt() throws {
        let found = try ActionMattersTests.cards([
            Self.demo("Umówię demo z Tomkiem w piątek o 9.", ["Tomek"], Self.friday, "09:00", "o 9"),
            Self.demo("W piątek o 11 mam też demo z Olą.", ["Ola"], Self.friday, "11:00", "o 11"),
            Self.demo("Demo nie w piątek, tylko w poniedziałek.", [], Self.monday),
        ])
        #expect(found.map(\.people) == [["Tomek"], ["Ola"]], "\(found)")
        #expect(found.allSatisfy { !$0.isReady && $0.asks }, "\(found)")
    }

    /// Nobody set Tom aside: somebody else at another day is another card, and neither takes the other's hour.
    @Test(arguments: [
        "Demo z Olą przesunę na środę.", "Przełożę demo z Olą na środę.",
        "I'd rather set up a demo with Anna on Monday.", "I'll move the demo with Anna to Monday.",
    ])
    func somebodyElseAtAnotherDayIsAnotherCard(_ said: String) throws {
        let isEnglish = said.contains("Anna")
        let first =
            isEnglish
            ? Self.demo("I'll set up a demo with Tom on Friday at 10 am.", ["Tom"], Self.enFriday, "10:00", "at 10 am")
            : Self.tomFriday
        let second = Self.demo(
            said, [isEnglish ? "Anna" : "Ola"], isEnglish ? Self.enMonday : ("2026-12-16", "w środę"))
        let before = try ActionMattersTests.cards([first])
        let found = try ActionMattersTests.cards([first, second])
        let tom: Set<String> = [isEnglish ? "Tom" : "Tomek"]
        let other: Set<String> = [isEnglish ? "Anna" : "Ola"]
        #expect(found.count == 2, "\(said): \(found)")
        #expect(found.first { $0.people == tom }?.when == before.first?.when, "\(said): \(found)")
        #expect(found.first { $0.people == other }?.when.contains("10:00") == false, "\(said): \(found)")
        #expect(found.allSatisfy { !$0.isReady && $0.asks }, "\(said): \(found)")
    }

    // MARK: One rule says ready

    /// The card of a mail shows no day, yet another day to send it is a difference.
    @Test(arguments: [false, true]) func anotherDayToSendAMailAsks(_ isEnglish: Bool) throws {
        let (person, title) = isEnglish ? ("Tom", "Offer") : ("Tomek", "Oferta")
        let days = isEnglish ? [Self.enFriday, Self.enMonday] : [Self.friday, Self.monday]
        let lines = days.map { day in
            Line(
                text: isEnglish
                    ? "I will send the offer to Tom \(day.1)." : "Wyślę ofertę Tomkowi \(day.1).",
                type: "mail", title: title, people: [person], date: day.0, phrase: day.1)
        }
        let found = try ActionMattersTests.cards(lines)
        #expect(found.map(\.people) == [[person], [person]], "\(found)")
        #expect(found.allSatisfy { !$0.isReady && $0.asks }, "\(found)")
    }

    /// Whoever has no card of their own any more is named on the card that asks.
    @Test(arguments: [
        ["Wyślę ofertę Tomkowi.", "Jednak Oli wyślę ofertę.", "Tomek", "Ola"],
        ["Wyślę ofertę Tomkowi.", "Nie Tomkowi, tylko Oli wyślę ofertę.", "Tomek", "Ola"],
        ["I will send the offer to Tom.", "Actually, I will send the offer to Anna.", "Tom", "Anna"],
    ])
    func whoHasNoCardOfTheirOwnIsNamed(_ said: [String]) throws {
        let lines: [Line] = [.mail(said[0], [said[2]]), .mail(said[1], [said[3]])]
        let document = PipelineFixtures.document(
            lines.map { (PipelineFixtures.marta, $0.text) }, speakers: ActionMattersTests.speakers)
        let outcome = try PipelineFixtures.pipeline(document).detect([
            PipelineFixtures.answer(lines.compactMap(\.action), withdrawals: [])
        ])
        // Named under the question whether these are two things, not said to be left out as well (decision of
        // 2026-12-29).
        #expect(outcome.actions.map(\.content.flags.leftOut) == [nil], "\(said)")
        #expect(outcome.actions.map(\.content.flags.mergedPeople) == [[said[2], said[3]]], "\(said)")
        #expect(outcome.actions.map(\.content.readiness) == [.needsYou], "\(said)")
    }

    // MARK: What a mutant showed was held by no test

    private static let tomFriday = demo(
        "Umówię demo z Tomkiem w piątek o 10:00.", ["Tomek"], friday, "10:00", "o 10:00")
    private static let bothFriday = demo(
        "Osobno umówię drugie demo z Tomkiem i Olą w piątek o 10:00.", ["Tomek", "Ola"], friday, "10:00", "o 10:00")

    /// A correction that brings no other day or hour is no doubt between two matters: nothing is split.
    @Test func aCorrectionWithNoOtherTimeSplitsNothing() throws {
        let again = Self.demo(
            "Demo z Tomkiem jednak umówię w piątek o 10:00.", ["Tomek"], Self.friday, "10:00", "o 10:00")
        let found = try ActionMattersTests.cards([Self.tomFriday, Self.bothFriday, again])
        #expect(found.count == 2, "\(found)")
    }

    /// "Dodatkowo" about the people one matter has already goes to that matter, not to a smaller one.
    @Test func alsoAboutThePeopleOfAMatterStaysThere() throws {
        let again = Self.demo(
            "Dodatkowo umówię demo z Tomkiem i Olą w piątek o 10:00.", ["Tomek", "Ola"], Self.friday, "10:00",
            "o 10:00")
        let found = try ActionMattersTests.cards([Self.tomFriday, Self.bothFriday, again])
        #expect(Set(found.map(\.people)) == [["Tomek"], ["Tomek", "Ola"]], "\(found)")
    }

    /// A strong word wins over a weak one.
    @Test func aStrongWordBesideAWeakOneMakesASecondCard() throws {
        let second = Self.demo("Dodatkowo umówię drugie demo z Tomkiem i Olą.", ["Tomek", "Ola"])
        let found = try ActionMattersTests.cards([Self.tomFriday, second])
        #expect(found.count == 2, "\(found)")
    }

    /// A sentence that opens by setting aside takes off the shortened list, though it names nobody who stays.
    @Test(arguments: [false, true]) func aSentenceThatOpensBySettingAsideTakesOff(_ isEnglish: Bool) throws {
        let lines: [Line] =
            isEnglish
            ? [
                Self.offer("I will send the offer to Tom and Anna.", ["Tom", "Anna"]), .said("Not to Anna."),
                Self.offer("I will email the offer to Tom.", ["Tom"]),
            ]
            : [
                .mail("Wyślę ofertę Tomkowi i Oli.", ["Tomek", "Ola"]), .said("Nie Oli."),
                .mail("Ofertę wyślę Tomkowi.", ["Tomek"]),
            ]
        let found = try ActionMattersTests.cards(lines)
        #expect(found.map(\.people) == [isEnglish ? ["Tom"] : ["Tomek"]], "\(found)")
        #expect(found.allSatisfy { !$0.isReady }, "\(found)")
    }

    /// A conjunction joins to a name that is set aside, not to any word after "nie".
    @Test func aConjunctionAfterAnotherWordSetsNobodyAside() throws {
        let found = try ActionMattersTests.cards([
            .mail("Wyślę ofertę Tomkowi i Oli.", ["Tomek", "Ola"]),
            .mail("Wyślę ofertę Tomkowi, nie dzisiaj i Oli.", ["Tomek", "Ola"]),
        ])
        // Both stay on the card, which asks about the two in its quote (decision 200).
        #expect(found == [.init(people: ["Tomek", "Ola"], isReady: false, asks: false)], "\(found)")
    }

    /// "Inne" and "another" say a second thing only before "one" or a word of the title.
    @Test(arguments: [false, true]) func anotherBesideAnotherWordIsNoSecondThing(_ isEnglish: Bool) throws {
        let lines: [Line] =
            isEnglish
            ? [
                Self.demo("I'll set up a demo with Tom and Anna.", ["Tom", "Anna"]),
                Self.demo("I'll set up the demo with Tom, another topic later.", ["Tom"]),
            ]
            : [
                Self.demo("Umówię demo z Tomkiem i Olą.", ["Tomek", "Ola"]),
                Self.demo("Umówię demo z Tomkiem, inne sprawy potem.", ["Tomek"]),
            ]
        let found = try ActionMattersTests.cards(lines)
        // The shorter list is a card of its own; with the same list there is one.
        let expected: [Set<String>] = isEnglish ? [["Tom", "Anna"], ["Tom"]] : [["Tomek", "Ola"], ["Tomek"]]
        #expect(found.map(\.people) == expected, "\(found)")
        let same: [Line] =
            isEnglish
            ? [lines[0], Self.demo("I'll set up the demo with Tom and Anna, another topic later.", ["Tom", "Anna"])]
            : [lines[0], Self.demo("Umówię demo z Tomkiem i Olą, inne sprawy potem.", ["Tomek", "Ola"])]
        #expect(try ActionMattersTests.cards(same).count == 1)
    }

    /// Who was added with no word that corrects has a card of their own, and later words of them go to it.
    @Test func whoWasAddedHasACardOfTheirOwn() throws {
        let found = try ActionMattersTests.cards([
            Self.demo("Umówię przegląd z Olą w piątek.", ["Ola"], Self.friday),
            Self.demo("Dodatkowo na przegląd z Olą zaproszę Tomka.", ["Tomek"]),
            Self.demo("Przegląd z Tomkiem potwierdzę.", ["Tomek"]),
        ])
        #expect(found.map(\.people) == [["Ola"], ["Tomek"]], "\(found)")
    }
}

extension String {
    fileprivate var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
