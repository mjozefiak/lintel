import EventKit
import Foundation

/// An event as the card shows it, without its guests.
public struct CalendarEvent: Sendable, Equatable {
    public var title: String
    public var start: Date
    public var end: Date
    public var details: String

    public init(title: String, start: Date, end: Date, details: String) {
        self.title = title
        self.start = start
        self.end = end
        self.details = details
    }
}

/// Whether Lintel may add events.
public enum CalendarAccess: Sendable, Equatable {
    /// macOS has not asked the user yet.
    case notAsked
    case allowed
    case denied
    /// This build has no text for the system's question, so it cannot be asked.
    case unavailable
}

public enum CalendarStoreError: Error, Sendable, Equatable {
    case notAllowed
    case noCalendar
    case failed
}

/// The calendar of this Mac. Lintel only adds events: it never reads one.
public protocol CalendarEventStore: Sendable {
    /// Never asks the user.
    func access() async -> CalendarAccess
    /// Shows the system's question; `true` when the user allowed it.
    func requestAccess() async -> Bool
    /// Adds the event to the user's default calendar and returns its id.
    func add(_ event: CalendarEvent) async throws(CalendarStoreError) -> String?
}

/// What `add` writes into an `EKEvent`, apart from the calendar, so it is tested without one.
struct CalendarEntryFields: Equatable {
    var title: String
    var startDate: Date
    var endDate: Date
    var notes: String?
}

extension CalendarEntryFields {
    init(_ event: CalendarEvent) {
        self.init(
            title: event.title, startDate: event.start, endDate: event.end,
            notes: event.details.isEmpty ? nil : event.details)
    }
}

/// EventKit with write-only access.
public actor EventKitCalendarStore: CalendarEventStore {
    static let usageKey = "NSCalendarsWriteOnlyAccessUsageDescription"

    private let hasUsageText: Bool
    private let authorization: @Sendable () -> EKAuthorizationStatus
    private lazy var store = EKEventStore()

    public init(bundle: Bundle = .main) {
        self.init(bundle: bundle) { EKEventStore.authorizationStatus(for: .event) }
    }

    /// `authorization` is what macOS says about this app, so a test does not depend on the tester's own answer.
    init(bundle: Bundle, authorization: @escaping @Sendable () -> EKAuthorizationStatus) {
        // The question needs the text in `Info.plist` itself; a localized lookup also answers from `InfoPlist.strings`.
        let text = bundle.infoDictionary?[Self.usageKey] as? String
        hasUsageText = text?.isEmpty == false
        self.authorization = authorization
    }

    public func access() -> CalendarAccess {
        switch authorization() {
        case .fullAccess, .writeOnly: .allowed
        // Asking without the usage text in Info.plist is a programming error to macOS, not a question.
        case .notDetermined: hasUsageText ? .notAsked : .unavailable
        case .denied, .restricted: .denied
        @unknown default: .denied
        }
    }

    public func requestAccess() async -> Bool {
        guard hasUsageText else { return false }
        return await withCheckedContinuation { continuation in
            store.requestWriteOnlyAccessToEvents { granted, _ in continuation.resume(returning: granted) }
        }
    }

    public func add(_ event: CalendarEvent) throws(CalendarStoreError) -> String? {
        guard let calendar = store.defaultCalendarForNewEvents else { throw .noCalendar }
        let entry = EKEvent(eventStore: store)
        entry.calendar = calendar
        let fields = CalendarEntryFields(event)
        entry.title = fields.title
        entry.startDate = fields.startDate
        entry.endDate = fields.endDate
        entry.notes = fields.notes
        do {
            try store.save(entry, span: .thisEvent, commit: true)
        } catch let error as EKError where error.code == .eventStoreNotAuthorized {
            throw .notAllowed
        } catch {
            throw .failed
        }
        return entry.eventIdentifier
    }
}
