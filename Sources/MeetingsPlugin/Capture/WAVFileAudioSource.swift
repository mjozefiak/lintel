import Foundation
import LintelSpeech

/// An `AudioInput` that plays a WAV file back as chunks (as fast as the consumer reads).
final class WAVFileAudioSource: AudioInput, Sendable {
    private let samples: [Float]
    private let chunkSamples: Int

    init(data: Data, chunkSamples: Int = AudioFormat.sampleRate / 10) throws {
        samples = try WAVFile.samples(from: data)
        self.chunkSamples = max(1, chunkSamples)
    }

    convenience init(url: URL, chunkSamples: Int = AudioFormat.sampleRate / 10) throws {
        try self.init(data: Data(contentsOf: url), chunkSamples: chunkSamples)
    }

    func start(onLevel: @escaping @Sendable (Float) -> Void) async throws -> AsyncStream<[Float]> {
        let (stream, continuation) = AsyncStream<[Float]>.makeStream(bufferingPolicy: .unbounded)
        var index = 0
        while index < samples.count {
            let chunk = Array(samples[index..<min(index + chunkSamples, samples.count)])
            onLevel(MicrophoneCapture.level(of: chunk))
            continuation.yield(chunk)
            index += chunkSamples
        }
        continuation.finish()
        return stream
    }

    func stop() async {}
}
