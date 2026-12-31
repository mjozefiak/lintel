import AppKit
import LintelKit
import LintelTestSupport
import LintelUI
import SwiftUI
import Testing

@testable import NotesPlugin

/// The note's title and the explorer's search field are line fields, which measure themselves from their own words.
@MainActor @Suite("Notes: the title and search fields", .serialized)
struct NoteLineFieldsTests {
    private static let long = "Orchard weekly sync about the release checklist, the demo build and the pricing page"

    private func model() -> NotesWorkspaceModel {
        let (stream, _) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        return NotesWorkspaceModel(
            environment: NotesWorkspaceModel.Environment(
                library: NoteLibrary(box: SourceBox([ScriptedNoteSource("meetings", items: [])])),
                pasteboard: RecordingPasteboard(), saver: ScriptedSaver(), sourceSetChanges: { stream }))
    }

    private func textField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField { return field }
        return view.subviews.lazy.compactMap { textField(in: $0) }.first
    }

    /// The text field `view` draws in a window `width` points wide that is never shown.
    private func field(of view: some View, width: CGFloat) async -> (field: NSTextField?, window: NSWindow) {
        _ = NSApplication.shared
        let size = NSSize(width: width, height: 200)
        let host = NSHostingView(rootView: view.frame(width: width, height: size.height, alignment: .top))
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        await pollUntil("the field to be laid out") { (textField(in: host)?.frame.height ?? 0) > 0 }
        return (textField(in: host), window)
    }

    private func titleHeight(_ title: String) async throws -> CGFloat {
        let key = NoteKey(pluginID: "meetings", id: "orchard")
        let view = NoteTitleField(
            model: model(), document: NoteDocumentModel(id: .live(key)),
            summary: NoteSummary(id: key, kind: .meeting, title: title, startedAt: Date(timeIntervalSince1970: 0)))
        let (field, window) = await field(of: view, width: 320)
        defer { window.close() }
        return try #require(field).frame.height
    }

    @Test func aLongTitleTakesMoreThanOneLine() async throws {
        let short = try await titleHeight("Orchard")
        let long = try await titleHeight(Self.long)
        #expect(long >= short * 1.8, "short \(short), long \(long)")
    }

    @Test func aLongQueryKeepsTheSearchFieldOneLineHigh() async throws {
        let model = model()
        model.searchText = Self.long
        let (found, window) = await field(of: ExplorerSearchField(model: model), width: 220)
        defer { window.close() }
        let field = try #require(found)
        #expect(field.cell?.wraps == true)
        #expect(field.frame.height < 20, "\(field.frame.height)")
    }
}
