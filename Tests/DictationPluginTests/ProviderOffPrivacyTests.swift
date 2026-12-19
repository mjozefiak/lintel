import Foundation
import LintelKit
import LintelSpeech
import Testing

@testable import DictationPlugin
@testable import LintelProviders

/// What the privacy page says in its row "what can leave" for dictation (claim `privacy-dictation-provider`, LIN-117):
/// the provider gets dictated text only when "Tidy up my text" is on. With the provider chosen as the source and the
/// tidy-up Off, `DictationPlugin.formatter` returns nothing, the runner is never even made, and a whole dictation
/// through the real `DictationSession` starts no provider process and no probe. The control cases show the same
/// settings with the tidy-up On do reach the provider, so the test does not pass for lack of a provider. A fake
/// provider process and a fake engine: nothing real starts, no network. The words are invented.
@Suite(.timeLimit(.minutes(1))) struct ProviderOffPrivacyTests {
    private static let second = AudioFormat.sampleRate

    private final class OneSentenceEngine: SpeechEngine, @unchecked Sendable {
        var isLoaded: Bool { true }
        func load(modelFolder: URL) async throws {}
        func transcribe(_ samples: [Float]) async throws -> TranscriptSegment {
            TranscriptSegment(text: "umów spotkanie z klientem jutro rano")
        }
        func transcribe(_ samples: [Float], options _: SpeechRequestOptions) async throws -> TranscriptSegment {
            try await transcribe(samples)
        }
        func unload() async {}
    }

    /// The provider chosen as the source (provider, model and `llmSource`), with the tidy-up mode and level given.
    private static func settings(mode: String?, level: String? = nil) -> DictationSettings {
        var values: [String: SettingValue] = [
            "plugins.dictation.llmSource": .string("provider"),
            "plugins.dictation.provider": .string("claude-code"),
            "plugins.dictation.providerModel": .string("sonnet"),
        ]
        if let mode { values["plugins.dictation.mode"] = .string(mode) }
        if let level { values["plugins.dictation.cleanupLevel"] = .string(level) }
        return DictationSettings(
            PluginSettings(pluginID: "dictation", store: MemorySettingsStore(values)), offersFull: true)
    }

    /// The runner is made on first use only, over a fake process that echoes the transcript back.
    private static func rig() -> (process: FakeProviderProcess, holder: ProviderRunnerHolder) {
        let process = FakeProviderProcess { _, spec in
            let input = String(decoding: spec.stdin, as: UTF8.self)
            let text = input.components(separatedBy: "<transcript>").last?.components(separatedBy: "</transcript>")
                .first
            return FakeProviderProcess.output(answer: text ?? "")
        }
        let holder = ProviderRunnerHolder(
            providers: DictationProviders { _ in FakeProviderProcess.runner(process) },
            cachesDirectory: FileManager.default.temporaryDirectory)
        return (process, holder)
    }

    private static func formatter(
        _ settings: DictationSettings, _ holder: ProviderRunnerHolder
    ) -> (any TextFormatter)? {
        DictationPlugin.formatter(
            settings: settings, transport: ScriptedTransport(.content("unused")),
            builtIn: KeepWarmRuntime(
                runtime: ScriptedRuntime(), modelURL: URL(fileURLWithPath: "/models/none.gguf"),
                keepWarm: { .seconds(60) }),
            logger: .init(subsystem: "com.lintelapp.tests", category: "dictation"), builtInInstalled: true,
            providerRunner: holder)
    }

    /// One dictation of one sentence through the real session with the formatter the plugin picked.
    private static func dictate(with formatter: (any TextFormatter)?) async throws -> DictationSession.Output {
        let second = second
        let session = DictationSession(
            audio: ScriptedAudioInput(seconds: 4), vad: RangeVAD([second..<(2 * second)]),
            engine: OneSentenceEngine(), formatter: formatter, modelFolder: URL(filePath: "/tmp/none"))
        try await session.start()
        return try await session.finish()
    }

    /// Off in both of its forms: never chosen (the default) and chosen as `raw`, at every stored level.
    @Test(
        arguments: [(nil, nil), ("raw", nil), ("raw", "light"), ("raw", "standard"), ("raw", "full")]
            as [(String?, String?)])
    func aChosenProviderWithTheTidyUpOffGetsNoFormatterAndNoProcess(mode: String?, level: String?) async throws {
        let settings = Self.settings(mode: mode, level: level)
        #expect(settings.llmSource == .provider)
        #expect(settings.providerSelection != nil, "the provider is chosen")
        #expect(settings.effectiveLevel == nil)
        let (process, holder) = Self.rig()

        let formatter = Self.formatter(settings, holder)
        #expect(formatter == nil)
        #expect(DictationPlugin.formatterModel(settings: settings) == nil)
        #expect(DictationPlugin.releaseDeadline(settings: settings, builtInInstalled: true) == nil)

        let output = try await Self.dictate(with: formatter)
        #expect(output.text.contains("umów spotkanie"), "the dictation itself still works, as spoken")
        #expect(process.contentRuns == 0)
        #expect(process.probeRuns == 0)
        #expect(!holder.wasMade, "the runner was not even made")
    }

    /// The control: the same provider choice with the tidy-up On at the levels the provider serves reaches it.
    @Test(arguments: ["standard", "full"])
    func theSameChoiceWithTheTidyUpOnReachesTheProvider(level: String) async throws {
        let settings = Self.settings(mode: "cleanup", level: level)
        let (process, holder) = Self.rig()

        let formatter = try #require(Self.formatter(settings, holder))
        #expect(formatter is ProviderFormatter)
        let output = try await Self.dictate(with: formatter)
        #expect(output.text.contains("umów spotkanie"))
        #expect(process.contentRuns >= 1)
        #expect(holder.wasMade)
    }
}
