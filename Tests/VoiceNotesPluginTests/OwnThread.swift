import Foundation
import Testing

/// Runs the tests of a suite on one thread of their own, after each other, and not on Swift's cooperative pool: a test
/// that computes for seconds without a suspension keeps one of the pool's few threads (three on a CI runner), and a
/// waiting test of another suite then runs out of its guard. A copy of the one in `MeetingsPluginTests`.
struct OwnThreadTrait: SuiteTrait, TestScoping {
    private static let executor = OwnThreadExecutor()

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

private final class OwnThreadExecutor: TaskExecutor {
    private let queue = DispatchQueue(label: "VoiceNotesPluginTests.ownThread", qos: .utility)

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        queue.async { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
    }
}
