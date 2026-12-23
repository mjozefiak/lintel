import Foundation
import LintelTestSupport
import Synchronization
import Testing

@testable import DictationPlugin
@testable import LintelSpeech

/// A microphone that hangs: neither `start` nor `stop` comes back until the gate opens.
private final class HungInput: AudioInput {
    let gate = Gate()
    private let starting = Mutex(false)

    var isStarting: Bool { starting.withLock { $0 } }

    func start(onLevel: @escaping @Sendable (Float) -> Void) async throws -> AsyncStream<[Float]> {
        starting.withLock { $0 = true }
        await gate.wait()
        return AsyncStream { $0.finish() }
    }

    func stop() async { await gate.wait() }
}

/// Switching Dictation off, which quitting does too, while the microphone does not answer.
///
/// No test awaits `shutDown()` before it has let the microphone answer: without the limit they must fail, not hang.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct DictationShutDownTests {
    typealias Rig = DictationControllerTests.Rig

    /// Waits for a bounded time, then records `what` did not happen and goes on.
    private func waitUntil(_ what: Comment, _ condition: () -> Bool) async {
        for _ in 0..<1000 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(condition(), what)
    }

    /// Time for a switch-off that does not wait to be over.
    private func pause() async {
        try? await Task.sleep(for: .milliseconds(100))
    }

    private func rig(opening input: any AudioInput, clock: TestClock) throws -> Rig {
        let rig = try Rig()
        rig.makeInput = { input }
        rig.closeClock = clock
        return rig
    }

    @Test func aMicrophoneThatNeverAnswersHoldsTheSwitchOffForTheLimitOnly() async throws {
        let input = HungInput()
        let clock = TestClock()
        let rig = try rig(opening: input, clock: clock)
        defer { rig.tearDown() }
        let controller = rig.controller()
        controller.menu()
        await waitUntil("the recording did not start") { input.isStarting && rig.engine.isLoaded }
        var done = false
        let shutDown = Task {
            await controller.shutDown()
            done = true
        }
        await waitUntil("shutDown() put no limit on its wait") { clock.sleeperCount == 1 }
        // The model was given back before the wait for the microphone began.
        await rig.lease.evictIdle()
        #expect(!rig.engine.isLoaded)
        clock.advance(by: .seconds(1))
        await pause()
        #expect(!done)
        clock.advance(by: .seconds(1))
        await waitUntil("shutDown() did not return while the microphone was hung") { done }
        input.gate.open()
        await shutDown.value
    }

    @Test func aMicrophoneThatOpensAfterTheLimitIsClosed() async throws {
        let input = SlowOpeningInput()
        let clock = TestClock()
        let rig = try rig(opening: input, clock: clock)
        defer { rig.tearDown() }
        // The plugin drops its controller once it is switched off.
        var controller: DictationController? = rig.controller()
        controller?.menu()
        await waitUntil("the recording did not start") { input.isStarting }
        var done = false
        let shutDown = Task { [controller] in
            await controller?.shutDown()
            done = true
        }
        controller = nil
        await waitUntil("shutDown() put no limit on its wait") { clock.sleeperCount == 1 }
        clock.advance(by: DictationController.closeLimit)
        await waitUntil("shutDown() did not return before the microphone opened") { done }
        input.gate.open()
        await shutDown.value
        await waitUntil("the microphone that opened late was not closed") { input.hasOpened && !input.isOpen }
    }

    @Test func anOrdinarySwitchOffWaitsForTheMicrophoneNotForTheLimit() async throws {
        let input = SlowOpeningInput()
        let clock = TestClock()
        let rig = try rig(opening: input, clock: clock)
        defer { rig.tearDown() }
        let controller = rig.controller()
        controller.menu()
        await waitUntil("the recording did not start") { input.isStarting }
        var done = false
        let shutDown = Task {
            await controller.shutDown()
            done = true
        }
        await waitUntil("shutDown() put no limit on its wait") { clock.sleeperCount == 1 }
        await pause()
        #expect(!done)
        input.gate.open()
        await waitUntil("shutDown() did not return once the microphone answered") { done }
        await shutDown.value
        #expect(input.hasOpened && !input.isOpen)
    }
}
