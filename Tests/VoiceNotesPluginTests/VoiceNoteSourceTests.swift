import Foundation
import LintelCore
import LintelKit
import LintelNotes
import Testing

@testable import VoiceNotesPlugin

private func key(_ uuid: UUID) -> NoteKey { NoteKey(pluginID: "voicenotes", id: VoiceNotesStore.name(uuid)) }

/// What Notes reads of a voice note: its words as a layer nothing may edit, and its title.
@Suite(.ownThread) struct VoiceNoteSourceTests {
    private let spoken = "Zadzwonić do Kacpra w sprawie faktury. Potem wysłać mu umowę."

    @Test func theWordsAreOneLayerThatNothingMayEdit() async throws {
        let harness = try VoiceHarness()
        let library = harness.library()
        let uuid = try await harness.record(library, text: spoken)

        let content = try #require(try await VoiceNoteSource(library: library).content(for: key(uuid)))

        #expect(content.layers.map(\.id) == ["words"])
        let layer = try #require(content.layers.first)
        #expect(!layer.isEditable)
        #expect(layer.author == .stt)
        #expect(layer.markdown == spoken)
        #expect(layer.provenance == [NoteBlockProvenance(blockIndex: 0, startMs: 0)])
        #expect(content.summary.title == "Zadzwonić do Kacpra w sprawie faktury.")
        await library.close()
    }

    @Test func eachParagraphCarriesTheTimeItStartsAt() async throws {
        let harness = try VoiceHarness()
        let library = harness.library()
        let uuid = try await harness.record(library)
        let long = String(repeating: "To jest dłuższe zdanie o niczym ważnym. ", count: 12)
        let sentences = SpokenText.sentences(from: [
            SpokenSegment(text: long, startMs: 1_000, endMs: 30_000),
            SpokenSegment(text: "Koniec.", startMs: 40_000, endMs: 41_000),
        ])
        try await library.saveTranscript(sentences, of: uuid, language: "pl", speechModel: nil)

        let content = try #require(try await VoiceNoteSource(library: library).content(for: key(uuid)))

        let layer = try #require(content.layers.first)
        let paragraphs = SpokenWords.paragraphs(of: sentences)
        #expect(paragraphs.count > 1)
        #expect(layer.markdown == SpokenWords.markdown(paragraphs))
        #expect(layer.provenance.map(\.startMs) == paragraphs.map(\.startMs))
        #expect(layer.provenance.map(\.blockIndex) == Array(paragraphs.indices))
        await library.close()
    }

    @Test func theVersionChangesOnlyWithTheWords() async throws {
        let harness = try VoiceHarness()
        let library = harness.library()
        let uuid = try await harness.record(library, text: spoken)
        let source = VoiceNoteSource(library: library)
        let first = try #require(try await source.content(for: key(uuid))?.layers.first)

        try await source.renameTitle(key(uuid), to: "Faktura")
        let renamed = try #require(try await source.content(for: key(uuid))?.layers.first)
        #expect(renamed == first)

        try await library.saveTranscript(harness.sentences("Inne słowa."), of: uuid, language: "pl", speechModel: nil)
        let recognised = try #require(try await source.content(for: key(uuid))?.layers.first)
        #expect(recognised.version != first.version)
        await library.close()
    }

    @Test func aNoteWithoutWordsHasNoLayer() async throws {
        let harness = try VoiceHarness()
        let library = harness.library()
        let (uuid, _) = try await library.beginRecording(autoArrange: false)
        try await library.endRecording(uuid, durationMs: 1_000, reason: .stopped)

        let content = try #require(try await VoiceNoteSource(library: library).content(for: key(uuid)))

        #expect(content.layers.isEmpty)
        #expect(content.summary.title == nil)
        await library.close()
    }

    @Test func theTitleIsRenamedAndTheWordsStay() async throws {
        let harness = try VoiceHarness()
        let library = harness.library()
        let uuid = try await harness.record(library, text: spoken)
        let source = VoiceNoteSource(library: library)
        let words = try await harness.storeOf(library).sentences(of: uuid)

        try await source.renameTitle(key(uuid), to: "  Umowa\ndla Zośki ")

        #expect(try await source.content(for: key(uuid))?.summary.title == "Umowa dla Zośki")
        #expect(try await harness.storeOf(library).sentences(of: uuid) == words)
        // Found by the new title and still by its words.
        #expect(try await found(source, "zośki") == [key(uuid)])
        #expect(try await found(source, "umowę") == [key(uuid)])

        // A new recognition keeps the user's title.
        try await library.saveTranscript(harness.sentences("Inne słowa."), of: uuid, language: "pl", speechModel: nil)
        #expect(try await source.content(for: key(uuid))?.summary.title == "Umowa dla Zośki")
        await library.close()
    }

    @Test func anEmptyTitleBringsTheFirstWordsBack() async throws {
        let harness = try VoiceHarness()
        let library = harness.library()
        let uuid = try await harness.record(library, text: spoken)
        let source = VoiceNoteSource(library: library)
        try await source.renameTitle(key(uuid), to: "Umowa")

        try await source.renameTitle(key(uuid), to: "  ")

        #expect(try await source.content(for: key(uuid))?.summary.title == "Zadzwonić do Kacpra w sprawie faktury.")
        // It is the automatic title again, so a new recognition gives its own.
        try await library.saveTranscript(harness.sentences("Inne słowa."), of: uuid, language: "pl", speechModel: nil)
        #expect(try await source.content(for: key(uuid))?.summary.title == "Inne słowa.")
        await library.close()
    }

    @Test func aTitleGivenBeforeTheWordsIsKeptAndFound() async throws {
        let harness = try VoiceHarness()
        let library = harness.library()
        let (uuid, _) = try await library.beginRecording(autoArrange: false)
        try await library.endRecording(uuid, durationMs: 1_000, reason: .stopped)
        let source = VoiceNoteSource(library: library)

        try await source.renameTitle(key(uuid), to: "Zakupy")
        #expect(try await found(source, "zakupy") == [key(uuid)])

        try await library.saveTranscript(
            harness.sentences("Mleko i chleb."), of: uuid, language: "pl", speechModel: nil)
        #expect(try await source.content(for: key(uuid))?.summary.title == "Zakupy")
        #expect(try await found(source, "zakupy chleb") == [key(uuid)])
        await library.close()
    }

    @Test func aNoteThatIsGoneCannotBeRenamed() async throws {
        let harness = try VoiceHarness()
        let library = harness.library()
        let uuid = try await harness.record(library)
        let source = VoiceNoteSource(library: library)
        try await source.delete(key(uuid))

        await #expect(throws: NoteSourceError.notFound) { try await source.renameTitle(key(uuid), to: "x") }
        await #expect(throws: NoteEditingError.unsupported) {
            try await source.renameSpeaker(key(uuid), speakerID: "1", to: "x")
        }
        await library.close()
    }

    /// The source is read while the plugin is switched off: nothing is answered, and nothing is opened again.
    @Test func aClosedLibraryAnswersNothing() async throws {
        let harness = try VoiceHarness()
        let library = harness.library()
        let uuid = try await harness.record(library)
        let source = VoiceNoteSource(library: library)
        await library.close()

        await #expect(throws: VoiceNotesError.closed) { try await source.content(for: key(uuid)) }
        await #expect(throws: VoiceNotesError.closed) { try await source.renameTitle(key(uuid), to: "x") }
    }

    private func found(_ source: VoiceNoteSource, _ query: String) async throws -> [NoteKey] {
        try await source.list(matching: TextNormalizer.query(query), after: nil, limit: 10).items.map(\.id)
    }
}
