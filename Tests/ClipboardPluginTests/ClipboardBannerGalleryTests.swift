#if DEBUG
import AppKit
import LintelUI
import Testing

@testable import ClipboardPlugin

/// The scenes of the clipboard banners and of its welcome step for the design gallery (`docs/design-gallery.md`, "Adding a scene"): ids and that
/// every state draws. The pictures are compared by the app bundle in CI, not here.
@MainActor
@Suite(.serialized)
struct ClipboardBannerGalleryTests {
    @Test func idsAreValidAndTheStatesExist() {
        let scenes = ClipboardPlugin.galleryScenes
        #expect(GalleryScene.validationProblems(scenes).isEmpty, "\(GalleryScene.validationProblems(scenes))")
        #expect(scenes.map(\.id) == ["clipboard.banners", "clipboard.welcome"])
        #expect(
            scenes.flatMap { $0.states.map(\.id) } == [
                "paused", "no-accessibility", "history-reset", "access-denied", "every-banner",
                "needs-accessibility", "allowed",
            ])
    }

    @Test func everyStateDrawsSomething() async throws {
        for scene in ClipboardPlugin.galleryScenes {
            for state in scene.states {
                for variant in state.variants where variant.language == "en" {
                    let bitmap = try await GalleryRenderer.render(state, variant)
                    #expect(Self.colours(bitmap) > 16, "\(state.id) is a flat picture")
                }
            }
        }
    }

    /// How many different pixel values the picture has, on a grid: a banner that drew nothing is one flat colour, or
    /// two with its backdrop, while a line of text alone has dozens.
    private static func colours(_ bitmap: NSBitmapImageRep) -> Int {
        guard let data = bitmap.bitmapData else { return 0 }
        var seen: Set<UInt32> = []
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 3) {
            let row = UnsafeRawPointer(data.advanced(by: y * bitmap.bytesPerRow))
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 3) {
                seen.insert(row.load(fromByteOffset: x * 4, as: UInt32.self))
            }
        }
        return seen.count
    }
}
#endif
