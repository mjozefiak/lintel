import AVFoundation
import Foundation
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelSpeech
@testable import MeetingsPlugin

/// A thread of its own for a session's start: the fake engine blocks it, like a start stuck in the system, and the
/// threads of the pool stay free for the restart and for other tests.
private final class OwnThread: TaskExecutor {
    private let queue = DispatchQueue(label: "lintel.tests.stuck-microphone-start")

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        queue.async { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
    }
}

private func startOnItsOwnThread(_ session: MeetingSession) async throws {
    let start = Task(executorPreference: OwnThread()) { try await session.start() }
    _ = try await start.value
}

private final class MicEngine: CaptureEngine, @unchecked Sendable {
    let source = NSObject()
    private let fails: Bool
    private let whileStarting: (@Sendable (MicEngine) -> Void)?
    private let state = Mutex(false)

    init(fails: Bool = false, whileStarting: (@Sendable (MicEngine) -> Void)? = nil) {
        self.fails = fails
        self.whileStarting = whileStarting
    }

    var running: Bool { state.withLock { $0 } }
    var notificationSource: AnyObject { source }
    var inputFormat: AVAudioFormat {
        AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!
    }

    func select(deviceUID: String) throws {}
    func installTap(format: AVAudioFormat, _ block: @escaping @Sendable (AVAudioPCMBuffer) -> Void) {}
    func removeTap() {}
    func start() throws {
        whileStarting?(self)
        if fails { throw CaptureError.noInputDevice }
        state.withLock { $0 = true }
    }
    func stop() { state.withLock { $0 = false } }
}

/// The real `MicrophoneCapture` over fake engines. The first start fails after a change of the audio
/// configuration has already brought up a second engine.
private final class RacingMicrophone: Sendable {
    private let engines = Mutex<[MicEngine]>([])
    let center = NotificationCenter()
    private let secondRuns = DispatchSemaphore(value: 0)

    var count: Int { engines.withLock { $0.count } }
    var running: Int { engines.withLock { $0.filter(\.running).count } }

    private func make() -> MicEngine {
        let index = engines.withLock { $0.count }
        let engine: MicEngine
        if index == 0 {
            engine = MicEngine(
                fails: true,
                whileStarting: { [center, self] first in
                    center.post(name: .AVAudioEngineConfigurationChange, object: first.source)
                    // Only a guard against a hung test: a loaded run schedules the restart late.
                    _ = secondRuns.wait(timeout: .now() + 60)
                    // The restart still looks, after its engine started, whether it is the current one.
                    Thread.sleep(forTimeInterval: 0.1)
                })
        } else {
            engine = MicEngine(whileStarting: { [secondRuns] _ in secondRuns.signal() })
        }
        engines.withLock { $0.append(engine) }
        return engine
    }

    func capture() -> MicrophoneCapture {
        MicrophoneCapture(
            deviceUID: nil, deviceName: nil,
            devices: { [MicrophoneCapture.InputDevice(uid: "builtin", name: "MacBook Pro Microphone")] },
            defaultInputName: { "MacBook Pro Microphone" }, makeEngine: { self.make() }, notifications: center,
            restartDelays: [.milliseconds(1)], sleep: { _ in })
    }
}

/// A microphone whose failed start leaves it on until somebody stops it.
private final class HalfOpenInput: AudioInput {
    struct StartFailure: Error {}

    private let state = Mutex(false)
    var isOn: Bool { state.withLock { $0 } }

    func start(onLevel: @escaping @Sendable (Float) -> Void) async throws -> AsyncStream<[Float]> {
        state.withLock { $0 = true }
        throw StartFailure()
    }

    func stop() async { state.withLock { $0 = false } }
}

/// A meeting whose microphone failed to start leaves no microphone on, however it ends.
@Suite struct MeetingFailedMicrophoneStartTests {
    @Test func endingWithoutARetryLeavesNoMicrophoneEngineRunning() async throws {
        let rig = try SessionRig()
        let mic = RacingMicrophone()
        let session = rig.session(mic: TrackScript(), system: TrackScript(), micAudio: mic.capture())
        try await startOnItsOwnThread(session)
        #expect(mic.count == 2)
        _ = await session.finish()
        #expect(mic.running == 0)
    }

    @Test func aRetryAndThenTheEndLeaveNoMicrophoneEngineRunning() async throws {
        let rig = try SessionRig()
        let mic = RacingMicrophone()
        let clock = TestClock()
        let session = rig.session(mic: TrackScript(), system: TrackScript(), clock: clock, micAudio: mic.capture())
        let log = SessionEventLog(session)
        try await startOnItsOwnThread(session)
        // The retry waits on the session's clock.
        await pollUntil("the microphone to be started again") {
            clock.tick(advancing: 0)
            return log.contains { $0 == .trackResumed(.mic) }
        }
        _ = await session.finish()
        #expect(mic.running == 0)
    }

    @Test func aMeetingThatDoesNotStartAtAllLeavesNoMicrophoneEngineRunning() async throws {
        let rig = try SessionRig()
        let mic = RacingMicrophone()
        let session = rig.session(
            mic: TrackScript(), system: TrackScript(), systemInput: ControlledInput(failStart: true),
            micAudio: mic.capture())
        await #expect(throws: MeetingSessionError.noAudioInput) { try await startOnItsOwnThread(session) }
        #expect(mic.running == 0)
    }

    @Test func endingStopsAMicrophoneThatIsStillWaitingForARetry() async throws {
        let rig = try SessionRig()
        let mic = HalfOpenInput()
        let session = rig.session(mic: TrackScript(), system: TrackScript(), micAudio: mic)
        _ = try await session.start()
        _ = await session.finish()
        #expect(!mic.isOn)
    }

    @Test func aFailedStartStopsTheMicrophoneThatWasToBeRetried() async throws {
        let rig = try SessionRig()
        let mic = HalfOpenInput()
        let session = rig.session(
            mic: TrackScript(), system: TrackScript(), systemInput: ControlledInput(failStart: true), micAudio: mic)
        await #expect(throws: MeetingSessionError.noAudioInput) { try await session.start() }
        #expect(!mic.isOn)
    }
}
