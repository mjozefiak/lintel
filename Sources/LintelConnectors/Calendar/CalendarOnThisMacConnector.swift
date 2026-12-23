import Foundation
import LintelKit

/// Adds an event to Calendar on this Mac. macOS asks for access on the first approve, never before.
///
/// EventKit cannot invite anyone, so the guests of a card are not added here: their invitation is the email draft of
/// `MailDraftConnector`.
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
                "connectors.calendarMac.help", defaultValue: "Events just for you, without guests",
                comment: "Connected apps: what Lintel uses the calendar of this Mac for"),
            via: LocalizedStringResource(
                "connectors.calendarMac.via", defaultValue: "Goes to Calendar on this Mac. No one else is invited.",
                comment: "Actions: the line of an event card without guests")),
        draftsInvitation: true)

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
        let event = try draft.calendarEvent()
        // The invitation goes by email after the event: a guest it cannot go to is asked for before anything is added.
        _ = try draft.addresses(.guests)
        switch await question.access(to: environment.calendar) {
        case .allowed: break
        case .notAsked, .denied: throw .forbidden
        case .unavailable: throw .unsupported
        }
        do {
            let id = try await environment.calendar.add(event)
            return ConnectorReceipt(remoteID: id, link: Self.openCalendar, completedAt: environment.now())
        } catch {
            switch error {
            case .notAllowed: throw .forbidden
            // No default calendar: nothing was created and the user can set one, so this can be tried again, unlike
            // `notFound` for a thing that is gone.
            case .noCalendar: throw .needsField(.calendar)
            case .failed: throw .serverError(httpStatus: nil)
            }
        }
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
