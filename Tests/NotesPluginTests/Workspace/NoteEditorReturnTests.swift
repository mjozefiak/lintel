import AppKit
import LintelKit
import LintelTestSupport
import LintelTestWindows
import SwiftUI
import Testing

@testable import NotesPlugin

/// What the window shows: the note, or another page over it (Settings), as in the main window.
@MainActor @Observable
private final class Page {
    var showsNote = true
}

private struct Host: View {
    let model: NotesWorkspaceModel
    let page: Page

    var body: some View {
        VStack {
            if page.showsNote, let id = model.currentID, let document = model.documents[id] {
                NoteDocumentView(model: model, document: document).id(id)
            } else {
                Text(verbatim: "Settings")
            }
        }
        .environment(NoteViewPreferences())
        .environment(\.notesAnimationsDisabled, true)
    }
}

/// The editor's view is made again while the note is still being edited: Settings and back, or the window closed and
/// opened. It starts from the newest text, so the next key never replaces what was typed before.
@MainActor
@Suite(.serialized, .finishesRigs, .timeLimit(.minutes(5)))
struct NoteEditorReturnTests {
    enum Way: String, CaseIterable { case anotherPage, anotherWindow }
    /// The last two are a source's text: the first key makes the user's copy of it.
    enum Kind: String, CaseIterable {
        case note, myNotes, writtenNotes, dictation

        var layer: String {
            switch self {
            case .note: "body"
            case .myNotes: NotesStore.mineLayer
            case .writtenNotes: "notes"
            case .dictation: "cleaned"
            }
        }
    }

    private func model(_ r: ReconRig) -> NotesWorkspaceModel {
        var environment = NotesWorkspaceModel.Environment(library: r.library, pasteboard: RecordingPasteboard())
        environment.registry = r.registry
        let store = r.store
        environment.overlayHeads = { item in (try? NoteOverlayContent.heads(for: item, in: store)) ?? [] }
        environment.installWriting(
            store: { store }, registry: r.registry, settings: r.rig.harness.settings, clock: r.rig.clock)
        return NotesWorkspaceModel(environment: environment)
    }

    private func window(_ model: NotesWorkspaceModel, _ page: Page) -> NSWindow {
        let window = OffScreenWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 900, height: 600), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Host(model: model, page: page))
        window.show()
        return window
    }

    private func editor(in view: NSView?) -> NoteEditorTextView? {
        guard let view else { return nil }
        if let found = view as? NoteEditorTextView { return found }
        for sub in view.subviews { if let found = editor(in: sub) { return found } }
        return nil
    }

    private func shownEditor(_ window: NSWindow) async throws -> NoteEditorTextView {
        #expect(await pollUntil("the editor") { editor(in: window.contentView) != nil })
        return try #require(editor(in: window.contentView))
    }

    private func type(_ text: String, atTheEndOf view: NoteEditorTextView) {
        view.insertText(text, replacementRange: NSRange(location: (view.string as NSString).length, length: 0))
    }

    @Test("coming back shows the newest text, and the next key keeps it", arguments: Way.allCases, Kind.allCases)
    func theNewestTextComesBack(way: Way, kind: Kind) async throws {
        for (isWritten, saveFails) in [(true, false), (false, false), (false, true)] {
            let r = try ReconRig()
            let model = model(r)
            let key = try publish(kind, r)
            await model.refresh()
            let id = NoteItemID.live(key)
            model.open(id)
            await model.loadContent(id)
            let document = try #require(model.documents[id])
            if kind == .myNotes {
                model.showMyNotes(document)
            } else if !document.isEditing {
                model.beginEditing(id)
            }
            let page = Page()
            var window = window(model, page)
            defer { window.close() }

            // The first round makes the copy of a source's text, the second one edits the copy.
            for round in 1...2 {
                let first = try await shownEditor(window)
                type(" Round \(round).", atTheEndOf: first)
                let typed = first.string
                if kind != .myNotes { #expect(typed.hasPrefix("Start.")) }
                if saveFails { try r.rig.failNextInsert(body: typed) }
                if isWritten || saveFails { await r.registry.flushAll() }

                switch way {
                case .anotherPage:
                    page.showsNote = false
                    #expect(await pollUntil("the other page") { editor(in: window.contentView) == nil })
                    page.showsNote = true
                case .anotherWindow:
                    window.contentView = nil
                    window.close()
                    window = self.window(model, page)
                }
                let second = try await shownEditor(window)
                #expect(second !== first)
                #expect(second.string == typed, "round \(round), written \(isWritten), failed \(saveFails)")
                if saveFails { try r.rig.clearFault() }
                type("!", atTheEndOf: second)
                await r.registry.flushAll()
                let stored = try #require(try r.store.liveDocument(key: key, layer: kind.layer))
                #expect(
                    try r.rig.head(stored.id).body == typed + "!",
                    "round \(round), written \(isWritten), failed \(saveFails)")
            }
        }
    }

    /// The note whose text starts with "Start.", in the source or in the store.
    private func publish(_ kind: Kind, _ r: ReconRig) throws -> NoteKey {
        switch kind {
        case .note:
            return try r.store.createManualNote(body: "Start.", now: Date())
        case .myNotes:
            r.publish([r.rig.layer("Ship it.", id: "notes", version: "n1")])
        case .writtenNotes:
            r.publish([r.rig.layer("Start.", id: "notes", version: "n1")])
        case .dictation:
            var content = r.rig.content(layers: [
                r.rig.layer("Start.", id: "cleaned", version: "c1"),
                r.rig.layer("start", id: "original", version: "o1", author: .stt),
            ])
            content.summary = NoteSummary(
                id: r.key, kind: .dictation, title: "t", startedAt: r.rig.started, state: .ready)
            r.source.contents[r.key] = content
            r.source.items = [content.summary]
        }
        return r.key
    }

    private func session(_ r: ReconRig, _ doc: DocumentRecord) -> NoteEditingSession {
        NoteEditingSession(
            documentID: .live(r.key, layer: "notes"), writer: r.rig.writer(.existing(docID: doc.id)), model: nil,
            block: nil, startText: "agent")
    }

    @Test("a head moved without typing wins over the text the edit started from")
    func aReconciliationWins() async throws {
        let r = try ReconRig()
        let doc = try r.rig.seededDocument(r.rig.layer("agent", version: "n1"))
        let session = session(r, doc)
        let outcome = try await session.writer.reconcile(layer: r.rig.layer("agent again", version: "n2"))
        guard case .applied = outcome else {
            Issue.record("the source's text was not applied: \(outcome)")
            return
        }
        #expect(session.startText == "agent again")
    }

    @Test("Restore wins over the typed text, typing after it wins over Restore; a proposal changes nothing")
    func restoreThenTyping() async throws {
        let r = try ReconRig()
        let doc = try r.rig.seededDocument(r.rig.layer("agent", version: "n1"))
        let session = session(r, doc)
        let first = try #require(try r.store.revisions(of: doc.id).first { $0.body == "agent" })
        session.handle(NoteEditorEdit(text: "typed", range: 0..<5, changeInLength: 0))
        #expect(session.startText == "typed")
        await session.flush()
        // The user wrote here, so the source's new text is kept as a proposal and the note stays.
        _ = try await session.writer.reconcile(layer: r.rig.layer("agent again", version: "n2"))
        #expect(session.startText == "typed")
        try await session.writer.restore(revisionID: first.id)
        #expect(session.startText == "agent")
        session.handle(NoteEditorEdit(text: "agent, typed", range: 5..<12, changeInLength: 7))
        #expect(session.startText == "agent, typed")
    }

    @Test("an applied proposal and an agent's result win over the typed text, typing after them wins again")
    func appliedTextThenTyping() async throws {
        let r = try ReconRig()
        let doc = try r.rig.seededDocument(r.rig.layer("agent", version: "n1"))
        let session = session(r, doc)
        session.handle(NoteEditorEdit(text: "typed", range: 0..<5, changeInLength: 0))
        await session.flush()
        let proposal = try await session.writer.appendProposal(author: .agent, body: "proposed")
        #expect(session.startText == "typed")
        try await session.writer.applyProposal(id: proposal, expectingHead: try r.rig.head(doc.id).id)
        #expect(session.startText == "proposed")
        session.handle(NoteEditorEdit(text: "proposed, typed", range: 8..<15, changeInLength: 7))
        #expect(session.startText == "proposed, typed")
        await session.flush()
        try await session.writer.appendApplied(author: .agent, body: "revised")
        #expect(session.startText == "revised")
        #expect(try r.rig.head(doc.id).body == "revised")
    }

    @Test("an edit a read-only note refused is not the text it comes back with")
    func aRefusedEditIsNotShownAgain() throws {
        let r = try ReconRig()
        let doc = try r.rig.seededDocument(r.rig.layer("agent", version: "n1"))
        let session = NoteEditingSession(
            documentID: .live(r.key, layer: "notes"), writer: r.rig.writer(.existing(docID: doc.id)), model: nil,
            block: .readOnly, startText: "agent")
        session.handle(NoteEditorEdit(text: "typed", range: 0..<5, changeInLength: 0))
        #expect(session.startText == "agent")
    }
}
