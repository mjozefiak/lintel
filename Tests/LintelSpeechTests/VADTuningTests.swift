import FluidAudio
import Foundation
import Testing

@testable import LintelSpeech

@Suite struct VADTuningTests {
    /// Dictation keeps FluidAudio's defaults; if a FluidAudio update changes them, this says so before dictation
    /// silently changes behaviour.
    @Test func standardTuningIsFluidAudiosDefault() {
        let tuning = VADTuning.standard
        #expect(tuning.entryThreshold == VadConfig.default.defaultThreshold)
        let segmentation = VadSegmentationConfig.default
        #expect(tuning.exitOffset == segmentation.negativeThresholdOffset)
        #expect(tuning.minSilence == segmentation.minSilenceDuration)
        #expect(tuning.padding == segmentation.speechPadding)
    }

    @Test func aDetectorWithoutProbabilitiesReturnsNone() async {
        struct Plain: VoiceActivityDetector {
            func process(_ samples: [Float]) async throws -> [VADEvent] { [] }
        }
        #expect(await Plain().drainProbabilities().isEmpty)
    }
}

struct VADLoadingTests {
    @Test func aDetectorWhoseModelNeverLoadedSaysItIsStillLoading() async {
        let detector = LazyVAD(modelFolder: URL(filePath: "/nonexistent/silero.mlmodelc"))
        #expect(detector.isLoading)
        _ = try? await detector.process([Float](repeating: 0, count: 4096))
        #expect(detector.isLoading)
    }

    /// Off by default: needs the real detector model (`LINTEL_VAD_MODEL`, its `.mlmodelc` folder).
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LINTEL_VAD_MODEL"] != nil))
    func aDetectorThatLoadedItsModelNoLongerSaysItIsLoading() async throws {
        let folder = try #require(ProcessInfo.processInfo.environment["LINTEL_VAD_MODEL"])
        let detector = LazyVAD(modelFolder: URL(filePath: folder))
        _ = try await detector.process([Float](repeating: 0, count: 4096))
        #expect(!detector.isLoading)
    }
}
