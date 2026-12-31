import Foundation
import LintelKit
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelConnectors
@testable import NotesPlugin

/// An event that ends on another day than it starts: what the card says is what the calendar of this Mac and the
/// invitation get.
@Suite("Actions: the end of an event, from the card to the calendar")
struct ActionsEventEndTests {
    private let format = ActionFormatting(
        locale: Locale(identifier: "en_GB"), timeZone: TimeZone(identifier: "Europe/Warsaw") ?? .gmt)

    private func date(_ day: Int, _ hour: Int, _ minute: Int) -> Date {
        let parts = DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute)
        return format.calendar.date(from: parts) ?? .distantPast
    }

    private func presentation(_ when: ActionValue) -> ActionCardPresentation {
        let item = ActionItem(
            key: ActionKey(pluginID: PluginID(rawValue: "meetings"), id: "end"),
            noteKey: NoteKey(pluginID: PluginID(rawValue: "meetings"), id: "note"),
            kind: .event, connectorID: ConnectorID(rawValue: "calendar.mac"), title: "Review",
            quote: ActionQuote(text: "Let us review it."), speaker: ActionSpeaker(name: "You", role: .self),
            fields: [
                ActionField(
                    id: ActionFieldID(rawValue: "when"), label: .verbatim("When"), type: .timeRange, value: when)
            ],
            layout: .native(.event), viaLine: "Via", revision: "1", state: .ready, createdAt: .distantPast)
        var context = ActionCardContext(appName: "Calendar")
        context.format = format
        return ActionCardPresentation(item, context)
    }

    /// The value the end picker leaves: it reports the chosen hour on the day of the end it shows.
    private func picked(end hour: Int, _ minute: Int, from start: Date, to end: Date) -> ActionValue {
        let edit = ActionDateEdit(
            type: .timeRange, value: .timeRange(ActionTimeRange(start: start, end: end)), calendar: format.calendar,
            now: start)
        let shown = format.calendar.date(bySettingHour: hour, minute: minute, second: 0, of: end) ?? end
        return edit.picking(end: shown)
    }

    /// Approves the event and returns what reached the calendar.
    private func added(_ value: ActionValue) async throws -> [CalendarEvent] {
        let store = EventStoreSpy()
        let calendar = CalendarOnThisMacConnector(
            environment: ConnectorEnvironment(
                mail: MailComposerSpy(), calendar: store,
                invitations: InvitationFolder(root: URL(filePath: "/nonexistent/lintel"), clock: TestClock()),
                now: { .distantPast }))
        _ = try await calendar.execute(
            ActionDraft(
                kind: .event, connectorID: CalendarOnThisMacConnector.descriptor.id, target: .native(.event),
                values: [
                    .init(id: .title, value: .text("Review")), .init(id: .when, value: value),
                    .init(id: .guests, value: .people([])), .init(id: .details, value: .longText("")),
                ]),
            context: ActionExecutionContext())
        return store.added
    }

    private func words(_ day: Int, _ hour: Int, _ minute: Int) -> (day: String, time: String) {
        (format.day(date(day, hour, minute)), format.time(date(day, hour, minute)))
    }

    @Test("an end picked before midnight is the same day on the card, in the calendar and in the invitation")
    func endBeforeMidnight() async throws {
        let value = picked(end: 23, 55, from: date(29, 23, 45), to: date(30, 0, 15))
        let start = words(29, 23, 45)
        let line = "\(start.day), \(start.time)–\(format.time(date(29, 23, 55)))"
        let card = presentation(value)
        #expect(card.display(value) == line)
        #expect(card.subline.hasPrefix(line))
        #expect(card.spokenSubline.hasPrefix(line))

        let event = try #require(try await added(value).first)
        #expect(event.start == date(29, 23, 45))
        #expect(event.end == date(29, 23, 55))
        let invitation = String(decoding: IcsBuilder.file(for: event, stamp: .distantPast), as: UTF8.self)
        #expect(invitation.contains("DTSTART:20261229T224500Z"))
        #expect(invitation.contains("DTEND:20261229T225500Z"))
    }

    @Test("an end on the next day is named with its day everywhere, and that day is what is sent")
    func endOnTheNextDay() async throws {
        let value = picked(end: 0, 30, from: date(29, 23, 45), to: date(30, 0, 15))
        let start = words(29, 23, 45)
        let end = words(30, 0, 30)
        let line = "\(start.day), \(start.time)–\(end.day), \(end.time)"
        let card = presentation(value)
        #expect(card.display(value) == line)
        #expect(card.subline.hasPrefix(line))
        #expect(card.spokenSubline.hasPrefix(line))
        #expect(
            card.endText(of: ActionTimeRange(start: date(29, 23, 45), end: date(30, 0, 30)))
                == "\(end.day), \(end.time)")

        let event = try #require(try await added(value).first)
        #expect(event.end == date(30, 0, 30))
        let invitation = String(decoding: IcsBuilder.file(for: event, stamp: .distantPast), as: UTF8.self)
        #expect(invitation.contains("DTEND:20261229T233000Z"))
    }
}

/// Adding an event hands nothing to the mail app.
private struct MailComposerSpy: MailComposer {
    func open(_ mailto: URL) -> Bool { false }
    func compose(_ message: MailMessage, attachment: URL?) -> Bool { false }
}

private final class EventStoreSpy: CalendarEventStore {
    private let events = Mutex<[CalendarEvent]>([])

    var added: [CalendarEvent] { events.withLock { $0 } }

    func access() async -> CalendarAccess { .allowed }

    func requestAccess() async -> Bool { true }

    func add(_ event: CalendarEvent) async throws(CalendarStoreError) -> String? {
        events.withLock { $0.append(event) }
        return "event"
    }
}
