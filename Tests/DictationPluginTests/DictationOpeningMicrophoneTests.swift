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
        var open = false
        var continuation: AsyncStream<[Float]>.Continuation?
    }

    let gate = Gate()
    private let state = Mutex(State())

    var isStarting: Bool { state.withLock { $0.starting } }
    var isOpen: Bool { state.withLock { $0.open } }

    func start(onLevel: @escaping @Sendable (Float) -> Void) async throws -> AsyncStream<[Float]> {
        state.withLock { $0.starting = true }
        await gate.wait()
        let (stream, continuation) = AsyncStream<[Float]>.makeStream()
        state.withLock {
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

/// Escape, a plugin switched off and a cancel with a new press while the microphone is still opening: nothing is
/// left recording (found in the review of PR #543).
@MainActor
@Suite struct DictationOpeningMicrophoneTests {
    typealias Rig = DictationControllerTests.Rig

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<1000 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }

    @Test func escapeWhileTheMicrophoneOpensLeavesItClosed() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        let input = SlowOpeningInput()
        rig.makeInput = { input }
        let controller = rig.controller()
        controller.menu()
        await waitUntil { input.isStarting }
        controller.cancel()
        #expect(!controller.isBusy)
        // Not given back while the microphone may still open.
        #expect(rig.claim.holder == .dictation)
        // The cancel reaches the microphone while its start is still busy.
        try? await Task.sleep(for: .milliseconds(100))
        input.gate.open()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(!input.isOpen)
        #expect(rig.claim.holder == nil)
        #expect(!rig.hud.milestones.contains("problem:noMicrophone"))
    }

    @Test func switchingThePluginOffWhileTheMicrophoneOpensLeavesItClosed() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        let input = SlowOpeningInput()
        rig.makeInput = { input }
        let controller = rig.controller()
        controller.menu()
        await waitUntil { input.isStarting }
        let done = Mutex(false)
        let shutDown = Task {
            await controller.shutDown()
            done.withLock { $0 = true }
        }
        try? await Task.sleep(for: .milliseconds(50))
        // Switching off is over only when the microphone is closed.
        #expect(!done.withLock { $0 })
        input.gate.open()
        await shutDown.value
        #expect(!input.isOpen)
        #expect(rig.claim.holder == nil)
    }

    /// The first start is still in its checks when the user cancels and presses again.
    @Test func aCancelAndANewPressDuringTheChecksStartOnlyTheNewDictation() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        let inputs = [SlowOpeningInput(), SlowOpeningInput()]
        for input in inputs { input.gate.open() }
        var made = 0
        rig.makeInput = {
            defer { made += 1 }
            return inputs[min(made, 1)]
        }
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
        await waitUntil { inputs[0].isOpen }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(rig.audioStarted == 1)
        controller.cancel()
        await waitUntil { !inputs[0].isOpen }
        #expect(!inputs[1].isStarting)
    }
}
