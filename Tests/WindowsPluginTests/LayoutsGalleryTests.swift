#if DEBUG
import AppKit
import Foundation
import LintelUI
import Testing

@testable import WindowsPlugin

/// The scenes of the Layouts window, the grid editor and the sheets for the design gallery (`docs/design-gallery.md`,
/// "Adding a scene"): ids, that every state draws something and draws it again (the Layouts window reads an invented
/// library after it appears). The pictures are compared by the app bundle in CI, not here.
@MainActor
@Suite(.serialized)
struct LayoutsGalleryTests {
    private static let lightM = GalleryVariant(appearance: .light, textSize: .medium, language: "en")

    @Test func idsAreValidAndTheStatesExist() {
        let scenes = WindowsPlugin.galleryScenes
        #expect(GalleryScene.validationProblems(scenes).isEmpty, "\(GalleryScene.validationProblems(scenes))")
        #expect(scenes.map(\.id) == ["windows.layouts", "windows.layout-editor", "windows.layout-sheets"])
        #expect(
            scenes.map { $0.states.map(\.id) } == [
                ["stock-selected", "own-selected", "smallest-window"],
                ["new", "changed", "smallest-window", "smallest-window-name-error"],
                ["rename", "rename-empty", "import"],
            ])
    }

    @Test func everyStateDrawsSomethingAndDrawsItAgain() async throws {
        defer { try? FileManager.default.removeItem(at: LayoutsGallery.directory) }
        for scene in WindowsPlugin.galleryScenes {
            for state in scene.states {
                var seen: Set<String> = []
                for variant in state.variants where variant.language == "en" {
                    let bitmap = try await GalleryRenderer.render(state, variant)
                    #expect(Self.colours(bitmap) > 16, "\(scene.id)/\(state.id) is a flat picture")
                    if variant == Self.lightM {
                        seen.insert(GalleryGoldens.sha256(try GalleryRenderer.pngData(bitmap)))
                    }
                }
                // The Layouts window has to be the same the second time. Where there are text fields (the editor, the
                // rename sheet) SwiftUI now and then gives one 3 points more or less, so a picture only has to come
                // back within a few renders.
                let renders = scene.id == "windows.layouts" ? 1 : 4
                var repeated = false
                for _ in 0..<renders where !repeated {
                    let picture = try await GalleryRenderer.render(state, Self.lightM)
                    repeated = !seen.insert(GalleryGoldens.sha256(try GalleryRenderer.pngData(picture))).inserted
                }
                #expect(repeated, "\(scene.id)/\(state.id) draws differently every time")
            }
        }
    }

    /// How many different pixel values the picture has, on a grid: a view that drew nothing is one flat colour, or two
    /// with its backdrop, while a line of text alone has dozens.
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

    /// A picture must not wait for the window's own `refresh()`: what the scene fills in beforehand has to be what
    /// that read finds, so nothing moves afterwards.
    @Test func thePreloadedWindowIsWhatARefreshReads() async throws {
        defer { try? FileManager.default.removeItem(at: LayoutsGallery.directory) }
        let (model, own) = LayoutsGallery.layoutsModel("preload", ownSelected: true)
        let displays = model.displays
        #expect(displays.count == 2)
        #expect(model.userLayouts == [own])
        #expect(model.selectedLayout == own)
        let focused = model.focused
        await model.refresh()
        #expect(model.displays == displays)
        #expect(model.userLayouts == [own])
        #expect(model.selectedLayout == own)
        #expect(model.focused == focused)
    }
}
#endif
