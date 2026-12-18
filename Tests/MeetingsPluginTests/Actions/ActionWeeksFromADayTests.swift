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
        Said("I'll schedule the demo a week from Friday at 9:30 with Anna.", "a week from Friday", "2026-12-18"),
        Said("I'll book the room a week from Friday at nine in the morning.", "a week from Friday", "2026-12-18"),
        Said("I'll book the room a week from Friday at 9am with Anna.", "a week from Friday", "2026-12-18"),
        Said("I'll book the room a week from Friday at noon for Anna.", "a week from Friday", "2026-12-18"),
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
        Said("I'll send it a week from this Friday.", "a week from this Friday"),
        Said("I'll send it a week from the coming Friday.", "a week from the coming Friday"),
        Said("It takes a week. From Friday I'll send it daily.", "a week. From Friday"),
    ])
    func anUncertainOneStaysEmpty(_ said: Said) {
        #expect(ActionReviewLine.date(said) == said.meant)
    }

    /// Without "for" it may still be how long something takes from that day: two readings (spec rule 6).
    @Test(arguments: [
        Said("I'll be on leave two weeks from Monday.", "two weeks from Monday"),
        Said("I'll be away a week from Friday until Monday.", "a week from Friday"),
        Said("I'll have a week from Monday to test it.", "a week from Monday"),
        Said("Two weeks from Monday I'm on vacation.", "Two weeks from Monday"),
        Said("I'll file my leave two weeks from Monday.", "two weeks from Monday"),
        Said("I'll send Anna there a week from Friday until Monday.", "a week from Friday"),
        Said("I'll send them the kit a week from Monday to test it.", "a week from Monday"),
        // What is booked, closed, shared, put or set lasts.
        Said("I'll book the lab two weeks from Monday.", "two weeks from Monday"),
        Said("I'll book the lab two weeks from Monday at two sites.", "two weeks from Monday"),
        Said("I'll book the lab two weeks from Monday at the office.", "two weeks from Monday"),
        Said("We'll close the office two weeks from Monday.", "two weeks from Monday"),
        Said("I'll schedule the lab two weeks from Monday.", "two weeks from Monday"),
        Said("I'll share the desk two weeks from Monday.", "two weeks from Monday"),
        Said("I'll put Anna on support two weeks from Monday.", "two weeks from Monday"),
        Said("I'll set the discount two weeks from Monday.", "two weeks from Monday"),
        // The verb stands in the next clause.
        Said("Two weeks from Monday I'm in Rome, I'll send it.", "Two weeks from Monday"),
        // Two clauses, so nobody said "a week from Friday".
        Said("I'll send it in a week, from Friday we are closed.", "a week, from Friday"),
        Said("I'll run the pilot two weeks from Monday.", "two weeks from Monday"),
        Said("I'll move it two weeks from Monday.", "two weeks from Monday"),
        Said("I'll set the reply, I'm in Rome two weeks from Monday.", "two weeks from Monday"),
    ])
    func aLengthWithoutForStaysEmpty(_ said: Said) {
        #expect(ActionReviewLine.date(said) == said.meant)
    }

    /// The words that give a length, beside a verb that alone would make it a day.
    @Test(arguments: [
        "have", "has", "had", "get", "got", "need", "needs", "give", "gives", "want", "another",
    ])
    func aWordThatGivesALengthLeavesItEmpty(_ word: String) {
        let said = Said("I'll send what they \(word) two weeks from Monday.", "two weeks from Monday")
        #expect(ActionReviewLine.date(said) == said.meant)
    }

    /// What is said in another clause changes nothing.
    @Test(arguments: [
        Said("I'll send it a week from Friday, I'm on leave now.", "a week from Friday", "2026-12-18"),
        Said("A week from Friday I'll send it.", "A week from Friday", "2026-12-18"),
        Said("I'm on leave now, I'll send it a week from Friday.", "a week from Friday", "2026-12-18"),
        Said("I'll have to send it a week from Friday.", "a week from Friday", "2026-12-18"),
    ])
    func aDayOfSomethingDoneOnceIsKept(_ said: Said) {
        #expect(ActionReviewLine.date(said) == said.meant)
    }

    /// The "3" stands within three words of the phrase, but in the clause before it.
    @Test func aCountOfAnotherClauseIsNoRate() {
        let said = Said("I have 3, send it a week from Friday.", "a week from Friday", "2026-12-18")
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
