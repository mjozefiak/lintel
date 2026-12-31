#if DEBUG
import Foundation
import LintelKit
import LintelSpeech
import Testing

@testable import VoiceNotesPlugin

/// A `--qa` run never opens the tester's microphone for a voice note: with `plugins.voicenotes.qaAudio` set it records
/// the file of `--qa-voice-wav`, or silence.
@Suite struct VoiceNotesQAAudioTests {
    private final class Store: SettingsStore {
        private let values: [String: SettingValue]
        init(_ values: [String: SettingValue]) { self.values = values }
        func value(forKey key: String) -> SettingValue? { values[key] }
        func setValue(_ value: SettingValue?, forKey key: String) {}
    }

    private func runtime(_ values: [String: SettingValue], over fakes: VoiceFakes) -> VoiceNotesRuntime {
        fakes.runtime().forQAAudio(PluginSettings(pluginID: VoiceNotesPlugin.manifest.id, store: Store(values)))
    }

    @Test(arguments: ["/tmp/voice.wav", ""])
    func aQARunRecordsTheFileOrSilenceWithThePermissionGranted(path: String) throws {
        let fakes = VoiceFakes()
        fakes.authorizer.set(.denied)
        let runtime = runtime(
            [
                "plugins.voicenotes.qaAudio": .bool(true), "plugins.voicenotes.qaMicWAV": .string(path),
            ], over: fakes)
        let input = try #require(runtime.makeInput("a-device", "A device") as? QAAudioSource)
        #expect(input.playedFile?.path == (path.isEmpty ? nil : path))
        #expect(runtime.authorizer.status() == .granted)
    }

    @Test func withoutTheSettingTheMicrophoneIsTheRuntimesOwn() {
        let fakes = VoiceFakes()
        fakes.authorizer.set(.denied)
        let runtime = runtime(["plugins.voicenotes.qaMicWAV": .string("/tmp/voice.wav")], over: fakes)
        #expect(!(runtime.makeInput(nil, nil) is QAAudioSource))
        #expect(runtime.authorizer.status() == .denied)
    }
}
#endif
