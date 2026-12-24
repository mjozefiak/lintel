#if DEBUG
import AppKit
import Foundation
import LintelUI
import SwiftUI
import Testing

@testable import NotesPlugin

/// The scenes of `NotesPlugin` for the design gallery (`docs/design-gallery.md`, "Adding a scene"): ids, summaries,
/// that every state draws, and that the goldens in the shared folder match the states. The pictures are compared by the
/// app bundle in CI (`ci.yml`), not here: only the app bundle has the accent colour and the compiled string catalog.
@MainActor
@Suite(.serialized)
struct NotesGalleryTests {
    private static let lightM = GalleryVariant(appearance: .light, textSize: .medium, language: "en")
    private static let prefix = "notes."

    /// The screens of the post-meeting actions wait for the owner's approval; their goldens are recorded after it
    /// (`gallery-goldens.yml`), and until then this is the list of states without one.
    private static func awaitsApproval(_ file: String) -> Bool {
        file.hasPrefix("actions.") || file.hasPrefix("notes.sidebar/selected-actions")
    }

    private static let goldens: URL = {
        var url = URL(filePath: #filePath).deletingLastPathComponent()
        while url.path != "/", !FileManager.default.fileExists(atPath: url.appending(path: "Package.swift").path) {
            url = url.deletingLastPathComponent()
        }
        return url.appending(path: "Tests/MeetingsPluginTests/Gallery/Goldens", directoryHint: .isDirectory)
    }()

    @Test("ids are unique and well formed, every state has a summary, the states of every scene exist")
    func scenesAreValid() throws {
        let scenes = NotesPlugin.galleryScenes
        #expect(GalleryScene.validationProblems(scenes).isEmpty, "\(GalleryScene.validationProblems(scenes))")
        #expect(
            scenes.map(\.id) == [
                "notes.explorer", "notes.preview", "notes.sidebar", "actions.card.mail", "actions.tab.ready",
                "actions.tab.finding", "actions.tab.none", "actions.tab.done", "actions.tab.detection",
                "actions.card.event-mine", "actions.card.event-guests", "actions.card.jira", "actions.card.linear",
                "actions.card.other-speaker", "actions.card.unsure", "actions.card.not-connected",
                "actions.card.expired", "actions.card.error", "actions.card.schema-native", "actions.card.dynamic",
                "actions.card.zapier-suggestion", "actions.card.webhook", "actions.card.reminders",
                "actions.card.needs-you", "actions.toast", "actions.inbox", "actions.hover", "actions.notes-tab",
            ])
        let explorer = Set(try #require(scenes.first { $0.id == "notes.explorer" }).states.map(\.id))
        #expect(
            explorer == [
                "all-notes", "meetings", "dictations", "search", "search-no-results-meetings", "empty-all",
                "empty-all-off", "narrow-stacked", "empty-meetings", "empty-dictations", "empty-dictations-no-shortcut",
                "locked",
                "loading",
            ])
        let preview = Set(try #require(scenes.first { $0.id == "notes.preview" }).states.map(\.id))
        #expect(
            preview == [
                "meeting-notes", "meeting-transcript", "my-notes", "my-notes-saving", "my-notes-failed", "dictation",
                "own-note", "writing", "needs-model",
                "failed-with-retry", "narrow-failed", "notes-off", "loading", "unreadable",
            ])
    }

    @Test("every state draws real content in the CI appearances")
    func everyStateDraws() async throws {
        for scene in NotesPlugin.galleryScenes {
            for state in scene.states {
                for variant in state.variants where variant.language == "en" {
                    let bitmap = try await GalleryRenderer.render(state, variant)
                    #expect(bitmap.pixelsWide > 0 && bitmap.pixelsHigh > 0, "\(state.id) is empty")
                    #expect(Self.hasContent(bitmap), "\(state.id) \(variant.name) drew a blank picture")
                }
            }
        }
    }

    @Test("the explorer's models start in the collection and query the state draws, before the first layout")
    func explorerModelsStartInTheirState() {
        // The states for Meetings, Dictations and a search used to set the collection or the query in the `.task`
        // after the first layout, so the search field changed its placeholder or text after appearing. This pins
        // that the model starts in the drawn state; it does not pin the golden flake. The 1 pt shift also appeared
        // in narrow-stacked, which never changed its placeholder, and does not reproduce locally.
        let meetings = galleryModel(NotesExplorerGalleryCase(collection: .meetings))
        #expect(meetings.collection == .meetings)
        let dictations = galleryModel(NotesExplorerGalleryCase(collection: .dictations))
        #expect(dictations.collection == .dictations)
        let search = galleryModel(NotesExplorerGalleryCase(query: "postpone"))
        #expect(search.searchText == "postpone")
        let notes = galleryModel(NotesExplorerGalleryCase())
        #expect(notes.collection == .all)
        #expect(notes.searchText.isEmpty)
    }

    @Test("the search field's drawn frame does not sit on a rounding boundary at any text size")
    func searchFieldOffTheRoundingBoundary() {
        // The gallery lays out at backing scale 1 (a window without a screen), where AppKit rounds to whole points,
        // and a Retina display lays out at 2, where it rounds to half points. Centring the field in its row put its
        // layout top at row top + 1.5 × scale: at 1x Medium sat on a half point (on CI the placeholder was drawn a
        // point higher than the golden), and in the list the old centred field moves at Large at 1x too. A layout
        // shift of a twentieth of a point must not move the drawn field at either scale: the 15.1 × scale frame
        // keeps the old drawn frame at both scales and stays still at ±0.05 pt, with a thin margin (at 1x Medium a
        // shift of -0.051 pt moves it; at 2x Small a shift of +0.055 pt moves it). A 15.5 × scale frame passed at
        // 1x but moved the field a pixel down at 2x at every text size.
        for backingScale in [CGFloat(1), 2] {
            for size in TextSize.allCases {
                let before = Self.drawnFieldTop(size, shift: -0.05, backingScale: backingScale)
                let middle = Self.drawnFieldTop(size, shift: 0, backingScale: backingScale)
                let after = Self.drawnFieldTop(size, shift: 0.05, backingScale: backingScale)
                let values =
                    "\(String(describing: before)) / \(String(describing: middle)) / \(String(describing: after))"
                #expect(
                    before != nil, "\(size.rawValue) at \(backingScale)x: no text field found (\(values))")
                #expect(
                    before == middle && middle == after,
                    "\(size.rawValue) at \(backingScale)x: the field jumps at a rounding boundary: \(values)")
            }
        }
    }

    /// The top of the search field's `NSTextField` in the list's window, in points from the top, with the list
    /// shifted down by `shift` points at backing scale `backingScale`: 1 is an offscreen window without a screen
    /// (whole-point rounding, as `GalleryRenderer` lays out), 2 is a window that reports a Retina scale.
    private static func drawnFieldTop(_ size: TextSize, shift: CGFloat, backingScale: CGFloat) -> CGFloat? {
        let root = NoteListView(model: galleryModel(NotesExplorerGalleryCase()), width: 300)
            .padding(.top, shift)
            .frame(width: 320, height: 200, alignment: .top)
            .lintelTextSize(size)
        let rect = NSRect(x: -20_000, y: -20_000, width: 320, height: 200)
        let window =
            backingScale == 2
            ? TwoXWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
            : NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: root)
        window.contentView = host
        window.setContentSize(NSSize(width: 320, height: 200))
        host.frame = NSRect(origin: .zero, size: NSSize(width: 320, height: 200))
        host.layoutSubtreeIfNeeded()
        defer {
            window.contentView = nil
            window.close()
        }
        guard let field = firstTextField(in: host) else { return nil }
        let frame = field.convert(field.bounds, to: nil)
        return 200 - frame.minY - frame.height
    }

    /// A window that reports a Retina backing scale on a 1x Mac, so AppKit rounds layout to half points.
    private final class TwoXWindow: NSWindow {
        override var backingScaleFactor: CGFloat { 2 }
    }

    private static func firstTextField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField { return field }
        for subview in view.subviews {
            if let field = firstTextField(in: subview) { return field }
        }
        return nil
    }

    @Test("a state is made fresh each time, and the states differ from one another")
    func statesAreIndependent() async throws {
        let states = try #require(NotesPlugin.galleryScenes.first { $0.id == "notes.preview" }).states
        var first: [String: String] = [:]
        for state in states {
            let bitmap = try await GalleryRenderer.render(state, Self.lightM)
            first[state.id] = GalleryGoldens.sha256(try GalleryRenderer.pngData(bitmap))
        }
        for state in states {
            let again = GalleryGoldens.sha256(
                try GalleryRenderer.pngData(try await GalleryRenderer.render(state, Self.lightM)))
            #expect(first[state.id] == again, "\(state.id) draws differently the second time")
        }
        #expect(Set(first.values).count == first.count, "two states draw the same picture")
    }

    @Test("no golden image of this plugin belongs to a state that no longer exists, and every state has its goldens")
    func goldensMatchTheStates() throws {
        let expected = GalleryGoldens.expectedFiles(NotesPlugin.galleryScenes).filter { !Self.awaitsApproval($0) }
        let root = Self.goldens.standardizedFileURL.path + "/"
        let walker = FileManager.default.enumerator(at: Self.goldens, includingPropertiesForKeys: nil)
        let present = Set(
            (walker?.compactMap { $0 as? URL } ?? []).filter { $0.pathExtension == "png" }
                .map { String($0.standardizedFileURL.path.dropFirst(root.count)) }
                .filter { $0.hasPrefix(Self.prefix) })
        #expect(
            present.subtracting(expected).isEmpty, "delete these goldens: \(present.subtracting(expected).sorted())")
        #expect(expected.subtracting(present).isEmpty, "missing goldens: \(expected.subtracting(present).sorted())")
    }

    private static func hasContent(_ bitmap: NSBitmapImageRep) -> Bool {
        guard let data = bitmap.bitmapData else { return false }
        let count = bitmap.pixelsWide * bitmap.pixelsHigh
        var distinct = Set<UInt32>()
        for index in stride(from: 0, to: count, by: 7) {
            let base = index * 4
            distinct.insert(UInt32(data[base]) << 16 | UInt32(data[base + 1]) << 8 | UInt32(data[base + 2]))
            if distinct.count > 8 { return true }
        }
        return false
    }
}
#endif
