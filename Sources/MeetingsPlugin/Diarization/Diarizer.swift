import Darwin
import Foundation
import LintelAudio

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
    /// The machine had less free memory than the budget requires for the track's length before the run.
    case insufficientMemory
    /// One track (all attempts of its retry included) ran past its time limit,
    /// `DiarizationBudget.requiredTimeLimit(forTrackDuration:)` (4× the measured time for the track's length);
    /// `maximumProcessingDuration` is only the test override (`nil` in the app).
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
/// **Temporary values.** Every number in `DiarizationBudget` — the 3-hour maximum, the measurement table
/// below, the 1.5× memory and 4× time multipliers and the 213 s time minimum — is temporary: measured
/// 2026-12-19 on one Apple M4 Max (128 GB) with synthetic 4-speaker English speech, `DiarizationBenchmarks`
/// (debug build, `swift test --skip-build`), one run per length. Other Macs and real meetings are **NOT**
/// measured; see `docs/perf.md`, "Meeting diarization", and re-measure before treating them as final. A
/// track over `maximumDuration` or over the samples for it, a machine with less free memory than the
/// requirement for the track's length (none below the shortest measured track), or a track that runs past
/// the time limit falls back to the channel labels instead of risking the process.
struct DiarizationBudget: Equatable, Sendable {
    /// The longest meeting Lintel supports: 3 hours of one track (temporary).
    static let maximumDuration: Duration = .seconds(3 * 60 * 60)

    /// One measured row of the temporary table: a track of `minutes` measured on the synthetic 3 h file.
    struct Measurement: Equatable, Sendable {
        let minutes: Int
        /// Peak resident memory of the whole process (`/usr/bin/time -l`), bytes.
        let peakBytes: UInt64
        /// Wall time around `FluidDiarizer.diarize` (includes loading the models), seconds.
        let elapsedSeconds: Double
    }

    /// Temporary table, measured 2026-12-19 on one Apple M4 Max with synthetic English (one run per length).
    static let measurements: [Measurement] = [
        Measurement(minutes: 30, peakBytes: 659_800_064, elapsedSeconds: 53.1),
        Measurement(minutes: 60, peakBytes: 941_424_640, elapsedSeconds: 90.1),
        Measurement(minutes: 90, peakBytes: 1_079_721_984, elapsedSeconds: 138.3),
        Measurement(minutes: 120, peakBytes: 1_380_745_216, elapsedSeconds: 195.2),
        Measurement(minutes: 180, peakBytes: 1_731_821_568, elapsedSeconds: 314.4),
    ]

    /// Free memory required before diarization: 1.5× the measured peak for the track's length (temporary:
    /// one M4 Max, synthetic English).
    static let memoryMultiplier = 1.5

    /// Wall-clock limit: 4× the measured time for the track's length (temporary: one M4 Max, synthetic
    /// English). 4× bounds a slow run, not a slower Mac; the limit does not end a real hang
    /// (`MeetingFinalizer.withTimeLimit` cancels the work and waits for it to finish).
    static let timeMultiplier = 4.0

    /// Wall-clock limit for tracks shorter than the shortest measured row (30 min): 4 × 53.1 s rounded up =
    /// 213 s, which covers loading the models (the 30-minute elapsed time includes it). Temporary: one M4
    /// Max, synthetic English.
    static let minimumProcessingTimeLimit: Duration = .seconds(213)

    static let defaultMaximumSamples = Int(maximumDuration.components.seconds) * SpoolFormat.sampleRate

    /// The free memory required for the longest supported track (3 h): 1.5 × 1 731 821 568 B =
    /// 2 597 732 352 B (2 477.4 MiB), temporary.
    static let defaultMinimumAvailableMemoryBytes: UInt64 = measuredMemoryRequirement(
        forTrackDuration: maximumDuration)

    /// The wall-clock limit for the longest supported track (3 h): 4 × 314.4 s rounded up = 1258 s,
    /// temporary; time while the Mac sleeps does not count (`Clock.suspending`).
    static let defaultProcessingTimeLimit: Duration = measuredTimeLimit(forTrackDuration: maximumDuration)

    var maximumSamplesPerTrack: Int
    /// Fixed free memory required for every track, whatever its length (tests inject a small value); `nil`
    /// uses the requirement for the track's length from the measured table.
    var minimumAvailableMemoryBytes: UInt64?
    /// Fixed wall-clock limit for every track, whatever its length (tests inject a small value); `nil` uses
    /// the limit for the track's length from the measured table.
    var maximumProcessingDuration: Duration?

    init(
        maximumSamplesPerTrack: Int = Self.defaultMaximumSamples,
        minimumAvailableMemoryBytes: UInt64? = nil,
        maximumProcessingDuration: Duration? = nil
    ) {
        self.maximumSamplesPerTrack = max(0, maximumSamplesPerTrack)
        self.minimumAvailableMemoryBytes = minimumAvailableMemoryBytes
        self.maximumProcessingDuration = maximumProcessingDuration
    }

    /// Free memory required before a track of `duration` is diarized: the fixed value when one was injected,
    /// else `measuredMemoryRequirement(forTrackDuration:)`.
    func requiredMemoryBytes(forTrackDuration duration: Duration) -> UInt64 {
        minimumAvailableMemoryBytes ?? Self.measuredMemoryRequirement(forTrackDuration: duration)
    }

    /// Wall-clock limit for a track of `duration`, every attempt of the retry included: the fixed value when
    /// one was injected, else `measuredTimeLimit(forTrackDuration:)`.
    func requiredTimeLimit(forTrackDuration duration: Duration) -> Duration {
        maximumProcessingDuration ?? Self.measuredTimeLimit(forTrackDuration: duration)
    }

    /// 1.5 × the measured peak for a track of `duration`, linearly interpolated between the measured rows
    /// and held at the 3-hour row above. Below the shortest measured track (30 min) there is no measurement
    /// and no requirement (0): before LIN-119 there was no free-memory check, so a short meeting must not be
    /// refused where it would have run before. At 3 hours this is exactly `defaultMinimumAvailableMemoryBytes`.
    static func measuredMemoryRequirement(forTrackDuration duration: Duration) -> UInt64 {
        guard let bracket = bracket(forTrackDuration: duration) else { return 0 }
        let low = Double(bracket.low.peakBytes)
        let high = Double(bracket.high.peakBytes)
        let peak = low + (high - low) * bracket.fraction
        return UInt64((peak * memoryMultiplier).rounded(.up))
    }

    /// 4 × the measured time for a track of `duration`, linearly interpolated between the measured rows and
    /// held at the 3-hour row above, rounded up to whole seconds and never below
    /// `minimumProcessingTimeLimit` (tracks shorter than the 30-minute row use that minimum). At 3 hours this
    /// is exactly `defaultProcessingTimeLimit`.
    static func measuredTimeLimit(forTrackDuration duration: Duration) -> Duration {
        guard let bracket = bracket(forTrackDuration: duration) else {
            return minimumProcessingTimeLimit
        }
        let elapsed =
            bracket.low.elapsedSeconds
            + (bracket.high.elapsedSeconds - bracket.low.elapsedSeconds) * bracket.fraction
        let seconds = Duration.seconds(UInt64((elapsed * timeMultiplier).rounded(.up)))
        return max(minimumProcessingTimeLimit, seconds)
    }

    private struct Bracket {
        let low: Measurement
        let high: Measurement
        let fraction: Double
    }

    /// The measured rows around `duration` and the fraction between them; clamped to the last row above the
    /// longest measured track; `nil` below the shortest measured row (30 min).
    private static func bracket(forTrackDuration duration: Duration) -> Bracket? {
        let components = duration.components
        let seconds = Double(components.seconds) + Double(components.attoseconds) / 1e18
        guard let first = measurements.first, let last = measurements.last else { return nil }
        if seconds < Double(first.minutes) * 60 { return nil }
        if seconds >= Double(last.minutes) * 60 { return Bracket(low: last, high: last, fraction: 0) }
        for index in 0..<max(0, measurements.count - 1) {
            let low = measurements[index]
            let high = measurements[index + 1]
            let lowSeconds = Double(low.minutes) * 60
            let highSeconds = Double(high.minutes) * 60
            if seconds < highSeconds {
                return Bracket(low: low, high: high, fraction: (seconds - lowSeconds) / (highSeconds - lowSeconds))
            }
        }
        return Bracket(low: last, high: last, fraction: 0)
    }
}

/// What the machine currently has available for new allocations: free and inactive pages, the numbers
/// `vm_stat` reports for them. Speculative pages are not added: `mach/vm_statistics.h` counts them already in
/// `free_count`. A failed read answers 0, so the caller skips diarization instead of starting without knowing
/// whether the memory is there.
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
        return availableBytes(from: statistics)
    }

    /// The pages the machine can hand out: `free_count` already includes the speculative pages.
    static func availableBytes(from statistics: vm_statistics64) -> UInt64 {
        let pages = UInt64(statistics.free_count) + UInt64(statistics.inactive_count)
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
