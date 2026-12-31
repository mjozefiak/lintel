import AppKit
import LintelSpeech
import LintelTestSupport
import LintelUI
import Testing

@testable import DictationPlugin

/// The dictation pill for VoiceOver and Switch Control (LIN-145): the countdown is said once when it begins, the
/// button is named, and a pill with a button stays long enough to reach it, and goes once it is pressed. No window on
/// screen and nothing said aloud: the panel's `orderFront`, `orderOut` and `postAnnouncement` are replaced.
@MainActor @Suite struct DictationHUDAccessibilityTests {
    private let usb = InputFallback(requestedName: "USB MICROPHONE", usingName: "MacBook Pro Microphone")
    private let other = InputFallback(requestedName: "USB MICROPHONE", usingName: "Studio Display Microphone")

    private func recording(level: Float = 0, secondsLeft: Int? = nil, fallback: InputFallback? = nil) -> HUDState {
        .recording(.init(level: level, secondsLeft: secondsLeft, fallback: fallback))
    }

    // MARK: The countdown

    @Test func theCountdownIsSaidOnceWhenItBegins() {
        var gate = AnnouncementGate()
        #expect(gate.announce(recording()) == "Recording started")
        #expect(gate.announce(recording(secondsLeft: 30)) == "Stops in 30 s")
        #expect(gate.announce(recording(level: 0.8, secondsLeft: 30)) == nil)
        #expect(gate.announce(recording(level: 0.2, secondsLeft: 29)) == nil)
        #expect(gate.announce(recording(secondsLeft: 1)) == nil)
    }

    @Test func aMicrophoneChangeDuringTheCountdownIsSaidAndTheCountdownIsNotRepeated() throws {
        var gate = AnnouncementGate()
        _ = gate.announce(recording())
        _ = gate.announce(recording(secondsLeft: 30))
        #expect(gate.announce(recording(secondsLeft: 30, fallback: usb)) == usb.message)
        #expect(gate.announce(recording(level: 0.5, secondsLeft: 29, fallback: usb)) == nil)
        #expect(gate.announce(recording(secondsLeft: 28, fallback: other)) == other.message)
        #expect(gate.announce(recording(secondsLeft: 27, fallback: other)) == nil)
    }

    @Test func aReplacedMicrophoneDoesNotHideTheCountdown() {
        var gate = AnnouncementGate()
        #expect(gate.announce(recording(fallback: usb)) == usb.message)
        #expect(gate.announce(recording(secondsLeft: 30, fallback: usb)) == "Stops in 30 s")
        // Both new at once: one announcement with both.
        var fresh = AnnouncementGate()
        #expect(fresh.announce(recording(secondsLeft: 30, fallback: usb)) == "\(usb.message). Stops in 30 s")
    }

    @Test func theNextRecordingSaysItsCountdownAgain() {
        var gate = AnnouncementGate()
        #expect(gate.announce(recording(secondsLeft: 30)) == "Stops in 30 s")
        // Through the states of a finished dictation, the panel never hidden.
        _ = gate.announce(.finishing)
        _ = gate.announce(recording())
        #expect(gate.announce(recording(secondsLeft: 30)) == "Stops in 30 s")
        // Straight into the next recording.
        _ = gate.announce(recording())
        #expect(gate.announce(recording(secondsLeft: 30)) == "Stops in 30 s")
        // After the panel was hidden (Esc).
        gate.reset()
        #expect(gate.announce(recording(secondsLeft: 30)) == "Stops in 30 s")
    }

    // MARK: The button

    private static let buttonStates: [(HUDState, String)] = [
        (.copied(.noAccessibility), "Copied, paste with ⌘V. Allow"),
        (.problem(.modelMissing), "No speech model. Download"),
        (.problem(.modelUnavailable), "Speech model isn't working. Fix"),
        (.problem(.modelFailedToLoad), "Speech model isn't working. Fix"),
        (.problem(.microphoneDenied), "No microphone access. Allow"),
    ]

    private static let statesWithoutAButton: [HUDState] = [
        .allowMicrophone, .recording(.init()), .recording(.init(secondsLeft: 30)), .finishing, .pasted,
        .pastedUnformatted(all: true), .pastedUnformatted(all: false), .copied(.targetGone),
        .copied(.secureEventInput), .sentOutside, .pastedAsSpoken(.init(.tooSlow, name: "Claude")),
        .problem(.speechModelBusy), .problem(.noMicrophone), .problem(.nothingHeard), .problem(.nothingToPaste),
    ]

    @Test func theAnnouncementNamesTheButton() {
        for (state, spoken) in Self.buttonStates {
            var gate = AnnouncementGate()
            #expect(gate.announce(state) == spoken, "\(state)")
        }
        var gate = AnnouncementGate()
        #expect(gate.announce(.problem(.nothingHeard)) == "Nothing heard")
    }

    @Test func aResultShownAgainIsSaidAgain() {
        // The dictation key twice while "No speech model" is still up: nothing comes between the two.
        var gate = AnnouncementGate()
        #expect(gate.announce(.problem(.modelMissing)) == "No speech model. Download")
        #expect(gate.announce(.problem(.modelMissing)) == "No speech model. Download")
    }

    // MARK: The time

    @Test func onlyAPillWithAButtonStaysLongerAndOnlyWithTheTechnology() {
        for (state, _) in Self.buttonStates {
            #expect(state.hidesAfter(assisted: true) == .seconds(20), "\(state)")
            #expect(state.hidesAfter(assisted: false) == .seconds(3), "\(state)")
        }
        for state in Self.statesWithoutAButton {
            #expect(state.hidesAfter(assisted: true) == state.hidesAfter, "\(state)")
            #expect(state.hidesAfter(assisted: false) == state.hidesAfter, "\(state)")
        }
        #expect(HUDState.pasted.hidesAfter(assisted: true) == .milliseconds(600))
        #expect(HUDState.recording(.init()).hidesAfter(assisted: true) == nil)
    }

    /// The panel with a manual clock and recorders in place of the window and VoiceOver.
    @MainActor private final class Rig {
        let clock = TestClock()
        let gone = CountLatch()
        var assisted = true
        var shown = 0
        var said: [String] = []
        var events: [String] = []
        /// What a pressed button does besides being recorded.
        var whenPressed: () -> Void = {}

        private(set) lazy var panel = DictationHUDPanel(
            onCancel: { [unowned self] in pressed("cancel") },
            onOpenSettings: { [unowned self] in pressed("settings") },
            onOpenModels: { [unowned self] in pressed("models") },
            onOpenAccessibility: { [unowned self] in pressed("accessibility") },
            reducesMotion: { false }, usesAssistiveTechnology: { [unowned self] in assisted },
            sleep: clock.sleeper, orderFront: { [unowned self] _ in shown += 1 },
            orderOut: { [unowned self] _ in
                events.append("gone")
                gone.increment()
            },
            postAnnouncement: { [unowned self] text, _ in said.append(text) })

        private func pressed(_ button: String) {
            events.append(button)
            whenPressed()
        }
    }

    @Test func thePanelAsksForTheTechnologyEachTimeAndKeepsThePillThatLong() async {
        let rig = Rig()

        rig.panel.show(.problem(.modelMissing))
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: .seconds(19))
        #expect(rig.clock.sleeperCount == 1)
        #expect(rig.events.isEmpty)
        rig.clock.advance(by: .seconds(1))
        await rig.gone.wait(atLeast: 1, "the pill to go after 20 s")
        #expect(rig.events == ["gone"])

        // Switched off while Lintel runs: the next pill goes after 3 s again.
        rig.assisted = false
        rig.panel.show(.problem(.modelMissing))
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: .seconds(3))
        await rig.gone.wait(atLeast: 2, "the pill to go after 3 s")
        #expect(rig.events == ["gone", "gone"])

        #expect(rig.shown == 2)
        #expect(rig.said == ["No speech model. Download", "No speech model. Download"])
    }

    @Test func aRecordingStartedInThatTimeDropsTheOldTimerAndKeepsItsPill() async {
        let rig = Rig()

        rig.panel.show(.problem(.modelMissing))
        await rig.clock.waitForSleepers(1)
        rig.panel.show(recording())
        #expect(rig.clock.sleeperCount == 0)
        rig.clock.advance(by: .seconds(20))

        #expect(rig.events.isEmpty)
        #expect(rig.shown == 2)
    }

    // MARK: The buttons

    private static let buttons: [(HUDState, String, String)] = [
        (.problem(.modelMissing), HUDPillAction.openModels, "models"),
        (.problem(.microphoneDenied), HUDPillAction.openSettings, "settings"),
        (.copied(.noAccessibility), HUDPillAction.allowAccessibility, "accessibility"),
    ]

    @Test func aPressedButtonRunsItsActionAndThenThePillGoes() async {
        for assisted in [true, false] {
            for (state, id, name) in Self.buttons {
                let rig = Rig()
                rig.assisted = assisted
                rig.panel.show(state)
                await rig.clock.waitForSleepers(1)

                rig.panel.model.perform(id)

                #expect(rig.events == [name, "gone"], "\(name), assisted: \(assisted)")
                #expect(rig.clock.sleeperCount == 0, "\(name), assisted: \(assisted)")
            }
        }
    }

    @Test func aPillShownByTheButtonsActionStays() async {
        for (state, id, name) in Self.buttons {
            let rig = Rig()
            rig.panel.show(state)
            await rig.clock.waitForSleepers(1)
            rig.whenPressed = { [unowned rig] in rig.panel.show(.problem(.noMicrophone)) }

            rig.panel.model.perform(id)

            #expect(rig.events == [name], "\(name)")
            #expect(rig.shown == 2, "\(name)")
            // Its own time: 3 s, it has no button.
            await rig.clock.waitForSleepers(1)
            rig.clock.advance(by: .seconds(3))
            await rig.gone.wait(atLeast: 1, "the new pill to go")
        }
    }

    /// "Cancel" is the controller's: it hides the pill itself.
    @Test func cancelLeavesThePillToTheController() {
        let rig = Rig()
        rig.panel.show(recording())

        rig.panel.model.perform(HUDPillAction.cancel)

        #expect(rig.events == ["cancel"])
    }
}
