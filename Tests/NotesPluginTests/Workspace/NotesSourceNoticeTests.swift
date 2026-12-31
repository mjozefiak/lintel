import Foundation
import LintelKit
import Synchronization
import Testing

@testable import NotesPlugin

/// A source that says in its own words why a note is not ready, and can be asked to try again.
private final class NoticeSource: NoteSource, NoteSourceRecognizing {
    let pluginID = PluginID("voicenotes")
    let base: ScriptedNoteSource
    let asked = Mutex<[NoteKey]>([])

    init(_ base: ScriptedNoteSource) { self.base = base }

    func list(matching: NormalizedQuery?, after: NoteCursor?, limit: Int) async throws -> NotePage {
        try await base.list(matching: matching, after: after, limit: limit)
    }
    func exists(_ keys: [NoteKey]) async throws -> Set<NoteKey> { try await base.exists(keys) }
    func content(for key: NoteKey) async throws -> NoteContent? { try await base.content(for: key) }
    func delete(_ key: NoteKey) async throws { try await base.delete(key) }
    func actions(for key: NoteKey) -> [NoteSourceAction] { [] }
    func makeChanges() -> AsyncStream<Void> { base.makeChanges() }
    func recognizeAgain(_ key: NoteKey) async throws { asked.withLock { $0.append(key) } }
}

/// Notes shows the source's sentences in place of the ones written for a meeting's states.
@MainActor
@Suite("Notes states: a source's own sentences", .timeLimit(.minutes(2)))
struct NotesSourceNoticeTests {
    private static let key = Fixtures.key("voicenotes", "v1")

    private static let notice = NoteNotice(
        label: "Waiting for words", message: "There are no words yet.", canRetry: true, offersModels: true)

    private func rig(state: NoteState, notice: NoteNotice?) async -> (NotesWorkspaceModel, NoticeSource) {
        let summary = NoteSummary(
            id: Self.key, kind: .voice, startedAt: Fixtures.epoch.addingTimeInterval(-3600), state: state,
            notice: notice)
        let scripted = ScriptedNoteSource("voicenotes", items: [summary])
        scripted.contents[Self.key] = NoteContent(summary: summary, layers: [], speakers: [], details: [])
        let source = NoticeSource(scripted)
        var environment = NotesWorkspaceModel.Environment(
            library: NoteLibrary(box: SourceBox([source]), store: FakeOverlayStore()),
            pasteboard: RecordingPasteboard(), now: { Fixtures.epoch })
        environment.canDeleteNotes = true
        let model = NotesWorkspaceModel(environment: environment)
        await model.refresh()
        model.open(.live(Self.key))
        await model.loadContent(.live(Self.key))
        return (model, source)
    }

    @Test(arguments: [NoteState.needsModel, .failed, .ready, .partial])
    func theStripSaysWhatTheSourceSays(state: NoteState) async throws {
        let (model, source) = await rig(state: state, notice: Self.notice)

        let strip = try #require(model.strips.first { $0.id == "notice" })
        #expect(strip.text == "There are no words yet.")
        #expect(strip.actions.map(\.id) == ["source.retry", "models.open"])
        // Nothing written for a meeting is said beside it.
        #expect(!model.strips.contains { $0.id == "needsModel" || $0.id == "interrupted" })
        #expect(model.statusLine?.text != "Notes model not installed")
        let row = try #require(model.row(for: .live(Self.key)))
        #expect(ExplorerRowText(presentation: model.presentation).state(of: row).text == "Waiting for words")

        await model.perform("source.retry")
        #expect(source.asked.withLock { $0 } == [Self.key])
    }

    @Test func withoutANoticeTheStatesReadAsBefore() async throws {
        let (model, _) = await rig(state: .needsModel, notice: nil)
        #expect(model.strips.map(\.id) == ["needsModel"])
        #expect(model.statusLine?.text == "Notes model not installed")
    }

    /// A voice note waiting for its words may be deleted; a recording and a meeting being processed may not.
    @Test func aVoiceNoteWaitingForItsWordsCanBeDeleted() async throws {
        let (model, _) = await rig(state: .processing, notice: nil)
        #expect(model.canDelete(.live(Self.key)))
        let (recording, _) = await rig(state: .recording, notice: nil)
        #expect(!recording.canDelete(.live(Self.key)))
    }
}
