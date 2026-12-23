import Foundation
import Testing

/// Threads outside Swift's cooperative pool, for a test that has to block inside a synchronous call such as an engine's
/// `start()`. The pool has as many threads as the machine has cores (three on a CI runner), and the suites run in
/// parallel: blocked threads and the tasks they wait for must not share it. Each job gets a thread of its own and not
/// a Dispatch queue, which gave the work no thread on a CI runner while the pool's threads were blocked.
final class OffPool: TaskExecutor {
    static let shared = OffPool()

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        let thread = Thread { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
        thread.qualityOfService = .userInitiated
        thread.start()
    }
}

/// Runs `work` on threads of its own, for a call that blocks the thread it is made on (`blocking`).
func offPool<T: Sendable>(_ work: @Sendable () async throws -> T) async rethrows -> T {
    try await withTaskExecutorPreference(OffPool.shared, operation: work)
}

/// Blocks the calling thread until `work` is over. `work` runs off the pool, so it needs no free thread there.
func blocking(_ work: @escaping @Sendable () async -> Void) {
    let done = DispatchSemaphore(value: 0)
    Task.detached(executorPreference: OffPool.shared) {
        await work()
        done.signal()
    }
    #expect(done.wait(timeout: .now() + 60) == .success, "the work did not end")
}
