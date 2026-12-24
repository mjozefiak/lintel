import AVFoundation
import Foundation
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelSpeech

/// An engine that only knows whether it runs and whether it has a tap. Nothing real is opened.
private final class Engine: CaptureEngine, @unchecked Sendable {
    let source = NSObject()
    private let fails: Bool
    private let whileStarting: (@Sendable (Engine) -> Void)?
    private let state = Mutex((running: false, tapped: false))

    init(fails: Bool = false, whileStarting: (@Sendable (Engine) -> Void)? = nil) {
        self.fails = fails
        self.whileStarting = whileStarting
    }

    var running: Bool { state.withLock { $0.running } }
    var hasTap: Bool { state.withLock { $0.tapped } }
    var notificationSource: AnyObject { source }
    var inputFormat: AVAudioFormat {
        AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!
    }

    func select(deviceUID: String) throws {}
    func installTap(format: AVAudioFormat, _ block: @escaping @Sendable (AVAudioPCMBuffer) -> Void) {
        state.withLock { $0.tapped = true }
    }
    func removeTap() { state.withLock { $0.tapped = false } }
    func start() throws {
        whileStarting?(self)
        if fails { throw CaptureError.noInputDevice }
        state.withLock { $0.running = true }
    }
    func stop() { state.withLock { $0.running = false } }
}

private final class Engines: Sendable {
    private let state = Mutex<[Engine]>([])
    private let script: @Sendable (Int) -> Engine

    init(_ script: @escaping @Sendable (Int) -> Engine = { _ in Engine() }) { self.script = script }

    var all: [Engine] { state.withLock { $0 } }
    func make() -> Engine {
        state.withLock { engines in
            let engine = script(engines.count)
            engines.append(engine)
            return engine
        }
    }
}

/// Knows which observers are still registered.
private final class CountingCenter: NotificationCenter, @unchecked Sendable {
    private let registered = Mutex<Set<ObjectIdentifier>>([])
    var observers: Int { registered.withLock { $0.count } }

    override func addObserver(
        forName name: NSNotification.Name?, object obj: Any?, queue: OperationQueue?,
        using block: @escaping @Sendable (Notification) -> Void
    ) -> any NSObjectProtocol {
        let token = super.addObserver(forName: name, object: obj, queue: queue, using: block)
        registered.withLock { _ = $0.insert(ObjectIdentifier(token)) }
        return token
    }

    override func removeObserver(_ observer: Any) {
        registered.withLock { _ = $0.remove(ObjectIdentifier(observer as AnyObject)) }
        super.removeObserver(observer)
    }
}

/// A start that fails, or a second start, leaves no engine behind that nobody holds.
@Suite struct MicrophoneCaptureFailedStartTests {
    private let builtIn = MicrophoneCapture.InputDevice(uid: "builtin", name: "MacBook Pro Microphone")
    private let usb = MicrophoneCapture.InputDevice(uid: "usb-1", name: "USB MICROPHONE")

    private func capture(
        uid: String? = nil, engines: Engines, center: NotificationCenter,
        devices: (@Sendable () -> [MicrophoneCapture.InputDevice])? = nil
    ) -> MicrophoneCapture {
        let builtIn = builtIn
        return MicrophoneCapture(
            deviceUID: uid, deviceName: uid == nil ? nil : "USB MICROPHONE", devices: devices ?? { [builtIn] },
            defaultInputName: { "MacBook Pro Microphone" }, makeEngine: { engines.make() }, notifications: center,
            restartDelays: [.milliseconds(1)], sleep: { _ in })
    }

    /// The audio configuration changes while the first engine starts, a second engine takes over, and only then
    /// does the first one report that it could not start.
    private func failedStartAfterARestart() async throws -> (MicrophoneCapture, Engines, CountingCenter) {
        let center = CountingCenter()
        // Signalled once the restarted engine has taken over: it reports the device that went away.
        let restarted = DispatchSemaphore(value: 0)
        let engines = Engines { index in
            guard index == 0 else { return Engine() }
            return Engine(
                fails: true,
                whileStarting: { engine in
                    center.post(name: .AVAudioEngineConfigurationChange, object: engine.source)
                    #expect(restarted.wait(timeout: .now() + 60) == .success, "no engine took over")
                })
        }
        let present = Mutex([builtIn, usb])
        let builtIn = builtIn
        let capture = capture(
            uid: usb.uid, engines: engines, center: center,
            devices: {
                present.withLock { devices in
                    defer { devices = [builtIn] }
                    return devices
                }
            })
        capture.setFallbackHandler { _ in restarted.signal() }
        // The first engine blocks its thread until the restart is done, and the restart runs on the pool.
        await offPool {
            await #expect(throws: CaptureError.self) { _ = try await capture.start(onLevel: { _ in }) }
        }
        try #require(engines.all.count == 2)
        return (capture, engines, center)
    }

    @Test func aFailedStartStopsTheEngineARestartStarted() async throws {
        let (_, engines, center) = try await failedStartAfterARestart()
        #expect(!engines.all[1].running)
        #expect(!engines.all[1].hasTap)
        // Its observer is gone too.
        #expect(center.observers == 0)
    }

    @Test func afterSuchAFailureAStartAndAStopLeaveNothingRunning() async throws {
        let (capture, engines, _) = try await failedStartAfterARestart()
        _ = try await capture.start(onLevel: { _ in })
        await capture.stop()
        #expect(engines.all.allSatisfy { !$0.running && !$0.hasTap })
    }

    @Test func aSecondStartStopsTheEngineOfTheFirst() async throws {
        let center = CountingCenter()
        let engines = Engines()
        let capture = capture(engines: engines, center: center)
        let first = try await capture.start(onLevel: { _ in })
        let ended = Latch()
        Task {
            for await _ in first {}
            ended.open()
        }
        _ = try await capture.start(onLevel: { _ in })
        // Required: an engine that was not closed leaves the first stream open, and there is nothing to wait for.
        try #require(!engines.all[0].running)
        try #require(!engines.all[0].hasTap)
        await ended.wait()
        #expect(engines.all[1].running)
        #expect(center.observers == 1)
        await capture.stop()
        #expect(!engines.all[1].running)
        #expect(center.observers == 0)
    }

    @Test func aStartThatFailsLeavesANewerStartAlone() async throws {
        let center = NotificationCenter()
        let held = Mutex<MicrophoneCapture?>(nil)
        let engines = Engines { index in
            guard index == 0 else { return Engine() }
            return Engine(
                fails: true,
                whileStarting: { _ in
                    let capture = held.withLock { $0 }
                    blocking { _ = try? await capture?.start(onLevel: { _ in }) }
                })
        }
        let capture = capture(engines: engines, center: center)
        held.withLock { $0 = capture }
        await offPool {
            await #expect(throws: CaptureError.self) { _ = try await capture.start(onLevel: { _ in }) }
        }
        try #require(engines.all.count == 2)
        #expect(engines.all[1].running)
        #expect(engines.all[1].hasTap)
        // It still follows a change of the audio configuration.
        center.post(name: .AVAudioEngineConfigurationChange, object: engines.all[1].source)
        await pollUntil("the restarted engine") { engines.all.count == 3 && engines.all[2].running }
        await capture.stop()
        #expect(engines.all.allSatisfy { !$0.running })
    }

    /// A restart runs in a task of its own. When a stop and a new start came first, the engine it finds belongs to
    /// the new recording.
    @Test func aRestartOfAnEarlierRecordingLeavesTheNewEngineAlone() async throws {
        let center = CountingCenter()
        let engines = Engines()
        let capture = capture(engines: engines, center: center)
        _ = try await capture.start(onLevel: { _ in })
        await capture.stop()
        _ = try await capture.start(onLevel: { _ in })
        try #require(engines.all.count == 2)
        // No recording has this token: it stands for the one of the first recording.
        await capture.restart(-1, continuation: AsyncStream<[Float]>.makeStream().continuation, onLevel: { _ in })
        #expect(engines.all.count == 2)
        #expect(engines.all[1].running)
        #expect(engines.all[1].hasTap)
        #expect(center.observers == 1)
        await capture.stop()
        #expect(engines.all.allSatisfy { !$0.running && !$0.hasTap })
        #expect(center.observers == 0)
    }
}
