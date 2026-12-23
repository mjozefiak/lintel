import Foundation
import LintelKit
import Testing

/// The dictation numbers' contract (spec `2026-12-23-start-screen`, step 2): additive, with defaults.
@Suite struct ActivityContractTests {
    @MainActor @Test func everythingHasADefault() {
        #expect(TestContext.make().activitySources().isEmpty)
    }

    @Test func daysAreOrderedByYearThenMonthThenDay() {
        let days = [
            CalendarDay(year: 2027, month: 1, day: 1),
            CalendarDay(year: 2026, month: 12, day: 31),
            CalendarDay(year: 2026, month: 2, day: 28),
            CalendarDay(year: 2026, month: 3, day: 1),
        ]
        #expect(days.sorted() == [days[2], days[3], days[1], days[0]])
    }
}
