#if DEBUG
import LintelUI
import SwiftUI

/// DEBUG only: the pages of the welcome window that the shell draws itself (spec `2026-12-23-settings-welcome`,
/// "Welcome"), the first one and the last. The REAL `WelcomeColumnView` over a flow of its own; the shortcuts are in
/// memory, so nothing is registered and nothing of the user's is read. A plugin's step is in that plugin's gallery.
/// The Shortcut page is not here: its recorder reads the shortcut stored on the Mac that draws.
@MainActor enum WelcomeGallery {
    static let sceneID = "welcome.column"
    private static let window = GalleryPresentation.window(width: WelcomeLayout.width)

    static var scene: GalleryScene {
        GalleryScene(
            id: sceneID, title: "Welcome → first and last page",
            states: [
                GalleryState(
                    id: "intro",
                    summary:
                        "The first page: Hum, the greeting and one line, centred; Skip on the left, Continue on the right.",
                    presentation: window
                ) { AnyView(column(at: WelcomePage.introID)) },
                GalleryState(
                    id: "done",
                    summary:
                        "The last page: Hum done with its check, “You’re set” and how to open Lintel; Skip and Back, then Open Notes.",
                    presentation: window
                ) { AnyView(column(at: WelcomePage.doneID)) },
            ])
    }

    private static func column(at page: String) -> some View {
        let hotkeys = HotkeyService(
            registrar: InMemoryHotkeyRegistrar(), settings: InMemorySettingsStore(), readOccupied: { [] })
        hotkeys.refreshDefault()
        let flow = WelcomeFlow(pages: [WelcomePage(kind: .intro), WelcomePage(kind: .done)], startAt: page)
        return WelcomeColumnView(flow: flow, hotkeys: hotkeys).background(LintelBrand.windowBackground)
    }
}
#endif
