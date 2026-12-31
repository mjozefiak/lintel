import AppKit
import LintelTestSupport
import SwiftUI
import Testing

@testable import NotesPlugin

/// The views are hosted outside any window: nothing shows and nothing takes the keyboard.
@MainActor
private func textViews(in view: NSView) -> [NSTextView] {
    (view as? NSTextView).map { [$0] } ?? view.subviews.flatMap { textViews(in: $0) }
}

@MainActor
private func drawn(_ host: NSView) async -> [NSTextView] {
    for _ in 0..<20 {
        host.layoutSubtreeIfNeeded()
        await Task.yield()
    }
    return textViews(in: host)
}

@MainActor
@Suite("Notes: the field of My notes through a wait", .serialized, .finishesRigs, .timeLimit(.minutes(5)))
struct NotesLateNoteViewTests {
    @Test("the field and its selection are the same ones while the note waits", arguments: [false, true])
    func fieldStays(preview: Bool) async throws {
        let note = try SlowNote()
        defer { note.end() }
        let model = note.model
        await model.refresh()
        model.select(row: note.id)
        let document: NoteDocumentModel
        let host: NSView
        if preview {
            model.selectPreviewTab(.mine)
            await model.loadPreview(note.id)
            document = try #require(model.previewDocument)
            model.prepareMyNotes(document)
            host = NSHostingView(rootView: NotePreviewView(model: model).frame(width: 600, height: 500))
        } else {
            document = try await note.open()
            model.showMyNotes(document)
            host = NSHostingView(rootView: NoteDocumentView(model: model, document: document))
        }
        host.frame = NSRect(x: 0, y: 0, width: 600, height: 500)
        let pad = try #require(document.myNotes)
        pad.edit(NoteEditorEdit(text: "- moje zdanie", range: 0..<13, changeInLength: 13))
        await pad.flush()
        let field = try #require(await drawn(host).first)
        try #require(field.string.contains("moje zdanie"))
        field.setSelectedRange(NSRange(location: 2, length: 4))

        let calls = note.rig.source.contentCalls
        let gate = Gate()
        note.rig.source.contentBehavior = .hangs
        note.publishNew()
        let read = Task { await model.loadContent(note.id) }
        try await note.started(calls + 1)
        gate.hold()
        note.rig.source.contentGate = gate
        note.rig.source.contentBehavior = .answers
        note.clock.advance(by: .milliseconds(150))
        await read.value
        try await note.started(calls + 2)
        try #require(document.isAwaited)

        let waiting = await drawn(host)
        #expect(waiting.first === field)
        #expect(field.selectedRange() == NSRange(location: 2, length: 4))
        gate.release()
        #expect(await waitForObserved("the new text") { document.phase == .loaded })
        let after = await drawn(host)
        #expect(after.first === field)
        #expect(field.selectedRange() == NSRange(location: 2, length: 4))
    }
}
