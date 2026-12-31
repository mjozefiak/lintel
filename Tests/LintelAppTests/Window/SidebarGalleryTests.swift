#if DEBUG
import Foundation
import LintelUI
import Testing

@testable import LintelApp

/// The gallery scene of the main window's sidebars (LIN-144): every state draws, the same twice, and unlike the
/// others. The pictures are compared by the app bundle in CI, not here; the goldens are recorded on the CI runner.
@MainActor
@Suite(.serialized)
struct SidebarGalleryTests {
    private static let lightM = GalleryVariant(appearance: .light, textSize: .medium, language: "en")
    private static let darkM = GalleryVariant(appearance: .dark, textSize: .medium, language: "en")

    private static var scenes: [GalleryScene] {
        ShellGallery.galleryScenes.filter { $0.id == SidebarGallery.sceneID }
    }

    private func picture(_ state: GalleryState, _ variant: GalleryVariant) async throws -> String {
        GalleryGoldens.sha256(try GalleryRenderer.pngData(try await GalleryRenderer.render(state, variant)))
    }

    @Test func theSceneIsValidAndHasEveryState() {
        #expect(GalleryScene.validationProblems(Self.scenes).isEmpty)
        #expect(
            Self.scenes.flatMap { $0.states.map(\.id) } == [
                "ready", "recording", "no-recording", "refused-model", "refused-microphone", "narrow",
                "narrow-recording", "narrow-refused", "settings",
            ])
    }

    /// The states that must not look alike do not: a button that stayed during a recording or with no recorder at all
    /// would draw the same picture as `ready`.
    @Test func everyStateDrawsItsOwnPictureTwice() async throws {
        let scene = try #require(Self.scenes.first)
        var pictures: [String: String] = [:]
        for state in scene.states {
            let first = try await picture(state, Self.lightM)
            let second = try await picture(state, Self.lightM)
            #expect(first == second, "\(state.id) draws differently the second time")
            pictures[state.id] = first
        }
        #expect(Set(pictures.values).count == scene.states.count, "two states draw the same picture: \(pictures)")
    }

    @Test func lightAndDarkDrawDifferently() async throws {
        for state in try #require(Self.scenes.first).states {
            let light = try await picture(state, Self.lightM)
            let dark = try await picture(state, Self.darkM)
            #expect(light != dark, "\(state.id) ignores the appearance")
        }
    }
}
#endif
