import Foundation
import LintelKit
import LintelTestSupport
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
        await #expect(throws: ConnectorError.notConnected) { try await call(f.session) }
        #expect(f.transport.seen.withLock { $0 }.isEmpty)
        #expect(f.keychain.items.count == 1)
        #expect(!f.keychain.calls.contains("delete"))
    }

    @Test func aNeverConnectedAppIsNotConnected() async throws {
        let f = try fixture(statuses: [200])
        try await f.session.disconnect()
        await #expect(throws: ConnectorError.notConnected) { try await call(f.session) }
    }

    // MARK: Sharing, ordering and the new connection

    /// A server that answers by the token: 200 for the one it knows, 401 for any other. A call can be held at the
    /// server, so a test decides who gets there first.
    private final class Server: ConnectorTransport {
        let valid = Mutex<Set<String>>(["a-0"])
        let seen = Mutex<[String]>([])
        let rejected = CountLatch()
        /// Called with the token before the server answers.
        let hold = Mutex<@Sendable (String) async -> Void>({ _ in })

        func send(_ request: ConnectorRequest) async throws(ConnectorError) -> ConnectorResponse {
            let token = String((request.headers["Authorization"] ?? "").dropFirst("Bearer ".count))
            seen.withLock { $0.append(token) }
            await hold.withLock { $0 }(token)
            let ok = valid.withLock { $0.contains(token) }
            if !ok { rejected.increment() }
            return ConnectorResponse(status: ok ? 200 : 401)
        }
    }

    /// A refresher that waits at a gate, so the test decides when the server answers.
    private final class GatedRefresher: TokenRefresher {
        let gate = Latch()
        let started = CountLatch()
        let count = Mutex(0)
        let result: Mutex<Result<OAuthTokens, ConnectorError>>
        let onSuccess: @Sendable (String) -> Void

        init(_ result: Result<OAuthTokens, ConnectorError>, onSuccess: @escaping @Sendable (String) -> Void = { _ in })
        {
            self.result = Mutex(result)
            self.onSuccess = onSuccess
        }

        func refresh(_ refreshToken: String) async throws(ConnectorError) -> OAuthTokens {
            count.withLock { $0 += 1 }
            started.increment()
            await gate.wait()
            // As the real transport does: a cancelled call gives up.
            if Task.isCancelled { throw .timeout }
            let outcome = result.withLock { $0 }
            if case .success(let tokens) = outcome { onSuccess(tokens.access) }
            return try outcome.get()
        }
    }

    private struct Rig {
        let keychain = FakeKeychain()
        let store: ConnectorTokenStore
        let server = Server()
        let refresher: GatedRefresher
        let session: ConnectorTokenSession

        init(
            id: ConnectorID, next: Result<OAuthTokens, ConnectorError>, valid: String = "gone",
            tokens: StoredTokens? = nil
        ) throws {
            store = ConnectorTokenStore(keychain: keychain)
            try store.save(
                tokens ?? StoredTokens(access: "a-0", refresh: "r-0", scopes: ["s"], account: "old@example.com"),
                for: id)
            let server = server
            server.valid.withLock { $0 = [valid] }
            refresher = GatedRefresher(next) { token in server.valid.withLock { $0.insert(token) } }
            session = ConnectorTokenSession(id: id, store: store, refresher: refresher, transport: server)
        }
    }

    @Test func callsThatFailTogetherShareOneRefresh() async throws {
        let rig = try Rig(id: id, next: .success(OAuthTokens(access: "next-1", refresh: "r-1")))
        let session = rig.session
        async let first = call(session)
        async let second = call(session)
        // Both have been refused before the server answers the refresh.
        await rig.server.rejected.wait(atLeast: 2)
        rig.refresher.gate.open()
        #expect(try await first.status == 200)
        #expect(try await second.status == 200)
        #expect(rig.refresher.count.withLock { $0 } == 1)
    }

    @Test func aLate401AfterTheTokenWasReplacedDoesNotRefreshAgain() async throws {
        let rig = try Rig(id: id, next: .success(OAuthTokens(access: "next-1", refresh: "r-1")))
        let late = Latch()
        // The first request with the old token waits at the server until the refresh is done.
        let waiting = Latch()
        rig.server.hold.withLock {
            $0 = { token in
                if token == "a-0", !waiting.isOpen {
                    waiting.open()
                    await late.wait()
                }
            }
        }
        let session = rig.session
        let b = Task { try await self.call(session) }
        await waiting.wait()
        rig.refresher.gate.open()
        #expect(try await call(session).status == 200)
        late.open()
        #expect(try await b.value.status == 200)
        #expect(rig.refresher.count.withLock { $0 } == 1)
    }

    @Test func oneCallerGivingUpDoesNotCancelTheSharedRefresh() async throws {
        let rig = try Rig(id: id, next: .success(OAuthTokens(access: "next-1", refresh: "r-1")))
        let session = rig.session
        let giver = Task { try await self.call(session) }
        let stayer = Task { try await self.call(session) }
        await rig.server.rejected.wait(atLeast: 2)
        giver.cancel()
        rig.refresher.gate.open()
        #expect(try await stayer.value.status == 200)
        _ = try? await giver.value
        #expect(rig.refresher.count.withLock { $0 } == 1)
        #expect(try rig.store.load(id).access == "next-1")
    }

    @Test func aFailedRefreshDoesNotStickToTheNextOne() async throws {
        let rig = try Rig(id: id, next: .failure(.offline))
        rig.refresher.gate.open()
        await #expect(throws: ConnectorError.offline) { try await call(rig.session) }
        rig.refresher.result.withLock { $0 = .success(OAuthTokens(access: "next-1", refresh: "r-1")) }
        #expect(try await call(rig.session).status == 200)
        #expect(rig.refresher.count.withLock { $0 } == 2)
    }

    @Test func signingInAgainAfterAnExpiredSignInUsesTheNewTokens() async throws {
        let rig = try Rig(id: id, next: .failure(.signInExpired))
        rig.refresher.gate.open()
        await #expect(throws: ConnectorError.signInExpired) { try await call(rig.session) }
        rig.server.valid.withLock { $0 = ["NEW-a"] }
        try await rig.session.connect(StoredTokens(access: "NEW-a", refresh: "NEW-r", account: "new@example.com"))
        #expect(try await call(rig.session).status == 200)
        #expect(rig.server.seen.withLock { $0 }.last == "NEW-a")
        #expect(try rig.store.load(id).account == "new@example.com")
    }

    @Test func anotherAccountConnectedWhileTheOldTokenStillWorksIsUsedAtOnce() async throws {
        let rig = try Rig(id: id, next: .failure(.offline), valid: "a-0")
        #expect(try await call(rig.session).status == 200)
        rig.server.valid.withLock { $0 = ["NEW-a"] }
        try await rig.session.connect(StoredTokens(access: "NEW-a", refresh: "NEW-r", account: "new@example.com"))
        #expect(try await call(rig.session).status == 200)
        #expect(rig.server.seen.withLock { $0 } == ["a-0", "NEW-a"])
    }

    @Test func aRefreshOfTheOldConnectionNeverWritesOverTheNewOne() async throws {
        let rig = try Rig(id: id, next: .success(OAuthTokens(access: "OLD2-a", refresh: "OLD2-r")))
        let session = rig.session
        let running = Task { try await self.call(session) }
        await rig.refresher.started.wait(atLeast: 1)
        // Disconnect and sign in as someone else while the server is asked.
        try await session.disconnect()
        try await session.connect(StoredTokens(access: "NEW-a", refresh: "NEW-r", account: "new@example.com"))
        rig.server.valid.withLock { $0.insert("NEW-a") }
        rig.refresher.gate.open()
        // The call began on the old account: it ends, and the new connection is untouched.
        await #expect(throws: ConnectorError.notConnected) { try await running.value }
        let stored = try rig.store.load(id)
        #expect(stored.access == "NEW-a")
        #expect(stored.refresh == "NEW-r")
        #expect(stored.account == "new@example.com")
        #expect(rig.server.seen.withLock { $0 } == ["a-0"])
    }

    @Test func aRefreshNeverWritesOverAnItemSomeoneElseReplaced() async throws {
        let rig = try Rig(id: id, next: .success(OAuthTokens(access: "OLD2-a", refresh: "OLD2-r")))
        let session = rig.session
        let running = Task { try await self.call(session) }
        await rig.refresher.started.wait(atLeast: 1)
        // Not through the session: the item changes behind its back.
        try rig.store.save(StoredTokens(access: "NEW-a", refresh: "NEW-r", account: "new@example.com"), for: id)
        rig.server.valid.withLock { $0 = ["NEW-a"] }
        rig.refresher.gate.open()
        await #expect(throws: ConnectorError.notConnected) { try await running.value }
        #expect(try rig.store.load(id).access == "NEW-a")
        #expect(try rig.store.load(id).account == "new@example.com")
    }

    @Test func aRotatedTokenThatCannotBeWrittenIsKeptInMemoryAndWrittenLater() async throws {
        let rig = try Rig(id: id, next: .success(OAuthTokens(access: "next-1", refresh: "r-1")))
        rig.refresher.gate.open()
        rig.keychain.state.withLock { $0.writeFailure = .interactionNotAllowed }
        #expect(try await call(rig.session).status == 200)
        // The old refresh token is never used a second time.
        #expect(try await call(rig.session).status == 200)
        #expect(rig.refresher.count.withLock { $0 } == 1)
        #expect(try rig.store.load(id).refresh == "r-0")
        rig.keychain.state.withLock { $0.writeFailure = nil }
        #expect(try await call(rig.session).status == 200)
        let stored = try rig.store.load(id)
        #expect(stored.refresh == "r-1")
        #expect(stored.access == "next-1")
        #expect(stored.account == "old@example.com")
        #expect(!rig.keychain.calls.contains("delete"))
    }

    @Test func noTokenIsPrintedWhileARefreshIsRunning() async throws {
        let rig = try Rig(id: id, next: .success(OAuthTokens(access: "next-1", refresh: "r-1")))
        let session = rig.session
        let running = Task { try await self.call(session) }
        await rig.refresher.started.wait(atLeast: 1)
        var dumped = ""
        dump(session, to: &dumped)
        for text in [dumped, "\(session)", String(reflecting: session)] {
            #expect(!text.contains("a-0") && !text.contains("r-0") && !text.contains("old@example.com"))
        }
        rig.refresher.gate.open()
        _ = try await running.value
    }

    // MARK: Review rev503b

    /// Hands out `r-1`, `r-2`, … and remembers which refresh token it was asked with. The server it works with takes
    /// only the newest one, as a rotating server does.
    private final class RotatingRefresher: TokenRefresher {
        let asked = Mutex<[String]>([])
        let server: Server
        init(server: Server) { self.server = server }

        func refresh(_ refreshToken: String) async throws(ConnectorError) -> OAuthTokens {
            let n = asked.withLock { asked -> Int in
                asked.append(refreshToken)
                return asked.count
            }
            guard refreshToken == "r-\(n - 1)" else { throw .signInExpired }
            server.valid.withLock { $0 = ["next-\(n)"] }
            return OAuthTokens(access: "next-\(n)", refresh: "r-\(n)", expiresAt: nil, scopes: nil)
        }
    }

    private func rotating(
        writeFailure: KeychainError?, readFailure: KeychainError? = nil
    ) throws -> (FakeKeychain, ConnectorTokenStore, Server, RotatingRefresher, ConnectorTokenSession) {
        let keychain = FakeKeychain()
        let store = ConnectorTokenStore(keychain: keychain)
        try store.save(StoredTokens(access: "a-0", refresh: "r-0", account: "old@example.com"), for: id)
        let server = Server()
        server.valid.withLock { $0 = ["gone"] }
        let refresher = RotatingRefresher(server: server)
        let session = ConnectorTokenSession(id: id, store: store, refresher: refresher, transport: server)
        keychain.state.withLock { $0.writeFailure = writeFailure }
        return (keychain, store, server, refresher, session)
    }

    @Test func twoRefreshesWhileTheKeychainRefusesWritesNeverUseAnOldRefreshTokenTwice() async throws {
        let (keychain, store, server, refresher, session) = try rotating(writeFailure: .interactionNotAllowed)
        #expect(try await call(session).status == 200)
        // The access token runs out again.
        server.valid.withLock { $0 = ["gone"] }
        #expect(try await call(session).status == 200)
        #expect(refresher.asked.withLock { $0 } == ["r-0", "r-1"])
        keychain.state.withLock { $0.writeFailure = nil }
        #expect(try await call(session).status == 200)
        #expect(try store.load(id).refresh == "r-2")
        #expect(!keychain.calls.contains("delete"))
    }

    @Test func aLockedKeychainAfterAnUnwrittenRotationDoesNotRefreshAgainAndKeepsTheNewestRefreshToken() async throws {
        let (keychain, store, server, refresher, session) = try rotating(writeFailure: .interactionNotAllowed)
        // The first refresh could be asked, and written by nobody: the Keychain took no write.
        #expect(try await call(session).status == 200)
        keychain.state.withLock { $0.readFailure = .interactionNotAllowed }
        server.valid.withLock { $0 = ["gone"] }
        // Locked completely: no refresh (its answer could not be kept), the call ends.
        await #expect(throws: ConnectorError.notConnected) { try await call(session) }
        #expect(refresher.asked.withLock { $0 } == ["r-0"])
        keychain.state.withLock {
            $0.readFailure = nil
            $0.writeFailure = nil
        }
        #expect(try await call(session).status == 200)
        #expect(refresher.asked.withLock { $0 } == ["r-0", "r-1"])
        #expect(try store.load(id).refresh == "r-2")
    }

    @Test func aCallThatStartedOnOneAccountNeverFinishesOnAnother() async throws {
        let rig = try Rig(id: id, next: .success(OAuthTokens(access: "OLD2-a", refresh: "OLD2-r")))
        let session = rig.session
        let running = Task { try await self.call(session) }
        await rig.refresher.started.wait(atLeast: 1)
        rig.server.valid.withLock { $0 = ["NEW-a"] }
        try await session.connect(StoredTokens(access: "NEW-a", refresh: "NEW-r", account: "new@example.com"))
        rig.refresher.gate.open()
        await #expect(throws: ConnectorError.notConnected) { try await running.value }
        // Nothing of the other account was sent for it, and the new connection is as it was.
        #expect(rig.server.seen.withLock { $0 } == ["a-0"])
        #expect(try rig.store.load(id).account == "new@example.com")
        #expect(try await call(session).status == 200)
    }

    @Test func aCallOnTheSameAccountFinishesAfterASignInAgain() async throws {
        let rig = try Rig(id: id, next: .success(OAuthTokens(access: "OLD2-a", refresh: "OLD2-r")))
        let session = rig.session
        let running = Task { try await self.call(session) }
        await rig.refresher.started.wait(atLeast: 1)
        rig.server.valid.withLock { $0 = ["NEW-a"] }
        try await session.connect(StoredTokens(access: "NEW-a", refresh: "NEW-r", account: "old@example.com"))
        rig.refresher.gate.open()
        #expect(try await running.value.status == 200)
        #expect(rig.server.seen.withLock { $0 } == ["a-0", "NEW-a"])
    }

    @Test func aTokenThatVanishedBehindTheSessionsBackIsNotConnected() async throws {
        let rig = try Rig(id: id, next: .success(OAuthTokens(access: "OLD2-a", refresh: "OLD2-r")))
        let session = rig.session
        let running = Task { try await self.call(session) }
        await rig.refresher.started.wait(atLeast: 1)
        try rig.store.delete(id)
        rig.refresher.gate.open()
        await #expect(throws: ConnectorError.notConnected) { try await running.value }
        // Nothing of the old connection stays in memory: the next call is `notConnected` too, not `signInExpired`.
        await #expect(throws: ConnectorError.notConnected) { try await call(session) }
        #expect(rig.keychain.items.isEmpty)
        // The old token was not tried again, and the server was not asked for a second refresh.
        #expect(rig.server.seen.withLock { $0 } == ["a-0"])
        #expect(rig.refresher.count.withLock { $0 } == 1)
    }

    @Test func aCallThatFindsItsTokenExpiredStillEndsWhenAnotherAccountIsConnected() async throws {
        let rig = try Rig(
            id: id, next: .success(OAuthTokens(access: "OLD2-a", refresh: "OLD2-r")),
            tokens: StoredTokens(access: "a-0", refresh: "r-0", expiresAt: .distantPast, account: "old@example.com"))
        let session = rig.session
        let running = Task { try await self.call(session) }
        await rig.refresher.started.wait(atLeast: 1)
        try await session.connect(StoredTokens(access: "NEW-a", refresh: "NEW-r", account: "new@example.com"))
        rig.server.valid.withLock { $0 = ["NEW-a"] }
        rig.refresher.gate.open()
        await #expect(throws: ConnectorError.notConnected) { try await running.value }
        #expect(rig.server.seen.withLock { $0 }.isEmpty)
    }

    @Test func aTokenThatExpiresRightNowIsRefreshed() async throws {
        let at = Date(timeIntervalSince1970: 5000)
        let keychain = FakeKeychain()
        let store = ConnectorTokenStore(keychain: keychain)
        try store.save(StoredTokens(access: "a-0", refresh: "r-0", expiresAt: at), for: id)
        let server = Server()
        server.valid.withLock { $0 = ["next-1"] }
        let refresher = ScriptedRefresher([])
        let session = ConnectorTokenSession(
            id: id, store: store, refresher: refresher, transport: server, now: { at })
        #expect(try await call(session).status == 200)
        #expect(refresher.count.withLock { $0 } == 1)
        // Refreshed before the call, not after a 401.
        #expect(server.seen.withLock { $0 } == ["next-1"])
    }

    // MARK: Review rev503c

    @Test func aRefreshKeepsItsNewTokensWhateverTheFractionOfTheExpiry() async throws {
        // `expiresAt` has a fraction of a second; through Unix seconds in a `Double` it does not come back bit for bit.
        var generator = SystemRandomNumberGenerator()
        var lost = 0
        for _ in 0..<300 {
            let expiry = Date().addingTimeInterval(Double.random(in: 1000...5000, using: &generator))
            let rig = try Rig(
                id: id, next: .success(OAuthTokens(access: "next-1", refresh: "r-1")),
                tokens: StoredTokens(access: "a-0", refresh: "r-0", expiresAt: expiry, account: "me@example.com"))
            rig.refresher.gate.open()
            _ = try await call(rig.session)
            if try rig.store.load(id).refresh != "r-1" { lost += 1 }
        }
        #expect(lost == 0)
    }

    @Test func aWriteStartedOnAConnectionWithoutAnAddressEndsWhenAnotherOneIsConnected() async throws {
        let rig = try Rig(
            id: id, next: .success(OAuthTokens(access: "OLD2-a", refresh: "OLD2-r")),
            tokens: StoredTokens(access: "a-0", refresh: "r-0"))
        let session = rig.session
        let running = Task { try await self.call(session) }
        await rig.refresher.started.wait(atLeast: 1)
        rig.server.valid.withLock { $0 = ["NEW-a"] }
        try await session.connect(StoredTokens(access: "NEW-a", refresh: "NEW-r"))
        rig.refresher.gate.open()
        await #expect(throws: ConnectorError.notConnected) { try await running.value }
        #expect(rig.server.seen.withLock { $0 } == ["a-0"])
    }

    @Test func anItemChangedBehindTheBackWithoutAnAddressEndsTheCallToo() async throws {
        let rig = try Rig(
            id: id, next: .success(OAuthTokens(access: "OLD2-a", refresh: "OLD2-r")),
            tokens: StoredTokens(access: "a-0", refresh: "r-0"))
        let session = rig.session
        let running = Task { try await self.call(session) }
        await rig.refresher.started.wait(atLeast: 1)
        try rig.store.save(StoredTokens(access: "NEW-a", refresh: "NEW-r"), for: id)
        rig.server.valid.withLock { $0 = ["NEW-a"] }
        rig.refresher.gate.open()
        await #expect(throws: ConnectorError.notConnected) { try await running.value }
        #expect(rig.server.seen.withLock { $0 } == ["a-0"])
    }

    @Test func aLateWriteThatFindsANewerConnectionDropsTheOldToken() async throws {
        let rig = try Rig(id: id, next: .success(OAuthTokens(access: "OLD2-a", refresh: "OLD2-r")))
        rig.refresher.gate.open()
        rig.keychain.state.withLock { $0.writeFailure = .interactionNotAllowed }
        #expect(try await call(rig.session).status == 200)
        rig.keychain.state.withLock { $0.writeFailure = nil }
        // The server takes both tokens, so only what the session sends tells which one it used.
        let fresh = StoredTokens(access: "NEW-a", refresh: "NEW-r", account: "old@example.com")
        try rig.store.save(fresh, for: id)
        rig.server.valid.withLock { $0.insert("NEW-a") }
        #expect(try await call(rig.session).status == 200)
        #expect(rig.server.seen.withLock { $0 }.last == "NEW-a")
        #expect(try rig.store.load(id) == fresh)
    }

    @Test func aFailedConnectKeepsARotationThatIsNotWrittenYet() async throws {
        let rig = try Rig(id: id, next: .success(OAuthTokens(access: "OLD2-a", refresh: "OLD2-r")))
        rig.refresher.gate.open()
        rig.keychain.state.withLock { $0.writeFailure = .interactionNotAllowed }
        #expect(try await call(rig.session).status == 200)
        await #expect(throws: ConnectorTokenStoreError.unavailable) {
            try await rig.session.connect(StoredTokens(access: "NEW-a", refresh: "NEW-r"))
        }
        rig.keychain.state.withLock { $0.writeFailure = nil }
        #expect(try await call(rig.session).status == 200)
        // The rotated token is still the one in use, and it is written now; the server was asked once.
        #expect(rig.refresher.count.withLock { $0 } == 1)
        #expect(try rig.store.load(id).refresh == "OLD2-r")
    }

    // MARK: The table of Keychain cases (spec, "Tokens"; owner decision of 2026-12-19)

    private func lock(_ rig: Rig, _ failure: KeychainError) {
        rig.keychain.state.withLock {
            $0.readFailure = failure
            $0.writeFailure = failure
        }
    }

    @Test func aLockedKeychainLetsAHeldTokenWorkUntilItExpiresWithoutARefreshAndRefreshesAfterTheUnlock() async throws {
        let rig = try Rig(id: id, next: .success(OAuthTokens(access: "next-1", refresh: "r-1")), valid: "a-0")
        rig.refresher.gate.open()
        #expect(try await call(rig.session).status == 200)
        lock(rig, .interactionNotAllowed)
        // Goes on from memory.
        #expect(try await call(rig.session).status == 200)
        #expect(!rig.keychain.calls.contains("delete"))
        // The token stops working: no refresh while the Keychain cannot take its answer.
        rig.server.valid.withLock { $0 = ["gone"] }
        await #expect(throws: ConnectorError.notConnected) { try await call(rig.session) }
        #expect(rig.refresher.count.withLock { $0 } == 0)
        // What is held is kept: it works again as soon as the server takes it.
        rig.server.valid.withLock { $0 = ["a-0"] }
        #expect(try await call(rig.session).status == 200)
        // After the unlock the refresh works without signing in again.
        rig.keychain.state.withLock {
            $0.readFailure = nil
            $0.writeFailure = nil
        }
        rig.server.valid.withLock { $0 = ["gone"] }
        #expect(try await call(rig.session).status == 200)
        #expect(rig.refresher.count.withLock { $0 } == 1)
        #expect(try rig.store.load(id).refresh == "r-1")
    }

    @Test func aTokenThatExpiresWhileTheKeychainIsLockedIsNotConnectedUntilTheUnlock() async throws {
        let start = Date(timeIntervalSince1970: 10_000)
        let clock = Mutex(start)
        let keychain = FakeKeychain()
        let store = ConnectorTokenStore(keychain: keychain)
        try store.save(
            StoredTokens(access: "a-0", refresh: "r-0", expiresAt: start.addingTimeInterval(100), account: "me@x"),
            for: id)
        let server = Server()
        server.valid.withLock { $0 = ["a-0", "next-1"] }
        let refresher = GatedRefresher(.success(OAuthTokens(access: "next-1", refresh: "r-1")))
        refresher.gate.open()
        let session = ConnectorTokenSession(
            id: id, store: store, refresher: refresher, transport: server, now: { clock.withLock { $0 } })
        #expect(try await call(session).status == 200)
        keychain.state.withLock {
            $0.readFailure = .interactionNotAllowed
            $0.writeFailure = .interactionNotAllowed
        }
        // Still valid: from memory.
        #expect(try await call(session).status == 200)
        // Expired: no refresh while locked, and the call ends.
        clock.withLock { $0 = start.addingTimeInterval(200) }
        await #expect(throws: ConnectorError.notConnected) { try await call(session) }
        #expect(refresher.count.withLock { $0 } == 0)
        // After the unlock the refresh works, without signing in again.
        keychain.state.withLock {
            $0.readFailure = nil
            $0.writeFailure = nil
        }
        #expect(try await call(session).status == 200)
        #expect(refresher.count.withLock { $0 } == 1)
        #expect(try store.load(id).refresh == "r-1")
    }

    @Test(arguments: [KeychainError.accessDenied, .unexpected(status: -1)])
    func aRefusalOrAnUnknownErrorEndsTheCallAndDropsWhatIsHeld(_ failure: KeychainError) async throws {
        let rig = try Rig(id: id, next: .success(OAuthTokens(access: "next-1", refresh: "r-1")), valid: "a-0")
        rig.refresher.gate.open()
        #expect(try await call(rig.session).status == 200)
        // The server turns the token down, and the Keychain answers with a refusal.
        rig.server.valid.withLock { $0 = ["gone"] }
        lock(rig, failure)
        await #expect(throws: ConnectorError.notConnected) { try await call(rig.session) }
        #expect(rig.refresher.count.withLock { $0 } == 0)
        // Memory was dropped: the old token is not served although the server takes it again.
        rig.server.valid.withLock { $0 = ["a-0"] }
        await #expect(throws: ConnectorError.notConnected) { try await call(rig.session) }
        #expect(!rig.keychain.calls.contains("delete"))
        #expect(rig.keychain.items.count == 1)
    }

    @Test func aMissingItemEndsTheCallAndDropsWhatIsHeld() async throws {
        let rig = try Rig(id: id, next: .success(OAuthTokens(access: "next-1", refresh: "r-1")), valid: "a-0")
        rig.refresher.gate.open()
        #expect(try await call(rig.session).status == 200)
        try rig.store.delete(id)
        rig.server.valid.withLock { $0 = ["gone"] }
        await #expect(throws: ConnectorError.notConnected) { try await call(rig.session) }
        #expect(rig.refresher.count.withLock { $0 } == 0)
        rig.server.valid.withLock { $0 = ["a-0"] }
        await #expect(throws: ConnectorError.notConnected) { try await call(rig.session) }
    }

    @Test(arguments: [KeychainError.interactionNotAllowed, .accessDenied, .unexpected(status: -1)])
    func withoutATokenInMemoryAnyKeychainFailureIsNotConnected(_ failure: KeychainError) async throws {
        let rig = try Rig(id: id, next: .failure(.offline), valid: "a-0")
        lock(rig, failure)
        await #expect(throws: ConnectorError.notConnected) { try await call(rig.session) }
        #expect(rig.server.seen.withLock { $0 }.isEmpty)
        #expect(rig.keychain.items.count == 1)
    }

    @Test func aCallThatIsAlreadyCancelledStartsNoRefresh() async throws {
        let rig = try Rig(
            id: id, next: .success(OAuthTokens(access: "next-1", refresh: "r-1")),
            tokens: StoredTokens(access: "a-0", refresh: "r-0", expiresAt: .distantPast, account: "me@example.com"))
        rig.refresher.gate.open()
        let session = rig.session
        let result = await Task { () -> ConnectorError? in
            withUnsafeCurrentTask { $0?.cancel() }
            do throws(ConnectorError) {
                _ = try await self.call(session)
                return nil
            } catch { return error }
        }.value
        #expect(result == .timeout)
        #expect(rig.refresher.count.withLock { $0 } == 0)
        #expect(rig.server.seen.withLock { $0 }.isEmpty)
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

    @Test func theClientSecretGoesOnlyWhenThereIsOne() async throws {
        let ok = ConnectorResponse(status: 200, body: Data(#"{"access_token":"n","token_type":"bearer"}"#.utf8))
        let without = Capture(ok)
        _ = try await OAuthTokenRefresher(profile: profile, transport: without).refresh("r")
        #expect(
            !String(decoding: try #require(without.sent.withLock { $0.first?.body }), as: UTF8.self).contains(
                "client_secret"))
        let with = Capture(ok)
        let secret = try #require(OAuthClientSecret("s3cret"))
        _ = try await OAuthTokenRefresher(profile: profile, secret: secret, transport: with).refresh("r")
        #expect(
            String(decoding: try #require(with.sent.withLock { $0.first?.body }), as: UTF8.self).contains(
                "client_secret=s3cret"))
        // As at sign-in: a profile cannot set the name itself.
        var sneaky = profile
        sneaky.tokenParameters = ["client_secret": "x"]
        await #expect(throws: ConnectorError.unsupported) {
            try await OAuthTokenRefresher(profile: sneaky, transport: without).refresh("r")
        }
    }

    @Test func anInvalidClientIsAConfigurationErrorNotASignOut() async {
        let (refresher, _) = refresher(401, #"{"error":"invalid_client"}"#)
        await #expect(throws: ConnectorError.rejected(httpStatus: 401)) { try await refresher.refresh("r") }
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
