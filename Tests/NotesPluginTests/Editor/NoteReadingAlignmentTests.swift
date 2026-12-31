#if DEBUG
import AppKit
import Foundation
import LintelKit
import LintelUI
import SwiftUI
import Testing

@testable import NotesPlugin

/// The note is read and edited with the same type, left edge and column (LIN-144), so the text does not move when
/// the editor takes over, and in the preview it starts where the title does.
@MainActor
@Suite(.serialized)
struct NoteReadingAlignmentTests {
    @Test("headings: levels 1 and 2 are the column title, 3 the content heading, deeper the text's size in semibold")
    func headingStyles() {
        #expect(
            (1...6).map(NoteTextLayout.headingStyle) == [
                .columnTitle, .columnTitle, .contentHeading, .sectionTitle, .sectionTitle, .sectionTitle,
            ])
    }

    @Test("the editor has the reading view's sizes and line spacing at every text size", arguments: TextSize.allCases)
    func editorMatchesReading(textSize: TextSize) throws {
        let theme = NoteEditorTheme(textSize: textSize)
        let body = theme.baseAttributes
        #expect((body[.font] as? NSFont)?.pointSize == textSize.pointSize(.noteBody))
        let paragraph = try #require(body[.paragraphStyle] as? NSParagraphStyle)
        // The same pitch, but never as `lineSpacing`: TextKit 2 leaves it out of the heights it estimates.
        #expect(paragraph.lineSpacing == 0)
        let font = try #require(body[.font] as? NSFont)
        let own = NSLayoutManager().defaultLineHeight(for: font)
        #expect(abs(own * paragraph.lineHeightMultiple - own - NoteTextLayout.lineSpacing(textSize)) < 0.01)
        let headings: [MarkdownSourceScanner.Style] = [.heading1, .heading2, .heading3, .heading4]
        for (index, style) in headings.enumerated() {
            let font = try #require(theme.attributes(for: style)[.font] as? NSFont)
            let reading = NoteTextLayout.headingStyle(index + 1)
            #expect(font.pointSize == textSize.pointSize(reading), "level \(index + 1)")
            #expect(font == NSFont.systemFont(ofSize: textSize.pointSize(reading), weight: reading.weight))
        }
    }

    @Test("a heading of level 4 or deeper is styled apart from level 3 in the editor")
    func deepHeadings() {
        for (text, style) in [("### a", .heading3), ("#### a", .heading4), ("###### a", .heading4)]
            as [(String, MarkdownSourceScanner.Style)]
        {
            let units = Array(text.utf16)
            let styles = MarkdownSourceScanner.spans(in: units, block: 0..<units.count).map(\.style)
            #expect(styles.contains(style), "\(text): \(styles)")
        }
    }

    @Test("the editor starts its text where the screen says and wraps at the reading column", arguments: [32.0, 67.5])
    func editorColumn(leading: CGFloat) throws {
        let textSize = TextSize.large
        for width in [CGFloat(1200), 420] {
            let surface = NoteEditorSurface(
                text: .constant("text"), pasteboard: RecordingPasteboard(), header: { EmptyView() })
            func root(_ width: CGFloat) -> some View {
                surface
                    .environment(\.noteTextMargins, NoteTextMargins(leading: leading, trailing: 28))
                    .environment(\.lintelTextSize, textSize)
                    .frame(width: width, height: 400)
            }
            let window = NSWindow(
                contentRect: NSRect(x: -20_000, y: -20_000, width: width, height: 400), styleMask: [.borderless],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: root(width))
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            defer {
                window.contentView = nil
                window.close()
            }
            let scroll = try #require(Self.editorScroll(in: host))
            let textView = try #require(scroll.documentView as? NoteEditorTextView)
            #expect(scroll.contentInsets.left == leading * textSize.scale)
            // As wide as the reading view in the full window, so a line breaks in the same place.
            #expect(scroll.contentInsets.right == NoteTextMargins.fullWindow.trailing * textSize.scale)
            let column = NoteTextLayout.columnWidth * textSize.scale
            let container = try #require(textView.textContainer)
            #expect(container.size.width == min(textView.bounds.width, column), "\(width): \(textView.bounds.width)")
            #expect((textView.bounds.width > column) == (width > 1000), "the test needs a wide and a narrow editor")
            // The window is resized: the column follows, narrower and wider again.
            for resized in [CGFloat(1620) - width, width] {
                window.setContentSize(NSSize(width: resized, height: 400))
                host.frame = NSRect(x: 0, y: 0, width: resized, height: 400)
                host.rootView = root(resized)
                host.layoutSubtreeIfNeeded()
                #expect(
                    container.size.width == min(textView.bounds.width, column),
                    "resized to \(resized): \(textView.bounds.width)")
            }
        }
    }

    @Test(
        "a long note is scrolled and typed in: the line stays in its place from the first key on",
        arguments: [CGFloat(890), 600], [40, 200])
    func typingKeepsThePlace(width: CGFloat, paragraphs: Int) throws {
        for fraction in [0.15, 0.5, 0.85] {
            let editor = try LongNoteEditor(width: width, paragraphs: paragraphs)
            defer { editor.close() }
            editor.scroll(to: fraction)
            editor.placeCaret(atHeight: editor.clip.bounds.midY)
            let before = try #require(editor.caret, "\(fraction): the insertion point is not on screen")
            for key in 1...3 {
                editor.type("x")
                let after = try #require(editor.caret, "\(fraction): key \(key) lost the insertion point")
                #expect(abs(after.midY - before.midY) <= 1, "\(fraction), key \(key): \(before) to \(after)")
            }
            #expect(editor.text.contains("xxx"), "the text typed has to reach the note")
        }
    }

    @Test("Return on the last visible line brings the new line into view", arguments: [CGFloat(890), 600])
    func returnAtTheBottomFollowsTheCaret(width: CGFloat) throws {
        let editor = try LongNoteEditor(width: width, paragraphs: 40)
        defer { editor.close() }
        editor.scroll(to: 0.5)
        editor.placeCaret(atHeight: editor.clip.bounds.maxY - 8)
        for key in 1...6 {
            editor.type("\n")
            let caret = try #require(editor.caret, "Return \(key): the insertion point is not laid out")
            let shown = editor.clip.convert(editor.clip.bounds, to: nil)
            #expect(caret.midY >= shown.minY && caret.midY <= shown.maxY, "Return \(key): \(caret) in \(shown)")
        }
    }

    @Test("in the preview the text starts where the title does")
    func previewTextUnderTheTitle() async throws {
        let states = NotesExplorerGallery.preview.states
        let scene = try #require(states.first { $0.id == "meeting-notes" })
        // Drawn only once the note is read. The renderer takes a picture that stops changing as settled, and the
        // skeleton of a note still being read does not change; its margin is 40.
        var environment = NotesWorkspaceModel.Environment(
            library: NoteLibrary(box: SourceBox(NotesQAFixtureSource.all())), pasteboard: RecordingPasteboard())
        // The read is never given up on: a busy main actor must not turn the picture into "couldn't read".
        environment.contentBudget = .seconds(3600)
        let model = NotesWorkspaceModel(environment: environment)
        model.animationsDisabled = true
        let id = NoteItemID.live(NotesQAFixtures.summaryID)
        await model.refresh()
        model.select(row: id)
        await model.loadPreview(id)
        try #require(model.previewDocument?.phase == .loaded)
        let state = GalleryState(id: scene.id, summary: scene.summary, presentation: scene.presentation) {
            AnyView(NotePreviewView(model: model).background(LintelBrand.windowBackground))
        }
        let variant = GalleryVariant(appearance: .light, textSize: .medium, language: "en")
        let lines = Self.lines(try await GalleryRenderer.render(state, variant))
        // The title's line (with the buttons), the line of facts, the tabs, then the first heading of the notes.
        try #require(lines.count > 3)
        #expect(abs(lines[0] - LintelSpacing.xxl) <= 2, "title at \(lines[0])")
        #expect(abs(lines[1] - lines[0]) <= 1.5, "title at \(lines[0]), facts at \(lines[1])")
        #expect(abs(lines[3] - lines[0]) <= 1.5, "title at \(lines[0]), text at \(lines[3])")
    }

    @Test("the speaker's column holds the name in the font it is drawn in", arguments: TextSize.allCases)
    func speakerColumn(textSize: TextSize) {
        let document = NoteDocumentModel(id: .live(NotesQAFixtures.meetingID))
        let name = "Katarzyna Nowak"
        document.apply(
            NoteContent(
                summary: NoteSummary(
                    id: NotesQAFixtures.meetingID, kind: .meeting, title: "Sync", startedAt: .distantPast,
                    durationMs: nil, state: .ready),
                layers: [], speakers: [NoteSpeaker(id: "1", name: name)]))
        let font = NSFont.systemFont(
            ofSize: textSize.pointSize(.bodyStrong), weight: LintelTextStyle.bodyStrong.weight)
        let needed = (name as NSString).size(withAttributes: [.font: font]).width
        let column = document.speakerColumnWidth(textSize: textSize)
        #expect(column >= needed && column <= needed + 6 * textSize.scale, "\(column) for \(needed)")
    }

    // MARK: Reading the picture

    /// The left edge, in points, of every line of ink.
    private static func lines(_ bitmap: NSBitmapImageRep) -> [CGFloat] {
        let scale = CGFloat(bitmap.pixelsWide) / bitmap.size.width
        let background = bitmap.colorAt(x: 0, y: 0)
        var result: [CGFloat] = []
        var left: Int?
        var blank = 0
        for y in 0..<bitmap.pixelsHigh {
            let first = (0..<bitmap.pixelsWide).first { bitmap.colorAt(x: $0, y: y) != background }
            if let first {
                left = min(left ?? first, first)
                blank = 0
            } else {
                blank += 1
                if blank > 4, let edge = left {
                    result.append(CGFloat(edge) / scale)
                    left = nil
                }
            }
        }
        if let left { result.append(CGFloat(left) / scale) }
        return result
    }

    fileprivate static func editorScroll(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, scroll.documentView is NoteEditorTextView { return scroll }
        for subview in view.subviews {
            if let found = editorScroll(in: subview) { return found }
        }
        return nil
    }
}

/// The editor over a long note of paragraphs that wrap, in a window off the screen. A key goes the way it does in
/// the app: into the text view, through the binding, and back through SwiftUI, which updates the editor.
@MainActor
private final class LongNoteEditor {
    private(set) var text: String
    private let width: CGFloat
    private let window: NSWindow
    private var host: NSHostingView<AnyView>!
    private var scroll: NSScrollView!
    private var textView: NoteEditorTextView!

    init(width: CGFloat, paragraphs: Int) throws {
        self.width = width
        let sentence =
            "zamówić próbki tkanin u dwóch dostawców, sprawdzić termin dostawy przed przeglądem kwartalnym "
            + "i dać Oli znać, co z budżetem na styczeń."
        text =
            "## Before Friday\n\n- Update the changelog\n"
            + (1...paragraphs).map { "\nAkapit \($0): \(sentence)" }.joined()
        window = NSWindow(
            contentRect: NSRect(x: -20_000, y: -20_000, width: width, height: 526), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        host = NSHostingView(rootView: root)
        window.contentView = host
        settle()
        scroll = try #require(NoteReadingAlignmentTests.editorScroll(in: host))
        textView = try #require(scroll.documentView as? NoteEditorTextView)
        window.makeFirstResponder(textView)
        settle()
    }

    func close() {
        window.contentView = nil
        window.close()
    }

    var clip: NSClipView { scroll.contentView }

    /// The insertion point in the window, or `nil` when its line is not laid out.
    var caret: CGRect? {
        let screen = textView.firstRect(forCharacterRange: textView.selectedRange(), actualRange: nil)
        return screen.height > 0 ? window.convertFromScreen(screen) : nil
    }

    /// As the scroll bar does: the visible part moves, the insertion point does not.
    func scroll(to fraction: CGFloat) {
        let top = -scroll.contentInsets.top
        let end = textView.frame.height - clip.bounds.height + scroll.contentInsets.bottom
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: top + (end - top) * fraction))
        scroll.reflectScrolledClipView(clip)
        settle()
    }

    /// As a click into the visible text does.
    func placeCaret(atHeight height: CGFloat) {
        let index = textView.characterIndexForInsertion(at: NSPoint(x: 100, y: height))
        textView.setSelectedRange(NSRange(location: index, length: 0))
        settle()
    }

    func type(_ key: String) {
        textView.insertText(key, replacementRange: textView.selectedRange())
        host.rootView = root
        settle()
    }

    private var root: AnyView {
        AnyView(
            NoteEditorSurface(
                text: Binding(get: { self.text }, set: { self.text = $0 }), pasteboard: RecordingPasteboard(),
                header: { EmptyView() }
            )
            .frame(width: width, height: 526))
    }

    private func settle() {
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        textView?.textLayoutManager?.textViewportLayoutController.layoutViewport()
        host.layoutSubtreeIfNeeded()
    }
}
#endif
