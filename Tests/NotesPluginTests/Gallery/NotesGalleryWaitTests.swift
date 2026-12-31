#if DEBUG
import AppKit
import LintelKit
import LintelTestSupport
import LintelUI
import Testing

@testable import NotesPlugin

/// A gallery scene is drawn from the note, never from the skeleton shown while it is read: a skeleton does not
/// change, so the renderer would take it for settled (LIN-144).
@MainActor
@Suite("Notes gallery: a scene waits for what it reads (LIN-144)", .serialized, .timeLimit(.minutes(3)))
struct NotesGalleryWaitTests {
    enum Shape: CaseIterable { case preview, section, document }

    private static let variant = GalleryVariant(appearance: .light, textSize: .medium, language: "en")

    /// The real hosts of the scenes over fixtures that hand out their list and a note's text after `delay`.
    private func state(_ shape: Shape, delay: Duration?, showsLoading: Bool = false) -> GalleryState {
        let id = "wait-\(shape)"
        guard shape != .document else {
            return NotesDocumentGallery.state(id, "", variants: [Self.variant], readDelay: delay)
        }
        let model = galleryModel(
            NotesExplorerGalleryCase(
                selected: NotesQAFixtures.meetingID, showsLoading: showsLoading, readDelay: delay))
        return NotesExplorerGallery.headerState(
            title: "Orchard weekly sync", width: shape == .preview ? 560 : 1_000, textSize: .medium,
            previewOnly: shape == .preview, model: model, id: id)
    }

    @Test("a read that never ends fails the state by its name", arguments: Shape.allCases)
    func neverRead(shape: Shape) async {
        await #expect(throws: GalleryError.contentNeverCame("wait-\(shape)")) {
            _ = try await GalleryRenderer.render(state(shape, delay: .seconds(3600)), Self.variant)
        }
    }

    @Test("a late read draws the same picture as a quick one", arguments: Shape.allCases)
    func lateRead(shape: Shape) async throws {
        let quick = try await GalleryRenderer.render(state(shape, delay: nil), Self.variant)
        let late = try await GalleryRenderer.render(state(shape, delay: .milliseconds(500)), Self.variant)
        // Judged as a golden is, so antialiasing noise passes; a skeleton differs far more.
        let difference = GalleryDiff.compare(quick, late).0
        #expect(difference.passes(), "differing share: \(difference.differingShare)")
    }

    /// The section under a scene reads the list by itself. In a state about a source that is late, that read must not
    /// come after the scene's own and say that the source could not be read.
    @Test("a state about a late source stays what the scene made it, whatever the section reads")
    func stillReadingStays() async {
        var scenario = NotesExplorerGalleryCase(sources: .oneUnread, query: "postpone")
        scenario.stillReading = true
        let model = galleryModel(scenario)
        await model.runSearch()
        model.late.awaitForGallery()
        // The section's run: it either reads (and shows its first read) or ends at once.
        let over = Latch()
        model.firstReadShown = { over.open() }
        let run = Task {
            await model.run()
            over.open()
        }
        await over.wait()
        run.cancel()
        #expect(model.lateNotice == .reading(searching: true))
    }
}
#endif
