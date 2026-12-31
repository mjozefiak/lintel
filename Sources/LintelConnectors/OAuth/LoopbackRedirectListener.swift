import Foundation
import Network
import Synchronization

/// Waits for the browser to come back from one sign-in. It listens on `127.0.0.1` and `::1`, on one port the system
/// picked from its dynamic range, takes the first `GET /callback` and closes. Nothing outside this Mac can reach it.
final class LoopbackRedirectListener: Sendable, Redacted {
    enum Wait: Redacted {
        case arrived([String: String]?)
        case noBrowser
        case timedOut
        /// Closed, or the waiting task was cancelled.
        case ended
    }

    private struct State {
        var isClosed = false
        var listeners: [NWListener] = []
        /// Connections that have not sent a whole request yet, the oldest first.
        var open: [NWConnection] = []
    }

    /// With the empty line that ends it.
    private static let headLimit = 16 << 10
    private static let openLimit = 16
    private static let fixedPortTries = 11
    private static let fixedPortPause = Duration.milliseconds(50)

    let redirect: LoopbackRedirect
    private let state = Mutex(State())
    private let queue: DispatchQueue
    private let ends: AsyncStream<Wait>
    private let end: AsyncStream<Wait>.Continuation

    private init(redirect: LoopbackRedirect, queue: DispatchQueue) {
        self.redirect = redirect
        self.queue = queue
        (ends, end) = AsyncStream.makeStream(bufferingPolicy: .bufferingOldest(1))
    }

    // MARK: Start

    /// - Parameter port: a fixed port for an app that accepts only that one; `nil` for one of the system's.
    /// - Throws: `.unsupported` when this Mac gives no port; `.portInUse` when the fixed one is taken. Lintel never
    ///   moves on to another port then: the app would refuse the address.
    static func start(
        host: LoopbackRedirect.Host, port fixed: UInt16? = nil, bind: Bind = bind,
        pause: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async throws(ConnectorError) -> LoopbackRedirectListener {
        let queue = DispatchQueue(label: "com.lintelapp.connectors.sign-in")
        let wanted = fixed.flatMap { NWEndpoint.Port(rawValue: $0) } ?? .any
        // A fixed port is asked for again for up to half a second: the listener of the sign-in before lets go of it a
        // few milliseconds after `close()`. A port another program holds is still taken then.
        for attempt in 0..<(fixed == nil ? 8 : fixedPortTries) {
            if fixed != nil, attempt > 0 {
                do { try await pause(fixedPortPause) } catch { break }
            }
            guard case .bound(let first, let port) = await bind(.ipv4(.loopback), wanted, queue) else { continue }
            let second = await bind(.ipv6(.loopback), port, queue)
            // Another program has the port on `::1`, and `localhost` may lead the browser to it: take another port.
            if case .taken = second {
                first.cancel()
                continue
            }
            let listener = LoopbackRedirectListener(
                redirect: LoopbackRedirect(host: host, port: port.rawValue), queue: queue)
            listener.listen(on: [first, second.listener].compactMap(\.self))
            return listener
        }
        if let fixed { throw .portInUse(fixed) }
        throw .unsupported
    }

    typealias Bind = @Sendable (NWEndpoint.Host, NWEndpoint.Port, DispatchQueue) async -> Binding

    enum Binding {
        case bound(NWListener, NWEndpoint.Port)
        case taken
        /// This Mac does not have the address (IPv6 switched off).
        case noAddress

        var listener: NWListener? {
            if case .bound(let listener, _) = self { listener } else { nil }
        }
    }

    static let bind: Bind = { host, port, queue in
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: host, port: port)
        // The first listener must allow it, or the system refuses the second one on the same port. The second does not,
        // so it never shares a port with another program. Measured on macOS 27: no other process can bind the port of
        // either, whatever options it sets.
        // The `127.0.0.1` listener of a fixed port is the first one too.
        parameters.allowLocalEndpointReuse = port == .any || host == .ipv4(.loopback)
        guard let listener = try? NWListener(using: parameters) else { return .taken }
        let (states, continuation) = AsyncStream<NWListener.State>.makeStream()
        listener.stateUpdateHandler = { continuation.yield($0) }
        // Until `listen` sets the real one: a listener without a handler does not start.
        listener.newConnectionHandler = { $0.cancel() }
        listener.start(queue: queue)
        // The stream also ends when the task is cancelled.
        for await state in states {
            switch state {
            case .ready:
                listener.stateUpdateHandler = nil
                if let port = listener.port { return .bound(listener, port) }
                listener.cancel()
                return .taken
            case .failed(let error), .waiting(let error):
                listener.cancel()
                return error == .posix(.EADDRNOTAVAIL) ? .noAddress : .taken
            default: continue
            }
        }
        listener.cancel()
        return .taken
    }

    private func listen(on listeners: [NWListener]) {
        state.withLock { $0.listeners = listeners }
        for listener in listeners {
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { return connection.cancel() }
                accept(connection)
            }
        }
    }

    // MARK: Wait and close

    /// Whether the browser may still come back.
    var isOpen: Bool { !state.withLock { $0.isClosed } }

    /// Waits once for the browser.
    func wait(
        within limit: Duration, sleep: @escaping @Sendable (Duration) async throws -> Void
    ) async -> Wait {
        let ends = ends
        return await withTaskGroup(of: Wait.self) { group in
            group.addTask {
                for await end in ends { return end }
                return .ended
            }
            group.addTask {
                do { try await sleep(limit) } catch { return .ended }
                return .timedOut
            }
            defer { group.cancelAll() }
            return await group.next() ?? .ended
        }
    }

    /// The sign-in page did not open, so nobody will come.
    func giveUp() {
        end.yield(.noBrowser)
        close()
    }

    /// Frees the port at once. An answer already on its way to the browser is still delivered.
    func close() {
        let (listeners, open) = state.withLock { state in
            defer { state = State(isClosed: true) }
            return (state.listeners, state.open)
        }
        for listener in listeners { listener.cancel() }
        for connection in open { connection.cancel() }
        end.finish()
    }

    // MARK: Connections

    private func accept(_ connection: NWConnection) {
        // A browser may open connections it never uses, so one that says nothing must not block the next.
        let (isClosed, oldest) = state.withLock { state -> (Bool, NWConnection?) in
            if state.isClosed { return (true, nil) }
            state.open.append(connection)
            return (false, state.open.count > Self.openLimit ? state.open.removeFirst() : nil)
        }
        oldest?.cancel()
        if isClosed { return connection.cancel() }
        connection.start(queue: queue)
        receive(on: connection, after: Data())
    }

    private func receive(on connection: NWConnection, after start: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.headLimit) { [weak self] data, _, isEnd, _ in
            guard let self else { return connection.cancel() }
            let received = start + (data ?? Data())
            if let end = received.firstRange(of: Data("\r\n\r\n".utf8)), end.upperBound <= Self.headLimit {
                answer(connection, redirect.verdict(on: received[..<end.lowerBound]))
            } else if received.count > Self.headLimit {
                answer(connection, .refused(431))
            } else if isEnd || data == nil {
                drop(connection)
            } else {
                receive(on: connection, after: received)
            }
        }
    }

    /// Runs on `queue`, so of two requests that arrive together the second finds its connection already dropped.
    private func answer(_ connection: NWConnection, _ verdict: LoopbackRedirect.Verdict) {
        let isOpen = state.withLock { state in
            guard let index = state.open.firstIndex(where: { $0 === connection }) else { return false }
            state.open.remove(at: index)
            return true
        }
        guard isOpen else { return connection.cancel() }
        switch verdict {
        case .callback(let query):
            send(LoopbackRedirect.page(status: 200), on: connection)
            end.yield(.arrived(query))
            close()
        case .refused(let status):
            send(LoopbackRedirect.page(status: status), on: connection)
        }
    }

    private func send(_ page: Data, on connection: NWConnection) {
        connection.send(
            content: page, contentContext: .finalMessage, isComplete: true,
            completion: .contentProcessed { _ in connection.cancel() })
        // `close` leaves this connection alone, so it ends here even if the system never takes the page.
        queue.asyncAfter(deadline: .now() + .seconds(5)) { [weak connection] in connection?.cancel() }
    }

    private func drop(_ connection: NWConnection) {
        state.withLock { state in state.open.removeAll { $0 === connection } }
        connection.cancel()
    }
}
