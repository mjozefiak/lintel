import Synchronization

/// Inputs of a recording that are being opened right now (a restart, a late start). One may not answer for long:
/// finishing the meeting does not wait for it, only whoever gives the microphone to somebody else.
final class InputOpenings: Sendable {
    private struct State {
        var count = 0
        var waiting: [@Sendable () -> Void] = []
    }

    private let state = Mutex(State())

    func begin() {
        state.withLock { $0.count += 1 }
    }

    /// Call when the opening is over and, if nobody takes the input, it is closed again.
    func end() {
        let ready = state.withLock { state -> [@Sendable () -> Void] in
            state.count -= 1
            guard state.count == 0 else { return [] }
            defer { state.waiting = [] }
            return state.waiting
        }
        for action in ready { action() }
    }

    /// Runs `action` once nothing is being opened: at once, on the caller, when nothing is.
    func whenNone(_ action: @escaping @Sendable () -> Void) {
        let none = state.withLock { state in
            if state.count == 0 { return true }
            state.waiting.append(action)
            return false
        }
        if none { action() }
    }

    /// `whenNone`, and after `limit` also when something is still being opened: an input that never answers must not
    /// hold back what waits for ever. `action` runs once.
    func whenNone(within limit: Duration, clock: any Clock<Duration>, _ action: @escaping @Sendable () -> Void) {
        let once = Once(action)
        whenNone { once.run() }
        guard !once.hasRun else { return }
        Task {
            try? await clock.sleep(for: limit)
            once.run()
        }
    }

    private final class Once: Sendable {
        private let action: Mutex<(@Sendable () -> Void)?>

        init(_ action: @escaping @Sendable () -> Void) { self.action = Mutex(action) }

        var hasRun: Bool { action.withLock { $0 == nil } }

        func run() {
            let taken = action.withLock { action in
                defer { action = nil }
                return action
            }
            taken?()
        }
    }
}
