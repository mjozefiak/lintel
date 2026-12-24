import Foundation
import LintelAudio
import LintelSpeech
import LintelTestSupport
import Synchronization
import Testing
import os

@testable import MeetingsPlugin

/// An input whose `stop` does not come back until the gate opens.
private final class HungStop: AudioInput {
    let gate = Gate()
    let input = ControlledInput()

    init() { gate.close() }

    func start(onLevel: @escaping @Sendable (Float) -> Void) async throws -> AsyncStream<[Float]> {
        try await input.start(onLevel: onLevel)
    }

    func stop() async {
        await gate.pass()
        await input.stop()
    }
}

private func isComplete(_ rig: SessionRig, _ uuid: UUID, _ track: SpoolTrack) -> Bool {
    let file = rig.spool.file(for: uuid, track: track)
    guard let reader = try? SpoolReader(file: file, meeting: uuid, track: track, keys: rig.keys) else { return false }
    while (try? reader.nextChunk()) != nil {}
    return reader.endState == .complete
}

/// An input that does not open until the gate does.
private final class SlowStart: AudioInput {
    let gate = Gate()
    let input = ControlledInput()
    /// Given as soon as the input is open.
    private let samples: [Float]

    private let asked = Mutex(false)
    var isAsked: Bool { asked.withLock { $0 } }

    init(giving samples: [Float] = []) {
        self.samples = samples
        gate.close()
    }

    func start(onLevel: @escaping @Sendable (Float) -> Void) async throws -> AsyncStream<[Float]> {
        asked.withLock { $0 = true }
        await gate.pass()
        let stream = try await input.start(onLevel: onLevel)
        input.push(samples)
        return stream
    }

    func stop() async { await input.stop() }
}

/// Records once; started again after an interruption, it does not come back until the gate opens.
private final class HungRestart: AudioInput {
    let gate = Gate()
    let input = ControlledInput()
    private let calls = Mutex(0)
    var isRestarting: Bool { calls.withLock { $0 > 1 } }

    init() { gate.close() }

    func start(onLevel: @escaping @Sendable (Float) -> Void) async throws -> AsyncStream<[Float]> {
        let call = calls.withLock { calls in
            calls += 1
            return calls
        }
        if call > 1 { await gate.pass() }
        return try await input.start(onLevel: onLevel)
    }

    func stop() async { await input.stop() }
}

/// Answers as scripted until the chunk that reaches `hangingAt` seconds; that one waits for the gate.
private final class HungVAD: VoiceActivityDetector {
    let gate = Gate()
    private let scripted: ScriptedVAD
    private let hangsAt: Int
    private let state = Mutex((position: 0, asked: false))
    var isAsked: Bool { state.withLock { $0.asked } }

    init(_ script: TrackScript, hangingAt seconds: Double) {
        scripted = script.vad
        hangsAt = Int(seconds * Double(rate))
        gate.close()
    }

    func process(_ samples: [Float]) async throws -> [VADEvent] {
        let hang = state.withLock { state in
            state.position += samples.count
            let hang = state.position > hangsAt
            if hang { state.asked = true }
            return hang
        }
        if hang { await gate.pass() }
        return try await scripted.process(samples)
    }
}

/// Answers one chunk for each permit: slow, as on a busy Mac, but moving.
private final class SteppedVAD: VoiceActivityDetector {
    let asked = CountLatch()
    let permits = CountLatch()
    private let scripted: ScriptedVAD

    init(_ script: TrackScript) { scripted = script.vad }

    func process(_ samples: [Float]) async throws -> [VADEvent] {
        let turn = asked.increment()
        await permits.wait(atLeast: turn, "a permit for the detector")
        return try await scripted.process(samples)
    }
}

/// Loading until `loaded()`: nothing is answered, and the detector says so. Answers can be held after that too.
private final class LoadingVAD: VoiceActivityDetector {
    private let load = Gate()
    private let answers = Gate()
    private let scripted: ScriptedVAD
    private let state = Mutex((loading: true, asked: false, fails: false))
    var isAsked: Bool { state.withLock { $0.asked } }
    var isLoading: Bool { state.withLock { $0.loading } }

    init(_ script: TrackScript) {
        scripted = script.vad
        load.close()
    }

    func loaded() {
        state.withLock { $0.loading = false }
        load.open()
    }

    /// The load ends with an error: the model never gets there, and the detector still says it is loading.
    func failLoading() {
        state.withLock { $0.fails = true }
        load.open()
    }

    func holdAnswers() { answers.close() }
    func answer() { answers.open() }

    func process(_ samples: [Float]) async throws -> [VADEvent] {
        state.withLock { $0.asked = true }
        await load.pass()
        if state.withLock({ $0.fails }) { throw ScriptedVAD.Failure() }
        await answers.pass()
        return try await scripted.process(samples)
    }
}

/// Lets `count` waits on speech detection run out, one after another.
private func runOut(_ count: Int, on clock: LintelTestSupport.TestClock, waiters: Int = 1) async throws {
    for _ in 0..<count {
        try #require(await clock.waitForSleepers(waiters))
        clock.advance(by: MeetingSession.detectionLimit)
    }
}

private let spoken: [Int: String] = [11: "First thing said", 12: "Second thing said"]

/// 11 at 1-4 s, 12 at 8-11 s, silence up to 17 s.
private func twoSentences() -> TrackScript {
    var script = TrackScript()
    script.silence(1)
    script.say(11, seconds: 3)
    script.silence(4)
    script.say(12, seconds: 3)
    script.silence(6)
    return script
}

/// One second at a time, so the detector sees the track as it comes.
private func feed(_ input: ControlledInput, _ script: TrackScript) {
    for start in stride(from: 0, to: script.samples.count, by: rate) {
        input.push(Array(script.samples[start..<min(start + rate, script.samples.count)]))
    }
}

private func samplesOnDisk(_ rig: SessionRig, _ uuid: UUID, _ track: SpoolTrack) -> Int {
    let file = rig.spool.file(for: uuid, track: track)
    guard let reader = try? SpoolReader(file: file, meeting: uuid, track: track, keys: rig.keys) else { return 0 }
    var count = 0
    while let chunk = try? reader.nextChunk() { count += chunk.count }
    return count
}

/// Ending a recording waits neither for speech detection nor for a busy database.
@Suite(.timeLimit(.minutes(3))) struct CaptureStopDetectorTests {
    @Test(arguments: [0.0, 9.0])
    func aDetectorThatNeverAnswersDoesNotHoldTheEnd(hangsAt: Double) async throws {
        let rig = try SessionRig(texts: spoken)
        let uuid = UUID()
        let mic = twoSentences()
        let vad = HungVAD(mic, hangingAt: hangsAt)
        let clock = LintelTestSupport.TestClock()
        let session = rig.session(
            mic: mic, system: nil, uuid: uuid, withSystem: false, stopClock: clock, micVAD: vad)
        let id = try await session.start()
        feed(rig.mic, mic)
        #expect(await pollUntil("the detector to be asked") { vad.isAsked })
        let returned = Shared(false)
        let stopping = Task {
            await session.stopCapture()
            returned.update { $0 = true }
        }
        #expect(
            await pollUntil("stopCapture() while the detector hangs") { returned.get() })
        #expect(samplesOnDisk(rig, uuid, .mic) == mic.samples.count, "sound that was given is not in the file")

        // The finish gives the detector its time, then goes on without it.
        let finished = Shared(false)
        let finishing = Task {
            let outcome = await session.finish()
            finished.update { $0 = true }
            return outcome
        }
        #expect(
            await pollUntil("the finish while the detector hangs") {
                clock.advance(by: .seconds(5))
                return finished.get()
            })
        vad.gate.open()
        await stopping.value
        #expect(await finishing.value.result == .incomplete, "audio nobody judged was taken for silence")
        #expect(try rig.store.status(of: id) == .incomplete)
        #expect(try rig.store.audioState(of: id) == .spool)

        // Finished later, the meeting has everything that was said.
        let meeting = try #require(try rig.store.recoverableMeeting(id: id))
        let engine = rig.engine
        let folder = rig.directory.url.appending(path: "model")
        let spans = mic.spans
        let resumer = MeetingResumer(
            store: rig.store, keys: rig.keys, spool: rig.spool, makeVAD: { _ in ScriptedVAD(spans) },
            speech: { _ in ResumeSpeech(engine: engine, modelID: "test-model", folder: folder) }, lease: rig.lease,
            keepWarm: { .seconds(1) }, finalize: { _, _ in }, preRoll: .zero, postRoll: .zero)
        #expect(await resumer.resume(meeting, acceptGap: false) { _ in } == .ready)
        #expect(try rig.rows(id).map(\.text) == ["First thing said", "Second thing said"])
    }

    @Test func aDetectorTwoWaitsGiveUpOnIsReportedOnce() async throws {
        let rig = try SessionRig(texts: spoken)
        let mic = twoSentences()
        let vad = HungVAD(mic, hangingAt: 0)
        let clock = LintelTestSupport.TestClock()
        let device = ControlledInput()
        var limits = rig.shortLimits
        limits.resumeAttempts = 1
        limits.resumeDelay = .milliseconds(1)
        let session = rig.session(
            mic: mic, system: nil, limits: limits, withSystem: false, micAudio: device, stopClock: clock, micVAD: vad)
        let log = SessionEventLog(session)
        _ = try await session.start()
        device.push(mic.samples)
        #expect(await pollUntil("the detector to be asked", guard: .seconds(30)) { vad.isAsked })
        device.setFailStart(true)
        device.end()
        #expect(await pollUntil("the restart to fail", guard: .seconds(30)) { device.attempts == 2 })
        // One wait is the input's that cannot start again, the other the end's.
        let finished = Shared(false)
        let finishing = Task {
            _ = await session.finish()
            finished.update { $0 = true }
        }
        #expect(await pollUntil("both to wait", guard: .seconds(30)) { clock.sleeperCount == 2 })
        #expect(
            await pollUntil("the finish while the detector hangs", guard: .seconds(30)) {
                clock.advance(by: .seconds(5))
                return finished.get()
            })
        vad.gate.open()
        await finishing.value
        #expect(log.all.filter { $0 == .detectionFailed(.mic) }.count == 1)
    }

    @Test func aDetectorThatAnswersLateIsStillHeard() async throws {
        let rig = try SessionRig(texts: spoken)
        let uuid = UUID()
        let mic = twoSentences()
        let vad = HungVAD(mic, hangingAt: 0)
        let session = rig.session(
            mic: mic, system: nil, uuid: uuid, withSystem: false, stopClock: LintelTestSupport.TestClock(),
            micVAD: vad)
        let id = try await session.start()
        feed(rig.mic, mic)
        #expect(await pollUntil("the detector to be asked") { vad.isAsked })
        let finishing = Task { await session.finish() }
        #expect(
            await pollUntil("the audio on disk before the detector answers") {
                isComplete(rig, uuid, .mic)
            })
        vad.gate.open()
        #expect(await finishing.value.result == .ready)
        #expect(try rig.rows(id).map(\.text) == ["First thing said", "Second thing said"])
    }

    /// The limit is on silence, not on the whole of it: a window in which it got through something starts another.
    @Test func aSlowDetectorIsWaitedForAsLongAsItMoves() async throws {
        let rig = try SessionRig(texts: spoken)
        let mic = twoSentences()
        let vad = SteppedVAD(mic)
        let clock = LintelTestSupport.TestClock()
        let session = rig.session(mic: mic, system: nil, withSystem: false, stopClock: clock, micVAD: vad)
        let id = try await session.start()
        feed(rig.mic, mic)
        try #require(await vad.asked.wait(atLeast: 1, "the detector to be asked"))
        let done = CountLatch()
        let finishing = Task {
            let outcome = await session.finish()
            done.increment()
            return outcome
        }
        // The inputs are closed and saved: the only limit left to run is the one on the detector.
        #expect(await spin { (try? rig.store.status(of: id)) == .processing })
        #expect(await clock.waitForSleepers(1))
        vad.permits.increment()
        #expect(await vad.asked.wait(atLeast: 2, "the detector to move on"))
        clock.advance(by: .seconds(5))
        #expect(await clock.waitForSleepers(1), "a detector that was moving was given up on")
        // Through with the rest: every later call has its permit.
        for _ in 0..<mic.samples.count { vad.permits.increment() }
        try #require(await done.wait(atLeast: 1, "the end of the recording"))
        #expect(await finishing.value.result == .ready)
        #expect(try rig.rows(id).map(\.text) == ["First thing said", "Second thing said"])
    }

    @Test func nothingSaidAfterTheEndIsKeptByAnInputThatDoesNotStop() async throws {
        let rig = try SessionRig(texts: spoken)
        let uuid = UUID()
        let stuck = HungStop()
        let mic = twoSentences()
        let clock = LintelTestSupport.TestClock()
        let session = rig.session(
            mic: mic, system: nil, uuid: uuid, withSystem: false, micAudio: stuck, keepAudio: true,
            stopClock: clock)
        let log = SessionEventLog(session)
        _ = try await session.start()
        feed(stuck.input, mic)
        #expect(await log.wait { $0 == .elapsed(seconds: 17) })
        let finishing = Task { await session.finish() }
        #expect(await clock.waitForSleepers(2), "nothing closes the intake before the limit")
        clock.advance(by: .milliseconds(200))
        #expect(
            await pollUntil("the intake to be closed") {
                await session.closedIntakes.contains(.mic)
            })
        stuck.input.push([Float](repeating: 0.3, count: 5 * rate))
        stuck.gate.open()
        _ = await finishing.value
        #expect(samplesOnDisk(rig, uuid, .mic) == mic.samples.count, "sound from after the end was kept")
    }

    @Test func aBusyDatabaseDoesNotHoldTheAudioBack() async throws {
        let rig = try SessionRig(texts: spoken)
        let uuid = UUID()
        let mic = twoSentences()
        let session = rig.session(mic: mic, system: nil, uuid: uuid, withSystem: false, keepAudio: true)
        let id = try await session.start()
        feed(rig.mic, mic)
        let store = rig.store
        #expect(
            await pollUntil("both sentences saved") {
                (try? rig.rows(id).count) == 2
            })
        // A write that takes long (a `VACUUM`, say), on a thread of its own.
        let release = DispatchSemaphore(value: 0)
        let held = Shared(false)
        DispatchQueue.global().async {
            _ = try? store.write { _ in
                held.update { $0 = true }
                release.wait()
            }
        }
        #expect(await pollUntil("the database to be busy") { held.get() })
        let returned = Shared(false)
        let stopping = Task {
            await session.stopCapture()
            returned.update { $0 = true }
        }
        #expect(await pollUntil("stopCapture() while the database is busy") { returned.get() })
        #expect(isComplete(rig, uuid, .mic))
        release.signal()
        await stopping.value
        #expect(await session.finish().result == .ready)
    }
}

/// Switching Meetings off, which quitting does too, goes on when the recording's inputs do not answer.
@Suite(.timeLimit(.minutes(3))) @MainActor struct CaptureStopPluginTests {
    private final class HungCapture: RecordingSession {
        let inner = ScriptedSession()
        let gate = Gate()
        init() { gate.close() }
        var events: AsyncStream<MeetingSessionEvent> { inner.events }
        func start() async throws -> Int64 { try await inner.start() }
        func finish() async -> MeetingSessionOutcome {
            await gate.pass()
            return await inner.finish()
        }
        func stopCapture() async { await gate.pass() }
    }

    @Test func switchingOffDoesNotWaitForeverForACaptureThatDoesNotStop() async throws {
        let harness = try MeetingsHarness()
        let clock = ManualClock()
        let session = HungCapture()
        let plugin = MeetingsPlugin(context: harness.context)
        plugin.adjustControllerDependencies = { dependencies in
            dependencies.authorizer = FakeAuthorizer(.granted)
            dependencies.speechModel = { .ready(modelID: "parakeet-ultra", folder: URL(filePath: "/tmp/lintel-model")) }
            dependencies.makeSession = { _ in session }
            dependencies.clock = clock
            dependencies.captureStopClock = clock
            dependencies.shutdownTimeout = .seconds(5)
        }
        try await plugin.activate()
        let controller = try #require(plugin.controller)
        controller.start()
        #expect(await pollUntil("the recording") { controller.phase == .recording })
        var done = false
        let off = Task { @MainActor in
            await plugin.deactivate()
            done = true
        }
        #expect(
            await pollUntil("switching off with a capture that does not stop") {
                clock.advance(by: .seconds(30))
                return done
            })
        session.gate.open()
        await off.value
    }
}

/// `pollUntil` with a short guard of this file's: the suite runs beside thousands of tests.
private func within(
    isolation: isolated (any Actor)? = #isolation, sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: () -> Bool
) async -> Bool {
    await pollUntil("the condition", sourceLocation: sourceLocation) { condition() }
}

private func talk() -> TrackScript {
    var script = TrackScript()
    script.silence(1)
    script.say(11, seconds: 3)
    script.silence(13)
    return script
}

/// Ending a recording closes every input first and writes the audio out: neither waits for the model.
@Suite(.timeLimit(.minutes(3))) struct CaptureStopTests {
    @Test func theAudioIsOnDiskBeforeAnythingIsTranscribed() async throws {
        let rig = try SessionRig(texts: [11: "Said before the end"])
        let uuid = UUID()
        let mic = talk()
        rig.engine.gate.close()
        let session = rig.session(mic: mic, system: nil, uuid: uuid, withSystem: false)
        _ = try await session.start()
        rig.mic.push(mic.samples)
        let engine = rig.engine
        #expect(await engine.transcribing.wait { engine.entered == 1 })
        let finishing = Task { await session.finish() }
        #expect(await within { isComplete(rig, uuid, .mic) }, "the audio waits for the transcription")
        rig.engine.gate.open()
        _ = await finishing.value
    }

    @Test func aMicrophoneThatIsBeingStartedAgainDoesNotKeepItsAudioOffTheDisk() async throws {
        let rig = try SessionRig(texts: [11: "Said before the end"])
        let uuid = UUID()
        let hung = HungRestart()
        let mic = talk()
        var limits = rig.shortLimits
        limits.resumeAttempts = 1
        limits.resumeDelay = .zero
        let session = rig.session(
            mic: mic, system: nil, limits: limits, uuid: uuid, withSystem: false, micAudio: hung)
        _ = try await session.start()
        // A finished recording removes its audio: the transcription is held so the file is still there to read.
        rig.engine.gate.close()
        hung.input.push(mic.samples)
        // The stream ends by itself, as when the device goes away, and the new start hangs.
        await hung.input.stop()
        #expect(await within { hung.isRestarting })
        let finishing = Task { await session.finish() }
        #expect(await within { isComplete(rig, uuid, .mic) }, "its audio was not written out")
        rig.engine.gate.open()
        hung.gate.open()
        _ = await finishing.value
    }

    @Test(arguments: [AudioChannel.mic, .system])
    func oneInputThatDoesNotAnswerDoesNotKeepTheOtherListening(hung: AudioChannel) async throws {
        let rig = try SessionRig(texts: [11: "Said before the end"])
        let uuid = UUID()
        let stuck = HungStop()
        let mic = talk()
        let clock = LintelTestSupport.TestClock()
        let session = rig.session(
            mic: mic, system: mic, uuid: uuid, micAudio: hung == .mic ? stuck : nil,
            systemAudio: hung == .system ? stuck : nil, stopClock: clock)
        _ = try await session.start()
        let other = hung == .mic ? rig.system : rig.mic
        other.push(mic.samples)
        stuck.input.push(mic.samples)
        let done = Shared(false)
        let finishing = Task {
            let outcome = await session.finish()
            done.update { $0 = true }
            return outcome
        }
        #expect(await within { other.stops > 0 }, "the other input was not closed")
        #expect(
            await within { isComplete(rig, uuid, hung == .mic ? .system : .mic) }, "its audio was not written out")
        #expect(await clock.waitForSleepers(2), "no limit on the input that does not answer")
        clock.advance(by: MeetingSession.stopLimit)
        #expect(await within { done.get() }, "it waits for the input that does not answer")
        stuck.gate.open()
        #expect(await finishing.value.result == .ready)
    }
}

/// What quitting leaves behind.
/// Not on the main actor: the picture tests of the same run hold it for seconds, and the waits here have a limit.
@Suite(.timeLimit(.minutes(3))) struct CaptureStopRecoveryTests {
    @Test func theAudioIsSavedAndTheNextLaunchFindsAMeetingToFinish() async throws {
        let rig = try SessionRig(texts: [11: "Said before the end"])
        let uuid = UUID()
        let mic = talk()
        rig.engine.gate.close()
        let session = rig.session(mic: mic, system: nil, uuid: uuid, withSystem: false)
        let id = try await session.start()
        rig.mic.push(mic.samples)
        let engine = rig.engine
        #expect(await engine.transcribing.wait { engine.entered == 1 })
        let returned = Shared(false)

        let stopping = Task {
            await session.stopCapture()
            returned.update { $0 = true }
        }

        #expect(await within { returned.get() }, "stopCapture() waits for the transcription")
        #expect(rig.mic.stops > 0)
        #expect(isComplete(rig, uuid, .mic))
        let file = rig.spool.file(for: uuid, track: .mic)
        let saved = try Data(contentsOf: file)
        rig.mic.push(mic.samples)
        // The process ends here; this is what the next launch does with what it left.
        let (spool, keys, store) = (rig.spool, rig.keys, rig.store)
        let report = await MainActor.run {
            RecoveryJob(spool: spool, keys: keys, logger: Logger(subsystem: "tests", category: "stop"))
                .recover(store: store, canResume: false)
        }
        #expect(report.incomplete == [id])
        #expect(try Data(contentsOf: file) == saved, "sound taken in after the end")
        rig.engine.gate.open()
        await stopping.value
        _ = await session.finish()
    }

    @Test func endingWhileTheSystemAudioStillOpensSavesWhatTheMicrophoneRecorded() async throws {
        let rig = try SessionRig(texts: [11: "Said before the end", 12: "Said after the end"])
        let uuid = UUID()
        var late = TrackScript()
        late.silence(1)
        late.say(12, seconds: 3)
        late.silence(13)
        let slow = SlowStart(giving: late.samples)
        let mic = talk()
        let session = rig.session(mic: mic, system: late, uuid: uuid, systemAudio: slow)
        let log = SessionEventLog(session)
        let starting = Task { try await session.start() }
        #expect(await within { rig.mic.starts == 1 })
        rig.mic.push(mic.samples)
        let stopped = Shared(false)
        let stopping = Task {
            await session.stopCapture()
            stopped.update { $0 = true }
        }
        #expect(await within { stopped.get() }, "it waited for the input that was still opening")
        #expect(isComplete(rig, uuid, .mic))
        slow.gate.open()
        let id = try await starting.value
        await stopping.value
        let outcome = await session.finish()
        await log.drain()
        // Nothing was lost: the recording was ended.
        #expect(outcome.result != .incomplete)
        #expect(!log.all.contains { if case .trackLost = $0 { true } else { false } })
        #expect(slow.input.stops > 0, "the system audio that opened late stays open")
        #expect(try rig.rows(id).map(\.text) == ["Said before the end"], "recorded after the end")
    }

    @Test func endingWhileTheMicrophoneStillOpensOpensNothingElse() async throws {
        let rig = try SessionRig(texts: [:])
        let slow = SlowStart()
        let session = rig.session(mic: talk(), system: talk(), micAudio: slow)
        let starting = Task { try? await session.start() }
        #expect(await within { slow.isAsked })
        await session.stopCapture()
        slow.gate.open()
        _ = await starting.value
        #expect(rig.system.starts == 0, "an input was opened after the end")
        #expect(slow.input.stops > 0)
    }
}

/// A detector that is still loading its model is not one that stopped answering.
@Suite(.timeLimit(.minutes(3))) struct LoadingDetectorTests {
    /// A recording of two sentences that has ended while its detector still loads.
    private struct Ended {
        let rig: SessionRig
        let uuid = UUID()
        let script = twoSentences()
        let vad: LoadingVAD
        let clock = LintelTestSupport.TestClock()
        let session: MeetingSession
        let id: Int64
        let done = CountLatch()
        let finishing: Task<MeetingSessionOutcome, Never>

        init(holdingAnswers: Bool = false) async throws {
            rig = try SessionRig(texts: spoken)
            vad = LoadingVAD(script)
            if holdingAnswers { vad.holdAnswers() }
            session = rig.session(
                mic: script, system: nil, uuid: uuid, withSystem: false, stopClock: clock, micVAD: vad)
            id = try await session.start()
            feed(rig.mic, script)
            let detector = vad
            try #require(await pollUntil("the detector to be asked") { detector.isAsked })
            let session = session
            let done = done
            finishing = Task {
                let outcome = await session.finish()
                done.increment()
                return outcome
            }
            let store = rig.store
            let id = id
            try #require(await pollUntil("the sound to be saved") { (try? store.status(of: id)) == .processing })
        }

        /// The recording finished without its detector: nothing is lost, and finishing it later gives everything.
        func expectFinishableLater() async throws {
            #expect(await finishing.value.result == .incomplete)
            #expect(try rig.store.audioState(of: id) == .spool)
            #expect(samplesOnDisk(rig, uuid, .mic) == script.samples.count)
            let meeting = try #require(try rig.store.recoverableMeeting(id: id))
            let engine = rig.engine
            let folder = rig.directory.url.appending(path: "model")
            let spans = script.spans
            let resumer = MeetingResumer(
                store: rig.store, keys: rig.keys, spool: rig.spool, makeVAD: { _ in ScriptedVAD(spans) },
                speech: { _ in ResumeSpeech(engine: engine, modelID: "test-model", folder: folder) },
                lease: rig.lease, keepWarm: { .seconds(1) }, finalize: { _, _ in }, preRoll: .zero, postRoll: .zero)
            #expect(await resumer.resume(meeting, acceptGap: false) { _ in } == .ready)
            #expect(try rig.rows(id).map(\.text) == ["First thing said", "Second thing said"])
        }
    }

    @Test func aDetectorThatLoadsLongAfterTheEndHearsEverything() async throws {
        let ended = try await Ended()
        #expect(ended.rig.mic.stops == 1, "the microphone waits for the detector")
        // 35 s, and it is ready in the 37th.
        try await runOut(7, on: ended.clock)
        try #require(await ended.clock.waitForSleepers(1))
        #expect(ended.done.count == 0, "a loading detector was given up on")
        ended.vad.loaded()
        #expect(await ended.finishing.value.result == .ready)
        #expect(try ended.rig.store.status(of: ended.id) == .ready)
        #expect(try ended.rig.rows(ended.id).map(\.text) == ["First thing said", "Second thing said"])
    }

    @Test func aDetectorThatNeverLoadsIsGivenUpOnAtTheLoadingLimit() async throws {
        let ended = try await Ended()
        let steps = Int(MeetingSession.loadingLimit / MeetingSession.detectionLimit)
        try await runOut(steps - 1, on: ended.clock)
        try #require(await ended.clock.waitForSleepers(1))
        #expect(ended.done.count == 0, "given up on before the loading limit")
        ended.clock.advance(by: MeetingSession.detectionLimit)
        try #require(await ended.done.wait(atLeast: 1, "the end at the loading limit"))
        try await ended.expectFinishableLater()
        ended.vad.loaded()
    }

    @Test func aDetectorThatLoadedAndAnswersNothingHasTheShortLimit() async throws {
        let rig = try SessionRig(texts: spoken)
        let script = twoSentences()
        let vad = LoadingVAD(script)
        vad.holdAnswers()
        vad.loaded()
        let clock = LintelTestSupport.TestClock()
        let session = rig.session(mic: script, system: nil, withSystem: false, stopClock: clock, micVAD: vad)
        let id = try await session.start()
        feed(rig.mic, script)
        let done = CountLatch()
        let finishing = Task {
            let outcome = await session.finish()
            done.increment()
            return outcome
        }
        try #require(await pollUntil("the sound to be saved") { (try? rig.store.status(of: id)) == .processing })
        try await runOut(1, on: clock)
        try #require(await done.wait(atLeast: 1, "the end after one short wait"))
        #expect(await finishing.value.result == .incomplete)
        vad.answer()
    }

    /// The load ends inside a wait: the answer still gets a whole wait of its own.
    @Test func aLoadThatEndsInsideAWaitIsFollowedByAWholeWaitForTheAnswer() async throws {
        let ended = try await Ended(holdingAnswers: true)
        try #require(await ended.clock.waitForSleepers(1))
        ended.vad.loaded()
        ended.clock.advance(by: MeetingSession.detectionLimit)
        try #require(await ended.clock.waitForSleepers(1))
        #expect(ended.done.count == 0)
        ended.vad.answer()
        #expect(await ended.finishing.value.result == .ready)
    }

    @Test func aLoadThatFailsIsNotWaitedFor() async throws {
        let ended = try await Ended()
        try await runOut(2, on: ended.clock)
        try #require(await ended.clock.waitForSleepers(1))
        // No time passes from here on.
        ended.vad.failLoading()
        try #require(await ended.done.wait(atLeast: 1, "the end after a failed load"))
        #expect(ended.vad.isLoading)
        try await ended.expectFinishableLater()
    }

    @Test func quittingDuringALoadDoesNotSitThroughIt() async throws {
        let ended = try await Ended()
        try await runOut(2, on: ended.clock)
        try #require(await ended.clock.waitForSleepers(1))
        #expect(ended.done.count == 0)
        // No time passes from here on.
        await ended.session.stopCapture()
        try #require(await ended.done.wait(atLeast: 1, "the end once quitting"))
        try await ended.expectFinishableLater()
        ended.vad.loaded()
    }

    @Test func quittingAtTheStartOfALoadKeepsTheShortWaitAndNoMore() async throws {
        let ended = try await Ended()
        try #require(await ended.clock.waitForSleepers(1))
        await ended.session.stopCapture()
        #expect(ended.done.count == 0, "the first wait is the same as for any detector")
        ended.clock.advance(by: MeetingSession.detectionLimit)
        try #require(await ended.done.wait(atLeast: 1, "the end after the short wait"))
        try await ended.expectFinishableLater()
        ended.vad.loaded()
    }

    /// Slow but moving, in its second wait when the app quits.
    @Test func quittingDoesNotCutADetectorThatHasItsModelAndMoves() async throws {
        let rig = try SessionRig(texts: spoken)
        let script = twoSentences()
        let vad = SteppedVAD(script)
        let clock = LintelTestSupport.TestClock()
        let session = rig.session(mic: script, system: nil, withSystem: false, stopClock: clock, micVAD: vad)
        let id = try await session.start()
        feed(rig.mic, script)
        try #require(await vad.asked.wait(atLeast: 1, "the detector to be asked"))
        let finishing = Task { await session.finish() }
        try #require(await pollUntil("the sound to be saved") { (try? rig.store.status(of: id)) == .processing })
        try #require(await clock.waitForSleepers(1))
        vad.permits.increment()
        try #require(await vad.asked.wait(atLeast: 2, "the detector to move on"))
        clock.advance(by: MeetingSession.detectionLimit)
        try #require(await clock.waitForSleepers(1))
        let cancelled = clock.cancelledSleeps
        await session.stopCapture()
        #expect(clock.cancelledSleeps == cancelled, "the wait was cut, with no time passed")
        for _ in 0..<script.samples.count { vad.permits.increment() }
        #expect(await finishing.value.result == .ready)
        #expect(try rig.rows(id).map(\.text) == ["First thing said", "Second thing said"])
    }

    @Test func twoTracksThatNeverLoadShareOneLimit() async throws {
        let rig = try SessionRig(texts: spoken)
        let script = twoSentences()
        let micVAD = LoadingVAD(script)
        let systemVAD = LoadingVAD(script)
        let clock = LintelTestSupport.TestClock()
        let session = rig.session(
            mic: script, system: script, stopClock: clock, micVAD: micVAD, systemVAD: systemVAD)
        let id = try await session.start()
        feed(rig.mic, script)
        feed(rig.system, script)
        try #require(await pollUntil("both detectors to be asked") { micVAD.isAsked && systemVAD.isAsked })
        let done = CountLatch()
        let finishing = Task {
            let outcome = await session.finish()
            done.increment()
            return outcome
        }
        try #require(await pollUntil("the sound to be saved") { (try? rig.store.status(of: id)) == .processing })
        let steps = Int(MeetingSession.loadingLimit / MeetingSession.detectionLimit)
        try await runOut(steps, on: clock, waiters: 2)
        try #require(await done.wait(atLeast: 1, "one limit for both"))
        #expect(await finishing.value.result == .incomplete)
        micVAD.loaded()
        systemVAD.loaded()
    }

    /// The wait for a lost track's detector runs beside the recording, which goes on and ends as usual.
    @Test func aTrackLostWhileItsDetectorLoadsKeepsItsSpeech() async throws {
        let rig = try SessionRig(texts: spoken)
        let script = twoSentences()
        let vad = LoadingVAD(script)
        let clock = LintelTestSupport.TestClock()
        let session = rig.session(mic: script, system: TrackScript(), stopClock: clock, micVAD: vad)
        let id = try await session.start()
        feed(rig.mic, script)
        try #require(await pollUntil("the detector to be asked") { vad.isAsked })
        rig.mic.end()
        try await runOut(7, on: clock)
        try #require(await clock.waitForSleepers(1))
        vad.loaded()
        #expect(await session.finish().result == .ready)
        #expect(try rig.rows(id).map(\.text) == ["First thing said", "Second thing said"])
    }
}
