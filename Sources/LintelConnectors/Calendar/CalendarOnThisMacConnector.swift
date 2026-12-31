import Foundation
import LintelKit

/// Adds an event to Calendar on this Mac. macOS asks for access on the first approve, never before.
///
/// EventKit cannot invite anyone, so the guests of a card are not added here: their invitation is the email draft of
/// `MailDraftConnector`, and their names are the line the card announced (`ActionDraft.descriptionLine`), written at
/// the end of the description.
public struct CalendarOnThisMacConnector: Connector {
    private static let name = LocalizedStringResource(
        "connectors.calendarMac.name", defaultValue: "Calendar on this Mac",
        comment: "Connected apps and actions: the calendar of this Mac")

    public static let descriptor = ConnectorDescriptor(
        id: ConnectorID(rawValue: "calendar.mac"),
        group: .mailAndCalendar,
        kinds: [.event],
        layout: .native(.event),
        auth: .systemPermission(.calendarWriteOnly),
        hosts: .none,
        hold: .fixed(.seconds(6)),
        copy: ConnectorCopy(
            name: name,
            help: LocalizedStringResource(
                "connectors.calendarMac.help",
                defaultValue:
                    "Adds events to your default calendar, with the guests’ names in the description. Opens the invitation as an email draft.",
                comment: "Connected apps: what Lintel uses the calendar of this Mac for"),
            via: LocalizedStringResource(
                "connectors.calendarMac.via", defaultValue: "Goes to your default calendar. No one else is invited.",
                comment: "Actions: the line of an event card without guests")),
        draftsInvitation: true, appLink: openCalendar)

    /// Opens the Calendar app. The event itself cannot be linked: write-only access reads none back.
    static let openCalendar = URL(string: "ical://")

    private let environment: ConnectorEnvironment
    let question = CalendarAccessQuestion()

    public init(environment: ConnectorEnvironment) {
        self.environment = environment
    }

    /// Connected before macOS has asked, too: the question comes with the first approve.
    public func status() async -> ConnectionStatus {
        switch await environment.calendar.access() {
        case .notAsked, .allowed: .connected(nil)
        case .denied, .unavailable: .notConnected
        }
    }

    public func needsSystemSettings() async -> Bool { await environment.calendar.access() == .denied }

    /// Does not ask for access; the first approve does.
    public func connect() async throws(ConnectorError) -> ConnectionStatus { await status() }
    public func disconnect() async {}

    public func targets() async throws(ConnectorError) -> [ConnectorTarget] { [.native(.event)] }

    public func fieldSpecs(for target: ConnectorTarget) -> [ActionFieldSpec] {
        guard target == .native(.event) else { return [] }
        return [
            ActionFieldSpec(
                id: .title,
                label: .localized(
                    LocalizedStringResource(
                        "connectors.field.title", defaultValue: "Title", comment: "Actions: the event's title")),
                type: .text),
            ActionFieldSpec(
                id: .when,
                label: .localized(
                    LocalizedStringResource(
                        "connectors.field.when", defaultValue: "When", comment: "Actions: the event's day and time")),
                type: .timeRange, isRequired: true),
            ActionFieldSpec(
                id: .guests,
                label: .localized(
                    LocalizedStringResource(
                        "connectors.field.guests", defaultValue: "Guests", comment: "Actions: who is invited")),
                type: .people),
            ActionFieldSpec(
                id: .details,
                label: .localized(
                    LocalizedStringResource(
                        "connectors.field.description", defaultValue: "Description",
                        comment: "Actions: the event's description")),
                type: .longText),
            ActionFieldSpec(
                id: .calendar,
                label: .localized(
                    LocalizedStringResource(
                        "connectors.field.calendar", defaultValue: "Calendar",
                        comment: "Actions: the calendar the event goes to")),
                type: .choice,
                defaultValue: .choice(
                    ActionChoice(id: Self.descriptor.id.rawValue, title: String(localized: Self.name))),
                isEditable: false),
        ]
    }

    public func choices(_ request: ActionChoiceRequest) async throws(ConnectorError) -> [ActionChoice] { [] }

    public func execute(
        _ draft: ActionDraft, context: ActionExecutionContext
    ) async throws(ConnectorError) -> ConnectorReceipt {
        guard draft.target == .native(.event) else { throw .unsupported }
        // Checked first, so a card that cannot be added never brings up the system's question.
        var event = try draft.calendarEvent()
        let line = draft.descriptionLine
        if let line { event.details = Self.details(event.details, adding: line) }
        // The invitation goes by email after the event: a guest it cannot go to is asked for before anything is added.
        _ = try draft.addresses(.guests)
        switch await question.access(to: environment.calendar) {
        case .allowed: break
        // Not `forbidden`: a refused Mac is not connected, so the card leads to System Settings and is ready again once
        // access is on.
        case .notAsked, .denied: throw .notConnected
        case .unavailable: throw .unsupported
        }
        do {
            // No id in the receipt: an id offers Undo, and write-only access removes nothing.
            _ = try await environment.calendar.add(event)
            return ConnectorReceipt(
                link: Self.openCalendar, completedAt: environment.now(), wroteDescriptionLine: line != nil)
        } catch {
            switch error {
            case .notAllowed: throw .notConnected
            // No default calendar: nothing was created and the user can set one, so this can be tried again, unlike
            // `notFound` for a thing that is gone.
            case .noCalendar: throw .needsField(.calendar)
            case .failed: throw .serverError(httpStatus: nil)
            }
        }
    }

    /// The line after one empty line, or alone when there is no description.
    private static func details(_ details: String, adding line: String) -> String {
        var kept = Substring(details)
        while kept.last?.isWhitespace == true { kept = kept.dropLast() }
        return kept.isEmpty ? line : "\(kept)\n\n\(line)"
    }
}

/// Asks for the calendar once at a time: an approve that arrives while macOS is asking waits for the same answer.
actor CalendarAccessQuestion {
    private var pending: Task<CalendarAccess, Never>?
    /// The approves waiting for the pending answer (tests).
    private(set) var waiting = 0

    /// The access there is, after asking the user when macOS has not yet.
    func access(to calendar: any CalendarEventStore) async -> CalendarAccess {
        let answer =
            pending
            ?? Task {
                let access = await calendar.access()
                guard access == .notAsked else { return access }
                return await calendar.requestAccess() ? .allowed : .denied
            }
        pending = answer
        waiting += 1
        let access = await answer.value
        waiting -= 1
        if waiting == 0 { pending = nil }
        return access
    }
}
