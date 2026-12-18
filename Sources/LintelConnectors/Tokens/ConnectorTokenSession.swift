import Foundation
import LintelKit

/// Gives an access token for a new one. The only I/O of a refresh, so a test can script it.
public protocol TokenRefresher: Sendable {
    /// - Throws: `.signInExpired` when the server refuses the refresh token for good, anything else (`offline`,
    ///   `timeout`, `serverError`) when it could not be asked: that is no reason to sign the user out.
    func refresh(_ refreshToken: String) async throws(ConnectorError) -> OAuthTokens
}

/// `grant_type=refresh_token` at the profile's token endpoint (RFC 6749, 6).
public struct OAuthTokenRefresher: TokenRefresher {
    private let profile: OAuthProfile
    private let secret: OAuthClientSecret?
    private let transport: any ConnectorTransport
    private let now: @Sendable () -> Date

    public init(
        profile: OAuthProfile, secret: OAuthClientSecret? = nil, transport: any ConnectorTransport,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.profile = profile
        self.secret = secret
        self.transport = transport
        self.now = now
    }

    public func refresh(_ refreshToken: String) async throws(ConnectorError) -> OAuthTokens {
        var fields: [FormEncoding.Field] = [
            ("grant_type", "refresh_token"), ("refresh_token", refreshToken), ("client_id", profile.clientID),
        ]
        if let secret { fields.append(("client_secret", secret.value)) }
        let taken = Set(fields.map(\.name)).union(["scope"])
        guard taken.isDisjoint(with: profile.tokenParameters.keys) else { throw .unsupported }
        fields += profile.tokenParameters.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        let response = try await transport.send(
            ConnectorRequest(
                method: "POST", url: profile.tokenEndpoint,
                headers: ["Content-Type": "application/x-www-form-urlencoded", "Accept": "application/json"],
                body: Data(FormEncoding.encode(fields).utf8), effect: .read))
        switch response.status {
        case 200: break
        case 400, 401: throw .signInExpired
        case 429: throw .rateLimited
        case 500...: throw .serverError(httpStatus: response.status)
        default: throw .rejected(httpStatus: response.status)
        }
        guard let tokens = OAuthPKCEClient.tokens(in: response.body, now: now()) else { throw .schemaChanged }
        return tokens
    }
}

/// The tokens of one connection in use: the access token is held in memory, refreshed when it is expired or a call
/// gets a 401, and a rotated refresh token is written to the Keychain before it is used.
///
/// **One refresh per call.** A 401 gives one refresh and one more try; a second 401 is `signInExpired`, never a third
/// try. Calls that fail at the same moment share one refresh.
public actor ConnectorTokenSession {
    private let id: ConnectorID
    private let store: ConnectorTokenStore
    private let refresher: any TokenRefresher
    private let transport: any ConnectorTransport
    private let now: @Sendable () -> Date
    private var cached: StoredTokens?
    private var running: (failed: String, task: Task<Result<StoredTokens, ConnectorError>, Never>)?

    public init(
        id: ConnectorID, store: ConnectorTokenStore, refresher: any TokenRefresher, transport: any ConnectorTransport,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.id = id
        self.store = store
        self.refresher = refresher
        self.transport = transport
        self.now = now
    }

    /// Sends what `build` makes from the access token.
    public func send(
        _ build: @Sendable (_ accessToken: String) -> ConnectorRequest
    ) async throws(ConnectorError) -> ConnectorResponse {
        var tokens = try current()
        var refreshed = false
        if let expiresAt = tokens.expiresAt, expiresAt <= now() {
            tokens = try await refresh(replacing: tokens.access)
            refreshed = true
        }
        let first = try await transport.send(build(tokens.access))
        guard first.status == 401 else { return first }
        // A token that was refreshed a moment ago is no reason to refresh again.
        guard !refreshed else { throw .signInExpired }
        tokens = try await refresh(replacing: tokens.access)
        let second = try await transport.send(build(tokens.access))
        guard second.status != 401 else { throw .signInExpired }
        return second
    }

    /// Forgets what is held in memory (after Disconnect).
    public func forget() { cached = nil }

    private func current() throws(ConnectorError) -> StoredTokens {
        if let cached { return cached }
        do {
            let loaded = try store.load(id)
            cached = loaded
            return loaded
        } catch {
            throw error.connectorError
        }
    }

    /// `failed` is the access token that did not work. Calls that fail with the same token share one refresh: a
    /// rotating server would refuse the second use of the same refresh token.
    private func refresh(replacing failed: String) async throws(ConnectorError) -> StoredTokens {
        let held = try current()
        if held.access != failed { return held }
        if let running, running.failed == failed { return try await running.task.value.get() }
        let task = Task<Result<StoredTokens, ConnectorError>, Never> {
            let outcome: Result<StoredTokens, ConnectorError>
            do throws(ConnectorError) { outcome = .success(try await self.performRefresh(of: held)) } catch {
                outcome = .failure(error)
            }
            return outcome
        }
        running = (failed, task)
        let outcome = await task.value
        // A newer refresh may have started while this one was waiting to be read.
        if let running, running.failed == failed { self.running = nil }
        return try outcome.get()
    }

    private func performRefresh(of held: StoredTokens) async throws(ConnectorError) -> StoredTokens {
        guard let refreshToken = held.refresh else { throw .signInExpired }
        let tokens = try await refresher.refresh(refreshToken)
        do {
            let written = try store.update(id, with: tokens)
            cached = written
            return written
        } catch {
            // The new refresh token could not be kept, so the connection cannot go on safely.
            throw error.connectorError
        }
    }
}
