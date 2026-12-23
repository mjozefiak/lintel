import Foundation
import LintelAudio
import LintelPersistence
import LintelSpeech

/// Every part of voice notes that reaches the microphone, a speech model or the free space of the disk. `live` is
/// the app's; tests give fakes, so none of them opens a device or loads a model.
struct VoiceNotesRuntime: Sendable {
    var claim: RecordingClaim
    var authorizer: any MicrophoneAuthorizer
    var makeInput: @Sendable () -> any AudioInput
    var freeSpace: @Sendable (URL) throws -> Int64
    var makeWriter: @Sendable (SpoolStorage, UUID, MasterKeys) throws -> any VoiceAudioWriter
    var speech: @Sendable (_ languages: [String]) async -> VoiceSpeech?
    var makeDetector: @Sendable (_ modelFolder: URL) -> any VoiceActivityDetector
    var lease: SpeechEngineLease
    var identifier: any TextLanguageIdentifier = NaturalLanguageIdentifier()

    /// The system's default microphone, and the speech models already on this Mac: nothing is downloaded here.
    static func live(modelsDirectory: URL) -> VoiceNotesRuntime {
        let folder = modelsDirectory.appending(path: "speech", directoryHint: .isDirectory)
        let parakeet = ParakeetEngine()
        let whisper = WhisperKitEngine()
        var authorizer: any MicrophoneAuthorizer = SystemMicrophoneAuthorizer()
        #if DEBUG
        if RealAudioGuard.isForbidden { authorizer = ForbiddenMicrophone() }
        #endif
        return VoiceNotesRuntime(
            claim: .shared, authorizer: authorizer, makeInput: { MicrophoneCapture() },
            freeSpace: { try SpoolStorage.systemFreeSpace(at: $0) },
            makeWriter: { storage, note, keys in
                // The recorder has already asked for the room a recording needs.
                try SpoolWriter.create(in: storage, meeting: note, track: .mic, keys: keys, minimumFreeBytes: 0)
            },
            speech: { languages in
                let manager = ModelManagers.shared.manager(for: folder)
                let parakeetFolder = await manager.location(of: ModelCatalog.parakeetUltra, customFolder: nil).folder
                let whisperFolder = await manager.location(of: ModelCatalog.whisperLargeV3Turbo, customFolder: nil)
                    .folder
                let decision = SpeechEngineRouter.decide(
                    selected: .parakeet, languages: languages, whisperInstalled: whisperFolder != nil)
                if decision.engine == .parakeet, let parakeetFolder {
                    return VoiceSpeech(
                        modelID: ModelCatalog.parakeetUltra.id, folder: parakeetFolder, engine: parakeet)
                }
                if let whisperFolder {
                    return VoiceSpeech(
                        modelID: ModelCatalog.whisperLargeV3Turbo.id, folder: whisperFolder, engine: whisper)
                }
                return parakeetFolder.map {
                    VoiceSpeech(modelID: ModelCatalog.parakeetUltra.id, folder: $0, engine: parakeet)
                }
            },
            makeDetector: { modelFolder in
                LazyVAD(
                    modelFolder: modelFolder.appending(path: ModelCatalog.sileroVADPath), tuning: VoiceSegments.tuning)
            },
            lease: .shared)
    }
}

#if DEBUG
/// A QA run never opens the microphone and never shows its permission prompt (`RealAudioGuard`).
private struct ForbiddenMicrophone: MicrophoneAuthorizer {
    func status() -> MicrophoneAccess { .denied }
    func requestAccess() async -> Bool { false }
}
#endif
