import AppKit
import LintelKit
import Testing

@testable import NotesPlugin

/// What the editor shows is what it reported, also after Undo and Redo: the note is saved from the reports.
@MainActor
@Suite(.serialized, .finishesRigs, .timeLimit(.minutes(5)))
struct NoteEditorUndoTests {
    enum Change: String, CaseIterable {
        case deleteParagraph, joinParagraphs, type, severalLines, bold, uppercase, transpose, cut
    }

    @Test("Undo and Redo report the text they bring back", arguments: Change.allCases)
    func undoAndRedoAreReported(change: Change) throws {
        let pasteboard = RecordingPasteboard()
        let controller = NoteEditorController(pasteboard: pasteboard)
        let source = "First paragraph.\n\nSecond paragraph.\n\nThird paragraph."
        controller.setText(source)
        let view = controller.textView
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered,
            defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.contentView = nil }
        window.makeFirstResponder(view)
        var reports: [String] = []
        controller.onEdit = { reports.append($0.text) }

        let second = (source as NSString).range(of: "Second paragraph.")
        view.setSelectedRange(second)
        switch change {
        case .deleteParagraph: view.deleteBackward(nil)
        case .type: view.insertText("Other words", replacementRange: view.selectedRange())
        case .joinParagraphs:
            view.setSelectedRange(NSRange(location: second.location, length: 0))
            view.deleteBackward(nil)
        case .severalLines: view.insertText("one\n\ntwo", replacementRange: view.selectedRange())
        case .bold: controller.perform(.bold)
        case .uppercase: view.uppercaseWord(nil)
        case .transpose:
            view.setSelectedRange(NSRange(location: second.location + 3, length: 0))
            view.transpose(nil)
        case .cut: view.cut(nil)
        }
        let changed = view.string
        #expect(changed != source, "the change has to change the text")
        #expect(reports == [changed], "the change itself, once")
        reports = []

        // The Edit menu's Undo and Redo, which ⌘Z and ⇧⌘Z press too, go up the responder chain.
        #expect(view.tryToPerform(Selector(("undo:")), with: nil))
        #expect(view.string == source, "Undo brings the text back")
        #expect(reports == [source], "Undo is reported, once")
        reports = []
        #expect(view.tryToPerform(Selector(("redo:")), with: nil))
        #expect(view.string == changed, "Redo makes the change again")
        #expect(reports == [changed], "Redo is reported, once")
    }
    @Test("a text set from outside is never reported, also after an Undo")
    func aReplacedTextIsNotAnEdit() throws {
        let controller = NoteEditorController(pasteboard: RecordingPasteboard())
        controller.setText("Before")
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered,
            defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = controller.textView
        defer { window.contentView = nil }
        var reports: [String] = []
        controller.onEdit = { reports.append($0.text) }
        // A change the text view told nobody about, then the store's text arrives.
        controller.textView.textStorage?.replaceCharacters(in: NSRange(location: 0, length: 0), with: "x")
        controller.setText("From the store")

        let manager = try #require(controller.textView.undoManager)
        manager.registerUndo(withTarget: controller) { _ in }
        manager.undo()
        #expect(controller.text == "From the store")
        #expect(reports.isEmpty)
    }

    @Test("Undo never reaches a note that is no longer on the screen", arguments: [true, false])
    func undoStaysInTheShownNote(anotherNoteOpens: Bool) throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered,
            defer: true)
        window.isReleasedWhenClosed = false
        let content = try #require(window.contentView)
        let left = NoteEditorController(pasteboard: RecordingPasteboard())
        left.setText("Note A")
        content.addSubview(left.textView)
        window.makeFirstResponder(left.textView)
        left.textView.insertText("New words. ", replacementRange: NSRange(location: 0, length: 0))
        var reports: [String] = []
        left.onEdit = { reports.append($0.text) }

        left.textView.removeFromSuperview()
        let shown = NoteEditorController(pasteboard: RecordingPasteboard())
        shown.setText("Note B")
        if anotherNoteOpens {
            content.addSubview(shown.textView)
            window.makeFirstResponder(shown.textView)
        }
        let responder = try #require(window.firstResponder)
        for action in ["undo:", "redo:"] { _ = responder.tryToPerform(Selector((action)), with: nil) }

        #expect(left.text == "New words. Note A")
        #expect(shown.text == "Note B")
        #expect(reports.isEmpty)
    }

    // MARK: Several places to undo in

    /// A window that is never ordered in, with nothing in it.
    private func emptyWindow() throws -> (NSWindow, NSView) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered,
            defer: true)
        window.isReleasedWhenClosed = false
        return (window, try #require(window.contentView))
    }

    private func press(_ actions: String..., in window: NSWindow) {
        for action in actions { _ = window.firstResponder?.tryToPerform(Selector((action)), with: nil) }
    }

    @Test("with two editors in the window Undo changes the one with the focus")
    func undoFollowsTheFocus() throws {
        let (window, content) = try emptyWindow()
        let editors = ["Notes", "My notes"].map { text in
            let editor = NoteEditorController(pasteboard: RecordingPasteboard())
            editor.setText(text)
            content.addSubview(editor.textView)
            window.makeFirstResponder(editor.textView)
            editor.textView.insertText("typed ", replacementRange: NSRange(location: 0, length: 0))
            return editor
        }
        window.makeFirstResponder(editors[0].textView)
        press("undo:", in: window)
        #expect(editors.map(\.text) == ["Notes", "typed My notes"])
        press("redo:", in: window)
        window.makeFirstResponder(editors[1].textView)
        press("undo:", in: window)
        #expect(editors.map(\.text) == ["typed Notes", "My notes"])
    }

    @Test("Undo in a text field of the window works, and leaves the note alone")
    func undoInAField() throws {
        let (window, content) = try emptyWindow()
        let editor = NoteEditorController(pasteboard: RecordingPasteboard())
        editor.setText("Note")
        content.addSubview(editor.textView)
        window.makeFirstResponder(editor.textView)
        editor.textView.insertText("typed ", replacementRange: NSRange(location: 0, length: 0))
        let field = NSTextField(string: "Title")
        content.addSubview(field)
        window.makeFirstResponder(field)
        let fieldEditor = try #require(field.currentEditor() as? NSTextView)
        fieldEditor.allowsUndo = true
        fieldEditor.insertText("Other", replacementRange: NSRange(location: 0, length: 5))
        press("undo:", in: window)
        #expect(fieldEditor.string == "Title")
        press("undo:", in: window)
        #expect(editor.text == "typed Note")
    }

    @Test("an editor that shows another note, or the same one again, has nothing left to undo")
    func aReusedEditorForgets() throws {
        let (window, content) = try emptyWindow()
        let editor = NoteEditorController(pasteboard: RecordingPasteboard())
        editor.setText("Note A")
        content.addSubview(editor.textView)
        window.makeFirstResponder(editor.textView)
        editor.textView.insertText("typed ", replacementRange: NSRange(location: 0, length: 0))
        // Off the window, as while the note is read, and back on it.
        editor.textView.removeFromSuperview()
        editor.setText("Note B")
        editor.setText("typed Note A")
        content.addSubview(editor.textView)
        window.makeFirstResponder(editor.textView)
        press("undo:", "redo:", in: window)
        #expect(editor.text == "typed Note A")
    }

    @Test("the store holds what the screen shows: after Undo and Redo, and after leaving for another note")
    func undoReachesTheStore() async throws {
        let r = try ReconRig()
        let (window, content) = try emptyWindow()
        let source = "First.\n\nSecond."
        let doc = try r.rig.seededDocument(r.rig.layer(source))
        let session = NoteEditingSession(
            documentID: .live(r.key, layer: "notes"), writer: r.rig.writer(.existing(docID: doc.id)), model: nil,
            block: nil)
        let editor = NoteEditorController(pasteboard: RecordingPasteboard())
        editor.setText(source)
        session.attach(to: editor)
        content.addSubview(editor.textView)
        window.makeFirstResponder(editor.textView)

        editor.textView.setSelectedRange(NSRange(location: 6, length: 9))
        editor.textView.deleteBackward(nil)
        press("undo:", in: window)
        await session.flush()
        #expect(try r.rig.head(doc.id).body == source)
        press("redo:", in: window)
        await session.flush()
        #expect(try r.rig.head(doc.id).body == "First.")

        editor.textView.removeFromSuperview()
        let next = NoteEditorController(pasteboard: RecordingPasteboard())
        next.setText("Another note")
        content.addSubview(next.textView)
        window.makeFirstResponder(next.textView)
        press("undo:", "redo:", "undo:", in: window)
        await session.flush()
        #expect(editor.text == "First.")
        #expect(next.text == "Another note")
        #expect(try r.rig.head(doc.id).body == "First.")
    }
}
