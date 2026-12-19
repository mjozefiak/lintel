import Foundation
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelConnectors

/// Runs its jobs on another thread, and calls `willRun` first, on the thread that made the job ready.
private final class Announcing: TaskExecutor, Sendable {
    let willRun: @Sendable () -> Void
    init(_ willRun: @escaping @Sendable () -> Void) { self.willRun = willRun }
    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        willRun()
        DispatchQueue.global().async { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
    }
}
private struct NoTrade: ConnectorTransport {
    func send(_ r: ConnectorRequest) async throws(ConnectorError) -> ConnectorResponse {
        ConnectorResponse(status: 500)
    }
}

@Suite struct OAuthPKCEReachTests {
    /// `reach.finish()` makes the opening task ready. A cancellation at that very moment must already reach it.
    @Test(arguments: 0..<50) func aCancellationReachesTheOpeningTaskFromTheStart(_ i: Int) async {
        let gate = Latch()
        let signInTask = Mutex<Task<ConnectorError?, Never>?>(nil)
        let openingTask = Mutex<Task<Void, Never>?>(nil)
        let reached = Mutex<[Bool]>([])
        let opened = Mutex(0)
        let executor = Announcing {
            guard let opening = openingTask.withLock({ $0 }) else { return }
            signInTask.withLock { $0 }?.cancel()
            reached.withLock { $0.append(opening.isCancelled) }
        }
        var client = OAuthPKCEClient(
            transport: NoTrade(),
            openBrowser: { _ in
                opened.withLock { $0 += 1 }
                return true
            })
        client.startTask = { operation in
            let task = Task.immediate(executorPreference: executor, operation: operation)
            openingTask.withLock { $0 = task }
            return task
        }
        let profile = OAuthProfile(
            authorizationEndpoint: URL(string: "https://accounts.example.com/auth")!,
            authorizationHosts: HostAllowlist(hosts: ["accounts.example.com"]),
            tokenEndpoint: URL(string: "https://oauth2.example.com/token")!, clientID: "c", scopes: [])
        let signIn = Task { [client] in
            await gate.wait()
            return await connectorError { () throws(ConnectorError) in _ = try await client.signIn(profile) }
        }
        signInTask.withLock { $0 = signIn }
        gate.open()
        #expect(await signIn.value == .notConnected)
        await openingTask.withLock { $0 }?.value
        #expect(reached.withLock { $0.first } == true)
        #expect(opened.withLock { $0 } == 0)
    }
}
