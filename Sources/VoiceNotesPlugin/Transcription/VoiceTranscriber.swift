import Foundation
import LintelAudio
import LintelKit
import LintelNotes
import LintelPersistence
import LintelSpeech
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
/// **What removes data here:** only the discard of a silent recording (`discardIfNothingHeard`, set by the recorder
/// of this process), after the whole file was read and the detector found no speech. Words never reach a log.
actor VoiceTranscriber {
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
        var sleep: @Sendable (Duration) async throws -> Void
    }

    enum Outcome: Sendable, Equatable {
        case words
        case noWords
        case discarded
        /// The note still waits for its words.
        case waiting(Wait)
        /// Nothing to do: gone, still recording, has its words, or the library cannot be written.
        case skipped
    }

    enum Wait: Sendable, Equatable {
        case noModel
        case failed
        case unreadableAudio
    }

    struct Result: Sendable, Equatable {
        var note: UUID
        var outcome: Outcome
    }

    nonisolated let results = VoiceBroadcast<Result>()
    private let library: VoiceNotesLibrary
    private let parts: Parts
    private let activity: VoiceActivity
    private let logger: Logger
    private var queue: [UUID] = []
    private var discardable: Set<UUID> = []
    private var current: UUID?
    private var worker: Task<Void, Never>?
    private var isClosed = false

    init(library: VoiceNotesLibrary, parts: Parts, activity: VoiceActivity, logger: Logger) {
        self.library = library
        self.parts = parts
        self.activity = activity
        self.logger = logger
    }

    // MARK: Queue

    func enqueue(_ note: UUID, discardIfNothingHeard: Bool = false) {
        guard !isClosed else { return }
        if discardIfNothingHeard { discardable.insert(note) }
        if note != current, !queue.contains(note) { queue.append(note) }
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

    /// Takes nothing more and stops at the next step; what is not finished stays waiting. It does not wait for a
    /// model that is being loaded, so a quit is not held by it: the closed library takes no late write.
    func stop() {
        isClosed = true
        queue = []
        discardable = []
        worker?.cancel()
    }

    func reopen() {
        isClosed = false
    }

    /// Returns when the queue is empty (tests).
    func drain() async {
        while let worker { await worker.value }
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
            current = nil
            if outcome != .skipped { results.send(Result(note: note, outcome: outcome)) }
        }
        worker = nil
        activity.transcriber(working: false)
        // Something queued while a cancelled worker was ending.
        if !isClosed { startWorker() }
    }

    // MARK: One note

    private func process(_ uuid: UUID, mayDiscard: Bool) async -> Outcome {
        do {
            guard let opened = try await library.existing(), !opened.store.hasNewerSchema,
                let note = try opened.store.note(uuid), note.state == .waiting, note.audioState == .kept
            else { return .skipped }
            let selection = parts.languages.current()
            guard let speech = await parts.speech(Self.languagesInPlay(selection)) else { return .waiting(.noModel) }
            guard let audio = await Self.read(spool: library.spool, note: uuid, keys: opened.keys) else {
                return .waiting(.unreadableAudio)
            }
            let ranges = try await VoiceSegments.ranges(in: audio.samples, detector: parts.makeDetector(speech.folder))
            if ranges.isEmpty {
                // Only the whole recording, read to its end mark, can be called silent.
                let whole = audio.complete && audio.samples.count * 1000 / AudioFormat.sampleRate >= note.durationMs
                if mayDiscard, whole {
                    try await library.discard(uuid)
                    logger.notice("A silent voice note was discarded")
                    return .discarded
                }
                try await library.saveTranscript([], of: uuid, language: nil, speechModel: speech.modelID)
                return .noWords
            }
            let segments = try await recognise(ranges, of: audio.samples, with: speech, selection: selection)
            let sentences = SpokenText.sentences(from: segments)
            try await library.saveTranscript(
                sentences, of: uuid, language: language(of: sentences, selection: selection),
                speechModel: speech.modelID)
            return sentences.isEmpty ? .noWords : .words
        } catch is CancellationError {
            return .waiting(.failed)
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
    /// model free in between. Nothing is sent while a dictation runs.
    private func transcribe(
        _ audio: [Float], with speech: VoiceSpeech, options: SpeechRequestOptions
    ) async throws -> String {
        while true {
            try Task.checkCancellation()
            if parts.claim.holder != .dictation {
                do {
                    let lease = try await parts.lease.acquire(
                        modelID: speech.modelID, folder: speech.folder, engine: speech.engine,
                        priority: .background, keepWarm: { .seconds(600) })
                    let outcome: SpeechOutcome
                    do {
                        outcome = try await lease.transcribe(audio, options: options)
                    } catch {
                        await lease.release()
                        throw error
                    }
                    await lease.release()
                    if case .transcript(let segment) = outcome { return segment.text }
                } catch ModelLeaseError.busy {
                    // Another model is in use: asked again below.
                }
            }
            try await parts.sleep(parts.retryDelay)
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

    /// The recording in memory (at most 38 MB). A damaged file gives what is authentic; `nil` when the file cannot
    /// be opened or read now.
    @concurrent
    private static func read(spool: SpoolStorage, note: UUID, keys: MasterKeys) async -> Audio? {
        let file = spool.file(for: note, track: .mic)
        guard let reader = try? SpoolReader(file: file, meeting: note, track: .mic, keys: keys) else { return nil }
        var samples: [Int16] = []
        do {
            while let frame = try reader.nextSamples() { samples += frame }
        } catch SpoolError.ioFailure {
            return nil
        } catch {
            return Audio(samples: samples, complete: false)
        }
        return Audio(samples: samples, complete: reader.endState == .complete)
    }
}
