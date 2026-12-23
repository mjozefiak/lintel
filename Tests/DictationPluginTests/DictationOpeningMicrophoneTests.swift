import Foundation
import Synchronization
import Testing

@testable import DictationPlugin
@testable import LintelSpeech

/// A microphone whose `start` is still busy when the user stops. Like the real engine at its worst, a `stop` that
/// comes before the start is over does not keep it from opening.
final class SlowOpeningInput: AudioInput {
    private struct State {
        var starting = false
        var opened = false
        var open = false
        var continuation: AsyncStream<[Float]>.Continuation?
    }

    let gate = Gate()
    private let state = Mutex(State())

    var isStarting: Bool { state.withLock { $0.starting } }
    /// The start is over: the microphone was open at least for a moment.
    var hasOpened: Bool { state.withLock { $0.opened } }
    var isOpen: Bool { state.withLock { $0.open } }

    func start(onLevel: @escaping @Sendable (Float) -> Void) async throws -> AsyncStream<[Float]> {
        state.withLock { $0.starting = true }
        await gate.wait()
        let (stream, continuation) = AsyncStream<[Float]>.makeStream()
        state.withLock {
            $0.opened = true
            $0.open = true
            $0.continuation = continuation
        }
        return stream
    }

    func stop() async {
        state.withLock {
            $0.open = false
            $0.continuation?.finish()
        }
    }
}

/// Stopping a dictation while it is still starting: nothing is left recording, and the next dictation works.
@MainActor
@Suite struct DictationOpeningMicrophoneTests {
    typealias Rig = DictationControllerTests.Rig

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<1000 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }

    /// Time for a stop that was asked for to reach the microphone, and for what follows a start to run.
    private func pause() async {
        try? await Task.sleep(for: .milliseconds(100))
    }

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

    /// Records and ends a dictation with the menu command, up to the pasted text.
    private func expectADictationWorks(_ controller: DictationController, _ rig: Rig) async {
        await waitUntil { !controller.isBusy }
        let before = rig.hud.milestones.filter { $0 == "pasted" }.count
        let sessions = rig.audioStarted
        controller.menu()
        await waitUntil { rig.audioStarted == sessions + 1 }
        await pause()
        controller.menu()
        await waitUntil { rig.hud.milestones.filter { $0 == "pasted" }.count == before + 1 }
    }

    @Test func escapeWhileTheMicrophoneOpensLeavesItClosed() async throws {
        let input = SlowOpeningInput()
        let rig = try rig(opening: input)
        defer { rig.tearDown() }
        let controller = rig.controller()
        controller.menu()
        await waitUntil { input.isStarting }
        controller.cancel()
        #expect(!controller.isBusy)
        await pause()
        input.gate.open()
        await waitUntil { input.hasOpened }
        await pause()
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
        await waitUntil { input.isStarting }
        rig.now += .milliseconds(900)
        controller.keyEvent(.up)
        await pause()
        input.gate.open()
        await waitUntil { input.hasOpened && !input.isOpen }
        await expectADictationWorks(controller, rig)
    }

    @Test func switchingThePluginOffWhileTheMicrophoneOpensLeavesItClosed() async throws {
        let input = SlowOpeningInput()
        let rig = try rig(opening: input)
        defer { rig.tearDown() }
        let controller = rig.controller()
        controller.menu()
        await waitUntil { input.isStarting }
        let done = Mutex(false)
        let shutDown = Task {
            await controller.shutDown()
            done.withLock { $0 = true }
        }
        await pause()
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
        await controller.shutDown()
        await pause()
        #expect(rig.audioStarted == 0)
        // A press that arrives after the plugin was switched off starts nothing either.
        controller.menu()
        await pause()
        #expect(rig.audioStarted == 0)
        #expect(!controller.isBusy)
    }

    @Test func aCancelAndANewPressWhileTheMicrophoneOpensLeaveTheFirstOneClosed() async throws {
        let input = SlowOpeningInput()
        let rig = try rig(opening: input)
        defer { rig.tearDown() }
        let controller = rig.controller()
        controller.menu()
        await waitUntil { input.isStarting }
        controller.cancel()
        controller.menu()
        await waitUntil { rig.audioStarted == 2 }
        await pause()
        input.gate.open()
        await waitUntil { input.hasOpened }
        await pause()
        #expect(!input.isOpen)
        // The new dictation is not touched by the old one and ends as usual.
        #expect(controller.busyReason == .recording)
        controller.menu()
        await waitUntil { rig.hud.milestones.contains("pasted") }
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
        await waitUntil { rig.audioStarted > 0 }
        await pause()
        #expect(rig.audioStarted == 1)
    }

    @Test func aCancelledDictationCannotEndTheNewOne() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        let controller = rig.controller()
        controller.menu()
        await waitUntil { rig.hud.milestones.contains("recording") }
        controller.cancel()
        controller.menu()
        await waitUntil { rig.sessionEvents.count == 2 }
        rig.sessionEvents[0](.loadFailed(busy: false))
        await pause()
        #expect(controller.busyReason == .recording)
        controller.cancel()
    }
}
