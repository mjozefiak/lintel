import AppKit
import Foundation
import LintelKit
import LintelTestSupport
import LintelTestWindows
import SwiftUI
import Testing

@testable import NotesPlugin

/// Where a search result opens: words said in the meeting only take the preview to the Transcript at the sentence,
/// a hit in the notes or the title stays on Notes.
@MainActor
@Suite("Notes: where a search result opens", .timeLimit(.minutes(2)))
struct NotesSearchLandingTests {
    private nonisolated static let said = [
        "Dzień dobry wszystkim.", "Budżet na trzeci kwartał rośnie.", "To tyle na dziś.",
    ]
    private nonisolated static let heard = [NoteLayerMatch(layerID: "transcript", snippet: "Budżet na trzeci kwartał")]
    private nonisolated static let written = [NoteLayerMatch(layerID: "notes", snippet: "Budżet")]

    private struct Rig {
        var model: NotesWorkspaceModel
        var source: ScriptedNoteSource
    }

    /// The titles hold "budzet" so that the scripted source lists them for the query; `titleMatched` is what a row
    /// says about its title.
    private func row(
        _ id: String, _ matches: [NoteLayerMatch] = [], titleMatched: Bool = false, kind: NoteKind = .meeting
    ) -> NoteSummary {
        var summary = Fixtures.summary(
            "meetings", id, secondsAgo: id == "a" ? 10 : 20, title: "budzet \(id)", kind: kind)
        summary.matches = matches
        summary.titleMatched = titleMatched
        return summary
    }

    private func content(_ summary: NoteSummary, notes: String, said: [String]) -> NoteContent {
        let provenance = said.indices.map {
            NoteBlockProvenance(blockIndex: $0, startMs: ($0 + 1) * 1000, segmentRef: "\($0 + 10)")
        }
        return NoteContent(
            summary: summary,
            layers: [
                NoteLayer(id: "notes", author: .agent, markdown: notes, provenance: [], version: "1"),
                NoteLayer(
                    id: "transcript", author: .stt, markdown: said.joined(separator: "\n\n"), provenance: provenance,
                    version: "1"),
            ])
    }

    private func rig(
        _ rows: [NoteSummary], notes: String = "Plan na tydzień.", said: [String] = NotesSearchLandingTests.said,
        actionSources: [any ActionSource] = []
    ) -> Rig {
        let source = ScriptedNoteSource("meetings", items: rows)
        source.contents = Dictionary(
            uniqueKeysWithValues: rows.map { ($0.id, content($0, notes: notes, said: said)) })
        var environment = NotesWorkspaceModel.Environment(
            library: NoteLibrary(box: SourceBox([source])), pasteboard: RecordingPasteboard(),
            saver: ScriptedSaver(), now: { Fixtures.epoch }, locale: Locale(identifier: "pl_PL"))
        // A held read is not a timed-out one.
        environment.clock = ManualClock()
        environment.actionSources = { actionSources }
        return Rig(model: NotesWorkspaceModel(environment: environment), source: source)
    }

    private func search(_ model: NotesWorkspaceModel, _ text: String = "budżet") async {
        model.searchText = text
        await model.runSearch()
    }

    /// What the preview does for the selected row.
    private func show(_ model: NotesWorkspaceModel) async throws -> NoteDocumentModel {
        await model.loadPreview(try #require(model.explorer.selection))
        return try #require(model.previewDocument)
    }

    @Test("what a row says: title or notes is Notes, the transcript alone is the Transcript, nothing is unknown")
    func places() {
        #expect(NotesWorkspaceModel.place(of: row("a", Self.heard)) == .transcript)
        #expect(NotesWorkspaceModel.place(of: row("a", Self.heard, titleMatched: true)) == .notes)
        #expect(NotesWorkspaceModel.place(of: row("a", Self.written + Self.heard)) == .notes)
        #expect(NotesWorkspaceModel.place(of: row("a", [NoteLayerMatch(layerID: "mine", snippet: "x")])) == .notes)
        #expect(NotesWorkspaceModel.place(of: row("a")) == .unknown)
    }

    @Test("words said in the meeting open the Transcript at their sentence, and it asks to be scrolled to")
    func heardOnly() async throws {
        let rig = rig([row("a", Self.heard)])
        await rig.model.refresh()
        await search(rig.model)
        #expect(rig.model.previewTab == .transcript)
        let document = try await show(rig.model)
        #expect(document.layerID == "transcript")
        #expect(document.highlightedBlock == 1)
        #expect(document.takeScroll()?.blockIndex == 1)
    }

    @Test("a note already on screen goes there as soon as the search answers")
    func alreadyRead() async throws {
        let rig = rig([row("a", Self.heard)])
        await rig.model.refresh()
        let document = try await show(rig.model)
        #expect(document.layerID == "notes")
        await search(rig.model)
        #expect(rig.model.previewTab == .transcript)
        #expect(document.layerID == "transcript")
        #expect(document.highlightedBlock == 1)
    }

    @Test(
        "a hit in the notes or in the title stays on Notes",
        arguments: [(written, false), (written + heard, false), (heard, true), ([], true)])
    func notesOrTitle(matches: [NoteLayerMatch], titleMatched: Bool) async throws {
        let rig = rig([row("a", matches, titleMatched: titleMatched)], notes: "Budżet zatwierdzony.")
        await rig.model.refresh()
        await search(rig.model)
        let document = try await show(rig.model)
        #expect(rig.model.previewTab == .notes)
        #expect(document.layerID == "notes")
        #expect(document.highlightedBlock == nil)
        #expect(document.takeScroll() == nil)
    }

    @Test("a row the source had no time to mark: the note's text decides")
    func unmarked() async throws {
        let inNotes = rig([row("a")], notes: "Budżet zatwierdzony.")
        await inNotes.model.refresh()
        await search(inNotes.model)
        let written = try await show(inNotes.model)
        #expect(inNotes.model.previewTab == .notes)
        #expect(written.highlightedBlock == nil)

        let inSpeech = rig([row("a")])
        await inSpeech.model.refresh()
        await search(inSpeech.model)
        let heard = try await show(inSpeech.model)
        #expect(inSpeech.model.previewTab == .transcript)
        #expect(heard.highlightedBlock == 1)
    }

    @Test("words shared out between the title and the notes stay on Notes, though one of them was said")
    func titleAndNotes() async throws {
        var listed = row("a")
        listed.title = "budzet zatwierdzony"
        let rig = rig([listed])
        // Only the row's title holds both words, for the source to list it.
        rig.source.contents[listed.id] = content(row("a"), notes: "Plan zatwierdzony.", said: Self.said)
        await rig.model.refresh()
        await search(rig.model, "budżet zatwierdzony")
        let written = try await show(rig.model)
        #expect(rig.model.previewTab == .notes)
        #expect(written.highlightedBlock == nil)
    }

    @Test("when no one sentence holds the words, the Transcript opens and is scrolled nowhere", arguments: [heard, []])
    func sentenceUnknown(matches: [NoteLayerMatch]) async throws {
        var spread = row("a", matches)
        spread.title = "budzet kwartal"
        let said = ["Budżet rośnie.", "Kwartał się kończy."]
        let rig = rig([spread], said: said)
        // A title that held both words would keep the note on Notes; only the row's one does, for the source to list it.
        rig.source.contents[spread.id] = content(row("a"), notes: "Plan na tydzień.", said: said)
        await rig.model.refresh()
        await search(rig.model, "budżet kwartał")
        let document = try await show(rig.model)
        #expect(rig.model.previewTab == .transcript)
        #expect(document.layerID == "transcript")
        #expect(document.highlightedBlock == nil)
        #expect(document.takeScroll() == nil)
    }

    @Test("arrows read and scroll only the note they stand on")
    func arrows() async throws {
        let rig = rig([row("a", Self.heard), row("b", Self.heard)])
        await rig.model.refresh()
        await search(rig.model)
        _ = try await show(rig.model)
        #expect(rig.source.contentCalls == 1)
        #expect(rig.model.handleListKey(.down))
        #expect(rig.model.previewTab == .transcript)
        #expect(rig.source.contentCalls == 1, "a key press reads nothing by itself")
        let second = try await show(rig.model)
        #expect(rig.source.contentCalls == 2)
        #expect(Array(rig.model.documents.keys) == [second.id])
        #expect(second.takeScroll()?.blockIndex == 1)
    }

    @Test("the tab the user went to stays when the same search is read again")
    func userStays() async throws {
        let rig = rig([row("a", Self.heard)])
        await rig.model.refresh()
        await search(rig.model)
        _ = try await show(rig.model)
        rig.model.selectPreviewTab(.notes)
        await rig.model.refresh()
        #expect(rig.model.previewTab == .notes)
    }

    @Test("a tab chosen while the note is still being read wins", arguments: [heard, []])
    func chosenWhileReading(matches: [NoteLayerMatch]) async throws {
        let rig = rig([row("a", matches)])
        await rig.model.refresh()
        await search(rig.model)
        let gate = Gate()
        gate.hold()
        rig.source.contentGate = gate
        let model = rig.model
        let id = try #require(model.explorer.selection)
        let read = Task { await model.loadPreview(id) }
        await gate.held.wait(atLeast: 1)
        model.selectPreviewTab(.notes)
        gate.release()
        await read.value
        #expect(model.previewTab == .notes)
        #expect(model.previewDocument?.layerID == "notes")
    }

    @Test("a hit in the meeting's words leaves the Actions tab, as Show in Transcript does")
    func leavesActions() async throws {
        let actions = ScriptedActionSource()
        let rig = rig([row("a", Self.heard)], actionSources: [actions])
        await rig.model.refresh()
        let note = Fixtures.key("meetings", "a")
        let following = Task { await rig.model.actions.follow(note) }
        defer { following.cancel() }
        await waitUntil { rig.model.actions.loadedNote == note }
        rig.model.actions.selectTab(true)
        #expect(rig.model.actions.isTabSelected)
        await search(rig.model)
        #expect(!rig.model.actions.isTabSelected)
        #expect(rig.model.previewTab == .transcript)
    }

    @Test("a longer query that is in the notes brings the same note back to Notes")
    func theHitMoves() async throws {
        let rig = rig([row("a", Self.heard)])
        await rig.model.refresh()
        await search(rig.model)
        let document = try await show(rig.model)
        #expect(document.layerID == "transcript")
        rig.source.items = [row("a", Self.written)]
        await search(rig.model, "budże")
        #expect(rig.model.previewTab == .notes)
        #expect(document.layerID == "notes")
    }

    @Test("a row picked while the search is still being read is judged by the search's own answer")
    func oldRows() async throws {
        let rig = rig([row("a"), row("b")], notes: "Budżet zatwierdzony.")
        await rig.model.refresh()
        rig.source.items = [row("a", Self.heard), row("b", Self.heard)]
        let gate = Gate()
        gate.hold()
        rig.source.listGate = gate
        let model = rig.model
        model.searchText = "budżet"
        let running = Task { await model.runSearch() }
        await gate.held.wait(atLeast: 1)
        #expect(model.handleListKey(.down))
        #expect(model.previewTab == .notes)
        gate.release()
        await running.value
        #expect(model.previewTab == .transcript)
    }

    @Test("Return on a result keeps the Transcript and its sentence in the full window")
    func opened() async throws {
        let rig = rig([row("a", Self.heard)])
        await rig.model.refresh()
        await search(rig.model)
        let document = try await show(rig.model)
        #expect(rig.model.handleListKey(.open))
        #expect(rig.model.openedID == document.id)
        #expect(document.layerID == "transcript")
        #expect(document.highlightedBlock == 1)
    }

    @Test("Return before the note is read still ends on the sentence")
    func openedBeforeTheRead() async throws {
        let rig = rig([row("a", Self.heard)])
        await rig.model.refresh()
        await search(rig.model)
        let gate = Gate()
        gate.hold()
        rig.source.contentGate = gate
        let model = rig.model
        let id = try #require(model.explorer.selection)
        let read = Task { await model.loadPreview(id) }
        await gate.held.wait(atLeast: 1)
        model.open(id)
        gate.release()
        await read.value
        #expect(model.documents[id]?.layerID == "transcript")
        #expect(model.documents[id]?.highlightedBlock == 1)
    }

    @Test("a dictation found by its words keeps its preview as it was")
    func dictation() async throws {
        let rig = rig([row("a", [NoteLayerMatch(layerID: "original", snippet: "x")], kind: .dictation)])
        await rig.model.refresh()
        await search(rig.model)
        #expect(rig.model.previewTab == .notes)
    }

    @Test("the full window, opened on a sentence the preview went to, is scrolled to it")
    func fullWindowScrolls() async throws {
        let lines = (0..<200).map { "Zdanie numer \($0)." }
        let rig = rig([row("a", Self.heard)], said: lines)
        await rig.model.refresh()
        let document = try await show(rig.model)
        document.showQuote(ActionQuote(text: "", startMs: 151_000, segmentRef: "160"))
        #expect(document.highlightedBlock == 150)
        _ = document.takeScroll()

        let panel = OffScreenPanel(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 500, height: 300),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        panel.contentView = NSHostingView(rootView: NoteDocumentBody(model: rig.model, document: document))
        panel.show()
        await pollUntil("the text to be scrolled to the sentence") {
            (scrollView(in: panel.contentView)?.documentVisibleRect.origin.y ?? 0) > 1000
        }
    }

    private func scrollView(in view: NSView?) -> NSScrollView? {
        guard let view else { return nil }
        if let scroll = view as? NSScrollView { return scroll }
        return view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }
}
