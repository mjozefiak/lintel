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

    /// A version in the store is never shown in place of the words.
    @Test(arguments: [false, true])
    func readingAndCopyingShowTheSourcesText(stored: Bool) async throws {
        let s = try await setup(stored: stored)

        #expect(s.document.content?.layers.map(\.markdown) == [words])
        // Copy and export: the text under the note's title.
        #expect(s.model.shownMarkdown(s.document) == "# t\n\n\(words)\n")
    }
}
