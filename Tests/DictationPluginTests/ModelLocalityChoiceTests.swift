import Foundation
import LintelKit
import LintelTestSupport
import Testing

@testable import DictationPlugin
@testable import LintelSpeech

/// This suite's own reply table.
private final class ChoiceLoopbackStub: LoopbackStub, @unchecked Sendable {}

/// Which model of the user's server Lintel takes by itself: only one it knows runs on this Mac.
@MainActor
@Suite(.serialized) struct ModelLocalityChoiceTests {
    private static let ollama = "127.0.0.1:11434"
    private static let lmStudio = "127.0.0.1:1234"

    private static func local(_ name: String) -> String { #"{"name":"\#(name)","size":100,"digest":"d"}"# }
    private static func remote(_ name: String) -> String {
        #"{"name":"\#(name)","remote_host":"https://ollama.com:443","size":1,"digest":"d"}"#
    }

    /// A server that lists `models`; `tags` are the entries of its `/api/tags`, `nil` when it has none.
    private func register(_ host: String, models: [String], tags: [String]?) {
        let listing = models.map { #"{"id":"\#($0)"}"# }.joined(separator: ",")
        ChoiceLoopbackStub.register("\(host)/v1/models", .json(#"{"data":[\#(listing)]}"#))
        if let tags {
            ChoiceLoopbackStub.register("\(host)/api/tags", .json(#"{"models":[\#(tags.joined(separator: ","))]}"#))
        }
    }

    private func model(stored: [String: SettingValue] = [:]) -> (FormattingSettingsModel, DictationSettings) {
        let values = stored.merging(["plugins.dictation.mode": .string("cleanup")]) { old, _ in old }
        let settings = DictationSettings(
            PluginSettings(pluginID: "dictation", store: MemorySettingsStore(values)))
        let transport = LoopbackTransport(protocolClasses: [ChoiceLoopbackStub.self])
        return (FormattingSettingsModel(settings: settings, transport: transport), settings)
    }

    private func chosen(_ host: String, _ name: String) -> [String: SettingValue] {
        [
            "plugins.dictation.llmEndpoint": .string("http://\(host)"),
            "plugins.dictation.llmModel": .string(name),
        ]
    }

    @Test func aCloudModelListedFirstIsPassedOver() async {
        ChoiceLoopbackStub.reset()
        register(
            Self.ollama, models: ["x:120b-cloud", "qwen3:4b"],
            tags: [Self.remote("x:120b-cloud"), Self.local("qwen3:4b")])
        let (model, settings) = model()
        await model.refresh()
        #expect(settings.llmTarget?.model == "qwen3:4b")
        #expect(model.selectedLocality == .onThisMac)
    }

    @Test func withOnlyModelsElsewhereNothingIsTakenAndTheUserMayPickOne() async {
        ChoiceLoopbackStub.reset()
        register(Self.ollama, models: ["x:cloud", "big"], tags: [Self.remote("x:cloud"), Self.remote("big")])
        let (model, settings) = model()
        await model.refresh()
        #expect(settings.llmTarget == nil)
        #expect(model.selectedModel == nil && model.selectedLocality == nil)
        #expect(model.models == ["x:cloud", "big"], "the picker offers them")
        model.chooseModel("big")
        #expect(settings.llmTarget?.model == "big")
        #expect(model.selectedLocality == .elsewhere)
    }

    @Test func aServerWithAModelOnThisMacIsTakenBeforeOneWithout() async {
        ChoiceLoopbackStub.reset()
        register(Self.ollama, models: ["x:cloud"], tags: [Self.remote("x:cloud")])
        register(Self.lmStudio, models: ["m"], tags: [Self.local("m")])
        let (model, settings) = model()
        await model.refresh()
        #expect(settings.llmTarget?.baseURL.absoluteString == "http://\(Self.lmStudio)")
        #expect(settings.llmTarget?.model == "m")
    }

    @Test func aServerThatCannotSayGivesNothingByItself() async {
        ChoiceLoopbackStub.reset()
        register(Self.lmStudio, models: ["lm"], tags: nil)
        let (model, settings) = model()
        await model.refresh()
        #expect(settings.llmTarget == nil)
        #expect(model.selectedEndpoint?.absoluteString == "http://\(Self.lmStudio)", "its models can be picked")
        model.chooseModel("lm")
        #expect(model.selectedLocality == .unknown)
        await model.refresh()
        #expect(settings.llmTarget?.model == "lm", "an earlier choice stays")
    }

    @Test func aModelThatDisappearedIsReplacedOnlyByOneOnThisMac() async {
        ChoiceLoopbackStub.reset()
        register(Self.ollama, models: ["x:cloud", "other"], tags: [Self.remote("x:cloud")])
        let (model, settings) = model(stored: chosen(Self.ollama, "gone"))
        await model.refresh()
        #expect(settings.llmModel == "gone", "nothing is put in its place without a word")

        register(Self.ollama, models: ["x:cloud", "here"], tags: [Self.remote("x:cloud"), Self.local("here")])
        await model.refresh()
        #expect(settings.llmModel == "here")
    }

    @Test func aChosenModelThatRunsElsewhereStaysAndIsSaidSo() async {
        ChoiceLoopbackStub.reset()
        register(
            Self.ollama, models: ["x:120b-cloud", "qwen3:4b"],
            tags: [Self.remote("x:120b-cloud"), Self.local("qwen3:4b")])
        let (model, settings) = model(stored: chosen(Self.ollama, "x:120b-cloud"))
        await model.refresh()
        #expect(model.selectedLocality == .elsewhere)
        #expect(settings.llmModel == "x:120b-cloud")
        #expect(settings.llmEndpoint?.absoluteString == "http://\(Self.ollama)")
    }

    @Test func nothingIsAskedOffThisMac() async {
        ChoiceLoopbackStub.reset()
        register(Self.ollama, models: ["m"], tags: [Self.local("m")])
        let (model, _) = model()
        await model.refresh()
        #expect(ChoiceLoopbackStub.seen.allSatisfy { $0.host() == "127.0.0.1" })
    }
}
