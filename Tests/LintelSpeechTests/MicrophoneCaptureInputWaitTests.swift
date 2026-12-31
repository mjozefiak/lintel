import AVFoundation
import Foundation
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelSpeech

/// A 16 kHz engine the test drives: what it delivers comes out sample for sample. Nothing real is opened.
private final class Engine: CaptureEngine, @unchecked Sendable {
    let source = NSObject()
    let started = LintelTestSupport.Latch()
    private let fails: Bool
    private let tap = Mutex<(@Sendable (AVAudioPCMBuffer) -> Void)?>(nil)
    private let onStart: @Sendable (Engine) -> Void

    init(fails: Bool, onStart: @escaping @Sendable (Engine) -> Void = { _ in }) {
        self.fails = fails
        self.onStart = onStart
    }

    var notificationSource: AnyObject { source }
    var inputFormat: AVAudioFormat {
        AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    }
    func select(deviceUID: String) throws {}
    func installTap(format: AVAudioFormat, _ block: @escaping @Sendable (AVAudioPCMBuffer) -> Void) {
        tap.withLock { $0 = block }
    }
    func removeTap() { tap.withLock { $0 = nil } }
    func start() throws {
        onStart(self)
        if fails { throw CaptureError.engineFailed(-1) }
        started.open()
    }
    func stop() {}

    func deliver(seconds: Double) {
        let frames = AVAudioFrameCount(seconds * 16_000)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: frames),
            let tap = tap.withLock({ $0 })
        else { return }
        buffer.frameLength = frames
        for index in 0..<Int(frames) { buffer.floatChannelData![0][index] = 0.1 }
        tap(buffer)
    }
}

/// Hands out engines in order: the ones whose number (from 0) `fails` says do not start.
private final class Engines: Sendable {
    private let made = Mutex<[Engine]>([])
    let count = CountLatch()
    private let fails: @Sendable (Int) -> Bool
    /// Told while the engine with that number starts, with what its notifications are posted by.
    private let starting: @Sendable (Int, AnyObject) -> Void

    init(
        fails: @escaping @Sendable (Int) -> Bool,
        starting: @escaping @Sendable (Int, AnyObject) -> Void = { _, _ in }
    ) {
        self.fails = fails
        self.starting = starting
    }

    var all: [Engine] { made.withLock { $0 } }

    func make() -> Engine {
        let engine = made.withLock { engines in
            let number = engines.count
            let engine = Engine(fails: fails(number)) { [starting] in starting(number, $0.source) }
            engines.append(engine)
            return engine
        }
        count.increment()
        return engine
    }
}

/// Time that passes only by being slept.
private final class Slept: Sendable {
    private let total = Mutex(Duration.zero)
    private let base = ContinuousClock.now
    var elapsed: Duration { total.withLock { $0 } }
    var now: ContinuousClock.Instant { base.advanced(by: elapsed) }
    func sleep(_ duration: Duration) { total.withLock { $0 += duration } }
}

@Suite(.timeLimit(.minutes(5))) struct MicrophoneCaptureInputWaitTests {
    private func capture(
        _ engines: Engines, center: NotificationCenter, sleep: @escaping @Sendable (Duration) async -> Void,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
        changes: AsyncStream<Void> = AsyncStream { _ in }
    ) -> MicrophoneCapture {
        MicrophoneCapture(
            deviceUID: nil, deviceName: nil,
            devices: { [MicrophoneCapture.InputDevice(uid: "builtin", name: "Microphone")] },
            defaultInputName: { "Microphone" }, makeEngine: { engines.make() }, notifications: center,
            restartDelays: [.milliseconds(100), .milliseconds(250), .milliseconds(500)], sleep: sleep,
            inputWait: .init(limit: .seconds(10), interval: .milliseconds(500), inputChanges: { changes }),
            now: now)
    }

    private func lose(_ engine: Engine, _ center: NotificationCenter) {
        center.post(name: .AVAudioEngineConfigurationChange, object: engine.source)
    }

    @Test func theSixthAttemptKeepsTheSoundFromBeforeAndAfterTheGap() async throws {
        let engines = Engines { (1...5).contains($0) }
        let center = NotificationCenter()
        let slept = Slept()
        let capture = capture(engines, center: center, sleep: { slept.sleep($0) }, now: { slept.now })
        let stream = try await capture.start(onLevel: { _ in })
        engines.all[0].deliver(seconds: 1)
        lose(engines.all[0], center)

        await engines.count.wait(atLeast: 7, "the sixth attempt")
        await engines.all[6].started.wait("the input to be back")
        engines.all[6].deliver(seconds: 1)
        await capture.stop()

        var samples: [Float] = []
        for await chunk in stream { samples += chunk }
        let second = 16_000
        #expect(samples.count == 4 * second)
        #expect(samples[0..<second].allSatisfy { $0 != 0 })
        // The gap is silence, two seconds at most.
        #expect(samples[second..<(3 * second)].allSatisfy { $0 == 0 })
        #expect(samples[(3 * second)...].allSatisfy { $0 != 0 })
    }

    @Test func withNoInputTheStreamEndsTenSecondsAfterTheLoss() async throws {
        let engines = Engines { $0 > 0 }
        let center = NotificationCenter()
        let slept = Slept()
        let capture = capture(engines, center: center, sleep: { slept.sleep($0) }, now: { slept.now })
        let stream = try await capture.start(onLevel: { _ in })
        engines.all[0].deliver(seconds: 1)
        lose(engines.all[0], center)

        var samples: [Float] = []
        for await chunk in stream { samples += chunk }

        #expect(slept.elapsed == .seconds(10))
        // Three quick attempts, then one every half second.
        #expect(engines.all.count == 1 + 22)
        #expect(samples.filter { $0 != 0 }.count == 16_000)
    }

    @Test func anotherChangeWhileWaitingDoesNotStartTheTenSecondsAgain() async throws {
        let center = NotificationCenter()
        // Time is moved by the attempts alone: each takes a second and the waits none.
        let passed = Slept()
        let engines = Engines(
            fails: { $0 > 0 },
            starting: { number, source in
                guard number > 0 else { return }
                passed.sleep(.seconds(1))
                // The fifth attempt brings one more change of the configuration.
                if number == 5 { center.post(name: .AVAudioEngineConfigurationChange, object: source) }
            })
        let capture = capture(engines, center: center, sleep: { _ in }, now: { passed.now })
        let stream = try await capture.start(onLevel: { _ in })
        lose(engines.all[0], center)

        for await _ in stream {}

        #expect(passed.elapsed == .seconds(10))
        #expect(engines.all.count == 1 + 10)
    }

    @Test func aChangeOfTheInputsDoesNotWaitForTheNextAttempt() async throws {
        let engines = Engines { $0 == 1 }
        let center = NotificationCenter()
        // Never advanced: only a change of the inputs moves the attempts on.
        let clock = TestClock()
        let sleeper = clock.sleeper
        let (changes, changed) = AsyncStream<Void>.makeStream()
        let capture = capture(engines, center: center, sleep: { try? await sleeper($0) }, changes: changes)
        let stream = try await capture.start(onLevel: { _ in })
        lose(engines.all[0], center)

        changed.yield()
        await engines.count.wait(atLeast: 2, "the attempt after the first change")
        changed.yield()
        await engines.count.wait(atLeast: 3, "the attempt after the second change")
        await engines.all[2].started.wait("the input to be back")

        await capture.stop()
        for await _ in stream {}
    }

    @Test func stoppingEndsTheWaitAtOnce() async throws {
        let engines = Engines { $0 > 0 }
        let center = NotificationCenter()
        let clock = TestClock()
        let sleeper = clock.sleeper
        let ended = CountLatch()
        let capture = capture(
            engines, center: center,
            sleep: {
                try? await sleeper($0)
                ended.increment()
            })
        let stream = try await capture.start(onLevel: { _ in })
        engines.all[0].deliver(seconds: 1)
        lose(engines.all[0], center)
        await clock.waitForSleepers(1)

        await capture.stop()
        var samples: [Float] = []
        for await chunk in stream { samples += chunk }
        await ended.wait(atLeast: 1, "the wait to be given up")

        #expect(samples.count == 16_000)
        #expect(engines.all.count == 1)
    }
}
