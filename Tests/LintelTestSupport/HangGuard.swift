import Foundation
import Synchronization
import Testing

/// When a guard may call a wait hung: the time is up **and** work queued since then had its turns.
///
/// Seconds alone say nothing on a loaded runner. Thousands of tests share the main actor and a pool of three
/// threads there, so a step that only waits for its turn can take longer than any limit: on CI no test at all
/// ended for 37 s, and two recordings that needed a few turns each were called hung after 60 s. Both queues are
/// served in order, so once a task has gone through them `turns` times, what the test waits for has had as many.
///
/// A whole test is guarded by the trait `.hangGuard(after:)`.
public enum HangGuard {
    /// How long a test waits for an event before it gives up. It only turns a hang into a failure, no test asserts on
    /// it. A CI runner starts thousands of tests at once on a few cores and has kept a test waiting for its turn for
    /// more than 60 s, so there the guard is longer; on a developer Mac a broken test still fails after a minute.
    public static let limit: Duration =
        ProcessInfo.processInfo.environment["CI"] == nil ? .seconds(60) : .seconds(240)

    /// More hops than any flow a test waits for makes between two signals.
    static let turns = 50

    /// Returns when `limit` has passed and the main actor and the pool have each come round `turns` times. On an
    /// idle machine that is `limit`. Throws as soon as the task is cancelled, also while the main actor is
    /// blocked: whoever waits for the guard to end may be what lets the main actor go.
    public static func expire(after limit: Duration) async throws {
        let deadline = ContinuousClock.now.advanced(by: limit)
        var made = 0
        while made < turns || ContinuousClock.now < deadline {
            try await Task.sleep(for: limit / turns)
            await poolTurn()
            await mainActorTurn()
            made += 1
        }
    }

    /// The guard for a whole test: a test that hangs fails once `expire(after:)` returns, and is cancelled. For suites
    /// on the main actor, where the clock of `.timeLimit` also counts the turns of every other test. Add a
    /// `.timeLimit` as the hard end: while something blocks the main actor no turn comes, so this guard cannot fire.
    public struct PerTest: SuiteTrait, TestTrait, TestScoping {
        let limit: Duration

        public var isRecursive: Bool { true }

        public func provideScope(
            for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void
        ) async throws {
            guard testCase != nil else { return try await function() }
            try await withoutActuallyEscaping(function) { function in
                try await withThrowingTaskGroup(of: Bool.self) { group in
                    group.addTask {
                        try await function()
                        return false
                    }
                    group.addTask {
                        try await HangGuard.expire(after: limit)
                        return true
                    }
                    if try await group.next() == true {
                        Issue.record("The test had its turns for \(limit) and did not end")
                        group.cancelAll()
                        try await group.waitForAll()
                    }
                    group.cancelAll()
                }
            }
        }
    }

    @concurrent private static func poolTurn() async {}

    /// `MainActor.run {}` that cancellation ends. The queued step stays behind and then does nothing.
    private static func mainActorTurn() async {
        let turn = Turn()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                turn.begin(continuation)
                Task { @MainActor in turn.end() }
            }
        } onCancel: {
            turn.end()
        }
    }

    /// Ends once, by the step on the main actor or by cancellation, whichever comes first (also before it began).
    private final class Turn: Sendable {
        private enum State {
            case idle, ended
            case waiting(CheckedContinuation<Void, Never>)
        }

        private let state = Mutex(State.idle)

        func begin(_ continuation: CheckedContinuation<Void, Never>) {
            let isOver = state.withLock { state in
                if case .ended = state { return true }
                state = .waiting(continuation)
                return false
            }
            if isOver { continuation.resume() }
        }

        func end() {
            let waiting = state.withLock { state -> CheckedContinuation<Void, Never>? in
                defer { state = .ended }
                if case .waiting(let continuation) = state { return continuation }
                return nil
            }
            waiting?.resume()
        }
    }
}

extension Trait where Self == HangGuard.PerTest {
    public static func hangGuard(after limit: Duration) -> Self { .init(limit: limit) }
}
