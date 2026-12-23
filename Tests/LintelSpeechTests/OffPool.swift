import Foundation
import Testing

/// Threads outside Swift's cooperative pool, for a test that has to block inside a synchronous call such as an engine's
/// `start()`. The pool has as many threads as the machine has cores (three on a CI runner), and the suites run in
/// parallel: blocked threads and the tasks they wait for must not share it.
final class OffPool: TaskExecutor {
    static let shared = OffPool()
    private let queue = DispatchQueue(label: "LintelSpeechTests.offPool", attributes: .concurrent)

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        queue.async { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
    }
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
