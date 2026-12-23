import Foundation
import LintelAudio
import LintelKit
import LintelPersistence
import LintelSpeech
import LintelTestSupport
import Synchronization
import Testing

@testable import VoiceNotesPlugin

/// A microphone the test drives. Nothing real is opened.
final class FakeMicrophone: AudioInput {
    private struct State {
        var continuation: AsyncStream<[Float]>.Continuation?
        var startError: (any Error)?
        var starts = 0
        var open = false
    }

    private let state = Mutex(State())

    var starts: Int { state.withLock { $0.starts } }
    var isOpen: Bool { state.withLock { $0.open } }

    func failNextStart(with error: any Error) {
        state.withLock { $0.startError = error }
    }

    func start(onLevel: @escaping @Sendable (Float) -> Void) async throws -> AsyncStream<[Float]> {
        let (stream, continuation) = AsyncStream<[Float]>.makeStream()
        try state.withLock { state in
            state.starts += 1
            if let error = state.startError {
                state.startError = nil
                throw error
            }
            state.open = true
            state.continuation = continuation
        }
        return stream
    }

    func stop() async {
        state.withLock {
            $0.open = false
            $0.continuation?.finish()
        }
    }

    /// `seconds` of a constant value, in chunks of 0.1 s.
    func push(seconds: Double, value: Float = 0.5) {
        for _ in 0..<Int((seconds * 10).rounded()) { deliver([Float](repeating: value, count: 1_600)) }
    }

    func deliver(_ chunk: [Float]) {
        _ = state.withLock { $0.continuation?.yield(chunk) }
    }

    /// The device went away and no other input could be started.
    func lose() {
        state.withLock { $0.continuation?.finish() }
    }
}

/// The real spool writer behind a gate and a failure switch, both used on the sink's own queue.
final class WriterControl: Sendable {
    private struct State {
        var written = 0
        var failAfter: Int?
        var failure: (any Error)?
        var stalled = false
        var waiters: [DispatchSemaphore] = []
        var makeError: (any Error)?
        var closed = 0
    }

    private let state = Mutex(State())

    /// Samples the writer took.
    var written: Int { state.withLock { $0.written } }
    var closed: Int { state.withLock { $0.closed } }

    func stall() { state.withLock { $0.stalled = true } }

    func resume() {
        let waiters = state.withLock { state -> [DispatchSemaphore] in
            state.stalled = false
            defer { state.waiters = [] }
            return state.waiters
        }
        for waiter in waiters { waiter.signal() }
    }

    /// The write that would take the file past `samples` fails.
    func fail(after samples: Int, with error: any Error) {
        state.withLock {
            $0.failAfter = samples
            $0.failure = error
        }
    }

    func failCreation(with error: any Error) {
        state.withLock { $0.makeError = error }
    }

    func make(_ storage: SpoolStorage, _ note: UUID, _ keys: MasterKeys) throws -> any VoiceAudioWriter {
        if let error = state.withLock({ $0.makeError }) { throw error }
        let writer = try SpoolWriter.create(in: storage, meeting: note, track: .mic, keys: keys, minimumFreeBytes: 0)
        return Writer(control: self, writer: writer)
    }

    private struct Writer: VoiceAudioWriter {
        let control: WriterControl
        let writer: SpoolWriter

        func append(_ samples: [Int16]) throws {
            let semaphore = control.state.withLock { state -> DispatchSemaphore? in
                guard state.stalled else { return nil }
                let semaphore = DispatchSemaphore(value: 0)
                state.waiters.append(semaphore)
                return semaphore
            }
            semaphore?.wait()
            let error = control.state.withLock { state -> (any Error)? in
                guard let limit = state.failAfter, state.written + samples.count > limit else { return nil }
                return state.failure
            }
            if let error { throw error }
            try writer.append(samples)
            control.state.withLock { $0.written += samples.count }
        }

        func close() throws {
            try writer.close()
            control.state.withLock { $0.closed += 1 }
        }
    }
}

/// Speech wherever a sample is louder than `threshold`.
final class LoudnessDetector: VoiceActivityDetector {
    private let state = Mutex((processed: 0, speaking: false))
    private let threshold: Float
    private let failure: (any Error)?

    init(threshold: Float = 0.2, failure: (any Error)? = nil) {
        self.threshold = threshold
        self.failure = failure
    }

    func process(_ samples: [Float]) async throws -> [VADEvent] {
        if let failure { throw failure }
        return state.withLock { state in
            var events: [VADEvent] = []
            for (offset, sample) in samples.enumerated() where (abs(sample) > threshold) != state.speaking {
                state.speaking.toggle()
                events.append(
                    VADEvent(kind: state.speaking ? .speechStart : .speechEnd, sampleIndex: state.processed + offset))
            }
            state.processed += samples.count
            return events
        }
    }
}

/// Answers "zdanie N." and records what it was given.
final class FakeSpeechEngine: SpeechEngine {
    struct Failure: Error {}

    private struct State {
        var loaded = false
        var loadFails = false
        var failures = 0
        var lengths: [Int] = []
    }

    private let state = Mutex(State())

    var isLoaded: Bool { state.withLock { $0.loaded } }
    var lengths: [Int] { state.withLock { $0.lengths } }

    func failLoading(_ fails: Bool) { state.withLock { $0.loadFails = fails } }
    func failNext(_ count: Int) { state.withLock { $0.failures = count } }

    func load(modelFolder: URL) async throws {
        try state.withLock { state in
            if state.loadFails { throw Failure() }
            state.loaded = true
        }
    }

    func transcribe(_ samples: [Float]) async throws -> TranscriptSegment {
        try state.withLock { state in
            if state.failures > 0 {
                state.failures -= 1
                throw Failure()
            }
            state.lengths.append(samples.count)
            return TranscriptSegment(text: "Zdanie \(state.lengths.count).")
        }
    }

    func transcribe(_ samples: [Float], options: SpeechRequestOptions) async throws -> TranscriptSegment {
        try await transcribe(samples)
    }

    func unload() async { state.withLock { $0.loaded = false } }
}

final class FakeVoiceAuthorizer: MicrophoneAuthorizer {
    private struct State {
        var access = MicrophoneAccess.granted
        var asked = 0
    }

    private let state = Mutex(State())
    /// The permission prompt answers when it opens.
    let prompt = Latch()

    var asked: Int { state.withLock { $0.asked } }

    func set(_ access: MicrophoneAccess) { state.withLock { $0.access = access } }
    func status() -> MicrophoneAccess { state.withLock { $0.access } }

    func requestAccess() async -> Bool {
        state.withLock { $0.asked += 1 }
        await prompt.wait()
        state.withLock { $0.access = .granted }
        return true
    }
}

/// Every fake of one test.
final class VoiceFakes: Sendable {
    let claim = RecordingClaim()
    let microphone = FakeMicrophone()
    let writer = WriterControl()
    let engine = FakeSpeechEngine()
    let authorizer = FakeVoiceAuthorizer()
    let lease = SpeechEngineLease()
    private struct State {
        var modelInstalled = true
        var freeSpace: Int64 = .max
        var detectorFailure: (any Error)?
    }

    private let state = Mutex(State())

    func installModel(_ installed: Bool) { state.withLock { $0.modelInstalled = installed } }
    func setFreeSpace(_ bytes: Int64) { state.withLock { $0.freeSpace = bytes } }
    func failDetector(_ error: (any Error)?) { state.withLock { $0.detectorFailure = error } }

    func runtime() -> VoiceNotesRuntime {
        VoiceNotesRuntime(
            claim: claim, authorizer: authorizer, makeInput: { [microphone] in microphone },
            freeSpace: { [self] _ in state.withLock { $0.freeSpace } },
            makeWriter: { [writer] in try writer.make($0, $1, $2) },
            speech: { [self] _ in
                guard state.withLock({ $0.modelInstalled }) else { return nil }
                return VoiceSpeech(modelID: "test-model", folder: URL(filePath: "/nonexistent"), engine: engine)
            },
            makeDetector: { [self] _ in LoudnessDetector(failure: state.withLock { $0.detectorFailure }) },
            lease: lease)
    }
}

/// One test's plugin over a temporary folder, a test clock and fakes.
@MainActor
struct VoiceRig {
    let h: VoiceHarness
    let clock = TestClock()
    let fakes = VoiceFakes()
    let plugin: VoiceNotesPlugin

    init(limits: VoiceRecorder.Limits = VoiceRecorder.Limits()) throws {
        let h = try VoiceHarness()
        self.h = h
        plugin = VoiceNotesPlugin(context: voiceContext(h, clock: clock), runtime: fakes.runtime(), limits: limits)
    }

    var recorder: VoiceRecorder { plugin.recorder }

    func status() async -> VoiceRecordingStatus { await recorder.status }

    /// Starts and returns the uuid of the running recording.
    func record() async throws -> UUID {
        await recorder.start()
        let status = await status()
        #expect(status.phase == .recording)
        return try #require(status.note)
    }

    /// Delivers audio and waits until the recorder has it.
    func push(seconds: Double, value: Float = 0.5) async {
        let expected = await recorder.capturedSamples + Int((seconds * 10).rounded()) * 1_600
        fakes.microphone.push(seconds: seconds, value: value)
        let arrived = await pollUntil("the audio to arrive", every: .milliseconds(1)) {
            await recorder.capturedSamples >= expected
        }
        #expect(arrived)
    }

    /// The recording ended and the recorder is free again.
    func ended() async -> VoiceRecordingOutcome? {
        #expect(await pollUntil("the recording to end") { await recorder.status.phase == .idle })
        return await status().outcome
    }

    func note(_ uuid: UUID) async throws -> VoiceNoteRecord? {
        try (await h.storeOf(plugin.library)).note(uuid)
    }

    /// What can be read from the audio file, in seconds.
    func readableMs(_ uuid: UUID) async throws -> Int {
        let opened = try #require(try await plugin.library.existing())
        return await plugin.library.readableDurationMs(of: uuid, keys: opened.keys)
    }
}
