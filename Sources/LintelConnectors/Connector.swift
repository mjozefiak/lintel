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
/// meeting, except that `choices` sends its query.
public protocol Connector: Sendable {
    static var descriptor: ConnectorDescriptor { get }
    init(environment: ConnectorEnvironment)

    func status() async -> ConnectionStatus
    /// Connects the app from the Connected apps page.
    func connect() async throws(ConnectorError) -> ConnectionStatus
    func disconnect() async
    func targets() async throws(ConnectorError) -> [ConnectorTarget]
    /// The card's fields, in its order; empty for a target the connector does not have.
    func fieldSpecs(for target: ConnectorTarget) -> [ActionFieldSpec]
    func choices(for field: ActionFieldID, query: String) async throws(ConnectorError) -> [ActionChoice]
    func execute(_ draft: ActionDraft) async throws(ConnectorError) -> ConnectorReceipt
}

extension Connector {
    var descriptor: ConnectorDescriptor { Self.descriptor }
}

/// What the connectors reach the system through, so tests and QA runs never open a mail app or a calendar.
public struct ConnectorEnvironment: Sendable {
    public var mail: any MailComposer
    public var calendar: any CalendarEventStore
    public var invitations: InvitationFolder
    public var now: @Sendable () -> Date

    public init(
        mail: any MailComposer,
        calendar: any CalendarEventStore,
        invitations: InvitationFolder,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.mail = mail
        self.calendar = calendar
        self.invitations = invitations
        self.now = now
    }
}
