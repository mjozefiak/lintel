import Darwin
import Foundation
import LintelAudio
import LintelSpeech
import Synchronization
import Testing

@testable import MeetingsPlugin

/// Counts every request that reaches a registered `URLProtocol`: any use of `URLSession` (also `.shared`)
/// during a test shows up here. The protocol fails the request, so nothing leaves the machine either way.
final class NetworkTripwire: URLProtocol {
    static let hits = Mutex(0)
    static var count: Int { hits.withLock { $0 } }
    static func reset() { hits.withLock { $0 = 0 } }

    override class func canInit(with request: URLRequest) -> Bool {
        hits.withLock { $0 += 1 }
        return true
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}

/// An `AudioSampleSource` that serves a number of constant chunks and counts how many were read.
final class CountingSource: AudioSampleSource {
    private let chunks: Mutex<(remaining: Int, read: Int)>
    private let chunkSamples: Int
    let sampleRate = 16_000
    var endState: AudioEndState? { chunks.withLock { $0.remaining == 0 ? .complete : nil } }
    var chunksRead: Int { chunks.withLock { $0.read } }

    init(chunks: Int, chunkSamples: Int, value: Float = 0.25) {
        self.chunks = Mutex((chunks, 0))
        self.chunkSamples = chunkSamples
        self.value = value
    }

    private let value: Float

    func nextChunk() throws -> [Float]? {
        let go = chunks.withLock { state -> Bool in
            guard state.remaining > 0 else { return false }
            state.remaining -= 1
            state.read += 1
            return true
        }
        return go ? [Float](repeating: value, count: chunkSamples) : nil
    }
}

@Suite(.serialized) struct DiarizerTests {
    // MARK: Budget

    @Test func theBufferReadsEverythingWithinTheBudgetAsInt16() throws {
        let source = CountingSource(chunks: 4, chunkSamples: 1_000, value: 0.5)
        let buffer = try DiarizationAudioBuffer.read(from: source, maximumSamples: 4_000)
        #expect(buffer.samples.count == 4_000)
        #expect(buffer.samples.allSatisfy { $0 == 16_384 })
        #expect(buffer.durationMs == 250)
    }

    @Test func theBufferStopsReadingAsSoonAsTheBudgetIsExceeded() {
        let source = CountingSource(chunks: 100, chunkSamples: 1_000)
        #expect(throws: DiarizationError.overBudget(maximumSamples: 2_500)) {
            _ = try DiarizationAudioBuffer.read(from: source, maximumSamples: 2_500)
        }
        // Chunks 1 and 2 fit, the third is read and refused; nothing more is decrypted.
        #expect(source.chunksRead == 3)
    }

    @Test func clippingNeverTrapsOnOutOfRangeSamples() throws {
        let loud = CountingSource(chunks: 1, chunkSamples: 4, value: 3)
        #expect(
            try DiarizationAudioBuffer.read(from: loud, maximumSamples: 4).samples == [32_767, 32_767, 32_767, 32_767])
        let quiet = CountingSource(chunks: 1, chunkSamples: 2, value: -3)
        #expect(try DiarizationAudioBuffer.read(from: quiet, maximumSamples: 2).samples == [-32_768, -32_768])
    }

    @Test func theDefaultBudgetCoversThreeHoursWithinMeasuredLimits() {
        // The limits come from the temporary measurement table in docs/perf.md ("Meeting diarization");
        // changing one of these numbers is changing that budget on purpose, together with the table.
        #expect(DiarizationBudget.maximumDuration == .seconds(3 * 60 * 60))
        let budget = DiarizationBudget()
        #expect(budget.maximumSamplesPerTrack == 3 * 60 * 60 * 16_000)
        #expect(budget.maximumSamplesPerTrack == 172_800_000)
        #expect(DiarizationBudget.memoryMultiplier == 1.5)
        #expect(DiarizationBudget.timeMultiplier == 4)
        #expect(DiarizationBudget.minimumProcessingTimeLimit == .seconds(213))
        #expect(DiarizationBudget.defaultMinimumAvailableMemoryBytes == 2_597_732_352)
        #expect(budget.minimumAvailableMemoryBytes == nil)
        #expect(budget.requiredMemoryBytes(forTrackDuration: .seconds(3 * 60 * 60)) == 2_597_732_352)
        #expect(DiarizationBudget.defaultProcessingTimeLimit == .seconds(1258))
        #expect(budget.maximumProcessingDuration == nil)
        #expect(budget.requiredTimeLimit(forTrackDuration: .seconds(3 * 60 * 60)) == .seconds(1258))
        #expect(DiarizationBudget(maximumSamplesPerTrack: -5).maximumSamplesPerTrack == 0)
        #expect(DiarizationBudget(minimumAvailableMemoryBytes: 1).minimumAvailableMemoryBytes == 1)
        #expect(
            DiarizationBudget(minimumAvailableMemoryBytes: 1).requiredMemoryBytes(forTrackDuration: .seconds(60)) == 1)
        #expect(DiarizationBudget(maximumProcessingDuration: .seconds(1)).maximumProcessingDuration == .seconds(1))
        #expect(
            DiarizationBudget(maximumProcessingDuration: .seconds(1)).requiredTimeLimit(forTrackDuration: .seconds(60))
                == .seconds(1))
    }

    @Test func theMemoryRequirementFollowsTheMeasuredTableByTrackLength() {
        // 1.5 × the measured peak of each row in docs/perf.md ("Meeting diarization"): 30, 60, 90, 120, 180 min.
        #expect(
            DiarizationBudget.measurements.map(\.peakBytes) == [
                659_800_064, 941_424_640, 1_079_721_984, 1_380_745_216, 1_731_821_568,
            ])
        #expect(DiarizationBudget.measurements.map(\.elapsedSeconds) == [53.1, 90.1, 138.3, 195.2, 314.4])
        let requirement = DiarizationBudget.measuredMemoryRequirement(forTrackDuration:)
        #expect(requirement(.seconds(30 * 60)) == 989_700_096)
        #expect(requirement(.seconds(60 * 60)) == 1_412_136_960)
        #expect(requirement(.seconds(90 * 60)) == 1_619_582_976)
        #expect(requirement(.seconds(120 * 60)) == 2_071_117_824)
        #expect(requirement(.seconds(180 * 60)) == 2_597_732_352)
        // Linearly interpolated between the rows: 45 min is halfway between the 30 and 60 min peaks, × 1.5.
        #expect(requirement(.seconds(45 * 60)) == 1_200_918_528)
        #expect(requirement(.seconds(150 * 60)) == 2_334_425_088)
        // Below the shortest measured track there is no requirement, as before LIN-119 (no free-memory check);
        // above it the 3-hour row is held.
        #expect(requirement(.seconds(12)) == 0)
        #expect(requirement(.seconds(0)) == 0)
        #expect(requirement(.seconds(29 * 60 + 59)) == 0)
        #expect(requirement(.seconds(4 * 60 * 60)) == 2_597_732_352)
    }

    @Test func theTimeLimitIsFourTimesTheMeasuredTimeForTheTrackLength() {
        let limit = DiarizationBudget.measuredTimeLimit(forTrackDuration:)
        // Below 30 min the 213 s minimum covers loading the models; the 30-minute row itself is 4 × 53.1 s
        // rounded up, also 213 s.
        #expect(limit(.seconds(12)) == .seconds(213))
        #expect(limit(.seconds(0)) == .seconds(213))
        #expect(limit(.seconds(29 * 60)) == .seconds(213))
        #expect(limit(.seconds(30 * 60)) == .seconds(213))
        // Each measured row × 4, rounded up to whole seconds; interpolated between rows.
        #expect(limit(.seconds(45 * 60)) == .seconds(287))
        #expect(limit(.seconds(60 * 60)) == .seconds(361))
        #expect(limit(.seconds(90 * 60)) == .seconds(554))
        #expect(limit(.seconds(120 * 60)) == .seconds(781))
        #expect(limit(.seconds(150 * 60)) == .seconds(1020))
        #expect(limit(.seconds(180 * 60)) == .seconds(1258))
        #expect(limit(.seconds(4 * 60 * 60)) == .seconds(1258))
        // The limit grows with the track's length, and 3 h is 4 × 314.4 s = 1258 s, not 2× (629 s).
        #expect(limit(.seconds(30 * 60)) < limit(.seconds(60 * 60)))
        #expect(limit(.seconds(60 * 60)) < limit(.seconds(120 * 60)))
        #expect(limit(.seconds(120 * 60)) < limit(.seconds(180 * 60)))
        #expect(limit(.seconds(180 * 60)) != .seconds(629))
        #expect(DiarizationBudget().requiredTimeLimit(forTrackDuration: .seconds(12)) == .seconds(213))
    }

    @Test func theMemoryProbeCountsFreeAndInactivePagesButNotSpeculativeOnes() {
        // mach/vm_statistics.h: speculative pages are already included in free_count.
        var statistics = vm_statistics64()
        statistics.free_count = 100
        statistics.inactive_count = 23
        statistics.speculative_count = 1_000
        #expect(DiarizationMemory.availableBytes(from: statistics) == 123 * UInt64(getpagesize()))
    }

    @Test func aCancelledTaskStopsTheReadBetweenChunks() async {
        let source = CountingSource(chunks: 1_000, chunkSamples: 100)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await DiarizationAudioBuffer.readOffTheCaller(from: source, maximumSamples: 1_000_000)
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(source.chunksRead <= 1)
    }

    // MARK: Models load from the folder only

    @Test func anEmptyOrIncompleteFolderIsAnErrorAndNeverANetworkRequest() async throws {
        URLProtocol.registerClass(NetworkTripwire.self)
        defer { URLProtocol.unregisterClass(NetworkTripwire.self) }
        NetworkTripwire.reset()
        let directory = try TemporaryDirectory()
        // Empty folder.
        #expect(throws: DiarizationError.modelsUnavailable) { _ = try FluidDiarizer.loadModels(from: directory.url) }
        // Every file present but not a model: Core ML refuses it, and still nothing is fetched or deleted.
        for name in FluidDiarizer.Names.models {
            try FileManager.default.createDirectory(
                at: directory.url.appending(path: name), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: directory.url.appending(path: name + "/coremldata.bin"))
        }
        try Data("{}".utf8).write(to: directory.url.appending(path: FluidDiarizer.Names.parameters))
        #expect(throws: DiarizationError.modelsUnavailable) { _ = try FluidDiarizer.loadModels(from: directory.url) }
        for name in FluidDiarizer.Names.models {
            #expect(FileManager.default.fileExists(atPath: directory.url.appending(path: name).path))
        }

        let diarizer = FluidDiarizer(modelFolder: directory.url)
        let source = CountingSource(chunks: 2, chunkSamples: 16_000)
        await #expect(throws: DiarizationError.modelsUnavailable) {
            _ = try await diarizer.diarize(source, maximumSamples: 100_000)
        }
        #expect(await !diarizer.isLoaded)
        await diarizer.release()
        #expect(NetworkTripwire.count == 0)
    }

    @Test func aTrackOverTheBudgetFailsBeforeAnyModelIsLoaded() async throws {
        let directory = try TemporaryDirectory()
        let diarizer = FluidDiarizer(modelFolder: directory.url)
        await #expect(throws: DiarizationError.overBudget(maximumSamples: 10)) {
            _ = try await diarizer.diarize(CountingSource(chunks: 1, chunkSamples: 100), maximumSamples: 10)
        }
        #expect(await !diarizer.isLoaded)
    }

    @Test func psiIsReadFromTheParametersFile() throws {
        let directory = try TemporaryDirectory()
        let floats: [Float] = [1.5, -2, 0.25]
        let data = floats.withUnsafeBytes { Data($0) }
        let json = "{\"tensors\":{\"psi\":{\"data_base64\":\"\(data.base64EncodedString())\"}}}"
        let file = directory.url.appending(path: "plda-parameters.json")
        try Data(json.utf8).write(to: file)
        #expect(try FluidDiarizer.psi(in: file) == [1.5, -2, 0.25])
        try Data("{\"tensors\":{}}".utf8).write(to: file)
        #expect(throws: DiarizationError.modelsUnavailable) { _ = try FluidDiarizer.psi(in: file) }
    }

    /// The download paths of FluidAudio (`OfflineDiarizerModels.load`, `prepareModels`, `ModelHub`, `DownloadUtils`)
    /// would fetch and delete files by themselves; no source file of the plugin may name them. Comments and
    /// string literals are stripped first, so a guard comment that names a forbidden call does not count and a
    /// call that merely follows a comment on the same line does. (A source scan is a tripwire, not a proof: the
    /// `NetworkTripwire` test above is the behavioural guarantee.)
    @Test func noPluginSourceUsesAFluidAudioDownloadPath() throws {
        let files = TestPaths.meetingsSourceFiles()
        #expect(!files.isEmpty)
        let forbidden = [
            "prepareModels", "OfflineDiarizerModels.load", "ModelHub", "DownloadUtils", "downloadAndLoad",
            "URLSession",
        ]
        for file in files {
            let code = Self.strippingCommentsAndStrings(try String(contentsOf: file, encoding: .utf8))
            for word in forbidden {
                #expect(!code.contains(word), "\(file.lastPathComponent) uses \(word)")
            }
        }
        #expect(Self.strippingCommentsAndStrings("a // URLSession\nb \"URLSession\" /* x */ c") == "a \nb \"\"  c")
        #expect(Self.strippingCommentsAndStrings("URLSession.shared // tail").contains("URLSession"))
    }

    static func strippingCommentsAndStrings(_ source: String) -> String {
        var out = ""
        let chars = Array(source)
        var index = 0
        func hasPrefix(_ text: String, at i: Int) -> Bool {
            let t = Array(text)
            return i + t.count <= chars.count && Array(chars[i..<(i + t.count)]) == t
        }
        while index < chars.count {
            if hasPrefix("//", at: index) {
                while index < chars.count, chars[index] != "\n" { index += 1 }
            } else if hasPrefix("/*", at: index) {
                index += 2
                while index < chars.count, !hasPrefix("*/", at: index) { index += 1 }
                index += 2
            } else if hasPrefix("\"\"\"", at: index) {
                index += 3
                while index < chars.count, !hasPrefix("\"\"\"", at: index) { index += 1 }
                index += 3
                out += "\"\""
            } else if chars[index] == "\"" {
                index += 1
                while index < chars.count, chars[index] != "\"", chars[index] != "\n" {
                    index += chars[index] == "\\" ? 2 : 1
                }
                index += 1
                out += "\"\""
            } else {
                out.append(chars[index])
                index += 1
            }
        }
        return out
    }

    // MARK: Release

    @Test func aCancelledDiarizeThrowsCancellationAndLoadsNothing() async {
        let diarizer = FluidDiarizer(modelFolder: URL(filePath: "/nonexistent"))
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await diarizer.diarize(CountingSource(chunks: 3, chunkSamples: 1_000), maximumSamples: 100_000)
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(await !diarizer.isLoaded)
    }
}

@Suite struct DiarizationCatalogLinkTests {
    @Test func theCatalogListsExactlyTheFilesTheDiarizerOpens() {
        #expect(ModelCatalog.diarizationModelNames == FluidDiarizer.Names.models)
        #expect(ModelCatalog.diarizationParametersFile == FluidDiarizer.Names.parameters)
    }
}
