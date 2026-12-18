import Foundation
import LintelKit
import Synchronization
import Testing

@testable import LintelConnectors

private final class ScriptedTransport: ConnectorTransport {
    let statuses: Mutex<[Int]>
    let seen = Mutex<[String]>([])

    init(_ statuses: [Int]) { self.statuses = Mutex(statuses) }

    func send(_ request: ConnectorRequest) async throws(ConnectorError) -> ConnectorResponse {
        seen.withLock { $0.append(request.headers["Authorization"] ?? "") }
        let status = statuses.withLock { $0.isEmpty ? 200 : $0.removeFirst() }
        return ConnectorResponse(status: status)
    }
}

private final class ScriptedRefresher: TokenRefresher {
    let outcomes: Mutex<[Result<OAuthTokens, ConnectorError>]>
    let count = Mutex(0)

    init(_ outcomes: [Result<OAuthTokens, ConnectorError>]) { self.outcomes = Mutex(outcomes) }

    func refresh(_ refreshToken: String) async throws(ConnectorError) -> OAuthTokens {
        let n = count.withLock { value -> Int in
            value += 1
            return value
        }
        let outcome = outcomes.withLock { $0.isEmpty ? nil : $0.removeFirst() }
        guard let outcome else { return OAuthTokens(access: "next-\(n)", refresh: "r-\(n)") }
        return try outcome.get()
    }
}

extension OAuthTokens {
    fileprivate init(access: String, refresh: String?) {
        self.init(access: access, refresh: refresh, expiresAt: nil, scopes: nil)
    }
}

@Suite struct ConnectorTokenSessionTests {
    private let id = ConnectorID(rawValue: "google")
    private let url = URL(string: "https://api.example.com/x")!

    private struct Fixture {
        let keychain: FakeKeychain
        let store: ConnectorTokenStore
        let transport: ScriptedTransport
        let refresher: ScriptedRefresher
        let session: ConnectorTokenSession
    }

    private func fixture(
        statuses: [Int], refreshes: [Result<OAuthTokens, ConnectorError>] = [], expiresAt: Date? = nil,
        refresh: String? = "r-0", now: Date = Date(timeIntervalSince1970: 1000)
    ) throws -> Fixture {
        let keychain = FakeKeychain()
        let store = ConnectorTokenStore(keychain: keychain)
        try store.save(
            StoredTokens(
                access: "a-0", refresh: refresh, expiresAt: expiresAt, scopes: ["s"], account: "me@example.com"),
            for: id)
        let transport = ScriptedTransport(statuses)
        let refresher = ScriptedRefresher(refreshes)
        let session = ConnectorTokenSession(
            id: id, store: store, refresher: refresher, transport: transport, now: { now })
        return Fixture(keychain: keychain, store: store, transport: transport, refresher: refresher, session: session)
    }

    private func call(_ session: ConnectorTokenSession) async throws(ConnectorError) -> ConnectorResponse {
        let url = url
        return try await session.send { token in
            ConnectorRequest(method: "GET", url: url, headers: ["Authorization": "Bearer " + token], effect: .read)
        }
    }

    @Test func aGoodTokenIsUsedWithoutARefresh() async throws {
        let f = try fixture(statuses: [200])
        #expect(try await call(f.session).status == 200)
        #expect(f.refresher.count.withLock { $0 } == 0)
        #expect(f.transport.seen.withLock { $0 } == ["Bearer a-0"])
    }

    @Test func a401RefreshesOnceAndTriesOnce() async throws {
        let f = try fixture(statuses: [401, 200])
        #expect(try await call(f.session).status == 200)
        #expect(f.refresher.count.withLock { $0 } == 1)
        #expect(f.transport.seen.withLock { $0 } == ["Bearer a-0", "Bearer next-1"])
    }

    @Test func aSecond401IsSignInExpiredWithNoThirdTry() async throws {
        let f = try fixture(statuses: [401, 401, 200, 200])
        await #expect(throws: ConnectorError.signInExpired) { try await call(f.session) }
        #expect(f.refresher.count.withLock { $0 } == 1)
        #expect(f.transport.seen.withLock { $0 }.count == 2)
        // The item is still there: the user signs in again, which replaces it.
        #expect(f.keychain.items.count == 1)
    }

    @Test func aRotatedRefreshTokenIsWrittenBeforeTheRetry() async throws {
        let f = try fixture(
            statuses: [401, 200], refreshes: [.success(OAuthTokens(access: "a-1", refresh: "r-1"))])
        _ = try await call(f.session)
        let stored = try f.store.load(id)
        #expect(stored.access == "a-1")
        #expect(stored.refresh == "r-1")
        #expect(stored.account == "me@example.com")
    }

    @Test func aRefreshTheServerRefusesIsSignInExpiredAndKeepsTheItem() async throws {
        let f = try fixture(statuses: [401], refreshes: [.failure(.signInExpired)])
        await #expect(throws: ConnectorError.signInExpired) { try await call(f.session) }
        #expect(f.keychain.items.count == 1)
        #expect(!f.keychain.calls.contains("delete"))
        #expect(try f.store.load(id).refresh == "r-0")
    }

    @Test func noNetworkDuringARefreshIsOfflineNotExpired() async throws {
        let f = try fixture(statuses: [401], refreshes: [.failure(.offline)])
        await #expect(throws: ConnectorError.offline) { try await call(f.session) }
    }

    @Test func withoutARefreshTokenA401IsSignInExpired() async throws {
        let f = try fixture(statuses: [401], refresh: nil)
        await #expect(throws: ConnectorError.signInExpired) { try await call(f.session) }
        #expect(f.refresher.count.withLock { $0 } == 0)
    }

    @Test func anExpiredTokenIsRefreshedBeforeTheCallAndNotAgainOnA401() async throws {
        let now = Date(timeIntervalSince1970: 1000)
        let f = try fixture(statuses: [401, 200], expiresAt: now.addingTimeInterval(-1), now: now)
        await #expect(throws: ConnectorError.signInExpired) { try await call(f.session) }
        #expect(f.refresher.count.withLock { $0 } == 1)
        #expect(f.transport.seen.withLock { $0 } == ["Bearer next-1"])
    }

    @Test func aTokenThatIsNotYetExpiredIsNotRefreshed() async throws {
        let now = Date(timeIntervalSince1970: 1000)
        let f = try fixture(statuses: [200], expiresAt: now.addingTimeInterval(60), now: now)
        _ = try await call(f.session)
        #expect(f.refresher.count.withLock { $0 } == 0)
    }

    @Test func aLockedKeychainStopsTheCallAndDeletesNothing() async throws {
        let f = try fixture(statuses: [200])
        f.keychain.state.withLock { $0.readFailure = .interactionNotAllowed }
        await #expect(throws: ConnectorError.signInExpired) { try await call(f.session) }
        #expect(f.transport.seen.withLock { $0 }.isEmpty)
        #expect(f.keychain.items.count == 1)
        #expect(!f.keychain.calls.contains("delete"))
    }

    @Test func aNeverConnectedAppIsNotConnected() async throws {
        let f = try fixture(statuses: [200])
        try f.store.delete(id)
        await f.session.forget()
        await #expect(throws: ConnectorError.notConnected) { try await call(f.session) }
    }

    @Test func aRotatedTokenThatCannotBeKeptStopsTheConnection() async throws {
        let f = try fixture(statuses: [401, 200])
        f.keychain.state.withLock { $0.writeFailure = .interactionNotAllowed }
        await #expect(throws: ConnectorError.signInExpired) { try await call(f.session) }
        #expect(f.transport.seen.withLock { $0 }.count == 1)
        #expect(!f.keychain.calls.contains("delete"))
    }

    @Test func callsThatFailTogetherShareOneRefresh() async throws {
        let f = try fixture(statuses: [401, 401, 200, 200])
        async let first = call(f.session)
        async let second = call(f.session)
        #expect(try await first.status == 200)
        #expect(try await second.status == 200)
        #expect(f.refresher.count.withLock { $0 } == 1)
    }
}

@Suite struct OAuthTokenRefresherTests {
    private final class Capture: ConnectorTransport {
        let reply: ConnectorResponse
        let sent = Mutex<[ConnectorRequest]>([])
        init(_ reply: ConnectorResponse) { self.reply = reply }
        func send(_ request: ConnectorRequest) async throws(ConnectorError) -> ConnectorResponse {
            sent.withLock { $0.append(request) }
            return reply
        }
    }

    private let profile = OAuthProfile(
        authorizationEndpoint: URL(string: "https://auth.example.com/a")!,
        authorizationHosts: HostAllowlist(hosts: ["auth.example.com"]),
        tokenEndpoint: URL(string: "https://auth.example.com/token")!, clientID: "client-1", scopes: ["s"])

    private func refresher(_ status: Int, _ body: String) -> (OAuthTokenRefresher, Capture) {
        let transport = Capture(ConnectorResponse(status: status, body: Data(body.utf8)))
        return (
            OAuthTokenRefresher(profile: profile, transport: transport, now: { Date(timeIntervalSince1970: 100) }),
            transport
        )
    }

    @Test func itSendsTheRefreshGrantAndReadsTheNewTokens() async throws {
        let (refresher, transport) = refresher(
            200, #"{"access_token":"new","token_type":"Bearer","refresh_token":"rot","expires_in":3600}"#)
        let tokens = try await refresher.refresh("old-refresh")
        #expect(tokens.access == "new")
        #expect(tokens.refresh == "rot")
        #expect(tokens.expiresAt == Date(timeIntervalSince1970: 3700))
        let request = try #require(transport.sent.withLock { $0.first })
        let body = String(decoding: try #require(request.body), as: UTF8.self)
        #expect(request.method == "POST")
        #expect(
            Set(body.split(separator: "&").map(String.init)) == [
                "grant_type=refresh_token", "refresh_token=old-refresh", "client_id=client-1",
            ])
    }

    @Test func theProfilesTokenParametersGoWithTheRefresh() async throws {
        var withResource = profile
        withResource.tokenParameters = ["resource": "https://api.example.com"]
        let transport = Capture(
            ConnectorResponse(status: 200, body: Data(#"{"access_token":"n","token_type":"bearer"}"#.utf8)))
        _ = try await OAuthTokenRefresher(profile: withResource, transport: transport).refresh("r")
        let body = String(decoding: try #require(transport.sent.withLock { $0.first?.body }), as: UTF8.self)
        #expect(body.contains("resource=https%3A%2F%2Fapi.example.com"))
        withResource.tokenParameters = ["grant_type": "x"]
        await #expect(throws: ConnectorError.unsupported) {
            try await OAuthTokenRefresher(profile: withResource, transport: transport).refresh("r")
        }
    }

    @Test func aRefusedRefreshTokenIsSignInExpired() async {
        for status in [400, 401] {
            let (refresher, _) = refresher(status, #"{"error":"invalid_grant"}"#)
            await #expect(throws: ConnectorError.signInExpired) { try await refresher.refresh("r") }
        }
    }

    @Test func aServerThatCannotAnswerIsNoReasonToSignOut() async {
        let (down, _) = refresher(503, "")
        await #expect(throws: ConnectorError.serverError(httpStatus: 503)) { try await down.refresh("r") }
        let (slow, _) = refresher(429, "")
        await #expect(throws: ConnectorError.rateLimited) { try await slow.refresh("r") }
        let (odd, _) = refresher(200, "{}")
        await #expect(throws: ConnectorError.schemaChanged) { try await odd.refresh("r") }
    }
}
