import AVFoundation
import Foundation
import LintelKit
import LintelTestSupport
import Synchronization
import Testing

@testable import DictationPlugin
@testable import LintelSpeech

/// A 16 kHz engine the test drives, in place of the real one. Nothing real is opened.
private final class Engine: CaptureEngine, @unchecked Sendable {
    let source = NSObject()
    let started = Latch()
    private let fails: Bool
    private let tap = Mutex<(@Sendable (AVAudioPCMBuffer) -> Void)?>(nil)

    init(fails: Bool) {
        self.fails = fails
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

/// One recording's microphone: the real capture over scripted engines, the first of which works.
private final class Microphone: Sendable {
    private let made = Mutex<[Engine]>([])
    let count = CountLatch()
    let center = NotificationCenter()
    /// The wait that is never over by itself, and what tells that it was given up.
    let clock = TestClock()
    let waitEnded = CountLatch()
    private let slept = Mutex(Duration.zero)
    private let base = ContinuousClock.now
    private let fails: @Sendable (Int) -> Bool
    private let timePasses: Bool

    init(timePasses: Bool = true, fails: @escaping @Sendable (Int) -> Bool = { _ in false }) {
        self.timePasses = timePasses
        self.fails = fails
    }

    var engines: [Engine] { made.withLock { $0 } }

    func capture() -> MicrophoneCapture {
        let sleeper = clock.sleeper
        return MicrophoneCapture(
            deviceUID: nil, deviceName: nil,
            devices: { [MicrophoneCapture.InputDevice(uid: "builtin", name: "Microphone")] },
            defaultInputName: { "Microphone" }, makeEngine: { self.make() }, notifications: center,
            restartDelays: [.milliseconds(100), .milliseconds(250), .milliseconds(500)],
            sleep: { duration in
                guard self.timePasses else {
                    try? await sleeper(duration)
                    self.waitEnded.increment()
                    return
                }
                self.slept.withLock { $0 += duration }
            },
            inputWait: .init(
                limit: .seconds(10), interval: .milliseconds(500), inputChanges: { AsyncStream { _ in } }),
            now: { self.base.advanced(by: self.slept.withLock { $0 }) })
    }

    private func make() -> Engine {
        let engine = made.withLock { engines in
            let engine = Engine(fails: fails(engines.count))
            engines.append(engine)
            return engine
        }
        count.increment()
        return engine
    }

    /// Waits for the recording to run and says `seconds` into it.
    func say(seconds: Double, engine index: Int = 0) async {
        await count.wait(atLeast: index + 1, "the engine")
        await engines[index].started.wait("the input")
        engines[index].deliver(seconds: seconds)
    }

    func lose() {
        center.post(name: .AVAudioEngineConfigurationChange, object: engines[0].source)
    }
}

/// A dictation whose microphone is lost: it is waited for, and what was said is never lost or pasted by itself.
@MainActor
@Suite(.timeLimit(.minutes(5))) struct DictationLostMicrophoneTests {
    typealias Rig = DictationControllerTests.Rig

    @MainActor private struct Setup {
        let rig: Rig
        let controller: DictationController
        let bell = ChangeBell()

        init(_ microphone: Microphone) throws {
            let rig = try Rig()
            self.rig = rig
            let bell = bell
            rig.makeInput = { microphone.capture() }
            rig.hud.onShow = { _ in bell.ring() }
            rig.hud.onHide = { bell.ring() }
            // One sentence in the first second, one after a two-second gap.
            let second = AudioFormat.sampleRate
            rig.ranges = [(second / 4)..<(second / 2), (13 * second / 4)..<(7 * second / 2)]
            controller = rig.controller()
        }

        func finished() async {
            await bell.wait("the dictation to end") { !controller.isBusy }
        }
    }

    @Test func thePluginWaitsTenSecondsForALostMicrophone() {
        let capture = DictationPlugin.microphone(deviceUID: nil, deviceName: nil)
        #expect(capture.inputWait?.limit == .seconds(10))
        #expect(capture.inputWait?.interval == .milliseconds(500))
    }

    @Test func aMicrophoneBackOnTheSixthAttemptKeepsTheTextFromBothSides() async throws {
        let microphone = Microphone { (1...5).contains($0) }
        let setup = try Setup(microphone)
        defer { setup.rig.tearDown() }
        setup.controller.menu()
        await microphone.say(seconds: 1)
        microphone.lose()

        await microphone.say(seconds: 1, engine: 6)
        setup.controller.menu()
        await setup.finished()

        #expect(setup.rig.recorded.map(\.rawText) == ["segment 10 segment 10"])
        #expect(setup.rig.paste.events.posts == 1)
    }

    @Test func aMicrophoneThatNeverComesBackEndsWithWhatWasSaidAndTheNextOneWorks() async throws {
        let lost = Microphone { $0 > 0 }
        let setup = try Setup(lost)
        defer { setup.rig.tearDown() }
        setup.controller.menu()
        await lost.say(seconds: 1)
        lost.lose()
        await setup.finished()

        #expect(setup.rig.recorded.map(\.rawText) == ["segment 10"])
        #expect(setup.rig.paste.events.posts == 1)
        #expect(setup.rig.claim.holder == nil)

        let next = Microphone()
        setup.rig.makeInput = { next.capture() }
        setup.controller.menu()
        await next.say(seconds: 1)
        setup.controller.menu()
        await setup.finished()

        #expect(setup.rig.recorded.count == 2)
        #expect(setup.rig.paste.events.posts == 2)
    }

    private enum End: CaseIterable { case byTheUser, escape, quit, sleep }

    private func end(_ how: End) async throws {
        let microphone = Microphone(timePasses: false) { $0 > 0 }
        let setup = try Setup(microphone)
        defer { setup.rig.tearDown() }
        setup.controller.menu()
        await microphone.say(seconds: 1)
        microphone.lose()
        await microphone.clock.waitForSleepers(1)

        switch how {
        case .byTheUser: setup.controller.menu()
        case .escape: setup.rig.escapeHandler?()
        case .quit: await setup.controller.stopCapture()
        case .sleep: setup.rig.paste.workspace.setAway(true)
        }
        await microphone.waitEnded.wait(atLeast: 1, "the attempts to stop")
        // A controller that quits stays where it was: the app is over with it.
        if how != .quit { await setup.finished() }
        // The place in the claim comes back only once the microphone is closed, which can be after the gesture is idle.
        let closed = Latch()
        let holders = setup.rig.claim.changes()
        let watching = Task {
            for await holder in holders where holder == nil {
                closed.open()
                break
            }
        }
        defer { watching.cancel() }
        await closed.wait("the microphone to close")

        #expect(microphone.engines.count == 1)
        #expect(setup.rig.claim.holder == nil)
        switch how {
        case .byTheUser:
            #expect(setup.rig.recorded.map(\.rawText) == ["segment 10"])
            #expect(setup.rig.paste.events.posts == 1)
        case .escape, .quit:
            #expect(setup.rig.recorded.isEmpty)
            #expect(setup.rig.paste.events.posts == 0)
        case .sleep:
            #expect(setup.rig.recorded.map(\.rawText) == ["segment 10"])
            #expect(setup.rig.paste.events.posts == 0)
        }
    }

    @Test func endingWhileWaitingPastesWhatWasSaid() async throws { try await end(.byTheUser) }
    @Test func escapeWhileWaitingStopsTheAttempts() async throws { try await end(.escape) }
    @Test func quittingWhileWaitingStopsTheAttempts() async throws { try await end(.quit) }
    @Test func sleepWhileWaitingKeepsTheTextWithoutAPaste() async throws { try await end(.sleep) }
}
