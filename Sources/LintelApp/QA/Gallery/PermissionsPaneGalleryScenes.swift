#if DEBUG
import LintelKit
import LintelUI
import SwiftUI

/// DEBUG only: the gallery scenes of Settings → Permissions. Every state draws the REAL `PermissionsForm` over made-up
/// rows; no permission is read or asked and System Settings does not open.
@MainActor enum PermissionsPaneGallery {
    static let sceneID = "settings.permissions"

    private static let window = GalleryPresentation.window(width: SettingsLayout.mainColumnWidth)

    static var scene: GalleryScene {
        GalleryScene(
            id: sceneID, title: "Settings → Permissions",
            states: [
                state(
                    "nothing-allowed", "Nothing allowed yet: three rows that need the user, each with its button.",
                    accessibility: .denied, microphone: .notDetermined, systemAudio: .notDetermined),
                state(
                    "all-allowed", "Accessibility and Microphone allowed; system audio cannot be checked.",
                    accessibility: .granted, microphone: .granted, systemAudio: .notDetermined),
            ])
    }

    private static func state(
        _ id: String, _ summary: String, accessibility: PermissionStatus, microphone: PermissionStatus,
        systemAudio: PermissionStatus
    ) -> GalleryState {
        let rows = [
            PermissionRowState(permission: .accessibility, status: accessibility, pluginNames: ["Dictation"]),
            PermissionRowState(permission: .microphone, status: microphone, pluginNames: ["Dictation", "Meetings"]),
            PermissionRowState(permission: .systemAudioRecording, status: systemAudio, pluginNames: ["Meetings"]),
        ]
        return GalleryState(id: id, summary: summary, presentation: window) {
            // The buttons' style is the main window's (`MainWindowController`), which a scene does not have.
            AnyView(
                PermissionsForm(rows: PermissionRowState.problemsFirst(rows))
                    .settingsColumn()
                    .buttonStyle(LintelSecondaryButtonStyle()))
        }
    }
}
#endif
