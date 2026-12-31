import LintelSpeech
import LintelUI
import Testing

@testable import DictationPlugin

/// What VoiceOver gets from the dictation pill in every state (spec `2026-12-23-hum-pills`, "Accessibility"): the
/// label, the named actions and the announcement. A change of the pill's look must leave this table as it is.
@MainActor @Suite struct DictationHUDLabelTests {
    private struct Row {
        var state: HUDState
        var label: String
        var actions: [String] = []
        var announcement: String?
    }

    private let usb = InputFallback(requestedName: "USB MICROPHONE", usingName: "MacBook Pro Microphone")
    private let unnamed = InputFallback(requestedName: "USB MICROPHONE", usingName: nil)
    private let cancel = "cancel: Cancel dictation"

    private func recordingRows() -> [Row] {
        let replaced = "“USB MICROPHONE” unavailable – using “MacBook Pro Microphone”"
        let byDefault = "“USB MICROPHONE” unavailable – using the system input"
        return [
            Row(
                state: .recording(.init(level: 0.6)), label: "Dictation, recording, 0:12. Esc cancels.",
                actions: [cancel], announcement: "Recording started"),
            Row(
                state: .recording(.init(loadingModel: true)), label: "Dictation, recording, 0:12. Esc cancels.",
                actions: [cancel]),
            Row(
                state: .recording(.init(escapeCancels: false)), label: "Dictation, recording, 0:12. ✕ cancels.",
                actions: [cancel], announcement: "Recording started"),
            Row(
                state: .recording(.init(secondsLeft: 9)),
                label: "Dictation, recording, 0:12. Stops in 9 s. Esc cancels.", actions: [cancel]),
            Row(
                state: .recording(.init(fallback: usb)),
                label: "Dictation, recording, 0:12. \(replaced). Esc cancels.", actions: [cancel],
                announcement: replaced),
            Row(
                state: .recording(.init(fallback: unnamed)),
                label: "Dictation, recording, 0:12. \(byDefault). Esc cancels.", actions: [cancel],
                announcement: byDefault),
        ]
    }

    /// The one-line states: the label is the line, and it is announced (but for the microphone prompt).
    private func line(_ state: HUDState, _ text: String, _ actions: [String] = []) -> Row {
        Row(state: state, label: text, actions: actions, announcement: text)
    }

    private func otherRows() -> [Row] {
        [
            Row(state: .allowMicrophone, label: "Allow the microphone in the dialog"),
            Row(state: .finishing, label: "Dictation, finishing", announcement: "Recording stopped"),
            Row(state: .pasted, label: "Pasted", announcement: "Pasted"),
            line(.pastedUnformatted(all: true), "Pasted without cleanup"),
            line(.sentOutside, "Text went to a model outside this Mac"),
            line(.copied(.targetGone), "Copied, paste with ⌘V"),
            line(.copied(.secureEventInput), "Copied, paste with ⌘V"),
            line(.copied(.noAccessibility), "Copied, paste with ⌘V", ["allowAccessibility: Allow"]),
            line(.pastedAsSpoken(.init(.tooSlow, name: "Claude")), "Claude too slow, pasted as spoken"),
            line(.pastedAsSpoken(.init(.notSignedIn, name: "Claude")), "Claude is signed out, pasted as spoken"),
            line(.pastedAsSpoken(.init(.rateLimited, name: "Claude")), "Claude limit reached, pasted as spoken"),
            line(.pastedAsSpoken(.init(.network, name: "Claude")), "No network for Claude, pasted as spoken"),
            line(.pastedAsSpoken(.init(.unavailable, name: "Claude")), "Claude unavailable, pasted as spoken"),
            line(.problem(.modelMissing), "No speech model", ["openModels: Download"]),
            line(.problem(.modelUnavailable), "Speech model isn't working", ["openModels: Fix"]),
            line(.problem(.modelFailedToLoad), "Speech model isn't working", ["openModels: Fix"]),
            line(.problem(.speechModelBusy), "Dictation is back after the meeting"),
            line(.problem(.microphoneDenied), "No microphone access", ["openSettings: Allow"]),
            line(.problem(.noMicrophone), "No microphone found"),
            line(.problem(.nothingHeard), "Nothing heard"),
            line(.problem(.nothingToPaste), "Nothing to paste yet"),
        ]
    }

    @Test func theLabelOfEveryStateIsUnchanged() throws {
        for row in recordingRows() + otherRows() {
            // The 3 s microphone line is a matter of the eye: VoiceOver has the same with and without it.
            for lineVisible in [true, false] {
                let content = try #require(
                    row.state.pill(elapsed: 12, microphoneLineVisible: lineVisible), "\(row.state)")
                #expect(content.accessibilityLabel == row.label, "\(row.state)")
                #expect(content.accessibilityActions.map { "\($0.id): \($0.name)" } == row.actions, "\(row.state)")
            }
            #expect(row.state.announcement == row.announcement, "\(row.state)")
        }
        // A partial cleanup shows no pill and says nothing.
        #expect(HUDState.pastedUnformatted(all: false).pill() == nil)
        #expect(HUDState.pastedUnformatted(all: false).announcement == nil)
    }
}
