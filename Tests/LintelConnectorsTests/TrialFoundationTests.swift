import Foundation
import LintelKit
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelConnectors

/// What every networked app of the trial stands on: the target lock, the transport, the admission and the stores. No
/// request leaves the test.
@Suite struct TrialFoundationTests {
    static let app = ConnectorID(rawValue: "app")
    static let other = ConnectorID(rawValue: "other")
    static let url = URL(string: "https://api.example.com/things")!

    static let descriptor = ConnectorDescriptor(
        id: app, group: .workTools, kinds: [.task], layout: .native(.task), auth: .none,
        hosts: HostAllowlist(hosts: ["api.example.com"]), hold: .none,
        copy: ConnectorCopy(name: "App", help: nil, via: "App"))

    private let keychain = FakeKeychain()
    private var settings: TrialSettingsStore { TrialSettingsStore(keychain: keychain) }
    private var lock: TargetLock { TargetLock(settings: settings) }

    private func refusal(_ body: () throws(ConnectorError) -> WritePermit) -> ConnectorError? {
        do {
            _ = try body()
            return nil
        } catch {
            return error
        }
    }

    // MARK: The lock

    @Test func thePickedTargetGetsAPermitWithItsOwnValue() throws {
        try settings.pick([.team: "team-test"], for: Self.app)
        let permit = try lock.permit(for: Self.app, [.team: "team-test"])
        #expect(permit[.team] == "team-test")
        #expect(permit.connector == Self.app)
    }

    @Test(arguments: [nil, "", "team-work", "TEAM-TEST", "team-test ", "team-test\u{200B}"])
    func anotherOrNoValueIsRefused(_ value: String?) throws {
        try settings.pick([.team: "team-test"], for: Self.app)
        #expect(refusal { () throws(ConnectorError) in try lock.permit(for: Self.app, [.team: value]) } != nil)
    }

    @Test func nothingPickedIsRefused() throws {
        #expect(refusal { () throws(ConnectorError) in try lock.permit(for: Self.app, [.team: "team-test"]) } != nil)
        // Picked for another app, or an empty value.
        try settings.pick([.team: "team-test"], for: Self.other)
        try settings.pick([.project: ""], for: Self.app)
        #expect(refusal { () throws(ConnectorError) in try lock.permit(for: Self.app, [.team: "team-test"]) } != nil)
        #expect(refusal { () throws(ConnectorError) in try lock.permit(for: Self.app, [.project: ""]) } != nil)
        // A write aimed at nothing.
        #expect(refusal { () throws(ConnectorError) in try lock.permit(for: Self.other, [:]) } != nil)
    }

    @Test func everyFurtherValueMustBeThePickedOne() throws {
        try settings.pick([.recipient: "me@example.com", .calendar: "primary"], for: Self.app)
        _ = try lock.permit(for: Self.app, [.calendar: "primary"], others: [.recipient: []])
        _ = try lock.permit(for: Self.app, [.calendar: "primary"], others: [.recipient: ["me@example.com"]])
        #expect(
            refusal { () throws(ConnectorError) in
                try lock.permit(
                    for: Self.app, [.calendar: "primary"],
                    others: [.recipient: ["me@example.com", "you@example.com"]])
            } == .rejected(httpStatus: nil))
    }

    @Test func aKeychainThatCannotBeReadIsARefusal() throws {
        try settings.pick([.team: "team-test"], for: Self.app)
        keychain.state.withLock { $0.readFailure = .interactionNotAllowed }
        #expect(refusal { () throws(ConnectorError) in try lock.permit(for: Self.app, [.team: "team-test"]) } != nil)
    }

    // MARK: The transport

    private func reaching(_ network: ConnectorNetwork) -> ConnectorEnvironment {
        ConnectorEnvironment(
            mail: FakeMailComposer(), calendar: FakeCalendarStore(.allowed),
            invitations: InvitationFolder(root: URL(filePath: "/nonexistent/lintel"), clock: TestClock()),
            network: network)
    }

    private func send(
        _ method: String, _ effect: ConnectorRequest.Effect, permit: WritePermit?,
        over transport: any ConnectorTransport
    ) async -> ConnectorError? {
        await send(ConnectorRequest(method: method, url: Self.url, effect: effect, permit: permit), over: transport)
    }

    private func send(_ request: ConnectorRequest, over transport: any ConnectorTransport) async -> ConnectorError? {
        await connectorError { () throws(ConnectorError) in _ = try await transport.send(request) }
    }

    private static let graphQL = URL(string: "https://api.example.com/graphql")!

    private func query(
        _ document: String, url: URL = graphQL, extra: String = "",
        contentType: String = "application/json"
    ) throws -> ConnectorRequest {
        let text = String(decoding: try JSONEncoder().encode(document), as: UTF8.self)
        return ConnectorRequest(
            method: "POST", url: url, headers: ["Content-Type": contentType],
            body: Data("{\"query\":\(text)\(extra)}".utf8), effect: .read, exemption: .graphQLQuery)
    }

    // MARK: Without a permit

    private static let mutation = "mutation IssueCreate($input: I) { issueCreate(input: $input) { success } }"

    @Test(arguments: [
        mutation,
        "query A { a } mutation B { b }",
        "{ a } mutation B { b }",
        "query A { a } query B { b }",
        "# query\nmutation B { b }",
        "query A { a } # mutation B { b }",
        "fragment F on T { a } query A { ...F }",
        "subscription S { s }",
        "queryish { a }",
        "query A @live { a }",
        "query A { a(t: \"\"\"}\"\"\") }",
        "query A { a",
        "query A { a(t: \"}",
        "",
        // A combining mark after a quote makes the two one character, so the start of a string is lost.
        "query Q { a(t: \"\u{301}\") } mutation M { c(s: \"\u{301}\") }",
        "query Q { a(t: \"\u{e9}\") }",
    ])
    func whatIsNotPlainlyOneQueryNeedsAPermit(_ document: String) async throws {
        let server = FakeConnectorServer { _ in .status(200) }
        let transport = server.network(keychain: keychain, admitted: [Self.app]).transport(for: Self.descriptor)
        #expect(await send(try query(document), over: transport) == .rejected(httpStatus: nil), "\(document)")
        #expect(server.requests.isEmpty)
    }

    @Test func aQueryPassesWithoutAPermit() async throws {
        let server = FakeConnectorServer { _ in .status(200) }
        let transport = server.network(keychain: keychain, admitted: [Self.app]).transport(for: Self.descriptor)
        let documents = [
            "query Viewer { viewer { email } }",
            "{ viewer { email } }",
            "query($id: ID! = \"}\") { issue(id: $id) { id } }",
            "query S { states(filter: {type: {eq: \"canceled\"}}) { id } }\n",
        ]
        // Colons, braces and a repeated name further down say nothing about the operation.
        let nested = try query("{ a }", extra: ",\"variables\":{\"query\":{\"query\":\":,{}[\\\"\"}}")
        #expect(await send(nested, over: transport) == nil)
        for document in documents {
            #expect(await send(try query(document), over: transport) == nil, "\(document)")
        }
        #expect(server.requests.count == documents.count + 1)
    }

    /// The transport decides what a read is: not the address, the headers or the word of whoever built the request.
    @Test func aQueryIsRecognisedOnlyAsGraphQL() async throws {
        let server = FakeConnectorServer { _ in .status(200) }
        let transport = server.network(keychain: keychain, admitted: [Self.app]).transport(for: Self.descriptor)
        var unnamed = try query("{ a }")
        unnamed.exemption = nil
        let refused = [
            unnamed,
            try query("{ a }", url: Self.url),
            try query("{ a }", contentType: "text/plain"),
            try query("{ a }", extra: ",\"extensions\":{}"),
            ConnectorRequest(method: "POST", url: Self.graphQL, effect: .read),
        ]
        for request in refused {
            #expect(await send(request, over: transport) == .rejected(httpStatus: nil))
        }
        var writing = try query("{ a }")
        writing.effect = .write
        #expect(await send(writing, over: transport) == .rejected(httpStatus: nil))
        #expect(server.requests.isEmpty)
    }

    /// The server may read what the check did not: a part of the address, or the other of two keys.
    @Test func aQueryWithASecondPlaceForTheOperationNeedsAPermit() async throws {
        let server = FakeConnectorServer { _ in .status(200) }
        let transport = server.network(keychain: keychain, admitted: [Self.app]).transport(for: Self.descriptor)
        func raw(_ body: String) -> ConnectorRequest {
            ConnectorRequest(
                method: "POST", url: Self.graphQL, headers: ["Content-Type": "application/json"],
                body: Data(body.utf8), effect: .read, exemption: .graphQLQuery)
        }
        let mutation = "\"mutation M { m }\""
        let refused = [
            raw("{\"query\":\"{ a }\",\"query\":\(mutation)}"),
            raw("{\"query\":\(mutation),\"query\":\"{ a }\"}"),
            raw("{\"query\":\"{ a }\",\"qu\\u0065ry\":\(mutation)}"),
            raw("{\"query\":\"{ a }\",\"operationName\":\"A\",\"operationName\":\"M\"}"),
            try query("{ a }", url: URL(string: "https://api.example.com/graphql?query=mutation%7Bm%7D")!),
            try query("{ a }", url: URL(string: "https://api.example.com/graphql?")!),
        ]
        for request in refused {
            let body = FakeConnectorServer.body(request)
            #expect(await send(request, over: transport) == .rejected(httpStatus: nil), "\(request.url) \(body)")
        }
        #expect(server.requests.isEmpty)
    }

    @Test func aTokenRequestGoesOnlyToTheProfilesAddress() async throws {
        let server = FakeConnectorServer { _ in .status(200) }
        let transport = server.network(keychain: keychain, admitted: [Self.app]).transport(for: Self.descriptor)
        let token = URL(string: "https://api.example.com/token")!
        func request(_ url: URL, _ type: String = "application/x-www-form-urlencoded") -> ConnectorRequest {
            ConnectorRequest(
                method: "POST", url: url, headers: ["Content-Type": type], body: Data(), effect: .read,
                exemption: .tokenGrant(endpoint: token))
        }
        #expect(await send(request(Self.url), over: transport) == .rejected(httpStatus: nil))
        #expect(await send(request(token, "application/json"), over: transport) == .rejected(httpStatus: nil))
        #expect(server.requests.isEmpty)
        #expect(await send(request(token), over: transport) == nil)
        #expect(server.requests.count == 1)
    }

    /// Asked again when the request leaves: what was picked when the permit was given may be gone.
    @Test func aPermitForWhatIsNoLongerPickedSendsNothing() async throws {
        let server = FakeConnectorServer { _ in .status(200) }
        let transport = server.network(keychain: keychain, admitted: [Self.app]).transport(for: Self.descriptor)
        try settings.pick([.calendar: "primary", .recipient: "me@example.com"], for: Self.app)
        let permit = try lock.permit(for: Self.app, [.calendar: "primary"], others: [.recipient: ["me@example.com"]])
        try settings.pick([.calendar: "primary", .recipient: "you@example.com"], for: Self.app)
        #expect(await send("POST", .write, permit: permit, over: transport) == .rejected(httpStatus: nil))
        try settings.pick([:], for: Self.app)
        #expect(await send("POST", .write, permit: permit, over: transport) == .rejected(httpStatus: nil))
        #expect(server.requests.isEmpty)
    }

    // MARK: The way out

    @Test func signingInAnAppThatIsNotAdmittedOpensNothing() async throws {
        let server = FakeConnectorServer { _ in .status(200) }
        let opened = Mutex(0)
        let network = server.network(keychain: keychain, admitted: [Self.other]) { _ in
            opened.withLock { $0 += 1 }
            return true
        }
        let environment = reaching(network)
        let profile = OAuthProfile(
            authorizationEndpoint: URL(string: "https://api.example.com/authorize")!,
            authorizationHosts: HostAllowlist(hosts: ["api.example.com"]),
            tokenEndpoint: URL(string: "https://api.example.com/token")!, clientID: "client", scopes: ["read"])
        let client = environment.signIn(for: Self.descriptor)
        let error = await connectorError { () throws(ConnectorError) in _ = try await client.signIn(profile) }
        #expect(error != nil)
        #expect(opened.withLock { $0 } == 0)
        #expect(server.requests.isEmpty)
    }

    @Test(arguments: [
        ("acme.atlassian.net", true), ("acme-2.atlassian.net", true), ("atlassian.net", false),
        ("a.b.atlassian.net", false), ("acme.atlassian.net.evil.example", false), ("evilatlassian.net", false),
        ("acme.atlassian.net.", false), ("ACME.atlassian.net", false), ("-a.atlassian.net", false),
        ("acme.atlassian.net:8443", false), ("user@acme.atlassian.net", false), ("", false),
    ])
    func aTypedSiteIsOneNameUnderTheDomain(_ host: String, _ allowed: Bool) {
        #expect(HostAllowlist.site(host, under: "atlassian.net").hosts == (allowed ? [host] : []), "\(host)")
    }

    @Test func theHostIsReadAtEveryRequest() async throws {
        let server = FakeConnectorServer { _ in .status(200) }
        let network = server.network(keychain: keychain, admitted: [Self.app])
        let typed = settings
        let id = Self.app
        let transport = network.transport(for: Self.descriptor) {
            .site(typed.field("site", for: id) ?? "", under: "atlassian.net")
        }
        func get(_ host: String) async -> ConnectorError? {
            await send(
                ConnectorRequest(method: "GET", url: URL(string: "https://\(host)/x")!, effect: .read),
                over: transport)
        }
        #expect(await get("one.atlassian.net") != nil)
        try settings.save(fields: ["site": "one.atlassian.net"], for: Self.app)
        #expect(await get("one.atlassian.net") == nil)
        try settings.save(fields: ["site": "two.atlassian.net"], for: Self.app)
        #expect(await get("one.atlassian.net") != nil)
        #expect(await get("two.atlassian.net") == nil)
        #expect(server.requests.count == 2)
    }

    @Test func aWriteWithoutItsOwnPermitSendsNothing() async throws {
        let server = FakeConnectorServer { _ in .status(200) }
        let transport = server.network(keychain: keychain, admitted: [Self.app]).transport(for: Self.descriptor)
        try settings.pick([.team: "team-test"], for: Self.app)
        try settings.pick([.team: "team-test"], for: Self.other)
        let otherApps = try lock.permit(for: Self.other, [.team: "team-test"])

        #expect(await send("POST", .write, permit: nil, over: transport) == .rejected(httpStatus: nil))
        #expect(await send("POST", .write, permit: otherApps, over: transport) == .rejected(httpStatus: nil))
        // A method that changes something needs one even when it calls itself a read.
        for method in ["PUT", "PATCH", "DELETE", "delete"] {
            #expect(await send(method, .read, permit: nil, over: transport) == .rejected(httpStatus: nil))
        }
        #expect(server.requests.isEmpty)

        let permit = try lock.permit(for: Self.app, [.team: "team-test"])
        #expect(await send("POST", .write, permit: permit, over: transport) == nil)
        #expect(await send("GET", .read, permit: nil, over: transport) == nil)
        #expect(server.requests.count == 2)
    }

    @Test func anAppThatIsNotAdmittedHasNoWayOut() async throws {
        let server = FakeConnectorServer { _ in .status(200) }
        let network = server.network(keychain: keychain, admitted: [Self.other]) { _ in true }
        let transport = network.transport(for: Self.descriptor)
        #expect(!network.isAdmitted(Self.app))
        #expect(await send("GET", .read, permit: nil, over: transport) == .rejected(httpStatus: nil))
        try settings.pick([.team: "team-test"], for: Self.app)
        let permit = try lock.permit(for: Self.app, [.team: "team-test"])
        #expect(await send("POST", .write, permit: permit, over: transport) == .rejected(httpStatus: nil))
        #expect(server.requests.isEmpty)
        #expect(await network.browser(for: Self.app)(Self.url) == false)
    }

    /// The owner's safeguard until the live trial (2026-12-24): the lead removes this test together with the empty
    /// `TrialAdmission.live` on the owner's go-ahead.
    @Test func nothingIsAdmittedBeforeTheOwnersGoAhead() async {
        #expect(TrialAdmission.live.isEmpty)
        for network in [
            ConnectorNetwork.live(keychain: keychain, trial: true),
            .live(keychain: keychain, trial: false),
            .offline(keychain: keychain),
            .none,
        ] {
            #expect(!network.isAdmitted(Self.app))
            let transport = network.transport(for: Self.descriptor)
            #expect(await send("GET", .read, permit: nil, over: transport) == .rejected(httpStatus: nil))
            #expect(await network.browser(for: Self.app)(Self.url) == false)
        }
    }

    /// Neither what a launch argument says nor what a user can type, pick and sign in with admits an app.
    @Test func noArgumentOrSettingOpensARealConnection() async throws {
        for argument in ["--trial-live-accounts", "--trial-linear-127", "--qa-actions-live", "--qa-trial-connections"] {
            #expect(ConnectorNetwork.admitted(TrialAdmission.live, arguments: ["Lintel", "--qa", argument]).isEmpty)
        }
        let network = ConnectorNetwork.live(keychain: keychain, trial: true)
        for app in [LinearConnector.descriptor, GoogleConnector.descriptor, JiraConnector.descriptor] {
            try settings.save(fields: ["clientID": "client-1", "clientSecret": "s3cret"], for: app.id)
            try settings.pick([.team: "team-test"], for: app.id)
            try ConnectorTokenStore(keychain: keychain).save(
                StoredTokens(access: "access-1", refresh: "refresh-1", scopes: [], account: "ann@example.com"),
                for: app.id)
            #expect(!network.isAdmitted(app.id) && !network.mayConnect(app.id))
            let permit = try lock.permit(for: app.id, [.team: "team-test"])
            let transport = network.transport(for: app)
            #expect(await send("POST", .write, permit: permit, over: transport) == .rejected(httpStatus: nil))
            #expect(await network.browser(for: app.id)(Self.url) == false)
        }
    }

    // MARK: Stores

    @Test func whatIsTypedStaysAndASecretGoesAtDisconnect() throws {
        try settings.save(fields: ["clientID": "public", "secret": "s3cret"], for: Self.app)
        try settings.pick([.team: "team-test"], for: Self.app)
        // An empty field on the page keeps what was typed before.
        try settings.save(fields: ["clientID": "other", "secret": ""], for: Self.app)
        #expect(settings.field("clientID", for: Self.app) == "other")
        #expect(settings.field("secret", for: Self.app) == "s3cret")
        try settings.forget(Self.app, keeping: ["clientID"])
        #expect(settings.field("clientID", for: Self.app) == "other")
        #expect(settings.field("secret", for: Self.app) == nil)
        #expect(settings.targets(for: Self.app).isEmpty)
        #expect(keychain.items.keys.allSatisfy { $0.hasPrefix(TrialSettingsStore.service + "/") })
    }

    @Test func aValueThatCannotBeReadIsNotWrittenOver() {
        let key = keychain.key(TrialSettingsStore.service, Self.app.rawValue)
        keychain.state.withLock { $0.items[key] = Data("not json".utf8) }
        #expect(throws: ConnectorTokenStoreError.unreadable) {
            try settings.save(fields: ["clientID": "new"], for: Self.app)
        }
        #expect(keychain.items[key] == Data("not json".utf8))
    }

    @Test func theLedgerKnowsOnlyWhatWasRecorded() throws {
        let ledger = CreatedLedger(keychain: keychain)
        #expect(ledger.find("one", for: Self.app) == nil)
        try ledger.record(CreatedItem(id: "one", account: "a@example.com", targets: [.team: "t"]), for: Self.app)
        #expect(ledger.find("one", for: Self.app)?.account == "a@example.com")
        #expect(ledger.find("one", for: Self.app)?[.team] == "t")
        #expect(ledger.find("one", for: Self.other) == nil)
        #expect(ledger.find("two", for: Self.app) == nil)
        ledger.forget("one", for: Self.app)
        #expect(ledger.find("one", for: Self.app) == nil)
    }

    @Test func whatTheLedgerCannotKeepIsAnError() {
        keychain.state.withLock { $0.writeFailure = .interactionNotAllowed }
        #expect(throws: ConnectorTokenStoreError.self) {
            try CreatedLedger(keychain: keychain).record(
                CreatedItem(id: "one", account: "a", targets: [:]), for: Self.app)
        }
    }

    // MARK: The account

    @Test func aPickBelongsToTheAccountItWasMadeFor() async throws {
        let session = reaching(FakeConnectorServer().network(keychain: keychain, admitted: [Self.app]))
            .trialSession(for: Self.descriptor, transport: RefusingTransport(), refresher: RefusingRefresher())
        try await session.connect(StoredTokens(access: "1", account: "a@example.com"))
        try settings.pick([.calendar: "primary"], for: Self.app)
        // Signing in again with the same account keeps it.
        try await session.connect(StoredTokens(access: "2", account: "a@example.com"))
        #expect(settings.targets(for: Self.app) == [.calendar: "primary"])
        try await session.connect(StoredTokens(access: "3", account: "b@example.com"))
        #expect(settings.targets(for: Self.app).isEmpty)
        // An account with no name cannot be compared.
        try await session.connect(StoredTokens(access: "4"))
        try settings.pick([.calendar: "primary"], for: Self.app)
        try await session.connect(StoredTokens(access: "5"))
        #expect(settings.targets(for: Self.app).isEmpty)
    }

    @Test func aCallForAnotherAccountSendsNothing() async throws {
        let server = FakeConnectorServer { _ in .status(200) }
        let store = ConnectorTokenStore(keychain: keychain)
        let transport = server.network(keychain: keychain, admitted: [Self.app]).transport(for: Self.descriptor)
        let session = ConnectorTokenSession(
            id: Self.app, store: store, refresher: RefusingRefresher(), transport: transport)
        try await session.connect(StoredTokens(access: "access", account: "b@example.com"))
        for account in ["a@example.com", "", "B@example.com"] {
            let error = await connectorError { () throws(ConnectorError) in
                _ = try await session.send(as: account) { _ in
                    ConnectorRequest(method: "GET", url: Self.url, effect: .read)
                }
            }
            #expect(error == .notConnected)
        }
        #expect(server.requests.isEmpty)
        _ = try await session.send(as: "b@example.com") { _ in
            ConnectorRequest(method: "GET", url: Self.url, effect: .read)
        }
        #expect(server.requests.count == 1)
    }

    private struct RefusingRefresher: TokenRefresher {
        func refresh(_ refreshToken: String) async throws(ConnectorError) -> OAuthTokens { throw .signInExpired }
    }
}
