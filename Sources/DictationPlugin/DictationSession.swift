import Foundation
import LintelSpeech
import Synchronization
import os

/// One recording, from the first sample to the finished text (spec: `DictationSession`).
///
/// Audio arrives in chunks and is kept in memory only. A voice activity detector cuts speech into segments;
/// every closed segment goes to the speech engine at once, so when the user stops only the last one is
/// left. The model loads in the background while recording, and segments wait for it, so no word is lost.
actor DictationSession {
    enum Event: Equatable, Sendable {
        case level(Float)
        /// The model is not in memory yet and is being loaded; recording already runs.
        case loadingModel
        case modelLoaded
        /// The recording will stop by itself in this many seconds. Sent when the countdown starts and then each time the
        /// number changes, down to 0; the recorded audio is the clock.
        case limitApproaching(secondsLeft: Int)
        case limitReached
        /// The microphone went away (device unplugged, Mac asleep); what was said so far can still be finished.
        case audioLost
        /// The speech model could not be loaded; `busy` when another model (a meeting's) is in use right now.
        /// Sent at once, not after the user stops speaking.
        case loadFailed(busy: Bool)
        /// The chosen microphone is not there: recording runs on the system's input. `nil` when the chosen one is
        /// recording again.
        case microphoneFallback(InputFallback?)
    }

    enum Failure: Error, Equatable {
        /// No speech was heard.
        case silence
        /// The model could not be loaded or every segment failed.
        case engine
        /// Another speech model is in use (`ModelLeaseError.busy`), so this one could not be loaded.
        case busy
        case cancelled
        case notStarted
    }

    struct Output: Equatable, Sendable {
        let text: String
        /// Seconds of audio recorded.
        let duration: Double
        let segmentCount: Int
        /// Segments the engine could not transcribe; their words are missing from `text`.
        let failedSegments: Int
        /// The transcript as the speech engine heard it, without formatting (equal to `text` in raw mode).
        let rawText: String
        /// How many chunks went to the formatter and how many of them came back raw.
        let formatting: FormattingSummary
    }

    struct FormattingSummary: Equatable, Sendable {
        var chunks = 0
        var fellBack = 0
        var firstReason: FallbackReason?
        /// The reason the HUD names when it is the provider's: `tooSlow` first (a chunk was cut off at the limit after the key
        /// release), else the first failure of the provider. A guard rejection of an earlier chunk never hides it, because
        /// the user can act on this one (choose This Mac, sign in). `nil` for every local source and for rejections.
        var notableReason: FallbackReason?
        var isPartial: Bool { fellBack > 0 }
    }

    /// A speech segment longer than this is cut, the speech model's window being 15 seconds.
    static let longestSegment = 14 * AudioFormat.sampleRate
    /// Audio kept before the current speech, so the start of a word is never cut.
    private static let preRoll = AudioFormat.sampleRate / 2

    private let audio: any AudioInput
    private let vad: any VoiceActivityDetector
    private let engine: any SpeechEngine
    private let lease: SpeechEngineLease
    /// Sent with every segment of this dictation (the engine is shared with Meetings through the lease).
    private let options: SpeechRequestOptions
    private let modelID: String
    private let keepWarm: @Sendable () -> Duration
    private let formatter: (any TextFormatter)?
    /// Awaited before the last chunks are cut off: a test drops the dictation exactly there.
    private let beforeFlush: @Sendable () async -> Void
    /// How long after the key release the session waits for formatting that is still out; `nil` waits as long as the
    /// formatter's own limits (the local sources). Set for the provider source only (`ProviderLevels.releaseDeadline`).
    private let releaseDeadline: Duration?
    private let clock: any Clock<Duration>
    /// The user's vocabulary, applied to the final text after formatting (`rawText` is left as heard).
    private let replaceTerms: @Sendable (String) -> String
    private let modelFolder: URL
    private let limit: Int
    private let warning: Int
    private let onEvent: @Sendable (Event) -> Void
    private let logger: Logger

    private var store = SampleStore()
    private var speechStart: Int?
    /// The detector threw at least once: part of what was said may have gone unheard.
    private var detectionFailed = false
    private var segments: [Task<String?, Never>] = []
    private var segmenter = Segmenter()
    private var lastSegmentEnd: Int?
    private var assembling: Task<Void, Never>?
    private var chunks: [(chunk: Segmenter.Chunk, result: Task<FormatResult, Never>)] = []
    private var lastChunkText: String?
    /// The limit after the key release ran out: chunks still at the provider were cancelled and no later chunk is sent.
    private var deadlineReached = false
    private var deadlineTimer: Task<Void, Never>?
    private var loadTask: Task<SpeechLease?, Never>?
    /// Set by the load task when the lease could not be taken because another model is in use.
    private let loadWasBusy = Flag()
    /// The formatter's own warm-up; left running on cancel, a warm model is wanted for the next dictation.
    private var prepareTask: Task<Void, Never>?
    private var consumeTask: Task<Void, Never>?
    /// The call that opens the microphone, from the moment it is made.
    private var opening: Task<AsyncStream<[Float]>, any Error>?
    /// The release of the model lease, once it was asked for.
    private var releasing: Task<Void, Never>?
    private var started = false
    private(set) var finishing = false
    /// Set for a quit: what is composed from now on stays as spoken, and nothing more goes to a formatter.
    private var formattingStopped = false
    /// Set when this dictation is dropped, and never cleared: nothing that takes its text starts from then on.
    /// Set from outside the actor, so it holds at the moment of the drop, before `drop()` gets its turn.
    private nonisolated let dropped = Flag()
    private var cancelled: Bool { dropped.value }
    /// The last number `limitApproaching` carried, so none is sent twice.
    private var secondsLeftSent: Int?
    private var limitSignalled = false

    /// - Parameters:
    ///   - maximumDuration: the recording ends by itself after this long (spec: 20 minutes).
    ///   - warningBefore: how long before the end the countdown starts (spec: from 18 minutes).
    init(
        audio: any AudioInput,
        vad: any VoiceActivityDetector,
        engine: any SpeechEngine,
        formatter: (any TextFormatter)? = nil,
        releaseDeadline: Duration? = nil,
        beforeFlush: @escaping @Sendable () async -> Void = {},
        clock: any Clock<Duration> = ContinuousClock(),
        replaceTerms: @escaping @Sendable (String) -> String = { $0 },
        modelFolder: URL,
        lease: SpeechEngineLease = SpeechEngineLease(),
        modelID: String = "dictation",
        options: SpeechRequestOptions = .none,
        keepWarm: @escaping @Sendable () -> Duration = { .seconds(600) },
        maximumDuration: Duration = .seconds(20 * 60),
        warningBefore: Duration = .seconds(2 * 60),
        logger: Logger = Logger(subsystem: "com.lintelapp", category: "dictation"),
        onEvent: @escaping @Sendable (Event) -> Void = { _ in }
    ) {
        self.audio = audio
        self.vad = vad
        self.engine = engine
        self.lease = lease
        self.options = options
        self.modelID = modelID
        self.keepWarm = keepWarm
        self.formatter = formatter
        self.releaseDeadline = releaseDeadline
        self.beforeFlush = beforeFlush
        self.clock = clock
        self.replaceTerms = replaceTerms
        self.modelFolder = modelFolder
        self.limit = Self.samples(in: maximumDuration)
        self.warning = max(0, Self.samples(in: maximumDuration) - Self.samples(in: warningBefore))
        self.onEvent = onEvent
        self.logger = logger
    }

    private static func samples(in duration: Duration) -> Int {
        let parts = duration.components
        return Int(parts.seconds) * AudioFormat.sampleRate
            + Int(Double(parts.attoseconds) / 1e18 * Double(AudioFormat.sampleRate))
    }

    /// Starts capturing and, in the background, loading the model.
    func start() async throws {
        guard !started, !cancelled else { return }
        started = true
        let engine = engine
        let lease = lease
        let modelID = modelID
        let keepWarm = keepWarm
        let folder = modelFolder
        let onEvent = onEvent
        let logger = logger
        let loadWasBusy = loadWasBusy
        loadTask = Task {
            let loading = Mutex(false)
            do {
                let handle = try await lease.acquire(
                    modelID: modelID, folder: folder, engine: engine, priority: .interactive, keepWarm: keepWarm,
                    onLoading: {
                        loading.withLock { $0 = true }
                        onEvent(.loadingModel)
                    })
                if loading.withLock({ $0 }) { onEvent(.modelLoaded) }
                return handle
            } catch {
                logger.error("Speech model failed to load: \(String(describing: error), privacy: .public)")
                let busy = (error as? ModelLeaseError) == .busy
                if busy { loadWasBusy.set() }
                if !Task.isCancelled { onEvent(.loadFailed(busy: busy)) }
                return nil
            }
        }
        if let formatter {
            // A formatter with a model of its own loads it while the user speaks.
            prepareTask = Task { await formatter.prepare() }
        }
        let onLevel = { @Sendable (level: Float) in onEvent(.level(level)) }
        let stream: AsyncStream<[Float]>
        // The chosen microphone going away (or coming back) during the recording is told as it happens.
        (audio as? any InputFallbackReporting)?.setFallbackHandler { onEvent(.microphoneFallback($0)) }
        let audio = audio
        let opening = Task { try await audio.start(onLevel: onLevel) }
        self.opening = opening
        do {
            stream = try await opening.value
        } catch {
            // The microphone is what failed: say so now. The model may still be loading (a load cannot be
            // interrupted), so the lease is given back by a task of its own once the load is over.
            let load = loadTask
            loadTask = nil
            load?.cancel()
            Task.detached { await load?.value?.release() }
            throw error
        }
        // Cancelled while the microphone was opening: it is closed again and nothing is recorded.
        if cancelled { return await audio.stop() }
        if let fallback = (audio as? any InputFallbackReporting)?.fallback {
            onEvent(.microphoneFallback(fallback))
        }
        consumeTask = Task { [weak self] in
            for await chunk in stream {
                await self?.receive(chunk)
            }
            await self?.streamEnded()
        }
    }

    /// Closes the microphone now and keeps what was recorded, for the sleep or lock that ends a dictation: `finish()`
    /// produces the text from it, later if need be. A microphone that is still opening is closed once it is open.
    func closeForInterruption() async {
        finishing = true
        await audio.stop()
        _ = await opening?.result
        await audio.stop()
    }

    /// Stops recording and returns the text of everything said.
    func finish() async throws -> Output {
        do {
            let output = try await produce()
            await releaseLease()
            return output
        } catch {
            await releaseLease()
            throw error
        }
    }

    /// Gives the engine lease back (once), whenever it was or is still being acquired. The engine then stays
    /// loaded for the keep-warm time. Every caller returns only when the lease is back.
    private func releaseLease() async {
        if let load = loadTask {
            loadTask = nil
            releasing = Task { await load.value?.release() }
        }
        await releasing?.value
    }

    /// Gives the model back without touching the microphone: switching off does this before it waits for one that
    /// may never answer.
    func giveBackModel() async {
        abandon()
        loadTask?.cancel()
        await releaseLease()
    }

    private func produce() async throws -> Output {
        guard started else { throw Failure.notStarted }
        if cancelled { throw Failure.cancelled }
        finishing = true
        startReleaseDeadline()
        defer { deadlineTimer?.cancel() }
        // Ended while the microphone was still opening: the stop below has to come after that.
        let (parts, failed, tasks) = await hearTheRest()
        // Every segment is transcribed: the engine is not needed any more while the text is formatted.
        await releaseLease()
        if cancelled { throw Failure.cancelled }
        if loadWasBusy.value { throw Failure.busy }
        // With a failed detector, no text does not mean nothing was said.
        let empty: Failure = detectionFailed ? .engine : .silence
        guard tasks > 0 else { throw empty }
        guard failed < tasks else { throw Failure.engine }
        guard !parts.isEmpty else { throw empty }
        let raw = parts.joined(separator: " ")
        var text = raw
        var summary = FormattingSummary()
        if formatter != nil {
            await assembling?.value
            await beforeFlush()
            if cancelled { throw Failure.cancelled }
            for chunk in segmenter.flush() { startFormatting(chunk) }
            let assembled = await assembleChunks()
            if cancelled { throw Failure.cancelled }
            if !assembled.text.isEmpty {
                text = assembled.text
                summary = assembled.summary
            }
        }
        return Output(
            text: replaceTerms(text),
            duration: Double(store.count) / Double(AudioFormat.sampleRate),
            segmentCount: tasks,
            failedSegments: failed,
            rawText: raw,
            formatting: summary)
    }

    /// What the speech engine heard, without formatting, for a quit that comes while the text is composed: closes the
    /// microphone, waits for the transcription only, and nothing more goes to a formatter. `nil` when there is nothing.
    func transcript() async -> Output? {
        guard started, !cancelled else { return nil }
        finishing = true
        formattingStopped = true
        let (parts, failed, tasks) = await hearTheRest()
        guard !parts.isEmpty else { return nil }
        let raw = parts.joined(separator: " ")
        return Output(
            text: replaceTerms(raw), duration: Double(store.count) / Double(AudioFormat.sampleRate),
            segmentCount: tasks, failedSegments: failed, rawText: raw, formatting: FormattingSummary())
    }

    /// Closes the microphone and waits until everything said is transcribed: the words, and how many of the segments
    /// could not be.
    private func hearTheRest() async -> (parts: [String], failed: Int, segments: Int) {
        _ = await opening?.result
        await audio.stop()
        await consumeTask?.value
        if let start = speechStart {
            closeSegment(start..<store.count)
            speechStart = nil
        }
        let tasks = segments
        var parts: [String] = []
        var failed = 0
        for task in tasks {
            if let text = await task.value {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { parts.append(trimmed) }
            } else {
                failed += 1
            }
        }
        return (parts, failed, tasks.count)
    }

    /// Starts the limit that counts from the key release (spec A10, A11): when it runs out, the requests still at the
    /// provider are cancelled (their processes end through `ProviderRunner`, so the provider's lane is free for the next
    /// dictation) and no late answer is used.
    private func startReleaseDeadline() {
        guard formatter != nil, let limit = releaseDeadline else { return }
        let clock = clock
        deadlineTimer = Task { [weak self] in
            do { try await clock.sleep(for: limit) } catch { return }
            await self?.releaseDeadlineReached()
        }
    }

    private func releaseDeadlineReached() {
        guard !cancelled else { return }
        deadlineReached = true
        // A chunk that is done keeps its value; only the ones still out are cut.
        for entry in chunks { entry.result.cancel() }
    }

    /// The formatted chunks in the order they were said, whatever order the server answered in.
    private func assembleChunks() async -> (text: String, summary: FormattingSummary) {
        var summary = FormattingSummary()
        var text = ""
        var paragraphBreak = false
        for (chunk, task) in chunks {
            let result = await task.value
            summary.chunks += 1
            if case .fellBack(let reason) = result.outcome {
                summary.fellBack += 1
                summary.firstReason = summary.firstReason ?? reason
                switch reason {
                case .tooSlow: summary.notableReason = .tooSlow
                case .provider: if summary.notableReason == nil { summary.notableReason = reason }
                default: break
                }
            }
            let piece = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !piece.isEmpty else { continue }
            if !text.isEmpty { text += paragraphBreak ? "\n\n" : " " }
            text += piece
            paragraphBreak = chunk.endsParagraph
        }
        return (text, summary)
    }

    /// From this call on no part of the dictation is sent or given to a model; `cancel()` does the rest.
    nonisolated func abandon() {
        dropped.set()
    }

    /// Drops the recording: nothing is transcribed or kept.
    func cancel() async {
        await drop()
        // Given back first: a microphone that is slow to open does not hold the model.
        await releaseLease()
        await closeLateOpening()
    }

    /// Like `cancel()`, but only for the microphone: returns once nothing is captured, also when a `start()` is
    /// still opening it, and never waits for the model. The model is `cancel()`'s to give back.
    func closeMicrophone() async {
        await drop()
        await closeLateOpening()
    }

    private func drop() async {
        abandon()
        deadlineTimer?.cancel()
        consumeTask?.cancel()
        loadTask?.cancel()
        for task in segments { task.cancel() }
        assembling?.cancel()
        for entry in chunks { entry.result.cancel() }
        await audio.stop()
        store = SampleStore()
        segments = []
        chunks = []
        speechStart = nil
    }

    /// A start still under way opens the microphone after the stop in `drop()`: closed again once it is over.
    private func closeLateOpening() async {
        guard let opening else { return }
        _ = await opening.result
        await audio.stop()
    }

    // MARK: Audio

    private func receive(_ chunk: [Float]) async {
        guard !cancelled else { return }
        store.append(chunk)
        let total = store.count
        if warning > 0, total >= warning {
            let secondsLeft = max(0, (limit - total) / AudioFormat.sampleRate)
            if secondsLeft != secondsLeftSent {
                secondsLeftSent = secondsLeft
                onEvent(.limitApproaching(secondsLeft: secondsLeft))
            }
        }
        do {
            for event in try await vad.process(chunk) {
                switch event.kind {
                case .speechStart:
                    if speechStart == nil { speechStart = event.sampleIndex }
                case .speechEnd:
                    if let start = speechStart {
                        closeSegment(start..<max(start, event.sampleIndex))
                        speechStart = nil
                    }
                }
            }
        } catch {
            logger.error("Voice activity detection failed: \(String(describing: error), privacy: .public)")
            detectionFailed = true
        }
        if let start = speechStart, store.count - start > Self.longestSegment {
            closeSegment(start..<store.count)
            speechStart = store.count
        }
        store.discard(before: (speechStart ?? store.count) - Self.preRoll)
        if total >= limit, !limitSignalled {
            limitSignalled = true
            onEvent(.limitReached)
        }
    }

    private func streamEnded() {
        if !finishing && !cancelled {
            onEvent(.audioLost)
        }
    }

    /// Hands a closed speech segment to the engine; it waits for the model if it is still loading.
    private func closeSegment(_ range: Range<Int>) {
        let samples = store.slice(range)
        guard !samples.isEmpty else { return }
        let load = loadTask
        let logger = logger
        let options = options
        // The engine takes one segment at a time (the lease queue); asking in the order the segments were said
        // keeps the order in which they are transcribed the same as the order in which they were spoken.
        let previous = segments.last
        let task = Task<String?, Never> { [dropped] in
            guard let handle = await load?.value else { return nil }
            _ = await previous?.value
            do {
                // Asked after the waits for the model and for the segment before this one.
                guard !dropped.value else { return nil }
                guard case .transcript(let segment) = try await handle.transcribe(samples, options: options) else {
                    return nil
                }
                return segment.text
            } catch {
                if !Task.isCancelled {
                    logger.error("A segment failed to transcribe: \(String(describing: error), privacy: .public)")
                }
                return nil
            }
        }
        segments.append(task)

        let pause = lastSegmentEnd.map { Double(max(0, range.lowerBound - $0)) / Double(AudioFormat.sampleRate) } ?? 0
        lastSegmentEnd = range.upperBound
        if formatter != nil {
            // One chain, so segments reach the segmenter in the order they were said even though they are
            // transcribed in parallel.
            let previous = assembling
            assembling = Task { [weak self] in
                await previous?.value
                guard let text = await task.value else { return }
                await self?.segmentTranscribed(text, pauseBefore: pause)
            }
        }
    }

    private func segmentTranscribed(_ text: String, pauseBefore: Double) {
        guard !cancelled else { return }
        for chunk in segmenter.add(text, pauseBefore: pauseBefore) { startFormatting(chunk) }
    }

    /// Sends one chunk to the formatter now, with the end of the previous chunk as context.
    private func startFormatting(_ chunk: Segmenter.Chunk) {
        guard let formatter, !cancelled, !formattingStopped else { return }
        let context = lastChunkText.map { String($0.suffix(300)) }
        lastChunkText = chunk.text
        if deadlineReached {
            // The limit after the key release is over: nothing more goes to the provider.
            let late = Task<FormatResult, Never> { FormatResult(text: chunk.text, outcome: .fellBack(.tooSlow)) }
            chunks.append((chunk, late))
            return
        }
        let result = Task<FormatResult, Never> { [dropped] in
            do {
                return try await formatter.format(
                    chunk: chunk.text, previousContext: context, mayStart: { !dropped.value })
            } catch {
                // Cancelled: either the session is being dropped (the value is never used) or the limit after the key
                // release ran out and this chunk goes in as spoken.
                return FormatResult(
                    text: chunk.text, outcome: .fellBack(self.deadlineReached ? .tooSlow : .unreachable))
            }
        }
        chunks.append((chunk, result))
    }
}

private final class Flag: Sendable {
    private let state = Mutex(false)
    var value: Bool { state.withLock { $0 } }
    func set() { state.withLock { $0 = true } }
}
