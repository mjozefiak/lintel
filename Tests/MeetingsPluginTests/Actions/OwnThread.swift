import Foundation
import Testing

/// Runs the tests of a suite on one thread of their own, after each other, and not on Swift's cooperative pool.
///
/// The pool has as many threads as the machine has cores: three on a CI runner. A test that computes for seconds
/// without a suspension keeps one of them, and everything else of the run that awaits something waits in line behind
/// it. With enough such tests the line is longer than the guard of a waiting test in another suite (60 seconds), and
/// that test fails although nothing is wrong with it. The thread is a utility one, so it gives way to the pool.
struct OwnThreadTrait: SuiteTrait, TestScoping {
    private static let executor = OwnThreadExecutor()

    /// Whether the caller runs on that thread.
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
    private static let key = DispatchSpecificKey<Bool>()
    private let queue = DispatchQueue(label: "MeetingsPluginTests.ownThread", qos: .utility)

    init() { queue.setSpecific(key: Self.key, value: true) }

    var isCurrent: Bool { DispatchQueue.getSpecific(key: Self.key) == true }

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        queue.async { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
    }
}
