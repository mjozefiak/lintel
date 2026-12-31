import Foundation
import LintelAudio
import LintelSpeech
import Testing

@testable import MeetingsPlugin

/// Local only, off by default (like the other benchmarks): the real Community-1 models on a real recording.
/// Runs the offline pipeline over a 16 kHz mono WAV, prints the wall time, the number of speakers and the
/// resident memory before and after, and checks that the models were released. Run it with the network off
/// to confirm nothing is fetched. The result goes into `docs/perf.md`.
///
/// The WAV is streamed from disk in 2 s chunks, as the app streams the decrypting spool reader, so the
/// measurement does not include an in-memory copy of the whole track: the only full copy is the `[Int16]`
/// buffer `FluidDiarizer` keeps (2 bytes a sample).
///
/// `LINTEL_DIARIZATION_MODEL_FOLDER=<Models>/diarization-community-1 LINTEL_DIARIZATION_BENCH_AUDIO=meeting.wav swift test --filter DiarizationBenchmarks`
/// For peak memory wrap it in `/usr/bin/time -l` (the benchmark prints resident bytes before, during and after).
@Suite(
    .serialized,
    .enabled(
        if: ProcessInfo.processInfo.environment["LINTEL_DIARIZATION_MODEL_FOLDER"] != nil
            && ProcessInfo.processInfo.environment["LINTEL_DIARIZATION_BENCH_AUDIO"] != nil))
struct DiarizationBenchmarks {
    private static func residentBytes() -> Int {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int(info.resident_size) : 0
    }

    @Test func diarizesARealRecording() async throws {
        let environment = ProcessInfo.processInfo.environment
        let folder = URL(
            filePath: try #require(environment["LINTEL_DIARIZATION_MODEL_FOLDER"]), directoryHint: .isDirectory)
        let audio = URL(filePath: try #require(environment["LINTEL_DIARIZATION_BENCH_AUDIO"]))
        let source = try WAVStreamSource(url: audio, chunkSamples: 32_000)
        let sampleCount = source.sampleCount

        let diarizer = FluidDiarizer(modelFolder: folder)
        let before = Self.residentBytes()
        let started = Date()
        let spans = try await diarizer.diarize(source, maximumSamples: sampleCount)
        let elapsed = Date().timeIntervalSince(started)
        let during = Self.residentBytes()
        await diarizer.release()
        let after = Self.residentBytes()

        let minutes = Double(sampleCount) / 16_000 / 60
        print(
            "DIARIZATION: \(String(format: "%.1f", minutes)) min of audio in \(String(format: "%.1f", elapsed)) s,"
                + " \(Set(spans.map(\.cluster)).count) speakers, \(spans.count) spans,"
                + " resident MB before/during/after: \(before >> 20)/\(during >> 20)/\(after >> 20)")
        #expect(!spans.isEmpty)
        #expect(await !diarizer.isLoaded)
    }
}

/// Streams a 16 kHz mono 16-bit or 32-bit float WAV from disk in fixed-size chunks: no copy of the whole
/// recording is held in memory (only the one `DiarizationAudioBuffer` the diarizer builds from it).
private final class WAVStreamSource: AudioSampleSource, @unchecked Sendable {
    let sampleRate = 16_000
    let sampleCount: Int
    private let handle: FileHandle
    private let tag: UInt16
    private let bits: UInt16
    private let chunkSamples: Int
    private var remaining: Int
    private var finished = false

    var endState: AudioEndState? { finished ? .complete : nil }

    init(url: URL, chunkSamples: Int) throws {
        handle = try FileHandle(forReadingFrom: url)
        let header = try Self.readHeader(handle)
        guard header.channels == 1, header.rate == UInt32(sampleRate) else {
            throw WAVError.unsupported("need 16 kHz mono, got \(header.rate) Hz x \(header.channels)")
        }
        guard (header.tag == 1 && header.bits == 16) || (header.tag == 3 && header.bits == 32) else {
            throw WAVError.unsupported("format \(header.tag), \(header.bits) bits")
        }
        tag = header.tag
        bits = header.bits
        self.chunkSamples = max(1, chunkSamples)
        let bytesPerSample = Int(header.bits) / 8
        sampleCount = header.dataSize / bytesPerSample
        remaining = sampleCount
        try handle.seek(toOffset: header.dataOffset)
    }

    deinit { try? handle.close() }

    func nextChunk() throws -> [Float]? {
        guard remaining > 0 else {
            finished = true
            return nil
        }
        let count = min(chunkSamples, remaining)
        let bytesPerSample = Int(bits) / 8
        guard let data = try handle.read(upToCount: count * bytesPerSample), data.count == count * bytesPerSample
        else { throw WAVError.notWAV }
        remaining -= count
        if remaining == 0 { finished = true }
        return data.withUnsafeBytes { raw in
            if tag == 1 {
                return (0..<count).map {
                    Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self)))
                        / 32_768
                }
            } else {
                return (0..<count).map {
                    let value = Float(
                        bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self)))
                    return value.isFinite ? value : 0
                }
            }
        }
    }

    private struct Header {
        var tag: UInt16 = 0
        var channels: UInt16 = 0
        var rate: UInt32 = 0
        var bits: UInt16 = 0
        var dataOffset: UInt64 = 0
        var dataSize: Int = 0
    }

    private static func readHeader(_ handle: FileHandle) throws -> Header {
        let riff = try handle.read(upToCount: 12) ?? Data()
        guard riff.count == 12, riff.prefix(4).elementsEqual("RIFF".utf8), riff[8..<12].elementsEqual("WAVE".utf8)
        else { throw WAVError.notWAV }
        var header = Header()
        var hasFormat = false
        while true {
            guard let chunkHeader = try handle.read(upToCount: 8), chunkHeader.count == 8 else {
                throw WAVError.notWAV
            }
            let id = String(decoding: chunkHeader[0..<4], as: UTF8.self)
            let size = Int(
                chunkHeader.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self) }.littleEndian)
            let body = handle.offsetInFile
            if id == "fmt " {
                guard let data = try handle.read(upToCount: min(size, 64)), data.count >= 16 else {
                    throw WAVError.notWAV
                }
                header.tag = data.withUnsafeBytes { $0.loadUnaligned(as: UInt16.self) }.littleEndian
                header.channels =
                    data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 2, as: UInt16.self) }
                    .littleEndian
                header.rate =
                    data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self) }
                    .littleEndian
                header.bits =
                    data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 14, as: UInt16.self) }
                    .littleEndian
                hasFormat = true
                try handle.seek(toOffset: body + UInt64(size) + UInt64(size & 1))
            } else if id == "data" {
                guard hasFormat else { throw WAVError.notWAV }
                header.dataOffset = body
                let fileSize = try handle.seekToEnd()
                header.dataSize = Int(min(UInt64(size), fileSize - body))
                return header
            } else {
                try handle.seek(toOffset: body + UInt64(size) + UInt64(size & 1))
            }
        }
    }
}
