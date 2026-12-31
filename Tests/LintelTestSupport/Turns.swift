/// The waiting of a window test after a key, a click or a change, where no event says that it was all done: `count`
/// turns, each running `each` (the window's layout and drawing) and then going once through the main actor's queue
/// and the pool's. Both are served in order, so work queued on either before a turn has had its turn after it, on a
/// loaded machine too. The first turn and every tenth after it rest for a moment instead: the run loop goes to
/// sleep, so its observers and timers run, and work on other queues gets real time.
///
/// Sleeping in every turn made a turn cost milliseconds of an idle machine, and a suite of typing tests minutes.
@MainActor
public func takeTurns(_ count: Int = 30, each: () -> Void) async {
    for turn in 1...count {
        each()
        if turn % 10 == 1 {
            try? await Task.sleep(for: .milliseconds(1))
        } else {
            await poolTurn()
        }
    }
}

@concurrent private func poolTurn() async {}
