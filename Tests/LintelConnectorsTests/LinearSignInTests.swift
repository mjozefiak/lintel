import Foundation
import LintelKit
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelConnectors

/// What a sign-in to Linear that did not work, and a disconnect the Keychain refused, leave in the Keychain and ask of
/// Linear: over the released connector, a server and a browser of the test's own and a Keychain in memory. Every
/// account, team and token is invented.
@Suite(.timeLimit(.minutes(1))) struct LinearSignInTests {
    enum Before: CaseIterable, Sendable {
        case nothing, sameAccount, anotherAccount
    }

    static let failures: [KeychainError] = [.interactionNotAllowed, .accessDenied, .unexpected(status: -1)]

    // MARK: A disconnect the Keychain does not finish

    /// Whatever the Keychain keeps, the row does not say "Not connected" over an account or a team that is still there.
    @Test(arguments: [TrialSettingsStore.service, ConnectorTokenStore.service], failures)
    func aDisconnectTheKeychainRefusesKeepsTheConnection(_ service: String, _ failure: KeychainError) async throws {
        let rig = SignInRig()
        try await rig.prepare(.sameAccount)
        let kept = try rig.contents()

        rig.keychain.refuses(service, failure)
        await rig.linear.disconnect()
        #expect(await rig.address() == SignInRig.ann)
        #expect(rig.linear.pickedTeam?.id == SignInRig.team)
        #expect(try rig.contents() == kept)

        rig.keychain.takesEverything()
        await rig.linear.disconnect()
        #expect(await rig.linear.status() == .notConnected)
        #expect(!rig.holds("ann@") && !rig.holds("proba") && !rig.holds("refresh-") && !rig.holds(SignInRig.team))
    }

    // MARK: Which keys a disconnect gives back

    /// A rotation the Keychain did not take yet is newer than its item: that one is given back.
    @Test func aRotationThatWaitsInMemoryIsTheOneGivenBack() async throws {
        let rig = SignInRig()
        try rig.environment.tokens.save(
            StoredTokens(access: "access-0", refresh: "refresh-0", expiresAt: .distantPast, account: SignInRig.ann),
            for: LinearConnector.descriptor.id)
        rig.keychain.refuses(ConnectorTokenStore.service, .interactionNotAllowed)
        _ = try await rig.linear.trialTargets()

        await rig.linear.disconnect()

        #expect(rig.server.revoked == ["refresh-1"])
    }

    /// Signed in again over a working connection: only the newest keys are given back, also where the Keychain cannot
    /// be read any more.
    @Test(arguments: [false, true])
    func theKeysOfAnOlderSignInAreNotGivenBack(_ isReadRefused: Bool) async throws {
        let rig = SignInRig()
        try await rig.prepare(.sameAccount)
        _ = try await rig.linear.connect()
        #expect(rig.server.issued == 2 && rig.server.revoked.isEmpty)
        if isReadRefused {
            rig.keychain.base.state.withLock { $0.readFailure = .accessDenied }
        }

        await rig.linear.disconnect()

        #expect(rig.server.revoked == ["refresh-2"])
    }

    /// An item somebody else wrote is newer than what is held: the Keychain's word counts.
    @Test func anItemNewerThanWhatIsHeldIsTheOneGivenBack() async throws {
        let rig = SignInRig()
        try await rig.prepare(.sameAccount)
        try rig.environment.tokens.save(
            StoredTokens(access: "access-9", refresh: "refresh-9", account: SignInRig.ann),
            for: LinearConnector.descriptor.id)

        await rig.linear.disconnect()

        #expect(rig.server.revoked == ["refresh-9"])
    }

    // MARK: A sign-in that does not get to the Keychain

    /// "Cancel" while Linear is asked, over a server that refuses a cancelled task.
    @Test(arguments: ["grant_type=authorization_code", "query Viewer"])
    func aCancelGivesTheKeysBack(_ marker: String) async throws {
        let rig = SignInRig()
        let linear = rig.linear
        let started = Latch()
        let running = Mutex<Task<ConnectorError?, Never>?>(nil)
        rig.server.during(marker) {
            await started.wait()
            running.withLock { $0?.cancel() }
        }
        let task = Task {
            await connectorError { () throws(ConnectorError) in _ = try await linear.connect() }
        }
        running.withLock { $0 = task }
        started.open()

        #expect(await task.value == .notConnected || marker == "query Viewer")
        await rig.server.revocations.wait(atLeast: 1)
        #expect(rig.server.issued == 1 && rig.server.revoked == ["refresh-1"])
        #expect(rig.keychain.base.items.isEmpty)
    }

    /// Linear confirmed the sign-in and then could not say whose it is.
    @Test(arguments: Before.allCases)
    func anAccountThatCannotBeReadGivesTheKeysBack(_ before: Before) async throws {
        let rig = SignInRig()
        try await rig.prepare(before)
        let kept = try rig.contents()
        rig.server.failsTheAccount()
        await #expect(throws: ConnectorError.self) { try await rig.linear.connect() }
        await rig.server.revocations.wait(atLeast: 1)
        #expect(rig.server.revoked == ["refresh-\(rig.server.issued)"])
        #expect(try rig.contents() == kept)
    }

    @Test func aSignInThatWorksRevokesNothing() async throws {
        let rig = SignInRig()
        try await rig.prepare(.sameAccount)
        _ = try await rig.linear.connect()
        #expect(rig.server.issued == 2 && rig.server.revoked.isEmpty)
    }

    // MARK: A Keychain that does not take the keys

    @Test(arguments: Before.allCases, failures)
    func keysTheKeychainDoesNotTakeLeaveWhatWasThere(_ before: Before, _ failure: KeychainError) async throws {
        let rig = SignInRig()
        try await rig.prepare(before)
        let kept = try rig.contents()

        rig.keychain.refuses(ConnectorTokenStore.service, failure)
        await #expect(throws: ConnectorError.signInNotSaved(accountMayRemain: false)) {
            try await rig.linear.connect()
        }

        #expect(try rig.contents() == kept)
        #expect(!rig.holds("bob@"), "nothing of the account that was not connected")
        #expect(!rig.holds(rig.server.lastIssued), "nor of its keys")
        // The keys of this sign-in are given back, and only they: those of the connection that was there still work.
        await rig.server.revocations.wait(atLeast: 1)
        #expect(rig.server.revoked == ["refresh-\(rig.server.issued)"])
        if before == .nothing {
            #expect(rig.keychain.base.items.isEmpty, "an item that was not there is gone again")
            #expect(!rig.holds("ann@") && !rig.holds("proba"))
            #expect(await rig.linear.status() == .notConnected)
        } else {
            #expect(await rig.address() == SignInRig.ann)
            #expect(rig.linear.pickedTeam?.id == SignInRig.team)
        }
    }

    /// The same with an item of the settings that was there before and named no account: its typed client id stays.
    @Test func aTypedClientIDStaysAndNoAccountDoes() async throws {
        let rig = SignInRig(isTyped: true)
        try rig.environment.trialSettings.save(
            fields: [LinearConnector.clientIDField: "client-typed"], for: LinearConnector.descriptor.id)
        rig.keychain.refuses(ConnectorTokenStore.service, .interactionNotAllowed)
        await #expect(throws: ConnectorError.self) { try await rig.linear.connect() }
        #expect(rig.holds("client-typed"))
        #expect(!rig.holds("ann@") && !rig.holds("proba"))
    }

    /// The account cannot be taken back either: the team of one account never stands beside another one's name.
    @Test(arguments: Before.allCases, failures)
    func whereTheAccountStaysNoTeamStaysWithIt(_ before: Before, _ failure: KeychainError) async throws {
        let rig = SignInRig()
        try await rig.prepare(before)

        rig.keychain.refuses(ConnectorTokenStore.service, failure, andThenTheSettingsToo: true)
        // With the same account nothing was changed before the keys, so nothing is left to take back.
        await #expect(throws: ConnectorError.signInNotSaved(accountMayRemain: before != .sameAccount)) {
            try await rig.linear.connect()
        }

        let targets = rig.environment.trialSettings.targets(for: LinearConnector.descriptor.id)
        if before == .sameAccount {
            // Nothing of the account and the team changed, so there was nothing to take back.
            #expect(targets == [.team: SignInRig.team])
        } else {
            #expect(targets.isEmpty)
            #expect(rig.linear.pickedTeam == nil)
        }
        #expect(!rig.holds(rig.server.lastIssued))
    }
}

/// A released Linear: a server that gives a new pair of keys at every code trade, a browser that comes back with a code
/// and a Keychain in memory.
final class SignInRig: Sendable {
    static let ann = "ann@example.com · proba"
    static let team = "team-test"

    let keychain = RefusingKeychain()
    let server = SignInServer()
    private let network: ConnectorNetwork

    /// - Parameter isTyped: a trial's client id, typed by hand, in place of the released one.
    init(isTyped: Bool = false) {
        let server = server
        network = ConnectorNetwork(
            keychain: keychain, admitted: [LinearConnector.descriptor.id], makeTransport: { _ in server },
            openBrowser: { await server.browse($0) },
            linear: isTyped ? .typed : .released(clientID: "lintel-client"))
    }

    var environment: ConnectorEnvironment {
        ConnectorEnvironment(
            mail: FakeMailComposer(), calendar: FakeCalendarStore(.allowed),
            invitations: InvitationFolder(root: URL(filePath: "/nonexistent/lintel"), clock: TestClock()),
            now: { completion }, network: network)
    }

    /// One connector for the whole test, as the app keeps one.
    var linear: LinearConnector {
        connector.withLock { held in
            if let held { return held }
            let made = LinearConnector(environment: environment, redirectPort: nil)
            held = made
            return made
        }
    }

    private let connector = Mutex<LinearConnector?>(nil)

    /// Ann connected with a team picked, or nothing. The next sign-in is then by the account `before` says.
    func prepare(_ before: LinearSignInTests.Before) async throws {
        guard before != .nothing else { return }
        _ = try await linear.connect()
        try environment.trialSettings.pick(
            [.team: Self.team], title: "Test (TST)", for: LinearConnector.descriptor.id)
        if before == .anotherAccount { server.signsInAs("bob@example.com") }
    }

    func address() async -> String? {
        guard case .connected(let account) = await linear.status() else { return nil }
        return account?.address
    }

    /// Every item of the Keychain as what it holds, whatever the order of its JSON.
    func contents() throws -> [String: NSDictionary] {
        try keychain.base.items.mapValues { data in
            try #require(try JSONSerialization.jsonObject(with: data) as? NSDictionary)
        }
    }

    /// Whether any item holds `text`, under whatever name.
    func holds(_ text: String) -> Bool {
        keychain.base.items.values.contains { String(decoding: $0, as: UTF8.self).contains(text) }
    }
}

/// Answers the sign-in, the team list and a revocation, and refuses a task that was cancelled, as `HTTPSession.send`
/// does. It is the user's browser too.
final class SignInServer: ConnectorTransport {
    private struct State {
        var email = "ann@example.com"
        var issued = 0
        var revoked: [String] = []
        var hook: (marker: String, run: @Sendable () async -> Void)?
        var failsTheAccount = false
    }

    private let state = Mutex(State())
    /// Counts the revocations that arrived.
    let revocations = CountLatch()

    var lastIssued: String { "-\(state.withLock { $0.issued })\"" }
    var issued: Int { state.withLock { $0.issued } }
    /// The tokens given back, in the order they came.
    var revoked: [String] { state.withLock { $0.revoked } }

    func signsInAs(_ email: String) {
        state.withLock { $0.email = email }
    }

    func failsTheAccount() {
        state.withLock { $0.failsTheAccount = true }
    }

    /// Runs once, while the request that holds `marker` is at the server.
    func during(_ marker: String, _ run: @escaping @Sendable () async -> Void) {
        state.withLock { $0.hook = (marker, run) }
    }

    func send(_ request: ConnectorRequest) async throws(ConnectorError) -> ConnectorResponse {
        // A caller that is already gone sends nothing.
        guard !Task.isCancelled else { throw .timeout }
        let body = String(decoding: request.body ?? Data(), as: UTF8.self)
        let hook = state.withLock { state -> (@Sendable () async -> Void)? in
            guard let hook = state.hook, body.replacingOccurrences(of: "+", with: " ").contains(hook.marker) else {
                return nil
            }
            state.hook = nil
            return hook.run
        }
        let response = answer(request, body)
        await hook?()
        // And one that goes while the server answers gets no answer.
        guard !Task.isCancelled else { throw .timeout }
        return response
    }

    private func answer(_ request: ConnectorRequest, _ body: String) -> ConnectorResponse {
        if request.url.path() == "/oauth/token" {
            let number = state.withLock { state in
                state.issued += 1
                return state.issued
            }
            return Self.json(
                #"{"access_token":"access-\#(number)","refresh_token":"refresh-\#(number)","#
                    + #""token_type":"Bearer","expires_in":86399}"#)
        }
        if request.url.path() == "/oauth/revoke" {
            state.withLock { $0.revoked.append(String(body.dropFirst("token=".count))) }
            revocations.increment()
            return Self.json("{}")
        }
        if body.contains("query Viewer") {
            if state.withLock({ $0.failsTheAccount }) { return ConnectorResponse(status: 500) }
            let email = state.withLock { $0.email }
            return Self.json(#"{"data":{"viewer":{"email":"\#(email)","organization":{"urlKey":"proba"}}}}"#)
        }
        if body.contains("query Teams") {
            return Self.json(#"{"data":{"teams":{"nodes":[{"id":"team-test","name":"Test","key":"TST"}]}}}"#)
        }
        return ConnectorResponse(status: 500)
    }

    private static func json(_ text: String) -> ConnectorResponse {
        ConnectorResponse(status: 200, body: Data(text.utf8))
    }

    /// Opens the sign-in page: comes back to the redirect address with a code.
    func browse(_ page: URL) async -> Bool {
        let items = URLComponents(url: page, resolvingAgainstBaseURL: true)?.queryItems ?? []
        let query = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
        guard let port = query["redirect_uri"].flatMap({ URL(string: $0)?.port }).flatMap({ UInt16(exactly: $0) }),
            let client = await LoopbackClient(port: port)
        else {
            Issue.record("the test's browser did not reach the sign-in")
            return false
        }
        client.send(getRequest("/callback?code=c0de&state=\(query["state"] ?? "")", host: "localhost:\(port)"))
        _ = await client.answer()
        return true
    }
}

/// A Keychain whose writes of one service fail with a given error; reads go through.
final class RefusingKeychain: KeychainClient {
    private struct Rule {
        var service: String?
        var failure = KeychainError.interactionNotAllowed
        /// Once a write was refused, the settings item refuses too.
        var spreads = false
        var spread = false
    }

    let base = FakeKeychain()
    private let rule = Mutex(Rule())

    func refuses(_ service: String, _ failure: KeychainError, andThenTheSettingsToo: Bool = false) {
        rule.withLock { $0 = Rule(service: service, failure: failure, spreads: andThenTheSettingsToo) }
    }

    func takesEverything() {
        rule.withLock { $0 = Rule() }
    }

    private func check(_ service: String) throws(KeychainError) {
        let failure = rule.withLock { rule -> KeychainError? in
            if rule.spread, service == TrialSettingsStore.service { return rule.failure }
            guard service == rule.service else { return nil }
            rule.spread = rule.spreads
            return rule.failure
        }
        if let failure { throw failure }
    }

    func readGenericPassword(service: String, account: String) throws(KeychainError) -> Data {
        try base.readGenericPassword(service: service, account: account)
    }

    func addGenericPassword(_ data: Data, service: String, account: String) throws(KeychainError) {
        try check(service)
        try base.addGenericPassword(data, service: service, account: account)
    }

    func updateGenericPassword(_ data: Data, service: String, account: String) throws(KeychainError) {
        try check(service)
        try base.updateGenericPassword(data, service: service, account: account)
    }

    func deleteGenericPassword(service: String, account: String) throws(KeychainError) {
        try check(service)
        try base.deleteGenericPassword(service: service, account: account)
    }
}
