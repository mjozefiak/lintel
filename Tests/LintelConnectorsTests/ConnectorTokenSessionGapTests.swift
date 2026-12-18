import Foundation
import LintelKit
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelConnectors

/// What the first version of the session left untested (review rev503b): Disconnect, a late write, a sign-in again as
/// the same account, and a caller that gives up.
@Suite struct ConnectorTokenSessionGapTests {
    static let id = ConnectorID(rawValue: "google")
    static let fresh = StoredTokens(access: "NEW-a", refresh: "NEW-r", account: "new@x")

    /// Answers by token; a refresh waits at a gate and honours cancellation, as `HTTPSConnectorTransport` does.
    final class Fake: ConnectorTransport, TokenRefresher {
        let valid: Mutex<Set<String>>
        let rejected = CountLatch()
        let started = CountLatch()
        let asked = Mutex(0)
        let gate = Latch()
        init(_ valid: Set<String>) { self.valid = Mutex(valid) }
        func send(_ request: ConnectorRequest) async throws(ConnectorError) -> ConnectorResponse {
            let ok = valid.withLock { $0.contains(request.headers["A"] ?? "") }
            if !ok { rejected.increment() }
            return ConnectorResponse(status: ok ? 200 : 401)
        }
        func refresh(_ token: String) async throws(ConnectorError) -> OAuthTokens {
            asked.withLock { $0 += 1 }
            started.increment()
            await gate.wait()
            if Task.isCancelled { throw .timeout }
            return OAuthTokens(access: "OLD2-a", refresh: "OLD2-r", expiresAt: nil, scopes: nil)
        }
    }

    private func make(_ valid: Set<String>) throws -> (FakeKeychain, ConnectorTokenStore, Fake, ConnectorTokenSession) {
        let keychain = FakeKeychain()
        let store = ConnectorTokenStore(keychain: keychain)
        try store.save(StoredTokens(access: "OLD-a", refresh: "OLD-r", account: "old@x"), for: Self.id)
        let fake = Fake(valid)
        return (
            keychain, store, fake, ConnectorTokenSession(id: Self.id, store: store, refresher: fake, transport: fake)
        )
    }

    private static func call(_ session: ConnectorTokenSession) async throws(ConnectorError) -> Int {
        try await session.send {
            ConnectorRequest(method: "GET", url: URL(string: "https://x.example")!, headers: ["A": $0], effect: .read)
        }.status
    }

    @Test func disconnectDeletesTheItemAndStopsUsingTheToken() async throws {
        let (keychain, _, _, session) = try make(["OLD-a"])
        #expect(try await Self.call(session) == 200)
        try await session.disconnect()
        #expect(keychain.items.isEmpty)
        await #expect(throws: ConnectorError.notConnected) { try await Self.call(session) }
    }

    @Test func aFailedDisconnectKeepsARotatedTokenThatIsNotWrittenYet() async throws {
        let (keychain, _, fake, session) = try make(["OLD2-a"])
        fake.gate.open()
        keychain.state.withLock {
            $0.writeFailure = .interactionNotAllowed
            $0.deleteFailure = .interactionNotAllowed
        }
        #expect(try await Self.call(session) == 200)
        await #expect(throws: ConnectorTokenStoreError.unavailable) { try await session.disconnect() }
        keychain.state.withLock { $0.writeFailure = nil }
        #expect(try await Self.call(session) == 200)
        #expect(fake.asked.withLock { $0 } == 1)
    }

    @Test func aLateWriteNeverGoesOverANewerConnection() async throws {
        let (keychain, store, fake, session) = try make(["OLD2-a", "NEW-a"])
        fake.gate.open()
        keychain.state.withLock { $0.writeFailure = .interactionNotAllowed }
        #expect(try await Self.call(session) == 200)
        keychain.state.withLock { $0.writeFailure = nil }
        try store.save(Self.fresh, for: Self.id)
        #expect(try await Self.call(session) == 200)
        #expect(try store.load(Self.id) == Self.fresh)
    }

    @Test func theCallerThatStartedTheRefreshGivesUp() async throws {
        let (_, _, fake, session) = try make(["OLD2-a"])
        let giver = Task { try await Self.call(session) }
        await fake.started.wait(atLeast: 1)
        let stayer = Task { try await Self.call(session) }
        await fake.rejected.wait(atLeast: 2)
        giver.cancel()
        fake.gate.open()
        #expect(try await stayer.value == 200)
        _ = try? await giver.value
    }

    @Test func aRefreshNeverWritesOverANewSignInOfTheSameAccount() async throws {
        let (_, store, fake, session) = try make(["NEW-a", "OLD2-a"])
        let running = Task { try await Self.call(session) }
        await fake.started.wait(atLeast: 1)
        try store.save(StoredTokens(access: "NEW-a", refresh: "NEW-r", account: "old@x"), for: Self.id)
        fake.gate.open()
        _ = try await running.value
        #expect(try store.load(Self.id).refresh == "NEW-r")
    }
}
