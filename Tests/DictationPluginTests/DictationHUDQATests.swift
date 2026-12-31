#if DEBUG
import LintelTestSupport
import Testing

@testable import DictationPlugin

@Suite @MainActor struct DictationHUDQATests {
    @Test func everyStateNameIsUniqueAndResolves() {
        let names = DictationHUDQA.states.map(\.name)
        #expect(Set(names).count == names.count)
        for name in names { #expect(DictationHUDQA.state(named: name) != nil) }
        #expect(DictationHUDQA.state(named: "no-such-state") == nil)
    }

    @Test func theListCoversTheStatesOfTheHUD() {
        let states = DictationHUDQA.states.map(\.state)
        #expect(states.contains(.allowMicrophone))
        #expect(states.contains(.finishing))
        #expect(states.contains(.pasted))
        #expect(states.contains(.pastedUnformatted(all: true)))
        #expect(states.contains(.pastedUnformatted(all: false)))
        for name in [
            "provider-too-slow", "provider-signed-out", "provider-limit", "provider-no-network", "provider-unavailable",
        ] {
            #expect(DictationHUDQA.state(named: name) != nil)
        }
        #expect(states.contains(.problem(.nothingToPaste)))
        #expect(states.contains(.problem(.speechModelBusy)))
        let recordings = states.filter { if case .recording = $0 { true } else { false } }
        #expect(recordings.count == 8)
        // Every state has its words; none is blank. A partial cleanup is the one state that shows nothing (OD-4).
        for state in states where state != .pastedUnformatted(all: false) {
            #expect(!state.accessibilityLabel().isEmpty)
            #expect(state.pill() != nil)
        }
    }

    @Test func thePanelHasTheIdentifierTheShellLooksFor() {
        #expect(DictationHUDQA.panelIdentifier == "lintel.qa.hud")
        #expect(DictationHUDQA.settingName == "qaHUD")
        #expect(DictationHUDQA.hoverSettingName == "qaHUDHover")
    }

    /// `qa dictation play` writes what the HUD showed to `<prefix>.json`: a state without a pill (OD-4) says so
    /// explicitly instead of leaving an empty `hud`.
    @Test func theQAResultSaysNoneForTheStateWithoutAPill() {
        #expect(HUDState.pastedUnformatted(all: false).qaHUDText == "none")
        #expect(HUDState.pasted.qaHUDText == "Pasted")
        #expect(HUDState.recording(.init()).qaHUDText == "Dictation, recording, 0:00. Esc cancels.")
    }

    @Test func theMicrophoneAndEscapeFixturesHaveTheirOwnStates() throws {
        guard case .recording(let unclaimed)? = DictationHUDQA.state(named: "recording-escape-unclaimed") else {
            Issue.record("no recording")
            return
        }
        #expect(!unclaimed.escapeCancels)
        guard case .recording(let unnamed)? = DictationHUDQA.state(named: "recording-microphone-fallback-unnamed")
        else {
            Issue.record("no recording")
            return
        }
        #expect(unnamed.fallback != nil && unnamed.fallback?.usingName == nil)
        let named = try #require(DictationHUDQA.fixture(named: "recording-microphone-fallback"))
        let collapsed = try #require(DictationHUDQA.fixture(named: "recording-microphone-fallback-collapsed"))
        #expect(!named.lineCollapsed && collapsed.lineCollapsed)
        #expect(named.state == collapsed.state)
        #expect(
            DictationHUDQA.states.filter(\.lineCollapsed).map(\.name) == ["recording-microphone-fallback-collapsed"])
    }

    // MARK: The moving fixture (the cost measurement)

    @Test func theMovingFixtureHasFullMotionAndAScriptedLevel() async throws {
        let fixture = try #require(DictationHUDQA.fixture(named: "recording-moving"))
        #expect(DictationHUDQA.states.filter(\.moving).map(\.name) == ["recording-moving"])
        let model = HUDModel()
        DictationHUDQA.configure(model, fixture: fixture, hover: false, reduceMotion: false)
        #expect(model.motion == .system)
        // No fixed time: the running clock redraws the pill each second, as in the product.
        #expect(model.qaElapsed == nil)
        DictationHUDQA.configure(model, fixture: fixture, hover: false, reduceMotion: true)
        #expect(model.motion == .reduced)

        // Every level differs from the one before it (at the wrap too), and the middle third is a silence.
        let script = DictationHUDQA.movingLevels
        #expect(zip(script, script.dropFirst() + script.prefix(1)).allSatisfy { $0 != $1 })
        #expect(script.allSatisfy { (0...1).contains($0) })
        #expect(script[(script.count / 3)..<(2 * script.count / 3)].allSatisfy { $0 <= 0.05 })
        #expect(script.max() == 1)
        #expect(abs(Duration.seconds(1) / DictationHUDQA.movingLevelInterval - 12) < 0.001)

        let clock = TestClock()
        let hud = FakeHUD()
        var asked: [Bool] = []
        let qa = DictationHUDQA(
            sleep: clock.sleeper,
            presenter: {
                asked.append($0)
                return hud
            })
        #expect(qa.show(named: "recording-moving"))
        // One whole loop and two levels of the next one.
        let updates = script.count + 2
        for _ in 1..<updates {
            await clock.waitForSleepers(1)
            clock.advance(by: DictationHUDQA.movingLevelInterval)
        }
        await clock.waitForSleepers(1)
        let levels = hud.states.compactMap { state -> Float? in
            guard case .recording(let recording) = state else { return nil }
            return recording.level
        }
        #expect(levels == (0..<updates).map { script[$0 % script.count] })
        #expect(asked == [false])
        qa.hide()
    }

    @Test func theMovingFixtureStopsWithTheHUD() async {
        let clock = TestClock()
        let hud = FakeHUD()
        var asked: [Bool] = []
        let qa = DictationHUDQA(
            sleep: clock.sleeper,
            presenter: {
                asked.append($0)
                return hud
            })
        #expect(qa.show(named: "recording-moving", reduceMotion: true))
        #expect(asked == [true])
        await clock.waitForSleepers(1)
        // Showing again ends the first loop: one loop plays, never two.
        #expect(qa.show(named: "recording-moving"))
        #expect(hud.hidden == 1)
        await clock.waitForSleepCalls(2)
        await clock.waitForSleepers(1)
        #expect(clock.sleeperCount == 1)

        qa.hide()
        #expect(hud.hidden == 2)
        #expect(clock.sleeperCount == 0)
        let shown = hud.states.count
        clock.advance(by: .seconds(60))
        for _ in 0..<20 { await Task.yield() }
        #expect(hud.states.count == shown)
        #expect(clock.sleeperCount == 0)
    }

    /// The levels go through the panel's own `show`: a fixture that drove the view's model alone would leave the
    /// panel's work on every level (position, `orderFrontRegardless`) out of the measured cost.
    @Test func theMovingFixturePlaysOnTheProductsPanel() {
        #expect(DictationHUDQA.productPanel(reduceMotion: false) is DictationHUDPanel)
    }
}
#endif
