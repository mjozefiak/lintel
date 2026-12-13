import Foundation
import Testing

@testable import MeetingsPlugin

/// The date tables of `scripts/actions-eval/test_actions_eval.py` (`DateTests`), ported one test per Python case, plus
/// the two weekday-arithmetic examples of the spike (§4.1–4.2) and the injected time zone of the `Date` initializer.
@Suite struct ActionDateResolverTests {
    private let wednesday = ActionDay(year: 2026, month: 11, day: 18)

    private func resolve(_ phrase: String, _ base: ActionDay) -> Set<ActionDay> {
        ActionDateResolver(meetingDay: base).resolve(phrase)
    }

    private func day(_ year: Int, _ month: Int, _ day: Int) -> ActionDay {
        ActionDay(year: year, month: month, day: day)
    }

    /// Python `DateTests.test_relative_words`.
    @Test func relativeWords() {
        #expect(resolve("do jutra", wednesday) == [day(2026, 11, 19)])
        #expect(resolve("pojutrze", day(2026, 11, 23)) == [day(2026, 11, 25)])
        #expect(resolve("dziś wieczorem", wednesday) == [wednesday])
        #expect(resolve("by end of day", wednesday) == [wednesday])
    }

    /// Python `DateTests.test_weekdays`.
    @Test func weekdays() {
        #expect(resolve("do piątku", wednesday) == [day(2026, 11, 20)])
        #expect(resolve("w przyszły wtorek", wednesday) == [day(2026, 11, 24), day(2026, 12, 1)])
        #expect(resolve("next Friday", wednesday) == [day(2026, 11, 20), day(2026, 11, 27)])
        #expect(resolve("środowe demo", day(2026, 11, 26)) == [day(2026, 12, 2)])
        #expect(resolve("środowisko testowe", wednesday) == [])
    }

    /// Python `DateTests.test_explicit_days`.
    @Test func explicitDays() {
        #expect(resolve("na trzeciego grudnia", day(2026, 11, 23)) == [day(2026, 12, 3)])
        #expect(resolve("termin trzydziesty listopada", day(2026, 11, 25)) == [day(2026, 11, 30)])
        #expect(resolve("for December first at ten", day(2026, 11, 23)) == [day(2026, 12, 1)])
        #expect(resolve("do 1.12", day(2026, 11, 23)) == [day(2026, 12, 1)])
    }

    /// Python `DateTests.test_weekday_in_a_later_week`.
    @Test func weekdayInALaterWeek() {
        let tuesday = day(2026, 11, 24)
        #expect(resolve("za dwa tygodnie w poniedziałek", tuesday).contains(day(2026, 12, 7)))
        #expect(resolve("za tydzień w środę", tuesday).contains(day(2026, 12, 2)))
        #expect(
            resolve("two weeks from now on Monday", tuesday).union(resolve("in two weeks on Monday", tuesday))
                .contains(day(2026, 12, 7)))
    }

    /// Python `DateTests.test_end_of_week`.
    @Test func endOfWeek() {
        #expect(resolve("do końca tygodnia", day(2026, 11, 23)) == [day(2026, 11, 27), day(2026, 11, 29)])
    }

    /// Spike §4.1: "w przyszły wtorek" on a Wednesday has two readings; a Friday said on a Wednesday has one.
    @Test func weekdayArithmeticOfTheSpike() {
        #expect(
            resolve("Zrobię nam retro w przyszły wtorek o czternastej", wednesday) == [
                day(2026, 11, 24), day(2026, 12, 1),
            ])
        #expect(resolve("wyślę zarządowi raport w piątek", day(2026, 11, 25)) == [day(2026, 11, 27)])
    }

    /// Spike §4.2: "za dwa tygodnie w poniedziałek" has three readings, so the guard cannot pick one.
    @Test func aPhraseWithMoreThanOneReadingStaysAmbiguous() {
        let readings = resolve("wpiszę nam przegląd budżetu za dwa tygodnie w poniedziałek", day(2026, 11, 24))
        #expect(readings == [day(2026, 11, 30), day(2026, 12, 7), day(2026, 12, 8)])
    }

    /// The meeting's local day comes from the injected time zone, never from the process's.
    @Test func theMeetingDayUsesTheInjectedTimeZone() {
        let instant = Date(timeIntervalSince1970: 1_794_967_200)  // 2026-11-18 02:00 UTC
        let utc = ActionDateResolver(meetingDate: instant, timeZone: TimeZone(identifier: "UTC") ?? .current)
        #expect(utc.meetingDay == day(2026, 11, 18))
        let newYork = ActionDateResolver(
            meetingDate: instant, timeZone: TimeZone(identifier: "America/New_York") ?? .current)
        #expect(newYork.meetingDay == day(2026, 11, 17))
    }
}
