import Foundation
import LintelCore
import LintelSpeech
import os

/// The last step of quitting, after the plugins stopped: no language model stays in memory when the process
/// exits. One place for every user of `LLMLease.shared`, a plugin that is switched off included.
enum ModelQuit {
    /// How long quitting waits for a model that is busy with a step it cannot interrupt.
    static let limit = Duration.seconds(5)

    /// Stops the plugins, releases the model and then replies, also when the model is still busy at the limit.
    /// Every wait is off the main thread. `false` when the limit came first.
    @discardableResult
    static func finish(
        after stop: () async -> Void, lease: LLMLease = .shared, clock: any Clock<Duration> = ContinuousClock(),
        reply: () -> Void
    ) async -> Bool {
        await stop()
        let logger = Logger(subsystem: "com.lintelapp", category: "app")
        let start = ContinuousClock.now
        let released = await withDeadline(limit, clock: clock) { await lease.shutDown() } != nil
        if released {
            let elapsed = start.duration(to: .now) / .milliseconds(1)
            logger.notice("Language model released in \(Int(elapsed), privacy: .public) ms")
        } else {
            logger.error("Language model not released at the quit limit")
        }
        reply()
        return released
    }
}
