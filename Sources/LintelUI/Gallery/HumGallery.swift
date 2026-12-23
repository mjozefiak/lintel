#if DEBUG
import SwiftUI

/// DEBUG only (spec `2026-12-23-hum-pills`, step 1): the real `HumView` in every pose at the sizes it is used at, 32
/// and 38 pt on the small grid, 84 and 112 pt on the full one. The scene is still (`.frozen`), in the window too.
@MainActor enum HumGallery {
    static var scene: GalleryScene {
        GalleryScene(id: "ui.hum", title: "HumView: the mascot", states: states)
    }

    static let sizes: [CGFloat] = [32, 38, 84, 112]

    /// The width of a size's column: room for its label under the smallest ones.
    static func column(_ size: CGFloat) -> CGFloat { max(size, 44) }

    static let poses: [HumPose] = [
        .idle, .listening, .thinking, .done(showsCheck: true), .done(showsCheck: false), .error, .sleeping,
    ]

    private static func state(
        _ id: String, _ summary: String, _ poses: [HumPose], motion: LintelRingMotion = .frozen
    ) -> GalleryState {
        GalleryState(id: id, summary: summary, presentation: .window(width: 420)) {
            AnyView(HumSheet(title: id, poses: poses, motion: motion))
        }
    }

    static var states: [GalleryState] {
        [
            state(
                "idle",
                "Waits: open eyes (they blink live, every 5.5 s). 32 and 38 pt are the small drawing, 84 and 112 pt the full one with its highlight and the flat ellipse under it.",
                [.idle]),
            state(
                "listening",
                "Listens: wider eyes and one ripple that breathes live (4 s). 84 and 112 pt are the small drawing scaled up. The brand sheet's full one is not in the app: a screen that needs it adds it.",
                [.listening]),
            state(
                "thinking",
                "Works: looks up, one eye squints, half a ring that turns live (1.1 s a turn). 84 and 112 pt are the small drawing scaled up. The brand sheet's full one is not in the app: a screen that needs it adds it.",
                [.thinking]),
            state(
                "done",
                "Done, with the ✓ in the drawing (the round pill): happy eyes; the full drawing adds a smile and sparkles.",
                [.done(showsCheck: true)]),
            state(
                "done-without-check",
                "Done without the ✓ in the drawing, for a place that has its own ✓ beside Hum.",
                [.done(showsCheck: false)]),
            state(
                "error",
                "A failure: dazed and tilted, an open ring in the error colour. 84 and 112 pt are the small drawing scaled up. The brand sheet's full one is not in the app: a screen that needs it adds it.",
                [.error]),
            state(
                "sleeping",
                "Nothing here yet: closed eyes and two z's. 32 and 38 pt are the full drawing scaled down. The brand sheet's small one is not in the app: a screen that needs it adds it.",
                [.sleeping]),
            state(
                "reduced-motion",
                "Reduce Motion, every face: nothing breathes, turns or blinks, and the working arc is a still half ring. The picture equals the still ones; live, nothing runs.",
                poses, motion: .reduced),
        ]
    }
}

/// One row per pose, one column per size, with the size under the first row.
private struct HumSheet: View {
    let title: String
    let poses: [HumPose]
    let motion: LintelRingMotion

    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(poses.enumerated()), id: \.offset) { _, pose in
                HStack(alignment: .center, spacing: 16) {
                    ForEach(HumGallery.sizes, id: \.self) { size in
                        HumView(pose, size: size)
                            .frame(width: HumGallery.column(size))
                    }
                }
            }
            HStack(spacing: 16) {
                ForEach(HumGallery.sizes, id: \.self) { size in
                    Text(verbatim: "\(Int(size)) pt")
                        .font(textSize.font(.caption1))
                        .foregroundStyle(LintelBrand.secondaryText)
                        .frame(width: HumGallery.column(size))
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.lintelRingMotion, motion)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}
#endif
