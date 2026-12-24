import AppKit
import LintelKit
import Testing

@testable import NotesPlugin

/// What the editor shows is what it reported, also after Undo and Redo: the note is saved from the reports.
@MainActor
@Suite(.serialized)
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
    @Test("a text set from outside is never reported, also when something else in the window is undone")
    func aReplacedTextIsNotAnEdit() throws {
        let controller = NoteEditorController(pasteboard: RecordingPasteboard())
        controller.setText("Before")
        var reports: [String] = []
        controller.onEdit = { reports.append($0.text) }
        // A change the text view told nobody about, then the store's text arrives.
        controller.textView.textStorage?.replaceCharacters(in: NSRange(location: 0, length: 0), with: "x")
        controller.setText("From the store")

        let other = UndoManager()
        other.registerUndo(withTarget: controller) { _ in }
        other.undo()
        #expect(controller.text == "From the store")
        #expect(reports.isEmpty)
    }
}
