import Foundation
import LintelTestSupport
import Synchronization
import Testing

@testable import DictationPlugin
@testable import LintelSpeech

/// A microphone whose `start` is still busy when the user stops. Like the real engine at its worst, a `stop` that
/// comes before the start is over does not keep it from opening.
final class SlowOpeningInput: InputFallbackReporting {
    struct StartFailure: Error {}

    private struct State {
        var starting = false
        var opened = false
        var open = false
        var stops = 0
        var continuation: AsyncStream<[Float]>.Continuation?
    }

    let gate = Latch()
    let changed = ChangeBell()
    let fails: Bool
    let fallback: InputFallback?
    private let state = Mutex(State())

    init(fails: Bool = false, fallback: InputFallback? = nil) {
        self.fails = fails
        self.fallback = fallback
    }

    var isStarting: Bool { state.withLock { $0.starting } }
    /// The start is over: the microphone was open at least for a moment.
    var hasOpened: Bool { state.withLock { $0.opened } }
    var isOpen: Bool { state.withLock { $0.open } }
    var stops: Int { state.withLock { $0.stops } }

    func setFallbackHandler(_ handler: (@Sendable (InputFallback?) -> Void)?) {}

    func start(onLevel: @escaping @Sendable (Float) -> Void) async throws -> AsyncStream<[Float]> {
        state.withLock { $0.starting = true }
        changed.ring()
        await gate.wait()
        if fails { throw StartFailure() }
        let (stream, continuation) = AsyncStream<[Float]>.makeStream()
        state.withLock {
            $0.opened = true
            $0.open = true
            $0.continuation = continuation
        }
        changed.ring()
        return stream
    }

    func stop() async {
        state.withLock {
            $0.open = false
            $0.stops += 1
            $0.continuation?.finish()
        }
        changed.ring()
    }

    func starting() async {
        await changed.wait { isStarting }
    }

    func stopped(times: Int = 1) async {
        await changed.wait { stops >= times }
    }
}

/// Stopping a dictation while it is still starting: nothing is left recording, and the next dictation works.
@MainActor
@Suite struct DictationOpeningMicrophoneTests {
    typealias Rig = DictationControllerTests.Rig

    /// The first recording gets `input`, every later one a microphone that works at once.
    private func rig(opening input: SlowOpeningInput) throws -> Rig {
        let rig = try Rig()
        let seconds = rig.audioSeconds
        var made = 0
        rig.makeInput = {
            made += 1
            return made == 1 ? input : ScriptedAudioInput(seconds: seconds, fallback: nil)
        }
        return rig
    }

    private func pasted(_ rig: Rig) -> Int { rig.hud.milestones.filter { $0 == "pasted" }.count }

    /// Records and ends a dictation with the menu command, up to the pasted text.
    private func expectADictationWorks(_ controller: DictationController, _ rig: Rig) async {
        let before = pasted(rig)
        await pollUntil("the controller to be free") { !controller.isBusy }
        let sessions = rig.audioStarted
        controller.menu()
        await pollUntil("the recording") { rig.audioStarted == sessions + 1 }
        controller.menu()
        await pollUntil("the text to be pasted") { pasted(rig) == before + 1 }
    }

    @Test func escapeWhileTheMicrophoneOpensLeavesItClosed() async throws {
        let input = SlowOpeningInput()
        let rig = try rig(opening: input)
        defer { rig.tearDown() }
        let controller = rig.controller()
        controller.menu()
        let preparing = controller.finishTask
        await input.starting()
        controller.cancel()
        #expect(!controller.isBusy)
        await input.stopped()
        input.gate.open()
        await preparing?.value
        await input.stopped(times: 2)
        #expect(!input.isOpen)
        #expect(!rig.hud.milestones.contains("problem:noMicrophone"))
        await expectADictationWorks(controller, rig)
    }

    @Test func releasingTheShortcutWhileTheMicrophoneOpensLeavesItClosed() async throws {
        let input = SlowOpeningInput()
        let rig = try rig(opening: input)
        defer { rig.tearDown() }
        let controller = rig.controller()
        controller.keyEvent(.down)
        await input.starting()
        rig.now += .milliseconds(900)
        controller.keyEvent(.up)
        input.gate.open()
        await input.changed.wait { input.hasOpened && !input.isOpen }
        await expectADictationWorks(controller, rig)
    }

    @Test func switchingThePluginOffWhileTheMicrophoneOpensLeavesItClosed() async throws {
        let input = SlowOpeningInput()
        let rig = try rig(opening: input)
        defer { rig.tearDown() }
        let controller = rig.controller()
        controller.menu()
        await input.starting()
        let done = Mutex(false)
        let shutDown = Task {
            await controller.shutDown()
            done.withLock { $0 = true }
        }
        await input.stopped()
        // Switching off is over only when the microphone is closed.
        #expect(!done.withLock { $0 })
        input.gate.open()
        await shutDown.value
        #expect(!input.isOpen)
        // Switched on again, with a new controller.
        await expectADictationWorks(rig.controller(), rig)
    }

    @Test func switchingThePluginOffBeforeTheMicrophoneOpensNeverOpensIt() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        let controller = rig.controller()
        controller.menu()
        let preparing = controller.finishTask
        await controller.shutDown()
        await preparing?.value
        #expect(rig.audioStarted == 0)
        // A press that arrives after the plugin was switched off starts nothing either.
        let off = rig.controller()
        await off.shutDown()
        off.menu()
        #expect(!off.isBusy)
        #expect(rig.audioStarted == 0)
    }

    @Test func aMicrophoneThatFailsAfterThePluginWasSwitchedOffShowsNoPill() async throws {
        let input = SlowOpeningInput(fails: true)
        let rig = try rig(opening: input)
        defer { rig.tearDown() }
        let controller = rig.controller()
        controller.menu()
        let preparing = controller.finishTask
        await input.starting()
        let shutDown = Task { await controller.shutDown() }
        await input.stopped()
        input.gate.open()
        await shutDown.value
        await preparing?.value
        #expect(!rig.hud.milestones.contains("problem:noMicrophone"))
    }

    @Test func aCancelAndANewPressWhileTheMicrophoneOpensLeaveTheFirstOneClosed() async throws {
        let input = SlowOpeningInput()
        let rig = try rig(opening: input)
        defer { rig.tearDown() }
        let controller = rig.controller()
        controller.menu()
        let preparing = controller.finishTask
        await input.starting()
        controller.cancel()
        controller.menu()
        await pollUntil("the second recording") { rig.audioStarted == 2 }
        await input.stopped()
        input.gate.open()
        await preparing?.value
        await input.stopped(times: 2)
        #expect(!input.isOpen)
        // The new dictation is not touched by the old one and ends as usual.
        #expect(controller.busyReason == .recording)
        controller.menu()
        await pollUntil("the text to be pasted") { pasted(rig) == 1 }
    }

    @Test func aCancelledOpeningThatThenFailsSaysNothingAndLeavesTheNewDictationAlone() async throws {
        let input = SlowOpeningInput(fails: true)
        let rig = try rig(opening: input)
        defer { rig.tearDown() }
        let controller = rig.controller()
        controller.menu()
        let preparing = controller.finishTask
        await input.starting()
        controller.cancel()
        controller.menu()
        await pollUntil("the second recording") { rig.audioStarted == 2 }
        input.gate.open()
        await preparing?.value
        #expect(!rig.hud.milestones.contains("problem:noMicrophone"))
        #expect(controller.busyReason == .recording)
        controller.menu()
        await pollUntil("the text to be pasted") { pasted(rig) == 1 }
    }

    /// The first start is still in its checks when the user cancels and presses again.
    @Test func aCancelAndANewPressDuringTheChecksStartOnlyTheNewDictation() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        let controller = rig.controller()
        var again = false
        // Queued from inside the check, so it runs while the model folder is being looked up.
        rig.onPackage = {
            guard !again else { return }
            again = true
            Task {
                controller.cancel()
                controller.menu()
            }
        }
        controller.menu()
        let first = controller.finishTask
        await first?.value
        await pollUntil("the new recording") { rig.audioStarted > 0 }
        controller.menu()
        await pollUntil("the text to be pasted") { pasted(rig) == 1 }
        #expect(rig.audioStarted == 1)
    }

    @Test func aCancelledDictationCannotEndTheNewOne() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        let controller = rig.controller()
        controller.menu()
        await pollUntil("the first recording") { rig.hud.milestones.contains("recording") }
        controller.cancel()
        controller.menu()
        await pollUntil("the second recording") { rig.sessionEvents.count == 2 }
        // The old session speaks first, then the new one: both reach the controller in this order.
        rig.sessionEvents[0](.loadFailed(busy: false))
        rig.sessionEvents[1](.level(0.42))
        await pollUntil("the new level, or the end of the dictation") {
            // Anywhere in the history: the input sends levels of its own, which may already have replaced this one.
            let shown = rig.hud.states.contains { state in
                if case .recording(let recording) = state { recording.level == 0.42 } else { false }
            }
            return shown || !controller.isBusy
        }
        #expect(controller.busyReason == .recording)
        controller.cancel()
    }
}

/// The same races inside one session, for the guards the controller's own would hide.
@Suite struct DictationSessionOpeningTests {
    private func session(
        _ input: SlowOpeningInput, engine: FakeEngine = FakeEngine(), lease: SpeechEngineLease = SpeechEngineLease(),
        events: EventLog = EventLog()
    ) -> DictationSession {
        DictationSession(
            audio: input, vad: RangeVAD([]), engine: engine, modelFolder: URL(filePath: "/tmp/none"), lease: lease,
            onEvent: { events.append($0) })
    }

    @Test func aSessionCancelledBeforeItStartsOpensNothing() async throws {
        let input = SlowOpeningInput()
        input.gate.open()
        let session = session(input)
        await session.cancel()
        try await session.start()
        #expect(!input.isStarting)
        #expect(!input.isOpen)
    }

    @Test func aCancelDuringTheOpeningReportsNothingAboutTheMicrophone() async throws {
        let input = SlowOpeningInput(fallback: InputFallback(requestedName: "USB MICROPHONE", usingName: nil))
        let events = EventLog()
        let session = session(input, events: events)
        let starting = Task { try await session.start() }
        await input.starting()
        let cancelling = Task { await session.cancel() }
        await input.stopped()
        input.gate.open()
        try await starting.value
        await cancelling.value
        #expect(!input.isOpen)
        #expect(!events.all.contains { if case .microphoneFallback = $0 { true } else { false } })
    }

    @Test func aCancelGivesTheModelBackWithoutWaitingForTheMicrophone() async throws {
        let input = SlowOpeningInput()
        let engine = FakeEngine()
        let lease = SpeechEngineLease()
        let session = session(input, engine: engine, lease: lease)
        let starting = Task { try await session.start() }
        await input.starting()
        await pollUntil("the model to load") { engine.isLoaded }
        let cancelling = Task { await session.cancel() }
        // Given back, so it can be unloaded while the microphone is still opening.
        await pollUntil("the model to be unloaded") {
            await lease.evictIdle()
            return !engine.isLoaded
        }
        input.gate.open()
        try await starting.value
        await cancelling.value
        #expect(!input.isOpen)
    }

    /// Switching off unloads the model right after it gave it back, also when a cancel is already giving it back.
    @Test func everyReleaseOfTheModelReturnsOnlyOnceItIsBack() async throws {
        let input = SlowOpeningInput()
        input.gate.open()
        let engine = FakeEngine()
        let loadGate = Gate()
        engine.loadGate = loadGate
        let lease = SpeechEngineLease()
        let session = session(input, engine: engine, lease: lease)
        try await session.start()
        let returned = Mutex(0)
        let cancelling = Task {
            await session.cancel()
            returned.withLock { $0 += 1 }
        }
        let givingBack = Task {
            await session.giveBackModel()
            returned.withLock { $0 += 1 }
        }
        // Neither may return while the model is still loading, whichever asked first.
        for _ in 0..<50 where returned.withLock({ $0 }) == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(returned.withLock { $0 } == 0)
        loadGate.open()
        await cancelling.value
        await givingBack.value
        await lease.evictIdle()
        #expect(!engine.isLoaded)
    }

    @Test func finishingWhileTheMicrophoneOpensLeavesItClosed() async throws {
        let input = SlowOpeningInput()
        let session = session(input)
        let starting = Task { try await session.start() }
        await input.starting()
        let finishing = Task { try await session.finish() }
        await pollUntil("the finish to be under way") { await session.finishing }
        input.gate.open()
        try await starting.value
        await #expect(throws: DictationSession.Failure.silence) { try await finishing.value }
        #expect(!input.isOpen)
    }
}
