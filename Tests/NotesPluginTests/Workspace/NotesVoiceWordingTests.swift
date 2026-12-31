import Foundation
import LintelKit
import LintelUI
import Testing

@testable import NotesPlugin

/// A voice note is called a voice note, never a meeting.
@MainActor
@Suite("Voice notes: what Notes calls them", .timeLimit(.minutes(2)))
struct NotesVoiceWordingTests {
    private static let key = Fixtures.key("voicenotes", "v1")

    private func summary(title: String? = nil) -> NoteSummary {
        NoteSummary(id: Self.key, kind: .voice, title: title, startedAt: Fixtures.epoch.addingTimeInterval(-3600))
    }

    @Test func theRowTheTitleAndTheIconAreAVoiceNotes() {
        let presentation = NoteRowPresentation(locale: Locale(identifier: "en_US"))
        #expect(ExplorerRowText.kindWord(summary()) == "Voice note")
        #expect(presentation.title(summary()) == "Untitled voice note")
        #expect(NoteMarkdownExport.displayTitle(summary()) == "Untitled voice note")
        #expect(presentation.title(summary(title: "Zakupy")) == "Zakupy")
        #expect(presentation.paletteDetail(summary(), now: Fixtures.epoch).hasSuffix("· voice note"))
        #expect(NoteKind.voice.symbolName == "waveform")
    }

    private func request(hasEdits: Bool) async throws -> NotesWorkspaceModel.DeleteRequest {
        let scripted = ScriptedNoteSource("voicenotes", items: [summary(title: "Zakupy")])
        var environment = NotesWorkspaceModel.Environment(
            library: NoteLibrary(box: SourceBox([scripted]), store: FakeOverlayStore()),
            pasteboard: RecordingPasteboard(), now: { Fixtures.epoch })
        environment.canDeleteNotes = true
        let model = NotesWorkspaceModel(environment: environment)
        await model.refresh()
        await model.requestDelete(.live(Self.key))
        var request = try #require(model.pendingDelete)
        request.hasEdits = hasEdits
        return request
    }

    @Test(arguments: [false, true])
    func theDeleteSheetIsAboutARecordingAndItsWords(hasEdits: Bool) async throws {
        let request = try await request(hasEdits: hasEdits)
        #expect(request.subject == .voiceNote)

        let sheet = NoteDeleteConfirmation.make(request)

        #expect(String(localized: sheet.prompt) == "Delete “Zakupy”?")
        #expect(String(localized: sheet.confirmTitle) == "Delete Voice Note")
        #expect(
            String(localized: sheet.detail)
                == (hasEdits
                    ? "The recording, its words and your comments are removed from this Mac. This can’t be undone."
                    : "The recording and its words are removed from this Mac. This can’t be undone."))
    }

    /// Before the source appeared there was no voice note; a source that then does not answer has no number, not 0.
    @Test func aVoiceSourceThatAppearsAndDoesNotAnswerHasNoNumber() async {
        let explorer = ExplorerModel()
        let meetings = ScriptedNoteSource("meetings", items: [Fixtures.summary("meetings", "a", secondsAgo: 100)])
        explorer.setCounts(await NoteLibrary(box: SourceBox([meetings])).counts())
        #expect(explorer.counts.voice == 0)
        let voice = ScriptedNoteSource("voicenotes", items: [])
        voice.behavior = .throwsError

        explorer.setCounts(await NoteLibrary(box: SourceBox([meetings, voice])).counts())
        #expect(explorer.counts.voice == nil)

        // A number it did give is kept while it does not answer again.
        voice.behavior = .answers
        explorer.setCounts(await NoteLibrary(box: SourceBox([meetings, voice])).counts())
        voice.behavior = .throwsError
        explorer.setCounts(await NoteLibrary(box: SourceBox([meetings, voice])).counts())
        #expect(explorer.counts.voice == 0)
    }
}
