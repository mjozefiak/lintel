import Foundation
import Testing

@testable import LintelKit

private struct PlainRemovals: NoteSourceRemovals {
    var pluginID: PluginID { "plain" }
    func list(matching query: NormalizedQuery?, after: NoteCursor?, limit: Int) async throws -> NotePage { NotePage() }
    func exists(_ keys: [NoteKey]) async throws -> Set<NoteKey> { [] }
    func content(for key: NoteKey) async throws -> NoteContent? { nil }
    func delete(_ key: NoteKey) async throws {}
    func actions(for key: NoteKey) -> [NoteSourceAction] { [] }
    func makeChanges() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
}

@MainActor private final class PreVoicePlugin: LintelPlugin {
    static let manifest = PluginManifest(id: "pre-voice", displayName: "Before", symbolName: "1.circle", order: 1)
    init(context: PluginContext) {}
}

/// The additive contracts of voice notes (LIN-139) and their defaults.
@Suite struct VoiceNotesContractTests {
    @Test func aSourceRemovesNothingByDefault() async throws {
        let key = NoteKey(pluginID: "plain", id: "1")
        #expect(try await PlainRemovals().removedKeys([key]).isEmpty)
    }

    @Test func theVoiceKindHasAStableName() {
        #expect(NoteKind.voice.rawValue == "voice")
    }

    @MainActor @Test func aPluginRecordsNoVoiceNoteByDefault() {
        let context = TestContext.make()
        #expect(PreVoicePlugin(context: context).voiceRecorder == nil)
        #expect(context.voiceRecorder() == nil)
    }

    @Test func aNoteSaysNothingOfItsOwnByDefault() {
        let summary = NoteSummary(id: NoteKey(pluginID: "voicenotes", id: "n"), kind: .voice, startedAt: .now)
        #expect(summary.notice == nil)
        let notice = NoteNotice(label: "a", message: "b")
        #expect(!notice.canRetry && !notice.offersModels)
    }

    @Test func aLayerCanBeChangedByDefault() {
        #expect(NoteLayer(id: "notes", author: .agent, markdown: "a", version: "1").isEditable)
    }
}
