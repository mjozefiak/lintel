import Foundation
import LintelSpeech
import LintelTestSupport
import Synchronization
import Testing

@testable import MeetingsPlugin

/// A capture that knows whether it is on. One of its starts waits at a gate, and a `stop` that comes before that
/// start is over does not keep it from opening.
private final class GatedInput: AudioInput {
    private struct State {
        var attempts = 0
        var opened = 0
        var isOn = false
        var continuation: AsyncStream<[Float]>.Continuation?
    }

    struct StartFailure: Error {}

    let gate = Gate()
    let changed = Signal()
    private let heldAttempt: Int
    private let failures: Int
    private let state = Mutex(State())

    /// The first `failures` starts throw; start number `heldAttempt` waits at the gate.
    init(holding heldAttempt: Int, failures: Int = 0) {
        self.heldAttempt = heldAttempt
        self.failures = failures
        gate.close()
    }

    var isHeld: Bool { state.withLock { $0.attempts >= heldAttempt } }
    var opened: Int { state.withLock { $0.opened } }
    var isOn: Bool { state.withLock { $0.isOn } }

    func start(onLevel: @escaping @Sendable (Float) -> Void) async throws -> AsyncStream<[Float]> {
        let attempt = state.withLock { state -> Int in
            state.attempts += 1
            return state.attempts
        }
        changed.poke()
        if attempt <= failures { throw StartFailure() }
        if attempt == heldAttempt { await gate.pass() }
        let (stream, continuation) = AsyncStream<[Float]>.makeStream()
        state.withLock {
            $0.opened += 1
            $0.isOn = true
            $0.continuation = continuation
        }
        changed.poke()
        return stream
    }

    func stop() async {
        state.withLock {
            $0.isOn = false
            $0.continuation?.finish()
        }
        changed.poke()
    }

    /// The stream ends by itself (the device or its format changed).
    func endStream() { state.withLock { $0.continuation }?.finish() }
}

/// A recording that ends while a capture is still being opened, at the start or on a later attempt, leaves no
/// capture on. Ending, switching the plugin off and quitting all go through `finish()`.
@Suite struct MeetingCaptureOffTests {
    private func limits(_ rig: SessionRig) -> MeetingSessionLimits {
        var limits = rig.shortLimits
        limits.startRetryAttempts = 1
        limits.startRetryDelay = .milliseconds(1)
        limits.resumeAttempts = 1
        limits.resumeDelay = .zero
        // The test clock jumps; no track may count as stalled.
        limits.stallTimeout = .seconds(100_000)
        return limits
    }

    private func session(_ rig: SessionRig, _ channel: AudioChannel, _ input: GatedInput, clock: TestClock)
        -> MeetingSession
    {
        rig.session(
            mic: TrackScript(), system: TrackScript(), limits: limits(rig), clock: clock,
            micAudio: channel == .mic ? input : nil, systemAudio: channel == .system ? input : nil)
    }

    private func expectOff(_ input: GatedInput, after starts: Int, _ rig: SessionRig) async {
        #expect(await input.changed.wait { input.opened == starts && !input.isOn })
        #expect(!rig.sleepAssertion.isHeld)
        #expect(!rig.gate.isTaken)
    }

    @Test(arguments: [AudioChannel.mic, .system])
    func endingWhileATrackIsStillStartingLeavesItOff(channel: AudioChannel) async throws {
        let rig = try SessionRig()
        let input = GatedInput(holding: 1)
        let session = session(rig, channel, input, clock: TestClock())
        let starting = Task { try await session.start() }
        #expect(await input.changed.wait { input.isHeld })
        let finishing = Task { await session.finish() }
        #expect(await spin { await session.isFinishPending })
        input.gate.open()
        _ = try await starting.value
        _ = await finishing.value
        await expectOff(input, after: 1, rig)
        #expect((channel == .mic ? rig.system : rig.mic).stops >= 1)
    }

    @Test(arguments: [AudioChannel.mic, .system])
    func endingWhileATrackIsBeingStartedAgainLeavesItOff(channel: AudioChannel) async throws {
        let rig = try SessionRig()
        let input = GatedInput(holding: 2)
        let session = session(rig, channel, input, clock: TestClock())
        _ = try await session.start()
        input.endStream()
        #expect(await input.changed.wait { input.isHeld })
        let finishing = Task { await session.finish() }
        #expect(await spin { await session.state != .recording })
        input.gate.open()
        _ = await finishing.value
        await expectOff(input, after: 2, rig)
    }

    @Test func endingWhileAMissingMicrophoneIsBeingStartedLeavesItOff() async throws {
        let rig = try SessionRig()
        let clock = TestClock()
        let input = GatedInput(holding: 2, failures: 1)
        let session = session(rig, .mic, input, clock: clock)
        _ = try await session.start()
        // The retry waits on the session's clock before it starts the microphone again.
        await pollUntil("the retry to start the microphone") {
            clock.tick(advancing: 0)
            return input.isHeld
        }
        // It does not wait for the retry.
        _ = await session.finish()
        input.gate.open()
        await expectOff(input, after: 1, rig)
    }
}

/// Switching the plugin off and quitting reach a session that is still starting.
@MainActor
@Suite(.endsControllerRigs) struct MeetingShutDownWhileStartingTests {
    @Test func shuttingDownWhileTheSessionStartsAsksItToFinish() async throws {
        let rig = try ControllerRig()
        let release = Latch()
        rig.behaviour.startLatch = release
        rig.controller.start()
        await eventually("the session is starting") { rig.session?.startCount == 1 }
        let shutDown = Task { @MainActor in await rig.controller.shutDown() }
        await eventually("the session is asked to finish") { rig.session?.finishCount == 1 }
        release.open()
        #expect(await shutDown.value)
        #expect(rig.controller.phase == .idle)
        #expect(!rig.activity.isActive)
    }
}
