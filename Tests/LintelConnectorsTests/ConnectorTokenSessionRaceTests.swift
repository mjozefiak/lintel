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

    func accept(_ token: String) { state.withLock { _ = $0.valid.insert(token) } }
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

/// Gates only the nth refresh, after the server has answered it.
private final class NthRefreshGate: TokenRefresher {
    let provider: RotatingProvider
    let nth: Int
    let at = Latch()
    let go = Latch()
    private let count = Mutex(0)
    private let hookBox = Mutex<(@Sendable () -> Void)?>(nil)
    var hook: (@Sendable () -> Void)? {
        get { hookBox.withLock { $0 } }
        set { hookBox.withLock { $0 = newValue } }
    }

    init(_ provider: RotatingProvider, nth: Int, hook: (@Sendable () -> Void)? = nil) {
        self.provider = provider
        self.nth = nth
        self.hook = hook
    }

    func refresh(_ refreshToken: String) async throws(ConnectorError) -> OAuthTokens {
        let i = count.withLock { count -> Int in
            count += 1
            return count
        }
        hook?()
        let tokens = try await provider.refresh(refreshToken)
        if i == nth {
            at.open()
            await go.wait()
        }
        return tokens
    }
}

/// Refuses reads: after `failedReadsBeforeUnlock` failed reads of an item it unlocks, as a user does at the prompt.
private final class UnlockingKeychain: KeychainClient {
    let base = FakeKeychain()
    let unlockAfterFailedReads = Mutex(0)

    func readGenericPassword(service: String, account: String) throws(KeychainError) -> Data {
        do {
            return try base.readGenericPassword(service: service, account: account)
        } catch {
            let unlock = unlockAfterFailedReads.withLock { n -> Bool in
                guard n > 0 else { return false }
                n -= 1
                return n == 0
            }
            if unlock {
                base.state.withLock {
                    $0.readFailure = nil
                    $0.writeFailure = nil
                }
            }
            throw error
        }
    }

    func addGenericPassword(_ data: Data, service: String, account: String) throws(KeychainError) {
        try base.addGenericPassword(data, service: service, account: account)
    }

    func updateGenericPassword(_ data: Data, service: String, account: String) throws(KeychainError) {
        try base.updateGenericPassword(data, service: service, account: account)
    }

    func deleteGenericPassword(service: String, account: String) throws(KeychainError) {
        try base.deleteGenericPassword(service: service, account: account)
    }
}

private func lock(_ keychain: FakeKeychain, _ failure: KeychainError?, read: Bool = true, write: Bool = true) {
    keychain.state.withLock {
        $0.readFailure = read ? failure : nil
        $0.writeFailure = write ? failure : nil
    }
}

private func oldTokens(account: String? = "old@x") -> StoredTokens {
    StoredTokens(access: "OLD-a0", refresh: "OLD-r0", account: account)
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
        #expect(!provider.used.contains("OLD-r0"), "the old refresh token was used after \(how)")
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

    // MARK: Review rev503e

    /// The first rotation could not be written; the second refresh runs while another call writes the first one. The
    /// newest refresh token must reach the Keychain, not the one the first refresh found there.
    @Test(arguments: ["old@x", nil])
    func aRotationAnotherCallWritesMeanwhileDoesNotLoseTheNewestRefreshToken(_ account: String?) async throws {
        let provider = RotatingProvider(valid: [], refresh: ["OLD-r0": "OLD"])
        let gate = NthRefreshGate(provider, nth: 2)
        let keychain = FakeKeychain()
        let store = ConnectorTokenStore(keychain: keychain)
        try store.save(oldTokens(account: account), for: connector)
        let session = ConnectorTokenSession(id: connector, store: store, refresher: gate, transport: provider)
        lock(keychain, .interactionNotAllowed, read: false)
        #expect(await send(session) == "200")
        provider.expire("OLD")
        let second = Task { await send(session) }
        await gate.at.wait()
        lock(keychain, nil)
        let other = Task { await send(session) }
        // The other call writes the first rotation (its flush) while the second refresh waits.
        try await waitUntilWritten(store)
        gate.go.open()
        _ = await second.value
        _ = await other.value
        #expect(await send(session) == "200")
        #expect(try store.load(connector).refresh != "OLD-r0")
        #expect(provider.used.count == Set(provider.used).count, "a refresh token was used twice")
    }

    /// The same, with a Keychain that is locked completely and unlocked between the two reads of a refresh.
    @Test func aKeychainUnlockedBetweenTwoReadsOfARefreshDoesNotLoseTheNewestRefreshToken() async throws {
        let provider = RotatingProvider(valid: [], refresh: ["OLD-r0": "OLD"])
        let gate = NthRefreshGate(provider, nth: 2)
        let keychain = UnlockingKeychain()
        let store = ConnectorTokenStore(keychain: keychain)
        try store.save(oldTokens(), for: connector)
        let session = ConnectorTokenSession(id: connector, store: store, refresher: gate, transport: provider)
        // The first refresh locks the Keychain completely right after the server answered.
        gate.hook = { lock(keychain.base, .interactionNotAllowed) }
        #expect(await send(session) == "200")
        gate.hook = nil
        provider.expire("OLD")
        keychain.unlockAfterFailedReads.withLock { $0 = 2 }
        let second = Task { await send(session) }
        await gate.at.wait()
        let other = Task { await send(session) }
        try await waitUntilWritten(store)
        gate.go.open()
        _ = await second.value
        _ = await other.value
        #expect(await send(session) == "200")
        #expect(provider.used.count == Set(provider.used).count, "a refresh token was used twice")
    }

    /// The item was replaced behind the session's back before its refresh starts (not during it).
    @Test(arguments: ["old@x", nil])
    func anItemReplacedBeforeTheRefreshEndsTheCallAndIsUsedFromThenOn(_ account: String?) async throws {
        let provider = RotatingProvider(
            valid: ["OLD-a0", "NEW-a0"], refresh: ["OLD-r0": "OLD", "NEW-r0": "NEW"])
        let keychain = FakeKeychain()
        let store = ConnectorTokenStore(keychain: keychain)
        try store.save(oldTokens(account: account), for: connector)
        let session = ConnectorTokenSession(id: connector, store: store, refresher: provider, transport: provider)
        _ = await send(session)
        try store.save(
            StoredTokens(access: "NEW-a0", refresh: "NEW-r0", account: account == nil ? nil : "new@x"), for: connector)
        provider.expire("OLD")
        #expect(await send(session) == "notConnected")
        #expect(await send(session) == "200")
        #expect(provider.used.isEmpty)
        #expect(provider.seen.last == "NEW-a0")
    }

    /// Rows 3 and 4 of the table: the refusal comes with the write, after the server rotated. The call ends
    /// `notConnected`, and nothing is retried.
    @Test(arguments: [KeychainError.accessDenied, .unexpected(status: -1)])
    func aRefusedWriteAfterTheRotationEndsTheCall(_ failure: KeychainError) async throws {
        let provider = RotatingProvider(valid: [], refresh: ["OLD-r0": "OLD"])
        let keychain = FakeKeychain()
        let store = ConnectorTokenStore(keychain: keychain)
        try store.save(oldTokens(), for: connector)
        let session = ConnectorTokenSession(id: connector, store: store, refresher: provider, transport: provider)
        lock(keychain, failure, read: false)
        #expect(await send(session) == "notConnected")
        #expect(provider.seen == ["OLD-a0"])
    }

    /// One refused call asks the Keychain once, so the user sees one prompt.
    @Test(arguments: [KeychainError.accessDenied, .unexpected(status: -1)])
    func oneRefusedCallReadsTheKeychainOnce(_ failure: KeychainError) async throws {
        let provider = RotatingProvider(valid: ["OLD-a0"], refresh: ["OLD-r0": "OLD"])
        let keychain = FakeKeychain()
        let store = ConnectorTokenStore(keychain: keychain)
        try store.save(oldTokens(), for: connector)
        let session = ConnectorTokenSession(id: connector, store: store, refresher: provider, transport: provider)
        _ = await send(session)
        provider.expire("OLD")
        lock(keychain, failure)
        keychain.state.withLock { $0.calls = [] }
        #expect(await send(session) == "notConnected")
        #expect(keychain.calls == ["read"])
    }
}

// MARK: A spent refresh token is never sent twice (owner decision L0, 2026-12-19)

extension ConnectorTokenSessionRaceTests {
    private func spentFixture(
        failure: KeychainError, deleteFailure: KeychainError? = nil
    ) throws -> (RotatingProvider, FakeKeychain, ConnectorTokenStore, ConnectorTokenSession) {
        let provider = RotatingProvider(valid: [], refresh: ["OLD-r0": "OLD"])
        let keychain = FakeKeychain()
        let store = ConnectorTokenStore(keychain: keychain)
        try store.save(oldTokens(), for: connector)
        let session = ConnectorTokenSession(id: connector, store: store, refresher: provider, transport: provider)
        keychain.state.withLock {
            $0.writeFailure = failure
            $0.deleteFailure = deleteFailure
        }
        return (provider, keychain, store, session)
    }

    /// The server rotated the token and the new one cannot be written: the spent one is sent once, the item with it is
    /// deleted (tried once), the connection needs a new sign-in, and no call in the session asks the server again.
    @Test(arguments: [KeychainError.accessDenied, .unexpected(status: -1)])
    func aRefusedWriteAfterTheRotationNeverSendsTheSpentTokenAgain(_ failure: KeychainError) async throws {
        let (provider, keychain, store, session) = try spentFixture(failure: failure)
        keychain.state.withLock { $0.deleteFailure = nil }
        #expect(await send(session) == "notConnected")
        #expect(await session.needsSignIn)
        for _ in 0..<3 { #expect(await send(session) == "notConnected") }
        #expect(provider.used == ["OLD-r0"])
        #expect(keychain.calls.filter { $0 == "delete" }.count == 1)
        #expect(throws: ConnectorTokenStoreError.notFound) { try store.load(connector) }
    }

    /// When the spent item cannot be deleted either, the state stays in memory and the delete is not tried again.
    @Test func aSpentItemThatCannotBeDeletedIsTriedOnceAndTheStateStaysInMemory() async throws {
        let (provider, keychain, store, session) = try spentFixture(
            failure: .accessDenied, deleteFailure: .accessDenied)
        #expect(await send(session) == "notConnected")
        for _ in 0..<3 { #expect(await send(session) == "notConnected") }
        #expect(provider.used == ["OLD-r0"])
        #expect(keychain.calls.filter { $0 == "delete" }.count == 1)
        #expect(await session.needsSignIn)
        #expect(try store.load(connector).refresh == "OLD-r0")
    }

    /// The same for a deferred write (the first rotation waited in memory while the Keychain was locked).
    @Test func aDeferredWriteThatIsRefusedNeverSendsTheSpentTokenAgain() async throws {
        let (provider, keychain, store, session) = try spentFixture(failure: .interactionNotAllowed)
        // Locked for writes: the rotation is used from memory.
        #expect(await send(session) == "200")
        #expect(await !session.needsSignIn)
        keychain.state.withLock { $0.writeFailure = .accessDenied }
        provider.expire("OLD")
        #expect(await send(session) == "notConnected")
        #expect(await session.needsSignIn)
        for _ in 0..<3 { #expect(await send(session) == "notConnected") }
        #expect(provider.used == ["OLD-r0"])
        #expect(keychain.calls.filter { $0 == "delete" }.count == 1)
        #expect(throws: ConnectorTokenStoreError.notFound) { try store.load(connector) }
    }

    /// A locked Keychain is not a refusal: nothing is spent, nothing is deleted, and the connection needs no sign-in.
    @Test func aLockedKeychainMarksNoSignIn() async throws {
        let (provider, keychain, _, session) = try spentFixture(failure: .interactionNotAllowed)
        #expect(await send(session) == "200")
        #expect(await !session.needsSignIn)
        #expect(!keychain.calls.contains("delete"))
        #expect(provider.used == ["OLD-r0"])
    }

    /// The next launch with an old item: the server refuses the refresh token once, the call and all that follow end
    /// without asking again, and the connection needs a new sign-in. A new sign-in works again.
    @Test func aRefreshTokenTheServerRefusesIsAskedOnceAndTheConnectionNeedsASignIn() async throws {
        let provider = RotatingProvider(valid: [], refresh: [:])
        let keychain = FakeKeychain()
        let store = ConnectorTokenStore(keychain: keychain)
        try store.save(oldTokens(), for: connector)
        let session = ConnectorTokenSession(id: connector, store: store, refresher: provider, transport: provider)
        #expect(await send(session) == "signInExpired")
        #expect(await session.needsSignIn)
        for _ in 0..<3 { #expect(await send(session) == "signInExpired") }
        #expect(provider.used == ["OLD-r0"])
        #expect(!keychain.calls.contains("delete"))
        provider.accept("NEW-a0")
        try await session.connect(StoredTokens(access: "NEW-a0", refresh: "NEW-r0", account: "old@x"))
        #expect(await !session.needsSignIn)
        #expect(await send(session) == "200")
    }
}

/// Waits until the item no longer holds the first refresh token (another call wrote the rotation), or fails.
private func waitUntilWritten(_ store: ConnectorTokenStore) async throws {
    for _ in 0..<100_000 {
        if try store.load(connector).refresh != "OLD-r0" { return }
        await Task.yield()
    }
    Issue.record("the rotation was never written")
}
