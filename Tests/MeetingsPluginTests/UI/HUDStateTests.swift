import Foundation
import Testing

@testable import MeetingsPlugin

@Suite struct MeetingHUDStateTests {
    private func recording(_ change: (inout MeetingHUDState.Recording) -> Void = { _ in }) -> MeetingHUDState {
        var recording = MeetingHUDState.Recording()
        change(&recording)
        return .recording(recording)
    }

    @Test func aPlainRecordingHasNoSecondLineAndOnlyTheStopButton() {
        let state = recording()
        #expect(state.detail == nil)
        #expect(!state.hasDetailLine)
        #expect(state.actions == [.stop])
        #expect(state.title(for: .stop) == "End recording")
        #expect(state.isRecording && state.showsMeters)
        #expect(state.hidesAfter == nil)
    }

    @Test func noticesFollowTheirPriority() {
        var value = MeetingHUDState.Recording()
        value.showsConsent = true
        #expect(value.notice == .consent)
        value.loadingModel = true
        // The consent reminder keeps its window; the load notice shows once it is over.
        #expect(value.notice == .consent)
        value.showsConsent = false
        #expect(value.notice == .loadingModel)
        value.modelUnavailable = false
        #expect(value.notice == .modelUnavailable(busy: false))
        value.secondsLeft = 300
        #expect(value.notice == .limitCountdown(300))
        value.noSystemAudio = true
        #expect(value.notice == .noSystemAudio)
        value.lost = [.mic]
        #expect(value.notice == .deviceDisconnected)
        value.writeProblem = true
        #expect(value.notice == .writeProblem)
        value.lowDisk = true
        #expect(value.notice == .lowDisk)
    }

    @Test func theMicrophonePromptCanBeCancelled() {
        #expect(MeetingHUDState.allowMicrophone.actions == [.dismiss])
        #expect(MeetingHUDState.allowMicrophone.title(for: .dismiss) == "Cancel")
    }

    @MainActor @Test func eachProblemIsItsOwnScreenForTheHideTimerButTheRecordingIsOne() {
        let a = MeetingHUDPanel.screen(.problem(.modelMissing))
        let b = MeetingHUDPanel.screen(.problem(.couldNotStart))
        #expect(a != b)
        #expect(a == MeetingHUDPanel.screen(.problem(.modelMissing)))
        var moved = MeetingHUDState.Recording()
        moved.elapsedSeconds = 5
        #expect(MeetingHUDPanel.screen(.recording(.init())) == MeetingHUDPanel.screen(.recording(moved)))
    }

    @Test func aTrackThatIsOffNeverRaisesItsOwnNotice() {
        var value = MeetingHUDState.Recording()
        value.recordsMicrophone = false
        value.unavailable = [.mic]
        #expect(value.notice == nil)
        value.recordsSystem = false
        value.noSystemAudio = true
        #expect(value.notice == nil)
    }

    @Test func aSystemTrackThatCouldNotStartPointsToThePermission() {
        var value = MeetingHUDState.Recording()
        value.unavailable = [.system]
        #expect(value.notice == .noSystemAudio)
        #expect(MeetingHUDState.recording(value).actions == [.openSettings, .stop])
    }

    @Test func theTextsAreTheSpecsStates() {
        #expect(MeetingHUDState.problem(.nothingHeard).title == "Nothing heard")
        #expect(MeetingHUDState.processing(.recognisingSpeakers).title == "Processing: recognising speakers…")
        #expect(MeetingHUDState.processing(.transcribing(remaining: 3)).title == "Processing: transcribing (3 left)")
        #expect(MeetingHUDState.problem(.modelMissing).title == "Download a speech model in Settings")
        // A model problem leads to the model's download (`openModels`); the button reads the same.
        #expect(MeetingHUDState.problem(.modelMissing).actions == [.openModels])
        #expect(MeetingHUDState.problem(.modelUnavailable).actions == [.openModels])
        #expect(MeetingHUDState.problem(.libraryUnavailable).actions == [.openSettings])
        #expect(
            MeetingHUDState.problem(.modelMissing).title(for: .openModels)
                == MeetingHUDState.problem(.modelMissing).title(for: .openSettings))
        #expect(recording { $0.secondsLeft = 125 }.detail == "Recording ends in 2:05")
    }

    @Test func clockFormatsMinutesAndHours() {
        #expect(MeetingHUDState.clock(0) == "0:00")
        #expect(MeetingHUDState.clock(65) == "1:05")
        #expect(MeetingHUDState.clock(3_600) == "1:00:00")
        #expect(MeetingHUDState.clock(10_199) == "2:49:59")
        #expect(MeetingHUDState.clock(-4) == "0:00")
    }

    @Test func messagesHideThemselvesAndLiveStatesDoNot() {
        #expect(MeetingHUDState.saved.hidesAfter == .seconds(3))
        #expect(MeetingHUDState.problem(.nothingHeard).hidesAfter != nil)
        #expect(MeetingHUDState.problem(.microphoneDenied(offersSystemOnly: true)).hidesAfter == .seconds(20))
        #expect(MeetingHUDState.finishing.hidesAfter == nil)
        #expect(MeetingHUDState.processing(.closing).hidesAfter == nil)
        #expect(MeetingHUDState.allowMicrophone.hidesAfter == nil)
    }

    // Actions step 2.8 (Stage 1: on today's pill). Nothing shows it yet; the step that runs detection does.
    @Test func theReadyPillSaysHowManyActionsWithOpenAndCloseForEightSeconds() {
        let state = MeetingHUDState.ready(actions: 5)
        // Tests have no string catalog: the plural forms are in `Localizable.xcstrings`.
        #expect(state.title == "Ready · 5 actions")
        #expect(state.detail == nil)
        #expect(state.actions == [.openMeeting, .close])
        #expect(state.actions.map(state.title(for:)) == ["Open", "Close"])
        #expect(state.symbolName == "checkmark.circle.fill")
        #expect(state.pillHeight == 44)
        #expect(state.hidesAfter == .seconds(8))
        #expect(state.announcement == state.title)
    }

    // Changes in actions step 2.8: with actions to detect, "Ready · N actions · Open ✕" for 8 s takes this pill's
    // place. Today there is no button at all, neither "Open" nor ✕.
    @Test func theSavedPillSaysMeetingSavedHasNoButtonAndLastsThreeSeconds() {
        let state = MeetingHUDState.saved
        #expect(state.title == "Meeting saved")
        #expect(state.detail == nil)
        #expect(state.actions.isEmpty)
        #expect(state.symbolName == "checkmark.circle.fill")
        #expect(state.pillHeight == 44)
        #expect(state.hidesAfter == .seconds(3))
    }

    // Actions step 2.8 does not change this pill: pinned so that it stays.
    @Test func theIncompletePillHasNoButtonAndLastsSixSeconds() {
        let state = MeetingHUDState.savedIncomplete
        #expect(state.title == "Meeting saved – not complete")
        #expect(state.detail == nil)
        #expect(state.actions.isEmpty)
        #expect(state.symbolName == "exclamationmark.circle")
        #expect(state.hidesAfter == .seconds(6))
    }

    // Changes in actions step 2.8: the closing ring with hover lines, "Writing notes" and "Finding actions" among
    // them, takes the place of these text lines.
    @Test func thePillAfterEndSaysItsStepInTheTitleWithNoButtonAndNoTimer() {
        let states: [(MeetingHUDState, String)] = [
            (.finishing, "Finishing…"),
            (.processing(.transcribing(remaining: 1)), "Processing: transcribing (1 left)"),
            (.processing(.recognisingSpeakers), "Processing: recognising speakers…"),
            (.processing(.closing), "Processing…"),
        ]
        for (state, title) in states {
            #expect(state.title == title)
            #expect(state.symbolName == "ellipsis")
            #expect(state.actions.isEmpty)
            #expect(state.hidesAfter == nil)
        }
    }

    @Test func theAccessibilityLabelCarriesStateTimeAndNotice() {
        let state = recording {
            $0.elapsedSeconds = 125
            $0.lowDisk = true
        }
        let label = state.accessibilityLabel
        #expect(label.hasPrefix("Recording a meeting. 2:05."))
        #expect(label.contains("Low disk space"))
        #expect(MeetingHUDState.saved.accessibilityLabel == "Meeting saved")
    }

    @Test func announcementsAreMadeOncePerHUDSession() {
        var gate = MeetingAnnouncementGate()
        let start = recording()
        #expect(gate.announce(start) == "Meeting recording started")
        // The pill refreshes every second and on every level; VoiceOver stays quiet.
        #expect(gate.announce(recording { $0.elapsedSeconds = 1 }) == nil)
        #expect(gate.announce(recording { $0.micLevel = 0.9 }) == nil)
        #expect(gate.announce(recording { $0.secondsLeft = 60 }) == nil)
        #expect(gate.announce(recording { $0.lowDisk = true }) != nil)
        #expect(gate.announce(recording { $0.lowDisk = true }) == nil)
        #expect(gate.announce(.finishing) == "Meeting recording stopped")
        #expect(gate.announce(.processing(.closing)) == nil)
        #expect(gate.announce(.saved) == "Meeting saved")
        gate.reset()
        #expect(gate.announce(start) == "Meeting recording started")
    }

    @Test func theConsentAndLoadingNoticesAreNotAnnouncedAsProblems() {
        #expect(recording { $0.showsConsent = true }.announcement == "Meeting recording started")
        #expect(recording { $0.loadingModel = true }.announcement == "Meeting recording started")
    }

    @Test func aMicrophoneThatDidNotStartSaysSoOffersTryAgainAndShowsProgress() {
        var value = MeetingHUDState.Recording()
        value.unavailable = [.mic]
        #expect(value.notice == .microphoneNotRecorded)
        #expect(MeetingHUDState.recording(value).actions == [.retryMicrophone, .stop])
        #expect(MeetingHUDState.recording(value).detail == "Your microphone is not being recorded")
        value.retryingMicrophone = true
        #expect(value.notice == .retryingMicrophone)
        #expect(MeetingHUDState.recording(value).actions == [.stop])
        value.retryingMicrophone = false
        // A lost microphone gets the same button.
        value.unavailable = []
        value.lost = [.mic]
        #expect(MeetingHUDState.recording(value).actions == [.retryMicrophone, .stop])
        // A system-audio-only recording has no microphone to warn about.
        value.lost = []
        value.unavailable = [.mic]
        value.recordsMicrophone = false
        #expect(value.notice == nil)
        #expect(MeetingHUDState.recording(MeetingHUDState.Recording()).title(for: .retryMicrophone) == "Try again")
    }

    @Test func theSilentMicrophoneNoticeNeedsAMicrophoneTrackAndYieldsToALostDevice() {
        var value = MeetingHUDState.Recording()
        value.noMicrophoneAudio = true
        #expect(value.notice == .noMicrophoneAudio)
        value.noSystemAudio = true
        #expect(value.notice == .noMicrophoneAudio)
        value.lost = [.mic]
        #expect(value.notice == .deviceDisconnected)
        value.lost = []
        value.recordsMicrophone = false
        #expect(value.notice == .noSystemAudio)
    }

    @Test func anUnavailableStoredMicrophoneHasFourTextsAndNeverShowsAUID() {
        let texts: [(String?, String?, String)] = [
            ("USB MICROPHONE", "Built-in", "“USB MICROPHONE” unavailable – using “Built-in”"),
            ("USB MICROPHONE", nil, "“USB MICROPHONE” unavailable – using the system input"),
            (nil, "Built-in", "Chosen microphone unavailable – using “Built-in”"),
            (nil, nil, "Chosen microphone unavailable – using the system input"),
        ]
        for (requested, using, expected) in texts {
            let state = recording {
                $0.microphoneFallback = .init(requested: requested, using: using)
            }
            #expect(state.detail == expected)
            #expect(state.actions == [.stop])
            #expect(state.accessibilityLabel.contains(expected))
            // One line, like every other notice: the pill keeps its two-line height.
            #expect(state.pillHeight == 68)
        }
    }

    @Test func theFallbackNoticeYieldsToRealProblemsAndTheConsentReminder() {
        var value = MeetingHUDState.Recording()
        value.microphoneFallback = .init(requested: "USB MICROPHONE", using: nil)
        #expect(value.notice == .microphoneFallback(.init(requested: "USB MICROPHONE", using: nil)))
        value.showsConsent = true
        #expect(value.notice == .consent)
        value.showsConsent = false
        value.lost = [.mic]
        #expect(value.notice == .deviceDisconnected)
        value.lost = []
        value.unavailable = [.mic]
        #expect(value.notice == .microphoneNotRecorded)
        // A system-audio-only recording has no microphone to talk about.
        value.unavailable = []
        value.recordsMicrophone = false
        #expect(value.notice == nil)
    }
}

/// The pill from "End recording" on, on the controller's injected clock. Its events come in the order
/// `MeetingSession.finish()` sends them.
@MainActor
@Suite struct MeetingPillAfterEndTests {
    // Changes in actions step 2.8: the ring stays through the notes and the detection, and "Ready" follows them.
    // Today "saved" is the last pill and it is shown before the notes are asked for.
    @Test func afterEndThePillGoesThroughProcessingToSavedBeforeTheNotesAreAskedFor() async throws {
        let rig = try ControllerRig()
        let release = Latch()
        rig.behaviour.finishLatch = release
        defer { release.open() }
        let pillWhenNotesWereAskedFor = Shared<[MeetingHUDState?]>([])
        rig.library.onMeetingReady = { _ in
            let shown = rig.hud.last
            pillWhenNotesWereAskedFor.update { $0.append(shown) }
        }
        await rig.startRecording()
        await rig.drainEvents()
        let shownWhileRecording = rig.hud.states.count

        rig.controller.stop()
        let session = try #require(rig.session)
        session.send(.stateChanged(.finishing))
        session.send(.stateChanged(.processing))
        session.send(.replaying(remaining: 2))
        session.send(.replaying(remaining: 1))
        session.send(.finished(MeetingSessionOutcome(result: .ready, meetingID: 7)))
        await eventually("saved and idle") { rig.hud.last == .saved && rig.controller.phase == .idle }

        #expect(
            Array(rig.hud.states.dropFirst(shownWhileRecording)) == [
                // The controller on the press, then the session's own state.
                .finishing, .finishing,
                .processing(.recognisingSpeakers),
                .processing(.transcribing(remaining: 2)),
                .processing(.transcribing(remaining: 1)),
                .saved,
            ])
        #expect(pillWhenNotesWereAskedFor.get() == [.saved])
        // The controller does not take the pill away: the 3 s are the panel's (`hidesAfter`).
        #expect(rig.hud.hides == 0)
    }
}
