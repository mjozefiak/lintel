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
        let taken = Set(fields.map(\.name)).union(["scope", "client_secret"])
        guard taken.isDisjoint(with: profile.tokenParameters.keys) else { throw .unsupported }
        fields += profile.tokenParameters.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        let response = try await transport.send(
            ConnectorRequest(
                method: "POST", url: profile.tokenEndpoint,
                headers: ["Content-Type": "application/x-www-form-urlencoded", "Accept": "application/json"],
                body: Data(FormEncoding.encode(fields).utf8), effect: .read,
                exemption: .tokenGrant(endpoint: profile.tokenEndpoint)))
        switch response.status {
        case 200: break
        case 400, 401:
            // The app's own registration is wrong: signing in again would not help.
            throw Self.error(in: response.body) == "invalid_client"
                ? .rejected(httpStatus: response.status) : .signInExpired
        case 429: throw .rateLimited
        case 500...: throw .serverError(httpStatus: response.status)
        default: throw .rejected(httpStatus: response.status)
        }
        guard let tokens = OAuthPKCEClient.tokens(in: response.body, now: now()) else { throw .schemaChanged }
        return tokens
    }

    private struct ErrorAnswer: Decodable { let error: String? }

    private static func error(in body: Data) -> String? {
        (try? JSONDecoder().decode(ErrorAnswer.self, from: body))?.error
    }
}

/// A refresh in progress. Redacted because it names the access token that failed.
private struct RunningRefresh: Redacted {
    let failed: String
    let task: Task<Result<StoredTokens, ConnectorError>, Never>
}

/// The tokens of one connection in use: the access token is held in memory, refreshed when it is expired or a call
/// gets a 401, and a rotated refresh token is written to the Keychain before it is used.
///
/// **One refresh per call.** A 401 gives one refresh and one retry; a second 401 is `signInExpired`, never a third
/// try. Calls that fail with the same token share one refresh.
///
/// **One session per connector.** `ConnectorTokenStore.replace` reads the item and writes it in two Keychain calls, which
/// is not atomic: this actor serializes the calls of one session, not of two. Whoever builds sessions (the connector
/// hub, step 3.3) keeps one for each connector.
///
/// **A new connection goes through `connect`**, and Disconnect through `disconnect`: both replace what is held, and the
/// answer of a refresh in progress is dropped when it comes (the refresh is not cancelled), so a refresh that started
/// for the old connection never writes over the new one (and
/// `ConnectorTokenStore.replace` refuses to write over an item it did not start from, whoever changed it).
public actor ConnectorTokenSession {
    private let id: ConnectorID
    private let store: ConnectorTokenStore
    private let refresher: any TokenRefresher
    private let transport: any ConnectorTransport
    private let now: @Sendable () -> Date
    /// Told the account of a new connection before it is stored; a throw keeps the connection out. What it gives back
    /// puts things as they were, and is run when the tokens are then not stored.
    private let onConnect: (@Sendable (String?) throws(ConnectorTokenStoreError) -> TrialSettingsRestore)?
    private var cached: StoredTokens?
    /// What the Keychain held when `cached` was made, while `cached` is not written yet (the write failed).
    private var unsaved: StoredTokens?
    private var running: RunningRefresh?
    /// Counts the connections: a refresh of an older one is dropped.
    private var generation = 0
    /// Set when the refresh token held was spent and the connection cannot go on: the user signs in again. Until
    /// then every call ends with this error and the spent refresh token is never sent to the server again.
    private var signInRequired: ConnectorError?

    public init(
        id: ConnectorID, store: ConnectorTokenStore, refresher: any TokenRefresher, transport: any ConnectorTransport,
        now: @escaping @Sendable () -> Date = { Date() },
        onConnect: (@Sendable (String?) throws(ConnectorTokenStoreError) -> TrialSettingsRestore)? = nil
    ) {
        self.id = id
        self.store = store
        self.refresher = refresher
        self.transport = transport
        self.now = now
        self.onConnect = onConnect
    }

    /// A new connection (after a sign-in): stores the tokens and uses them from the next call on. When they cannot be
    /// stored, what `onConnect` changed is put back, and what was connected before stays as it was.
    ///
    /// - Throws: why the tokens were not stored, or `accountLeft` when what was changed could not be put back either.
    public func connect(_ tokens: StoredTokens) throws(ConnectorTokenStoreError) {
        let restore = try onConnect?(tokens.account)
        do throws(ConnectorTokenStoreError) {
            try store.save(tokens, for: id)
        } catch {
            do {
                try restore?()
            } catch {
                throw .accountLeft
            }
            throw error
        }
        startOver()
        cached = tokens
    }

    /// Disconnect: deletes the item. Nothing is forgotten when the delete fails.
    public func disconnect() throws(ConnectorTokenStoreError) {
        try store.delete(id)
        startOver()
    }

    /// The keys Disconnect gives back to the server, with `stored` as the caller just read it from the Keychain (`nil`:
    /// it could not be read): what is held when there is nothing else, or when it is a rotation of `stored` that the
    /// Keychain did not take yet; else `stored`. Asks neither the Keychain nor the server.
    func newest(of stored: StoredTokens?) -> StoredTokens? {
        guard let stored else { return cached }
        if let unsaved, stored.isSameConnection(as: unsaved) { return cached }
        return stored
    }

    /// Whether the connection needs the user to sign in again (a spent refresh token that could not be kept, or one the
    /// server refused). Cleared by `connect` and `disconnect`; the connector card shows it.
    public var needsSignIn: Bool { signInRequired != nil }

    private func startOver() {
        signInRequired = nil
        generation += 1
        // A refresh in progress is not cancelled: its answer is dropped when it comes (the generation, and `replace`).
        running = nil
        cached = nil
        unsaved = nil
    }

    /// Sends what `build` makes from the access token.
    public func send(
        _ build: @Sendable (_ accessToken: String) -> ConnectorRequest
    ) async throws(ConnectorError) -> ConnectorResponse {
        try await send(startingWith: try current(), build)
    }

    /// Sends only when the connection is still `account`, the one the user saw: otherwise nothing is sent and the call
    /// ends `notConnected`. Every write goes through here, Undo included.
    ///
    /// - Parameter check: for a write that rests on something read just before it. Asked right before the request
    ///   leaves, and again before it leaves again after a 401; a throw keeps it from being sent. The request leaves only
    ///   with the token that was held for the whole question: when another one is held after it (a refresh of this call
    ///   or of another one), it is asked once more, and when that changed again nothing is sent (`timeout`).
    public func send(
        as account: String,
        _ build: @Sendable (_ accessToken: String) -> ConnectorRequest,
        checking check: (@Sendable () async throws(ConnectorError) -> Void)? = nil
    ) async throws(ConnectorError) -> ConnectorResponse {
        // No await between the check and the start of the call, so no new connection comes between them.
        let tokens = try current()
        guard !account.isEmpty, tokens.account == account else { throw .notConnected }
        return try await send(startingWith: tokens, build, checking: check)
    }

    /// The account of the connection; `nil` without one, or with one that has no name.
    public func account() throws(ConnectorError) -> String? {
        try current().account
    }

    private func send(
        startingWith held: StoredTokens,
        _ build: @Sendable (_ accessToken: String) -> ConnectorRequest,
        checking check: (@Sendable () async throws(ConnectorError) -> Void)? = nil
    ) async throws(ConnectorError) -> ConnectorResponse {
        var tokens = held
        // A call belongs to the account it started with (a mail goes out from the account the card shows): when the
        // user connects another one meanwhile, the call ends instead of going on with the other account's token.
        let account = tokens.account
        let connection = generation
        var refreshed = false
        if let expiresAt = tokens.expiresAt, expiresAt <= now() {
            tokens = try await refresh(replacing: tokens.access)
            guard isTheCallsConnection(tokens, account: account, generation: connection) else { throw .notConnected }
            refreshed = true
        }
        let asked = try await ask(check, with: tokens, account: account, generation: connection)
        tokens = asked.tokens
        refreshed = refreshed || asked.refreshed
        let first = try await transport.send(build(tokens.access))
        guard first.status == 401 else { return first }
        // A token that was refreshed a moment ago is no reason to refresh again.
        guard !refreshed else { throw .signInExpired }
        tokens = try await refresh(replacing: tokens.access)
        guard isTheCallsConnection(tokens, account: account, generation: connection) else { throw .notConnected }
        tokens = try await ask(check, with: tokens, account: account, generation: connection).tokens
        let second = try await transport.send(build(tokens.access))
        guard second.status != 401 else { throw .signInExpired }
        return second
    }

    /// The tokens to send with once `check` let the request through, and whether they were refreshed for it: `tokens`
    /// without a check, and otherwise the ones the whole question was asked with. No suspension lies between the last
    /// comparison and the send.
    private func ask(
        _ check: (@Sendable () async throws(ConnectorError) -> Void)?, with tokens: StoredTokens, account: String?,
        generation started: Int
    ) async throws(ConnectorError) -> (tokens: StoredTokens, refreshed: Bool) {
        guard let check else { return (tokens, false) }
        var asked = tokens
        var refreshed = false
        // Once, and once more for a token that changed under it: never a loop.
        for _ in 0..<2 {
            try await check()
            var held = try current()
            guard isTheCallsConnection(held, account: account, generation: started) else { throw .notConnected }
            if let expiresAt = held.expiresAt, expiresAt <= now() {
                held = try await refresh(replacing: held.access)
                guard isTheCallsConnection(held, account: account, generation: started) else { throw .notConnected }
                refreshed = true
            }
            if held.access == asked.access { return (held, refreshed) }
            asked = held
        }
        throw .timeout
    }

    /// Whether tokens belong to the connection a call started on. When the connection was replaced meanwhile (a new
    /// sign-in, a disconnect, an item changed behind the session's back), only a known and equal account is the same
    /// one: with no address to compare, a changed connection is a different one.
    private func isTheCallsConnection(_ tokens: StoredTokens, account: String?, generation started: Int) -> Bool {
        started == generation || (account != nil && tokens.account == account)
    }

    private func current() throws(ConnectorError) -> StoredTokens {
        if let signInRequired { throw signInRequired }
        flushUnsaved()
        if let signInRequired { throw signInRequired }
        if let cached { return cached }
        do {
            let loaded = try store.load(id)
            cached = loaded
            return loaded
        } catch {
            throw error.connectorError
        }
    }

    /// Writes tokens a refresh could not keep. Tried again at every call, until the Keychain answers.
    private func flushUnsaved() {
        guard let baseline = unsaved, let cached else { return }
        do {
            try store.replace(id, expecting: baseline, with: cached)
            unsaved = nil
        } catch .unavailable {
            return
        } catch {
            // Not the item this refresh started from, or the user refused, or the Keychain failed: what is held is no
            // longer ours to use. But while a refresh runs on a refresh token the server kept so far, its answer may spend
            // that token: the refresh writes what waits here itself, and gives up itself when it cannot.
            if running != nil, error.isRefusal, cached.refresh == baseline.refresh { return }
            giveUp(error, atRead: error.isRefusalAtRead, stored: baseline, newest: cached)
            drop()
        }
    }

    /// The server rotated the refresh token and the new one cannot be written. The one in the Keychain is spent, and a
    /// server may take its second use for theft and revoke everything: it is never sent again. The connection needs a
    /// new sign-in; the spent item is deleted if the Keychain lets us, tried once.
    /// Nothing is spent when the server kept the refresh token: the item stays, and the next call starts from it.
    /// After a refused read the Keychain is not asked again (no second prompt, no delete): the mark stays in memory.
    private func giveUp(
        _ error: ConnectorTokenStoreError, atRead: Bool, stored baseline: StoredTokens, newest: StoredTokens
    ) {
        guard error.isRefusal, newest.refresh != baseline.refresh else { return }
        signInRequired = .notConnected
        guard !atRead else { return }
        do {
            try store.verify(id, is: baseline)
            try store.delete(id)
        } catch {
            return
        }
    }

    /// Forgets the tokens held, and ends the calls that started on them. For a connection that is gone or replaced,
    /// and for the user's refusal of the Keychain; never for a Keychain that is only locked.
    private func drop() {
        cached = nil
        unsaved = nil
        generation += 1
    }

    /// `failed` is the access token that did not work. Calls that fail with the same token share one refresh: a
    /// rotating server would refuse the second use of the same refresh token.
    private func refresh(replacing failed: String) async throws(ConnectorError) -> StoredTokens {
        let held = try current()
        if held.access != failed { return held }
        let started = generation
        if let running, running.failed == failed {
            let outcome = await running.task.value
            return try settled(outcome, startedOn: started)
        }
        // A caller that is already gone starts nothing; a refresh that runs goes on for the others.
        guard !Task.isCancelled else { throw .timeout }
        let task = Task<Result<StoredTokens, ConnectorError>, Never> {
            let outcome: Result<StoredTokens, ConnectorError>
            do throws(ConnectorError) {
                outcome = .success(try await self.performRefresh(of: held, startedOn: started))
            } catch {
                outcome = .failure(error)
            }
            return outcome
        }
        running = RunningRefresh(failed: failed, task: task)
        let outcome = await task.value
        // Not a newer refresh, which may have started while this one was waiting to be read.
        if let running, running.failed == failed, running.task == task { self.running = nil }
        return try settled(outcome, startedOn: started)
    }

    /// What a refresh gave, or failed with, counts only while its connection is still the one in use.
    private func settled(
        _ outcome: Result<StoredTokens, ConnectorError>, startedOn started: Int
    ) throws(ConnectorError) -> StoredTokens {
        // The Keychain was refused or the item is gone: it is not asked a second time for the same call.
        if case .failure(.notConnected) = outcome { throw .notConnected }
        guard started == generation else { return try current() }
        return try outcome.get()
    }

    private func performRefresh(
        of held: StoredTokens, startedOn started: Int
    ) async throws(ConnectorError) -> StoredTokens {
        // The connection was replaced before this task ran: the old refresh token is not used any more.
        guard started == generation else { return try current() }
        guard let refreshToken = held.refresh else { throw .signInExpired }
        // No refresh while the Keychain cannot be read: the new refresh token could not be written, and the old one is
        // spent at the server, so the connection would be lost for good. What is held goes on until it expires.
        do {
            try store.verify(id, is: unsaved ?? held)
        } catch .unavailable {
            throw .notConnected
        } catch .changed {
            drop()
            return try current()
        } catch {
            // An earlier rotation still waits in memory: the one in the Keychain is spent.
            if let unsaved { giveUp(error, atRead: true, stored: unsaved, newest: held) }
            drop()
            throw .notConnected
        }
        let tokens: OAuthTokens
        do {
            tokens = try await refresher.refresh(refreshToken)
        } catch {
            // The server refused this refresh token: it is not sent again (one rejection, no repeats).
            if error == .signInExpired, started == generation { signInRequired = .signInExpired }
            throw error
        }
        // The user connected again, or disconnected, while the server was asked: these tokens belong to the old one.
        guard started == generation else { return try current() }
        let merged = ConnectorTokenStore.merge(held, with: tokens)
        // Read again after the wait: another call may have written an earlier rotation meanwhile.
        let baseline = unsaved ?? held
        do {
            try store.replace(id, expecting: baseline, with: merged)
        } catch .unavailable {
            // The new refresh token must not be lost: it is used from memory and written when the Keychain answers.
            cached = merged
            unsaved = baseline
            return merged
        } catch .changed {
            // Someone else replaced the item: another connection, for the calls that started on this one.
            drop()
            return try current()
        } catch {
            // The item is gone, the user refused, or the Keychain failed: nothing held belongs to a connection now.
            giveUp(error, atRead: error.isRefusalAtRead, stored: baseline, newest: merged)
            drop()
            throw error.connectorError
        }
        cached = merged
        unsaved = nil
        return merged
    }
}
