import Foundation
import Synchronization

/// Calls `close` on another thread and gives it a second to come back, then opens `closed`. Without a lock the close
/// comes back at once; with one it cannot come back before the access that runs this is over.
public func closeFromAnotherThread(then closed: Latch, _ close: @escaping @Sendable () -> Void) {
    Thread.detachNewThread {
        close()
        closed.open()
    }
    let deadline = Date.now.addingTimeInterval(1)
    while !closed.isOpen, Date.now < deadline { usleep(1_000) }
}

/// One round of accesses on several threads with a close in the middle. Every access ends normally or with the error
/// `isClosedError` knows. Returns the other errors; the call returns once every thread has seen the close.
public func closeAmongAccesses(
    round: Int, access: @escaping @Sendable (_ thread: Int) throws -> Void, close: () -> Void,
    isClosedError: @escaping @Sendable (any Error) -> Bool
) -> [String] {
    let done = Mutex(0)
    let other = Mutex<[String]>([])
    let group = DispatchGroup()
    for thread in 0..<4 {
        DispatchQueue.global().async(group: group) {
            while true {
                do {
                    try access(thread)
                    done.withLock { $0 += 1 }
                } catch {
                    if !isClosedError(error) { other.withLock { $0.append("\(error)") } }
                    return
                }
            }
        }
    }
    // The close lands after a different number of accesses in each round.
    while done.withLock({ $0 }) < round % 7, other.withLock({ $0.isEmpty }) { sched_yield() }
    close()
    group.wait()
    return other.withLock { $0 }
}
