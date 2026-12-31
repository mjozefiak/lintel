#if DEBUG
import LintelUI
import SwiftUI

/// DEBUG only: Clipboard's step of the welcome window, the REAL `ClipboardOnboardingView` on the shared page. No
/// history is opened, no pasteboard is read and no permission is asked.
@MainActor enum ClipboardWelcomeGallery {
    static var scene: GalleryScene {
        GalleryScene(
            id: "clipboard.welcome", title: "Welcome → Clipboard",
            states: [
                state("needs-accessibility", "Accessibility not allowed: its row has the button.", pasteAllowed: false),
                state("allowed", "Accessibility allowed: its row says so with a check.", pasteAllowed: true),
            ])
    }

    private static func state(_ id: String, _ summary: String, pasteAllowed: Bool) -> GalleryState {
        GalleryState(id: id, summary: summary, presentation: .window(width: WelcomeLayout.width)) {
            let clipboard = ClipboardState()
            clipboard.pasteAllowed = pasteAllowed
            return AnyView(page(clipboard))
        }
    }

    private static func page(_ state: ClipboardState) -> some View {
        WelcomeStepLayout(
            heading: String(localized: ClipboardPlugin.manifest.displayName),
            text: String(localized: ClipboardOnboardingView.text), accessibilityLabel: ""
        ) {
            ClipboardOnboardingView(state: state, actions: ClipboardActions())
        } footer: {
            WelcomeFooterBar(
                skip: {}, back: {},
                primaryTitle: String(localized: "Continue", comment: "Onboarding button that goes to the next step")
            ) {}
        }
        .background(LintelBrand.windowBackground)
    }
}
#endif
