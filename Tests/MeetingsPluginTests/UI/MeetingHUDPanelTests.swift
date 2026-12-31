import AppKit
import LintelTestSupport
import SwiftUI
import Testing

@testable import LintelUI
@testable import MeetingsPlugin

/// What the meeting pill does besides its window, on a manual clock. No test builds the panel (`NoRealSystemTests`).
@MainActor
@Suite struct MeetingHUDPanelTests {
    @MainActor private final class Rig {
        let clock = LintelTestSupport.TestClock()
        let stage = HumStage()
        var assisted = false
        private(set) var pressed: [MeetingHUDState.Action] = []
        private(set) var said: [String] = []
        private(set) var expired = 0
        private(set) lazy var model: MeetingHUDModel = {
            let model = MeetingHUDModel(
                stage: stage, usesAssistiveTechnology: { [unowned self] in self.assisted }, sleep: clock.sleeper)
            model.onAction = { [unowned self] in self.pressed.append($0) }
            model.onExpired = { [unowned self] in
                self.expired += 1
                ChangeSignal.shared.fire()
            }
            return model
        }()

        func show(_ state: MeetingHUDState) {
            if let announcement = model.show(state).announcement { said.append(announcement) }
        }
    }

    private func recording(_ change: (inout MeetingHUDState.Recording) -> Void = { _ in }) -> MeetingHUDState {
        var recording = MeetingHUDState.Recording()
        change(&recording)
        return .recording(recording)
    }

    @Test func thePanelNeverTakesTheKeyboard() throws {
        let window = MeetingHUDPanel.makeWindow()
        #expect(!window.isVisible)
        #expect(window.styleMask.contains(.nonactivatingPanel))
        #expect(window.becomesKeyOnlyIfNeeded)
        #expect(!window.canBecomeKey)
        #expect(!window.canBecomeMain)
        #expect(window.frame.size == PillMetrics.panelSize)
    }

    @Test func thePillKeepsItsScreenUntilThatScreenGoesAway() {
        typealias Screen = MeetingHUDPanel.Screen
        func screen(_ id: UInt32, x: CGFloat, height: CGFloat = 776) -> Screen {
            Screen(id: id, visibleFrame: CGRect(x: x, y: 0, width: 1000, height: height))
        }
        let laptop = screen(1, x: 0)
        let monitor = screen(2, x: 1000)
        func standing(on kept: Screen?, _ connected: [Screen], mouse: Screen?) -> Screen? {
            MeetingHUDPanel.standing(on: kept, connected: connected, withMouse: { mouse })
        }
        // It appears on the screen with the mouse and stays there when the mouse leaves.
        #expect(standing(on: nil, [laptop, monitor], mouse: monitor) == monitor)
        #expect(standing(on: monitor, [laptop, monitor], mouse: laptop) == monitor)
        // The same screen as it is now: a Dock, a resolution or a place that changed.
        let changed = screen(2, x: -1000, height: 700)
        #expect(standing(on: monitor, [laptop, changed], mouse: laptop) == changed)
        // Gone: to the screen with the mouse, and it stays there when the screen comes back.
        #expect(standing(on: monitor, [laptop], mouse: laptop) == laptop)
        #expect(standing(on: laptop, [laptop, monitor], mouse: monitor) == laptop)
        // No screen at all: no place, and the next showing chooses.
        #expect(standing(on: monitor, [], mouse: nil) == nil)
    }

    @Test func thereIsOneHumAndTheNewestPillKeepsIt() {
        let rig = Rig()
        let dictation = NSObject()
        rig.show(recording())
        #expect(!rig.stage.windowsMayDrawHum)
        #expect(rig.stage.allowsHum(ObjectIdentifier(rig.model)))
        rig.stage.pillAppeared(dictation)
        // The levels show the pill again about 12 times a second; the order must not change.
        for index in 0..<12 { rig.show(recording { $0.micLevel = Float(index) / 12 }) }
        #expect(rig.stage.allowsHum(ObjectIdentifier(dictation)))
        #expect(!rig.stage.allowsHum(ObjectIdentifier(rig.model)))
        rig.model.hide()
        rig.stage.pillLeft(dictation)
        #expect(rig.stage.windowsMayDrawHum)
    }

    @Test(arguments: [(false, 3), (true, 20)])
    func aFinalStateGoesByItself(assisted: Bool, seconds: Int) async {
        let rig = Rig()
        rig.assisted = assisted
        rig.show(.saved)
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: .seconds(seconds - 1))
        #expect(rig.clock.sleeperCount == 1)
        #expect(rig.expired == 0)
        rig.clock.advance(by: .seconds(1))
        await eventually("the pill goes") { rig.expired == 1 }
        #expect(rig.stage.windowsMayDrawHum)
    }

    @Test func aRecordingDoesNotGoByItself() {
        let rig = Rig()
        rig.show(recording())
        #expect(rig.clock.sleepCalls == 0)
        #expect(rig.clock.sleeperCount == 0)
    }

    @Test func theCommandDoesWhatTheCrossDoesAndNothingWithoutAMessage() {
        let rig = Rig()
        rig.model.dismissMessage()
        for state: MeetingHUDState in [
            recording(), .allowMicrophone, .finishing, .saved, .problem(.failed),
            .problem(.microphoneDenied(offersSystemOnly: false)),
        ] {
            rig.show(state)
            rig.model.dismissMessage()
        }
        #expect(rig.pressed.isEmpty)
        rig.show(.problem(.microphoneDenied(offersSystemOnly: true)))
        rig.model.dismissMessage()
        #expect(rig.pressed == [.dismiss])
        rig.show(.ready(actions: 2))
        rig.model.dismissMessage()
        #expect(rig.pressed == [.dismiss, .close])
        rig.model.hide()
        rig.model.dismissMessage()
        #expect(rig.pressed == [.dismiss, .close])
    }

    /// The ✕ of the denied microphone shows on hover only; VoiceOver and Switch Control press it without.
    @Test func theHiddenCrossIsPressedWithoutHover() {
        let rig = Rig()
        rig.show(.problem(.microphoneDenied(offersSystemOnly: true)))
        let pill = rig.model.pill
        #expect(pill.close?.visibility == .onHover)
        #expect(!rig.model.hover.isExpanded)
        #expect(pill.accessibilityActions.map(\.id) == ["recordSystemAudioOnly", "openMicrophoneSettings", "dismiss"])
        for action in pill.accessibilityActions { rig.model.perform(action.id) }
        #expect(rig.pressed == [.recordSystemAudioOnly, .openMicrophoneSettings, .dismiss])
        // What the state does not offer is never pressed.
        rig.model.perform("stop")
        rig.model.perform("no such button")
        #expect(rig.pressed.count == 3)
    }

    @Test func theCountdownIsSaidOnce() {
        let rig = Rig()
        rig.show(recording())
        rig.show(recording { $0.secondsLeft = 120 })
        rig.show(recording { $0.secondsLeft = 119 })
        rig.show(recording { $0.secondsLeft = 118 })
        #expect(rig.said == ["Meeting recording started", "Ends in 2:00"])
    }

    @Test(arguments: [false, true])
    func aLineStandsForItsTimeAndThenTheDotIsLeft(fallback: Bool) async {
        let clock = LintelTestSupport.TestClock()
        let model = MeetingHUDModel(sleep: clock.sleeper)
        let state = recording {
            if fallback {
                $0.microphoneFallback = .init(requested: "USB", using: "MacBook Pro Microphone")
            } else {
                $0.noSystemAudio = true
            }
        }
        let seconds = fallback ? 4 : 10
        model.apply(state)
        #expect(model.pill.text == (fallback ? "Using MacBook Pro Microphone" : "Can't hear the others"))
        #expect(model.pill.live.isEmpty)
        #expect(model.pill.stop != nil)
        await clock.waitForSleepers(1)
        // Another level of the same notice starts no new time.
        model.apply(state)
        clock.advance(by: .seconds(seconds - 1))
        #expect(model.pill.text != nil)
        clock.advance(by: .seconds(1))
        await waitForObserved("the line goes") { model.pill.text == nil }
        #expect(model.pill.badge)
        #expect(model.pill.stop != nil)
        #expect(model.pill.live.count == 2)
        // The button of the line stays for VoiceOver and for the hovered pill.
        #expect(model.pill.hoverActions.map(\.id) == (fallback ? ["stop"] : ["openSettings", "stop"]))
        model.hover.settle(expanded: true)
        #expect(model.pill.text != nil)
    }

    @Test func theReminderStandsInPlaceOfTheTimeAndAProblemGoesFirst() {
        let model = MeetingHUDModel(sleep: LintelTestSupport.TestClock().sleeper)
        model.apply(recording { $0.showsConsent = true })
        #expect(model.pill.live.first == .words("Tell people you are recording"))
        #expect(model.pill.live.count == 2)
        #expect(model.pill.text == nil)
        #expect(model.pill.stop != nil)
        model.apply(
            recording {
                $0.showsConsent = true
                $0.lost = [.mic]
            })
        #expect(model.pill.text == "Microphone disconnected")
        #expect(model.pill.live.isEmpty)
    }
}
