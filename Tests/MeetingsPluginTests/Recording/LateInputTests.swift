import Foundation
import LintelAudio
import LintelSpeech
import LintelTestSupport
import Synchronization
import Testing

@testable import MeetingsPlugin

/// Healthy, but busy with its first chunk until the gate opens (a model that loads, a long silence).
private final class BusyVAD: VoiceActivityDetector {
    let gate = Gate()
    private let scripted: ScriptedVAD
    private let asked = Mutex(false)
    var isAsked: Bool { asked.withLock { $0 } }

    init(_ script: TrackScript) {
        scripted = script.vad
        gate.close()
    }

    func process(_ samples: [Float]) async throws -> [VADEvent] {
        asked.withLock { $0 = true }
        await gate.pass()
        return try await scripted.process(samples)
    }
}

private func disk(_ rig: SessionRig, _ uuid: UUID, _ track: SpoolTrack) -> [Float] {
    let file = rig.spool.file(for: uuid, track: track)
    guard let reader = try? SpoolReader(file: file, meeting: uuid, track: track, keys: rig.keys) else { return [] }
    var all: [Float] = []
    while let chunk = try? reader.nextChunk() { all += chunk }
    return all
}

/// The microphone is missing for `gap` seconds and then says its sentence.
private func late(after gap: Int) -> TrackScript {
    var script = TrackScript()
    script.silence(Double(gap))
    script.say(83, seconds: 3)
    script.silence(2)
    return script
}

private let other: TrackScript = {
    var script = TrackScript()
    script.silence(1)
    script.say(84, seconds: 3)
    script.silence(16)
    return script
}()

/// A session whose microphone failed to start and is brought in `gap` seconds later.
private struct LateMicrophone {
    let rig: SessionRig
    let session: MeetingSession
    let log: SessionEventLog
    let device = ControlledInput(failStart: true)
    let vad: BusyVAD
    let clock = TestClock()
    let uuid = UUID()
    let id: Int64
    let mic: TrackScript
    private let trigger: AsyncStream<Void>.Continuation

    init(
        gap: Int,
        spoolAppend: @escaping @Sendable (SpoolWriter, [Int16]) throws -> Void = { try $0.append($1) }
    ) async throws {
        rig = try SessionRig(texts: [83: "Late words", 84: "Other side"])
        mic = late(after: gap)
        vad = BusyVAD(mic)
        let (changes, trigger) = AsyncStream<Void>.makeStream()
        self.trigger = trigger
        var limits = rig.shortLimits
        limits.startRetryAttempts = 1
        limits.startRetryDelay = .milliseconds(1)
        limits.stallTimeout = .seconds(100_000)
        session = rig.session(
            mic: mic, system: other, limits: limits, uuid: uuid, clock: clock, micAudio: device, keepAudio: true,
            defaultInputChanges: { changes }, micStartsLate: true, spoolAppend: spoolAppend, micVAD: vad)
        log = SessionEventLog(session)
        id = try await session.start()
        rig.system.push(other.samples)
    }

    /// Lets the microphone start `gap` seconds late, by itself or by the user's "Try again", until the detector has
    /// its silence; then the user speaks.
    func joinAndSpeak(gap: Int, byRetry: Bool) async -> Task<Bool, Never>? {
        let log = log
        let clock = clock
        let vad = vad
        #expect(
            await pollUntil("the microphone reported missing") {
                clock.tick(advancing: 0)
                return log.contains { $0 == .trackUnavailable(.mic) }
            })
        clock.tick(advancing: Double(gap))
        device.setFailStart(false)
        var retry: Task<Bool, Never>?
        if byRetry { retry = Task { [session] in await session.retryMicrophone() } } else { trigger.yield() }
        #expect(
            await pollUntil("the detector to be asked") {
                clock.tick(advancing: 0)
                return vad.isAsked
            })
        device.push(Array(mic.samples.dropFirst(gap * rate)))
        return retry
    }

    /// One step of a 16-bit sample is rounding; a hole, a repeat or a swap is far more.
    func isWholeOnDisk() -> Bool {
        let kept = disk(rig, uuid, .mic)
        return kept.count == mic.samples.count && zip(kept, mic.samples).allSatisfy { abs($0 - $1) < 3.0 / 32_768 }
    }
}

/// A microphone that joins a running recording is on disk whatever speech detection is doing.
@Suite(.timeLimit(.minutes(10))) struct LateInputTests {
    /// The gap is several pieces of silence long; the detector is still on the first one when the recording ends.
    @Test(arguments: [true, false])
    func endingWhileItsSilenceIsJudgedKeepsEverything(byRetry: Bool) async throws {
        let meeting = try await LateMicrophone(gap: 65)
        let retry = await meeting.joinAndSpeak(gap: 65, byRetry: byRetry)
        await meeting.session.stopCapture()
        #expect(meeting.isWholeOnDisk(), "what the microphone gave is not on disk, in order")
        meeting.vad.gate.open()
        let outcome = await meeting.session.finish()
        _ = await retry?.value
        #expect(outcome.result == .ready)
        #expect(!meeting.log.contains { $0 == .detectionFailed(.mic) })
        #expect(try meeting.rig.rows(meeting.id).map(\.text) == ["Other side", "Late words"])
    }

    /// Writing a long silence can outlast what quitting waits for. What the next launch then finds is a meeting to
    /// finish, never a finished one: it stays `recording` until the audio is on disk, and recovery resumes by itself
    /// only what is `processing`.
    @Test func theMeetingStaysARecordingWhileItsSilenceIsWritten() async throws {
        let seen = Mutex<[MeetingStatus]>([])
        let onSilence = Mutex<(@Sendable () -> Void)?>(nil)
        let meeting = try await LateMicrophone(gap: 65) { writer, samples in
            if samples.count == 10 * rate { onSilence.withLock { $0 }?() }
            try writer.append(samples)
        }
        let ended = Mutex(false)
        onSilence.withLock {
            $0 = { [store = meeting.rig.store, id = meeting.id, session = meeting.session] in
                // The end is asked for with the first piece; the session takes it before the second.
                if ended.withLock({ done in
                    defer { done = true }
                    return !done
                }) {
                    Task { await session.stopCapture() }
                }
                if let status = try? store.status(of: id) { seen.withLock { $0.append(status) } }
            }
        }
        _ = await meeting.joinAndSpeak(gap: 65, byRetry: false)
        await meeting.session.stopCapture()
        // One look per full piece of 65 s.
        let statuses = seen.withLock { $0 }
        #expect(statuses == Array(repeating: .recording, count: 6))
        meeting.vad.gate.open()
        _ = await meeting.session.finish()
    }

    @Test func aDiskThatFailsInTheMiddleOfTheSilenceLeavesTheMicrophoneRead() async throws {
        let pieces = Mutex(0)
        let meeting = try await LateMicrophone(gap: 65) { writer, samples in
            // Only the silence comes in pieces this long.
            if samples.count == 10 * rate,
                pieces.withLock({
                    $0 += 1
                    return $0
                }) == 2
            {
                throw CocoaError(.fileWriteOutOfSpace)
            }
            try writer.append(samples)
        }
        meeting.vad.gate.open()
        _ = await meeting.joinAndSpeak(gap: 65, byRetry: false)
        _ = await meeting.session.finish()
        #expect(meeting.log.contains { $0 == .spoolFailed(.mic) })
        #expect(try meeting.rig.rows(meeting.id).map(\.text) == ["Other side", "Late words"])
    }

    /// A microphone that is gone for good: its detector, healthy and a chunk behind, still gets its time.
    @Test func aLostMicrophoneStillWaitsForADetectorThatIsBehind() async throws {
        let rig = try SessionRig(texts: [83: "Last words", 84: "Other side"])
        var mic = TrackScript()
        mic.silence(1)
        mic.say(83, seconds: 3)
        mic.silence(2)
        let vad = BusyVAD(mic)
        let device = ControlledInput()
        var limits = rig.shortLimits
        limits.resumeAttempts = 1
        limits.resumeDelay = .milliseconds(1)
        let session = rig.session(mic: mic, system: other, limits: limits, micAudio: device, micVAD: vad)
        let log = SessionEventLog(session)
        let id = try await session.start()
        rig.system.push(other.samples)
        device.push(mic.samples)
        #expect(await pollUntil("the detector to be asked") { vad.isAsked })
        device.setFailStart(true)
        device.end()
        #expect(await pollUntil("the restart to fail") { device.attempts == 2 })
        // Time for a wait that was cancelled to give up.
        try await Task.sleep(for: .milliseconds(200))
        vad.gate.open()
        #expect(await log.wait { $0 == .trackLost(.mic) })
        let outcome = await session.finish()
        #expect(!log.contains { $0 == .detectionFailed(.mic) }, "a healthy detector was given up on")
        #expect(outcome.result == .ready)
        // Both start in the first second: their order says nothing.
        #expect(try rig.rows(id).map(\.text).sorted() == ["Last words", "Other side"])
    }

    @Test func aLostMicrophoneCanBeTriedAgainWhileTheDetectorIsBehind() async throws {
        let rig = try SessionRig(texts: [83: "Last words", 84: "Other side"])
        var mic = TrackScript()
        mic.silence(1)
        mic.say(83, seconds: 3)
        mic.silence(2)
        let vad = BusyVAD(mic)
        let device = ControlledInput()
        var limits = rig.shortLimits
        limits.resumeAttempts = 1
        limits.resumeDelay = .milliseconds(1)
        let uuid = UUID()
        let session = rig.session(
            mic: mic, system: other, limits: limits, uuid: uuid, micAudio: device, keepAudio: true, micVAD: vad)
        let log = SessionEventLog(session)
        let id = try await session.start()
        rig.system.push(other.samples)
        device.push(mic.samples)
        #expect(await pollUntil("the detector to be asked") { vad.isAsked })
        device.setFailStart(true)
        device.end()
        #expect(
            await pollUntil("the microphone to be lost") {
                log.contains { $0 == .trackLost(.mic) }
            })
        device.setFailStart(false)
        #expect(await session.retryMicrophone())
        device.push([Float](repeating: 0, count: rate))
        vad.gate.open()
        let outcome = await session.finish()
        #expect(outcome.result == .ready)
        #expect(!log.contains { $0 == .detectionFailed(.mic) })
        #expect(try rig.rows(id).map(\.text).sorted() == ["Last words", "Other side"])
        #expect(disk(rig, uuid, .mic).count >= mic.samples.count + rate)
    }

    /// The echo check needs what the system side said: a detector that lags there holds the microphone's sentence.
    @Test func theMicrophonesSentenceWaitsForASlowSystemDetector() async throws {
        let words = "We meet on Friday at noon"
        let rig = try SessionRig(texts: [83: words, 84: words])
        var mic = TrackScript()
        mic.silence(1)
        mic.say(83, seconds: 3)
        mic.silence(8)
        var system = TrackScript()
        system.silence(1)
        system.say(84, seconds: 3)
        system.silence(8)
        let vad = BusyVAD(system)
        let session = rig.session(mic: mic, system: system, systemVAD: vad)
        let id = try await session.start()
        rig.system.push(system.samples)
        rig.mic.push(mic.samples)
        #expect(
            await pollUntil("the microphone's sentence") {
                if await session.heldMicSegments == 1 { return true }
                return (try? rig.rows(id).isEmpty) == false
            })
        #expect(try rig.rows(id).isEmpty, "written before the system side was heard")
        vad.gate.open()
        _ = await session.finish()
        #expect(try rig.rows(id).map(\.text) == [words])
    }
}
