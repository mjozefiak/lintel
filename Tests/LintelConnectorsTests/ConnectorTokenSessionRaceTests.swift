import Foundation
import LintelKit
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelConnectors

/// A strictly rotating provider: a refresh token works once, and an access token belongs to its account (the prefix
/// of its name), so what the session sends tells whose it was.
private final class RotatingProvider: TokenRefresher, ConnectorTransport {
    struct State {
        var valid: Set<String>
        var refresh: [String: String]
        var n = 0
        var seen: [String] = []
        var used: [String] = []
    }

    private let state: Mutex<State>
    private let gate: Latch?
    let started = CountLatch()

    init(valid: Set<String>, refresh: [String: String], gate: Latch? = nil) {
        state = Mutex(State(valid: valid, refresh: refresh))
        self.gate = gate
    }

    func send(_ request: ConnectorRequest) async throws(ConnectorError) -> ConnectorResponse {
        let token = request.headers["A"] ?? ""
        await Task.yield()
        let ok = state.withLock { state -> Bool in
            state.seen.append(token)
            return state.valid.contains(token)
        }
        return ConnectorResponse(status: ok ? 200 : 401)
    }

    func refresh(_ refreshToken: String) async throws(ConnectorError) -> OAuthTokens {
        let tokens = state.withLock { state -> OAuthTokens? in
            state.used.append(refreshToken)
            guard let account = state.refresh.removeValue(forKey: refreshToken) else { return nil }
            state.n += 1
            let access = "\(account)-a\(state.n)"
            let refresh = "\(account)-r\(state.n)"
            state.refresh[refresh] = account
            state.valid = state.valid.filter { !$0.hasPrefix(account) }
            state.valid.insert(access)
            return OAuthTokens(access: access, refresh: refresh, expiresAt: nil, scopes: nil)
        }
        started.increment()
        if let gate { await gate.wait() } else { await Task.yield() }
        guard let tokens else { throw .signInExpired }
        return tokens
    }

    func expire(_ account: String) { state.withLock { $0.valid = $0.valid.filter { !$0.hasPrefix(account) } } }
    var seen: [String] { state.withLock { $0.seen } }
    var used: [String] { state.withLock { $0.used } }
}

private let connector = ConnectorID(rawValue: "google")
private let newConnection = StoredTokens(access: "NEW-a0", refresh: "NEW-r0", account: "new@x")

private func send(_ session: ConnectorTokenSession) async -> String {
    do throws(ConnectorError) {
        let url = URL(string: "https://x.example")!
        return
            "\(try await session.send { ConnectorRequest(method: "POST", url: url, headers: ["A": $0], effect: .write) }.status)"
    } catch {
        return "\(error)"
    }
}

/// A keychain with hooks that run inside a call, on the session's own actor.
private final class HookedKeychain: KeychainClient {
    let base = FakeKeychain()
    let afterUpdate = Mutex<(@Sendable () -> Void)?>(nil)

    func readGenericPassword(service: String, account: String) throws(KeychainError) -> Data {
        try base.readGenericPassword(service: service, account: account)
    }

    func addGenericPassword(_ data: Data, service: String, account: String) throws(KeychainError) {
        try base.addGenericPassword(data, service: service, account: account)
    }

    func updateGenericPassword(_ data: Data, service: String, account: String) throws(KeychainError) {
        try base.updateGenericPassword(data, service: service, account: account)
        let hook = afterUpdate.withLock { hook -> (@Sendable () -> Void)? in
            defer { hook = nil }
            return hook
        }
        hook?()
    }

    func deleteGenericPassword(service: String, account: String) throws(KeychainError) {
        try base.deleteGenericPassword(service: service, account: account)
    }

    func lock() {
        base.state.withLock {
            $0.readFailure = .interactionNotAllowed
            $0.writeFailure = .interactionNotAllowed
        }
    }

    func unlock() {
        base.state.withLock {
            $0.readFailure = nil
            $0.writeFailure = nil
        }
    }
}

/// Runs a step inside the refresh, before the answer.
private final class SteppedRefresher: TokenRefresher {
    let provider: RotatingProvider
    let step = Mutex<(@Sendable () -> Void)?>(nil)
    init(_ provider: RotatingProvider) { self.provider = provider }

    func refresh(_ refreshToken: String) async throws(ConnectorError) -> OAuthTokens {
        step.withLock { $0 }?()
        return try await provider.refresh(refreshToken)
    }
}

/// Holds the session of a test and a hook for the clock it asks.
private final class Box: Sendable {
    let session = Mutex<ConnectorTokenSession?>(nil)
    let hook = Mutex<(@Sendable () -> Void)?>(nil)

    func now() -> Date {
        let hook = hook.withLock { hook -> (@Sendable () -> Void)? in
            defer { hook = nil }
            return hook
        }
        hook?()
        return Date()
    }
}

/// The windows between "the session reads the tokens" and "the refresh runs", and between the answer and the call that
/// goes on (reviews rev503d and the Codex pass): a sign-in again or a Disconnect in them must be seen by the call.
@Suite struct ConnectorTokenSessionRaceTests {
    enum How: CaseIterable, CustomStringConvertible {
        case connect, disconnect
        var description: String { self == .connect ? "connect" : "disconnect" }
    }

    /// Runs at once up to its first suspension, so the job is queued on the actor before this returns.
    fileprivate static func queue(_ how: How, on box: Box) {
        guard let session = box.session.withLock({ $0 }) else { return }
        _ = Task.immediate {
            switch how {
            case .connect: try? await session.connect(newConnection)
            case .disconnect: try? await session.disconnect()
            }
        }
    }

    private static func old(expired: Bool, account: String? = "old@x") -> StoredTokens {
        StoredTokens(access: "OLD-a0", refresh: "OLD-r0", expiresAt: expired ? .distantPast : nil, account: account)
    }

    @Test(arguments: How.allCases, [true, false])
    func aConnectionReplacedBeforeTheRefreshRunsIsNeverUsedAgain(_ how: How, _ locks: Bool) async throws {
        let provider = RotatingProvider(
            valid: ["NEW-a0"], refresh: ["OLD-r0": "OLD", "NEW-r0": "NEW"])
        let keychain = HookedKeychain()
        let box = Box()
        let store = ConnectorTokenStore(keychain: keychain)
        try store.save(Self.old(expired: true), for: connector)
        let refresher = SteppedRefresher(provider)
        if locks { refresher.step.withLock { $0 = { keychain.lock() } } }
        let session = ConnectorTokenSession(
            id: connector, store: store, refresher: refresher, transport: provider, now: { box.now() })
        box.session.withLock { $0 = session }
        // The replacement gets between the session reading the tokens and the refresh task starting.
        box.hook.withLock { $0 = { Self.queue(how, on: box) } }
        let first = await send(session)
        let next = await send(session)
        let sent = provider.seen
        keychain.unlock()
        _ = await send(session)
        #expect(first == "notConnected")
        // Nothing of the old connection went out after the replacement, locked or not.
        #expect(!sent.contains { $0.hasPrefix("OLD") }, "a call used the old account after \(how): \(sent)")
        if how == .disconnect {
            #expect(next == "notConnected")
        } else if !locks {
            #expect(next == "200")
        }
    }

    @Test(arguments: How.allCases, ["old@x", nil])
    func aWriteWaitingForASharedRefreshEndsWhenTheConnectionIsReplaced(_ how: How, _ account: String?) async throws {
        let provider = RotatingProvider(
            valid: ["NEW-a0"], refresh: ["OLD-r0": "OLD", "NEW-r0": "NEW"])
        let keychain = HookedKeychain()
        let box = Box()
        let store = ConnectorTokenStore(keychain: keychain)
        try store.save(Self.old(expired: false, account: account), for: connector)
        let session = ConnectorTokenSession(id: connector, store: store, refresher: provider, transport: provider)
        box.session.withLock { $0 = session }
        // The replacement runs right after the refresh wrote its answer, before the waiting call goes on.
        keychain.afterUpdate.withLock { $0 = { Self.queue(how, on: box) } }
        _ = await send(session)
        #expect(!provider.seen.contains("OLD-a1"), "a write went out with the old token after \(how)")
    }

    @Test func aSignInAgainDuringARefreshThenALockedKeychainEndsTheOldCall() async throws {
        let gate = Latch()
        let provider = RotatingProvider(
            valid: ["NEW-a0"], refresh: ["OLD-r0": "OLD", "NEW-r0": "NEW"], gate: gate)
        let keychain = FakeKeychain()
        let store = ConnectorTokenStore(keychain: keychain)
        try store.save(StoredTokens(access: "OLD-a0", refresh: "OLD-r0", account: "old@x"), for: connector)
        let session = ConnectorTokenSession(id: connector, store: store, refresher: provider, transport: provider)
        let call = Task { await send(session) }
        await provider.started.wait(atLeast: 1)
        try await session.connect(newConnection)
        keychain.state.withLock {
            $0.readFailure = .interactionNotAllowed
            $0.writeFailure = .interactionNotAllowed
        }
        gate.open()
        #expect(await call.value == "notConnected")
        // The new connection is used from memory, and no old token went out for the call that ended.
        #expect(await send(session) == "200")
        #expect(provider.seen == ["OLD-a0", "NEW-a0"])
    }

    @Test func aLateWriteAndACallInFlightEndsTheCallOfTheOldConnection() async throws {
        final class Held: ConnectorTransport {
            let inner: RotatingProvider
            let at = Latch()
            let go = Latch()
            let hold = Mutex(false)
            init(_ inner: RotatingProvider) { self.inner = inner }
            func send(_ request: ConnectorRequest) async throws(ConnectorError) -> ConnectorResponse {
                if hold.withLock({ hold in
                    defer { hold = false }
                    return hold
                }) {
                    at.open()
                    await go.wait()
                }
                return try await inner.send(request)
            }
        }
        let provider = RotatingProvider(
            valid: ["NEW-a0"], refresh: ["OLD-r0": "OLD", "NEW-r0": "NEW"])
        let transport = Held(provider)
        let keychain = FakeKeychain()
        let store = ConnectorTokenStore(keychain: keychain)
        try store.save(StoredTokens(access: "OLD-a0", refresh: "OLD-r0"), for: connector)
        let session = ConnectorTokenSession(
            id: connector, store: store, refresher: provider, transport: transport)
        keychain.state.withLock { $0.writeFailure = .interactionNotAllowed }
        #expect(await send(session) == "200")
        transport.hold.withLock { $0 = true }
        let inFlight = Task { await send(session) }
        await transport.at.wait()
        provider.expire("OLD")
        keychain.state.withLock { $0.writeFailure = nil }
        // Another connection, without an address, appears while the old write is at the server.
        try store.save(StoredTokens(access: "NEW-a0", refresh: "NEW-r0"), for: connector)
        #expect(await send(session) == "200")
        transport.go.open()
        #expect(await inFlight.value == "notConnected")
        #expect(provider.seen.filter { $0 == "NEW-a0" }.count == 1)
    }

    @Test func aRefreshKeepsItsNewTokensAfterAConnectWhateverTheFractionOfTheExpiry() async throws {
        // What the session holds came from `connect`, not from the Keychain, so it still has the exact fraction.
        var lost = 0
        for _ in 0..<300 {
            let provider = RotatingProvider(valid: [], refresh: ["OLD-r0": "OLD"])
            let store = ConnectorTokenStore(keychain: FakeKeychain())
            let session = ConnectorTokenSession(
                id: connector, store: store, refresher: provider, transport: provider)
            try await session.connect(
                StoredTokens(
                    access: "OLD-a0", refresh: "OLD-r0",
                    expiresAt: Date().addingTimeInterval(.random(in: 1000...5000)), account: "old@x"))
            _ = await send(session)
            if try store.load(connector).refresh != "OLD-r1" { lost += 1 }
        }
        #expect(lost == 0)
    }
}
