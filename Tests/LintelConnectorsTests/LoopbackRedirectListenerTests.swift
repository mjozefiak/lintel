import Foundation
import LintelTestSupport
import Network
import Synchronization
import Testing

@testable import LintelConnectors

/// The one-time listener the browser returns to. The "browser" is a plain connection of the test.
@Suite struct LoopbackRedirectListenerTests {
    private static let never: @Sendable (Duration) async throws -> Void = { try await NeverClock().sleep(for: $0) }
    private static let redirect = LoopbackRedirect(host: .address, port: 50_000)

    private static func verdict(_ request: String, _ redirect: LoopbackRedirect = redirect)
        -> LoopbackRedirect.Verdict
    {
        redirect.verdict(on: Data(request.replacing("\r\n\r\n", with: "").utf8))
    }

    private func query(_ wait: LoopbackRedirectListener.Wait) -> [String: String]? {
        if case .arrived(let query) = wait { query } else { nil }
    }

    // MARK: One request

    @Test func onlyTheBrowsersReturnIsACallback() {
        let host = "127.0.0.1:50000"
        #expect(
            Self.verdict(getRequest("/callback?code=a%2Fb+c&state=s%3D", host: host))
                == .callback(["code": "a/b c", "state": "s="]))
        #expect(Self.verdict(getRequest("/callback", host: host)) == .callback([:]))
        // A query that cannot be read, or a name that comes twice, still is the one return; it has no values.
        for query in ["state=a&state=b", "code=%", "code=%FF", "state=a&st%61te=b"] {
            #expect(Self.verdict(getRequest("/callback?\(query)", host: host)) == .callback(nil), "\(query)")
        }
    }

    @Test(arguments: [
        "/", "/favicon.ico", "/callback/", "/callbacks?code=a", "/Callback", "/%63allback", "//callback",
        "/x/../callback", "/callback#code=a", "http://127.0.0.1:50000/callback", "*", "",
    ])
    func everyOtherPathIsRefused(_ target: String) {
        #expect(Self.verdict(getRequest(target, host: "127.0.0.1:50000")) == .refused(404))
    }

    @Test(arguments: ["POST", "HEAD", "PUT", "OPTIONS", "get", ""])
    func everyOtherMethodIsRefused(_ method: String) {
        #expect(
            Self.verdict(getRequest("/callback?code=a", host: "127.0.0.1:50000", method: method)) == .refused(405))
    }

    @Test(arguments: [
        "127.0.0.1", "127.0.0.1:50001", "localhost:50000", "[::1]:50000", "evil.example:50000", "evil.example",
        "127.0.0.1:50000.evil.example", "127.0.0.1:50000, evil.example", "",
    ])
    func everyOtherHostIsRefused(_ host: String) {
        #expect(Self.verdict(getRequest("/callback?code=a", host: host)) == .refused(400))
    }

    @Test func aRequestThatIsNotHTTPIsRefused() {
        for request in [
            "", "GET /callback", "GET /callback HTTP/2\r\nHost: 127.0.0.1:50000", "GET /callback HTTP/1.1",
            "GET /callback x HTTP/1.1\r\nHost: 127.0.0.1:50000",
            "GET /callback HTTP/1.1\r\nHost: 127.0.0.1:50000\r\nHost: 127.0.0.1:50000",
        ] {
            #expect(Self.verdict(request) == .refused(400), "\(request)")
        }
        #expect(Self.redirect.verdict(on: Data([0xFF, 0xFE])) == .refused(400))
    }

    // MARK: Addresses

    @Test func theAddressIsTheOneTheWebsiteLists() throws {
        #expect(LoopbackRedirect(host: .address, port: 51_004).uri == "http://127.0.0.1:51004/callback")
        #expect(LoopbackRedirect(host: .localhost, port: 51_004).uri == "http://localhost:51004/callback")
        // `docs/connector-sign-in.md` is what the website's client metadata document is written from (step 0.2b).
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let document = try String(contentsOf: root.appending(path: "docs/connector-sign-in.md"), encoding: .utf8)
        let listed = document.matches(of: /(?m)^ +"(http:[^"]+)",?$/).map { String($0.1) }
        #expect(listed == LoopbackRedirect.Host.allCases.map { "http://\($0.rawValue)\(LoopbackRedirect.path)" })
    }

    @Test(arguments: [NWEndpoint.Host.ipv4(.loopback), .ipv6(.loopback)])
    func localhostArrivesWhicheverAddressTheBrowserPicks(_ address: NWEndpoint.Host) async throws {
        let listener = try await LoopbackRedirectListener.start(host: .localhost)
        defer { listener.close() }
        #expect(listener.redirect.port >= 49_152, "the system's dynamic range")
        let client = try #require(await LoopbackClient(port: listener.redirect.port, at: address))
        client.send(getRequest("/callback?code=a&state=b", host: "localhost:\(listener.redirect.port)"))
        let answer = await client.answer()
        #expect(answer.hasPrefix("HTTP/1.1 200 OK\r\n"))
        #expect(query(await listener.wait(within: .seconds(300), sleep: Self.never)) == ["code": "a", "state": "b"])
    }

    /// An app that takes one address only (Linear): the fixed port, either name, a browser on either loopback
    /// address, and nothing bound anywhere else.
    @Test(
        arguments: [LoopbackRedirect.Host.localhost, .address],
        [NWEndpoint.Host.ipv4(.loopback), .ipv6(.loopback)])
    func aFixedPortAnswersOnBothLoopbackAddresses(
        _ name: LoopbackRedirect.Host, _ address: NWEndpoint.Host
    ) async throws {
        let fixed = try Self.freePort()
        let bound = Mutex<[NWEndpoint?]>([])
        let listener = try await LoopbackRedirectListener.start(host: name, port: fixed) { host, port, queue in
            let binding = await LoopbackRedirectListener.bind(host, port, queue)
            bound.withLock { $0.append(binding.listener?.parameters.requiredLocalEndpoint) }
            return binding
        }
        defer { listener.close() }
        let port = try #require(NWEndpoint.Port(rawValue: fixed))
        #expect(
            bound.withLock { $0 }
                == [.hostPort(host: .ipv4(.loopback), port: port), .hostPort(host: .ipv6(.loopback), port: port)])
        let client = try #require(await LoopbackClient(port: fixed, at: address))
        client.send(getRequest("/callback?code=a&state=b", host: "\(name.rawValue):\(fixed)"))
        #expect(await client.answer().hasPrefix("HTTP/1.1 200 OK\r\n"))
        #expect(query(await listener.wait(within: .seconds(300), sleep: Self.never)) == ["code": "a", "state": "b"])
    }

    /// Another program on `::1` alone, where a browser that resolves `localhost` may go first: the sign-in does not
    /// start, and says which port.
    @Test(arguments: [LoopbackRedirect.Host.localhost, .address])
    func aFixedPortTakenOnTheSecondAddressIsSaid(_ name: LoopbackRedirect.Host) async throws {
        let other = try OtherProgram(port: 0, AF_INET6, [])
        await #expect(throws: ConnectorError.portInUse(other.port)) {
            _ = try await LoopbackRedirectListener.start(host: name, port: other.port)
        }
        withExtendedLifetime(other) {}
    }

    @Test func itListensOnlyOnTheLoopbackAddresses() async throws {
        let bound = Mutex<[NWEndpoint?]>([])
        let listener = try await LoopbackRedirectListener.start(host: .address) { host, port, queue in
            let binding = await LoopbackRedirectListener.bind(host, port, queue)
            bound.withLock { $0.append(binding.listener?.parameters.requiredLocalEndpoint) }
            return binding
        }
        defer { listener.close() }
        let port = try #require(NWEndpoint.Port(rawValue: listener.redirect.port))
        // `start` may have tried more than one port; the last two are the ones it kept.
        #expect(
            bound.withLock { Array($0.suffix(2)) }
                == [.hostPort(host: .ipv4(.loopback), port: .any), .hostPort(host: .ipv6(.loopback), port: port)])
    }

    @Test func aPortThatIsTakenOnOneAddressIsNotUsed() async throws {
        let calls = Mutex<[NWEndpoint.Port]>([])
        let listener = try await LoopbackRedirectListener.start(host: .localhost) { host, port, queue in
            if case .ipv6 = host {
                calls.withLock { $0.append(port) }
                if calls.withLock({ $0.count }) < 3 { return .taken }
            }
            return await LoopbackRedirectListener.bind(host, port, queue)
        }
        defer { listener.close() }
        let tried = calls.withLock { $0.map(\.rawValue) }
        #expect(tried.count == 3)
        #expect(listener.redirect.port == tried.last)
    }

    private static let sharing: [[Int32]] = [[], [SO_REUSEADDR], [SO_REUSEPORT], [SO_REUSEADDR, SO_REUSEPORT]]

    /// Whatever the other program asks for: nothing, or to share the address, the port or both.
    @Test(arguments: sharing, [AF_INET, AF_INET6])
    func nobodyElseGetsThePort(_ options: [Int32], _ family: Int32) async throws {
        let listener = try await LoopbackRedirectListener.start(host: .address)
        defer { listener.close() }
        #expect(throws: POSIXError(.EADDRINUSE)) {
            _ = try OtherProgram(port: listener.redirect.port, family, options)
        }
        // The same attempt works on a port that is free.
        #expect(try OtherProgram(port: 0, family, options).port != 0)
    }

    /// The second listener of a sign-in asks for the port of the first, which another program may have in the other
    /// address family. It does not join that program, even if the program would share.
    @Test(arguments: sharing, [AF_INET, AF_INET6])
    func aPortThatAnotherProgramWouldShareIsTaken(_ options: [Int32], _ family: Int32) async throws {
        let other = try OtherProgram(port: 0, family, options)
        let host = family == AF_INET ? NWEndpoint.Host.ipv4(.loopback) : .ipv6(.loopback)
        let port = try #require(NWEndpoint.Port(rawValue: other.port))
        let binding = await LoopbackRedirectListener.bind(host, port, DispatchQueue(label: "lintel.tests.join"))
        defer { binding.listener?.cancel() }
        guard case .taken = binding else {
            Issue.record("the port is shared")
            return
        }
    }

    @Test func aPortAnotherProgramHasIsTaken() async throws {
        let listener = try await LoopbackRedirectListener.start(host: .address)
        defer { listener.close() }
        let port = try #require(NWEndpoint.Port(rawValue: listener.redirect.port))
        for host in [NWEndpoint.Host.ipv4(.loopback), .ipv6(.loopback)] {
            let second = await LoopbackRedirectListener.bind(host, port, DispatchQueue(label: "lintel.tests.second"))
            guard case .taken = second else {
                second.listener?.cancel()
                Issue.record("\(host) was bound twice")
                continue
            }
        }
    }

    @Test func aMacWithoutIPv6StillSignsIn() async throws {
        let listener = try await LoopbackRedirectListener.start(host: .address) { host, port, queue in
            if case .ipv6 = host { return .noAddress }
            return await LoopbackRedirectListener.bind(host, port, queue)
        }
        defer { listener.close() }
        #expect(await LoopbackClient(port: listener.redirect.port) != nil)
    }

    // MARK: A fixed port (an app that accepts only its registered address)

    /// A port that was free a moment ago on both loopback addresses, below the range the system takes ports from by
    /// itself (49152 and up on macOS): in there a connection of another test or program can hold the number again
    /// before the test listens on it.
    private static func freePort() throws -> UInt16 {
        for _ in 0..<100 {
            let port = UInt16.random(in: 20_000..<49_152)
            if (try? OtherProgram(port: port, AF_INET, [])) != nil,
                (try? OtherProgram(port: port, AF_INET6, [])) != nil
            {
                return port
            }
        }
        throw POSIXError(.EADDRINUSE)
    }

    @Test func aFixedPortIsTheOneThatListens() async throws {
        let port = try Self.freePort()
        let listener = try await LoopbackRedirectListener.start(host: .address, port: port)
        defer { listener.close() }
        #expect(listener.redirect.uri == "http://127.0.0.1:\(port)/callback")
        let client = try #require(await LoopbackClient(port: port))
        client.send(getRequest("/callback?code=a&state=b", host: "127.0.0.1:\(port)"))
        #expect(await client.answer().hasPrefix("HTTP/1.1 200 OK\r\n"))
        // The next sign-in gets the same port at once, although a connection was just closed on it.
        listener.close()
        let again = try await LoopbackRedirectListener.start(host: .address, port: port)
        defer { again.close() }
        #expect(again.redirect.port == port)
    }

    /// Another program on the port ends the sign-in: no other port is tried.
    @Test(arguments: sharing, [AF_INET, AF_INET6])
    func aFixedPortThatIsTakenIsNotReplaced(_ options: [Int32], _ family: Int32) async throws {
        let other = try OtherProgram(port: 0, family, options)
        let port = other.port
        let error = await connectorError { () throws(ConnectorError) in
            let listener = try await LoopbackRedirectListener.start(host: .address, port: port)
            listener.close()
        }
        #expect(error == .portInUse(port))
    }

    /// The port of the sign-in before is let go a few milliseconds after `close()`. No real fixed port is bound: the
    /// first listener takes one of the system's.
    @Test func aFixedPortThatIsStillClosingIsTriedAgain() async throws {
        let tries = Mutex(0)
        let paused = Mutex<[Duration]>([])
        let listener = try await LoopbackRedirectListener.start(
            host: .address, port: 1234,
            bind: { host, port, queue in
                guard host == .ipv4(.loopback) else { return await LoopbackRedirectListener.bind(host, port, queue) }
                let attempt = tries.withLock {
                    $0 += 1
                    return $0
                }
                if attempt <= 3 { return .taken }
                return await LoopbackRedirectListener.bind(host, .any, queue)
            },
            pause: { duration in paused.withLock { $0.append(duration) } })
        defer { listener.close() }
        #expect(tries.withLock { $0 } == 4)
        #expect(paused.withLock { $0.count } == 3)
    }

    @Test func aFixedPortThatStaysTakenIsGivenUpWithinHalfASecond() async {
        let tries = Mutex(0)
        let paused = Mutex<[Duration]>([])
        let error = await connectorError { () throws(ConnectorError) in
            _ = try await LoopbackRedirectListener.start(
                host: .address, port: 1234,
                bind: { _, _, _ in
                    tries.withLock { $0 += 1 }
                    return .taken
                },
                pause: { duration in paused.withLock { $0.append(duration) } })
        }
        #expect(error == .portInUse(1234))
        #expect(tries.withLock { $0 } > 1)
        let waited = paused.withLock { $0.reduce(Duration.zero, +) }
        #expect(waited > .zero && waited <= .milliseconds(500))
    }

    @Test func aMacThatGivesNoPortIsAnError() async {
        let error = await connectorError { () throws(ConnectorError) in
            _ = try await LoopbackRedirectListener.start(host: .address) { _, _, _ in .taken }
        }
        #expect(error == .unsupported)
    }

    // MARK: One use

    @Test func theFirstReturnEndsIt() async throws {
        let listener = try await LoopbackRedirectListener.start(host: .address)
        let port = listener.redirect.port
        let host = "127.0.0.1:\(port)"
        // Connected before the first one is answered, so only the listener can refuse it.
        let second = try #require(await LoopbackClient(port: port))
        let first = try #require(await LoopbackClient(port: port))
        first.send(getRequest("/callback?code=first", host: host))
        #expect(await first.answer().hasPrefix("HTTP/1.1 200 OK\r\n"))
        second.send(getRequest("/callback?code=second", host: host))
        #expect(await second.answer() == "")
        await expectClosed(port)
        #expect(query(await listener.wait(within: .seconds(300), sleep: Self.never)) == ["code": "first"])
        // Nothing is left for another wait. The limit only turns a hang into a failure.
        guard case .ended = await listener.wait(within: .seconds(10), sleep: { try await Task.sleep(for: $0) }) else {
            Issue.record("the listener still waits")
            return
        }
    }

    @Test func ofManyAtOnceOnlyOneIsTheReturn() async throws {
        let listener = try await LoopbackRedirectListener.start(host: .address)
        let port = listener.redirect.port
        var clients: [LoopbackClient] = []
        for _ in 0..<8 { clients.append(try #require(await LoopbackClient(port: port))) }
        let answers = await withTaskGroup(of: String.self) { group in
            for (index, client) in clients.enumerated() {
                group.addTask {
                    client.send(getRequest("/callback?code=\(index)", host: "127.0.0.1:\(port)"))
                    return await client.answer()
                }
            }
            return await group.reduce(into: [String]()) { $0.append($1) }
        }
        #expect(answers.filter { $0.hasPrefix("HTTP/1.1 200 OK\r\n") }.count == 1)
        #expect(answers.filter(\.isEmpty).count == 7)
    }

    @Test func aRefusedRequestDoesNotUseItUp() async throws {
        let listener = try await LoopbackRedirectListener.start(host: .address)
        defer { listener.close() }
        let port = listener.redirect.port
        let host = "127.0.0.1:\(port)"
        for (request, status) in [
            (getRequest("/favicon.ico", host: host), 404),
            (getRequest("/callback?code=x", host: host, method: "POST"), 405),
            (getRequest("/callback?code=x", host: "evil.example"), 400),
            ("GET /callback?code=" + String(repeating: "x", count: 40_000), 431),
            (getRequest("/callback?code=" + String(repeating: "x", count: 16 << 10), host: host), 431),
        ] {
            let client = try #require(await LoopbackClient(port: port))
            client.send(request)
            #expect(await client.answer().hasPrefix("HTTP/1.1 \(status) Refused\r\n"))
        }
        let browser = try #require(await LoopbackClient(port: port))
        browser.send(getRequest("/callback?code=real", host: host))
        #expect(query(await listener.wait(within: .seconds(300), sleep: Self.never)) == ["code": "real"])
    }

    @Test func aRequestAsLongAsTheLimitIsTaken() async throws {
        for (extra, status) in [(0, "200 OK"), (1, "431 Refused")] {
            let listener = try await LoopbackRedirectListener.start(host: .address)
            defer { listener.close() }
            let host = "127.0.0.1:\(listener.redirect.port)"
            let rest = getRequest("/callback?code=", host: host).utf8.count
            let code = String(repeating: "x", count: (16 << 10) - rest + extra)
            let client = try #require(await LoopbackClient(port: listener.redirect.port))
            client.send(getRequest("/callback?code=\(code)", host: host))
            #expect(await client.answer().hasPrefix("HTTP/1.1 \(status)\r\n"))
        }
    }

    @Test func connectionsThatSayNothingDoNotBlockTheBrowser() async throws {
        let listener = try await LoopbackRedirectListener.start(host: .address)
        defer { listener.close() }
        let port = listener.redirect.port
        var silent: [LoopbackClient] = []
        for _ in 0..<40 { if let client = await LoopbackClient(port: port) { silent.append(client) } }
        #expect(silent.count == 40)
        let browser = try #require(await LoopbackClient(port: port))
        let request = getRequest("/callback?code=real", host: "127.0.0.1:\(port)")
        // In two parts, as a network may deliver it.
        browser.send(String(request.prefix(30)))
        browser.send(String(request.dropFirst(30)))
        #expect(query(await listener.wait(within: .seconds(300), sleep: Self.never)) == ["code": "real"])
    }

    // MARK: The end without a browser

    @Test func nobodyComingBackEndsTheWait() async throws {
        let listener = try await LoopbackRedirectListener.start(host: .address)
        let clock = TestClock()
        let wait = Task { await listener.wait(within: .seconds(300), sleep: clock.sleeper) }
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(299))
        #expect(clock.sleeperCount == 1)
        clock.advance(by: .seconds(1))
        #expect(clock.finish() == 0)
        guard case .timedOut = await wait.value else {
            Issue.record("the wait did not time out")
            return
        }
        listener.close()
        await expectClosed(listener.redirect.port)
    }

    @Test func closingFreesThePortAndEndsTheWait() async throws {
        let listener = try await LoopbackRedirectListener.start(host: .address)
        let open = try #require(await LoopbackClient(port: listener.redirect.port))
        listener.close()
        listener.close()
        guard case .ended = await listener.wait(within: .seconds(300), sleep: Self.never) else {
            Issue.record("the wait did not end")
            return
        }
        #expect(await open.answer() == "")
        await expectClosed(listener.redirect.port)
    }

    @Test func cancellingTheTaskEndsTheWait() async throws {
        let listener = try await LoopbackRedirectListener.start(host: .address)
        defer { listener.close() }
        let clock = TestClock()
        let wait = Task { await listener.wait(within: .seconds(300), sleep: clock.sleeper) }
        await clock.waitForSleepers(1)
        wait.cancel()
        guard case .ended = await wait.value else {
            Issue.record("the wait did not end")
            return
        }
    }

    // MARK: Nothing is printed

    @Test func theCodeIsNotPrinted() async throws {
        let listener = try await LoopbackRedirectListener.start(host: .address)
        let host = "127.0.0.1:\(listener.redirect.port)"
        let request = getRequest("/callback?code=canary", host: host)
        let verdict = listener.redirect.verdict(on: Data(request.dropLast(4).utf8))
        #expect(verdict == .callback(["code": "canary"]))
        let browser = try #require(await LoopbackClient(port: listener.redirect.port))
        browser.send(request)
        _ = await browser.answer()
        // Before the wait the listener itself holds the code.
        let held = printed(listener)
        let wait = await listener.wait(within: .seconds(300), sleep: Self.never)
        #expect(query(wait) == ["code": "canary"])
        for text in held + printed(verdict) + printed(wait) { #expect(!text.contains("canary"), "\(text)") }
    }

    // MARK: The page

    @Test func thePageRepeatsNothingAndLoadsNothing() async throws {
        var pages: Set<String> = []
        for query in ["code=canary&state=<script>canary</script>", "error=access_denied&error_description=canary"] {
            let listener = try await LoopbackRedirectListener.start(host: .address)
            // Also keeps the listener alive: it is not used again, and once it is gone the port refuses.
            defer { listener.close() }
            let port = listener.redirect.port
            let client = try #require(await LoopbackClient(port: port))
            client.send(getRequest("/callback?\(query)", host: "127.0.0.1:\(port)"))
            pages.insert(await client.answer())
        }
        #expect(pages.count == 1)
        let page = try #require(pages.first)
        #expect(!page.contains("canary"))
        #expect(page.contains("You can close this tab and go back to Lintel."))
        #expect(page.firstMatch(of: /(?i)src=|href=|<script|url\(|https?:\/\//) == nil)
        for header in [
            "Content-Security-Policy: default-src 'none'", "Referrer-Policy: no-referrer", "Cache-Control: no-store",
            "X-Content-Type-Options: nosniff",
        ] { #expect(page.contains("\r\n\(header)"), "\(header)") }
        let parts = page.components(separatedBy: "\r\n\r\n")
        #expect(page.contains("\r\nContent-Length: \(parts.last?.utf8.count ?? 0)\r\n"))
    }
}

/// Nobody answers on the port any more, on either address.
func expectClosed(_ port: UInt16) async {
    for address in [NWEndpoint.Host.ipv4(.loopback), .ipv6(.loopback)] {
        await pollUntil("port \(port) is closed on \(address)", guard: .seconds(20)) {
            await LoopbackClient(port: port, at: address) == nil
        }
    }
}

/// Another program that listens on the loopback address: a plain socket, which can set every option.
private final class OtherProgram {
    private let descriptor: Int32
    private(set) var port: UInt16 = 0

    init(port: UInt16, _ family: Int32, _ options: [Int32]) throws {
        descriptor = socket(family, SOCK_STREAM, 0)
        try Self.check(descriptor)
        var on: Int32 = 1
        for option in options {
            try Self.check(setsockopt(descriptor, SOL_SOCKET, option, &on, socklen_t(MemoryLayout<Int32>.size)))
        }
        if family == AF_INET {
            var address = sockaddr_in()
            address.sin_family = sa_family_t(family)
            address.sin_port = port.bigEndian
            address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
            try listen(on: &address)
            self.port = UInt16(bigEndian: address.sin_port)
        } else {
            var address = sockaddr_in6()
            address.sin6_family = sa_family_t(family)
            address.sin6_port = port.bigEndian
            address.sin6_addr = in6addr_loopback
            try listen(on: &address)
            self.port = UInt16(bigEndian: address.sin6_port)
        }
    }

    deinit { close(descriptor) }

    /// Puts the address the system chose in `address`.
    private func listen<Address>(on address: inout Address) throws {
        var size = socklen_t(MemoryLayout<Address>.size)
        try withUnsafeMutablePointer(to: &address) { pointer in
            try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                try Self.check(bind(descriptor, address, size))
                try Self.check(Darwin.listen(descriptor, 1))
                try Self.check(getsockname(descriptor, address, &size))
            }
        }
    }

    private static func check(_ result: Int32) throws {
        if result < 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}
