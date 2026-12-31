import Foundation
import LintelUI
import Testing

@testable import MeetingsPlugin

@Suite struct MeetingHUDStateTests {
    private static func recording(_ change: (inout MeetingHUDState.Recording) -> Void = { _ in }) -> MeetingHUDState {
        var recording = MeetingHUDState.Recording()
        change(&recording)
        return .recording(recording)
    }

    private func recording(_ change: (inout MeetingHUDState.Recording) -> Void = { _ in }) -> MeetingHUDState {
        Self.recording(change)
    }

    /// One state of the pill, with its buttons and the words VoiceOver reads for it: what they were before the new
    /// pill (LIN-145) and what they are now. `swift test` shows the English keys.
    struct Row: CustomTestStringConvertible, Sendable {
        var state: MeetingHUDState
        var oldActions: [MeetingHUDState.Action]
        var oldLabel: String
        var actions: [MeetingHUDState.Action]
        var label: String

        var testDescription: String { label }

        /// A recording: every label starts with the state and the time.
        init(
            _ change: (inout MeetingHUDState.Recording) -> Void, old: (String?, [MeetingHUDState.Action]),
            new: (String?, [MeetingHUDState.Action]), title: String = "Recording a meeting"
        ) {
            state = MeetingHUDStateTests.recording(change)
            oldActions = old.1
            oldLabel = ["Recording a meeting", "0:00", old.0].compactMap { $0 }.joined(separator: ". ")
            actions = new.1
            label = [title, "0:00", new.0].compactMap { $0 }.joined(separator: ". ")
        }

        init(
            _ state: MeetingHUDState, old: (String, [MeetingHUDState.Action]),
            new: (String, [MeetingHUDState.Action])
        ) {
            self.state = state
            oldLabel = old.0
            oldActions = old.1
            label = new.0
            actions = new.1
        }
    }

    static let rows: [Row] = [
        Row({ _ in }, old: (nil, [.stop]), new: (nil, [.stop])),
        Row(
            { $0.recordsSystem = false }, old: (nil, [.stop]), new: (nil, [.stop]),
            title: "Recording a meeting, your microphone only"),
        Row(
            { $0.lowDisk = true }, old: ("Low disk space – the recording will end soon", [.stop]),
            new: ("Low disk, ends soon", [.stop])),
        Row(
            { $0.writeProblem = true }, old: ("Some text could not be saved – you can finish it later", [.stop]),
            new: ("Saving problem, fix it later", [.stop])),
        Row(
            { $0.detectionFailed = true }, old: ("Still recording, finish the text later", [.stop]),
            new: ("Still recording, finish the text later", [.stop])),
        Row(
            { $0.lost = [.mic] }, old: ("Microphone disconnected", [.retryMicrophone, .stop]),
            new: ("Microphone disconnected", [.retryMicrophone, .stop])),
        Row(
            { $0.unavailable = [.mic] }, old: ("Your microphone is not being recorded", [.retryMicrophone, .stop]),
            new: ("Your mic isn't recording", [.retryMicrophone, .stop])),
        Row(
            {
                $0.unavailable = [.mic]
                $0.retryingMicrophone = true
            }, old: ("Trying the microphone again…", [.stop]), new: ("Reconnecting the mic…", [.stop])),
        Row(
            { $0.lost = [.system] }, old: ("System audio stopped", [.stop]),
            new: ("Others' audio stopped", [.openSettings, .stop])),
        Row(
            { $0.noSystemAudio = true },
            old: ("Check the system audio recording permission", [.openSettings, .stop]),
            new: ("Can't hear the others", [.openSettings, .stop])),
        Row(
            { $0.noMicrophoneAudio = true },
            old: ("No microphone audio – check the microphone permission and input", [.openMicrophoneSettings, .stop]),
            new: ("Can't hear your microphone", [.openMicrophoneSettings, .stop])),
        Row(
            { $0.microphoneFallback = .init(requested: "USB", using: "Built-in") },
            old: ("“USB” unavailable – using “Built-in”", [.stop]),
            new: ("“USB” unavailable – using “Built-in”", [.stop])),
        Row({ $0.secondsLeft = 120 }, old: ("Recording ends in 2:00", [.stop]), new: ("Ends in 2:00", [.stop])),
        Row(
            { $0.modelUnavailable = false },
            old: ("Speech model unavailable – the text comes after the meeting", [.stop]),
            new: ("Text comes after the meeting", [.stop])),
        Row(
            { $0.modelUnavailable = true },
            old: ("Another speech model is in use – the text comes after the meeting", [.stop]),
            new: ("Text comes after the meeting", [.stop])),
        Row(
            { $0.loadingModel = true }, old: ("Loading the speech model – recording continues", [.stop]),
            new: ("Text comes after the meeting", [.stop])),
        Row(
            { $0.showsConsent = true }, old: ("Tell the participants you are recording", [.stop]),
            new: ("Tell people you are recording", [.stop])),
        // The system's prompt decides: "Cancel" is gone (spec "Meeting recording").
        Row(
            .allowMicrophone, old: ("Allow the microphone", [.dismiss]),
            new: ("Allow the microphone in the dialog", [])),
        Row(.finishing, old: ("Finishing…", []), new: ("Saving the meeting", [])),
        Row(
            .processing(.transcribing(remaining: 3)), old: ("Processing: transcribing (3 left)", []),
            new: ("Transcribing, 3 left", [])),
        Row(
            .processing(.recognisingSpeakers), old: ("Processing: recognising speakers…", []),
            new: ("Recognising speakers", [])),
        Row(.processing(.closing), old: ("Processing…", []), new: ("Saving the meeting", [])),
        Row(.saved, old: ("Meeting saved", []), new: ("Saved", [.openMeeting])),
        Row(
            .savedIncomplete, old: ("Meeting saved – not complete", []),
            new: ("Saved, incomplete", [.openMeeting])),
        Row(
            .ready(actions: 5), old: ("Ready · 5 actions", [.openMeeting, .close]),
            new: ("Ready · 5 actions", [.openMeeting, .close])),
        Row(
            .problem(.modelMissing), old: ("Download a speech model in Settings", [.openModels]),
            new: ("No speech model", [.openModels])),
        Row(
            .problem(.modelUnavailable), old: ("Speech model unavailable", [.openModels]),
            new: ("Speech model isn't working", [.openModels])),
        Row(
            .problem(.libraryUnavailable), old: ("The meetings library is unavailable", [.openSettings]),
            new: ("Meetings can't be saved now", [.openSettings])),
        Row(
            .problem(.microphoneDenied(offersSystemOnly: false)),
            old: ("Microphone not allowed", [.openMicrophoneSettings]),
            new: ("No microphone access", [.openMicrophoneSettings])),
        Row(
            .problem(.microphoneDenied(offersSystemOnly: true)),
            old: (
                "Microphone not allowed. Record the system audio only?",
                [.openMicrophoneSettings, .recordSystemAudioOnly, .dismiss]
            ),
            new: (
                "No microphone access. Record others only",
                [.openMicrophoneSettings, .recordSystemAudioOnly, .dismiss]
            )),
        Row(
            .problem(.noAudioInput), old: ("No audio source could be started", []),
            new: ("No audio could be recorded", [])),
        Row(
            .problem(.lowDiskAtStart), old: ("Not enough free disk space to record", []),
            new: ("Not enough disk space", [])),
        Row(
            .problem(.stillProcessing), old: ("The previous meeting is still being processed", []),
            new: ("Previous meeting still saving", [])),
        Row(
            .problem(.modelBeingRemoved), old: ("A speech model is being removed – try again in a moment", []),
            new: ("Model is being removed, try soon", [])),
        Row(
            .problem(.noteRecording), old: ("A note is being recorded", []),
            new: ("A note is being recorded", [])),
        Row(.problem(.nothingHeard), old: ("Nothing heard", []), new: ("Nothing heard", [])),
        Row(.problem(.couldNotStart), old: ("The recording could not start", []), new: ("Recording didn't start", [])),
        Row(
            .problem(.failed), old: ("The meeting could not be saved", []),
            new: ("The meeting couldn't be saved", [])),
    ]

    /// Every state says its words and offers its buttons, drawn or hidden: the pill is one accessibility element, so
    /// each button is also an action of it, with the line of a problem on screen and after it has gone.
    @Test(arguments: rows)
    func everyStateKeepsItsWordsAndItsButtons(row: Row) {
        #expect(row.state.actions == row.actions)
        for lineVisible in [true, false] {
            let pill = row.state.pill(lineVisible: lineVisible)
            #expect(pill.accessibilityLabel == row.label)
            #expect(Set(pill.accessibilityActions.map(\.id)) == Set(row.actions.map(\.rawValue)))
        }
        // Nothing that could be pressed before is gone, but for "Cancel" at the system's own prompt.
        let gone = Set(row.oldActions.map(\.rawValue)).subtracting(row.actions.map(\.rawValue))
        #expect(gone == (row.state == .allowMicrophone ? ["dismiss"] : []), "\(row.oldLabel) → \(row.label)")
    }

    /// Ending a recording never depends on the pointer: the stop button is drawn in every recording state.
    @Test(arguments: rows.filter(\.state.isRecording))
    func theStopButtonIsAlwaysThere(row: Row) {
        for lineVisible in [true, false] {
            let pill = row.state.pill(lineVisible: lineVisible)
            #expect(pill.stop?.id == MeetingHUDState.Action.stop.rawValue)
            #expect(pill.stop?.accessibilityName == "End recording")
        }
    }

    @Test func aPlainRecordingIsTheTimeOneWaveAndStop() {
        let pill = recording {
            $0.elapsedSeconds = 754
            $0.micLevel = 0.2
            $0.systemLevel = 0.7
        }.pill()
        #expect(pill.glyph == .live(dot: true))
        #expect(!pill.badge)
        #expect(pill.live == [.clock("12:34", amber: false), .wave(level: Double(Float(0.7)))])
        #expect(pill.text == nil && pill.action == nil && pill.close == nil)
        #expect(pill.hoverLevels.map(\.name) == ["You", "Others"])
        #expect(pill.hoverActions.map(\.title) == ["End"])
    }

    @Test func aTrackThatIsOffHasNeitherAWaveNorAMeter() {
        let microphoneOnly = recording {
            $0.recordsSystem = false
            $0.micLevel = 0.25
            $0.systemLevel = 0.75
        }.pill()
        #expect(microphoneOnly.live.last == .wave(level: 0.25))
        #expect(microphoneOnly.hoverLevels.map(\.name) == ["You"])
        let othersOnly = recording {
            $0.recordsMicrophone = false
            $0.micLevel = 0.75
            $0.systemLevel = 0.25
        }.pill()
        #expect(othersOnly.live.last == .wave(level: 0.25))
        #expect(othersOnly.hoverLevels.map(\.name) == ["Others"])
    }

    @Test func aProblemLineTakesThePlaceOfTheTimeAndTheMeters() {
        let pill = recording {
            $0.elapsedSeconds = 754
            $0.noSystemAudio = true
        }.pill()
        #expect(pill.text == "Can't hear the others")
        #expect(pill.lineGlyph == .attention)
        #expect(pill.live.isEmpty && pill.hoverLevels.isEmpty && !pill.badge)
        #expect(pill.action?.title == "Fix")
        #expect(pill.hoverActions.map(\.title) == ["End"])
    }

    @Test func theReminderStandsInPlaceOfTheTimeAndTheWaveStays() {
        let pill = recording {
            $0.showsConsent = true
            $0.micLevel = 0.5
        }.pill()
        #expect(pill.live == [.words("Tell people you are recording"), .wave(level: 0.5)])
        #expect(pill.text == nil && pill.lineGlyph == nil && !pill.badge)
        #expect(pill.hoverLevels.count == 2)
    }

    @Test func theCountdownIsAnAmberClock() {
        let pill = recording { $0.secondsLeft = 125 }.pill()
        #expect(pill.live.first == .clock("Ends in 2:05", amber: true))
        #expect(pill.text == nil && !pill.badge)
    }

    @Test func theDeniedMicrophoneHasTheShortButtonWithItsFullNameAndTheCrossOnHover() {
        let pill = MeetingHUDState.problem(.microphoneDenied(offersSystemOnly: true)).pill()
        #expect(pill.text == "No microphone access")
        #expect(pill.action?.title == "Only the others")
        #expect(pill.action?.style == .primary)
        #expect(pill.action?.accessibilityName == "Record others only")
        #expect(pill.action?.tooltip == "Record others only")
        #expect(pill.hoverActions.map(\.title) == ["Allow"])
        #expect(pill.close?.visibility == .onHover)
    }

    @Test func afterEndTheLineIsShortAndHoverSaysTheWholeOfIt() {
        let states: [(MeetingHUDState, String, String)] = [
            (.finishing, "Saving", "Saving the meeting"),
            (.processing(.closing), "Saving", "Saving the meeting"),
            (.processing(.transcribing(remaining: 1)), "Transcribing", "Transcribing, 1 left"),
            (.processing(.recognisingSpeakers), "Transcribing", "Recognising speakers"),
        ]
        for (state, short, long) in states {
            let pill = state.pill()
            #expect(pill.text == short)
            #expect(pill.hoverText == long)
            #expect(pill.glyph == .working(dot: true))
            #expect(state.hidesAfter == nil)
        }
    }

    @Test func thePillsOfAFinishedMeeting() {
        #expect(MeetingHUDState.saved.pill().glyph == .done)
        #expect(MeetingHUDState.saved.pill().action?.title == "Open")
        #expect(MeetingHUDState.savedIncomplete.pill().glyph == .attention)
        #expect(MeetingHUDState.savedIncomplete.pill().action?.title == "Open")
        let ready = MeetingHUDState.ready(actions: 5).pill()
        #expect(ready.glyph == .done)
        #expect(ready.action?.title == "Open")
        #expect(ready.close?.visibility == .always)
        #expect(MeetingHUDState.saved.hidesAfter == .seconds(3))
        #expect(MeetingHUDState.savedIncomplete.hidesAfter == .seconds(6))
        #expect(MeetingHUDState.ready(actions: 5).hidesAfter == .seconds(8))
    }

    @Test func noticesFollowTheirPriority() {
        var value = MeetingHUDState.Recording()
        value.loadingModel = true
        #expect(value.notice == .loadingModel)
        value.modelUnavailable = false
        #expect(value.notice == .modelUnavailable(busy: false))
        // The consent reminder keeps its window: what the speech model does is no problem and must not hide it.
        value.showsConsent = true
        #expect(value.notice == .consent)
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

    @Test func clockFormatsMinutesAndHours() {
        #expect(MeetingHUDState.clock(0) == "0:00")
        #expect(MeetingHUDState.clock(65) == "1:05")
        #expect(MeetingHUDState.clock(3_600) == "1:00:00")
        #expect(MeetingHUDState.clock(10_199) == "2:49:59")
        #expect(MeetingHUDState.clock(-4) == "0:00")
    }

    @Test func messagesHideThemselvesAndLiveStatesDoNot() {
        #expect(MeetingHUDState.problem(.nothingHeard).hidesAfter == .seconds(5))
        #expect(MeetingHUDState.problem(.noteRecording).hidesAfter == .seconds(5))
        #expect(MeetingHUDState.problem(.microphoneDenied(offersSystemOnly: true)).hidesAfter == .seconds(20))
        #expect(MeetingHUDState.finishing.hidesAfter == nil)
        #expect(MeetingHUDState.processing(.closing).hidesAfter == nil)
        #expect(MeetingHUDState.allowMicrophone.hidesAfter == nil)
    }

    @Test func withVoiceOverOrSwitchControlAPillWithAButtonStaysTwentySeconds() {
        let buttons: [MeetingHUDState] = [
            .ready(actions: 2), .saved, .savedIncomplete, .problem(.modelMissing), .problem(.libraryUnavailable),
            .problem(.microphoneDenied(offersSystemOnly: false)),
        ]
        for state in buttons {
            #expect(state.hidesAfter(assisted: true) == .seconds(20), "\(state)")
            #expect(state.hidesAfter(assisted: false) == state.hidesAfter, "\(state)")
        }
        // Nothing to press: no longer than for anyone.
        #expect(MeetingHUDState.problem(.nothingHeard).hidesAfter(assisted: true) == .seconds(5))
        // A live state does not go by itself, with a button or without.
        #expect(recording().hidesAfter(assisted: true) == nil)
    }

    @Test func announcementsAreMadeOncePerHUDSession() {
        var gate = MeetingAnnouncementGate()
        let start = recording()
        #expect(gate.announce(start) == "Meeting recording started")
        // The pill refreshes every second and on every level; VoiceOver stays quiet.
        #expect(gate.announce(recording { $0.elapsedSeconds = 1 }) == nil)
        #expect(gate.announce(recording { $0.micLevel = 0.9 }) == nil)
        #expect(gate.announce(recording { $0.lowDisk = true }) == "Low disk, ends soon")
        #expect(gate.announce(recording { $0.lowDisk = true }) == nil)
        #expect(gate.announce(.finishing) == "Meeting recording stopped")
        #expect(gate.announce(.processing(.closing)) == nil)
        #expect(gate.announce(.saved) == "Saved")
        // A state that ends by itself is shown once per event, so it is said every time.
        #expect(gate.announce(.saved) == "Saved")
        gate.reset()
        #expect(gate.announce(start) == "Meeting recording started")
    }

    @Test func theCountdownIsAnnouncedWhenItBeginsAndNotEverySecond() {
        var gate = MeetingAnnouncementGate()
        _ = gate.announce(recording())
        #expect(gate.announce(recording { $0.secondsLeft = 120 }) == "Ends in 2:00")
        #expect(gate.announce(recording { $0.secondsLeft = 119 }) == nil)
        #expect(gate.announce(recording { $0.secondsLeft = 60 }) == nil)
        // It begins while a problem is the notice: the countdown is still said.
        var other = MeetingAnnouncementGate()
        _ = other.announce(recording { $0.writeProblem = true })
        let both = recording {
            $0.writeProblem = true
            $0.secondsLeft = 120
        }
        #expect(other.announce(both) == "Ends in 2:00")
    }

    @Test func theConsentAndLoadingNoticesAreNotAnnouncedAsProblems() {
        #expect(recording { $0.showsConsent = true }.announcement == "Meeting recording started")
        #expect(recording { $0.loadingModel = true }.announcement == "Meeting recording started")
    }

    @Test func aMicrophoneThatDidNotStartOffersTryAgainAndShowsProgress() {
        var value = MeetingHUDState.Recording()
        value.unavailable = [.mic]
        #expect(value.notice == .microphoneNotRecorded)
        #expect(MeetingHUDState.recording(value).pill().action?.title == "Try again")
        value.retryingMicrophone = true
        #expect(value.notice == .retryingMicrophone)
        #expect(MeetingHUDState.recording(value).pill().lineGlyph == .working(dot: false))
        #expect(MeetingHUDState.recording(value).pill().action == nil)
        // A system-audio-only recording has no microphone to warn about.
        value.retryingMicrophone = false
        value.recordsMicrophone = false
        #expect(value.notice == nil)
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

    @Test func aReplacedMicrophoneShowsTheDeviceUsedSaysBothAndNeverShowsAUID() {
        let texts: [(String?, String?, String, String)] = [
            ("USB", "Built-in", "Using Built-in", "“USB” unavailable – using “Built-in”"),
            ("USB", nil, "Using the default mic", "“USB” unavailable – using the system input"),
            (nil, "Built-in", "Using Built-in", "Chosen microphone unavailable – using “Built-in”"),
            (nil, nil, "Using the default mic", "Chosen microphone unavailable – using the system input"),
        ]
        for (requested, using, line, spoken) in texts {
            let state = recording { $0.microphoneFallback = .init(requested: requested, using: using) }
            #expect(state.pill().text == line)
            #expect(state.pill().truncation == .middle)
            #expect(state.actions == [.stop])
            #expect(state.pill().accessibilityLabel.contains(spoken))
        }
    }

    @Test func theFallbackNoticeYieldsToRealProblemsAndTheConsentReminder() {
        var value = MeetingHUDState.Recording()
        value.microphoneFallback = .init(requested: "USB", using: nil)
        #expect(value.notice == .microphoneFallback(.init(requested: "USB", using: nil)))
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
@Suite(.endsControllerRigs) struct MeetingPillAfterEndTests {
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
