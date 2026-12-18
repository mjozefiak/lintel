import Foundation
import LintelKit

/// What Lintel knows about an app before it talks to it.
public struct ConnectorDescriptor: Sendable {
    public let id: ConnectorID
    public let group: ConnectorGroup
    /// What `execute` accepts from a card of this app.
    public let kinds: Set<ActionKind>
    public let layout: ActionCardLayoutID
    public let auth: ConnectorAuth
    public let hosts: HostAllowlist
    public let hold: HoldPolicy
    public let copy: ConnectorCopy
}

/// The app's group on the Connected apps page.
public enum ConnectorGroup: Sendable, Equatable {
    case mailAndCalendar
    case workTools
    case automations
}

/// Which look the app's cards have.
public enum ActionCardLayoutID: Sendable, Equatable {
    case native(ActionKind)
    case dynamic
    case zapierSuggestion
}

/// How the app lets Lintel in. The ways that need a network arrive with their connectors.
public enum ConnectorAuth: Sendable, Equatable {
    public enum SystemPermission: Sendable, Equatable {
        case calendarWriteOnly
    }

    case none
    case systemPermission(SystemPermission)
}

/// Every host the app's connector may call.
public struct HostAllowlist: Sendable, Equatable {
    public let hosts: Set<String>

    /// A connector that stays on this Mac.
    public static let none = HostAllowlist(hosts: [])
}

/// How long an approved action waits before it runs; Undo during the wait cancels it.
public enum HoldPolicy: Sendable, Equatable {
    case none
    /// Only an event with guests waits (Q7 = A, D6 = B).
    case eventWithGuests(Duration)

    /// A send to one of the user's webhooks waits this long, whatever the card's own app holds (I21, I24).
    public static let automation = Duration.seconds(10)

    public func duration(for draft: ActionDraft) -> Duration? {
        switch self {
        case .none: nil
        case .eventWithGuests(let duration): draft.people(.guests).isEmpty ? nil : duration
        }
    }
}

/// The app's words, from the accepted prototype.
public struct ConnectorCopy: Sendable {
    public let name: LocalizedStringResource
    /// The line under the name on the Connected apps page; `nil` for an app without a row there.
    public let help: LocalizedStringResource?
    /// How the card says it will be sent.
    public let via: LocalizedStringResource
}
