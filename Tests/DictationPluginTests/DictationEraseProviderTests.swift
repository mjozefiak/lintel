import Foundation
import LintelKit
import LintelProviders
import Testing

@testable import DictationPlugin

/// "Erase Data" takes the choice of Claude back, as in Meetings.
@MainActor
@Suite struct DictationEraseProviderTests {
    private static let chosen: [String: SettingValue] = [
        "plugins.dictation.llmSource": .string("provider"),
        "plugins.dictation.provider": .string("claude-code"),
        "plugins.dictation.providerModel": .string("sonnet"),
    ]

    private func expectNoProvider(_ plugin: DictationPlugin, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(plugin.settings.providerSelection == nil, sourceLocation: sourceLocation)
        #expect(plugin.settings.llmSource == .server, "the default source", sourceLocation: sourceLocation)
        #expect(plugin.formattingModel.source != .provider, "the pane says so too", sourceLocation: sourceLocation)
    }

    @Test func eraseDataTakesTheProviderChoiceBack() async throws {
        let harness = try DictationHarness(settings: Self.chosen, keychain: MemoryKeychain())
        defer { harness.tearDown() }
        let plugin = DictationPlugin(context: harness.context)
        try await plugin.activate()
        #expect(plugin.formattingModel.source == .provider)
        try await plugin.eraseData()
        expectNoProvider(plugin)
        await plugin.deactivate()
    }

    @Test func aHistoryThatCannotBeErasedDoesNotKeepTheChoice() async throws {
        let keychain = MemoryKeychain()
        let harness = try DictationHarness(settings: Self.chosen, keychain: keychain)
        defer { harness.tearDown() }
        let plugin = DictationPlugin(context: harness.context)
        try await plugin.activate()
        keychain.state.withLock { $0.deleteError = .accessDenied }
        await #expect(throws: (any Error).self) { try await plugin.eraseData() }
        expectNoProvider(plugin)
        await plugin.deactivate()
    }

    /// A local source the user chose is not Claude's: it stays.
    @Test func eraseDataKeepsTheBuiltInSource() async throws {
        let harness = try DictationHarness(
            settings: ["plugins.dictation.llmSource": .string("builtIn")], keychain: MemoryKeychain())
        defer { harness.tearDown() }
        let plugin = DictationPlugin(context: harness.context)
        try await plugin.activate()
        try await plugin.eraseData()
        #expect(plugin.settings.llmSource == .builtIn)
        await plugin.deactivate()
    }

    /// A model of the user's server may run anywhere: after "Erase Data" the text goes there only after a new choice.
    @Test func eraseDataForgetsTheServersModelAndKeepsItsAddress() async throws {
        let harness = try DictationHarness(
            settings: [
                "plugins.dictation.llmEndpoint": .string("http://127.0.0.1:11434"),
                "plugins.dictation.llmModel": .string("example:cloud"),
            ], keychain: MemoryKeychain())
        defer { harness.tearDown() }
        let plugin = DictationPlugin(context: harness.context)
        try await plugin.activate()
        #expect(plugin.formattingModel.selectedModel == "example:cloud")
        try await plugin.eraseData()
        #expect(plugin.settings.llmModel == nil)
        #expect(plugin.settings.llmTarget == nil)
        #expect(plugin.settings.llmEndpoint?.absoluteString == "http://127.0.0.1:11434")
        #expect(plugin.formattingModel.selectedModel == nil, "the pane says so too")
        await plugin.deactivate()
    }
}
