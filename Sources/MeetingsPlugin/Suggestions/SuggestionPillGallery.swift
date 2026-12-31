#if DEBUG
import LintelKit
import LintelUI
import SwiftUI

/// DEBUG only: the two suggestion pills (spec `2026-12-23-hum-pills`, step 3): the real `LintelPill` drawn from the
/// real `SuggestionPrompt.pill`, over made-up meetings. Nothing starts: no detector, no microphone, no panel. There is
/// no Reduce Motion state: the picture would be the same.
@MainActor enum SuggestionPillGallery {
    static var scene: GalleryScene {
        GalleryScene(id: "meetings.suggestion-pills", title: "Meeting suggestion pills (Hum)", states: states)
    }

    private static let meeting = SuggestionPrompt.meeting(bundleID: "com.google.Chrome", appName: "Google Chrome")
    private static let longName = SuggestionPrompt.meeting(
        bundleID: "com.microsoft.teams2", appName: "Microsoft Teams (work or school)")

    private static func state(
        _ id: String, _ summary: String, _ prompt: SuggestionPrompt, expanded: Bool = false, contrast: Bool = false
    ) -> GalleryState {
        GalleryState(id: id, summary: summary, presentation: .hud(shape: .capsule), includesLargeInSheet: true) {
            AnyView(
                LintelPill(prompt.pill, expanded: expanded)
                    .environment(\.lintelRingMotion, .frozen)
                    .environment(\.lintelIncreasedContrast, contrast))
        }
    }

    static var states: [GalleryState] {
        [
            state("meeting", "A call app uses the microphone: Hum waits, one line, Record and the ✕.", meeting),
            state(
                "meeting-hover", "Hovered: the link that stops suggestions for this app for good.", meeting,
                expanded: true),
            state(
                "meeting-long-name", "A long app name is shortened at the end; VoiceOver reads the whole name.",
                longName),
            state(
                "end-recording", "The meeting seems to be over: Hum listens, one End button; the ✕ keeps recording.",
                .endRecording(appName: "Google Chrome")),
            state(
                "increased-contrast-meeting", "Increase Contrast: the 1 pt border around the pill.", meeting,
                contrast: true),
        ]
    }
}
#endif
