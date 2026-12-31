import Foundation
import LintelProviders
import LintelTestSupport
import Synchronization
import Testing

@testable import DictationPlugin
@testable import LintelProviders
@testable import LintelSpeech

/// A dictation that is dropped starts nothing with its text from that moment: no request to the user's server, no
/// provider process, no generation on this Mac. Starts are counted; no real model, server or provider is used.
@MainActor
@Suite(.timeLimit(.minutes(5))) struct DroppedDictationTests {
    enum Source: String, CaseIterable, Sendable {
        case provider, server, builtIn
    }

    enum Drop: String, CaseIterable, Sendable {
        case escape, quit, switchOff
    }

    /// The real formatter of a source over fakes, counting what was started with text.
    private struct Counted: Sendable {
        let formatter: Watched
        let starts: @Sendable () async -> Int
    }

    /// Tells when a chunk's formatting has begun and ended, and keeps the question it was given.
    private struct Watched: TextFormatter {
        let base: any TextFormatter
        let begun = CountLatch()
        let ended = CountLatch()
        let question = Shared<(@Sendable () -> Bool)?>(nil)

        func format(chunk: String, previousContext: String?, mayStart: @escaping @Sendable () -> Bool) async throws
            -> FormatResult
        {
            question.value = mayStart
            begun.increment()
            defer { ended.increment() }
            return try await base.format(chunk: chunk, previousContext: previousContext, mayStart: mayStart)
        }
    }

    private static let selection = DictationSettings.ProviderSelection(provider: .claudeCode, model: "sonnet")
    private static let target = LocalLLMFormatter.Target(baseURL: URL(string: "http://127.0.0.1:11434")!, model: "m")
    private static let second = AudioFormat.sampleRate

    private static func provider(
        _ process: FakeProviderProcess = FakeProviderProcess(answer: "Tekst."), gate: ProviderGate = ProviderGate()
    ) -> Counted {
        let selection = selection
        let formatter = ProviderFormatter(
            runner: FakeProviderProcess.runner(process, gate: gate), selection: selection,
            currentSelection: { selection })
        return Counted(formatter: Watched(base: formatter), starts: { process.contentRuns })
    }

    private static func server(_ transport: any HTTPTransport, starts: @escaping @Sendable () -> Int) -> Counted {
        let target = target
        let formatter = LocalLLMFormatter(transport: transport, target: { target })
        return Counted(formatter: Watched(base: formatter), starts: { starts() })
    }

    private static func builtIn(_ runtime: HeldRuntime) -> Counted {
        let warm = KeepWarmRuntime(
            runtime: runtime, modelURL: { URL(filePath: "/models/test.gguf") }, keepWarm: { .seconds(60) })
        return Counted(formatter: Watched(base: BuiltInFormatter(runtime: warm)), starts: { await runtime.generations })
    }

    private static func counted(_ source: Source) -> Counted {
        switch source {
        case .provider: return provider()
        case .server:
            let transport = ScriptedTransport(.content("Tekst."))
            return server(transport, starts: { transport.requests.count })
        case .builtIn: return builtIn(HeldRuntime())
        }
    }

    /// A source whose start never answers: it ends only by being cancelled.
    private static func hanging(_ source: Source, _ inFlight: InFlight) -> Counted {
        switch source {
        case .provider:
            return provider(
                FakeProviderProcess { _, _ in
                    try await inFlight.hang()
                    return FakeProviderProcess.output(answer: "Tekst.")
                })
        case .server:
            let transport = HangingTransport(inFlight)
            return server(transport, starts: { transport.requests })
        case .builtIn: return builtIn(HeldRuntime(hanging: inFlight))
        }
    }

    private static func session(
        _ counted: Counted, engine: FakeEngine, beforeFlush: @escaping @Sendable () async -> Void = {}
    ) -> DictationSession {
        DictationSession(
            audio: ScriptedAudioInput(seconds: 8),
            vad: RangeVAD([second..<(2 * second), (5 * second)..<(6 * second)]), engine: engine,
            formatter: counted.formatter, beforeFlush: beforeFlush, modelFolder: URL(filePath: "/tmp/none"))
    }

    /// Hears no speech and waits once `samples` have come in, until it is let go.
    private actor HeldVAD: VoiceActivityDetector {
        let samples: Int
        let reached = LintelTestSupport.Latch()
        let hold = Gate()
        private var heard = 0

        init(at samples: Int) { self.samples = samples }

        func process(_ chunk: [Float]) async throws -> [VADEvent] {
            heard += chunk.count
            if heard >= samples {
                reached.open()
                await hold.wait()
            }
            return []
        }
    }

    // MARK: The session's own drop, before anything else has run

    /// The countdown before the recording limit is spoken by VoiceOver, so a dropped dictation counts no further.
    @Test func theCountdownStopsWithTheDrop() async throws {
        let events = EventLog()
        let vad = HeldVAD(at: 6 * Self.second)
        let session = DictationSession(
            audio: ScriptedAudioInput(seconds: 12), vad: vad, engine: FakeEngine(),
            modelFolder: URL(filePath: "/tmp/none"), maximumDuration: .seconds(10), warningBefore: .seconds(4),
            onEvent: { events.append($0) })
        try await session.start()
        await vad.reached.wait()
        // Finishing waits for all the audio, so every chunk after the drop has been handled when it ends.
        let finishing = Task { try await session.finish() }
        while await !session.finishing { await Task.yield() }

        session.abandon()
        vad.hold.open()

        await #expect(throws: DictationSession.Failure.cancelled) { try await finishing.value }
        let told = events.all.compactMap { if case .limitApproaching(let left) = $0 { left } else { nil } }
        #expect(told == [4])
        #expect(!events.all.contains(.limitReached))
    }

    @Test(arguments: Source.allCases)
    func aDropWhileTheTextIsPutTogetherStartsNothing(_ source: Source) async throws {
        let counted = Self.counted(source)
        let reached = LintelTestSupport.Latch()
        let hold = Gate()
        let session = Self.session(counted, engine: FakeEngine()) {
            reached.open()
            await hold.wait()
        }
        try await session.start()
        let finishing = Task { try await session.finish() }
        await reached.wait()

        session.abandon()
        hold.open()

        await #expect(throws: DictationSession.Failure.cancelled) { try await finishing.value }
        #expect(await counted.starts() == 0)
        #expect(counted.formatter.begun.count == 0)
    }

    @Test(arguments: Source.allCases)
    func aSegmentTranscribedAfterTheDropIsNotSent(_ source: Source) async throws {
        let counted = Self.counted(source)
        let engine = FakeEngine()
        engine.longText = true
        engine.holdsFrom = 2
        let hold = Gate()
        engine.holdGate = hold
        let session = Self.session(counted, engine: engine)
        try await session.start()
        await counted.formatter.ended.wait(atLeast: 1, "the first chunk")
        await engine.entered.wait(atLeast: 2, "the second segment to reach the engine")

        session.abandon()
        hold.open()
        await engine.done.wait(atLeast: 2, "the second segment")
        for _ in 0..<1_000 {
            _ = await session.finishing
            await Task.yield()
        }

        #expect(counted.formatter.begun.count == 1)
        #expect(await counted.starts() == 1)
        await session.cancel()
    }

    @Test func aChunkWaitingForTheProviderStartsNothing() async throws {
        let gate = ProviderGate()
        let counted = Self.provider(gate: gate)
        let engine = FakeEngine()
        engine.longText = true
        let busy = LintelTestSupport.Latch()
        let free = Gate()
        let other = Task {
            try await gate.withSlot(.claudeCode, lane: .interactive) {
                busy.open()
                await free.wait()
            }
        }
        await busy.wait()
        let session = Self.session(counted, engine: engine)
        try await session.start()
        await counted.formatter.begun.wait(atLeast: 1, "a chunk to ask")

        session.abandon()
        free.open()
        try await other.value
        await counted.formatter.ended.wait(atLeast: 1, "the chunk to end")

        #expect(await counted.starts() == 0)
        await session.cancel()
    }

    @Test func theServerIsNotAskedAgainAfterTheDrop() async throws {
        let transport = UnreachableTransport()
        let counted = Self.server(transport, starts: { transport.requests })
        let engine = FakeEngine()
        engine.longText = true
        // One segment only, so one chunk: every request counted is that chunk's.
        engine.holdsFrom = 2
        let held = Gate()
        engine.holdGate = held
        let session = Self.session(counted, engine: engine)
        try await session.start()
        await transport.reached.wait()

        session.abandon()
        transport.hold.open()
        await counted.formatter.ended.wait(atLeast: 1, "the chunk to end")

        #expect(transport.requests == 1)
        await session.cancel()
        held.open()
    }

    @Test func aModelStillLoadingGeneratesNothingAfterTheDrop() async throws {
        let runtime = HeldRuntime(holdsLoad: true)
        let counted = Self.builtIn(runtime)
        let engine = FakeEngine()
        engine.longText = true
        let session = Self.session(counted, engine: engine)
        try await session.start()
        await counted.formatter.begun.wait(atLeast: 1, "a chunk to ask")
        await runtime.loading.wait()

        session.abandon()
        runtime.load.open()
        await counted.formatter.ended.wait(atLeast: 1, "the chunk to end")

        #expect(await counted.starts() == 0)
        await session.cancel()
    }

    /// Wherever the drop falls, at most the request that was already past its question still arrives.
    @Test(arguments: Source.allCases)
    func aDropAtAnyMomentStartsNothingMore(_ source: Source) async throws {
        for turns in stride(from: 0, to: 120, by: 3) {
            let counted = Self.counted(source)
            let engine = FakeEngine()
            engine.longText = true
            let session = Self.session(counted, engine: engine)
            try await session.start()
            let finishing = Task { try await session.finish() }
            for _ in 0..<turns { await Task.yield() }

            session.abandon()
            let before = await counted.starts()
            _ = try? await finishing.value
            await counted.formatter.ended.wait(atLeast: counted.formatter.begun.count, "every chunk to end")

            #expect(await counted.starts() <= before + 1, "dropped after \(turns) turns")
        }
    }

    /// A segment that waits, for the model or for the segment before it, is not handed to the engine after the drop.
    @Test(arguments: [false, true])
    func aWaitingSegmentIsNotTranscribedAfterTheDrop(_ waitsForTheModel: Bool) async throws {
        let engine = FakeEngine()
        let hold = Gate()
        if waitsForTheModel {
            engine.loadGate = hold
        } else {
            engine.holdsFrom = 1
            engine.holdGate = hold
        }
        let audio = StopSignalInput(seconds: 8)
        let vad = HeardVAD(
            [Self.second..<(2 * Self.second), (5 * Self.second)..<(6 * Self.second)], all: 8 * Self.second)
        let session = DictationSession(
            audio: audio, vad: vad, engine: engine, modelFolder: URL(filePath: "/tmp/none"))
        try await session.start()
        // Both segments are closed once all the audio has been heard.
        await vad.heardAll.wait("the audio to be heard")
        if !waitsForTheModel { await engine.entered.wait(atLeast: 1, "the first segment to reach the engine") }
        let finishing = Task { try await session.finish() }
        // `finish()` stops the audio once it is past its first question about the drop.
        await audio.stopped.wait("finish() to stop the audio")

        session.abandon()
        hold.open()

        // `finish()` waits for every segment, so what was going to be transcribed has been.
        await #expect(throws: DictationSession.Failure.cancelled) { try await finishing.value }
        #expect(engine.state.withLock { $0.calls } == (waitsForTheModel ? 0 : 1))
    }

    @Test func theModelIsNotTakenForAChunkThatMayNotStart() async {
        let runtime = HeldRuntime()
        let counted = Self.builtIn(runtime)

        await #expect(throws: CancellationError.self) {
            try await counted.formatter.format(
                chunk: "jutro dzwonię do klienta", previousContext: nil, mayStart: { false })
        }

        #expect(await runtime.isLoaded == false)
    }

    // MARK: Through the controller

    private func rig(_ counted: Counted) throws -> DictationControllerTests.Rig {
        let rig = try DictationControllerTests.Rig()
        rig.formatter = counted.formatter
        rig.ranges = [Self.second..<(2 * Self.second), (3 * Self.second)..<(4 * Self.second)]
        rig.mode = .clean
        return rig
    }

    private func record(_ rig: DictationControllerTests.Rig, _ controller: DictationController) async {
        // This recording's own pill, not the one of a dictation before it.
        let shown = LintelTestSupport.Latch()
        rig.hud.onShow = { if case .recording = $0 { shown.open() } }
        controller.keyEvent(.down)
        rig.now += .milliseconds(100)
        controller.keyEvent(.up)
        await shown.wait("the recording to start")
        rig.hud.onShow = nil
    }

    private func drop(_ how: Drop, _ controller: DictationController) async {
        switch how {
        case .escape: controller.cancel()
        case .quit: await controller.stopCapture()
        case .switchOff: await controller.shutDown()
        }
    }

    /// Escape does nothing while the text is produced, so only quitting and switching off arrive here.
    @Test(arguments: Source.allCases, [Drop.quit, .switchOff])
    func quittingWhileTheTextIsPutTogetherStartsNothing(_ source: Source, _ how: Drop) async throws {
        let counted = Self.counted(source)
        let rig = try rig(counted)
        defer { rig.tearDown() }
        let reached = LintelTestSupport.Latch()
        let hold = Gate()
        rig.beforeFlush = {
            reached.open()
            await hold.wait()
        }
        let controller = rig.controller()
        await record(rig, controller)
        controller.keyEvent(.down)
        controller.keyEvent(.up)
        await reached.wait()
        let finishing = controller.finishTask

        await drop(how, controller)
        hold.open()
        await finishing?.value

        #expect(await counted.starts() == 0)
        #expect(counted.formatter.begun.count == 0)
    }

    /// The answer is `false` when Escape returns: nothing of `cancel()` has had its turn yet.
    @Test func escapeHoldsAtOnce() async throws {
        let counted = Self.counted(.server)
        let rig = try rig(counted)
        defer { rig.tearDown() }
        rig.engine.longText = true
        let controller = rig.controller()
        await record(rig, controller)
        await counted.formatter.begun.wait(atLeast: 1, "a chunk to ask")
        let mayStart = try #require(counted.formatter.question.value)
        #expect(mayStart())

        controller.cancel()

        #expect(!mayStart())
    }

    @Test(arguments: Drop.allCases)
    func aDroppedRecordingStartsNothingFromTheQueue(_ how: Drop) async throws {
        let gate = ProviderGate()
        let counted = Self.provider(gate: gate)
        let rig = try rig(counted)
        defer { rig.tearDown() }
        rig.engine.longText = true
        let busy = LintelTestSupport.Latch()
        let free = Gate()
        let other = Task {
            try await gate.withSlot(.claudeCode, lane: .interactive) {
                busy.open()
                await free.wait()
            }
        }
        await busy.wait()
        let controller = rig.controller()
        await record(rig, controller)
        await counted.formatter.begun.wait(atLeast: 1, "a chunk to ask")

        await drop(how, controller)
        free.open()
        try await other.value
        await counted.formatter.ended.wait(atLeast: 1, "the chunk to end")

        #expect(await counted.starts() == 0)
    }

    /// A start that was allowed before the drop is stopped by it: the provider's process run and the server's
    /// request are cancelled, the generation on this Mac is interrupted.
    @Test(arguments: Source.allCases, Drop.allCases)
    func aStartAllowedBeforeTheDropIsStopped(_ source: Source, _ how: Drop) async throws {
        let inFlight = InFlight()
        let counted = Self.hanging(source, inFlight)
        let rig = try rig(counted)
        defer { rig.tearDown() }
        rig.engine.longText = true
        rig.engine.holdsFrom = 2
        let hold = Gate()
        rig.engine.holdGate = hold
        let controller = rig.controller()
        await record(rig, controller)
        await inFlight.started.wait("the first chunk to be started")

        // Switching off also waits for the engine, which the held segment may still be using.
        let dropping = Task { await drop(how, controller) }
        await inFlight.stopped.wait("the start to be stopped")
        hold.open()
        await dropping.value

        #expect(await counted.starts() == 1)
    }

    @Test(arguments: Source.allCases)
    func theNextDictationIsTidiedAfterACancelledOne(_ source: Source) async throws {
        let counted = Self.counted(source)
        let rig = try rig(counted)
        defer { rig.tearDown() }
        let controller = rig.controller()
        await record(rig, controller)
        controller.cancel()
        #expect(await counted.starts() == 0)

        await record(rig, controller)
        controller.keyEvent(.down)
        controller.keyEvent(.up)
        await controller.finishTask?.value

        #expect(await counted.starts() == 1)
    }
}

/// The server cannot be reached; the first request is held until the test lets it fail.
private final class UnreachableTransport: HTTPTransport, Sendable {
    let reached = LintelTestSupport.Latch()
    let hold = Gate()
    private let count = Mutex(0)

    var requests: Int { count.withLock { $0 } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let call = count.withLock {
            $0 += 1
            return $0
        }
        if call == 1 {
            reached.open()
            await hold.wait()
        }
        throw URLError(.cannotConnectToHost)
    }
}

/// A start that is still out: it ends only by being cancelled.
private struct InFlight: Sendable {
    let started = LintelTestSupport.Latch()
    let stopped = LintelTestSupport.Latch()

    func hang() async throws {
        started.open()
        do {
            try await Task.sleep(for: .seconds(3600))
        } catch {
            stopped.open()
            throw error
        }
    }
}

private final class HangingTransport: HTTPTransport, Sendable {
    private let inFlight: InFlight
    private let count = Mutex(0)

    init(_ inFlight: InFlight) { self.inFlight = inFlight }

    var requests: Int { count.withLock { $0 } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        count.withLock { $0 += 1 }
        try await inFlight.hang()
        throw URLError(.cannotConnectToHost)
    }
}

/// A model that counts generations; its load can be held, and its generation can hang.
private actor HeldRuntime: LLMRuntime {
    nonisolated let loading = LintelTestSupport.Latch()
    nonisolated let load = Gate()
    private let holdsLoad: Bool
    private let hanging: InFlight?
    private(set) var generations = 0
    private(set) var isLoaded = false

    init(holdsLoad: Bool = false, hanging: InFlight? = nil) {
        self.holdsLoad = holdsLoad
        self.hanging = hanging
    }

    func load(modelAt url: URL) async throws {
        if holdsLoad {
            loading.open()
            await load.wait()
        }
        isLoaded = true
    }

    func unload() async { isLoaded = false }

    func generate(messages: [ChatMessage], maxTokens: Int) async throws -> String {
        generations += 1
        try await hanging?.hang()
        return "Tekst."
    }
}

/// `RangeVAD` that tells when it has been given all the audio.
private final class HeardVAD: VoiceActivityDetector {
    let heardAll = LintelTestSupport.Latch()
    private let base: RangeVAD
    private let all: Int
    private let count = Mutex(0)

    init(_ ranges: [Range<Int>], all: Int) {
        base = RangeVAD(ranges)
        self.all = all
    }

    func process(_ samples: [Float]) async throws -> [VADEvent] {
        let events = try await base.process(samples)
        let heard = count.withLock {
            $0 += samples.count
            return $0
        }
        if heard >= all { heardAll.open() }
        return events
    }
}

/// `ScriptedAudioInput` that tells when it was stopped.
private final class StopSignalInput: AudioInput {
    let stopped = LintelTestSupport.Latch()
    private let base: ScriptedAudioInput

    init(seconds: Double) { base = ScriptedAudioInput(seconds: seconds) }

    func start(onLevel: @escaping @Sendable (Float) -> Void) async throws -> AsyncStream<[Float]> {
        try await base.start(onLevel: onLevel)
    }

    func stop() async {
        stopped.open()
        await base.stop()
    }
}
