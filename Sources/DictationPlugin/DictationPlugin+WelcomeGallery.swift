#if DEBUG
import LintelKit
import LintelSpeech
import LintelUI
import SwiftUI

/// DEBUG only: Dictation's step of the welcome window, the REAL `DictationSetupView` on the shared page. The models'
/// folder is an empty temporary one, the microphone is a made-up answer and nothing is downloaded or asked.
@MainActor enum DictationWelcomeGallery {
    private struct Authorizer: MicrophoneAuthorizer {
        let access: MicrophoneAccess
        func status() -> MicrophoneAccess { access }
        func requestAccess() async -> Bool { false }
    }

    static var scene: GalleryScene {
        GalleryScene(
            id: "dictation.welcome", title: "Welcome → Dictation",
            states: [
                state(
                    "nothing-yet",
                    "Nothing allowed or downloaded: one card, a row for the microphone, the model and Accessibility.",
                    microphone: .notDetermined, accessibility: false),
                state(
                    "allowed", "Microphone and Accessibility allowed: their rows say Done with a check.",
                    microphone: .granted, accessibility: true),
            ])
    }

    private static func state(
        _ id: String, _ summary: String, microphone: MicrophoneAccess, accessibility: Bool
    ) -> GalleryState {
        GalleryState(id: id, summary: summary, presentation: .window(width: WelcomeLayout.width)) {
            AnyView(page(microphone: microphone, accessibility: accessibility))
        }
    }

    private static func page(microphone: MicrophoneAccess, accessibility: Bool) -> some View {
        let settings = DictationSettings(
            PluginSettings(pluginID: DictationPlugin.manifest.id, store: GallerySettingsStore([:])), offersFull: true)
        let model = DictationSettingsModel(
            package: ModelCatalog.parakeetUltra,
            manager: ModelManager(
                directory: FileManager.default.temporaryDirectory.appending(
                    path: "lintel-gallery-welcome-models", directoryHint: .isDirectory)),
            settings: settings, authorizer: Authorizer(access: microphone), listDevices: { [] },
            pickFolder: { nil }, openURL: { _ in })
        return WelcomeStepLayout(
            heading: String(localized: DictationPlugin.manifest.displayName),
            text: String(localized: DictationSetupView.text), accessibilityLabel: ""
        ) {
            DictationSetupView(model: model, accessibilityAllowed: { accessibility })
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
