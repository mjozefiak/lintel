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
        /// How many times a refresh token that was no longer live reached the server.
        var reuse = 0
    }

    let state = Mutex(State())
    /// Whether the nth refresh (1 based) answers with a new refresh token: RFC 6749 (6) leaves it to the server.
    let rotates: @Sendable (Int) -> Bool
    let during = Mutex<(@Sendable (Int) async -> Void)?>(nil)

    init(rotates: Bool = true) { self.rotates = { _ in rotates } }
    init(rotates: @escaping @Sendable (Int) -> Bool) { self.rotates = rotates }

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
        let (index, answer) = state.withLock { state -> (Int, OAuthTokens?) in
            state.used.append(refreshToken)
            let index = state.used.count
            guard state.live.contains(refreshToken) else {
                state.reuse += 1
                return (index, nil)
            }
            state.n += 1
            let access = "a\(state.n)"
            state.valid = [access]
            guard rotates(index) else {
                return (index, OAuthTokens(access: access, refresh: nil, expiresAt: nil, scopes: nil))
            }
            state.live = ["r\(state.n)"]
            return (index, OAuthTokens(access: access, refresh: "r\(state.n)", expiresAt: nil, scopes: nil))
        }
        if let hook = during.withLock({ $0 }) { await hook(index) } else { await Task.yield() }
        guard let answer else { throw .signInExpired }
        return answer
    }

    func expire() { state.withLock { $0.valid = [] } }
    var used: [String] { state.withLock { $0.used } }
    var reuse: Int { state.withLock { $0.reuse } }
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
        try self.init(server: SpentServer(rotates: rotates))
    }

    init(server: SpentServer) throws {
        self.server = server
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
            $0 = { _ in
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
            $0 = { _ in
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
    /// server refuses the old token the call ends and the connection needs a sign-in (technical, L0 2026-12-19).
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

    /// A server that rotates only at times (RFC 6749, 6): the first refresh keeps the refresh token and its write waits
    /// (locked), the second one rotates, and while its answer is on the way another call's late write is refused. The
    /// refresh writes what waits itself and gives up itself: the spent token is sent once.
    @Test(arguments: refusals)
    func aLateWriteRefusedWhileARefreshRunsNeverSendsASpentToken(_ failure: KeychainError) async throws {
        let reached = Latch()
        let go = Latch()
        let rig = try SpentRig(server: SpentServer(rotates: { $0 == 2 }))
        rig.keychain.on { operation, _ in operation == "write" ? .interactionNotAllowed : nil }
        _ = await rig.call()
        rig.server.expire()
        rig.server.during.withLock {
            $0 = { index in
                guard index == 2 else { return }
                reached.open()
                await go.wait()
            }
        }
        let second = Task { await rig.call() }
        await reached.wait()
        rig.keychain.on { operation, index in operation == "write" && index == 1 ? failure : nil }
        let third = Task { await rig.call() }
        for _ in 0..<500 { await Task.yield() }
        go.open()
        _ = await second.value
        _ = await third.value
        _ = await rig.call()
        #expect(rig.server.reuse == 0, "a spent refresh token was sent")
    }

    /// A refused read is asked once per call, in each of the four places that read: nothing is read, or deleted, after
    /// the refusal (a second read is a second prompt).
    @Test(arguments: refusals)
    func aRefusedReadIsAskedOncePerCall(_ failure: KeychainError) async throws {
        // 1. The check before a refresh.
        let first = try SpentRig()
        first.server.state.withLock { $0.valid = ["a0"] }
        #expect(await first.call() == "200")
        first.server.expire()
        first.keychain.on { operation, _ in operation == "read" ? failure : nil }
        #expect(await first.call() == "notConnected")
        #expect(first.count("read") == 1)
        #expect(first.count("delete") == 0)

        // 2. The check after the server answered (a rotation to write).
        let second = try SpentRig()
        let keychain = second.keychain
        second.server.during.withLock {
            $0 = { _ in keychain.on { operation, _ in operation == "read" ? failure : nil } }
        }
        #expect(await second.call() == "notConnected")
        #expect(second.count("read") == 1)
        #expect(second.count("delete") == 0)
        #expect(await second.session.needsSignIn)

        // 3. The write that waited in memory is tried first in a call.
        let third = try SpentRig()
        third.keychain.on { operation, _ in operation == "write" ? .interactionNotAllowed : nil }
        #expect(await third.call() == "200")
        third.server.expire()
        third.keychain.on { operation, _ in operation == "read" ? failure : nil }
        #expect(await third.call() == "notConnected")
        #expect(third.count("read") == 1)
        #expect(third.count("delete") == 0)
        #expect(await third.session.needsSignIn)

        // 4. The check before a refresh while a rotation waits: the lock lets the flushes pass and the check is refused.
        let fourth = try SpentRig()
        fourth.keychain.on { operation, _ in operation == "write" ? .interactionNotAllowed : nil }
        #expect(await fourth.call() == "200")
        fourth.server.expire()
        fourth.keychain.on { operation, index in
            guard operation == "read" else { return nil }
            return index < 3 ? .interactionNotAllowed : failure
        }
        #expect(await fourth.call() == "notConnected")
        #expect(fourth.count("read") == 3)
        #expect(fourth.count("delete") == 0)
        #expect(await fourth.session.needsSignIn)
    }
}
