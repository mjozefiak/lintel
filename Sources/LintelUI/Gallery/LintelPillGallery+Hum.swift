#if DEBUG
import SwiftUI

/// DEBUG only: the states of `ui.pill` that came with Hum (spec `2026-12-23-hum-pills`): the round finished pill and
/// the rows of "Does the Polish text fit?" that the scene did not have. They are built from ready content; the
/// meeting's and the suggestion's mapping is not built yet. A text cut in a picture at XL in Polish is a defect.
extension LintelPillGallery {
    private static var othersOnly: PillContent {
        let line = text("No microphone access", "Brak dostępu do mikrofonu")
        return PillContent(
            glyph: .microphone, text: line,
            action: PillAction(
                id: "record", title: text("Only the others", "Tylko rozmówcy"),
                accessibilityName: text("Record others only", "Nagraj tylko rozmówców"), style: .primary),
            hoverActions: [PillAction(id: "allow", title: text("Allow", "Zezwól"), style: .link)],
            close: PillClose(id: "dismiss", accessibilityName: text("Dismiss", "Zamknij"), visibility: .onHover),
            accessibilityLabel: line)
    }

    private static var hoveredProblem: PillContent {
        let line = text("Can't hear your microphone", "Nie słychać Twojego mikrofonu")
        return PillContent(
            glyph: .live(dot: true), lineGlyph: .microphone, text: line,
            action: PillAction(id: "fix", title: text("Fix", "Napraw")),
            hoverActions: [PillAction(id: "end", title: text("End", "Zakończ"))],
            stop: PillAction(
                id: "stop", title: "", accessibilityName: text("End recording", "Zakończ nagrywanie"), style: .stop),
            accessibilityLabel: line)
    }

    static var humStates: [GalleryState] {
        [
            state(
                "done-round",
                "Finished without words (a dictation after the paste): a circle with the happy Hum, the ✓ in its drawing."
            ) {
                PillContent(glyph: .done, accessibilityLabel: text("Pasted", "Wklejono"))
            },
            state(
                "message-provider-line",
                "The longest dictation line (Polish: „Brak sieci dla Claude, wklejono bez porządkowania”): a waiting Hum, the triangle and the whole line."
            ) {
                let line = text(
                    "No network for Claude, pasted as spoken", "Brak sieci dla Claude, wklejono bez porządkowania")
                return PillContent(glyph: .attention, text: line, accessibilityLabel: line)
            },
            state(
                "prompt-others-only",
                "A meeting without microphone access: the line and \"Only the others\"; the ✕ is on hover (P2 = A)."
            ) { othersOnly },
            state(
                "prompt-others-only-hover",
                "The same, hovered: \"Allow\" and the ✕ appear.",
                expanded: true
            ) { othersOnly },
            state(
                "live-clock-problem-hover",
                "A meeting's problem, hovered: the line, its button, End and stop, with no time, wave or meters.",
                expanded: true
            ) { hoveredProblem },
        ]
    }
}
#endif
