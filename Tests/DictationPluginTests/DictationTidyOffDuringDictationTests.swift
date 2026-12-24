import Foundation
import LintelKit
import LintelSpeech
import Synchronization
import Testing
import os

@testable import DictationPlugin
@testable import LintelProviders

/// "Tidy up my text" switched to Off or Light, or to another source, while a dictation runs: nothing more of it goes to
/// the provider or to the user's server, and the rest of the text comes in as recognised. Fake process and transport,
/// nothing real starts.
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

    // MARK: The user's own server

    private static func serverSettings() -> DictationSettings {
        DictationSettings(
            PluginSettings(
                pluginID: "dictation",
                store: MemorySettingsStore([
                    "plugins.dictation.mode": .string("cleanup"),
                    "plugins.dictation.cleanupLevel": .string("standard"),
                    "plugins.dictation.llmSource": .string("server"),
                    "plugins.dictation.llmEndpoint": .string("http://127.0.0.1:11434"),
                    "plugins.dictation.llmModel": .string("qwen"),
                ])))
    }

    /// The formatter a dictation that starts at Standard with the user's server gets.
    private static func serverFormatter(
        _ settings: DictationSettings, _ transport: any HTTPTransport
    ) throws -> any TextFormatter {
        try #require(
            DictationPlugin.formatter(
                settings: settings, transport: transport,
                builtIn: KeepWarmRuntime(
                    runtime: ScriptedRuntime(), modelURL: URL(fileURLWithPath: "/models/none.gguf"),
                    keepWarm: { .seconds(60) }),
                logger: Logger(subsystem: "com.lintelapp.tests", category: "dictation"), builtInInstalled: true))
    }

    enum ServerSwitch: CaseIterable, Sendable { case off, light, thisMac, provider }

    fileprivate static func apply(_ choice: ServerSwitch, to settings: DictationSettings) {
        switch choice {
        case .off: settings.setMode(.raw)
        case .light: settings.setCleanupLevel(.light)
        case .thisMac: settings.setLLMSource(.builtIn)
        case .provider:
            settings.setProvider(.init(provider: .init(rawValue: "claude-code"), model: "sonnet"))
            settings.setLLMSource(.provider)
        }
    }

    @Test(arguments: ServerSwitch.allCases) func theServerGetsNoFurtherChunk(after choice: ServerSwitch) async throws {
        let settings = Self.serverSettings()
        let transport = ScriptedTransport(.content(Self.chunks[0]))
        let formatter = try Self.serverFormatter(settings, transport)
        _ = try await formatter.format(chunk: Self.chunks[0], previousContext: nil)
        #expect(transport.requests.count == 1)
        Self.apply(choice, to: settings)
        for chunk in Self.chunks.dropFirst() {
            let result = try await formatter.format(chunk: chunk, previousContext: nil)
            #expect(result.text == chunk, "as recognised")
            #expect(result.outcome != .formatted)
        }
        #expect(transport.requests.count == 1)
    }

    /// The choice is made between a request that lost its connection and the one more try it would get.
    private final class SwitchingTransport: HTTPTransport, Sendable {
        let requests = Mutex(0)
        let settings: DictationSettings
        let choice: ServerSwitch

        init(_ settings: DictationSettings, _ choice: ServerSwitch) {
            self.settings = settings
            self.choice = choice
        }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            requests.withLock { $0 += 1 }
            DictationTidyOffDuringDictationTests.apply(choice, to: settings)
            throw URLError(.networkConnectionLost)
        }
    }

    @Test(arguments: ServerSwitch.allCases) func noSecondTryIsMade(after choice: ServerSwitch) async throws {
        let settings = Self.serverSettings()
        let transport = SwitchingTransport(settings, choice)
        let formatter = try Self.serverFormatter(settings, transport)
        let result = try await formatter.format(chunk: Self.chunks[0], previousContext: nil)
        #expect(result.text == Self.chunks[0])
        #expect(transport.requests.withLock { $0 } == 1)
    }
}
