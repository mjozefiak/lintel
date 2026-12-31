import AppKit
import Foundation
import Synchronization

/// A client secret some vendors give a desktop app. It comes from outside: none is in this repository, and whether
/// Lintel uses one at all is the owner's decision (`docs/connector-sign-in.md`).
public struct OAuthClientSecret: Sendable, Redacted {
    let value: String

    /// `nil` for an empty text, so a missing setting is no secret.
    public init?(_ value: String) {
        if value.isEmpty { return nil }
        self.value = value
    }
}

/// How one app signs its users in (authorization code flow with PKCE, RFC 6749 and RFC 8252).
public struct OAuthProfile: Sendable, Redacted {
    /// Which address of this Mac the app accepts for the way back.
    public enum Redirect: Sendable {
        /// `http://127.0.0.1:<port>/callback`
        case address
        /// `http://localhost:<port>/callback`
        case localhost
    }

    /// The page the browser opens, and the only hosts it may be on. Lintel itself never calls it.
    public var authorizationEndpoint: URL
    public var authorizationHosts: HostAllowlist
    /// Its host must be in the allowlist of the connector's transport.
    public var tokenEndpoint: URL
    /// Where Disconnect gives the grant back; `nil` when the app has no such address.
    public var revocationEndpoint: URL?
    /// Public: a desktop app cannot hide it.
    public var clientID: String
    public var scopes: [String]
    /// What stands between two scopes on the sign-in page: a space (RFC 6749), a comma for Linear.
    public var scopeSeparator: String
    public var redirect: Redirect
    /// The port of the redirect for an app that accepts only the address it has on record; `nil` for a port of the
    /// system's choice at each sign-in. A port another program holds ends the sign-in (`portInUse`).
    public var redirectPort: UInt16?
    /// Sent with the sign-in page (`access_type`, `prompt`, `resource`). A name the flow sets itself is refused.
    public var authorizationParameters: [String: String]
    /// Sent with the code (`resource`). A name the flow sets itself is refused.
    public var tokenParameters: [String: String]
    /// The authorization server's `issuer` from its checked metadata (RFC 9207). An answer that names another one is
    /// refused; without an `issuer` here nothing is compared.
    public var issuer: String?
    /// Whether the server promises to name itself, so an answer without `iss` is refused too. Needs an `issuer`.
    public var requiresIssuer: Bool

    public init(
        authorizationEndpoint: URL, authorizationHosts: HostAllowlist, tokenEndpoint: URL, clientID: String,
        scopes: [String], redirect: Redirect = .address, authorizationParameters: [String: String] = [:],
        tokenParameters: [String: String] = [:], issuer: String? = nil, requiresIssuer: Bool = false,
        scopeSeparator: String = " ", redirectPort: UInt16? = nil, revocationEndpoint: URL? = nil
    ) {
        self.authorizationEndpoint = authorizationEndpoint
        self.authorizationHosts = authorizationHosts
        self.tokenEndpoint = tokenEndpoint
        self.revocationEndpoint = revocationEndpoint
        self.clientID = clientID
        self.scopes = scopes
        self.scopeSeparator = scopeSeparator
        self.redirectPort = redirectPort
        self.redirect = redirect
        self.authorizationParameters = authorizationParameters
        self.tokenParameters = tokenParameters
        self.issuer = issuer
        self.requiresIssuer = requiresIssuer
    }
}

/// What a sign-in gave.
public struct OAuthTokens: Sendable, Equatable, Redacted {
    public var access: String
    public var refresh: String?
    public var expiresAt: Date?
    /// What was granted, which can be less than asked for; `nil` when the server does not say.
    public var scopes: [String]?
}

/// Opens the sign-in page in the user's browser. `false` when nothing was opened. Its task is cancelled when the
/// sign-in ends first.
public typealias BrowserOpener = @Sendable (URL) async -> Bool

/// The default browser of this Mac. The only file that opens a web page; only `ConnectorNetwork` hands it on
/// (`SourceScanTests`).
let systemBrowser = browser { NSWorkspace.shared.open($0) }

/// The main actor may be busy for a while, so the cancellation is checked there, right before the page opens.
func browser(opening open: @escaping @MainActor @Sendable (URL) -> Bool) -> BrowserOpener {
    { url in await MainActor.run { !Task.isCancelled && url.scheme == "https" && open(url) } }
}

/// The page of one sign-in that waits, so the user can open it again: the same page, with the same `state` and proof
/// key. It opens nothing before the page is there, and nothing once the browser came back or the sign-in ended or was
/// cancelled. Opening it again starts nothing and gives no more time.
public final class SignInPage: Sendable, Redacted {
    private struct State {
        var open: (@Sendable () async -> Void)?
        var openings: [Task<Void, Never>] = []
    }

    private let state = Mutex(State())

    public init() {}

    public func reopen() async {
        let opening = state.withLock { state -> Task<Void, Never>? in
            guard let open = state.open else { return nil }
            let task = Task { if !Task.isCancelled { await open() } }
            state.openings.append(task)
            return task
        }
        await opening?.value
    }

    func offer(_ open: @escaping @Sendable () async -> Void) {
        state.withLock { $0.open = open }
    }

    /// Also cancels an opening that has not reached the browser yet.
    func withdraw() {
        let openings = state.withLock { state in
            defer { state = State() }
            return state.openings
        }
        for opening in openings { opening.cancel() }
    }
}

/// Signs the user in to one app in their own browser and trades the code for tokens. Nothing of it is logged, and an
/// error never carries what the server or the browser said.
public struct OAuthPKCEClient: Sendable {
    static let signInLimit = Duration.seconds(5 * 60)

    private let transport: any ConnectorTransport
    private let openBrowser: BrowserOpener
    private let random: RandomBytes
    private let sleep: @Sendable (Duration) async throws -> Void
    private let now: @Sendable () -> Date
    /// How the task that opens the browser starts; a test decides the order with it.
    var startTask: @Sendable (@escaping @Sendable () async -> Void) -> Task<Void, Never> = { Task(operation: $0) }

    public init(
        transport: any ConnectorTransport, openBrowser: @escaping BrowserOpener,
        random: @escaping RandomBytes = systemRandomBytes,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.transport = transport
        self.openBrowser = openBrowser
        self.random = random
        self.sleep = sleep
        self.now = now
    }

    /// - Parameter secret: only for an app whose token endpoint refuses a desktop client without one.
    /// - Parameter again: filled with the sign-in page while the browser is waited for.
    /// - Parameter giveBack: for an app whose unused keys are revoked. With it a cancellation does not stop the trade
    ///   of the code, so keys the app already issued still arrive; a cancelled sign-in hands them here instead of
    ///   returning them.
    /// - Throws: `.notConnected` when the user declined, and whenever the task was cancelled; `.timeout` when nobody
    ///   came back within five minutes or the app did not answer; `.rejected` for an answer that is not to this
    ///   sign-in; `.unsupported` for a profile that contradicts itself and when no port or browser opens.
    public func signIn(
        _ profile: OAuthProfile, secret: OAuthClientSecret? = nil, again: SignInPage? = nil,
        giveBack: (@Sendable (OAuthTokens) -> Void)? = nil
    ) async throws(ConnectorError) -> OAuthTokens {
        let tokens: OAuthTokens
        do {
            tokens = try await run(profile, secret, again, finishesTheTrade: giveBack != nil)
        } catch {
            throw Task.isCancelled ? .notConnected : error
        }
        guard !Task.isCancelled else {
            giveBack?(tokens)
            throw .notConnected
        }
        return tokens
    }

    // MARK: The steps

    private func run(
        _ profile: OAuthProfile, _ secret: OAuthClientSecret?, _ again: SignInPage?, finishesTheTrade: Bool
    ) async throws(ConnectorError) -> OAuthTokens {
        guard profile.issuer.map({ !$0.isEmpty }) ?? !profile.requiresIssuer else { throw .unsupported }
        guard let pkce = PKCE(random: random), case let state = Data(random(32)).base64URL, state.utf8.count == 43
        else { throw .unsupported }
        let listener = try await LoopbackRedirectListener.start(
            host: profile.loopbackHost, port: profile.redirectPort)
        defer { listener.close() }

        let page = try signInPage(profile, pkce: pkce, state: state, redirect: listener.redirect)
        // Next to the wait, not before it: the limit and a cancellation also end a sign-in whose browser never opens.
        // The task waits until a cancellation of the sign-in can reach it, so nothing opens after one that came early.
        let (reachable, reach) = AsyncStream<Never>.makeStream()
        let opening = startTask { [openBrowser] in
            for await _ in reachable {}
            if !Task.isCancelled, await !openBrowser(page) { listener.giveUp() }
        }
        defer { opening.cancel() }
        again?.offer { [openBrowser] in
            // The browser may have been back a moment ago.
            if listener.isOpen { _ = await openBrowser(page) }
        }
        defer { again?.withdraw() }
        let end = await withTaskCancellationHandler {
            reach.finish()
            return await listener.wait(within: Self.signInLimit, sleep: sleep)
        } onCancel: {
            opening.cancel()
            again?.withdraw()
        }
        again?.withdraw()
        let code: String
        switch end {
        case .arrived(let query): code = try Self.code(in: query, state: state, profile: profile)
        case .noBrowser: throw .unsupported
        case .timedOut: throw .timeout
        case .ended: throw .notConnected
        }
        return try await exchange(
            code, profile, secret, pkce: pkce, redirect: listener.redirect, finishes: finishesTheTrade)
    }

    /// Not private: a test reads the whole address it sends, without listening on an app's fixed port.
    func signInPage(
        _ profile: OAuthProfile, pkce: PKCE, state: String, redirect: LoopbackRedirect
    ) throws(ConnectorError) -> URL {
        var fields: [FormEncoding.Field] = [
            ("response_type", "code"), ("client_id", profile.clientID), ("redirect_uri", redirect.uri),
            ("state", state), ("code_challenge", pkce.challenge), ("code_challenge_method", "S256"),
        ]
        if !profile.scopes.isEmpty {
            fields.append(("scope", profile.scopes.joined(separator: profile.scopeSeparator)))
        }
        try Self.add(profile.authorizationParameters, to: &fields)
        guard profile.authorizationHosts.allows(profile.authorizationEndpoint),
            var parts = URLComponents(url: profile.authorizationEndpoint, resolvingAgainstBaseURL: true),
            parts.percentEncodedQuery == nil, parts.fragment == nil
        else { throw .rejected(httpStatus: nil) }
        parts.percentEncodedQuery = FormEncoding.encode(fields)
        guard let url = parts.url else { throw .rejected(httpStatus: nil) }
        return url
    }

    /// The code of an answer that is to this sign-in. `state` and the issuer come first: until they match, nothing
    /// else in the answer means anything.
    private static func code(
        in query: [String: String]?, state: String, profile: OAuthProfile
    ) throws(ConnectorError) -> String {
        guard let query, let returned = query["state"], returned.equalsInConstantTime(state) else {
            throw .rejected(httpStatus: nil)
        }
        if let issuer = query["iss"] {
            if let expected = profile.issuer, !issuer.utf8.elementsEqual(expected.utf8) {
                throw .rejected(httpStatus: nil)
            }
        } else if profile.requiresIssuer {
            throw .rejected(httpStatus: nil)
        }
        if let error = query["error"] {
            throw error == "access_denied" ? .notConnected : .rejected(httpStatus: nil)
        }
        guard let code = query["code"], !code.isEmpty else { throw .rejected(httpStatus: nil) }
        return code
    }

    private func exchange(
        _ code: String, _ profile: OAuthProfile, _ secret: OAuthClientSecret?, pkce: PKCE, redirect: LoopbackRedirect,
        finishes: Bool
    ) async throws(ConnectorError) -> OAuthTokens {
        var fields: [FormEncoding.Field] = [
            ("grant_type", "authorization_code"), ("code", code), ("redirect_uri", redirect.uri),
            ("client_id", profile.clientID), ("code_verifier", pkce.verifier),
        ]
        if let secret { fields.append(("client_secret", secret.value)) }
        try Self.add(profile.tokenParameters, to: &fields)
        // The browser may have been back before the cancellation.
        guard !Task.isCancelled else { throw .notConnected }
        // After a lost answer the user signs in again, so it is no `write`. Keys the app may have issued for it never
        // arrived, so nobody can revoke them.
        let request = ConnectorRequest(
            method: "POST", url: profile.tokenEndpoint,
            headers: ["Content-Type": "application/x-www-form-urlencoded", "Accept": "application/json"],
            body: Data(FormEncoding.encode(fields).utf8), effect: .read,
            exemption: .tokenGrant(endpoint: profile.tokenEndpoint))
        let response = finishes ? try await sendToTheEnd(request) : try await transport.send(request)
        switch response.status {
        case 200: break
        case 429: throw .rateLimited
        case 500...: throw .serverError(httpStatus: response.status)
        default: throw .rejected(httpStatus: response.status)
        }
        guard let tokens = Self.tokens(in: response.body, now: now()) else {
            throw .serverError(httpStatus: response.status)
        }
        return tokens
    }

    /// Sends in a task of its own, which a cancellation of the sign-in does not reach: the answer is waited for, at
    /// most for the request's time limit.
    private func sendToTheEnd(_ request: ConnectorRequest) async throws(ConnectorError) -> ConnectorResponse {
        let trade = Task { [transport] () async -> Result<ConnectorResponse, ConnectorError> in
            do throws(ConnectorError) {
                return .success(try await transport.send(request))
            } catch {
                return .failure(error)
            }
        }
        return try await trade.value.get()
    }

    /// Adds in the order of the names, and refuses one the flow has set: a profile cannot replace the redirect, the
    /// proof key or the state. It also refuses the names of secrets, which would show in the browser's address.
    private static func add(
        _ parameters: [String: String], to fields: inout [FormEncoding.Field]
    ) throws(ConnectorError) {
        let taken = Set(fields.map(\.name)).union([
            "scope", "code", "client_secret", "code_verifier", "access_token", "refresh_token",
        ])
        guard taken.isDisjoint(with: parameters.keys) else { throw .unsupported }
        fields += parameters.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    /// A space-separated text (RFC 6749), or a list, which Linear's answers have had.
    private struct Scopes: Decodable {
        let names: [String]

        init(from decoder: any Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let list = try? value.decode([String].self) {
                names = list
            } else {
                names = try value.decode(String.self).split(separator: " ").map(String.init)
            }
        }
    }

    private struct TokenAnswer: Decodable, Redacted {
        let accessToken: String
        let tokenType: String
        let refreshToken: String?
        /// Whole seconds (RFC 6749, appendix A.14).
        let expiresIn: Int?
        let scope: Scopes?

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case tokenType = "token_type"
            case refreshToken = "refresh_token"
            case expiresIn = "expires_in"
            case scope
        }
    }

    /// `nil` for anything but a bearer token that can go into a header as it is.
    static func tokens(in body: Data, now: Date) -> OAuthTokens? {
        guard let answer = try? JSONDecoder().decode(TokenAnswer.self, from: body),
            answer.tokenType.lowercased() == "bearer", isToken(answer.accessToken),
            answer.refreshToken.map(isToken) ?? true, answer.expiresIn ?? 0 >= 0
        else { return nil }
        return OAuthTokens(
            access: answer.accessToken, refresh: answer.refreshToken,
            expiresAt: answer.expiresIn.map { now.addingTimeInterval(TimeInterval($0)) },
            scopes: answer.scope?.names)
    }

    private static func isToken(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.allSatisfy { (0x21...0x7E).contains($0) }
    }
}

extension OAuthProfile {
    /// The name the listener and the redirect address carry.
    var loopbackHost: LoopbackRedirect.Host { redirect == .localhost ? .localhost : .address }
}
