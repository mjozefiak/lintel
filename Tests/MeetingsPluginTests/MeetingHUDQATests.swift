#if DEBUG
import LintelTestSupport
import LintelUI
import Testing

@testable import MeetingsPlugin

@Suite @MainActor struct MeetingHUDQATests {
    @Test func everyStateNameIsUniqueAndResolves() {
        let names = MeetingHUDQA.states.map(\.name)
        #expect(Set(names).count == names.count)
        for name in names { #expect(MeetingHUDQA.state(named: name) != nil) }
        #expect(MeetingHUDQA.state(named: "no-such-state") == nil)
    }

    @Test func theListCoversEveryScreenAndEveryNotice() {
        let states = MeetingHUDQA.states.map(\.state)
        let screens = Set(states.map(MeetingHUDPanel.screen))
        #expect(screens.contains("allowMicrophone") && screens.contains("recording"))
        #expect(screens.contains("finishing") && screens.contains("processing"))
        #expect(screens.contains("saved") && screens.contains("savedIncomplete") && screens.contains("ready"))
        let problems = states.compactMap { state -> MeetingHUDState.Problem? in
            if case .problem(let problem) = state { problem } else { nil }
        }
        #expect(problems.count == 13)
        var notices: [MeetingHUDState.Notice] = []
        for case .recording(let recording) in states { if let notice = recording.notice { notices.append(notice) } }
        #expect(notices.count == 14)
        for state in states { #expect(!state.title.isEmpty) }
    }

    /// The cost measurement's fixture: a running time and a level of each track about 12 times a second, through
    /// `show`, until it is hidden.
    @Test func theMovingFixturePlaysAScriptedRecordingUntilItIsHidden() async throws {
        let script = MeetingHUDQA.movingLevels
        // Every level differs from the one before it (at the wrap too), and the middle third is a silence.
        #expect(zip(script, script.dropFirst() + script.prefix(1)).allSatisfy { $0 != $1 })
        #expect(script[(script.count / 3)..<(2 * script.count / 3)].allSatisfy { $0 <= 0.05 })
        #expect(abs(Duration.seconds(1) / MeetingHUDQA.movingLevelInterval - 12) < 0.001)

        let clock = LintelTestSupport.TestClock()
        let hud = RecordingHUD()
        let qa = MeetingHUDQA(sleep: clock.sleeper, presenter: { hud }, stage: HumStage())
        #expect(qa.show(named: "recording-moving"))
        let updates = 25
        for _ in 1..<updates {
            await clock.waitForSleepers(1)
            clock.advance(by: MeetingHUDQA.movingLevelInterval)
        }
        await clock.waitForSleepers(1)
        let recordings = hud.states.compactMap { state -> MeetingHUDState.Recording? in
            if case .recording(let recording) = state { recording } else { nil }
        }
        #expect(recordings.count == updates)
        #expect(recordings.map(\.micLevel) == (0..<updates).map { script[$0 % script.count] })
        #expect(zip(recordings, recordings.dropFirst()).allSatisfy { $0.systemLevel != $1.systemLevel })
        #expect(recordings.first?.elapsedSeconds == 754)
        #expect(recordings.last?.elapsedSeconds == 756)
        qa.hide()
        #expect(!hud.isShowing)
        #expect(clock.sleeperCount == 0)
    }

    @Test func theSuggestionPillCanBeDrawnWithAFixtureAppName() {
        #expect(
            MeetingHUDQA.suggestion(named: "suggestion-meeting")
                == .meeting(bundleID: "com.google.Chrome", appName: "Google Chrome"))
        #expect(MeetingHUDQA.suggestion(named: "suggestion-end-recording") == .endRecording(appName: "Google Chrome"))
        #expect(MeetingHUDQA.suggestion(named: "recording") == nil)
        // A name belongs to one list only.
        for name in MeetingHUDQA.suggestions.map(\.name) { #expect(MeetingHUDQA.state(named: name) == nil) }
    }

    @Test func thePanelHasTheIdentifierTheShellLooksFor() {
        #expect(MeetingHUDQA.panelIdentifier == "lintel.qa.hud")
        #expect(MeetingHUDQA.settingName == "qaHUD")
    }

    @Test func theQAProviderBinaryIsReadFromTheSettingOnly() throws {
        let harness = try MeetingsHarness(settings: [
            "plugins.meetings.qaProviderBinary": .string("/opt/lintel-qa/bin/claude")
        ])
        #expect(harness.meetingsSettings.qaProviderBinary?.path == "/opt/lintel-qa/bin/claude")
        let none = try MeetingsHarness()
        #expect(none.meetingsSettings.qaProviderBinary == nil)
    }
}
#endif
