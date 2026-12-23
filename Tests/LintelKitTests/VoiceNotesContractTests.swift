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

/// The additive contracts of voice notes (LIN-139) and their defaults.
@Suite struct VoiceNotesContractTests {
    @Test func aSourceRemovesNothingByDefault() async throws {
        let key = NoteKey(pluginID: "plain", id: "1")
        #expect(try await PlainRemovals().removedKeys([key]).isEmpty)
    }

    @Test func theVoiceKindHasAStableName() {
        #expect(NoteKind.voice.rawValue == "voice")
    }

    @Test func aLayerCanBeChangedByDefault() {
        #expect(NoteLayer(id: "notes", author: .agent, markdown: "a", version: "1").isEditable)
    }
}
