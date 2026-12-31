#if DEBUG
import Foundation
import Synchronization

/// DEBUG only: what a `--qa` run records instead of the microphone and the system audio (issue: QA mode must never
/// open the tester's microphone). Meetings and voice notes use it as soon as their `qaAudio` setting is set, which
/// every `--qa` run does; `RealAudioGuard` backs it up where the real audio objects are created. Not a contract.

/// A track that plays a 16 kHz mono WAV file (`--qa-meeting-mic-wav`, `--qa-meeting-system-wav`, `--qa-voice-wav`)
/// in real time (so two tracks stay on one timeline) and then silence until `stop()`, or just silence when there is no
/// file. The stream never ends by itself: a recording takes a stream that ends for a lost input, and `MeetingSession`
/// would start it again, which would replay the file. An unreadable file makes `start` throw, so the recording says it
/// could not start instead of silently recording nothing.
public final class QAAudioSource: AudioInput, Sendable {
    private let file: URL?
    private let chunkSamples: Int
    private let fileChunkDelay: Duration
    private let silenceChunkDelay: Duration
    private let task = Mutex<Task<Void, Never>?>(nil)

    public init(
        file: URL?, chunkSamples: Int = AudioFormat.sampleRate / 10, fileChunkDelay: Duration = .milliseconds(100),
        silenceChunkDelay: Duration = .milliseconds(100)
    ) {
        self.file = file
        self.chunkSamples = max(1, chunkSamples)
        self.fileChunkDelay = fileChunkDelay
        self.silenceChunkDelay = silenceChunkDelay
    }

    /// The file this track plays, `nil` for a silent one (tests read it).
    public var playedFile: URL? { file }

    public func start(onLevel: @escaping @Sendable (Float) -> Void) async throws -> AsyncStream<[Float]> {
        let samples = try file.map { try WAVFile.samples(from: Data(contentsOf: $0)) } ?? []
        let (stream, continuation) = AsyncStream<[Float]>.makeStream(bufferingPolicy: .unbounded)
        let size = chunkSamples
        let fileDelay = fileChunkDelay
        let silenceDelay = silenceChunkDelay
        let running = Task {
            var index = 0
            while index < samples.count, !Task.isCancelled {
                let chunk = Array(samples[index..<min(index + size, samples.count)])
                onLevel(MicrophoneCapture.level(of: chunk))
                continuation.yield(chunk)
                index += size
                try? await Task.sleep(for: fileDelay)
            }
            let silence = [Float](repeating: 0, count: size)
            while !Task.isCancelled {
                onLevel(0)
                continuation.yield(silence)
                try? await Task.sleep(for: silenceDelay)
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in running.cancel() }
        task.withLock {
            $0?.cancel()
            $0 = running
        }
        return stream
    }

    public func stop() async {
        task.withLock {
            $0?.cancel()
            $0 = nil
        }
    }
}

/// The microphone permission as a QA run sees it: granted, never asked, so the QA bundle shows no system prompt.
public struct QAGrantedAuthorizer: MicrophoneAuthorizer {
    public init() {}
    public func status() -> MicrophoneAccess { .granted }
    public func requestAccess() async -> Bool { true }
}
#endif
