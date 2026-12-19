import Foundation
import LintelKit
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelConnectors

/// A server that counts its refresh tokens. `rotates: false` answers a refresh without a refresh token, which RFC 6749
/// (6) allows: the old one stays valid.
private final class SpentServer: TokenRefresher, ConnectorTransport {
    struct State {
        var valid: Set<String> = []
        var live: Set<String> = ["r0"]
        var n = 0
        var used: [String] = []
        var seen: [String] = []
    }

    let state = Mutex(State())
    let rotates: Bool
    let during = Mutex<(@Sendable () async -> Void)?>(nil)

    init(rotates: Bool = true) { self.rotates = rotates }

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
        let answer = state.withLock { state -> OAuthTokens? in
            state.used.append(refreshToken)
            guard state.live.contains(refreshToken) else { return nil }
            state.n += 1
            let access = "a\(state.n)"
            state.valid = [access]
            guard rotates else { return OAuthTokens(access: access, refresh: nil, expiresAt: nil, scopes: nil) }
            state.live = ["r\(state.n)"]
            return OAuthTokens(access: access, refresh: "r\(state.n)", expiresAt: nil, scopes: nil)
        }
        if let hook = during.withLock({ $0 }) { await hook() } else { await Task.yield() }
        guard let answer else { throw .signInExpired }
        return answer
    }

    func expire() { state.withLock { $0.valid = [] } }
    var used: [String] { state.withLock { $0.used } }
}

/// The failure of every single Keychain call is chosen by `rule(operation, index of that operation)`.
private final class ScriptedKeychain: KeychainClient {
    let base = FakeKeychain()
    private let rule = Mutex<(@Sendable (String, Int) -> KeychainError?)?>(nil)
    private let counts = Mutex<[String: Int]>([:])

    func on(_ rule: (@Sendable (String, Int) -> KeychainError?)?) {
        counts.withLock { $0 = [:] }
        base.state.withLock { $0.calls = [] }
        self.rule.withLock { $0 = rule }
    }

    private func check(_ operation: String) throws(KeychainError) {
        let index = counts.withLock { counts -> Int in
            counts[operation, default: 0] += 1
            return counts[operation] ?? 0
        }
        if let failure = rule.withLock({ $0 })?(operation, index) {
            base.state.withLock { $0.calls.append(operation) }
            throw failure
        }
    }

    func readGenericPassword(service: String, account: String) throws(KeychainError) -> Data {
        try check("read")
        return try base.readGenericPassword(service: service, account: account)
    }

    func addGenericPassword(_ data: Data, service: String, account: String) throws(KeychainError) {
        try check("write")
        try base.addGenericPassword(data, service: service, account: account)
    }

    func updateGenericPassword(_ data: Data, service: String, account: String) throws(KeychainError) {
        try check("write")
        try base.updateGenericPassword(data, service: service, account: account)
    }

    func deleteGenericPassword(service: String, account: String) throws(KeychainError) {
        try check("delete")
        try base.deleteGenericPassword(service: service, account: account)
    }
}

private let connectorID = ConnectorID(rawValue: "google")
private let anotherConnection = StoredTokens(access: "NEW-a0", refresh: "NEW-r0", account: "new@x")
private let refusals: [KeychainError] = [.accessDenied, .unexpected(status: -1)]

private struct SpentRig {
    let server: SpentServer
    let keychain = ScriptedKeychain()
    let store: ConnectorTokenStore
    let session: ConnectorTokenSession

    init(rotates: Bool = true) throws {
        server = SpentServer(rotates: rotates)
        store = ConnectorTokenStore(keychain: keychain)
        try store.save(StoredTokens(access: "a0", refresh: "r0", account: "old@x"), for: connectorID)
        session = ConnectorTokenSession(id: connectorID, store: store, refresher: server, transport: server)
        keychain.on(nil)
    }

    /// The refresh token in the Keychain.
    var item: String { (try? store.load(connectorID))?.refresh ?? "none" }

    func count(_ operation: String) -> Int { keychain.base.calls.filter { $0 == operation }.count }

    func call() async -> String {
        do throws(ConnectorError) {
            let url = URL(string: "https://x.example")!
            let response = try await session.send {
                ConnectorRequest(method: "POST", url: url, headers: ["A": $0], effect: .write)
            }
            return "\(response.status)"
        } catch {
            return "\(error)"
        }
    }
}

@Suite struct ConnectorTokenSessionSpentTests {
    /// The server kept the refresh token (no `refresh_token` in the answer): nothing is spent, nothing is deleted.
    @Test(arguments: refusals)
    func aRefreshTokenTheServerKeptIsNotDeleted(_ failure: KeychainError) async throws {
        let rig = try SpentRig(rotates: false)
        rig.keychain.on { operation, index in operation == "write" && index == 1 ? failure : nil }
        #expect(await rig.call() == "notConnected")
        #expect(rig.count("delete") == 0)
        #expect(await !rig.session.needsSignIn)
        #expect(rig.item == "r0")
        #expect(await rig.call() == "200")
    }

    /// An unwritten rotation waits in memory, and the check before the next refresh is refused: the spent token is not
    /// sent again.
    @Test(arguments: refusals)
    func aRefusedCheckWithAnUnwrittenRotationNeverSendsTheSpentToken(_ failure: KeychainError) async throws {
        let rig = try SpentRig()
        rig.keychain.on { operation, _ in operation == "write" ? .interactionNotAllowed : nil }
        #expect(await rig.call() == "200")
        rig.server.expire()
        rig.keychain.on { operation, index in
            guard operation == "read" else { return nil }
            return index < 3 ? .interactionNotAllowed : (index == 3 ? failure : nil)
        }
        for _ in 0..<3 { #expect(await rig.call() == "notConnected") }
        #expect(rig.server.used == ["r0"])
        #expect(await rig.session.needsSignIn)
    }

    /// The read after the answer is refused, and the item is another connection by then: it is not deleted.
    @Test func anotherConnectionIsNotDeleted() async throws {
        let rig = try SpentRig()
        let keychain = rig.keychain
        let store = rig.store
        rig.server.during.withLock {
            $0 = {
                try? store.save(anotherConnection, for: connectorID)
                keychain.on { operation, index in operation == "read" && index == 1 ? .accessDenied : nil }
            }
        }
        _ = await rig.call()
        #expect(rig.item == "NEW-r0")
        #expect(rig.count("delete") == 0)
    }

    /// The deferred write fails with an unknown status.
    @Test func aDeferredWriteWithAnUnknownStatusGivesUp() async throws {
        let rig = try SpentRig()
        rig.keychain.on { operation, _ in operation == "write" ? .interactionNotAllowed : nil }
        _ = await rig.call()
        rig.keychain.on { operation, _ in operation == "write" ? .unexpected(status: -1) : nil }
        rig.server.expire()
        for _ in 0..<3 { #expect(await rig.call() == "notConnected") }
        #expect(rig.server.used == ["r0"])
        #expect(await rig.session.needsSignIn)
    }

    /// The server refuses the old refresh token after a new sign-in: the new connection is not marked.
    @Test func aLateRefusalDoesNotMarkTheNewConnection() async throws {
        let reached = Latch()
        let go = Latch()
        let rig = try SpentRig()
        rig.server.state.withLock { $0.live = [] }
        rig.server.during.withLock {
            $0 = {
                reached.open()
                await go.wait()
            }
        }
        let first = Task { await rig.call() }
        await reached.wait()
        rig.server.state.withLock { $0.valid = ["NEW-a0"] }
        try await rig.session.connect(anotherConnection)
        go.open()
        _ = await first.value
        #expect(await !rig.session.needsSignIn)
        #expect(await rig.call() == "200")
    }

    /// The deferred write is refused and the item cannot be deleted: not even the old access token goes out.
    @Test func nothingOldIsSentAfterADeferredRefusal() async throws {
        let rig = try SpentRig()
        rig.keychain.on { operation, _ in operation == "write" ? .interactionNotAllowed : nil }
        _ = await rig.call()
        let sent = rig.server.state.withLock { $0.seen.count }
        rig.keychain.on { operation, _ in operation == "read" ? nil : .accessDenied }
        #expect(await rig.call() == "notConnected")
        #expect(rig.server.state.withLock { $0.seen.count } == sent)
    }

    /// The server's answer is lost after it rotated (a timeout): the client cannot tell that from a request that never
    /// ran, so each call of the user makes at most one attempt, nothing is retried in the background, and when the
    /// server refuses the old token the call ends and the connection needs a sign-in (owner decision, L0 2026-12-19).
    @Test func aLostAnswerCostsOneAttemptPerCallAndNothingInTheBackground() async throws {
        final class Lossy: TokenRefresher {
            let server: SpentServer
            init(_ server: SpentServer) { self.server = server }
            func refresh(_ refreshToken: String) async throws(ConnectorError) -> OAuthTokens {
                let answer = try await server.refresh(refreshToken)
                if server.used.count == 1 { throw .timeout }
                return answer
            }
        }
        let rig = try SpentRig()
        let session = ConnectorTokenSession(
            id: connectorID, store: rig.store, refresher: Lossy(rig.server), transport: rig.server)
        func call() async -> String {
            do throws(ConnectorError) {
                let url = URL(string: "https://x.example")!
                return
                    "\(try await session.send { ConnectorRequest(method: "POST", url: url, headers: ["A": $0], effect: .write) }.status)"
            } catch { return "\(error)" }
        }
        #expect(await call() == "timeout")
        #expect(rig.server.used == ["r0"])
        // Nothing runs in the background.
        for _ in 0..<200 { await Task.yield() }
        #expect(rig.server.used == ["r0"])
        // The next call of the user: one attempt with the same token, which the server now refuses.
        #expect(await call() == "signInExpired")
        #expect(rig.server.used == ["r0", "r0"])
        #expect(await session.needsSignIn)
        for _ in 0..<200 { await Task.yield() }
        #expect(await call() == "signInExpired")
        #expect(rig.server.used == ["r0", "r0"])
    }
}
