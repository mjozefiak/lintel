import Foundation

/// When a guard may call a wait hung: the time is up **and** work queued since then had its turns.
///
/// Seconds alone say nothing on a loaded runner. Thousands of tests share the main actor and a pool of three
/// threads there, so a step that only waits for its turn can take longer than any limit: on CI no test at all
/// ended for 37 s, and two recordings that needed a few turns each were called hung after 60 s. Both queues are
/// served in order, so once a task has gone through them `turns` times, what the test waits for has had as many.
public enum HangGuard {
    /// More hops than any flow a test waits for makes between two signals.
    static let turns = 50

    /// Returns when `limit` has passed and the main actor and the pool have each come round `turns` times. On an
    /// idle machine that is `limit`. Throws when the task is cancelled.
    public static func expire(after limit: Duration) async throws {
        let deadline = ContinuousClock.now.advanced(by: limit)
        var made = 0
        while made < turns || ContinuousClock.now < deadline {
            try await Task.sleep(for: limit / turns)
            await poolTurn()
            await MainActor.run {}
            made += 1
        }
    }

    /// The same for a wait that blocks its own thread. The main actor is not asked for turns, because the blocked thread
    /// may be the main one. A pool that gives no turn at all ends the wait after five more minutes.
    public static func blockingWait(_ semaphore: DispatchSemaphore, limit: TimeInterval) -> Bool {
        if semaphore.wait(timeout: .now() + limit) == .success { return true }
        let turned = DispatchSemaphore(value: 0)
        Task.detached {
            for _ in 0..<turns { await Task.yield() }
            turned.signal()
        }
        let stuck = DispatchTime.now() + 300
        while turned.wait(timeout: .now()) == .timedOut, DispatchTime.now() < stuck {
            if semaphore.wait(timeout: .now() + 0.1) == .success { return true }
        }
        return semaphore.wait(timeout: .now()) == .success
    }

    @concurrent private static func poolTurn() async {}
}
