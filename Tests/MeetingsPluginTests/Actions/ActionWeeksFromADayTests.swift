import Testing

@testable import MeetingsPlugin

/// "A week from Friday" is the Friday after the coming one, and never the coming one (the local-model measurement of
/// 2026-12-13, section 9.5, and its second run of 2026-12-18). The lines are said on Wednesday 2026-12-09.
@Suite struct ActionWeeksFromADayTests {
    typealias Said = ActionReviewLine.Said

    @Test(arguments: [
        Said("I'll send it a week from Friday.", "a week from Friday", "2026-12-18"),
        Said("I'll send it one week from Friday.", "one week from Friday", "2026-12-18"),
        Said("I'll send it two weeks from Friday.", "two weeks from Friday", "2026-12-25"),
        Said("I'll send it a week from tomorrow.", "a week from tomorrow", "2026-12-17"),
        Said("I'll send it a week from today.", "a week from today", "2026-12-16"),
        Said("I'll book the room a week from Friday at nine.", "a week from Friday", "2026-12-18"),
        // The model's phrase is cut short; its neighbours are read with it.
        Said("I'll send it a week from Friday.", "Friday", "2026-12-18"),
        Said("I'll send it a week from Friday.", "from Friday", "2026-12-18"),
        // The date that is said again agrees.
        Said("I'll send it a week from Friday, the 18th.", "a week from Friday, the 18th", "2026-12-18"),
    ])
    func itIsCountedFromTheDay(_ said: Said) {
        #expect(ActionReviewLine.date(said) == said.meant)
    }

    /// A length, a rate, a rough day, a second day or another date beside it leaves the field empty.
    @Test(arguments: [
        Said("I'll book the van for a week from Friday.", "a week from Friday"),
        Said("I'll book the van for a week from Friday.", "Friday"),
        Said("I'll post it twice a week from Friday.", "a week from Friday"),
        Said("I'll write two drafts a week from Friday.", "a week from Friday"),
        Said("I'll write 3 posts a week from Friday.", "Friday"),
        Said("I'm off a week from Friday, I'll set the reply.", "a week from Friday"),
        Said("I'll send it about a week from Friday.", "a week from Friday"),
        Said("Not a week from Friday, I'll send it sooner.", "a week from Friday"),
        Said("I'll send it a week from Friday or Monday.", "a week from Friday"),
        Said("I'll send it a week from Friday, the 11th.", "a week from Friday, the 11th"),
        Said("I'll send it a week from Friday, no, Monday.", "a week from Friday"),
        Said("I'll send it a week from next Friday.", "a week from next Friday"),
        Said("I'll send it three weeks from Friday.", "Friday"),
    ])
    func anUncertainOneStaysEmpty(_ said: Said) {
        #expect(ActionReviewLine.date(said) == said.meant)
    }

    /// A number in the clause before says nothing about the weeks.
    @Test func aCountOfAnotherClauseIsNoRate() {
        let said = Said("I have all 3, I'll send it a week from Friday.", "a week from Friday", "2026-12-18")
        #expect(ActionReviewLine.date(said) == said.meant)
    }

    /// On a Friday "Friday" may be today or the next one.
    @Test func onTheSameWeekdayThereAreTwoReadings() {
        let friday = ActionTestFixtures.day(2026, 12, 11)
        #expect(
            ActionDateResolver(meetingDay: friday).resolve("a week from Friday")
                == [ActionTestFixtures.day(2026, 12, 18), ActionTestFixtures.day(2026, 12, 25)])
    }
}
