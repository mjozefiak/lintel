import Foundation
import Testing

/// Runs the tests of a suite on threads of their own, not on Swift's cooperative pool.
///
/// The pool has as many threads as the machine has cores: three on a CI runner. A test that computes for seconds
/// without a suspension keeps one of them, and everything else of the run that awaits something waits in line behind
/// it. With enough such tests the line is longer than the guard of a waiting test in another suite (60 seconds), and
/// that test fails although nothing is wrong with it. The threads are utility ones, so they give way to the pool.
/// More than one, because one was the slowest thing of the whole bundle: every other test had ended and these still
/// stood in line. So a suite here keeps no state between its tests, and a limit on time counts `ownTime`.
struct OwnThreadTrait: SuiteTrait, TestScoping {
    private static let executor = OwnThreadExecutor()

    /// Whether the caller runs on one of those threads.
    static var isCurrent: Bool { executor.isCurrent }

    func provideScope(
        for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void
    ) async throws {
        // The tests of the suite are child tasks, which take the preference over. A detached task does not.
        try await withTaskExecutorPreference(Self.executor, operation: function)
    }
}

extension Trait where Self == OwnThreadTrait {
    static var ownThread: Self { Self() }
}

/// How long this thread computes `body`, which must not wait for anything. The load of the machine does not count, so a
/// limit on it says something about the code also where the thread gives way to others.
func ownTime(_ body: () throws -> Void) rethrows -> Duration {
    let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
    try body()
    return .nanoseconds(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start)
}

private final class OwnThreadExecutor: TaskExecutor {
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "MeetingsPluginTests.ownThread"
        queue.qualityOfService = .utility
        // Two on a three-core CI runner; never enough to take a big Mac over.
        queue.maxConcurrentOperationCount = min(4, max(2, ProcessInfo.processInfo.activeProcessorCount - 1))
        return queue
    }()

    var isCurrent: Bool { OperationQueue.current === queue }

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        queue.addOperation { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
    }
}
