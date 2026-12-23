import Foundation
import LintelKit
import Testing

@testable import NotesPlugin

/// A layer with `isEditable == false` (the exact words of a voice note): every way of writing a version of it is
/// refused, also when a version of it is already in the store; reading stays. All data is synthetic.
@MainActor
@Suite(.finishesRigs) struct ReadOnlyLayerTests {
    private let words = "We ship on Friday.\n\nMarek owns the invoice."

    private struct Setup {
        let r: ReconRig
        let model: NotesWorkspaceModel
        let item: NoteItemID
        let document: NoteDocumentModel
        let asked: CommentBox<[ReviseCall]>
        /// The version already in the store, when the test made one.
        let stored: DocumentRecord?
    }

    private func layer(editable: Bool) -> NoteLayer {
        NoteLayer(id: "words", author: .stt, markdown: words, version: "w1", isEditable: editable)
    }

    /// `stored`: the layer has a version with an edit and an open comment, made while it could still be edited.
    private func setup(stored: Bool) async throws -> Setup {
        let r = try ReconRig()
        var record: DocumentRecord?
        if stored {
            let document = try await r.editedOverlay(layer(editable: true), text: "Another text.")
            try r.rig.addComment(doc: document.id, anchorRevision: try r.rig.head(document.id).id)
            record = document
        }
        r.publish([layer(editable: false)])
        var environment = NotesWorkspaceModel.Environment(library: r.library, pasteboard: RecordingPasteboard())
        environment.registry = r.registry
        let store = r.store
        environment.overlayHeads = { item in (try? NoteOverlayContent.heads(for: item, in: store)) ?? [] }
        environment.canEditNotes = true
        environment.installComments(store: { store })
        environment.installHistory(store: { store })
        environment.installWriting(
            store: { store }, registry: r.registry, settings: r.rig.harness.settings, clock: r.rig.clock)
        let asked = CommentBox([ReviseCall]())
        environment.revise = { call in
            asked.value.append(call)
            return .queued
        }
        environment.makeEditingSession = { content, layerID, document in
            NoteEditingSession.make(
                content: content, layerID: layerID, store: store, registry: r.registry, model: document,
                readOnly: false)
        }
        let model = NotesWorkspaceModel(environment: environment)
        let item = NoteItemID.live(r.key)
        model.open(item)
        await model.loadContent(item)
        let document = try #require(model.documents[item])
        #expect(document.layerID == "words")
        return Setup(r: r, model: model, item: item, document: document, asked: asked, stored: record)
    }

    @Test func nothingIsSeededForIt() async throws {
        let s = try await setup(stored: false)
        let content = s.r.rig.content(layers: [layer(editable: false)])
        #expect(!OverlaySeeder.canSeed(state: .ready, layer: layer(editable: false)))
        #expect(OverlaySeeder.plan(content: content, layerID: "words") == nil)
    }

    @Test(arguments: [false, true])
    func theEditorIsNotOffered(stored: Bool) async throws {
        let s = try await setup(stored: stored)

        #expect(!s.model.canEdit(s.document))
        s.model.beginEditing(s.item)
        #expect(!s.document.isEditing)
        let content = try #require(s.document.content)
        #expect(
            NoteEditingSession.make(
                content: content, layerID: "words", store: s.r.store, registry: s.r.registry, model: s.document,
                readOnly: false) == nil)
    }

    /// An author mark means "a version exists", which turns the pen on for other layers; not for this one.
    @Test func anAuthorMarkDoesNotTurnTheEditorOn() async throws {
        let s = try await setup(stored: true)
        let marks = NoteOverlayContent.attributions(heads: try NoteOverlayContent.heads(for: s.item, in: s.r.store))
        #expect(marks["words"] != nil)
        s.document.apply(try #require(s.document.content), attributions: marks, proposals: [:])

        #expect(!s.model.canEdit(s.document))
    }

    @Test(arguments: [false, true])
    func commentingIsRefused(stored: Bool) async throws {
        let s = try await setup(stored: stored)

        #expect(!s.model.canWriteComments(s.document))
        #expect(!s.model.canWriteCommentsIgnoringLock(s.document))
        let added = await s.model.addComment(body: "c", selection: NSRange(location: 0, length: 2), buffer: words)
        #expect(!added)
        if let thread = s.document.commentThreads.first {
            let replied = await s.model.reply(to: thread, body: "r")
            #expect(!replied)
            await s.model.setStatus(.resolved, of: thread)
        }
        if let record = s.stored {
            let comments = try s.r.store.comments(of: record.id)
            #expect(comments.map(\.body) == ["c"])
            #expect(comments.map(\.status) == [.open])
        } else {
            #expect(try s.r.store.liveDocument(key: s.r.key, layer: "words") == nil)
        }
    }

    /// Restore, and Apply and Discard of a proposal, which are offered the same way.
    @Test func restoreIsRefused() async throws {
        let s = try await setup(stored: true)
        let record = try #require(s.stored)
        await s.model.loadHistory(for: s.item)
        guard case .loaded(let snapshot) = s.document.history else {
            Issue.record("The history of the stored version was not read")
            return
        }
        let first = try #require(snapshot.revisions.last)
        let before = try s.r.rig.head(record.id).id

        #expect(!s.model.canRestore(s.document, snapshot))
        #expect(!s.model.canResolveProposals(s.document, snapshot))
        await s.model.restore(revisionID: first.id)

        #expect(try s.r.rig.head(record.id).id == before)
    }

    @Test func theAgentIsNotAsked() async throws {
        let s = try await setup(stored: true)
        await s.model.refreshComments(s.item)
        let thread = try #require(s.document.commentThreads.first)

        #expect(!s.model.canRevise)
        #expect(!s.model.canAskAgent(s.document))
        await s.model.revise()
        await s.model.askAgent(thread)

        #expect(s.asked.value.isEmpty)
    }

    /// The source's text may move: a layer nobody may change gets neither a version of it nor a proposal (a
    /// proposal is what a stored version with the user's edit would get).
    @Test(arguments: [false, true])
    func aNewTextFromTheSourceWritesNoVersion(edited: Bool) async throws {
        let r = try ReconRig()
        let first = layer(editable: true)
        let document =
            edited ? try await r.editedOverlay(first, text: "Edited.") : try r.rig.seededDocument(first)
        let before = try r.store.revisions(of: document.id).count
        r.publish([NoteLayer(id: "words", author: .stt, markdown: "New words.", version: "w2", isEditable: false)])

        let result = await r.reconciler.reconcile(r.key)

        #expect(result == .reconciled([:]))
        #expect(try r.store.revisions(of: document.id).count == before)
    }

    /// Export All writes what saving the one note writes: the source's text. A source that does not answer cannot
    /// say the layer is fixed, and the note is still there, with what the store has. A layer that can be edited is
    /// exported from the store whatever the source says.
    @Test(arguments: [(true, false), (false, false), (true, true)])
    func exportAllWritesTheSourcesText(sourceAnswers: Bool, editable: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appending(
            path: "lintel-notes-fixed-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = ScriptedNoteSource("meetings")
        let key = NoteKey(pluginID: "meetings", id: "m1")
        let summary = NoteSummary(
            id: key, kind: .meeting, title: "Sync", startedAt: Date(timeIntervalSince1970: 1), state: .ready)
        source.contents[key] = NoteContent(
            summary: summary,
            layers: [NoteLayer(id: "notes", author: .stt, markdown: words, version: "v1", isEditable: editable)])
        source.items = [summary]
        if !sourceAnswers { source.contentBehavior = .throwsError }
        let plugin = NotesPlugin(
            context: makeContext(
                storage: root.appending(path: "notes", directoryHint: .isDirectory), keychain: MemoryKeychain(),
                noteSources: { [source] }))
        plugin.library.open()
        try #require(plugin.library.store).insertDocument(.overlay("m1", body: "Another text."))

        let outcome = try await plugin.exportAllNotes(to: root.appending(path: "Export", directoryHint: .isDirectory))

        #expect(outcome.noteCount == 1)
        let files = try FileManager.default.contentsOfDirectory(atPath: outcome.folder.path)
            .filter { $0.hasSuffix(".md") }
        #expect(files.count == 1)
        let file = outcome.folder.appending(path: try #require(files.first))
        let expected = sourceAnswers && !editable ? words : "Another text."
        #expect(try String(contentsOf: file, encoding: .utf8) == expected)
    }

    /// A version in the store is never shown in place of the words.
    @Test(arguments: [false, true])
    func readingAndCopyingShowTheSourcesText(stored: Bool) async throws {
        let s = try await setup(stored: stored)

        #expect(s.document.content?.layers.map(\.markdown) == [words])
        // Copy and export: the text under the note's title.
        #expect(s.model.shownMarkdown(s.document) == "# t\n\n\(words)\n")
    }
}
