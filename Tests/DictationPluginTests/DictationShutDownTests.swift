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

/// A microphone that records but never comes back from `stop` until the gate opens.
private final class HungStopInput: AudioInput {
    let gate = Gate()

    func start(onLevel: @escaping @Sendable (Float) -> Void) async throws -> AsyncStream<[Float]> {
        AsyncStream { $0.yield([Float](repeating: 0.1, count: AudioFormat.sampleRate)) }
    }

    func stop() async { await gate.wait() }
}

/// Records until it is stopped.
private final class OpenInput: AudioInput {
    private let state = Mutex<AsyncStream<[Float]>.Continuation?>(nil)
    var isOpen: Bool { state.withLock { $0 != nil } }
    func say(_ samples: [Float]) { _ = state.withLock { $0?.yield(samples) } }

    func start(onLevel: @escaping @Sendable (Float) -> Void) async throws -> AsyncStream<[Float]> {
        AsyncStream { continuation in state.withLock { $0 = continuation } }
    }

    func stop() async {
        let continuation = state.withLock { state in
            defer { state = nil }
            return state
        }
        continuation?.finish()
    }
}

/// A speech detector that does not answer until its gate opens.
private final class HungDetector: VoiceActivityDetector {
    let gate = Gate()
    private let asked = Mutex(false)
    var isAsked: Bool { asked.withLock { $0 } }

    func process(_ samples: [Float]) async throws -> [VADEvent] {
        asked.withLock { $0 = true }
        await gate.wait()
        return []
    }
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
        // The model goes back while the microphone hangs, before the limit: it does not wait for it.
        await waitUntil("the model stayed in memory behind the hung microphone") { !rig.engine.isLoaded }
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

    @Test func aModelThatDoesNotLoadDoesNotHoldTheSwitchOff() async throws {
        let clock = TestClock()
        let rig = try Rig()
        defer { rig.tearDown() }
        rig.closeClock = clock
        rig.engine.loadGate = Gate()
        let controller = rig.controller()
        controller.menu()
        await waitUntil("the recording did not start") { rig.audioStarted == 1 && !rig.sessionEvents.isEmpty }
        await pause()
        var done = false
        let shutDown = Task {
            await controller.shutDown()
            done = true
        }
        await waitUntil("shutDown() put no limit on its wait") { clock.sleeperCount == 1 }
        clock.advance(by: DictationController.closeLimit)
        await waitUntil("shutDown() waited for the model to load") { done }
        rig.engine.loadGate?.open()
        await shutDown.value
        // The model that loaded late is not kept.
        for _ in 0..<1000 where rig.engine.state.withLock({ $0.unloads }) == 0 {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(!rig.engine.isLoaded)
        #expect(rig.engine.state.withLock { $0.unloads } == 1)
    }

    @Test func afterEscapeAHungStopStillGivesTheModelBack() async throws {
        let input = HungStopInput()
        let clock = TestClock()
        let rig = try rig(opening: input, clock: clock)
        defer { rig.tearDown() }
        let controller = rig.controller()
        controller.menu()
        await waitUntil("the recording did not start") { rig.engine.isLoaded }
        controller.cancel()
        await pause()
        var done = false
        let shutDown = Task {
            await controller.shutDown()
            done = true
        }
        await pause()
        clock.advance(by: DictationController.closeLimit)
        await waitUntil("shutDown() did not return while the stop was hung") { done }
        await waitUntil("the model stayed in memory") { !rig.engine.isLoaded }
        input.gate.open()
        await shutDown.value
    }

    @Test func quittingDoesNotWaitForTheSpeechDetector() async throws {
        let input = OpenInput()
        let detector = HungDetector()
        let rig = try Rig()
        defer { rig.tearDown() }
        rig.makeInput = { input }
        rig.makeVAD = { detector }
        let controller = rig.controller()
        controller.menu()
        await waitUntil("the microphone did not open") { input.isOpen }
        input.say([Float](repeating: 0.1, count: AudioFormat.sampleRate))
        await waitUntil("the detector was not asked") { detector.isAsked }
        var done = false
        let stopping = Task {
            await controller.stopCapture()
            done = true
        }
        await waitUntil("stopCapture() waited for the detector") { done }
        #expect(!input.isOpen)
        detector.gate.open()
        await stopping.value
    }

    /// A model that stays for good once given back, so only the eviction can take it out. The rig's own clock
    /// does not sleep, which would end every keep-warm time at once.
    private func neverCooling() -> SpeechEngineLease {
        SpeechEngineLease(sleep: { try await NeverClock().sleep(for: $0) })
    }

    /// The model is given back first and unloaded after: the other way round, it would stay for the keep-warm time.
    @Test func switchingOffDuringARecordingUnloadsTheModelAtOnce() async throws {
        let input = OpenInput()
        let rig = try Rig()
        defer { rig.tearDown() }
        rig.makeInput = { input }
        rig.lease = neverCooling()
        let controller = rig.controller()
        controller.menu()
        await waitUntil("the recording did not start") { input.isOpen && rig.engine.isLoaded }
        await pause()
        await controller.shutDown()
        #expect(!rig.engine.isLoaded, "the model stayed in memory after the switch-off")
    }

    /// Unloading has to wait for the model to be given back, and here that is only after its load.
    @Test func switchingOffWhileTheModelLoadsLeavesNothingInMemory() async throws {
        let input = OpenInput()
        let rig = try Rig()
        defer { rig.tearDown() }
        let load = Gate()
        rig.engine.loadGate = load
        rig.makeInput = { input }
        rig.lease = neverCooling()
        let controller = rig.controller()
        controller.menu()
        await waitUntil("the microphone did not open") { input.isOpen }
        await pause()
        let shutDown = Task { await controller.shutDown() }
        await waitUntil("the microphone stayed open") { !input.isOpen }
        // Time for an eviction that does not wait to come too early.
        await pause()
        load.open()
        await shutDown.value
        #expect(!rig.engine.isLoaded, "the model stayed in memory after the switch-off")
    }

    @Test func quittingClosesTheMicrophoneWithoutWaitingForTheModel() async throws {
        let input = OpenInput()
        let rig = try Rig()
        defer { rig.tearDown() }
        rig.engine.loadGate = Gate()
        rig.makeInput = { input }
        let controller = rig.controller()
        controller.menu()
        await waitUntil("the microphone did not open") { input.isOpen }
        var done = false
        let stopping = Task {
            await controller.stopCapture()
            done = true
        }
        await waitUntil("stopCapture() waited for the model") { done }
        #expect(!input.isOpen)
        rig.engine.loadGate?.open()
        await stopping.value
    }
}
