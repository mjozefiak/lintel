import Foundation
import Synchronization

/// One HTTPS call of a connector. Its text never appears in a description: it can hold a token or a card's content.
public struct ConnectorRequest: Sendable, Redacted {
    /// What a call that does not finish means (spec, "Transport", V10).
    public enum Effect: Sendable {
        case read
        /// Not idempotent: once any of it may have been sent, a lost answer is `unknownOutcome`.
        case write
    }

    /// The only reasons a `POST` of an app on trial needs no permit (`LockedTransport` checks each itself).
    public enum PermitExemption: Sendable, Equatable {
        /// A GraphQL query: the transport reads the body and takes only one that changes nothing.
        case graphQLQuery
        /// A token exchange, refresh or revocation, form encoded, to this address of the sign-in profile. Named only by
        /// the OAuth code (`SourceScanTests`).
        case tokenGrant(endpoint: URL)
    }

    public var method: String
    public var url: URL
    /// A call with a `Host` of its own is refused: the server it names could be another one than `url`.
    public var headers: [String: String]
    public var body: Data?
    public var effect: Effect
    /// For the whole call, the connection included.
    public var timeLimit: Duration
    /// What `TargetLock` allowed this request to change; a networked connector's transport sends no write without it.
    public var permit: WritePermit?
    public var exemption: PermitExemption?

    public init(
        method: String, url: URL, headers: [String: String] = [:], body: Data? = nil, effect: Effect,
        timeLimit: Duration = .seconds(15), permit: WritePermit? = nil, exemption: PermitExemption? = nil
    ) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
        self.effect = effect
        self.timeLimit = timeLimit
        self.permit = permit
        self.exemption = exemption
    }
}

/// What the server answered, whatever its status, except a redirect. A 401 that asks for a password comes without its
/// body.
public struct ConnectorResponse: Sendable, Redacted {
    public var status: Int
    /// By lowercased name.
    public var headers: [String: String]
    public var body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }
}

/// How a connector reaches its servers.
public protocol ConnectorTransport: Sendable {
    func send(_ request: ConnectorRequest) async throws(ConnectorError) -> ConnectorResponse
}

/// Sends only to the hosts of one connector, over HTTPS, and never follows a redirect. This file is the only one that
/// creates a `URLSession` for connectors (`SourceScanTests`).
public struct HTTPSConnectorTransport: ConnectorTransport {
    private let hosts: HostAllowlist
    private let session: HTTPSession

    /// Built only by `ConnectorNetwork`, which knows whether the app is admitted (`SourceScanTests`).
    init(hosts: HostAllowlist) {
        self.init(hosts: hosts, session: HTTPSession())
    }

    init(hosts: HostAllowlist, session: HTTPSession) {
        self.hosts = hosts
        self.session = session
    }

    public func send(_ request: ConnectorRequest) async throws(ConnectorError) -> ConnectorResponse {
        guard hosts.allows(request.url) else { throw .rejected(httpStatus: nil) }
        return try await session.send(request)
    }
}

extension HostAllowlist {
    /// `https`, the default port, no user name, and exactly one of the hosts: no subdomain, no suffix. `user`,
    /// `password` and `port` are also `nil` when Foundation cannot read what is there, so this asks whether they are
    /// there.
    func allows(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: true), parts.scheme?.lowercased() == "https",
            parts.percentEncodedUser == nil, parts.percentEncodedPassword == nil,
            parts.rangeOfPort == nil || parts.port == 443,
            let host = parts.percentEncodedHost?.lowercased()
        else { return false }
        return hosts.contains(host)
    }
}

/// The limits of a call, below the check of its address: no cookies, cache or stored credentials, no redirects, a size
/// limit both ways and a time limit. The system proxy is respected.
final class HTTPSession: Sendable {
    static let requestLimit = 2 << 20
    static let responseLimit = 1 << 20

    private let session: URLSession
    private let sleep: @Sendable (Duration) async throws -> Void

    init(sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        session = URLSession(configuration: Self.configuration())
        self.sleep = sleep
    }

    deinit { session.invalidateAndCancel() }

    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCredentialStorage = nil
        configuration.waitsForConnectivity = false
        return configuration
    }

    func send(_ request: ConnectorRequest) async throws(ConnectorError) -> ConnectorResponse {
        guard (request.body?.count ?? 0) <= Self.requestLimit else { throw .rejected(httpStatus: nil) }
        guard Self.isToken(request.method), request.headers.allSatisfy(Self.isAllowed) else {
            throw .rejected(httpStatus: nil)
        }
        // A caller that is already gone, or has no time left, sends nothing.
        guard !Task.isCancelled, request.timeLimit > .zero else { throw .timeout }
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        urlRequest.timeoutInterval = request.timeLimit / .seconds(1)
        for (name, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: name) }

        let task = session.dataTask(with: urlRequest)
        let exchange = HTTPExchange(effect: request.effect, limit: Self.responseLimit)
        task.delegate = exchange
        let timer = Task { [sleep] in
            try await sleep(request.timeLimit)
            exchange.expire(task)
        }
        defer { timer.cancel() }
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                exchange.start(task, continuation)
            }
        } onCancel: {
            exchange.expire(task)
        }
        return try result.get()
    }

    private static func isAllowed(header name: String, value: String) -> Bool {
        isToken(name) && name.lowercased() != "host" && value.utf8.allSatisfy { $0 >= 0x20 && $0 != 0x7F }
    }

    /// The characters of RFC 9110, section 5.6.2: a method or a name with a line break would add a header line.
    private static func isToken(_ text: String) -> Bool {
        text.wholeMatch(of: /[!#$%&'*+.^_`|~\-A-Za-z0-9]+/) != nil
    }
}

/// One call: gathers its answer and decides what its end means.
final class HTTPExchange: NSObject, URLSessionDataDelegate, Sendable {
    typealias Outcome = Result<ConnectorResponse, ConnectorError>

    private struct State {
        var continuation: CheckedContinuation<Outcome, Never>?
        var body = Data()
        var isTooLarge = false
        var isExpired = false
        /// `nil` until the system says.
        var requestStarted: Bool?
        /// The answer that asked for a password.
        var refusal: HTTPURLResponse?
    }

    private let state = Mutex(State())
    private let effect: ConnectorRequest.Effect
    private let limit: Int

    init(effect: ConnectorRequest.Effect, limit: Int) {
        self.effect = effect
        self.limit = limit
    }

    func start(_ task: URLSessionTask, _ continuation: CheckedContinuation<Outcome, Never>) {
        // Under the lock, so a call that is over never starts, also while its cancellation is still on the way.
        let isOver = state.withLock { state in
            if state.isExpired { return true }
            state.continuation = continuation
            task.resume()
            return false
        }
        if isOver { continuation.resume(returning: .failure(.timeout)) }
    }

    /// The time is up, or the caller is gone.
    func expire(_ task: URLSessionTask) {
        state.withLock { $0.isExpired = true }
        task.cancel()
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    /// A server that asks for a password (401 with Basic, Digest, Negotiate or NTLM) gets none, and the call ends with
    /// its answer. With the system's default handling the same request goes out a second time, a write included.
    func urlSession(
        _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        // The server's certificate and the proxy stay with the system.
        guard !challenge.protectionSpace.isProxy(), let refusal = challenge.failureResponse as? HTTPURLResponse else {
            return completionHandler(.performDefaultHandling, nil)
        }
        state.withLock { $0.refusal = refusal }
        completionHandler(.cancelAuthenticationChallenge, nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let isTooLarge = state.withLock { state in
            guard state.body.count + data.count <= limit else {
                state.isTooLarge = true
                return true
            }
            state.body.append(data)
            return false
        }
        if isTooLarge { dataTask.cancel() }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        let started = Self.requestStarted(metrics.transactionMetrics.map(\.requestStartDate))
        state.withLock { $0.requestStarted = started }
    }

    /// `nil` without a single attempt on record: that proves nothing.
    static func requestStarted(_ attempts: [Date?]) -> Bool? {
        attempts.isEmpty ? nil : attempts.contains { $0 != nil }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (continuation, outcome) = state.withLock { state in
            let outcome = outcome(of: task, state, error)
            defer { state.continuation = nil }
            return (state.continuation, outcome)
        }
        continuation?.resume(returning: outcome)
    }

    private func outcome(of task: URLSessionTask, _ end: State, _ error: (any Error)?) -> Outcome {
        if let refusal = end.refusal {
            return .success(ConnectorResponse(status: refusal.statusCode, headers: Self.headers(of: refusal)))
        }
        let response = task.response as? HTTPURLResponse
        if let status = response?.statusCode, (300..<400).contains(status) {
            // Never followed. A server may have done a write before it answered so (`ConnectorError.writeRefusals`).
            return .failure(effect == .write ? .unknownOutcome : .rejected(httpStatus: status))
        }
        if error == nil, !end.isTooLarge, let response {
            return .success(
                ConnectorResponse(status: response.statusCode, headers: Self.headers(of: response), body: end.body))
        }
        return .failure(
            ConnectorError.unfinished(
                effect, bytesSent: task.countOfBytesSent, requestStarted: end.requestStarted,
                isExpired: end.isExpired, tooLargeAnswer: end.isTooLarge ? response?.statusCode : nil,
                cause: (error as? URLError)?.code))
    }

    private static func headers(of response: HTTPURLResponse) -> [String: String] {
        var result: [String: String] = [:]
        for case (let name as String, let value as String) in response.allHeaderFields {
            result[name.lowercased()] = value
        }
        return result
    }
}

extension ConnectorError {
    /// What a call that started and has no usable answer means. A write that may have been sent is never `timeout` or
    /// `offline`, which the card shows as "nothing was sent". A write that was ended from this side may still be sent:
    /// the system can finish connecting after it has reported the end, and then the whole request goes out.
    /// - Parameters:
    ///   - requestStarted: `nil` when the system did not say, which proves nothing.
    ///   - cause: what the system says went wrong. Only a missing connection is `offline`: a certificate that is not
    ///     trusted, an answer that is not HTTP or a reason nobody knows is not the user's internet.
    static func unfinished(
        _ effect: ConnectorRequest.Effect, bytesSent: Int64, requestStarted: Bool?, isExpired: Bool,
        tooLargeAnswer status: Int?, cause: URLError.Code?
    ) -> ConnectorError {
        let isEnded = isExpired || cause == .timedOut
        if effect == .write, isEnded || bytesSent > 0 || requestStarted != false { return .unknownOutcome }
        if let status { return .serverError(httpStatus: status) }
        if isEnded { return .timeout }
        if let cause, noConnection.contains(cause) { return .offline }
        return .serverError(httpStatus: nil)
    }

    private static let noConnection: Set<URLError.Code> = [
        .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed,
        .internationalRoamingOff, .dataNotAllowed, .callIsActive,
    ]
}
