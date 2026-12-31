import AppKit
import LintelKit
import LintelTestSupport
import LintelTestWindows
import LintelUI
import SwiftUI
import Testing

@testable import NotesPlugin

/// The note's title is a line field, which measures itself from its own words.
@MainActor @Suite("Notes: the title field", .serialized)
struct NoteTitleFieldTests {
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

    /// Says it has the keyboard without taking it from anyone.
    private final class KeyPanel: OffScreenPanel {
        override var canBecomeKey: Bool { true }
    }

    /// While the title has the cursor the field is as tall as all of it, so no part of a further line shows under it
    /// and the cursor at the end of a long title is inside the field.
    @Test func aTitleBeingTypedIsInsideTheFieldWhole() async throws {
        _ = NSApplication.shared
        // A note you wrote: its title takes typing while notes can be edited.
        let key = NoteKey(pluginID: "notes", id: "orchard")
        let title = "\(Self.long), then \(Self.long)"
        let (stream, _) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        var environment = NotesWorkspaceModel.Environment(
            library: NoteLibrary(box: SourceBox([])), pasteboard: RecordingPasteboard(), saver: ScriptedSaver(),
            sourceSetChanges: { stream })
        environment.canEditNotes = true
        let view = NoteTitleField(
            model: NotesWorkspaceModel(environment: environment), document: NoteDocumentModel(id: .live(key)),
            summary: NoteSummary(id: key, kind: .manual, title: title, startedAt: Date(timeIntervalSince1970: 0)))
        let size = NSSize(width: 320, height: 600)
        let panel = KeyPanel(
            contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        let content = NSHostingView(rootView: view.frame(width: size.width, height: size.height, alignment: .top))
        panel.contentView = content
        panel.showAsKey()
        await pollUntil("the field to be laid out") { (textField(in: content)?.frame.height ?? 0) > 0 }
        let field = try #require(textField(in: content))
        let resting = field.frame.height
        panel.makeFirstResponder(nil)
        #expect(panel.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.selectedRange = NSRange(location: (editor.string as NSString).length, length: 0)
        let container = try #require(editor.textContainer)
        let layout = try #require(editor.layoutManager)
        layout.ensureLayout(for: container)
        let needed = layout.usedRect(for: container).height
        #expect(needed > resting * 1.3, "the title is not longer than three lines here: \(needed), \(resting)")
        let grown = await pollUntil("the field to hold the whole title", guard: .seconds(10)) {
            textField(in: content).map { $0.frame.height >= needed - 0.5 } ?? false
        }
        #expect(grown)
        panel.makeFirstResponder(nil)
        await pollUntil("the field to be three lines again") { textField(in: content)?.frame.height == resting }
    }
}
