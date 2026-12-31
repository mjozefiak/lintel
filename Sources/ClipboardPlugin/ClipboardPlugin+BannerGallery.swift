#if DEBUG
import LintelKit
import LintelUI
import SwiftUI

/// DEBUG only: the design gallery scene of the banners above the clipboard history in the panel (LIN-144). The real
/// `ClipboardStatusView` over an invented state; no history, pasteboard or Keychain is touched.
extension ClipboardPlugin: GalleryProviding {
    public static var galleryScenes: [GalleryScene] { [ClipboardBannerGallery.scene, ClipboardWelcomeGallery.scene] }
}

@MainActor enum ClipboardBannerGallery {
    /// The panel's width (`PanelModel.Metrics.width`, which plugins cannot import).
    private static let panel = GalleryPresentation.window(width: 760)

    static var scene: GalleryScene {
        GalleryScene(
            id: "clipboard.banners", title: "Panel → Clipboard history → banners",
            states: [
                state("paused", "Recording paused: Resume.") { $0.isPaused = true },
                state("no-accessibility", "Accessibility not allowed: Return copies, a way to the setting.") {
                    $0.pasteAllowed = false
                },
                state("history-reset", "A new, empty history was started: the notice can be dismissed.") {
                    $0.historyWasReset = true
                },
                state("access-denied", "Pasteboard access denied: a way to Privacy & Security.") {
                    $0.access = .alwaysDeny
                },
                state("every-banner", "The most banners at once, in their order.") {
                    $0.availability = .keychainUnavailable
                    $0.access = .ask
                    $0.isPaused = true
                    $0.historyWasReset = true
                    $0.pasteAllowed = false
                },
            ])
    }

    private static func state(
        _ id: String, _ summary: String, _ prepare: @escaping @MainActor @Sendable (ClipboardState) -> Void
    ) -> GalleryState {
        GalleryState(id: id, summary: summary, presentation: panel) {
            let state = ClipboardState()
            state.availability = .ready
            state.pasteAllowed = true
            prepare(state)
            // The panel sets no `lintelTextSize` and tints with the brand accent (`PanelController`), so the banners are
            // drawn that way here too: their size does not follow the variant.
            return AnyView(
                ClipboardStatusView(state: state, actions: ClipboardActions())
                    .lintelTextSize(.default)
                    .lintelBrand())
        }
    }
}
#endif
