#if DEBUG
import LintelKit
import LintelUI
import SwiftUI

/// DEBUG only: the design gallery scene of the two ways Start gained (LIN-146): "Show all" to the list of all
/// actions, and the first day's voice note row as a button. 544 pt and 660 pt are the section in a window 600 pt and
/// 880 pt wide.
extension StartGallery {
    static var paths: GalleryScene {
        let small = GalleryPresentation.window(width: 544, height: 700)
        let large = GalleryPresentation.window(width: 660, height: 700)
        /// A window tiled to about 310 pt, beside the 56 pt rail.
        let tiled = GalleryPresentation.window(width: 254, height: 900)
        let tiledVariants = [
            GalleryVariant(appearance: .light, textSize: .medium, language: "en"),
            GalleryVariant(appearance: .light, textSize: .extraLarge, language: "pl"),
        ]
        func state(
            _ id: String, _ summary: String, _ scenario: StartGalleryCase,
            presentation: GalleryPresentation, variants: [GalleryVariant] = GalleryVariant.ciSubset
        ) -> GalleryState {
            GalleryState(id: id, summary: summary, presentation: presentation, variants: variants) {
                AnyView(scenario.view())
            }
        }
        let showAll = StartGalleryCase(actions: .waiting)
        func firstDay(_ voice: VoiceRecordingState) -> StartGalleryCase {
            StartGalleryCase(
                meetings: [], manualNotes: false, voiceNotes: true, voiceNotesReleased: true, words: [],
                voiceState: voice)
        }
        return GalleryScene(
            id: "start.paths", title: "Start: all actions, a voice note on the first day",
            states: [
                state(
                    "show-all-600", "Seven actions wait and three are listed: “Show all” leads to the rest.", showAll,
                    presentation: small),
                state("show-all-880", "The same in a window 880 pt wide.", showAll, presentation: large),
                state(
                    "voice-600", "The voice note row is a button, with the user’s shortcut.", firstDay(.idle),
                    presentation: small),
                state("voice-880", "The same in a window 880 pt wide.", firstDay(.idle), presentation: large),
                state(
                    "voice-busy", "A meeting holds the microphone: the row is off and says so.",
                    firstDay(.busy(.meeting)), presentation: small),
                state(
                    "narrow-show-all", "A tiled window: “Show all” under the heading where the two do not fit.",
                    showAll, presentation: tiled, variants: tiledVariants),
            ])
    }
}

/// A voice recording that records nothing and stays in one state.
@MainActor final class StartGalleryVoice: VoiceRecording {
    private let state: VoiceRecordingState
    /// Held so that no stream ends while the picture is drawn.
    private var open: [AsyncStream<VoiceRecordingState>.Continuation] = []

    init(_ state: VoiceRecordingState) {
        self.state = state
    }

    func states() -> AsyncStream<VoiceRecordingState> {
        let (stream, continuation) = AsyncStream.makeStream(of: VoiceRecordingState.self)
        continuation.yield(state)
        open.append(continuation)
        return stream
    }

    func start() async {}
    func stop() async -> NoteKey? { nil }
}
#endif
