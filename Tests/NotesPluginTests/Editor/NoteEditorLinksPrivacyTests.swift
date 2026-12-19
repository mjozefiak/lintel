import AppKit
import LintelKit
import Testing

@testable import NotesPlugin

/// What the privacy page says in its row "what can leave" for web links (claim `privacy-external-links`, LIN-117), for
/// the editor of a note: the text typed or pasted there, with addresses, Markdown links and images, stays plain text.
/// The editor does not detect links or data, and neither the text set into it nor an address typed after it gets a
/// `link` attribute. The addresses are invented (`tracker.example.org`).
@Suite @MainActor struct NoteEditorLinksPrivacyTests {
    private static let text = """
        a bare address https://tracker.example.org/x here
        a link [the tracker](https://tracker.example.org/x) here
        an image ![](https://tracker.example.org/x) here
        an autolink <https://tracker.example.org/x> here
        """

    private func linkCount(in view: NoteEditorTextView) -> Int {
        guard let storage = view.textStorage else { return -1 }
        var count = 0
        storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            if value != nil { count += 1 }
        }
        return count
    }

    @Test func theEditorDoesNotDetectLinksOrData() {
        let view = NoteEditorController(pasteboard: RecordingPasteboard(), isReadOnly: false).textView
        #expect(view.isAutomaticLinkDetectionEnabled == false)
        #expect(view.isAutomaticDataDetectionEnabled == false)
    }

    @Test func textWithAddressesAndMarkdownLinksGetsNoLinkAttribute() {
        let controller = NoteEditorController(pasteboard: RecordingPasteboard(), isReadOnly: false)
        controller.setText(Self.text)
        let view = controller.textView
        #expect(view.string == Self.text, "the text is kept as typed")
        #expect(linkCount(in: view) == 0)
        // Typing an address after the text.
        view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
        view.insertText(" https://tracker.example.org/x ", replacementRange: view.selectedRange())
        #expect(view.string.hasSuffix(" https://tracker.example.org/x "))
        #expect(linkCount(in: view) == 0)
    }
}
