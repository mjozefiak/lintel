import Foundation
import Synchronization
import Testing

@testable import DictationPlugin
@testable import LintelSpeech

private let second = AudioFormat.sampleRate

/// A detector that fails from the chunk holding `failsAt` on, or only on that chunk.
private final class FailingVAD: VoiceActivityDetector, @unchecked Sendable {
    struct Failure: Error {}

    private let base: RangeVAD
    private let failsAt: Int
    private let once: Bool
    private let state = Mutex((position: 0, failed: false))

    init(_ ranges: [Range<Int>], failsAt: Int, once: Bool = false) {
        base = RangeVAD(ranges)
        self.failsAt = failsAt
        self.once = once
    }

    func process(_ samples: [Float]) async throws -> [VADEvent] {
        let fails = state.withLock { state in
            state.position += samples.count
            let fails = state.position > failsAt && !(once && state.failed)
            if fails { state.failed = true }
            return fails
        }
        let events = try await base.process(samples)
        if fails { throw Failure() }
        return events
    }
}

/// Dictated audio is not kept, so a failed detector must not read as "nothing was said".
@Suite struct DictationDetectionFailureTests {
    private func session(vad: FailingVAD, engine: FakeEngine) -> DictationSession {
        DictationSession(
            audio: ScriptedAudioInput(seconds: 6), vad: vad, engine: engine,
            modelFolder: URL(filePath: "/tmp/none"), maximumDuration: .seconds(1200), warningBefore: .seconds(120),
            onEvent: { _ in })
    }

    @Test func noTextAfterAFailureIsAModelErrorNotSilence() async throws {
        let session = session(vad: FailingVAD([second..<(2 * second)], failsAt: 0), engine: FakeEngine())
        try await session.start()
        await #expect(throws: DictationSession.Failure.engine) { try await session.finish() }
    }

    @Test func textHeardAroundAFailureIsStillGiven() async throws {
        let vad = FailingVAD([second..<(2 * second)], failsAt: 4 * second, once: true)
        let session = session(vad: vad, engine: FakeEngine())
        try await session.start()
        #expect(try await session.finish().text == "segment 1")
    }

    @Test func speechOpenAtTheFailureRunsToTheEnd() async throws {
        let engine = FakeEngine()
        let session = session(vad: FailingVAD([(2 * second)..<(99 * second)], failsAt: 3 * second), engine: engine)
        try await session.start()
        #expect(try await session.finish().text == "segment 2")
        #expect(engine.state.withLock { $0.lengths } == [4 * second])
    }
}
