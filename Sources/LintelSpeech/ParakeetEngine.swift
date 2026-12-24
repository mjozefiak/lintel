import CoreML
import FluidAudio
import Foundation
import Synchronization

/// Parakeet Ultra through FluidAudio. Loads only from the folder `ModelManager` gives it (`loadLocal` never
/// touches the network), and keeps the model in memory until `unload()`.
public actor ParakeetEngine: SpeechEngine {
    public enum EngineError: Error {
        case notLoaded
    }

    private var manager: AsrManager?
    private let language: @Sendable () -> String?

    /// - Parameter language: `pl` or `en`, read for a request without a script hint; `nil` (the default, and what
    ///   both plugins use since they send a hint per request) sends no hint. The hint limits the decoder's script, not the language (it keeps Cyrillic out of Polish
    ///   speech; it does not stop Latin-script English), see `ParakeetLanguage`.
    public init(language: @escaping @Sendable () -> String? = { nil }) {
        self.language = language
    }

    public var isLoaded: Bool { manager != nil }

    /// The script hint the next segment is decoded with.
    var languageHint: Language? { ParakeetLanguage.hint(for: language()) }

    public func load(modelFolder: URL) async throws {
        let models = try AsrModels.loadLocal(from: modelFolder, version: .ultra)
        manager = AsrManager(config: .default, models: models)
    }

    public func transcribe(_ samples: [Float]) async throws -> TranscriptSegment {
        try await transcribe(samples, options: .none)
    }

    /// The hint of this request: the request's own when it has one, else the engine's default (the language
    /// closure it was built with). Per request, never remembered: the engine is shared between leases.
    static func hint(for options: SpeechRequestOptions, default fallback: Language?) -> Language? {
        options.scriptHint?.fluidAudioLanguage ?? fallback
    }

    public func transcribe(_ samples: [Float], options: SpeechRequestOptions) async throws -> TranscriptSegment {
        guard let manager else { throw EngineError.notLoaded }
        // The model needs a minimum of audio; very short utterances are padded with silence.
        let minimum = ASRConstants.minimumRequiredSamples(forSampleRate: AudioFormat.sampleRate)
        let padded =
            samples.count >= minimum ? samples : samples + [Float](repeating: 0, count: minimum - samples.count)
        var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        let result = try await manager.transcribe(
            padded, decoderState: &state, language: Self.hint(for: options, default: languageHint))
        return TranscriptSegment(text: result.text)
    }

    public func unload() async {
        await manager?.cleanup()
        manager = nil
    }
}

/// Maps the language codes of Settings to FluidAudio's script hint for Parakeet TDT v3 (issues #132, #210).
///
/// The hint only replaces a non-Latin top token with the best Latin one, so it is sent ONLY when every configured
/// language is known to this table and written in the Latin script. An unknown code, a language in another
/// script, an empty list ("auto") or a mix with any of those sends no hint, so speech in Cyrillic or Greek keeps
/// its own script. A new language the app supports must be added to `scripts` (and its test) to get a hint.
public enum ParakeetLanguage {
    enum Script: Equatable { case latin, other }

    /// The languages the app offers for meetings, with the script each is written in.
    static let scripts: [String: Script] = ["pl": .latin, "en": .latin]

    public static func hint(for code: String?) -> Language? {
        guard let code else { return nil }
        return hint(for: [code])
    }

    public static func hint(for codes: [String]) -> Language? {
        guard !codes.isEmpty, codes.allSatisfy({ scripts[$0] == .latin }) else { return nil }
        return codes.contains("pl") ? .polish : .english
    }
}

/// The knobs of Silero's streaming segmentation. `standard` is FluidAudio's default and what dictation uses.
///
/// A chunk (256 ms) with a probability of at least `entryThreshold` opens speech; speech ends after
/// `minSilence` of chunks below `entryThreshold - exitOffset`. `padding` widens both boundaries. Chunks in
/// between neither continue nor end the speech, so a soft tail can be cut: the meeting recorder sends a short
/// pre-roll and post-roll to the engine with every segment (`MeetingSessionLimits`).
public struct VADTuning: Equatable, Sendable {
    public var entryThreshold: Float
    public var exitOffset: Float
    public var minSilence: TimeInterval
    public var padding: TimeInterval

    public static let standard = VADTuning(entryThreshold: 0.85, exitOffset: 0.15, minSilence: 0.75, padding: 0.1)

    public init(entryThreshold: Float, exitOffset: Float, minSilence: TimeInterval, padding: TimeInterval) {
        self.entryThreshold = entryThreshold
        self.exitOffset = exitOffset
        self.minSilence = minSilence
        self.padding = padding
    }
}

/// Silero voice activity detection through FluidAudio, fed in the 4096-sample (256 ms) chunks its model takes.
public actor SileroVAD: VoiceActivityDetector {
    private let manager: VadManager
    private var state: VadStreamState
    private var pending: [Float] = []
    private let segmentation: VadSegmentationConfig
    private let recordsProbabilities: Bool
    private var probabilities: [Float] = []

    /// - Parameters:
    ///   - modelFolder: the `.mlmodelc` folder of the Silero model inside the model package.
    ///   - tuning: the thresholds and times of the segmentation (the default is FluidAudio's own).
    ///   - recordsProbabilities: keep the probability of every chunk until `drainProbabilities()` (the meeting
    ///     recorder counts near misses with it; leave it off when nobody drains).
    public init(modelFolder: URL, tuning: VADTuning = .standard, recordsProbabilities: Bool = false) throws {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuOnly
        let model = try MLModel(contentsOf: modelFolder, configuration: configuration)
        let manager = VadManager(config: VadConfig(defaultThreshold: tuning.entryThreshold), vadModel: model)
        self.manager = manager
        self.state = VadStreamState.initial()
        self.segmentation = VadSegmentationConfig(
            // Unused when streaming; FluidAudio asserts that the padding does not exceed it.
            minSpeechDuration: max(0.15, tuning.padding),
            minSilenceDuration: tuning.minSilence, speechPadding: tuning.padding,
            negativeThresholdOffset: tuning.exitOffset)
        self.recordsProbabilities = recordsProbabilities
    }

    public func process(_ samples: [Float]) async throws -> [VADEvent] {
        pending.append(contentsOf: samples)
        var events: [VADEvent] = []
        while pending.count >= VadManager.chunkSize {
            let chunk = Array(pending.prefix(VadManager.chunkSize))
            pending.removeFirst(VadManager.chunkSize)
            let result = try await manager.processStreamingChunk(chunk, state: state, config: segmentation)
            state = result.state
            if recordsProbabilities { probabilities.append(result.probability) }
            if let event = result.event {
                events.append(VADEvent(kind: event.isStart ? .speechStart : .speechEnd, sampleIndex: event.sampleIndex))
            }
        }
        return events
    }

    public func drainProbabilities() async -> [Float] {
        defer { probabilities.removeAll(keepingCapacity: true) }
        return probabilities
    }
}

/// Creates the Silero detector when the first audio arrives, so a missing VAD file fails the recording and not
/// the plugin.
public actor LazyVAD: VoiceActivityDetector {
    private let modelFolder: URL
    private let tuning: VADTuning
    private let recordsProbabilities: Bool
    private var detector: SileroVAD?
    private nonisolated let loaded = Mutex(false)

    public nonisolated var isLoading: Bool { !loaded.withLock { $0 } }

    public init(modelFolder: URL, tuning: VADTuning = .standard, recordsProbabilities: Bool = false) {
        self.modelFolder = modelFolder
        self.tuning = tuning
        self.recordsProbabilities = recordsProbabilities
    }

    public func process(_ samples: [Float]) async throws -> [VADEvent] {
        if detector == nil {
            detector = try SileroVAD(
                modelFolder: modelFolder, tuning: tuning, recordsProbabilities: recordsProbabilities)
            loaded.withLock { $0 = true }
        }
        return try await detector?.process(samples) ?? []
    }

    public func drainProbabilities() async -> [Float] {
        await detector?.drainProbabilities() ?? []
    }
}
