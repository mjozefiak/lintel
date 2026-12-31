import Foundation
import LintelKit

/// The tokens of one connection, as the Keychain holds them (spec `2026-12-09-post-meeting-actions`, "Tokens"). A
/// printed value shows only its type.
public struct StoredTokens: Sendable, Equatable, Redacted {
    public var access: String
    public var refresh: String?
    public var expiresAt: Date?
    public var scopes: [String]
    /// The address of the account, for the Connected apps row. Never a secret, but never logged either.
    public var account: String?

    public init(
        access: String, refresh: String? = nil, expiresAt: Date? = nil, scopes: [String] = [], account: String? = nil
    ) {
        self.access = access
        self.refresh = refresh
        self.expiresAt = expiresAt
        self.scopes = scopes
        self.account = account
    }
}

extension StoredTokens {
    /// Whether two states are the one connection at the same point of its life. `expiresAt` is a `Date` that went
    /// through Unix seconds in a `Double` (and often has a fraction), so it is compared to the millisecond, not bit by
    /// bit: `==` would call the item changed in about half the cases and a refresh would lose its new tokens.
    func isSameConnection(as other: StoredTokens) -> Bool {
        let sameExpiry: Bool
        switch (expiresAt, other.expiresAt) {
        case (nil, nil): sameExpiry = true
        case (let a?, let b?): sameExpiry = abs(a.timeIntervalSince(b)) < 0.001
        default: sameExpiry = false
        }
        return access == other.access && refresh == other.refresh && account == other.account
            && scopes == other.scopes && sameExpiry
    }
}

/// Why the store could not give or take tokens. Closed, and no case carries text.
public enum ConnectorTokenStoreError: Error, Sendable, Equatable {
    /// There is no item: the app was never connected, or the user disconnected it.
    case notFound
    /// The Keychain is locked for now (`errSecInteractionNotAllowed`). Nothing was changed, and it answers again after
    /// the unlock.
    case unavailable
    /// The user refused access or cancelled the prompt (`errSecAuthFailed`, `errSecUserCanceled`): their decision.
    /// Nothing was changed.
    case denied
    /// Any other Keychain status. Nothing was changed.
    case failed
    /// `replace` only: the read that checks the item first was refused (`denied`). Kept apart from a refused write so
    /// the session asks the Keychain no second time after a refusal.
    case deniedAtRead
    /// `replace` only: the read that checks the item first failed with another status (`failed`).
    case failedAtRead
    /// The item is JSON of a version this build does not know (a newer Lintel wrote it). Kept as it is.
    case unsupportedVersion
    /// The item is no JSON this build can read. Kept as it is.
    case unreadable
    /// The item is no longer the one a refresh started from (the user connected again or another account). Nothing
    /// was written.
    case changed
    /// `ConnectorTokenSession.connect` only: the tokens were not stored, and the account written down before them
    /// could not be taken back either. No target of another account is left with it (`TrialSettingsStore.adopt`).
    case accountLeft

    /// What a connector reports. Whatever the reason, a call that needs the Keychain ends `notConnected` (spec, "Tokens":
    /// the table of Keychain cases) and nothing is deleted; connecting again replaces the item. What the session does
    /// with the tokens it holds depends on the reason (`unavailable` keeps them, the others drop them).
    public var connectorError: ConnectorError { .notConnected }

    /// The user refused, or the Keychain failed with a status that is not a lock, on a read or a write.
    var isRefusal: Bool { self == .denied || self == .failed || isRefusalAtRead }

    /// The refusal came with the read of `replace`.
    var isRefusalAtRead: Bool { self == .deniedAtRead || self == .failedAtRead }
}

/// Keychain generic passwords through the `KeychainClient` port: service `com.lintelapp.connectors`, one account per
/// connector. The value is a versioned JSON.
///
/// The one rule of this type: **nothing is deleted except by `delete`**, which Disconnect calls, and which the session
/// calls once for a refresh token the server spent when the new one could not be written (technical, L0
/// 2026-12-19). A locked Keychain, a denied prompt, a newer version and a damaged value all leave the item as it is.
public struct ConnectorTokenStore: Sendable {
    public static let service = "com.lintelapp.connectors"
    /// The only version this build reads and writes.
    static let version = 1

    private let keychain: any KeychainClient

    public init(keychain: any KeychainClient) {
        self.keychain = keychain
    }

    public func load(_ id: ConnectorID) throws(ConnectorTokenStoreError) -> StoredTokens {
        let data: Data
        do {
            data = try keychain.readGenericPassword(service: Self.service, account: id.rawValue)
        } catch {
            throw Self.map(error)
        }
        return try Self.decode(data)
    }

    /// A new connection: replaces what the item holds (a connection that was never signed out), or adds it.
    public func save(_ tokens: StoredTokens, for id: ConnectorID) throws(ConnectorTokenStoreError) {
        let data = try Self.encode(tokens)
        do {
            try keychain.updateGenericPassword(data, service: Self.service, account: id.rawValue)
        } catch .itemNotFound {
            do {
                try keychain.addGenericPassword(data, service: Self.service, account: id.rawValue)
            } catch {
                throw Self.map(error)
            }
        } catch {
            throw Self.map(error)
        }
    }

    /// The tokens a refresh gives, on top of what was stored: a refresh token or scopes the server did not say stay,
    /// and so does the account.
    public static func merge(_ old: StoredTokens, with tokens: OAuthTokens) -> StoredTokens {
        StoredTokens(
            access: tokens.access, refresh: tokens.refresh ?? old.refresh, expiresAt: tokens.expiresAt,
            scopes: tokens.scopes ?? old.scopes, account: old.account)
    }

    /// Whether the item is still `old`: nothing is written. `changed` when it is another one.
    public func verify(_ id: ConnectorID, is old: StoredTokens) throws(ConnectorTokenStoreError) {
        guard try load(id).isSameConnection(as: old) else { throw .changed }
    }

    /// Writes `tokens` over `old` and over nothing else: when the item is not `old` any more (a newer connection, a
    /// newer account), nothing is written and the answer is `changed`. A missing item is `notFound`.
    public func replace(
        _ id: ConnectorID, expecting old: StoredTokens, with tokens: StoredTokens
    ) throws(ConnectorTokenStoreError) {
        // The whole state, not the account: signing in again as the same account is a newer connection too.
        do {
            try verify(id, is: old)
        } catch .denied {
            throw .deniedAtRead
        } catch .failed {
            throw .failedAtRead
        }
        let data = try Self.encode(tokens)
        do {
            try keychain.updateGenericPassword(data, service: Self.service, account: id.rawValue)
        } catch {
            throw Self.map(error)
        }
    }

    /// Disconnect. Nothing to delete is no failure.
    public func delete(_ id: ConnectorID) throws(ConnectorTokenStoreError) {
        do {
            try keychain.deleteGenericPassword(service: Self.service, account: id.rawValue)
        } catch .itemNotFound {
            return
        } catch {
            throw Self.map(error)
        }
    }

    // MARK: The value

    /// `update` writes only the fields below: a field a later build adds to `v:1` would be lost, so a new field needs
    /// `v:2`.
    struct Value: Codable, Redacted {
        var v: Int
        var refresh: String?
        var access: String
        var expiresAt: Double?
        var scopes: [String]
        var account: String?
    }

    private struct Versioned: Decodable { let v: Int }

    static func encode(_ tokens: StoredTokens) throws(ConnectorTokenStoreError) -> Data {
        let value = Value(
            v: version, refresh: tokens.refresh, access: tokens.access,
            expiresAt: tokens.expiresAt?.timeIntervalSince1970, scopes: tokens.scopes, account: tokens.account)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value) else { throw .unreadable }
        return data
    }

    static func decode(_ data: Data) throws(ConnectorTokenStoreError) -> StoredTokens {
        guard let header = try? JSONDecoder().decode(Versioned.self, from: data) else { throw .unreadable }
        guard header.v == version else { throw .unsupportedVersion }
        guard let value = try? JSONDecoder().decode(Value.self, from: data), !value.access.isEmpty else {
            throw .unreadable
        }
        return StoredTokens(
            access: value.access, refresh: value.refresh,
            expiresAt: value.expiresAt.map { Date(timeIntervalSince1970: $0) }, scopes: value.scopes,
            account: value.account)
    }

    static func map(_ error: KeychainError) -> ConnectorTokenStoreError {
        switch error {
        case .itemNotFound: .notFound
        case .interactionNotAllowed: .unavailable
        case .accessDenied: .denied
        case .unexpected: .failed
        }
    }
}
