import Darwin
import Foundation

/// One stretch of one speaker on one track, as the diarizer reports it. `cluster` is only meaningful inside
/// its own track (two tracks are diarized separately, so "S1" of the microphone is not "S1" of the system track).
struct DiarizedSpan: Equatable, Sendable {
    let cluster: String
    let startMs: Int
    let endMs: Int
}

enum DiarizationError: Error, Equatable {
    /// The track holds more samples than the memory budget allows; diarization is skipped for the meeting.
    case overBudget(maximumSamples: Int)
    /// The model folder is missing a file or a model could not be opened. Nothing is downloaded to repair it.
    case modelsUnavailable
    /// The machine had less free memory than `DiarizationBudget.minimumAvailableMemoryBytes` before the run.
    case insufficientMemory
    /// One track took longer than `DiarizationBudget.maximumProcessingDuration`.
    case timedOut
    case failed
}

/// The longest track a diarization run accepts, and so what its memory use is bounded by.
///
/// FluidAudio's offline pipeline reads its input at random positions (windows overlap and embeddings are taken
/// from spans), so a sequential stream cannot feed it; the samples of **one track at a time** are held in
/// memory as 16-bit integers (2 bytes a sample, half of the `Float32` an array source would need). The samples
/// are the smaller part, though: the clustering (AHC and VBx) works on the embeddings of the whole track,
/// about one per two seconds per slot, and its distance matrices grow roughly with the square of that number.
/// The budget is therefore a **duration**, not a sample count, and the measured limits below cover the longest
/// meeting Lintel supports (3 hours): `docs/perf.md`, "Meeting diarization".
///
/// The values are derived from the measurements of 2026-12-19 on an Apple M4 Max (128 GB), synthetic 4-speaker
/// WAV, `DiarizationBenchmarks` (debug build, `swift test --skip-build`): see `docs/perf.md` for the table, the
/// formula and what was not measured. A track longer than the limit, a machine with less free memory than the
/// limit, or a track that runs past the time limit falls back to the channel labels instead of risking the
/// process.
struct DiarizationBudget: Equatable, Sendable {
    /// The longest meeting Lintel supports: 3 hours of one track.
    static let maximumDuration: Duration = .seconds(3 * 60 * 60)

    static let defaultMaximumSamples = Int(maximumDuration.components.seconds) * SpoolFormat.sampleRate

    /// Free memory required before a track starts: the measured 3 h peak resident memory (1,731,821,568 bytes =
    /// 1,651.6 MiB, `docs/perf.md`) times 1.5 = 2,597,732,352 bytes (2,477.4 MiB). Checked against
    /// `DiarizationMemory.availableBytes()` before the models are loaded.
    static let defaultMinimumAvailableMemoryBytes: UInt64 = 2_597_732_352

    /// Wall-clock limit for one track: the measured 3 h time (314.4 s, `docs/perf.md`) doubled and rounded up:
    /// 629 s. The diarizer is cancelled when it passes.
    static let defaultProcessingTimeLimit: Duration = .seconds(629)

    var maximumSamplesPerTrack: Int
    var minimumAvailableMemoryBytes: UInt64
    var maximumProcessingDuration: Duration

    init(
        maximumSamplesPerTrack: Int = Self.defaultMaximumSamples,
        minimumAvailableMemoryBytes: UInt64 = Self.defaultMinimumAvailableMemoryBytes,
        maximumProcessingDuration: Duration = Self.defaultProcessingTimeLimit
    ) {
        self.maximumSamplesPerTrack = max(0, maximumSamplesPerTrack)
        self.minimumAvailableMemoryBytes = minimumAvailableMemoryBytes
        self.maximumProcessingDuration = maximumProcessingDuration
    }
}

/// What the machine currently has available for new allocations: free, inactive and speculative pages, the
/// numbers `vm_stat` reports as available. A failed read answers 0, so the caller skips diarization instead of
/// starting without knowing whether the memory is there.
enum DiarizationMemory {
    static func availableBytes() -> UInt64 {
        var statistics = vm_statistics64()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &statistics) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        let pages =
            UInt64(statistics.free_count) + UInt64(statistics.inactive_count) + UInt64(statistics.speculative_count)
        return pages * UInt64(getpagesize())
    }
}

/// A speaker diarizer for one track at a time. An implementation may hold large model state while it works;
/// `release()` frees it, and the finalizer calls it right after the last track (also on failure).
protocol Diarizer: Sendable {
    /// Written to `meeting.diarization_model_id`.
    var modelID: String { get }

    /// Speaker spans of the whole track. Throws `overBudget` when the track has more than `maximumSamples`
    /// samples, before it holds more than that in memory.
    func diarize(_ source: any AudioSampleSource, maximumSamples: Int) async throws -> [DiarizedSpan]

    func release() async
}

/// The samples of one track in memory as `Int16`, read from an `AudioSampleSource` (the decrypting
/// `SpoolReader`): no plaintext file exists at any point.
struct DiarizationAudioBuffer: Sendable {
    let samples: [Int16]

    /// Reads the whole source. Throws `overBudget` as soon as a chunk would take the buffer past `maximumSamples`
    /// and `CancellationError` between chunks when the task is cancelled. Blocking: call it through
    /// `readOffTheCaller` from async code.
    static func read(from source: any AudioSampleSource, maximumSamples: Int) throws -> DiarizationAudioBuffer {
        var samples: [Int16] = []
        while let chunk = try source.nextChunk() {
            try Task.checkCancellation()
            if samples.count + chunk.count > maximumSamples {
                throw DiarizationError.overBudget(maximumSamples: maximumSamples)
            }
            // Appended without `reserveCapacity` per chunk: that would copy the array on every chunk; the
            // geometric growth of `append` keeps the copying linear.
            for value in chunk {
                samples.append(Int16(max(-32_768, min(32_767, (value * 32_768).rounded()))))
            }
        }
        try Task.checkCancellation()
        return DiarizationAudioBuffer(samples: samples)
    }

    /// `read` on the global executor, so that the blocking read and decryption of a long spool never occupy
    /// the caller's actor. Cancellation of the calling task reaches the loop (same task).
    @concurrent
    static func readOffTheCaller(from source: any AudioSampleSource, maximumSamples: Int) async throws
        -> DiarizationAudioBuffer
    {
        try read(from: source, maximumSamples: maximumSamples)
    }

    var durationMs: Int { samples.count * 1_000 / SpoolFormat.sampleRate }
}
