import Foundation
import LintelKit
import LintelSpeech
import Testing
import os

@testable import DictationPlugin
@testable import LintelProviders

/// "Tidy up my text" switched to Off or Light while a dictation runs: nothing more of it goes to the provider, and the
/// rest of the text comes in as recognised. Fake process, nothing real starts.
@Suite struct DictationTidyOffDuringDictationTests {
    private static let chunks = [
        "umów spotkanie na jutro o dziesiątej", "i wyślij ofertę do klienta", "a potem sprawdź budżet",
    ]

    /// The formatter a dictation that starts at Standard with Claude gets, over a process that answers with the chunk.
    private static func rig() throws -> (
        formatter: any TextFormatter, process: FakeProviderProcess, settings: DictationSettings
    ) {
        let settings = DictationSettings(
            PluginSettings(
                pluginID: "dictation",
                store: MemorySettingsStore([
                    "plugins.dictation.mode": .string("cleanup"),
                    "plugins.dictation.cleanupLevel": .string("standard"),
                    "plugins.dictation.llmSource": .string("provider"),
                    "plugins.dictation.provider": .string("claude-code"),
                ])))
        let process = FakeProviderProcess { _, spec in
            let input = String(decoding: spec.stdin, as: UTF8.self)
            let text = input.components(separatedBy: "<transcript>").last?.components(separatedBy: "</transcript>")
                .first
            return FakeProviderProcess.output(answer: text ?? "")
        }
        let holder = ProviderRunnerHolder(
            providers: DictationProviders { _ in FakeProviderProcess.runner(process) },
            cachesDirectory: FileManager.default.temporaryDirectory)
        let formatter = DictationPlugin.formatter(
            settings: settings, transport: ScriptedTransport(.content("unused")),
            builtIn: KeepWarmRuntime(
                runtime: ScriptedRuntime(), modelURL: URL(fileURLWithPath: "/models/none.gguf"),
                keepWarm: { .seconds(60) }),
            logger: Logger(subsystem: "com.lintelapp.tests", category: "dictation"), builtInInstalled: true,
            providerRunner: holder)
        return (try #require(formatter), process, settings)
    }

    enum Switch: CaseIterable, Sendable { case off, light }

    private static func apply(_ choice: Switch, to settings: DictationSettings) {
        switch choice {
        case .off: settings.setMode(.raw)
        case .light: settings.setCleanupLevel(.light)
        }
    }

    @Test(arguments: Switch.allCases) func noFurtherChunkIsSent(after choice: Switch) async throws {
        let rig = try Self.rig()
        _ = try await rig.formatter.format(chunk: Self.chunks[0], previousContext: nil)
        #expect(rig.process.contentRuns == 1)
        Self.apply(choice, to: rig.settings)
        for chunk in Self.chunks.dropFirst() {
            let result = try await rig.formatter.format(chunk: chunk, previousContext: nil)
            #expect(result.text == chunk, "as recognised")
            #expect(result.outcome != .formatted)
        }
        #expect(rig.process.contentRuns == 1)
    }

    @Test func backToStandardDuringTheDictationLosesNoText() async throws {
        let rig = try Self.rig()
        var text: [String] = []
        for (index, chunk) in Self.chunks.enumerated() {
            if index == 1 { rig.settings.setMode(.raw) }
            if index == 2 { rig.settings.setMode(.cleanup) }
            text.append(try await rig.formatter.format(chunk: chunk, previousContext: nil).text)
        }
        #expect(text == Self.chunks)
        #expect(rig.process.contentRuns == 2, "the first and the third chunk")
    }
}
