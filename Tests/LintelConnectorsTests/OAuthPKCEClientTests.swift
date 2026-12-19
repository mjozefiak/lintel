import Foundation
import LintelTestSupport
import Network
import Synchronization
import Testing

@testable import LintelConnectors

/// Signing in, from the proof key to the tokens. The browser and the app's server are fakes of the test; the way back
/// goes through the real listener on this Mac.
@Suite struct OAuthPKCEClientTests {
    /// RFC 7636, appendix B.
    private static let octets: [UInt8] = [
        116, 24, 223, 180, 151, 153, 224, 37, 79, 250, 96, 125, 216, 173, 187, 186, 22, 212, 37, 77, 105, 214, 191,
        240, 91, 88, 5, 88, 83, 132, 141, 121,
    ]
    private static let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
    private static let challenge = "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"

    // MARK: PKCE

    @Test func theVectorsOfRFC7636() throws {
        // Appendix A.
        #expect(Data([3, 236, 255, 224, 193]).base64URL == "A-z_4ME")
        // Appendix B.
        let pkce = try #require(
            PKCE { count in
                #expect(count == 32)
                return Self.octets
            })
        #expect(pkce.verifier == Self.verifier)
        #expect(pkce.challenge == Self.challenge)
        #expect(try #require(PKCE(verifier: Self.verifier)).challenge == Self.challenge)
    }

    @Test func aVerifierOutsideRFC7636IsRefused() {
        let allowed = "ABCXYZabcxyz0189-._~"
        #expect(PKCE(verifier: String(repeating: "a", count: 42)) == nil)
        #expect(PKCE(verifier: String(repeating: "a", count: 43)) != nil)
        #expect(PKCE(verifier: String(repeating: "a", count: 128)) != nil)
        #expect(PKCE(verifier: String(repeating: "a", count: 129)) == nil)
        #expect(PKCE(verifier: allowed + allowed + allowed) != nil)
        for character in ["+", "/", "=", " ", "%", "ą", "\n"] {
            #expect(PKCE(verifier: String(repeating: "a", count: 60) + character) == nil, "\(character)")
        }
        // A generator that gives too little is no proof.
        #expect(PKCE { _ in [1, 2, 3] } == nil)
    }

    @Test func theSystemsRandomnessGivesANewKeyEveryTime() {
        let verifiers = (0..<200).compactMap { _ in PKCE(random: systemRandomBytes)?.verifier }
        #expect(Set(verifiers).count == 200)
    }

    @Test func secretsAreComparedWhole() {
        #expect("abc".equalsInConstantTime("abc"))
        for other in ["", "ab", "abcd", "abd", "xbc", "ABC"] { #expect(!"abc".equalsInConstantTime(other)) }
    }

    // MARK: A whole sign-in

    @Test func theUserSignsIn() async throws {
        let transport = FakeTransport()
        let browser = FakeBrowser { "code=4%2F0A+b&state=\($0["state"] ?? "")&scope=ignored" }
        var profile = Self.profile()
        profile.authorizationParameters = ["prompt": "consent", "access_type": "offline"]
        let signedInAt = Date(timeIntervalSince1970: 1_800_000_000)
        let randoms = Mutex([Self.octets, [UInt8](repeating: 0xFF, count: 32)])
        let client = OAuthPKCEClient(
            transport: transport, openBrowser: browser.open, random: { _ in randoms.withLock { $0.removeFirst() } },
            sleep: Self.never, now: { signedInAt })
        let tokens = try await client.signIn(profile)

        #expect(
            tokens
                == OAuthTokens(
                    access: "access-1", refresh: "refresh-1", expiresAt: signedInAt + 3599, scopes: ["mail", "openid"]))

        let page = try #require(browser.opened.first)
        #expect(browser.opened.count == 1)
        let port = try #require(browser.port)
        let state = String(repeating: "_", count: 42) + "8"
        #expect(
            page.absoluteString
                == "https://accounts.example.com/auth?response_type=code&client_id=client-1"
                + "&redirect_uri=http%3A%2F%2F127.0.0.1%3A\(port)%2Fcallback&state=\(state)"
                + "&code_challenge=\(Self.challenge)&code_challenge_method=S256&scope=mail%20openid"
                + "&access_type=offline&prompt=consent")
        #expect(!page.absoluteString.contains(Self.verifier))

        let request = try #require(transport.requests.first)
        #expect(transport.requests.count == 1)
        #expect(request.method == "POST")
        #expect(request.url == profile.tokenEndpoint)
        #expect(request.headers["Content-Type"] == "application/x-www-form-urlencoded")
        let isTheCodeRequest =
            transport.body
            == "grant_type=authorization_code&code=4%2F0A%20b"
            + "&redirect_uri=http%3A%2F%2F127.0.0.1%3A\(port)%2Fcallback&client_id=client-1"
            + "&code_verifier=\(Self.verifier)"
        #expect(isTheCodeRequest)
        await expectClosed(port)
    }

    @Test func aSecretIsSentOnlyWhenOneIsGiven() async throws {
        #expect(OAuthClientSecret("") == nil)
        for secret in [nil, OAuthClientSecret("not a real secret")] {
            let transport = FakeTransport()
            let browser = FakeBrowser { "code=a&state=\($0["state"] ?? "")" }
            _ = try await Self.client(transport, browser).signIn(Self.profile(), secret: secret)
            let isNamed = transport.body.contains("client_secret")
            let isWhole = transport.body.contains("&client_secret=not%20a%20real%20secret")
            let isInThePage = browser.opened.contains { $0.absoluteString.contains("secret") }
            #expect(isNamed == (secret != nil))
            #expect(isWhole == (secret != nil))
            #expect(!isInThePage)
        }
    }

    @Test func localhostIsUsedWhereTheAppAsksForIt() async throws {
        var profile = Self.profile()
        profile.redirect = .localhost
        let browser = FakeBrowser(at: .ipv6(.loopback)) { "code=a&state=\($0["state"] ?? "")" }
        let transport = FakeTransport()
        _ = try await Self.client(transport, browser).signIn(profile)
        let port = try #require(browser.port)
        let isLocalhost = transport.body.contains("&redirect_uri=http%3A%2F%2Flocalhost%3A\(port)%2Fcallback&")
        #expect(isLocalhost)
    }

    // MARK: Answers that are not to this sign-in

    @Test(arguments: [
        "code=a", "code=a&state=", "code=a&state=wrong", "code=a&state=STATEx", "code=a&state=STATE&state=STATE",
        "code=a&state=STATE&code=b", "state=STATE", "code=&state=STATE", "", "code=%&state=STATE",
        "error=access_denied", "error=access_denied&state=wrong", "error=server_error&state=STATE",
        "code=a&state=STATE&iss=https%3A%2F%2Fevil.example",
        "code=a&state=STATE&iss=https%3A%2F%2Faccounts.example.com%2F", "error=access_denied&state=STATE&iss=x",
    ])
    func aWrongAnswerEndsTheSignInBeforeAnyCall(_ query: String) async throws {
        var profile = Self.profile()
        profile.issuer = "https://accounts.example.com"
        let transport = FakeTransport()
        let browser = FakeBrowser { query.replacing("STATE", with: $0["state"] ?? "") }
        let error = await connectorError { () throws(ConnectorError) in
            _ = try await Self.client(transport, browser).signIn(profile)
        }
        #expect(error == .rejected(httpStatus: nil))
        #expect(transport.requests.isEmpty)
        await expectClosed(try #require(browser.port))
    }

    @Test func theServersNameIsCheckedWhenItPromisesOne() async throws {
        var profile = Self.profile()
        profile.issuer = "https://accounts.example.com"
        profile.requiresIssuer = true
        for (suffix, expected) in [
            ("&iss=https%3A%2F%2Faccounts.example.com", nil), ("", ConnectorError.rejected(httpStatus: nil)),
        ] {
            let browser = FakeBrowser { "code=a&state=\($0["state"] ?? "")" + suffix }
            let error = await connectorError { () throws(ConnectorError) in
                _ = try await Self.client(FakeTransport(), browser).signIn(profile)
            }
            #expect(error == expected)
        }
    }

    @Test(arguments: [(nil, true, "https%3A%2F%2Fevil.example"), ("", true, ""), ("", false, "")])
    func aPromisedNameNeedsOneToCompareWith(_ issuer: String?, _ isRequired: Bool, _ returned: String) async {
        var profile = Self.profile()
        profile.issuer = issuer
        profile.requiresIssuer = isRequired
        let transport = FakeTransport()
        let browser = FakeBrowser { "code=a&state=\($0["state"] ?? "")&iss=\(returned)" }
        let error = await connectorError { () throws(ConnectorError) in
            _ = try await Self.client(transport, browser).signIn(profile)
        }
        #expect(error == .unsupported)
        #expect(browser.opened.isEmpty)
        #expect(transport.requests.isEmpty)
    }

    @Test func aUserWhoDeclinesIsNotConnected() async {
        let transport = FakeTransport()
        let browser = FakeBrowser { "error=access_denied&state=\($0["state"] ?? "")" }
        let error = await connectorError { () throws(ConnectorError) in
            _ = try await Self.client(transport, browser).signIn(Self.profile())
        }
        #expect(error == .notConnected)
        #expect(transport.requests.isEmpty)
    }

    // MARK: A sign-in that does not finish

    @Test func nobodyComingBackTimesOutAfterFiveMinutes() async throws {
        let clock = TestClock()
        let browser = FakeBrowser { _ in nil }
        let client = Self.client(FakeTransport(), browser, sleep: clock.sleeper)
        let signIn = Task {
            await connectorError { () throws(ConnectorError) in _ = try await client.signIn(Self.profile()) }
        }
        await browser.called.wait(atLeast: 1)
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(299))
        #expect(clock.sleeperCount == 1)
        clock.advance(by: .seconds(1))
        #expect(clock.finish() == 0)
        #expect(await signIn.value == .timeout)
        await expectClosed(try #require(browser.port))
    }

    @Test func cancellingFreesThePort() async throws {
        let clock = TestClock()
        let browser = FakeBrowser { _ in nil }
        let client = Self.client(FakeTransport(), browser, sleep: clock.sleeper)
        let signIn = Task {
            await connectorError { () throws(ConnectorError) in _ = try await client.signIn(Self.profile()) }
        }
        await browser.called.wait(atLeast: 1)
        await clock.waitForSleepers(1)
        signIn.cancel()
        #expect(await signIn.value == .notConnected)
        await expectClosed(try #require(browser.port))
    }

    /// Both ways a call can end once its caller is gone: without an answer, and with one that was already there.
    @Test(arguments: [ConnectorError.timeout, nil])
    func cancellingWhileTheCodeIsTradedIsNotConnected(_ lost: ConnectorError?) async throws {
        let called = Latch()
        let transport = FakeTransport { () throws(ConnectorError) in
            called.open()
            try? await NeverClock().sleep(for: .seconds(1))
            if let lost { throw lost }
        }
        let browser = FakeBrowser { "code=a&state=\($0["state"] ?? "")" }
        let signIn = Task {
            await connectorError { () throws(ConnectorError) in
                _ = try await Self.client(transport, browser).signIn(Self.profile())
            }
        }
        await called.wait()
        signIn.cancel()
        #expect(await signIn.value == .notConnected)
        await expectClosed(try #require(browser.port))
    }

    /// The sign-in ends although the browser has not opened yet and does not listen to the cancellation.
    @Test func cancellingWhileTheBrowserOpensFreesThePort() async throws {
        let stuck = Latch()
        let browser = FakeBrowser(whileOpening: { await stuck.waitUncancelled() }, comeBack: { _ in nil })
        let signIn = Task {
            await connectorError { () throws(ConnectorError) in
                _ = try await Self.client(FakeTransport(), browser).signIn(Self.profile())
            }
        }
        await browser.called.wait(atLeast: 1)
        signIn.cancel()
        await expectClosed(try #require(browser.port))
        #expect(await signIn.value == .notConnected)
        stuck.open()
    }

    @Test func theFiveMinutesIncludeOpeningTheBrowser() async throws {
        let clock = TestClock()
        let stuck = Latch()
        let browser = FakeBrowser(whileOpening: { await stuck.waitUncancelled() }, comeBack: { _ in nil })
        let client = Self.client(FakeTransport(), browser, sleep: clock.sleeper)
        let signIn = Task {
            await connectorError { () throws(ConnectorError) in _ = try await client.signIn(Self.profile()) }
        }
        await browser.called.wait(atLeast: 1)
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(300))
        #expect(clock.finish() == 0)
        await expectClosed(try #require(browser.port))
        #expect(await signIn.value == .timeout)
        stuck.open()
    }

    @Test func aCancelledSignInTellsTheBrowserAtOnce() async {
        let isOpening = Latch()
        let told = Latch()
        let browser = FakeBrowser(
            whileOpening: {
                await withTaskCancellationHandler {
                    isOpening.open()
                    try? await NeverClock().sleep(for: .seconds(1))
                } onCancel: {
                    told.open()
                }
            },
            comeBack: { _ in nil })
        let signIn = Task {
            await connectorError { () throws(ConnectorError) in
                _ = try await Self.client(FakeTransport(), browser).signIn(Self.profile())
            }
        }
        await isOpening.wait()
        signIn.cancel()
        // Before anything else can run on the main actor, where the page would open.
        #expect(told.isOpen)
        #expect(await signIn.value == .notConnected)
    }

    /// The cancellation comes as late as it can without anybody watching for it: right before the task that opens the
    /// browser starts. That task then runs at once, up to its first suspension.
    @Test func noBrowserOpensWhenTheCancellationComesRightBeforeIt() async {
        let gate = Latch()
        let running = Mutex<Task<ConnectorError?, Never>?>(nil)
        let browser = FakeBrowser { _ in nil }
        var client = Self.client(FakeTransport(), browser)
        client.startTask = { operation in
            running.withLock { $0?.cancel() }
            return Task.immediate(operation: operation)
        }
        let signIn = Task { [client] in
            await gate.wait()
            return await connectorError { () throws(ConnectorError) in _ = try await client.signIn(Self.profile()) }
        }
        running.withLock { $0 = signIn }
        gate.open()
        #expect(await signIn.value == .notConnected)
        #expect(browser.opened.isEmpty)
    }

    @Test func aSignInThatTimesOutTellsTheBrowser() async {
        let clock = TestClock()
        let isOpening = Latch()
        let told = Latch()
        let browser = FakeBrowser(
            whileOpening: {
                await withTaskCancellationHandler {
                    isOpening.open()
                    try? await NeverClock().sleep(for: .seconds(1))
                } onCancel: {
                    told.open()
                }
            },
            comeBack: { _ in nil })
        let client = Self.client(FakeTransport(), browser, sleep: clock.sleeper)
        let signIn = Task {
            await connectorError { () throws(ConnectorError) in _ = try await client.signIn(Self.profile()) }
        }
        await isOpening.wait()
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(300))
        #expect(clock.finish() == 0)
        #expect(await signIn.value == .timeout)
        #expect(told.isOpen)
    }

    @MainActor @Test func thePageDoesNotOpenAfterTheCancellation() async {
        var opened: [URL] = []
        let browser = browser {
            opened.append($0)
            return true
        }
        let page = Self.url("https://accounts.example.com/auth")
        // The main actor is this test's until the first `await`.
        let opening = Task.detached { await browser(page) }
        opening.cancel()
        #expect(await opening.value == false)
        #expect(opened.isEmpty)
        #expect(await browser(page))
        #expect(await browser(Self.url("http://accounts.example.com/auth")) == false)
        #expect(opened == [page])
    }

    @Test func aCodeThatArrivedBeforeTheCancellationIsNotTraded() async {
        let transport = FakeTransport()
        let browser = FakeBrowser { "code=a&state=\($0["state"] ?? "")" }
        let gate = Latch()
        let running = Mutex<Task<ConnectorError?, Never>?>(nil)
        // The timer is cancelled once the browser is back, and the wait returns only after the timer has ended.
        let client = Self.client(transport, browser) { _ in
            try? await NeverClock().sleep(for: .seconds(1))
            running.withLock { $0?.cancel() }
        }
        let signIn = Task {
            await gate.wait()
            return await connectorError { () throws(ConnectorError) in _ = try await client.signIn(Self.profile()) }
        }
        running.withLock { $0 = signIn }
        gate.open()
        #expect(await signIn.value == .notConnected)
        #expect(transport.requests.isEmpty)
    }

    @Test func aTokenEndpointThatDoesNotAnswerIsATimeout() async {
        let transport = FakeTransport { () throws(ConnectorError) in throw .timeout }
        let browser = FakeBrowser { "code=a&state=\($0["state"] ?? "")" }
        let error = await connectorError { () throws(ConnectorError) in
            _ = try await Self.client(transport, browser).signIn(Self.profile())
        }
        #expect(error == .timeout)
    }

    @Test func aTaskThatIsAlreadyCancelledOpensNoBrowser() async {
        let gate = Latch()
        let browser = FakeBrowser { _ in nil }
        let signIn = Task {
            await gate.wait()
            return await connectorError { () throws(ConnectorError) in
                _ = try await Self.client(FakeTransport(), browser).signIn(Self.profile())
            }
        }
        signIn.cancel()
        gate.open()
        #expect(await signIn.value == .notConnected)
        #expect(browser.opened.isEmpty)
    }

    @Test func aBrowserThatDoesNotOpenEndsIt() async throws {
        let browser = FakeBrowser(opens: false) { _ in nil }
        let error = await connectorError { () throws(ConnectorError) in
            _ = try await Self.client(FakeTransport(), browser).signIn(Self.profile())
        }
        #expect(error == .unsupported)
        await expectClosed(try #require(browser.port))
    }

    // MARK: A profile that is not safe

    @Test(arguments: [
        "https://accounts.example.com.evil.example/auth", "https://evil-accounts.example.com/auth",
        "http://accounts.example.com/auth", "https://user@accounts.example.com/auth",
        "https://accounts.example.com/auth?state=x", "https://accounts.example.com/auth#x", "file:///tmp/auth",
    ])
    func theBrowserOpensOnlyTheAppsOwnPage(_ address: String) async throws {
        var profile = Self.profile()
        profile.authorizationEndpoint = try #require(URL(string: address))
        let browser = FakeBrowser { "code=a&state=\($0["state"] ?? "")" }
        let error = await connectorError { () throws(ConnectorError) in
            _ = try await Self.client(FakeTransport(), browser).signIn(profile)
        }
        #expect(error == .rejected(httpStatus: nil))
        #expect(browser.opened.isEmpty)
    }

    @Test(arguments: [
        "state", "redirect_uri", "code_challenge", "code_challenge_method", "client_id", "response_type", "scope",
        "code", "client_secret", "code_verifier", "access_token", "refresh_token",
    ])
    func aProfileCannotReplaceWhatTheSignInSets(_ name: String) async {
        var profile = Self.profile()
        profile.authorizationParameters = [name: "x"]
        let browser = FakeBrowser { "code=a&state=\($0["state"] ?? "")" }
        let error = await connectorError { () throws(ConnectorError) in
            _ = try await Self.client(FakeTransport(), browser).signIn(profile)
        }
        #expect(error == .unsupported)
        #expect(browser.opened.isEmpty)
    }

    @Test(arguments: ["code", "code_verifier", "redirect_uri", "client_id", "grant_type", "client_secret"])
    func aProfileCannotReplaceWhatTheCodeRequestSets(_ name: String) async {
        var profile = Self.profile()
        profile.tokenParameters = [name: "x"]
        let transport = FakeTransport()
        let browser = FakeBrowser { "code=a&state=\($0["state"] ?? "")" }
        let error = await connectorError { () throws(ConnectorError) in
            _ = try await Self.client(transport, browser).signIn(profile)
        }
        #expect(error == .unsupported)
        #expect(transport.requests.isEmpty)
    }

    // MARK: The app's answer

    @Test(arguments: [
        (400, ConnectorError.rejected(httpStatus: 400)), (401, .rejected(httpStatus: 401)), (429, .rateLimited),
        (500, .serverError(httpStatus: 500)), (503, .serverError(httpStatus: 503)), (201, .rejected(httpStatus: 201)),
        // The answer makes no sense: their side, and nothing about the fields of a card (`schemaChanged`).
        (200, .serverError(httpStatus: 200)),
    ])
    func aRefusedCodeKeepsOnlyTheStatus(_ status: Int, _ expected: ConnectorError) async {
        let transport = FakeTransport(
            ConnectorResponse(status: status, body: Data(#"{"error":"invalid_grant","hint":"canary"}"#.utf8)))
        let browser = FakeBrowser { "code=canary&state=\($0["state"] ?? "")" }
        let error = await connectorError { () throws(ConnectorError) in
            _ = try await Self.client(transport, browser).signIn(Self.profile())
        }
        #expect(error == expected)
        for text in printed(error as Any) { #expect(!text.contains("canary")) }
    }

    @Test func onlyABearerTokenIsTaken() throws {
        func tokens(_ json: String) -> OAuthTokens? {
            OAuthPKCEClient.tokens(in: Data(json.utf8), now: Date(timeIntervalSince1970: 0))
        }
        #expect(
            tokens(#"{"access_token":"a","token_type":"bearer"}"#)
                == OAuthTokens(access: "a", refresh: nil, expiresAt: nil, scopes: nil))
        for json in [
            "", "[]", "{}", "<html>", #"{"access_token":"a"}"#, #"{"token_type":"Bearer"}"#,
            #"{"access_token":"","token_type":"Bearer"}"#, #"{"access_token":"a","token_type":"mac"}"#,
            #"{"access_token":"a\r\nX-Evil: 1","token_type":"Bearer"}"#,
            #"{"access_token":"a","token_type":"Bearer","refresh_token":"a b"}"#,
            #"{"access_token":"a","token_type":"Bearer","expires_in":-1}"#,
            #"{"access_token":"a","token_type":"Bearer","expires_in":3599.5}"#,
            #"{"access_token":"a","token_type":"Bearer","expires_in":"3599"}"#,
            #"{"access_token":"a","token_type":"Bearer","expires_in":1e99}"#,
        ] { #expect(tokens(json) == nil, "\(json)") }
    }

    // MARK: Nothing is printed

    @Test func noSecretIsPrinted() throws {
        let secret = try #require(OAuthClientSecret("canary"))
        let pkce = try #require(PKCE(verifier: String(repeating: "canary", count: 10)))
        let tokens = OAuthTokens(access: "canary", refresh: "canary", expiresAt: nil, scopes: ["canary"])
        var profile = Self.profile()
        profile.clientID = "canary"
        profile.authorizationParameters = ["login_hint": "canary"]
        profile.tokenParameters = ["resource": "canary"]
        for text in printed(secret) + printed(pkce) + printed(tokens) + printed(profile) {
            #expect(!text.contains("canary"), "\(text)")
        }
    }

    // MARK: Fakes

    private static let never: @Sendable (Duration) async throws -> Void = { try await NeverClock().sleep(for: $0) }

    private static func profile() -> OAuthProfile {
        OAuthProfile(
            authorizationEndpoint: url("https://accounts.example.com/auth"),
            authorizationHosts: HostAllowlist(hosts: ["accounts.example.com"]),
            tokenEndpoint: url("https://oauth2.example.com/token"), clientID: "client-1", scopes: ["mail", "openid"])
    }

    private static func url(_ text: String) -> URL { URL(string: text) ?? URL(filePath: "/") }

    private static func client(
        _ transport: FakeTransport, _ browser: FakeBrowser,
        sleep: @escaping @Sendable (Duration) async throws -> Void = never
    ) -> OAuthPKCEClient {
        OAuthPKCEClient(transport: transport, openBrowser: browser.open, sleep: sleep)
    }
}

/// The app's server.
private final class FakeTransport: ConnectorTransport {
    private static let granted = ConnectorResponse(
        status: 200,
        body: Data(
            #"""
            {"access_token":"access-1","token_type":"Bearer","refresh_token":"refresh-1","expires_in":3599,
             "scope":"mail openid","id_token":"ignored"}
            """#.utf8))

    private let answer: ConnectorResponse
    private let before: @Sendable () async throws(ConnectorError) -> Void
    private let sent = Mutex<[ConnectorRequest]>([])

    init(
        _ answer: ConnectorResponse = granted,
        before: @escaping @Sendable () async throws(ConnectorError) -> Void = {}
    ) {
        (self.answer, self.before) = (answer, before)
    }

    var requests: [ConnectorRequest] { sent.withLock { $0 } }
    /// Of the first request. It holds the verifier, and a failed `#expect` prints its operands: compare outside it.
    var body: String { String(decoding: requests.first?.body ?? Data(), as: UTF8.self) }

    func send(_ request: ConnectorRequest) async throws(ConnectorError) -> ConnectorResponse {
        sent.withLock { $0.append(request) }
        try await before()
        return answer
    }
}

/// The user's browser: goes back to Lintel with the query `comeBack` makes from the page's own, or stays away.
private final class FakeBrowser: Sendable {
    private let state = Mutex<(opened: [URL], port: UInt16?)>(([], nil))
    /// One per page it was asked to open.
    let called = CountLatch()
    private let opens: Bool
    private let whileOpening: @Sendable () async -> Void
    private let address: NWEndpoint.Host
    private let comeBack: @Sendable ([String: String]) -> String?

    init(
        at address: NWEndpoint.Host = .ipv4(.loopback), opens: Bool = true,
        whileOpening: @escaping @Sendable () async -> Void = {},
        comeBack: @escaping @Sendable ([String: String]) -> String?
    ) {
        (self.address, self.opens, self.whileOpening, self.comeBack) = (address, opens, whileOpening, comeBack)
    }

    var opened: [URL] { state.withLock { $0.opened } }
    var port: UInt16? { state.withLock { $0.port } }

    @Sendable func open(_ page: URL) async -> Bool {
        let items = URLComponents(url: page, resolvingAgainstBaseURL: true)?.queryItems ?? []
        let query = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
        guard let redirect = URLComponents(string: query["redirect_uri"] ?? ""), let host = redirect.host,
            let port = redirect.port.flatMap(UInt16.init(exactly:))
        else { return false }
        state.withLock { $0 = ($0.opened + [page], port) }
        called.increment()
        await whileOpening()
        guard opens else { return false }
        guard let answer = comeBack(query) else { return true }
        guard let client = await LoopbackClient(port: port, at: address) else { return false }
        client.send(getRequest("\(redirect.path)?\(answer)", host: "\(host):\(port)"))
        _ = await client.answer()
        return true
    }
}

extension Latch {
    /// For a fake that does not listen to cancellation.
    fileprivate func waitUncancelled() async { _ = await Task { await wait(guard: .seconds(20)) }.value }
}
