import Foundation
import LintelKit
import Testing

@testable import LintelConnectors

@Suite struct CalendarConnectorTests {
    private func connector(_ store: FakeCalendarStore) -> CalendarOnThisMacConnector {
        CalendarOnThisMacConnector(environment: environment(calendar: store))
    }

    @Test func accessIsAskedOnTheFirstApproveOnly() async throws {
        let store = FakeCalendarStore(.notAsked)
        let calendar = connector(store)
        #expect(await calendar.status() == .connected(nil))
        #expect(try await calendar.connect() == .connected(nil))
        #expect(try await calendar.targets() == [.native(.event)])
        _ = calendar.fieldSpecs(for: .native(.event))
        #expect(store.requests == 0, "nothing before the approve asks")

        let receipt = try await calendar.execute(eventDraft())
        #expect(store.requests == 1)
        #expect(receipt == ActionReceipt(remoteID: "event-1", completedAt: completion))
        _ = try await calendar.execute(eventDraft())
        #expect(store.requests == 1, "asked once")
        let event = CalendarEvent(title: "Kick-off", start: start, end: start + 3600, details: "Plan")
        #expect(store.added == [event, event])
    }

    @Test func refusedAccessIsForbiddenAndAddsNothing() async {
        let asked = FakeCalendarStore(.notAsked, answer: false)
        let calendar = connector(asked)
        for _ in 1...2 {
            let found = await failure(of: eventDraft(), in: calendar)
            #expect(found == .forbidden)
        }
        #expect(asked.requests == 1, "a refusal is not asked again")
        #expect(asked.added.isEmpty)
        #expect(await calendar.status() == .notConnected)
    }

    @Test func aBuildWithoutTheUsageTextNeverAsks() async {
        let store = FakeCalendarStore(.unavailable)
        let calendar = connector(store)
        let found = await failure(of: eventDraft(), in: calendar)
        #expect(found == .unsupported)
        #expect(store.requests == 0)
        #expect(await calendar.status() == .notConnected)
    }

    /// The test runner's bundle has no usage text, so this is safe to run: it can never bring up the system's question.
    @Test func theSystemStoreDoesNotAskWithoutTheUsageText() async {
        #expect(await EventKitCalendarStore(bundle: Bundle(for: FakeCalendarStore.self)).requestAccess() == false)
    }

    @Test func anEventThatCannotBeAddedDoesNotBringUpTheQuestion() async {
        let cases: [(ActionValue, ConnectorError)] = [
            (.empty, .needsField(.when)),
            (.timeRange(.init(start: start, end: start - 60)), .rejected(httpStatus: nil)),
        ]
        for (when, expected) in cases {
            let store = FakeCalendarStore(.notAsked)
            let calendar = connector(store)
            let found = await failure(of: eventDraft(when: when), in: calendar)
            #expect(found == expected)
            #expect(store.requests == 0)
        }
    }

    @Test(arguments: [
        (CalendarStoreError.notAllowed, ConnectorError.forbidden), (.noCalendar, .notFound),
        (.failed, .serverError(httpStatus: nil)),
    ])
    func theStoresErrorsHaveACode(stored: CalendarStoreError, expected: ConnectorError) async {
        let calendar = connector(FakeCalendarStore(.allowed, failure: stored))
        let found = await failure(of: eventDraft(), in: calendar)
        #expect(found == expected)
    }

    @Test func onlyAnEventIsAdded() async {
        let store = FakeCalendarStore(.notAsked)
        let calendar = connector(store)
        let found = await failure(of: mailDraft(), in: calendar)
        #expect(found == .unsupported)
        #expect(store.requests == 0)
    }
}
