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

/// EventKit with write-only access.
public actor EventKitCalendarStore: CalendarEventStore {
    static let usageKey = "NSCalendarsWriteOnlyAccessUsageDescription"

    private let hasUsageText: Bool
    private lazy var store = EKEventStore()

    public init(bundle: Bundle = .main) {
        let text = bundle.object(forInfoDictionaryKey: Self.usageKey) as? String
        hasUsageText = text?.isEmpty == false
    }

    public func access() -> CalendarAccess {
        switch EKEventStore.authorizationStatus(for: .event) {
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
        entry.title = event.title
        entry.startDate = event.start
        entry.endDate = event.end
        entry.notes = event.details.isEmpty ? nil : event.details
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
