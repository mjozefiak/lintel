#if DEBUG
import AppKit
import LintelKit
import SwiftUI
import Testing

@testable import NotesPlugin

/// Hide content over the preview beside the list and over one note in the full window. A picture of a window that is
/// never shown draws no blur, so the two halves are checked apart: the modifier blurs, and the views have it.
@MainActor @Suite struct NotesHiddenPreviewTests {
    @Test(arguments: [false, true])
    func hidingBlursWhatIsDrawn(hidden: Bool) throws {
        let square = Color.black.frame(width: 40, height: 40).hiddenContent(hidden)
            .frame(width: 80, height: 80).background(Color.white)
        let image = try #require(ImageRenderer(content: square).cgImage)
        // Three points outside the square's left edge, half way down.
        let beside = try #require(NSBitmapImageRep(cgImage: image).colorAt(x: 17, y: 40))
        let sharp = try #require(beside.usingColorSpace(.deviceRGB)).redComponent > 0.99
        #expect(sharp == !hidden)
    }

    @Test(arguments: [false, true])
    func theNoteInThePreviewIsNotReadableWhileHidden(hidden: Bool) async throws {
        let model = galleryModel(NotesExplorerGalleryCase(selected: NotesQAFixtures.summaryID))
        await model.refresh()
        let id = NoteItemID.live(NotesQAFixtures.summaryID)
        model.select(row: id)
        await model.loadPreview(id)
        model.hidesContent = hidden
        let read = try await read(NotePreviewView(model: model))
        #expect(read.contains { $0.contains("Freeze the Harbor release") } == !hidden)
    }

    @Test(arguments: [false, true])
    func theNoteFillingTheWindowIsNotReadableWhileHidden(hidden: Bool) async throws {
        let model = galleryModel(NotesExplorerGalleryCase(selected: NotesQAFixtures.summaryID))
        await model.refresh()
        let id = NoteItemID.live(NotesQAFixtures.summaryID)
        model.select(row: id)
        model.open(id)
        await model.loadContent(id)
        #expect(model.isFullWindow)
        model.hidesContent = hidden
        let read = try await read(NotesSectionView(model: model))
        #expect(read.contains { $0.contains("Freeze the Harbor release") } == !hidden)
    }

    /// Everything VoiceOver can read of `view`, drawn in a window that is never shown.
    private func read(_ view: some View) async throws -> [String] {
        _ = NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true as NSNumber,
            with: "AXEnhancedUserInterface" as NSString)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(x: -20_000, y: -20_000, width: 700, height: 700), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        // Said again after the wait: the flag is the process's, and a suite that ran meanwhile may have taken it
        // back, which empties the tree.
        _ = NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true as NSNumber,
            with: "AXEnhancedUserInterface" as NSString)
        host.layoutSubtreeIfNeeded()
        return StartElement(object: host).andBelow.flatMap(\.names)
    }
}
#endif
