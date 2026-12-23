import Foundation
import LintelKit
import Testing

@testable import NotesPlugin

/// The "Voice Notes" collection (LIN-139): what it lists, its count, and the sidebar row that exists only while a
/// voice-note source does. All data is synthetic.
@MainActor
@Suite("Notes: the Voice Notes collection")
struct VoiceCollectionTests {
    private func meetings() -> ScriptedNoteSource {
        ScriptedNoteSource("meetings", items: [Fixtures.summary("meetings", "a", secondsAgo: 100)])
    }

    private func voice() -> ScriptedNoteSource {
        ScriptedNoteSource(
            "voicenotes",
            items: [
                Fixtures.summary("voicenotes", "v1", secondsAgo: 200, kind: .voice),
                Fixtures.summary("voicenotes", "v2", secondsAgo: 300, kind: .voice),
            ])
    }

    private func model(
        _ box: SourceBox, collection: NoteCollection = .all, settings: PluginSettings? = nil
    ) async -> NotesWorkspaceModel {
        let library = NoteLibrary(box: box)
        var environment = NotesWorkspaceModel.Environment(library: library, pasteboard: RecordingPasteboard())
        environment.settings = settings
        let model = NotesWorkspaceModel(environment: environment)
        if collection != .all { model.prepareCollection(collection) }
        await model.refresh()
        return model
    }

    private func storedVoice() -> PluginSettings {
        let settings = PluginSettings(pluginID: "notes", store: MemorySettings())
        settings.set("voice", for: NotesSettingsKey.explorerCollection)
        return settings
    }

    @Test func itHoldsWhatTheVoiceSourceOwnsAndCopiesOfVoiceKind() {
        let voice = NoteCollection.voice
        #expect(voice.rawValue == "voice")
        #expect(voice.contains(key: Fixtures.key("voicenotes", "v1")))
        #expect(voice.contains(key: Fixtures.key("elsewhere", "v1"), kind: .voice))
        #expect(!voice.contains(key: Fixtures.key("meetings", "a"), kind: .meeting))
        #expect(!voice.contains(key: Fixtures.key("dictation", "s/1"), kind: .dictation))
        #expect(voice.includesSource("voicenotes"))
        #expect(!voice.includesSource("meetings"))
        #expect(!NoteCollection.meetings.includesSource("voicenotes"))
        #expect(!NoteCollection.dictations.contains(key: Fixtures.key("voicenotes", "v1"), kind: .voice))
    }

    @Test func itsListAndItsCountAgree() async {
        let library = NoteLibrary(box: SourceBox([meetings(), voice()]), store: FakeOverlayStore())
        let listing = await library.list(matching: nil, after: nil, limit: 50, collection: .voice)
        let counts = await library.counts()

        #expect(listing.rows.map(\.id.key.id) == ["v1", "v2"])
        #expect(listing.total == 2)
        #expect(counts.voice == 2)
        #expect(counts.all == 3)
    }

    @Test func aVoiceSourceThatDoesNotAnswerHasNoCountNotAZero() async {
        let source = voice()
        source.behavior = .throwsError
        let library = NoteLibrary(box: SourceBox([meetings(), source]), store: FakeOverlayStore())

        let counts = await library.counts()

        #expect(counts.voice == nil)
        #expect(counts.all == nil)
        #expect(counts.meetings == 1)
        let explorer = ExplorerModel()
        explorer.setCounts(counts)
        #expect(explorer.counts.count(of: .voice) == nil)
    }

    @Test func theCountKnownBeforeStaysWhileTheSourceDoesNotAnswer() async {
        let source = voice()
        let library = NoteLibrary(box: SourceBox([source]), store: FakeOverlayStore())
        let explorer = ExplorerModel()
        explorer.setCounts(await library.counts())
        source.behavior = .throwsError

        explorer.setCounts(await library.counts())

        #expect(explorer.counts.voice == 2)
    }

    @Test func theSidebarRowIsThereOnlyWithAVoiceSourceEvenWhenEmpty() async {
        let without = await model(SourceBox([meetings()]))
        let empty = await model(SourceBox([meetings(), ScriptedNoteSource("voicenotes", items: [])]))

        #expect(without.sidebarRows.map(\.collection) == [.all, .meetings, .dictations])
        #expect(empty.sidebarRows.map(\.collection) == [.all, .meetings, .voice, .dictations])
        #expect(empty.sidebarRows.map(\.symbol) == ["note.text", "person.2", "waveform", "mic"])
        #expect(empty.sidebarCount(of: .voice) == 0)
    }

    /// The source is gone (the plugin was switched off) while its list was shown: All notes, with the stored choice
    /// left as it was.
    @Test func withoutTheSourceAStoredVoiceSelectionShowsAllNotes() async {
        let settings = storedVoice()

        let shown = await model(SourceBox([meetings()]), settings: settings)

        #expect(shown.collection == .all)
        #expect(shown.rows.map(\.id.key.id) == ["a"])
        #expect(settings.string(NotesSettingsKey.explorerCollection) == "voice")
    }

    @Test func withTheSourceAStoredVoiceSelectionShowsItsList() async {
        let shown = await model(SourceBox([meetings(), voice()]), settings: storedVoice())

        #expect(shown.collection == .voice)
        #expect(shown.rows.map(\.id.key.id) == ["v1", "v2"])
        #expect(shown.statusSummary == "2 voice notes")
    }

    @Test func theEmptyListAndTheSearchNameTheCollection() {
        #expect(NoteListView.title(of: .voice) == "Voice Notes")
        #expect(
            ExplorerEmptyContent.library(collection: .voice, meetingsOn: false, dictationOn: false, shortcut: nil)
                == ExplorerEmptyContent(message: "Voice notes you record appear here."))
        let nothing = ExplorerEmptyContent.noResults(query: "x", collection: .voice)
        #expect(nothing.message == "No notes match “x” in Voice Notes.")
        #expect(nothing.action == .searchAllNotes)
    }
}
