#if DEBUG
import AppKit
import Foundation
import LintelKit
import LintelUI
import SwiftUI
import Testing

@testable import NotesPlugin

/// What a long list costs (LIN-124): the first layout and drawing of a note and the ticking of one task, at 65
/// points (40 tasks and 25 decisions) beside 25 (15 and 10, the notes of a short meeting). It prints and holds no
/// limit. Off by default: `LINTEL_BENCHMARKS=1 swift test --filter LongListsBenchmarks` (a debug build).
///
/// A task is ticked in the editor, where the box is text; the reading view then draws the new text.
@Suite(
    "LongListsBenchmarks", .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["LINTEL_BENCHMARKS"] != nil))
@MainActor
struct LongListsBenchmarks {
    private static let size = NSSize(width: 880, height: 800)
    private static let runs = 15

    @Test("first layout and one ticked task, 25 points and 65")
    func longLists() throws {
        for (tasks, decisions) in [(15, 10), (40, 25)] {
            let markdown = Self.markdown(tasks: tasks, decisions: decisions)
            var first: [Double] = []
            var reading: [Double] = []
            var editor: [Double] = []
            for _ in 0..<Self.runs {
                let (layout, redraw) = try Self.reading(markdown)
                first.append(layout)
                reading.append(redraw)
                editor.append(try Self.editor(markdown))
            }
            print(
                "long lists, \(tasks + decisions) points (\(tasks) tasks, \(decisions) decisions), median of "
                    + "\(Self.runs): first layout \(Self.median(first)) ms, ticked task in the reading view "
                    + "\(Self.median(reading)) ms, in the editor \(Self.median(editor)) ms")
        }
    }

    /// The tasks come first, so the ticked one is on screen.
    private static func markdown(tasks: Int, decisions: Int) -> String {
        let steps = (1...tasks).map { "- [ ] Task \($0): send the list of open questions to the team by Friday" }
        let decided = (1...decisions).map { "- Decision \($0): the export moves to the next release of the app" }
        return [
            "### Next steps", steps.joined(separator: "\n"), "### Decisions", decided.joined(separator: "\n"),
        ].joined(separator: "\n\n")
    }

    private static func content(_ markdown: String) -> NoteContent {
        NoteContent(
            summary: NoteSummary(
                id: GalleryLongNoteSource.key, kind: .meeting, title: "Long meeting", startedAt: .distantPast,
                state: .ready),
            layers: [NoteLayer(id: "notes", author: .agent, markdown: markdown, version: "1")])
    }

    /// The first layout of the reading view and, after one task is ticked, the next.
    private static func reading(_ markdown: String) throws -> (layout: Double, redraw: Double) {
        let model = NotesLongListsGallery.model(polish: false)
        let document = NoteDocumentModel(id: .live(GalleryLongNoteSource.key))
        document.apply(content(markdown))
        func view() -> some View {
            NoteDocumentBody(model: model, document: document).frame(width: size.width, height: size.height)
        }
        let window = window()
        defer {
            window.contentView = nil
            window.close()
        }
        var host: NSHostingView<AnyView>?
        let layout = time {
            let made = NSHostingView(rootView: AnyView(view()))
            window.contentView = made
            draw(made)
            host = made
        }
        let shown = try #require(host)
        let before = picture(shown)
        let ticked = markdown.replacingOccurrences(
            of: "- [ ] Task 1:", with: "- [x] Task 1:")
        let redraw = time {
            document.apply(content(ticked))
            shown.rootView = AnyView(view())
            draw(shown)
        }
        #expect(picture(shown) != before, "the ticked task was not drawn")
        return (layout, redraw)
    }

    /// One "x" typed into the box of the first task, until the editor has drawn it.
    private static func editor(_ markdown: String) throws -> Double {
        let buffer = Buffer(markdown)
        let surface = NoteEditorSurface(
            text: Binding(get: { buffer.text }, set: { buffer.text = $0 }), pasteboard: RecordingPasteboard(),
            header: { EmptyView() })
        let window = window()
        let host = NSHostingView(rootView: surface.frame(width: size.width, height: size.height))
        window.contentView = host
        defer {
            window.contentView = nil
            window.close()
        }
        draw(host)
        let view = try #require(textView(in: host))
        let box = (view.string as NSString).range(of: "- [ ] ")
        try #require(box.location != NSNotFound)
        let elapsed = time {
            view.insertText("x", replacementRange: NSRange(location: box.location + 3, length: 1))
            draw(host)
        }
        #expect(view.string.contains("- [x] Task 1:"))
        return elapsed
    }

    private final class Buffer {
        var text: String
        init(_ text: String) { self.text = text }
    }

    private static func window() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    private static func draw(_ view: NSView) {
        view.layoutSubtreeIfNeeded()
        _ = picture(view)
    }

    private static func picture(_ view: NSView) -> Data? {
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap.tiffRepresentation
    }

    private static func textView(in view: NSView) -> NoteEditorTextView? {
        if let found = view as? NoteEditorTextView { return found }
        for child in view.subviews {
            if let found = textView(in: child) { return found }
        }
        return nil
    }

    private static func time(_ work: () -> Void) -> Double {
        let elapsed = ContinuousClock().measure(work)
        return Double(elapsed.components.seconds) * 1e3 + Double(elapsed.components.attoseconds) / 1e15
    }

    private static func median(_ samples: [Double]) -> String {
        String(format: "%.1f", samples.sorted()[samples.count / 2])
    }
}
#endif
