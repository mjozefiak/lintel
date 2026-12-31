import Foundation
import LintelTestSupport
import Testing

@testable import LintelConnectors

/// Which addresses a connector may call, and what becomes of a call. Every request goes to a server of the test on
/// `127.0.0.1`; plain HTTP is possible there only below the address check, in `HTTPSession`.
@Suite struct ConnectorTransportTests {
    private static let hosts = HostAllowlist(hosts: ["oauth2.googleapis.com", "gmail.googleapis.com"])

    private static func request(
        _ server: LoopbackServer, _ effect: ConnectorRequest.Effect = .read, path: String = "/", body: String? = nil,
        limit: Duration = .seconds(15)
    ) -> ConnectorRequest {
        ConnectorRequest(
            method: effect == .read ? "GET" : "POST", url: server.url(path), body: body.map { Data($0.utf8) },
            effect: effect, timeLimit: limit)
    }

    // MARK: Addresses

    @Test(arguments: [
        "https://oauth2.googleapis.com/token", "https://gmail.googleapis.com", "https://OAUTH2.GoogleAPIs.com/token",
        "https://oauth2.googleapis.com:443/token?x=1", "https://oauth2.googleapis.com:/token",
    ])
    func aHostOfTheListIsAllowed(_ address: String) throws {
        #expect(Self.hosts.allows(try #require(URL(string: address))))
    }

    @Test(arguments: [
        // Not the host, though it looks like one.
        "https://evil-googleapis.com/token", "https://googleapis.com.evil.example/token",
        "https://oauth2.googleapis.com.evil.example/token", "https://evil-oauth2.googleapis.com/token",
        "https://googleapis.com/token", "https://a.oauth2.googleapis.com/token", "https://oauth2.googleapis.com./token",
        "https://oauth2.googleapis.co/token", "https://evil.example/oauth2.googleapis.com",
        "https://evil.example/?https://oauth2.googleapis.com", "https://evil.example#oauth2.googleapis.com",
        "https://oauth2.googleapis.com@evil.example/token", "https://%6Fauth2.googleapis.com/token",
        // The host, but not its HTTPS server.
        "http://oauth2.googleapis.com/token", "ftp://oauth2.googleapis.com/token", "oauth2.googleapis.com/token",
        "https://oauth2.googleapis.com:8443/token", "https://user@oauth2.googleapis.com/token",
        "https://user:pass@oauth2.googleapis.com/token", "https:///token", "file:///etc/hosts",
        "http://127.0.0.1/token", "https://127.0.0.1/token",
        // Foundation reads no user name, password or port from these.
        "https://%FF@oauth2.googleapis.com/token", "https://:%FF@oauth2.googleapis.com/token",
        "https://user:%FF@oauth2.googleapis.com/token", "https://@oauth2.googleapis.com/token",
        "https://oauth2.googleapis.com:99999999999999999999/token", "https://oauth2.googleapis.com:0/token",
        // A Cyrillic letter, as it is and in punycode.
        "https://oauth2.googleap\u{0456}s.com/token", "https://oauth2.xn--googleaps-29h.com/token",
    ])
    func everyOtherAddressIsRefused(_ address: String) throws {
        #expect(!Self.hosts.allows(try #require(URL(string: address))))
        #expect(!HostAllowlist.none.allows(try #require(URL(string: address))))
    }

    @Test func aRefusedAddressIsNeverCalled() async throws {
        let server = try await LoopbackServer.start(.answer(status: 200))
        // Plain HTTP and another port, though the host itself is on the list.
        let transport = HTTPSConnectorTransport(hosts: HostAllowlist(hosts: ["127.0.0.1"]))
        for effect in [ConnectorRequest.Effect.read, .write] {
            let error = await connectorError { () throws(ConnectorError) in
                _ = try await transport.send(Self.request(server, effect))
            }
            #expect(error == .rejected(httpStatus: nil))
        }
        #expect(server.requests.isEmpty)
    }

    // MARK: Answers

    @Test func theAnswerComesBackAsItIs() async throws {
        let server = try await LoopbackServer.start(
            .answer(status: 404, headers: ["Retry-After": "7", "Set-Cookie": "id=1"], body: Data("gone".utf8)))
        let session = HTTPSession()
        var request = Self.request(server, .write, path: "/a?b=c", body: "payload")
        request.headers = ["Authorization": "Bearer secret-token"]
        for _ in 0..<2 {
            let response = try await session.send(request)
            #expect(response.status == 404)
            #expect(response.headers["retry-after"] == "7")
            #expect(response.body == Data("gone".utf8))
        }
        #expect(server.requests.count == 2)
        for sent in server.requests {
            // A failed `#expect` prints its operands, and this one holds a token.
            let isThePost = sent.hasPrefix("POST /a?b=c HTTP/1.1\r\n")
            let hasTheToken = sent.contains("\r\nAuthorization: Bearer secret-token\r\n")
            let hasTheBody = sent.hasSuffix("\r\n\r\npayload")
            let hasACookie = sent.lowercased().contains("\r\ncookie:")
            #expect(isThePost)
            #expect(hasTheToken)
            #expect(hasTheBody)
            #expect(!hasACookie)
        }
    }

    @Test(arguments: [301, 302, 303, 307, 308], [ConnectorRequest.Effect.read, .write])
    func aRedirectIsNotFollowed(_ status: Int, _ effect: ConnectorRequest.Effect) async throws {
        let target = try await LoopbackServer.start(.answer(status: 200))
        let server = try await LoopbackServer.start(
            .answer(status: status, headers: ["Location": target.url("/stolen").absoluteString]))
        let error = await connectorError { () throws(ConnectorError) in
            _ = try await HTTPSession().send(Self.request(server, effect, body: effect == .write ? "x" : nil))
        }
        // A write that was redirected may have been done before the answer.
        #expect(error == (effect == .write ? .unknownOutcome : .rejected(httpStatus: status)))
        #expect(server.requests.count == 1)
        #expect(target.requests.isEmpty)
    }

    @Test(
        arguments: [
            #"Basic realm="x""#, #"Digest realm="x", nonce="n", qop="auth""#, "Negotiate", "NTLM", #"Bearer realm="x""#,
        ], [ConnectorRequest.Effect.read, .write])
    func aServerThatAsksForAPasswordGetsTheRequestOnce(
        _ challenge: String, _ effect: ConnectorRequest.Effect
    ) async throws {
        let server = try await LoopbackServer.start(
            .answer(status: 401, headers: ["WWW-Authenticate": challenge], body: Data("no".utf8)))
        for token in [nil, "Bearer secret-token"] {
            let before = server.requests.count
            var request = Self.request(server, effect, body: effect == .write ? "payload" : nil)
            request.headers["Authorization"] = token
            let response = try await HTTPSession().send(request)
            #expect(response.status == 401)
            #expect(response.headers["www-authenticate"] == challenge)
            #expect(server.requests.count == before + 1)
        }
    }

    @Test(arguments: [
        "Host", "host", "HOST", "Host ", " Host", "X\r\nHost", "X: 1\r\nHost", "X\nHost", "X:", "", "Hóst",
    ])
    func aHeaderThatCouldNameAnotherServerIsRefused(_ name: String) async throws {
        let server = try await LoopbackServer.start(.answer(status: 200))
        var request = Self.request(server, .write, body: "payload")
        request.headers = ["Accept": "text/html", name: "evil.example"]
        let error = await connectorError { () throws(ConnectorError) in _ = try await HTTPSession().send(request) }
        #expect(error == .rejected(httpStatus: nil))
        #expect(server.requests.isEmpty)
    }

    @Test(arguments: ["", "GET /", "POST /other HTTP/1.1\r\nHost: evil.example\r\nX:", "GET\n", "PÓST"])
    func aMethodThatIsNotOneWordIsRefused(_ method: String) async throws {
        let server = try await LoopbackServer.start(.answer(status: 200))
        var request = Self.request(server)
        request.method = method
        let error = await connectorError { () throws(ConnectorError) in _ = try await HTTPSession().send(request) }
        #expect(error == .rejected(httpStatus: nil))
        #expect(server.requests.isEmpty)
    }

    @Test(arguments: ["a\r\nHost: evil.example", "a\nb", "a\r", "\0", "a\u{7F}", "a\tb"])
    func aHeaderValueWithAControlCharacterIsRefused(_ value: String) async throws {
        let server = try await LoopbackServer.start(.answer(status: 200))
        var request = Self.request(server)
        request.headers = ["X-Name": value]
        let error = await connectorError { () throws(ConnectorError) in _ = try await HTTPSession().send(request) }
        #expect(error == .rejected(httpStatus: nil))
        #expect(server.requests.isEmpty)
        request.headers = ["X-Name": "a b; ~é"]
        #expect(try await HTTPSession().send(request).status == 200)
    }

    // MARK: Sizes

    @Test func anAnswerOverTheLimitIsDropped() async throws {
        let whole = try await LoopbackServer.start(
            .answer(status: 200, body: Data(count: HTTPSession.responseLimit)))
        #expect(try await HTTPSession().send(Self.request(whole)).body.count == 1 << 20)

        let over = try await LoopbackServer.start(
            .answer(status: 200, body: Data(count: HTTPSession.responseLimit + 1)))
        let read = await connectorError { () throws(ConnectorError) in
            _ = try await HTTPSession().send(Self.request(over))
        }
        #expect(read == .serverError(httpStatus: 200))
        let write = await connectorError { () throws(ConnectorError) in
            _ = try await HTTPSession().send(Self.request(over, .write, body: "x"))
        }
        #expect(write == .unknownOutcome)
    }

    @Test func aRequestOverTheLimitIsNotSent() async throws {
        let server = try await LoopbackServer.start(.answer(status: 200))
        var request = Self.request(server, .write)
        request.body = Data(count: HTTPSession.requestLimit + 1)
        let error = await connectorError { () throws(ConnectorError) in _ = try await HTTPSession().send(request) }
        #expect(error == .rejected(httpStatus: nil))
        #expect(server.requests.isEmpty)
        request.body = Data(count: HTTPSession.requestLimit)
        #expect(try await HTTPSession().send(request).status == 200)
    }

    // MARK: Calls that do not finish

    @Test(arguments: [
        (ConnectorRequest.Effect.read, ConnectorError.timeout), (.write, .unknownOutcome),
    ])
    func aSilentServerEndsAtTheTimeLimit(_ effect: ConnectorRequest.Effect, _ expected: ConnectorError) async throws {
        let server = try await LoopbackServer.start(.silence)
        let clock = TestClock()
        let session = HTTPSession(sleep: clock.sleeper)
        let call = Task {
            await connectorError { () throws(ConnectorError) in
                // No body: what was sent shows only in the metrics.
                _ = try await session.send(Self.request(server, effect, limit: .seconds(50)))
            }
        }
        await server.arrived.wait(atLeast: 1)
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(49))
        #expect(clock.sleeperCount == 1)
        clock.advance(by: .seconds(1))
        #expect(clock.sleeperCount == 0)
        #expect(await call.value == expected)
    }

    @Test func theLimitIsFifteenSecondsUnlessTheCallSaysOtherwise() throws {
        let url = try #require(URL(string: "https://oauth2.googleapis.com"))
        #expect(ConnectorRequest(method: "GET", url: url, effect: .read).timeLimit == .seconds(15))
    }

    @Test(arguments: [
        (ConnectorRequest.Effect.read, ConnectorError.offline), (.write, .unknownOutcome),
    ])
    func aConnectionLostAfterTheRequest(_ effect: ConnectorRequest.Effect, _ expected: ConnectorError) async throws {
        let server = try await LoopbackServer.start(.hangUp)
        let error = await connectorError { () throws(ConnectorError) in
            _ = try await HTTPSession().send(Self.request(server, effect))
        }
        #expect(error == expected)
        #expect(!server.requests.isEmpty)
    }

    @Test(arguments: [ConnectorRequest.Effect.read, .write])
    func aServerThatIsNotThereIsOffline(_ effect: ConnectorRequest.Effect) async throws {
        let server = try await LoopbackServer.start(.silence)
        server.stop()
        await pollUntil("the port is free") { await LoopbackClient(port: server.port) == nil }
        let error = await connectorError { () throws(ConnectorError) in
            _ = try await HTTPSession().send(Self.request(server, effect, body: effect == .write ? "x" : nil))
        }
        #expect(error == .offline)
    }

    @Test(arguments: [ConnectorRequest.Effect.read, .write])
    func aServerThatDoesNotSpeakTLSIsNotOffline(_ effect: ConnectorRequest.Effect) async throws {
        let server = try await LoopbackServer.start(.plainText)
        var request = Self.request(server, effect, body: effect == .write ? "x" : nil)
        request.url = try #require(URL(string: "https://127.0.0.1:\(server.port)/"))
        let sent = request
        let error = await connectorError { () throws(ConnectorError) in _ = try await HTTPSession().send(sent) }
        #expect(error == .serverError(httpStatus: nil))
    }

    @Test(arguments: [
        (ConnectorRequest.Effect.read, ConnectorError.timeout), (.write, .unknownOutcome),
    ])
    func aCancelledCallEndsAtOnce(_ effect: ConnectorRequest.Effect, _ expected: ConnectorError) async throws {
        let server = try await LoopbackServer.start(.silence)
        let session = HTTPSession(sleep: { try await NeverClock().sleep(for: $0) })
        let call = Task {
            await connectorError { () throws(ConnectorError) in _ = try await session.send(Self.request(server, effect))
            }
        }
        await server.arrived.wait(atLeast: 1)
        call.cancel()
        #expect(await call.value == expected)
    }

    /// The server takes the connection and never finishes the TLS greeting, so the request itself cannot have started
    /// when the call ends. A write is still `unknownOutcome`: the system may finish connecting later and send it.
    @Test(
        arguments: [true, false],
        [
            (ConnectorRequest.Effect.read, ConnectorError.timeout), (.write, .unknownOutcome),
        ])
    func aCallThatEndsWhileItConnects(
        byTheCaller: Bool, _ expected: (effect: ConnectorRequest.Effect, error: ConnectorError)
    ) async throws {
        let server = try await LoopbackServer.start(.silence)
        let clock = TestClock()
        let session = HTTPSession(sleep: clock.sleeper)
        var request = Self.request(server, expected.effect, body: expected.effect == .write ? "x" : nil)
        request.url = try #require(URL(string: "https://127.0.0.1:\(server.port)/"))
        let call = Task { [request] in
            await connectorError { () throws(ConnectorError) in _ = try await session.send(request) }
        }
        await server.touched.wait(atLeast: 1)
        await clock.waitForSleepers(1)
        if byTheCaller { call.cancel() } else { clock.advance(by: request.timeLimit) }
        #expect(await call.value == expected.error)
        #expect(server.requests.isEmpty)
    }

    @Test(arguments: [Duration.zero, .seconds(-1)], [ConnectorRequest.Effect.read, .write])
    func aCallWithoutTimeIsNotStarted(_ limit: Duration, _ effect: ConnectorRequest.Effect) async throws {
        let server = try await LoopbackServer.start(.answer(status: 200))
        let clock = TestClock()
        let error = await connectorError { () throws(ConnectorError) in
            _ = try await HTTPSession(sleep: clock.sleeper).send(Self.request(server, effect, limit: limit))
        }
        #expect(error == .timeout)
        #expect(server.requests.isEmpty)
        // No timer was set either: the call did not start.
        #expect(clock.sleepCalls == 0)
    }

    @Test func onlyAnAttemptOnRecordProvesThatNothingStarted() {
        #expect(HTTPExchange.requestStarted([]) == nil)
        #expect(HTTPExchange.requestStarted([nil]) == false)
        #expect(HTTPExchange.requestStarted([nil, nil]) == false)
        #expect(HTTPExchange.requestStarted([nil, Date(timeIntervalSince1970: 0)]) == true)
    }

    @Test func aCallerThatIsGoneSendsNothing() async throws {
        let server = try await LoopbackServer.start(.answer(status: 200))
        let clock = TestClock()
        let session = HTTPSession(sleep: clock.sleeper)
        for _ in 0..<20 {
            let gate = Latch()
            let call = Task {
                await gate.wait()
                return await connectorError { () throws(ConnectorError) in
                    _ = try await session.send(Self.request(server, .write))
                }
            }
            call.cancel()
            gate.open()
            #expect(await call.value == .timeout)
        }
        #expect(server.requests.isEmpty)
        // Not even started: a call that starts sets its timer first.
        #expect(clock.sleepCalls == 0)
    }

    /// `expire` first notes that the call is over and then cancels the task. Between the two the call must not start:
    /// the note is made here with the cancellation going to another task, so it never reaches this one.
    @Test(arguments: [ConnectorRequest.Effect.read, .write])
    func aCallThatIsOverDoesNotStartWhileItsCancellationIsOnTheWay(_ effect: ConnectorRequest.Effect) async throws {
        let server = try await LoopbackServer.start(.answer(status: 200))
        let session = URLSession(configuration: HTTPSession.configuration())
        defer { session.invalidateAndCancel() }
        let exchange = HTTPExchange(effect: effect, limit: 1 << 10)
        let call = session.dataTask(with: server.url())
        call.delegate = exchange
        exchange.expire(session.dataTask(with: server.url()))
        let outcome = await withCheckedContinuation { exchange.start(call, $0) }
        let error = await connectorError { () throws(ConnectorError) in _ = try outcome.get() }
        #expect(error == .timeout)
        #expect(call.state == .suspended)
        #expect(server.requests.isEmpty)
    }

    @Test func onlyAWriteThatProvablySentNothingMayBeTriedAgain() {
        func error(
            _ effect: ConnectorRequest.Effect, _ started: Bool?, _ expired: Bool, _ status: Int? = nil,
            bytes: Int64 = 0, cause: URLError.Code? = nil
        ) -> ConnectorError {
            .unfinished(
                effect, bytesSent: bytes, requestStarted: started, isExpired: expired, tooLargeAnswer: status,
                cause: cause)
        }
        #expect(error(.write, true, true) == .unknownOutcome)
        #expect(error(.write, true, false) == .unknownOutcome)
        #expect(error(.write, true, false, 200) == .unknownOutcome)
        // The system did not say whether it started: that proves nothing.
        #expect(error(.write, nil, true) == .unknownOutcome)
        #expect(error(.write, nil, false) == .unknownOutcome)
        #expect(error(.write, false, false, bytes: 1) == .unknownOutcome)
        // Ended from this side, by Lintel or by the system's own limit: not started yet, but it may still go out.
        #expect(error(.write, false, true) == .unknownOutcome)
        #expect(error(.write, false, false, cause: .timedOut) == .unknownOutcome)
        // A reason nobody knows is not the internet connection.
        #expect(error(.write, false, false) == .serverError(httpStatus: nil))
        #expect(error(.read, true, true) == .timeout)
        #expect(error(.read, true, false) == .serverError(httpStatus: nil))
        #expect(error(.read, true, false, cause: .unknown) == .serverError(httpStatus: nil))
        #expect(error(.read, true, false, 200) == .serverError(httpStatus: 200))
        #expect(error(.read, false, false, cause: .timedOut) == .timeout)
        for cause in [
            URLError.Code.notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost,
            .dnsLookupFailed, .internationalRoamingOff, .dataNotAllowed, .callIsActive,
        ] {
            #expect(error(.read, false, false, cause: cause) == .offline)
            #expect(error(.write, false, false, cause: cause) == .offline)
            #expect(error(.write, true, false, cause: cause) == .unknownOutcome)
        }
        // The server was reached, so it is not the internet connection.
        for cause in [
            URLError.Code.serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
            .serverCertificateHasUnknownRoot, .secureConnectionFailed, .badServerResponse, .cannotParseResponse,
        ] {
            #expect(error(.read, true, false, cause: cause) == .serverError(httpStatus: nil))
            #expect(error(.write, false, false, cause: cause) == .serverError(httpStatus: nil))
            #expect(error(.write, true, false, cause: cause) == .unknownOutcome)
        }
    }

    // MARK: What is kept and shown

    @Test func theSessionKeepsNothing() {
        let configuration = HTTPSession.configuration()
        #expect(configuration.urlCache == nil)
        #expect(configuration.httpCookieStorage == nil)
        #expect(configuration.urlCredentialStorage == nil)
        #expect(!configuration.httpShouldSetCookies)
        // `nil` is the system's proxy, which a company network may need.
        #expect(configuration.connectionProxyDictionary == nil)
    }

    @Test func requestsAndAnswersPrintNoContent() throws {
        let request = ConnectorRequest(
            method: "POST", url: try #require(URL(string: "https://gmail.googleapis.com/ingrid@nordlys.example")),
            headers: ["Authorization": "Bearer canary"], body: Data("canary".utf8), effect: .write)
        let response = ConnectorResponse(status: 200, headers: ["x": "canary"], body: Data("canary".utf8))
        for text in printed(request) + printed(response) {
            #expect(!text.contains("canary") && !text.contains("nordlys") && !text.contains("6 bytes"), "\(text)")
        }
    }
}

/// Every way a value can end up in a message.
func printed(_ value: some Any) -> [String] {
    var dumped = ""
    dump(value, to: &dumped)
    return ["\(value)", String(reflecting: value), dumped, "\(Optional(value) as Any)", "\([value])"]
}
