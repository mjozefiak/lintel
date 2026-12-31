import Foundation
import LintelKit

/// What detection may propose in an app. The contract's own type, so nothing is translated on the way to the shell.
public typealias ConnectorTarget = ActionTarget.Content
/// What an app answered; it carries no content of what was sent.
public typealias ConnectorReceipt = ActionReceipt

/// Where the connection of one app stands.
public enum ConnectionStatus: Sendable, Equatable {
    case notConnected
    case connected(ActionAccount?)
    case expired
    case needsUpdate
}

/// One app Lintel can act in (spec `2026-12-09-post-meeting-actions`, "Connector model"). A new app is one type and
/// one line in `ConnectorRegistry.all`.
///
/// `execute` is called only after the user's click, when the hold has ended. Every other method sends no content of a
/// meeting, except that `choices` sends its query and what is picked in the card's other pickers.
public protocol Connector: Sendable {
    static var descriptor: ConnectorDescriptor { get }
    init(environment: ConnectorEnvironment)

    /// After a call that failed with `signInExpired` or `notConnected` it answers so until the user has signed in or
    /// connected again: a card shows the stored failure only until this says `connected`.
    func status() async -> ConnectionStatus
    /// Connects the app from the Connected apps page.
    func connect() async throws(ConnectorError) -> ConnectionStatus
    func disconnect() async
    func targets() async throws(ConnectorError) -> [ConnectorTarget]
    /// The card's fields, in its order; empty for a target the connector does not have.
    func fieldSpecs(for target: ConnectorTarget) -> [ActionFieldSpec]
    /// The entries of a picker; `request.picked` is for a list that depends on another one.
    func choices(_ request: ActionChoiceRequest) async throws(ConnectorError) -> [ActionChoice]
    /// An app that changes something before it runs the action may do that only when `context.mayEnable`, and awaits
    /// the answer of `context.reached` before its next request (see `ActionExecutionContext`).
    func execute(
        _ draft: ActionDraft, context: ActionExecutionContext
    ) async throws(ConnectorError) -> ConnectorReceipt
    /// Removes the one thing `execute` created, named by the receipt's id; only after the user's click on Undo. The
    /// default refuses, so an app removes something only when it says it can.
    func revert(remoteID: String, kind: ActionKind) async throws(ConnectorError)
    /// While `status()` answers `notConnected`: whether that is because macOS refused access, which only System
    /// Settings changes. The default is `false`.
    func needsSystemSettings() async -> Bool
    /// Where "Open <App>" of a card leads. The default is the descriptor's; an app that lives at an address of the
    /// user's own answers that one, or `nil`.
    func appLink() async -> URL?
}

extension Connector {
    public func revert(remoteID: String, kind: ActionKind) async throws(ConnectorError) { throw .unsupported }
    public func needsSystemSettings() async -> Bool { false }
    public func appLink() async -> URL? { Self.descriptor.appLink }
}

/// What the connectors reach the system through, so tests and QA runs never open a mail app or a calendar.
public struct ConnectorEnvironment: Sendable {
    public var mail: any MailComposer
    public var calendar: any CalendarEventStore
    public var invitations: InvitationFolder
    public var now: @Sendable () -> Date
    /// What the networked apps go through; `.none` sends and stores nothing.
    public let network: ConnectorNetwork
    /// What the user typed and picked on the "Trial connections" page.
    public let trialSettings: TrialSettingsStore
    /// What Lintel created, which is all that Undo may touch.
    public let ledger: CreatedLedger

    public init(
        mail: any MailComposer,
        calendar: any CalendarEventStore,
        invitations: InvitationFolder,
        now: @escaping @Sendable () -> Date = { Date() },
        network: ConnectorNetwork = .none
    ) {
        self.mail = mail
        self.calendar = calendar
        self.invitations = invitations
        self.now = now
        self.network = network
        trialSettings = TrialSettingsStore(keychain: network.keychain)
        ledger = CreatedLedger(keychain: network.keychain)
    }

    /// The hard block on writes (`TargetLock`).
    public var lock: TargetLock { TargetLock(settings: trialSettings, confined: network.confined) }
    public var tokens: ConnectorTokenStore { ConnectorTokenStore(keychain: network.keychain) }
    /// The one way out of a networked app: its hosts only, writes only with a permit. `hosts` for an app whose host
    /// the user types (`HostAllowlist.site`): asked at every request.
    public func transport(
        for descriptor: ConnectorDescriptor, hosts: (@Sendable () -> HostAllowlist)? = nil
    ) -> any ConnectorTransport {
        network.transport(for: descriptor, hosts: hosts)
    }

    /// The sign-in of a networked app; without a browser while the app is not admitted.
    public func signIn(for descriptor: ConnectorDescriptor) -> OAuthPKCEClient {
        OAuthPKCEClient(
            transport: transport(for: descriptor), openBrowser: network.browser(for: descriptor.id), now: now)
    }
}
