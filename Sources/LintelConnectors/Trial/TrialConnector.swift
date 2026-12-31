import Foundation
import LintelKit

/// One input of an app's row on the "Trial connections" page.
public struct TrialField: Sendable, Identifiable {
    public let id: String
    public let label: LocalizedStringResource
    /// Typed into a covered field, never shown again and gone at Disconnect.
    public let isSecret: Bool

    public init(id: String, label: LocalizedStringResource, isSecret: Bool) {
        self.id = id
        self.label = label
        self.isSecret = isSecret
    }
}

/// One thing the user may pick as the only target Lintel writes to.
public struct TrialTarget: Sendable, Identifiable, Equatable {
    public let id: String
    /// The app's own words: shown as they are.
    public let title: String
    public let values: [TargetKey: String]

    public init(id: String, title: String, values: [TargetKey: String]) {
        self.id = id
        self.title = title
        self.values = values
    }
}

/// An app of the trial: it reaches a server, so it is offered only in a trial build, connects from the "Trial
/// connections" page and writes only to the target picked there. `connect()` reads what was typed from
/// `TrialSettingsStore`, and its tokens live in the session of `ConnectorEnvironment.trialSession`.
public protocol TrialConnector: Connector {
    static var trialFields: [TrialField] { get }
    var environment: ConnectorEnvironment { get }
    /// What the user may pick, read from the connected account.
    func trialTargets() async throws(ConnectorError) -> [TrialTarget]
    /// Takes back one thing `execute` made. Only the shared Undo below calls it, after its checks: `item` is Lintel's
    /// own entry, made with the account that is connected, and `permit` is for the target it was made in. Its requests
    /// go with `send(as: item.account)`.
    func takeBack(_ item: CreatedItem, kind: ActionKind, permit: WritePermit) async throws(ConnectorError)
    /// The app's own sentence for why something on the page did not work, when the closed error cannot say it; `nil`
    /// (the default) for the page's sentence.
    static func trialSentence(for error: ConnectorError) -> LocalizedStringResource?
}

extension TrialConnector {
    public static func trialSentence(for error: ConnectorError) -> LocalizedStringResource? { nil }

    /// The card's Undo, the same for every app of the trial and refused before any request: Lintel's own entry, then
    /// the account it was made with, then the target it was made in, which must still be the picked one. The entry
    /// goes once the app has taken the thing back.
    public func revert(remoteID: String, kind: ActionKind) async throws(ConnectorError) {
        let id = Self.descriptor.id
        guard let item = environment.ledger.find(remoteID, for: id) else { throw .notFound }
        switch await status() {
        case .connected(let account) where account?.address == item.account: break
        case .expired: throw .signInExpired
        default: throw .notConnected
        }
        let targets = item.targets.map { (TargetKey(rawValue: $0.key), Optional($0.value)) }
        let permit = try environment.lock.permit(for: id, Dictionary(uniqueKeysWithValues: targets))
        try await takeBack(item, kind: kind, permit: permit)
        environment.ledger.forget(remoteID, for: id)
    }
}

/// Refreshes with the profile as it is now: a client id typed after the start is used at once.
public struct TrialTokenRefresher: TokenRefresher {
    private let profile: @Sendable () throws(ConnectorError) -> OAuthProfile
    private let transport: any ConnectorTransport
    private let now: @Sendable () -> Date

    public init(
        transport: any ConnectorTransport, now: @escaping @Sendable () -> Date,
        profile: @escaping @Sendable () throws(ConnectorError) -> OAuthProfile
    ) {
        self.profile = profile
        self.transport = transport
        self.now = now
    }

    public func refresh(_ refreshToken: String) async throws(ConnectorError) -> OAuthTokens {
        try await OAuthTokenRefresher(profile: try profile(), transport: transport, now: now).refresh(refreshToken)
    }
}

extension ConnectorEnvironment {
    /// The one session of an app on trial. A connection of another account forgets the picked target.
    public func trialSession(
        for descriptor: ConnectorDescriptor, transport: any ConnectorTransport, refresher: any TokenRefresher
    ) -> ConnectorTokenSession {
        let (settings, id) = (trialSettings, descriptor.id)
        return ConnectorTokenSession(
            id: id, store: tokens, refresher: refresher, transport: transport, now: now,
            onConnect: { account throws(ConnectorTokenStoreError) in try settings.adopt(account: account, for: id) })
    }
}
