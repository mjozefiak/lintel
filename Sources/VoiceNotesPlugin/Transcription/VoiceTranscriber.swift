import Foundation
import LintelAudio
import LintelCore
import LintelKit
import LintelNotes
import LintelPersistence
import LintelSpeech
import Synchronization
import os

/// The speech model the next transcription uses.
struct VoiceSpeech: Sendable {
    var modelID: String
    var folder: URL
    var engine: any SpeechEngine
}

/// The words of a recording, always read from its file: after a recording, on "Try again" and after a crash (spec
/// `2026-12-23-voice-notes`, "Words and their times"). One note at a time, one segment at a time on a `.background`
/// lease; a dictation goes first. A note whose words cannot be had now stays waiting.
///
/// **What does not answer holds nothing up for long:** the model lookup, the reading of the file, speech detection,
/// the load of the model, each recognition and each wait for a model in use have a limit. A call of the engine that
/// did not answer also puts off the next notes until it returns: the engine does one thing at a time.
///
/// **What removes data here:** only the discard of a silent recording (`discardIfNothingHeard`, set by the recorder
/// of this process), after the whole file was read and the detector found no speech. Words never reach a log.
actor VoiceTranscriber {
    struct Limits: Sendable {
        var modelLookup: Duration = .seconds(10)
        var read: Duration = .seconds(60)
        var detection: Duration = .seconds(5 * 60)
        /// The first load of Whisper took 143 s in a measurement.
        var load: Duration = .seconds(5 * 60)
        /// One segment of at most 14 s, its turn in the model's queue included.
        var recognition: Duration = .seconds(2 * 60)
        /// Waiting, for one segment, for a dictation to end or a model in use to be free.
        var busy: Duration = .seconds(10 * 60)
    }

    struct Parts: Sendable {
        var lease: SpeechEngineLease
        var claim: RecordingClaim
        /// The model for these languages, or `nil` when none is on this Mac.
        var speech: @Sendable (_ languages: [String]) async -> VoiceSpeech?
        var makeDetector: @Sendable (_ modelFolder: URL) -> any VoiceActivityDetector
        var languages: any SpeechLanguageSettings
        var identifier: any TextLanguageIdentifier = NaturalLanguageIdentifier()
        /// Waits before the model is asked for again.
        var retryDelay: Duration = .seconds(1)
        var clock: any Clock<Duration>
        var limits = Limits()
        /// Shut while the plugin stops and for good once the app quits: no model is called then.
        var gate = VoiceGate()
    }

    enum Outcome: Sendable, Equatable {
        case words
        case noWords
        /// Only a part of the recording could be read: its words, if any, are kept and the note is not complete.
        case incomplete
        /// There is no recording to read (no file, or not a recording): the note stops waiting.
        case unreadable
        case discarded
        /// The note still waits for its words.
        case waiting(Wait)
        /// Nothing to do: gone, still recording, has its words, or the library cannot be written.
        case skipped
    }

    enum Wait: Sendable, Equatable {
        case noModel
        /// The speech detector failed: never read as silence, and never as a note that is done.
        case speechDetectionFailed
        case failed
        case unreadableAudio
        /// A step did not answer in time.
        case stalled
    }

    struct Result: Sendable, Equatable {
        var note: UUID
        var outcome: Outcome
    }

    private struct Stalled: Error {}

    nonisolated let results = VoiceBroadcast<Result>()
    private let library: VoiceNotesLibrary
    private let parts: Parts
    private let activity: VoiceActivity
    private let logger: Logger
    /// Notes the recorder handed over and the queue has not taken yet.
    private let inbox = Mutex<[VoiceRecorder.Saved]>([])
    private var queue: [UUID] = []
    private var discardable: Set<UUID> = []
    private var current: UUID?
    private var worker: Task<Void, Never>?
    private var isClosed = false
    /// Calls of the speech engine that did not answer in time and have not returned.
    private var hungCalls = 0
    /// Notes that were not tried because of them.
    private var putOff: Set<UUID> = []

    init(library: VoiceNotesLibrary, parts: Parts, activity: VoiceActivity, logger: Logger) {
        self.library = library
        self.parts = parts
        self.activity = activity
        self.logger = logger
    }

    // MARK: Queue

    /// "Try Again" on a note without words, the same way as after a recording. Words that are there stay until new
    /// ones are saved.
    func recognizeAgain(_ note: UUID) async throws {
        try await library.waitForWordsAgain(note)
        enqueue(note)
    }

    /// The recorder's hand-over. It is queued, and `busyReason` says so, before this returns.
    nonisolated func handOver(_ saved: VoiceRecorder.Saved) {
        inbox.withLock {
            $0.append(saved)
            activity.transcriber(working: true)
        }
        Task { await self.takeHandedOver() }
    }

    func enqueue(_ note: UUID, discardIfNothingHeard: Bool = false) {
        guard !isClosed, !parts.gate.isShut else { return }
        // The note a stopped worker still has in hand is queued again: that worker finishes nothing more.
        guard note != current || worker?.isCancelled == true else { return }
        if discardIfNothingHeard { discardable.insert(note) }
        if !queue.contains(note) { queue.append(note) }
        startWorker()
    }

    /// Every note that waits for its words: at a maintenance pass.
    func enqueueWaiting() async {
        do {
            guard let opened = try await library.existing(), !opened.store.hasNewerSchema else { return }
            for note in try opened.store.waitingForWords() { enqueue(note) }
        } catch {
            let kind = String(describing: type(of: error))
            logger.error("Waiting voice notes could not be read: \(kind, privacy: .public)")
        }
    }

    /// Takes nothing more and stops; what is not finished stays waiting. It does not wait for a model that is being
    /// loaded or used, so a quit is not held by it: the closed library takes no late write.
    func stop() {
        isClosed = true
        queue = []
        discardable = []
        putOff = []
        inbox.withLock { $0 = [] }
        worker?.cancel()
        rest()
    }

    func reopen() {
        isClosed = false
        parts.gate.open()
    }

    /// Returns when the queue is empty (tests).
    func drain() async {
        while true {
            takeHandedOver()
            guard let worker else { return }
            await worker.value
        }
    }

    private func takeHandedOver() {
        let handedOver = inbox.withLock { inbox in
            defer { inbox = [] }
            return inbox
        }
        for saved in handedOver { enqueue(saved.note, discardIfNothingHeard: saved.discardIfNothingHeard) }
        rest()
    }

    /// `busyReason` says processing while a note is queued, in hand or just handed over.
    private func rest() {
        guard worker == nil else { return }
        inbox.withLock { activity.transcriber(working: !$0.isEmpty) }
    }

    private func startWorker() {
        guard worker == nil, !queue.isEmpty else { return }
        activity.transcriber(working: true)
        worker = Task { await self.work() }
    }

    private func work() async {
        while !Task.isCancelled, !queue.isEmpty {
            let note = queue.removeFirst()
            current = note
            let outcome = await process(note, mayDiscard: discardable.remove(note) != nil)
            // A note cut off by a switch-off or a quit did not fail: it just waits.
            if case .waiting(let wait) = outcome {
                if !Task.isCancelled, !isClosed, !parts.gate.isShut { await library.setWait(wait, of: note) }
            } else {
                await library.setWait(nil, of: note)
            }
            current = nil
            if outcome != .skipped { results.send(Result(note: note, outcome: outcome)) }
        }
        worker = nil
        // Something queued while a cancelled worker was ending.
        if !isClosed { startWorker() }
        rest()
    }

    // MARK: Waiting

    /// `work`, for at most `limit`. Throws `Stalled` when it does not answer in time and `CancellationError` when
    /// the transcriber stops; either way it is cancelled, and what it still returns goes to `late`.
    private func bounded<Value: Sendable>(
        _ limit: Duration, ofEngine: Bool = false, late: @escaping @Sendable (Value) async -> Void = { _ in },
        _ work: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        // Every call of a model goes through here: after the gate is shut none is made.
        guard !parts.gate.isShut else { throw CancellationError() }
        let call = Task.detached { try await work() }
        if let answer = await withDeadline(limit, clock: parts.clock, { await call.result }) { return try answer.get() }
        call.cancel()
        let hung = ofEngine && !Task.isCancelled
        if hung { hungCalls += 1 }
        Task {
            if case .success(let value) = await call.result { await late(value) }
            if hung { self.engineReturned() }
        }
        try Task.checkCancellation()
        throw Stalled()
    }

    private func engineReturned() {
        hungCalls -= 1
        guard hungCalls == 0 else { return }
        let notes = putOff
        putOff = []
        for note in notes { enqueue(note) }
    }

    // MARK: One note

    private func process(_ uuid: UUID, mayDiscard: Bool) async -> Outcome {
        do {
            guard let opened = try await library.existing(), !opened.store.hasNewerSchema,
                let note = try opened.store.note(uuid), note.state == .waiting, note.audioState == .kept
            else { return .skipped }
            let parts = parts
            let selection = parts.languages.current()
            let languages = Self.languagesInPlay(selection)
            guard let speech = try await bounded(parts.limits.modelLookup, { await parts.speech(languages) }) else {
                return .waiting(.noModel)
            }
            let spool = library.spool
            let keys = opened.keys
            let reading = try await bounded(
                parts.limits.read, { await Self.read(spool: spool, note: uuid, keys: keys) })
            let audio: Audio
            switch reading {
            case .audio(let read):
                audio = read
            case .notARecording:
                try await library.markUnreadable(uuid)
                return .unreadable
            case .failed:
                return .waiting(.unreadableAudio)
            }
            // Shorter than what was recorded: a damaged file. What was read is kept, and never called complete.
            let incomplete = audio.samples.count * 1000 / AudioFormat.sampleRate < note.durationMs
            let samples = audio.samples
            let ranges: [Range<Int>]
            do {
                ranges = try await bounded(parts.limits.detection) {
                    try await VoiceSegments.ranges(in: samples, detector: parts.makeDetector(speech.folder))
                }
            } catch let error where !(error is CancellationError || error is Stalled) {
                logger.error("Speech detection failed: \(String(describing: type(of: error)), privacy: .public)")
                return .waiting(.speechDetectionFailed)
            }
            if ranges.isEmpty {
                // Only the whole recording, read to its end mark, can be called silent.
                // One that cannot be discarded at all is saved like any other.
                if mayDiscard, audio.complete, !incomplete, await library.discard(uuid) != .kept {
                    logger.notice("A silent voice note was discarded")
                    return .discarded
                }
                let saved = try await library.saveTranscript(
                    [], of: uuid, language: nil, speechModel: speech.modelID, readDurationMs: note.durationMs,
                    incomplete: incomplete)
                return saved ? (incomplete ? .incomplete : .noWords) : .skipped
            }
            guard hungCalls == 0 else {
                putOff.insert(uuid)
                return .waiting(.stalled)
            }
            let segments = try await recognise(ranges, of: samples, with: speech, selection: selection)
            let sentences = SpokenText.sentences(from: segments)
            let saved = try await library.saveTranscript(
                sentences, of: uuid, language: language(of: sentences, selection: selection),
                speechModel: speech.modelID, readDurationMs: note.durationMs, incomplete: incomplete)
            guard saved else { return .skipped }
            if incomplete { return .incomplete }
            return sentences.isEmpty ? .noWords : .words
        } catch is CancellationError {
            return .waiting(.failed)
        } catch is Stalled {
            logger.error("A voice note was not transcribed: a step did not answer in time")
            return .waiting(.stalled)
        } catch {
            logger.error("A voice note was not transcribed: \(String(describing: type(of: error)), privacy: .public)")
            return .waiting(.failed)
        }
    }

    /// Every segment, or an error: words are never saved in part.
    private func recognise(
        _ ranges: [Range<Int>], of samples: [Int16], with speech: VoiceSpeech, selection: SpeechLanguageSelection
    ) async throws -> [SpokenSegment] {
        var texts = [String](repeating: "", count: ranges.count)
        var order = Array(ranges.indices)
        var detected: String?
        // Several languages: the longest segment goes first and its language is pinned for the rest.
        let detects = selection.mode == .automatic && selection.languages.count > 1
        if detects, let longest = order.max(by: { ranges[$0].count < ranges[$1].count }) {
            order.removeAll { $0 == longest }
            order.insert(longest, at: 0)
        }
        for (step, index) in order.enumerated() {
            let audio = VoiceSegments.floats(samples[ranges[index]])
            texts[index] = try await transcribe(
                audio, with: speech, options: Self.options(for: selection, detected: detected))
            if detects, step == 0 { detected = identify(texts[index], among: selection.languages) }
        }
        return ranges.indices.compactMap { index in
            let text = texts[index].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return SpokenSegment(
                text: text, startMs: ranges[index].lowerBound * 1000 / AudioFormat.sampleRate,
                endMs: ranges[index].upperBound * 1000 / AudioFormat.sampleRate)
        }
    }

    /// The lease is taken and given back for each segment, so a dictation, also one with another model, finds the
    /// model free in between. Nothing is sent while a dictation holds the claim.
    private func transcribe(
        _ audio: [Float], with speech: VoiceSpeech, options: SpeechRequestOptions
    ) async throws -> String {
        let parts = parts
        var waited = Duration.zero
        while true {
            try Task.checkCancellation()
            // Asked of the dictation itself: during a meeting the claim answers "meeting".
            if !parts.claim.isHeld(by: .dictation) {
                do {
                    let lease = try await bounded(
                        parts.limits.load, ofEngine: true, late: { await $0.release() },
                        {
                            try await parts.lease.acquire(
                                modelID: speech.modelID, folder: speech.folder, engine: speech.engine,
                                priority: .background, keepWarm: { .seconds(600) })
                        })
                    let outcome: SpeechOutcome?
                    do {
                        // A dictation may have started while the model was loading.
                        outcome =
                            parts.claim.isHeld(by: .dictation)
                            ? nil
                            : try await bounded(parts.limits.recognition, ofEngine: true) {
                                try await lease.transcribe(audio, options: options)
                            }
                    } catch {
                        await lease.release()
                        throw error
                    }
                    await lease.release()
                    if case .transcript(let segment)? = outcome { return segment.text }
                } catch ModelLeaseError.busy {
                    // Another model is in use: asked again below.
                }
            }
            guard waited < parts.limits.busy else { throw Stalled() }
            waited += parts.retryDelay
            try await parts.clock.sleep(for: parts.retryDelay)
        }
    }

    // MARK: Language

    static func languagesInPlay(_ selection: SpeechLanguageSelection) -> [String] {
        if case .single(let code) = selection.mode { return [code] }
        return selection.languages
    }

    static func options(for selection: SpeechLanguageSelection, detected: String?) -> SpeechRequestOptions {
        let languages = languagesInPlay(selection)
        let first = languages.first ?? "en"
        let whisper: WhisperLanguageChoice =
            if let detected {
                .pinned(detected)
            } else if languages.count > 1 {
                .detect(candidates: languages, fallback: first)
            } else {
                .pinned(first)
            }
        // Parakeet gets a script hint only for one language: with several it decides by itself.
        return SpeechRequestOptions(
            scriptHint: languages.count == 1 ? ScriptHint.hint(forLanguages: languages) : nil,
            whisperLanguage: whisper)
    }

    private func identify(_ text: String, among languages: [String]) -> String? {
        guard let guess = parts.identifier.identify(text, hints: languages, constraints: languages),
            guess.confidence >= LanguageProfile.minimumConfidence
        else { return nil }
        return guess.code
    }

    private func language(of sentences: [NoteSentence], selection: SpeechLanguageSelection) -> String? {
        let languages = Self.languagesInPlay(selection)
        if languages.count == 1 { return languages.first }
        return identify(sentences.map(\.text).joined(separator: " "), among: languages)
    }

    // MARK: Audio

    private struct Audio: Sendable {
        var samples: [Int16]
        /// Read to its end mark.
        var complete: Bool
    }

    private enum Reading: Sendable {
        case audio(Audio)
        /// No file, or one that is not this note's recording: asking again reads the same.
        case notARecording
        /// The file cannot be opened or read now.
        case failed
    }

    /// The recording in memory (at most 38 MB). A damaged file gives what is authentic.
    @concurrent
    private static func read(spool: SpoolStorage, note: UUID, keys: MasterKeys) async -> Reading {
        let file = spool.file(for: note, track: .mic)
        let reader: SpoolReader
        do {
            reader = try SpoolReader(file: file, meeting: note, track: .mic, keys: keys)
        } catch SpoolError.ioFailure(let code) {
            return code == ENOENT ? .notARecording : .failed
        } catch SpoolError.notASpoolFile, SpoolError.headerMismatch {
            return .notARecording
        } catch {
            return .failed
        }
        var samples: [Int16] = []
        do {
            while let frame = try reader.nextSamples() { samples += frame }
        } catch SpoolError.ioFailure {
            return .failed
        } catch {
            return .audio(Audio(samples: samples, complete: false))
        }
        return .audio(Audio(samples: samples, complete: reader.endState == .complete))
    }
}
