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
}

extension Connector {
    public func revert(remoteID: String, kind: ActionKind) async throws(ConnectorError) { throw .unsupported }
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
