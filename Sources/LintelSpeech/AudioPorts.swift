import Foundation

/// 16 kHz mono `Float32` audio, the format every part of dictation works in.
public enum AudioFormat {
    public static let sampleRate = 16_000
}

/// Where audio comes from: the microphone in the app, a prepared buffer in tests. Audio exists only in
/// memory.
public protocol AudioInput: Sendable {
    /// Starts capturing. The stream yields chunks of any length until `stop()`, or ends early when the
    /// device disappears. `onLevel` gets a 0...1 loudness for every chunk, for the HUD.
    func start(onLevel: @escaping @Sendable (Float) -> Void) async throws -> AsyncStream<[Float]>
    func stop() async
}

/// Asks for the microphone, which happens only when the user presses the shortcut (Lintel never asks by
/// itself).
public protocol MicrophoneAuthorizer: Sendable {
    func status() -> MicrophoneAccess
    /// Shows the system prompt when the answer is not known yet. Returns whether access was granted.
    func requestAccess() async -> Bool
}

public enum MicrophoneAccess: Equatable, Sendable {
    case granted
    case denied
    case notDetermined
}

/// One piece of transcribed speech.
public struct TranscriptSegment: Equatable, Sendable {
    public let text: String
    /// Whisper's own doubt about the decoding, for the language repair (spec 2026-11-23-automatic-language-
    /// detection): the highest no-speech probability of the decoded windows. `nil` for Parakeet.
    public let noSpeechProb: Float?
    /// Whisper's mean log probability of the decoded windows. `nil` for Parakeet.
    public let avgLogProb: Float?

    public init(text: String, noSpeechProb: Float? = nil, avgLogProb: Float? = nil) {
        self.text = text
        self.noSpeechProb = noSpeechProb
        self.avgLogProb = avgLogProb
    }
}

/// The speech to text model. Implementations load from a folder `ModelManager` vouches for and never
/// download anything themselves.
public protocol SpeechEngine: Sendable {
    var isLoaded: Bool { get async }
    func load(modelFolder: URL) async throws
    func transcribe(_ samples: [Float]) async throws -> TranscriptSegment
    /// Transcribes with what this one request asks for (a script hint, a language). There is no default: every
    /// engine, and every engine that wraps another, implements it, so the options of a request can never be lost
    /// on the way to the model.
    func transcribe(_ samples: [Float], options: SpeechRequestOptions) async throws -> TranscriptSegment
    func unload() async
}

public struct VADEvent: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case speechStart
        case speechEnd
    }

    public let kind: Kind
    /// Sample index counted from the first sample of the session.
    public let sampleIndex: Int

    public init(kind: Kind, sampleIndex: Int) {
        self.kind = kind
        self.sampleIndex = sampleIndex
    }
}

/// Finds where speech starts and ends in a live stream. One instance per recording.
public protocol VoiceActivityDetector: Sendable {
    /// Feeds samples of any length and returns the boundaries found so far.
    func process(_ samples: [Float]) async throws -> [VADEvent]

    /// The speech probabilities (0...1, one per 256 ms chunk) computed since the last call, oldest first; they
    /// are only kept when the detector was asked to record them. A detector that has none returns `[]`.
    func drainProbabilities() async -> [Float]

    /// Whether the model is not loaded yet, so that no answer can be expected. Read while `process` runs, so it
    /// must not wait for it.
    var isLoading: Bool { get }
}

extension VoiceActivityDetector {
    public func drainProbabilities() async -> [Float] { [] }
    public var isLoading: Bool { false }
}

/// The recording's samples in memory, dropping what has been handed to the engine. Indexes are counted from
/// the first sample of the session and never shift. A stretch of silence put in with `appendSilence` is kept as
/// its length only, so the time a microphone was missing costs no memory however long it was.
public struct SampleStore {
    /// A stretch of what is held: its samples, or `nil` for silence.
    private struct Run {
        var count: Int
        var samples: [Float]?
    }

    public private(set) var base = 0
    private var runs: [Run] = []
    /// Samples still held, silence included.
    public private(set) var heldCount = 0

    public init() {}

    /// Samples received so far, including those already dropped.
    public var count: Int { base + heldCount }

    public mutating func append(_ chunk: [Float]) {
        guard !chunk.isEmpty else { return }
        heldCount += chunk.count
        if let last = runs.indices.last, runs[last].samples != nil {
            runs[last].count += chunk.count
            runs[last].samples?.append(contentsOf: chunk)
        } else {
            runs.append(Run(count: chunk.count, samples: chunk))
        }
    }

    public mutating func appendSilence(_ length: Int) {
        guard length > 0 else { return }
        heldCount += length
        if let last = runs.indices.last, runs[last].samples == nil {
            runs[last].count += length
        } else {
            runs.append(Run(count: length, samples: nil))
        }
    }

    /// The samples of `range`, clamped to what is still held.
    public func slice(_ range: Range<Int>) -> [Float] {
        let lower = max(range.lowerBound, base)
        let upper = min(range.upperBound, count)
        guard lower < upper else { return [] }
        var result: [Float] = []
        result.reserveCapacity(upper - lower)
        var start = base
        for run in runs where start < upper {
            let from = max(lower, start)
            let to = min(upper, start + run.count)
            if from < to {
                if let samples = run.samples {
                    result.append(contentsOf: samples[(from - start)..<(to - start)])
                } else {
                    result.append(contentsOf: repeatElement(0, count: to - from))
                }
            }
            start += run.count
        }
        return result
    }

    /// Drops everything before `index`.
    public mutating func discard(before index: Int) {
        var drop = min(max(index - base, 0), heldCount)
        base += drop
        heldCount -= drop
        while drop > 0 {
            if runs[0].count <= drop {
                drop -= runs.removeFirst().count
            } else {
                runs[0].count -= drop
                runs[0].samples?.removeFirst(drop)
                drop = 0
            }
        }
    }
}
