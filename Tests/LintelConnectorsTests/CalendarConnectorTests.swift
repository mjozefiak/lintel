import EventKit
import Foundation
import LintelKit
import LintelTestSupport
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
        // The link opens the app: write-only access reads no event back to link to.
        let calendarApp = URL(string: "ical://")
        #expect(receipt == ActionReceipt(remoteID: "event-1", link: calendarApp, completedAt: completion))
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

    @Test(arguments: [true, false])
    func approvesThatArriveWhileMacOSAsksShareTheQuestionAndItsAnswer(allowed: Bool) async throws {
        let store = FakeCalendarStore(.notAsked, answer: allowed, held: true)
        let calendar = connector(store)
        let approves = (1...2).map { _ in Task { await failure(of: eventDraft(), in: calendar) } }
        await pollUntil("both approves wait for the answer") { await calendar.question.waiting == 2 }
        await pollUntil("macOS is asking") { store.requests > 0 }
        // A second question, if there were one, would come at once: nothing holds it back.
        try await Task.sleep(for: .milliseconds(200))
        #expect(store.requests == 1)
        store.answered.open()
        for approve in approves { #expect(await approve.value == (allowed ? nil : .forbidden)) }
        #expect(store.added.count == (allowed ? 2 : 0))
        #expect(await calendar.question.waiting == 0)
    }

    @Test func anAnswerIsNotRememberedPastItsQuestion() async throws {
        let store = FakeCalendarStore(.notAsked, answer: false)
        let calendar = connector(store)
        let refused = await failure(of: eventDraft(), in: calendar)
        #expect(refused == .forbidden)
        store.set(.allowed)  // The user allows it in System Settings.
        #expect(await failure(of: eventDraft(), in: calendar) == nil)
        #expect(store.added.count == 1)
        #expect(store.requests == 1)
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

    /// A bundle of its own with the usage text in `Info.plist` or only among the localized strings.
    private func bundle(textInInfoPlist: Bool, in folder: TemporaryFolder) throws -> Bundle {
        let contents = folder.url.appending(path: "Text.bundle/Contents")
        let strings = contents.appending(path: "Resources/en.lproj")
        try FileManager.default.createDirectory(at: strings, withIntermediateDirectories: true)
        var info = ["CFBundleIdentifier": "com.lintelapp.tests.text", "CFBundleDevelopmentRegion": "en"]
        if textInInfoPlist { info[EventKitCalendarStore.usageKey] = "Test text" }
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appending(path: "Info.plist"))
        if !textInInfoPlist {
            try Data("\"\(EventKitCalendarStore.usageKey)\" = \"Test text\";".utf8)
                .write(to: strings.appending(path: "InfoPlist.strings"))
        }
        return try #require(Bundle(url: folder.url.appending(path: "Text.bundle")))
    }

    /// The status is given to the store, so neither test reads or asks anything of the tester's calendar.
    @Test func withoutTheUsageTextAnUnaskedCalendarIsUnavailable() async throws {
        let folder = TemporaryFolder()
        let bundle = Bundle(for: FakeCalendarStore.self)
        #expect(await EventKitCalendarStore(bundle: bundle) { .notDetermined }.access() == .unavailable)
        let withText = try self.bundle(textInInfoPlist: true, in: folder)
        #expect(await EventKitCalendarStore(bundle: withText) { .notDetermined }.access() == .notAsked)
        #expect(await EventKitCalendarStore(bundle: bundle) { .writeOnly }.access() == .allowed)
        #expect(await EventKitCalendarStore(bundle: bundle) { .denied }.access() == .denied)
    }

    @Test func aTextOnlyInInfoPlistStringsDoesNotCount() async throws {
        let folder = TemporaryFolder()
        let bundle = try self.bundle(textInInfoPlist: false, in: folder)
        let localized = bundle.object(forInfoDictionaryKey: EventKitCalendarStore.usageKey) as? String
        #expect(localized == "Test text", "the localized lookup does find it")
        #expect(await EventKitCalendarStore(bundle: bundle) { .notDetermined }.access() == .unavailable)
    }

    @Test func theCardsTitleTimesAndDescriptionAreTheEventsFields() throws {
        #expect(
            CalendarEntryFields(try eventDraft().calendarEvent())
                == CalendarEntryFields(title: "Kick-off", startDate: start, endDate: start + 3600, notes: "Plan"))
        #expect(CalendarEntryFields(try eventDraft(details: "").calendarEvent()).notes == nil)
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
        (CalendarStoreError.notAllowed, ConnectorError.forbidden), (.noCalendar, .needsField(.calendar)),
        (.failed, .serverError(httpStatus: nil)),
    ])
    func theStoresErrorsHaveACode(stored: CalendarStoreError, expected: ConnectorError) async {
        let calendar = connector(FakeCalendarStore(.allowed, failure: stored))
        let found = await failure(of: eventDraft(), in: calendar)
        #expect(found == expected)
    }

    /// The invitation goes by email after the event: a guest it cannot go to is asked for before anything is added.
    @Test func aGuestWithoutOneAddressStopsTheEventBeforeItIsAdded() async {
        let store = FakeCalendarStore(.notAsked)
        let guest = ActionPerson(name: "Ingrid", address: "ingrid@example.com, ola@example.com")
        let found = await failure(of: eventDraft(guests: [guest]), in: connector(store))
        #expect(found == .needsField(.guests))
        #expect(store.requests == 0 && store.added.isEmpty)
    }

    @Test func onlyAnEventIsAdded() async {
        let store = FakeCalendarStore(.notAsked)
        let calendar = connector(store)
        let found = await failure(of: mailDraft(), in: calendar)
        #expect(found == .unsupported)
        #expect(store.requests == 0)
    }
}
