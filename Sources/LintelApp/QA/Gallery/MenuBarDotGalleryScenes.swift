#if DEBUG
import AppKit
import LintelUI
import SwiftUI

/// DEBUG only: the menu bar dot for waiting actions (spec `2026-12-09-post-meeting-actions`, "Pill and dot"; D10: one
/// dot, shared with the update dot). It draws the real menu bar image with the real `UpdateBadgeView` in a view the
/// size of the status item; the neighbours on the strip are only context.
@MainActor enum MenuBarDotGallery {
    static let sceneID = "actions.menu-bar-dot"

    static var scene: GalleryScene {
        GalleryScene(
            id: sceneID, title: "Menu bar → dot for waiting actions",
            states: [
                state(
                    "waiting",
                    "Actions wait after the pill went: the menu bar ring keeps the dot until the Actions tab or the inbox is shown.",
                    dot: true),
                state("none", "Nothing waits: the plain ring.", dot: false),
            ])
    }

    private static func state(_ id: String, _ summary: String, dot: Bool) -> GalleryState {
        GalleryState(id: id, summary: summary, presentation: .window(width: 220, height: 40)) {
            AnyView(Strip(dot: dot))
        }
    }

    private struct Strip: View {
        let dot: Bool

        var body: some View {
            HStack(spacing: 12) {
                Spacer(minLength: 0)
                StatusButton(dot: dot).frame(width: 24, height: 22)
                Image(systemName: "wifi")
                Image(systemName: "battery.75percent")
                Text(verbatim: "10:42")
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(LintelBrand.ink)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(LintelBrand.windowBackground)
            .accessibilityHidden(true)
        }
    }

    /// The status item button as `StatusItemController` builds it: the template image and the dot's own frame.
    private struct StatusButton: NSViewRepresentable {
        let dot: Bool

        func makeNSView(context: Context) -> NSView {
            let button = Flipped(frame: NSRect(x: 0, y: 0, width: 24, height: 22))
            let image = NSImageView(image: LintelMark.menuBarImage())
            image.frame = button.bounds
            image.imageScaling = .scaleNone
            image.contentTintColor = .labelColor
            button.addSubview(image)
            if dot {
                button.addSubview(UpdateBadgeView(frame: UpdateBadgeView.frame(in: button.bounds, flipped: true)))
            }
            return button
        }

        func updateNSView(_ view: NSView, context: Context) {}

        private final class Flipped: NSView {
            override var isFlipped: Bool { true }
        }
    }
}
#endif
