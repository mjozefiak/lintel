import Foundation
import Testing

@testable import MeetingsPlugin

/// One line said by one speaker on Wednesday 2026-12-09, checked through the whole guard: the sentences of the review of
/// PR #396.
enum ActionReviewLine {
    static func check(
        _ line: String, title: String = "Plan", datePhrase: String? = nil, time: String? = nil,
        timePhrase: String? = nil, description: String = ""
    ) -> ActionGuard.Proposal? {
        let meeting = ActionGuard.Meeting(
            date: ActionTestFixtures.day(2026, 12, 9),
            speakers: [ActionTestFixtures.speaker("natalia", "Natalia", isSelf: true, channel: .mic)],
            utterances: [ActionTestFixtures.utterance(1, "Natalia", line)])
        return taken(
            ActionGuard(meeting: meeting).check([
                ActionGuard.Proposal(
                    kind: .event, quote: line, speaker: "Natalia", title: title, description: description,
                    datePhrase: datePhrase, time: time, timePhrase: timePhrase)
            ]).kept.first?.proposal)
    }

    /// `nil` also for a title that was not taken: a number nobody said leaves the card with the quote as its title,
    /// and these tests are about which titles are taken (LIN-54).
    static func taken(_ proposal: ActionGuard.Proposal?) -> ActionGuard.Proposal? {
        proposal?.isTitleFromQuote == true ? nil : proposal
    }

    struct Said: Sendable, CustomTestStringConvertible {
        var line: String
        var phrase: String
        /// "2026-12-11" or "14:30"; empty for a field that stays empty.
        var meant: String
        var model: String = ""
        var testDescription: String { "\(line) [\(phrase)]" }

        init(_ line: String, _ phrase: String, _ meant: String = "", model: String = "") {
            self.line = line
            self.phrase = phrase
            self.meant = meant
            self.model = model
        }
    }

    static func date(_ said: Said) -> String {
        guard let day = check(said.line, datePhrase: said.phrase)?.date else { return "" }
        return String(format: "%04d-%02d-%02d", day.year, day.month, day.day)
    }
}

/// Findings 1, 2, 3, 11 and 12 of the review and the date rows of its probe table.
@Suite struct ActionReviewDateTests {
    typealias Said = ActionReviewLine.Said

    /// Finding 1: an ordinal or a count is no day of the month.
    @Test(arguments: [
        Said("Zamknę to do końca czwartego kwartału.", "do końca czwartego kwartału"),
        Said("Zamknę to do czwartego kwartału.", "do czwartego kwartału"),
        Said("Zamknę to do końca pierwszego kwartału.", "do końca pierwszego kwartału"),
        Said("I'll close it by the end of the fourth quarter.", "end of the fourth quarter"),
        Said("Wyślę to drugiego dnia sprintu.", "drugiego dnia"),
        Said("I'll send it on the first day of the sprint.", "on the first day"),
        Said("I'll demo it on the third day.", "on the third day"),
        Said("Wyślę to do drugiego tygodnia.", "do drugiego tygodnia"),
        Said("Wyślę to do piątego spotkania.", "do piątego spotkania"),
        Said("I'll have it ready for the fourth meeting.", "the fourth meeting"),
        Said("Wyślę ofertę do piętnastego klienta.", "do piętnastego"),
        Said("Wyślę do końca czwartego tygodnia.", "do końca czwartego tygodnia"),
    ])
    func anOrderedThingIsNoDay(_ said: Said) {
        #expect(ActionReviewLine.date(said) == said.meant)
    }

    /// Finding 1: a number that counts something beside a weekday leaves the weekday as it is.
    @Test(arguments: [
        Said("W czwartek 17 osób przyjdzie na demo, zarezerwuję salę.", "W czwartek", "2026-12-10"),
        Said("W czwartek 17 osób przyjdzie na demo.", "W czwartek 17 osób", "2026-12-10"),
        Said("On Friday 18 people are coming, I'll book the room.", "On Friday", "2026-12-11"),
        Said("On Friday 18 people are coming.", "On Friday 18 people", "2026-12-11"),
        Said("Friday, 18 invoices, I'll send them all.", "Friday", "2026-12-11"),
        Said("W poniedziałek 14 klientów dostanie ofertę, wyślę je.", "W poniedziałek", "2026-12-14"),
        Said("W poniedziałek 21 sztuk zamówię.", "W poniedziałek", "2026-12-14"),
        Said("I'll order on Monday 21 chairs.", "on Monday", "2026-12-14"),
    ])
    func aCountBesideAWeekdayIsNoDay(_ said: Said) {
        #expect(ActionReviewLine.date(said) == said.meant)
    }

    /// A feminine noun in the nominative after an ordinal says who or what comes next, so the ordinal is a day.
    @Test(arguments: [
        Said("Do piętnastego firma dostanie fakturę.", "Do piętnastego", "2026-12-15"),
        Said("Do piętnastego umowa będzie gotowa.", "Do piętnastego", "2026-12-15"),
        Said("Do piętnastego agencja wyśle projekt.", "Do piętnastego", "2026-12-15"),
        Said("Do piętnastego faktura ma być u was.", "Do piętnastego", "2026-12-15"),
        Said("Do piętnastego ekipa to skończy.", "Do piętnastego", "2026-12-15"),
        Said("Do piętnastego księgowa to sprawdzi.", "Do piętnastego", "2026-12-15"),
        Said("Do dziesiątego sama to zamknę.", "Do dziesiątego", "2026-12-10"),
        // A counted thing in the genitive stays no day.
        Said("Wyślę to do piątego klienta.", "do piątego"),
        Said("Zadzwonię do trzeciego kandydata.", "do trzeciego"),
        Said("Dojdę do trzeciego słowa.", "do trzeciego"),
        Said("Zamknę to do czwartego kwartału.", "do czwartego"),
    ])
    func aFeminineSubjectIsNotCounted(_ said: Said) {
        #expect(ActionReviewLine.date(said) == said.meant)
    }

    /// "The Monday after the demo" is another Monday than "on Monday after the demo" (a mutation that survived).
    @Test(arguments: [
        Said("I'll send it the Monday after the demo.", "the Monday after the demo"),
        Said("I'll send it on Monday after the demo.", "on Monday after the demo", "2026-12-14"),
    ])
    func theMondayAfterAMeetingIsAnother(_ said: Said) {
        #expect(ActionReviewLine.date(said) == said.meant)
    }

    /// A word of correction beside a word of reason takes no day back (a mutation that survived).
    @Test(arguments: [
        Said("Wyślę to jutro, bo jednak w piątek mnie nie ma.", "jutro", "2026-12-10"),
        Said("I'll send it tomorrow because Friday is actually a holiday.", "tomorrow", "2026-12-10"),
        Said("I'll send it tomorrow because actually Friday is a holiday.", "tomorrow", "2026-12-10"),
        Said("Wyślę to jutro, a jednak w piątek.", "jutro"),
        Said("I'll send it tomorrow, actually Friday.", "tomorrow"),
    ])
    func aReasonOutweighsAWordOfCorrection(_ said: Said) {
        #expect(ActionReviewLine.date(said) == said.meant)
    }

    /// "That is" and "nie" right before the second day take the first back (a mutation that survived).
    @Test(arguments: [
        Said("I'll send it Friday, that is Monday.", "Friday"),
        Said("Wyślę to w piątek nie w poniedziałek.", "w piątek"),
        Said("I'll send it tomorrow, that is due Monday.", "tomorrow", "2026-12-10"),
    ])
    func aDaySaidAgainTakesTheFirstBack(_ said: Said) {
        #expect(ActionReviewLine.date(said) == said.meant)
    }

    /// Finding 2: words beside a weekday move it, so it has no nearest date.
    @Test(arguments: [
        Said("W piątek po świętach wyślę raport.", "W piątek po świętach"),
        Said("W poniedziałek po nowym roku wyślę raport.", "W poniedziałek po nowym roku"),
        Said("W poniedziałek po nowym roku wyślę raport.", "W poniedziałek"),
        Said("I'll send it the Monday after Christmas.", "the Monday after Christmas"),
        Said("I'll send it the Monday after the release.", "the Monday after"),
        Said("Zrobię to w piątek przed świętami.", "w piątek przed świętami"),
        Said("Zrobię to w piątek w styczniu.", "w piątek w styczniu"),
        Said("I'll do it on a Monday in January.", "on a Monday in January"),
        Said("I'll send it three weeks from Friday.", "three weeks from Friday"),
        Said("I'll send it a week on Friday.", "a week on Friday"),
        Said("I'll send it Friday week.", "Friday week"),
        Said("I'll update it every other Friday.", "every other Friday"),
        Said("I'll send it between Monday and Wednesday.", "Monday"),
        Said("Wyślę to między poniedziałkiem a środą.", "a środą"),
        Said("I'll send it the day before Friday.", "Friday"),
        Said("Dzień przed piątkiem wyślę.", "przed piątkiem"),
        Said("I'll send it Thursday or Friday.", "Thursday"),
    ])
    func aMovedWeekdayStaysEmpty(_ said: Said) {
        #expect(ActionReviewLine.date(said) == said.meant)
    }

    /// A meeting of that day does not move it.
    @Test(arguments: [
        Said("I'll wrap it up Thursday right after the standup.", "Thursday right after the standup", "2026-12-10"),
        Said("Wyślę to w poniedziałek po spotkaniu z zarządem.", "w poniedziałek po spotkaniu", "2026-12-14"),
        Said("Zrobię to w piątek zaraz po obiedzie.", "w piątek zaraz po obiedzie", "2026-12-11"),
        Said("I'll send it Friday after our call.", "Friday", "2026-12-11"),
        Said("W piątek po demo wyślę notatki.", "W piątek po demo", "2026-12-11"),
    ])
    func afterAMeetingOfTheDayKeepsIt(_ said: Said) {
        #expect(ActionReviewLine.date(said) == said.meant)
    }

    /// Finding 3: "may" and "Maja" after an ordinal.
    @Test(arguments: [
        Said("Do piętnastego Maja wyśle raport.", "Do piętnastego"),
        Said("Wyślę to do piętnastego Maja pomoże.", "do piętnastego"),
        Said("The 28th may clash with the release but I'll book it.", "The 28th"),
        Said("The 28th may turn out fine, I'll book it.", "The 28th"),
        Said("Maja, wyślę to do piętnastego.", "do piętnastego", "2026-12-15"),
        Said("I may send it on the 28th.", "on the 28th", "2026-12-28"),
        Said("Wyślę to pierwszego maja.", "pierwszego maja", "2027-05-01"),
    ])
    func mayAndMaja(_ said: Said) {
        #expect(ActionReviewLine.date(said) == said.meant)
    }

    /// Two Polish ordinals in a row are a day and the number of its month.
    @Test(arguments: [
        Said("Spotkanie wpiszę na drugiego drugiego.", "na drugiego drugiego", "2027-02-02"),
        Said("Wpiszę to na trzeciego trzeciego.", "trzeciego trzeciego", "2027-03-03"),
        Said("Wpiszę to na piętnastego pierwszego.", "piętnastego pierwszego", "2027-01-15"),
        Said("Wyślę to dwunastego dwunastego.", "dwunastego dwunastego", "2026-12-12"),
    ])
    func aMonthSaidAsAnOrdinal(_ said: Said) {
        #expect(ActionReviewLine.date(said) == said.meant)
    }

    /// Finding 11: another day or an ordinal that is no correction changes nothing.
    @Test(arguments: [
        Said("Wyślę to jutro, bo piętnastego mam urlop.", "jutro", "2026-12-10"),
        Said("I'll send it tomorrow because the board meets on the 15th.", "tomorrow", "2026-12-10"),
        Said("Wyślę raport w piątek, żeby był gotowy na piętnastego.", "w piątek", "2026-12-11"),
        Said("I'll send the fourth invoice on Friday.", "on Friday", "2026-12-11"),
        Said("I'll do the fifth interview tomorrow.", "tomorrow", "2026-12-10"),
        Said("Zadzwonię jutro do piątego klienta.", "jutro", "2026-12-10"),
        Said("Zadzwonię do czwartego kandydata jutro.", "jutro", "2026-12-10"),
        Said("I'll send it tomorrow, that is due Monday.", "tomorrow", "2026-12-10"),
        Said("Jutro wyślę, to jest pilne na poniedziałek.", "Jutro", "2026-12-10"),
        Said("Wyślę to w piątek, w poniedziałek mam urlop.", "w piątek", "2026-12-11"),
    ])
    func aReasonDoesNotTakeTheDayBack(_ said: Said) {
        #expect(ActionReviewLine.date(said) == said.meant)
    }

    /// Finding 12: a weekday beside its full date, a weekday of the next week, and a version number.
    @Test(arguments: [
        Said("Wpiszę to w piątek za tydzień.", "w piątek za tydzień", "2026-12-18"),
        Said("Wpiszę to za tydzień w piątek.", "za tydzień w piątek", "2026-12-18"),
        Said("Zrobię to w przyszłym tygodniu we wtorek.", "w przyszłym tygodniu we wtorek", "2026-12-15"),
        Said("I'll send it on Friday next week.", "Friday next week", "2026-12-18"),
        Said("Wyślę to w piątek osiemnastego grudnia.", "w piątek osiemnastego grudnia", "2026-12-18"),
        Said("I'll book it for Friday, December 18th.", "Friday, December 18th", "2026-12-18"),
        Said("Wyślę to w piątek osiemnastego.", "w piątek", "2026-12-18"),
        Said("Wyślę wersję 2.1 jutro.", "jutro", "2026-12-10"),
        Said("I'll ship release 3.12 on Friday.", "on Friday", "2026-12-11"),
    ])
    func aPhraseWithOneMeaningKeepsIt(_ said: Said) {
        #expect(ActionReviewLine.date(said) == said.meant)
    }

    /// The rows of the probe table that were right, and stay so.
    @Test(arguments: [
        Said("Wyślę ci to do piątku.", "do piątku", "2026-12-11"),
        Said("Wyślę to do końca miesiąca.", "do końca miesiąca", "2026-12-31"),
        Said("Wyślę to najpóźniej w piątek.", "w piątek", "2026-12-11"),
        Said("I'll send it in the week of the 14th.", "the week of the 14th"),
        Said("Wyślę to do dziesiątego.", "do dziesiątego", "2026-12-10"),
        Said("Wyślę to do dziesiątej.", "do dziesiątej"),
        Said("Wyślę to pojutrze rano.", "pojutrze rano", "2026-12-11"),
        Said("Zrobię to piątego stycznia.", "piątego stycznia", "2027-01-05"),
        Said("I'll send it by the first.", "by the first", "2027-01-01"),
        Said("Wyślę to w środę.", "w środę", "2026-12-16"),
        Said("I'll send it tomorrow night.", "tomorrow night", "2026-12-10"),
        Said("I'll do it on Friday the 11th.", "on Friday the 11th", "2026-12-11"),
        Said("Zarezerwuję na piętnastego.", "na piętnastego", "2026-12-15"),
        Said("I'll send it by the 15th of January.", "by the 15th of January", "2027-01-15"),
        Said("Wyślę to w trzecim tygodniu stycznia.", "w trzecim tygodniu stycznia"),
        Said("Wyślę to w pierwszym tygodniu stycznia.", "w pierwszym tygodniu stycznia"),
        Said("Wyślę to pierwszego tygodnia stycznia.", "pierwszego tygodnia stycznia"),
        Said("Wyślę to piętnaście dni po pierwszym.", "po pierwszym"),
        Said("I'll send it two days before the 15th.", "the 15th"),
        Said("Nie wyślę tego w piątek tylko w poniedziałek.", "w poniedziałek", "2026-12-14"),
        Said("On Tuesday the 22nd I'll send it.", "On Tuesday", "2026-12-22"),
        Said("Wyślę to w Wigilię.", "w Wigilię"),
    ])
    func whatWasRightStaysRight(_ said: Said) {
        #expect(ActionReviewLine.date(said) == said.meant)
    }

    /// Rows whose value is lost, or could be read either way: empty is fine, another day is not.
    @Test(arguments: [
        Said("Wyślę to w piątek, a nie, w poniedziałek.", "w piątek", "2026-12-14"),
        Said("Wyślę to za dwa dni.", "za dwa dni", "2026-12-11"),
        Said("Wieczorem w piątek wyślę.", "Wieczorem w piątek", "2026-12-11"),
        Said("Wyślę to w piątek wieczorem.", "w piątek wieczorem", "2026-12-11"),
        Said("Wyślę to jutro wieczorem.", "jutro wieczorem", "2026-12-10"),
        Said("I'll send it on Friday at the end of the day.", "Friday at the end of the day", "2026-12-11"),
        Said("I'll send it by end of day Friday.", "end of day Friday", "2026-12-11"),
        Said("I'll send it by end of day tomorrow.", "by end of day tomorrow", "2026-12-10"),
        Said("I'll send it by tomorrow end of day.", "tomorrow", "2026-12-10"),
    ])
    func aLostValueIsEmptyNotWrong(_ said: Said) {
        #expect(["", said.meant].contains(ActionReviewLine.date(said)))
    }

    /// Rows the review calls debatable, and one that depends on the model's phrase: as they are read now.
    @Test(arguments: [
        // "At the earliest" is a limit the card does not show.
        Said("I'll send it on the 15th at the earliest.", "on the 15th", "2026-12-15"),
        Said("Wyślę to w piątek, najpóźniej w poniedziałek.", "w piątek", "2026-12-11"),
    ])
    func debatableRows(_ said: Said) {
        #expect(ActionReviewLine.date(said) == said.meant)
    }

    @Test(arguments: [
        Said("I'll send it Friday, no, Monday.", "Friday"),
        Said("I'll send it Friday, no, let's do Monday.", "Friday"),
        Said("Wyślę to w piątek, nie, zróbmy poniedziałek.", "w piątek"),
    ])
    func aDayTakenBackInTheSameSentenceStaysEmpty(_ said: Said) {
        #expect(ActionReviewLine.date(said) == "")
    }

    /// A date phrase with a day that was taken back, beside the next sentence that says it again (a mutation that
    /// survived: the empty reading of one place must empty the field).
    @Test func aDayRefusedInOnePlaceStaysEmpty() {
        #expect(ActionReviewLine.date(Said("Nie w piątek. Dobra, wyślę w piątek.", "w piątek")) == "")
    }

    /// The spec reads a phrase said in very many ways as unknown (a mutation that survived).
    @Test func aPhraseSaidInVeryManyWaysStaysEmpty() {
        let ways = (10..<36).map { "jutro w 20\($0)" }.joined(separator: ", ")
        let meeting = ActionGuard.Meeting(
            date: ActionTestFixtures.day(2026, 12, 9),
            speakers: [ActionTestFixtures.speaker("natalia", "Natalia", isSelf: true, channel: .mic)],
            utterances: [
                ActionTestFixtures.utterance(1, "Natalia", "Wyślę raport."),
                ActionTestFixtures.utterance(2, "Natalia", ways + "."),
            ])
        let proposal = ActionGuard.Proposal(
            kind: .task, quote: "Wyślę raport.", speaker: "Natalia", title: "Raport", datePhrase: "jutro")
        let kept = ActionGuard(meeting: meeting).check([proposal]).kept.first?.proposal
        #expect(kept != nil)
        #expect(kept?.date == nil)
    }
}
