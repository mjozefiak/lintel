#if DEBUG
import LintelUI
import SwiftUI

/// DEBUG only: the gallery scene of the actions rows of Settings → Meetings (spec `2026-12-09-post-meeting-actions`,
/// "Every screen and state of the prototype", `settings.meetings.actions`). Each state draws the real banner and group
/// over a made-up value; no model is looked up or downloaded and no server is probed.
@MainActor enum MeetingActionsSettingsGallery {
    static let sceneID = "settings.meetings.actions"

    private static let modelName = "Qwen3.6 35B"
    private static let modelBytes: Int64 = 22_100_000_000

    private static func value(_ change: (inout MeetingActionsSettingsState) -> Void = { _ in })
        -> MeetingActionsSettingsState
    {
        var state = MeetingActionsSettingsState()
        state.modelName = modelName
        state.modelBytes = modelBytes
        change(&state)
        return state
    }

    static var scene: GalleryScene {
        GalleryScene(
            id: sceneID, title: "Settings → Meetings → Actions",
            states: [
                state("strong", "The actions model is installed: This Mac, Ready, no banner.", value()),
                state(
                    "strongdl",
                    "A Mac that can run the model and has not downloaded it (R1): Download first, Claude, My server, Not now.",
                    value { $0.localModel = .downloadable }),
                state(
                    "downloading", "The download runs, with progress and Cancel.",
                    value { $0.localModel = .downloading(done: 9_100_000_000) }),
                state(
                    "weak", "A Mac below the memory floor (D8): Claude, My server or Not now; no download.",
                    value { $0.localModel = .tooWeak }),
                state(
                    "paused", "After Not now (I7): only the quiet \"Actions are paused\" bar.",
                    value {
                        $0.localModel = .tooWeak
                        $0.saidNotNow = true
                    }),
                state(
                    "choice-claude", "Use Claude…: the consent sentence before anything is chosen (D11).",
                    value {
                        $0.localModel = .tooWeak
                        $0.choiceStep = .claudeConsent
                    }),
                state(
                    "choice-server", "Use My Server…: the address on this Mac and what the probe found (D22).",
                    value {
                        $0.localModel = .tooWeak
                        $0.choiceStep = .serverAddress("http://127.0.0.1:11434", modelsFound: 2)
                    }),
                state(
                    "claude", "Claude is chosen; the calendar switch is on and done actions stay forever.",
                    value {
                        $0.localModel = .tooWeak
                        $0.writer = .claude
                        $0.usesCalendar = true
                        $0.inboxDays = 0
                    }),
                state(
                    "server", "The user's server on this Mac is chosen; the calendar switch is off (default).",
                    value {
                        $0.localModel = .tooWeak
                        $0.writer = .server("127.0.0.1:11434")
                    }),
            ])
    }

    private static func state(_ id: String, _ summary: String, _ content: MeetingActionsSettingsState) -> GalleryState {
        GalleryState(id: id, summary: summary, presentation: .window(width: SettingsLayout.mainColumnWidth)) {
            let actions = MeetingActionsSettings(state: content)
            return AnyView(
                SettingsPane {
                    MeetingActionsBanner(actions: actions)
                    MeetingActionsSection(actions: actions)
                }
                .environment(\.lintelRingMotion, .frozen))
        }
    }
}
#endif
