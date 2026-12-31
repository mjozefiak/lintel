#if DEBUG
import LintelUI
import SwiftUI

/// DEBUG only: the meeting pill in every state (spec `2026-12-23-hum-pills`, "Faces", "After End"): the real
/// `LintelPill` drawn from the real `MeetingHUDState.pill`, over made-up recordings. Nothing starts: no microphone, no
/// system audio, no panel. There is no Reduce Motion state: the picture would be the same.
@MainActor enum MeetingPillStatesGallery {
    static var scene: GalleryScene {
        GalleryScene(id: "meetings.recording-pill", title: "Meeting pill (Hum)", states: states)
    }

    private static func recording(
        seconds: Int = 754, _ change: (inout MeetingHUDState.Recording) -> Void = { _ in }
    ) -> MeetingHUDState {
        var recording = MeetingHUDState.Recording(elapsedSeconds: seconds, micLevel: 0.55, systemLevel: 0.35)
        change(&recording)
        return .recording(recording)
    }

    private static func state(
        _ id: String, _ summary: String, _ content: MeetingHUDState, lineVisible: Bool = true,
        expanded: Bool = false
    ) -> GalleryState {
        GalleryState(id: id, summary: summary, presentation: .hud(shape: .capsule), includesLargeInSheet: true) {
            AnyView(
                LintelPill(content.pill(lineVisible: lineVisible), expanded: expanded)
                    .environment(\.lintelRingMotion, .frozen))
        }
    }

    static var states: [GalleryState] {
        live + problems + after + refusals
    }

    private static var live: [GalleryState] {
        [
            state("allow-microphone", "The system's prompt is on screen.", .allowMicrophone),
            state("recording", "Hum listens: time, one wave of both tracks, stop.", recording()),
            state("recording-hover", "Hovered: a meter per track and End.", recording(), expanded: true),
            state("recording-past-an-hour", "The clock past one hour.", recording(seconds: 3_723), expanded: true),
            state(
                "recording-microphone-only", "No system audio: one meter.", recording { $0.recordsSystem = false },
                expanded: true),
            state(
                "consent", "The first 8 s: the reminder stands in place of the time.",
                recording(seconds: 3) { $0.showsConsent = true }),
            state("countdown", "Before the limit: the amber countdown.", recording { $0.secondsLeft = 120 }),
        ]
    }

    /// A problem line takes the place of the time, the wave and the meters.
    private static var problems: [GalleryState] {
        let changes: [(String, String, (inout MeetingHUDState.Recording) -> Void)] = [
            ("low-disk", "The disk runs full.", { $0.lowDisk = true }),
            ("write-problem", "Text could not be saved.", { $0.writeProblem = true }),
            ("detection-failed", "Text is no longer written.", { $0.detectionFailed = true }),
            ("microphone-disconnected", "The microphone went away.", { $0.lost = [.mic] }),
            ("microphone-not-recorded", "The microphone did not start.", { $0.unavailable = [.mic] }),
            (
                "microphone-retrying", "Try again was pressed.",
                {
                    $0.unavailable = [.mic]
                    $0.retryingMicrophone = true
                }
            ),
            (
                "microphone-replaced", "The chosen microphone is missing.",
                { $0.microphoneFallback = .init(requested: "USB Microphone", using: "MacBook Pro Microphone") }
            ),
            ("others-stopped", "The system audio stopped.", { $0.lost = [.system] }),
            ("others-silent", "The system audio is silent.", { $0.noSystemAudio = true }),
            ("microphone-silent", "The microphone is silent.", { $0.noMicrophoneAudio = true }),
            ("model-unavailable", "The text comes after the meeting.", { $0.modelUnavailable = false }),
        ]
        return changes.map { id, summary, change in state(id, summary, recording(change)) } + [
            state(
                "problem-hover", "Hovered: End beside the line's button.", recording { $0.noSystemAudio = true },
                expanded: true),
            state(
                "problem-after-its-time", "After 10 s: the amber dot, the time and the wave again.",
                recording { $0.noSystemAudio = true }, lineVisible: false),
        ]
    }

    private static var after: [GalleryState] {
        [
            state("saving", "After End.", .finishing),
            state("saving-hover", "Hovered: the whole sentence takes the line's place.", .finishing, expanded: true),
            state("transcribing", "Segments are left.", .processing(.transcribing(remaining: 3))),
            state(
                "transcribing-hover", "Hovered: how many are left.", .processing(.transcribing(remaining: 3)),
                expanded: true),
            state("recognising-hover", "Speakers.", .processing(.recognisingSpeakers), expanded: true),
            state("saved", "Saved, with Open.", .saved),
            state("saved-incomplete", "Saved without all of its text.", .savedIncomplete),
            state("ready-1", "One action.", .ready(actions: 1)),
            state("ready-3", "Three actions (the Polish \"few\" form).", .ready(actions: 3)),
            state("ready-5", "Five actions (the Polish \"many\" form).", .ready(actions: 5)),
        ]
    }

    private static var refusals: [GalleryState] {
        let problems: [(String, MeetingHUDState.Problem)] = [
            ("model-missing", .modelMissing), ("model-broken", .modelUnavailable),
            ("library-unavailable", .libraryUnavailable),
            ("microphone-denied", .microphoneDenied(offersSystemOnly: false)),
            ("microphone-denied-others", .microphoneDenied(offersSystemOnly: true)), ("no-audio", .noAudioInput),
            ("low-disk-at-start", .lowDiskAtStart), ("still-saving", .stillProcessing),
            ("model-being-removed", .modelBeingRemoved), ("note-recording", .noteRecording),
            ("nothing-heard", .nothingHeard), ("did-not-start", .couldNotStart), ("not-saved", .failed),
        ]
        return problems.map { id, problem in state(id, "The start or the meeting failed.", .problem(problem)) } + [
            state(
                "microphone-denied-others-hover", "Hovered: Allow and the ✕ join \"Only the others\".",
                .problem(.microphoneDenied(offersSystemOnly: true)), expanded: true)
        ]
    }
}
#endif
