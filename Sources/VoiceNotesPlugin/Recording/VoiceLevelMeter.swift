import Foundation
import LintelSpeech

/// The loudness of a recording in buckets of 100 ms: the player's waveform, the level of the pill and the "the level
/// never left the noise floor" half of "nothing heard".
struct VoiceLevelMeter: Sendable {
    static let bucketSamples = AudioFormat.sampleRate * VoiceWaveform.bucketMs / 1000
    /// -50 dBFS on the scale of `MicrophoneCapture.level`: room noise stays under it, quiet speech does not.
    static let noiseFloor: Float = 10 / 60

    private var pending: [Float] = []
    /// One byte per bucket, `level × 255`.
    private(set) var peaks: [UInt8] = []
    private(set) var level: Float = 0
    private(set) var loudest: Float = 0

    var stayedAtNoiseFloor: Bool { loudest <= Self.noiseFloor }

    mutating func add(_ samples: [Float]) {
        pending.append(contentsOf: samples)
        while pending.count >= Self.bucketSamples {
            close(Array(pending.prefix(Self.bucketSamples)))
            pending.removeFirst(Self.bucketSamples)
        }
    }

    /// The last, shorter bucket.
    mutating func finish() {
        guard !pending.isEmpty else { return }
        close(pending)
        pending = []
    }

    private mutating func close(_ bucket: [Float]) {
        let value = MicrophoneCapture.level(of: bucket)
        level = value.isFinite ? value : 0
        loudest = max(loudest, level)
        peaks.append(UInt8((level * 255).rounded()))
    }
}
