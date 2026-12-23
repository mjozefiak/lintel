#if DEBUG
import AppKit
import Testing

@testable import LintelUI

/// Hum's gallery scene (spec `2026-12-23-hum-pills`, step 1): every face is there, every state draws in both CI
/// appearances and the states differ. The pictures themselves are compared by the app bundle in CI.
@MainActor
@Suite(.serialized)
struct HumGalleryTests {
    private static let lightM = GalleryVariant(appearance: .light, textSize: .medium, language: "en")
    private static let darkM = GalleryVariant(appearance: .dark, textSize: .medium, language: "en")

    private var scene: GalleryScene? { LintelUIGallery.scenes.first { $0.id == "ui.hum" } }

    @Test func theSceneHasEveryFaceAndTheReducedOne() throws {
        let scene = try #require(scene)
        #expect(GalleryScene.validationProblems(LintelUIGallery.scenes).isEmpty)
        #expect(
            scene.states.map(\.id) == [
                "idle", "listening", "thinking", "done", "done-without-check", "error", "sleeping", "reduced-motion",
            ])
        #expect(HumGallery.sizes == [32, 38, 84, 112])
    }

    @Test func everyStateDrawsInBothAppearancesAndTheFacesDiffer() async throws {
        let states = try #require(scene).states
        var pictures: [String: [UInt8]] = [:]
        for state in states {
            for variant in [Self.lightM, Self.darkM] {
                let bitmap = try await GalleryRenderer.render(state, variant)
                let bytes = try #require(GalleryPixels(bitmap)?.bytes)
                var distinct = Set<UInt32>()
                for index in stride(from: 0, to: bytes.count - 3, by: 28) {
                    distinct.insert(
                        UInt32(bytes[index]) << 16 | UInt32(bytes[index + 1]) << 8 | UInt32(bytes[index + 2]))
                }
                #expect(distinct.count > 3, "\(state.id) \(variant.name) drew a blank picture")
                if variant == Self.lightM { pictures[state.id] = Array(bytes) }
            }
        }
        let ids = Array(pictures.keys).sorted()
        for (index, first) in ids.enumerated() {
            for second in ids[(index + 1)...] {
                #expect(pictures[first] != pictures[second], "\(first) and \(second) draw the same picture")
            }
        }
    }

    /// `cacheDisplay` draws the layers: the orb's teal is in the picture, in each theme its own.
    @Test func thePictureHoldsTheOrbsColour() async throws {
        let idle = try #require(scene?.states.first { $0.id == "idle" })
        for (variant, teal) in [(Self.lightM, BrandPalette.accentLight), (Self.darkM, BrandPalette.accentDark)] {
            let bitmap = try await GalleryRenderer.render(idle, variant)
            let pixels = try #require(GalleryPixels(bitmap))
            var found = 0
            for index in stride(from: 0, to: pixels.bytes.count - 3, by: 4) {
                let distance =
                    abs(Int(pixels.bytes[index]) - Int(teal >> 16 & 0xFF))
                    + abs(Int(pixels.bytes[index + 1]) - Int(teal >> 8 & 0xFF))
                    + abs(Int(pixels.bytes[index + 2]) - Int(teal & 0xFF))
                if distance <= 6 { found += 1 }
            }
            #expect(found > 1000, "\(variant.name): \(found) pixels of the orb")
        }
    }
}
#endif
