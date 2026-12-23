import Foundation
import LintelSpeech

/// The pieces of a recording that go to the speech model: what the voice activity detector calls speech, a little
/// widened, never longer than 14 s and never twice.
enum VoiceSegments {
    static let longest = 14 * AudioFormat.sampleRate
    /// Added before and after detected speech, so the edge of a word is not lost (as in meetings, issue #135).
    static let preRoll = AudioFormat.sampleRate * 3 / 10
    static let postRoll = AudioFormat.sampleRate / 5
    /// The thresholds of meetings: FluidAudio's defaults miss quiet speech (issue #135).
    static let tuning = VADTuning(entryThreshold: 0.5, exitOffset: 0.15, minSilence: 0.75, padding: 0.1)

    static func ranges(in samples: [Int16], detector: any VoiceActivityDetector) async throws -> [Range<Int>] {
        var events: [VADEvent] = []
        var start = 0
        while start < samples.count {
            let end = min(samples.count, start + AudioFormat.sampleRate)
            events += try await detector.process(floats(samples[start..<end]))
            start = end
        }
        // Silence after the end, so the last chunk is judged and the last speech is closed.
        events += try await detector.process([Float](repeating: 0, count: AudioFormat.sampleRate))
        var speech: [Range<Int>] = []
        var opened: Int?
        for event in events {
            let index = min(max(0, event.sampleIndex), samples.count)
            switch event.kind {
            case .speechStart:
                if opened == nil { opened = index }
            case .speechEnd:
                if let from = opened, index > from { speech.append(from..<index) }
                opened = nil
            }
        }
        if let from = opened, samples.count > from { speech.append(from..<samples.count) }
        return pieces(of: speech, count: samples.count)
    }

    static func pieces(of speech: [Range<Int>], count: Int) -> [Range<Int>] {
        var pieces: [Range<Int>] = []
        var sent = 0
        for range in speech {
            var lower = max(sent, range.lowerBound - preRoll)
            let upper = min(count, range.upperBound + postRoll)
            while upper - lower > longest {
                pieces.append(lower..<(lower + longest))
                lower += longest
            }
            if upper > lower { pieces.append(lower..<upper) }
            sent = max(sent, upper)
        }
        return pieces
    }

    static func floats(_ samples: ArraySlice<Int16>) -> [Float] {
        samples.map { Float($0) / 32768 }
    }
}
