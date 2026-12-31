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
    /// The app cannot invite anyone: after an event is added, an invitation to the guests with an address opens as an
    /// email draft.
    public var draftsInvitation = false
    /// Where "Open <App>" leads; `nil` when the app has no address Lintel may open.
    public var appLink: URL?

    /// Whether this finished draft still has guests to be told, by an email draft: only one with an address can be.
    public func needsInvitationDraft(_ draft: ActionDraft) -> Bool {
        draftsInvitation && draft.kind == .event
            && draft.people(.guests).contains { !($0.address ?? "").allSatisfy(\.isWhitespace) }
    }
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

/// How the app lets Lintel in.
public enum ConnectorAuth: Sendable, Equatable {
    public enum SystemPermission: Sendable, Equatable {
        case calendarWriteOnly
    }

    case none
    case systemPermission(SystemPermission)
    /// Sign-in in the browser (`OAuthPKCEClient`).
    case oauth
    /// A token the user creates in the app and types into Lintel.
    case apiToken
}

/// Every host the app's connector may call.
public struct HostAllowlist: Sendable, Equatable {
    public let hosts: Set<String>

    /// A connector that stays on this Mac.
    public static let none = HostAllowlist(hosts: [])

    /// For an app whose host the user types: that host and only when it is one name under `domain`
    /// (`acme.atlassian.net` under `atlassian.net`), lowercase, without a port or anything else; otherwise nothing.
    public static func site(_ host: String, under domain: String) -> HostAllowlist {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        let parent = domain.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count == parent.count + 1, labels.dropFirst().elementsEqual(parent), let name = labels.first,
            name.wholeMatch(of: /[a-z0-9](?:[a-z0-9\-]*[a-z0-9])?/) != nil
        else { return .none }
        return HostAllowlist(hosts: [host])
    }
}

/// How long an approved action waits before it runs; Undo during the wait cancels it.
public enum HoldPolicy: Sendable, Equatable {
    case none
    /// Every approve of the app waits this long. A calendar event too, with or without guests (owner decision
    /// 2026-12-23): write-only access cannot delete what was added, so Undo works only before it is.
    case fixed(Duration)

    /// A send to one of the user's webhooks waits this long, whatever the card's own app holds (I21, I24).
    public static let automation = Duration.seconds(10)

    public var duration: Duration? {
        switch self {
        case .none: nil
        case .fixed(let duration): duration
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
    /// The same for the user's own task, where the app writes no person for them (LIN-126); `nil` for an app that
    /// writes nobody as words.
    public var viaOwnTask: LocalizedStringResource? = nil
}
