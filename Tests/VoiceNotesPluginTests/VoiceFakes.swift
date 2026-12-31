import Foundation
import LintelAudio
import LintelKit
import LintelPersistence
import LintelSpeech
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelAudio
@testable import VoiceNotesPlugin

/// A microphone the test drives. Nothing real is opened.
final class FakeMicrophone: AudioInput {
    private struct State {
        var continuation: AsyncStream<[Float]>.Continuation?
        var startError: (any Error)?
        var starts = 0
        var stops = 0
        var open = false
        var startHangs = false
        var stopHangs = false
    }

    private let state = Mutex(State())
    /// A hung `start()` or `stop()` returns when this opens. Nothing blocks a thread.
    let release = Latch()

    var starts: Int { state.withLock { $0.starts } }
    var stops: Int { state.withLock { $0.stops } }
    var isOpen: Bool { state.withLock { $0.open } }

    func hangStart() { state.withLock { $0.startHangs = true } }
    func hangStop() { state.withLock { $0.stopHangs = true } }

    func failNextStart(with error: any Error) {
        state.withLock { $0.startError = error }
    }

    func start(onLevel: @escaping @Sendable (Float) -> Void) async throws -> AsyncStream<[Float]> {
        let (stream, continuation) = AsyncStream<[Float]>.makeStream()
        if state.withLock({ $0.startHangs }) { await release.wait() }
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
        if state.withLock({ $0.stopHangs }) { await release.wait() }
        state.withLock {
            $0.stops += 1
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
        var deferred = 0
        var syncs = 0
        var heldCreation: Held?
        var diskLog = ""
        var diskRefusesSync = false
    }

    private let state = Mutex(State())

    /// Samples the writer took.
    var written: Int { state.withLock { $0.written } }
    var closed: Int { state.withLock { $0.closed } }
    /// Appends that went out without a sync of their own, and the syncs that were asked for afterwards.
    var deferred: Int { state.withLock { $0.deferred } }
    var syncs: Int { state.withLock { $0.syncs } }
    /// What the file was asked to do, in order: `w` for a write, `s` for a sync that worked.
    var diskLog: String { state.withLock { $0.diskLog } }

    /// From now on the disk refuses to sync.
    func refuseSync() { state.withLock { $0.diskRefusesSync = true } }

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

    /// The next file is made only when released, like on a disk that does not answer.
    func holdCreation() -> Held {
        let held = Held()
        state.withLock { $0.heldCreation = held }
        return held
    }

    func make(_ storage: SpoolStorage, _ note: UUID, _ keys: MasterKeys) throws -> any VoiceAudioWriter {
        let held = state.withLock { state in
            defer { state.heldCreation = nil }
            return state.heldCreation
        }
        held?.block()
        defer { held?.answered.increment() }
        if let error = state.withLock({ $0.makeError }) { throw error }
        let writer = try SpoolWriter.create(
            in: storage, meeting: note, track: .mic, keys: keys, minimumFreeBytes: 0,
            write: { descriptor, bytes, count in
                self.state.withLock { $0.diskLog.append("w") }
                return SpoolWriter.systemWrite(descriptor, bytes, count)
            },
            sync: { self.sync($0) })
        return Writer(control: self, writer: writer)
    }

    private func sync(_ descriptor: Int32) -> Bool {
        if state.withLock({ $0.diskRefusesSync }) {
            errno = EIO
            return false
        }
        guard SpoolWriter.systemSync(descriptor) else { return false }
        state.withLock { $0.diskLog.append("s") }
        return true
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

        func deferSync() {
            control.state.withLock { $0.deferred += 1 }
            writer.deferSync()
        }

        func syncDeferred() throws {
            control.state.withLock { $0.syncs += 1 }
            try writer.syncDeferred()
        }

        func close() throws {
            try writer.close()
            control.state.withLock { $0.closed += 1 }
        }
    }
}

/// A call that is held until `release()`, like one that hears no cancellation (Core ML, the Keychain, a disk).
struct Held: Sendable {
    let entered = CountLatch()
    /// The held call went on and returned.
    let answered = CountLatch()
    private let gate = Latch()
    private let semaphore = DispatchSemaphore(value: 0)

    func release() {
        gate.open()
        semaphore.signal()
    }

    func wait() async {
        entered.increment()
        await Task.detached { [gate] in _ = await gate.wait() }.value
    }

    /// For work that is not async. Only on a thread that no task needs (the file's and the writer's queues).
    func block() {
        entered.increment()
        semaphore.wait()
    }
}

/// Never answers until it is released.
final class HeldDetector: VoiceActivityDetector {
    private let held: Held

    init(_ held: Held) { self.held = held }

    func process(_ samples: [Float]) async throws -> [VADEvent] {
        await held.wait()
        held.answered.increment()
        return []
    }
}

/// Speech wherever a sample is louder than `threshold`.
final class LoudnessDetector: VoiceActivityDetector {
    private let state = Mutex((processed: 0, speaking: false, calls: 0))
    private let threshold: Float
    private let failure: (any Error)?
    /// Calls that succeed before `failure` is thrown: a detector that breaks halfway through a recording.
    private let failAfter: Int

    init(threshold: Float = 0.2, failure: (any Error)? = nil, failAfter: Int = 0) {
        self.threshold = threshold
        self.failure = failure
        self.failAfter = failAfter
    }

    func process(_ samples: [Float]) async throws -> [VADEvent] {
        let call = state.withLock { state in
            state.calls += 1
            return state.calls
        }
        if let failure, call > failAfter { throw failure }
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
        var loads = 0
        var heldLoad: Held?
        var heldTranscription: Held?
    }

    private let state = Mutex(State())

    var isLoaded: Bool { state.withLock { $0.loaded } }
    var lengths: [Int] { state.withLock { $0.lengths } }
    /// How often a load of the model was started.
    var loads: Int { state.withLock { $0.loads } }

    func failLoading(_ fails: Bool) { state.withLock { $0.loadFails = fails } }
    func failNext(_ count: Int) { state.withLock { $0.failures = count } }

    /// The next load, or the next recognition, waits until it is released.
    func holdLoad() -> Held {
        let held = Held()
        state.withLock { $0.heldLoad = held }
        return held
    }

    func holdTranscription() -> Held {
        let held = Held()
        state.withLock { $0.heldTranscription = held }
        return held
    }

    func load(modelFolder: URL) async throws {
        let held = state.withLock { state in
            state.loads += 1
            defer { state.heldLoad = nil }
            return state.heldLoad
        }
        if let held {
            await held.wait()
            held.answered.increment()
        }
        try state.withLock { state in
            if state.loadFails { throw Failure() }
            state.loaded = true
        }
    }

    func transcribe(_ samples: [Float]) async throws -> TranscriptSegment {
        let (number, held) = try state.withLock { state -> (Int, Held?) in
            if state.failures > 0 {
                state.failures -= 1
                throw Failure()
            }
            state.lengths.append(samples.count)
            defer { state.heldTranscription = nil }
            return (state.lengths.count, state.heldTranscription)
        }
        if let held {
            await held.wait()
            held.answered.increment()
        }
        return TranscriptSegment(text: "Zdanie \(number).")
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
/// The pill's window: what it was asked to show, and a bell for every change.
@MainActor
final class FakePill: VoicePillPresenter {
    var onAction: (String) -> Void = { _ in }
    private(set) var shown: VoicePillState?
    private(set) var states: [VoicePillState] = []
    private(set) var announcements: [String] = []
    let changed = ChangeBell()

    func show(_ state: VoicePillState, announcement: String?) {
        shown = state
        states.append(state)
        if let announcement { announcements.append(announcement) }
        changed.ring()
    }

    func hide() {
        shown = nil
        changed.ring()
    }

    /// Waits until what is on the screen is as `condition` says.
    @discardableResult
    func wait(
        _ what: String, sourceLocation: SourceLocation = #_sourceLocation,
        _ condition: (VoicePillState?) -> Bool
    ) async -> Bool {
        await changed.wait(what, sourceLocation: sourceLocation) { condition(shown) }
    }
}

final class VoiceFakes: Sendable {
    let claim = RecordingClaim()
    let pillClock = TestClock()
    let microphone = FakeMicrophone()
    let writer = WriterControl()
    let engine = FakeSpeechEngine()
    let authorizer = FakeVoiceAuthorizer()
    let lease = SpeechEngineLease()
    private struct State {
        var modelInstalled = true
        var freeSpace: Int64 = .max
        var detectorFailure: (any Error)?
        var detectorFailsAfter = 0
        var detectorThreshold: Float = 0.2
        var devices: [[String?]] = []
        var speechGate: Latch?
        var speechAsked = 0
        var detectorsMade = 0
        var heldModel: Held?
        var heldDetector: Held?
        var heldDisk: Held?
        var heldDatabase: (held: Held, pastTheCheck: Bool)?
        var heldSave: Held?
    }

    private let state = Mutex(State())

    func installModel(_ installed: Bool) { state.withLock { $0.modelInstalled = installed } }
    func setFreeSpace(_ bytes: Int64) { state.withLock { $0.freeSpace = bytes } }
    func failDetector(_ error: (any Error)?, after calls: Int = 0) {
        state.withLock {
            $0.detectorFailure = error
            $0.detectorFailsAfter = calls
        }
    }
    func setDetectorThreshold(_ threshold: Float) { state.withLock { $0.detectorThreshold = threshold } }
    /// From now on whoever asks for the speech model waits until the latch opens.
    func holdSpeech() -> Latch {
        let gate = Latch()
        state.withLock { $0.speechGate = gate }
        return gate
    }
    /// A step of a start.
    enum Step: CaseIterable, Sendable {
        case model, freeSpace, database, databasePastTheCheck, file
    }

    /// The next time a start takes this step, it waits until released. `database` answers to the task that asked,
    /// so the library sees whether it still waits; `databasePastTheCheck` answers as if it had looked already.
    func hold(_ step: Step) -> Held {
        if step == .model { return holdModel() }
        if step == .file { return writer.holdCreation() }
        let held = Held()
        state.withLock { state in
            if step == .freeSpace {
                state.heldDisk = held
            } else {
                state.heldDatabase = (held, step == .databasePastTheCheck)
            }
        }
        return held
    }

    /// The next recording's end is in the database, and the database does not say so.
    func holdSave() -> Held {
        let held = Held()
        state.withLock { $0.heldSave = held }
        return held
    }

    var detectorsMade: Int { state.withLock { $0.detectorsMade } }

    /// How often the speech model was asked for.
    var speechAsked: Int { state.withLock { $0.speechAsked } }

    /// The next look for a speech model waits until it is released.
    func holdModel() -> Held {
        let held = Held()
        state.withLock { $0.heldModel = held }
        return held
    }

    /// The next speech detector does not answer until it is released.
    func holdDetector() -> Held {
        let held = Held()
        state.withLock { $0.heldDetector = held }
        return held
    }

    /// The `(uid, name)` the recorder asked a microphone for, one for each start.
    var devices: [[String?]] { state.withLock { $0.devices } }

    func runtime() -> VoiceNotesRuntime {
        var runtime = VoiceNotesRuntime(
            claim: claim, authorizer: authorizer,
            makeInput: { [self] uid, name in
                state.withLock { $0.devices.append([uid, name]) }
                return microphone
            },
            freeSpace: { [self] _ in
                let held = state.withLock { state in
                    defer { state.heldDisk = nil }
                    return state.heldDisk
                }
                held?.block()
                defer { held?.answered.increment() }
                return state.withLock { $0.freeSpace }
            },
            makeWriter: { [writer] in try writer.make($0, $1, $2) },
            speech: { [self] _ in
                let held = state.withLock { state in
                    state.speechAsked += 1
                    defer { state.heldModel = nil }
                    return state.heldModel
                }
                if let held {
                    await held.wait()
                    held.answered.increment()
                }
                await state.withLock({ $0.speechGate })?.wait()
                guard state.withLock({ $0.modelInstalled }) else { return nil }
                return VoiceSpeech(modelID: "test-model", folder: URL(filePath: "/nonexistent"), engine: engine)
            },
            makeDetector: { [self] _ -> any VoiceActivityDetector in
                state.withLock {
                    $0.detectorsMade += 1
                    if let held = $0.heldDetector {
                        $0.heldDetector = nil
                        return HeldDetector(held)
                    }
                    return LoudnessDetector(
                        threshold: $0.detectorThreshold, failure: $0.detectorFailure, failAfter: $0.detectorFailsAfter)
                }
            },
            lease: lease)
        runtime.beginRecording = { [self] library in
            let hold = state.withLock { state in
                defer { state.heldDatabase = nil }
                return state.heldDatabase
            }
            guard let hold else { return try await library.beginRecording(autoArrange: false) }
            await hold.held.wait()
            defer { hold.held.answered.increment() }
            guard hold.pastTheCheck else { return try await library.beginRecording(autoArrange: false) }
            return try await Task.detached { try await library.beginRecording(autoArrange: false) }.value
        }
        runtime.pillClock = pillClock
        runtime.doubleClickInterval = { .milliseconds(500) }
        runtime.recordingStored = { [self] in
            let held = state.withLock { state in
                defer { state.heldSave = nil }
                return state.heldSave
            }
            await held?.wait()
        }
        return runtime
    }
}

/// One test's plugin over a temporary folder, a test clock and fakes.
@MainActor
struct VoiceRig {
    let h: VoiceHarness
    let clock = TestClock()
    let fakes = VoiceFakes()
    let shell = FakeShell()
    let pill = FakePill()
    let plugin: VoiceNotesPlugin

    init(
        limits: VoiceRecorder.Limits = VoiceRecorder.Limits(), settings: [String: String] = [:],
        makeInput: (@Sendable (String?, String?) -> any AudioInput)? = nil,
        transcriberLimits: VoiceTranscriber.Limits = VoiceTranscriber.Limits()
    ) throws {
        let h = try VoiceHarness()
        self.h = h
        var runtime = fakes.runtime()
        if let makeInput { runtime.makeInput = makeInput }
        let pill = self.pill
        runtime.makePill = { pill }
        plugin = VoiceNotesPlugin(
            context: voiceContext(h, clock: clock, settings: settings, shell: shell), runtime: runtime, limits: limits,
            transcriberLimits: transcriberLimits)
    }

    var recorder: VoiceRecorder { plugin.recorder }

    /// From now on a note cannot be removed; with `andMark`, that it was discarded cannot be written either.
    func failRemoval(andMark: Bool) async {
        do {
            try (await h.storeOf(plugin.library)).write { db in
                try db.execute(
                    sql: "CREATE TRIGGER no_removal BEFORE INSERT ON voice_removed BEGIN SELECT RAISE(ABORT, 'f'); END")
                guard andMark else { return }
                try db.execute(
                    sql: """
                        CREATE TRIGGER no_mark BEFORE UPDATE OF state ON voice_note WHEN NEW.state = 'discarded'
                        BEGIN SELECT RAISE(ABORT, 'f'); END
                        """)
            }
        } catch {
            Issue.record("the triggers could not be installed")
        }
    }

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
