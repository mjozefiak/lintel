import Foundation
import LintelKit
import LintelSpeech
import LintelTestSupport
import Testing

@testable import VoiceNotesPlugin

/// The pill over the real recorder and transcriber, with fakes for the microphone, the model and the window.
@MainActor
@Suite(.timeLimit(.minutes(5))) struct VoicePillTests {
    /// Activates the plugin and starts a recording with `seconds` of audio.
    private func recording(seconds: Double, value: Float = 0.5) async throws -> (VoiceRig, UUID) {
        let rig = try VoiceRig()
        try await rig.plugin.activate()
        await rig.plugin.pill.toggle()
        let note = try #require(await rig.status().note)
        await rig.push(seconds: seconds, value: value)
        let elapsed = Int((seconds * 1000).rounded())
        await rig.pill.wait("the recording pill") {
            if case .recording(let recording)? = $0 { return recording.elapsedMs >= elapsed }
            return false
        }
        return (rig, note)
    }

    @Test func aNoteGoesFromRecordingToReadyAndOpens() async throws {
        let (rig, note) = try await recording(seconds: 2)
        rig.pill.onAction(VoicePillAction.stop)
        await rig.pill.wait("the note is ready") { $0 == .ready(note) }
        #expect(rig.pill.states.contains(.saving))
        #expect(rig.pill.announcements.first == "Recording started")
        #expect(rig.pill.announcements.contains("Recording stopped"))
        #expect(rig.pill.announcements.last == "Note ready. Open")
        rig.pill.onAction(VoicePillAction.open)
        #expect(rig.shell.notes == [NoteKey(pluginID: "voicenotes", id: VoiceNotesStore.name(note))])
        #expect(rig.pill.shown == nil)
        await rig.plugin.deactivate()
    }

    /// The recorder says "saved" before the transcriber decides to remove a silent note.
    @Test func aSilentShortNoteNeverSaysReady() async throws {
        let (rig, _) = try await recording(seconds: 2, value: 0.001)
        await rig.plugin.pill.toggle()
        await rig.pill.wait("nothing heard") { $0 == .nothingHeard }
        #expect(
            !rig.pill.states.contains {
                if case .ready = $0 { return true }
                return false
            })
        await rig.plugin.deactivate()
    }

    @Test func theWordsThatTakeLongAreNotCalledReadyAndComeAfterwards() async throws {
        let (rig, note) = try await recording(seconds: 2)
        let model = rig.fakes.holdModel()
        await rig.plugin.pill.toggle()
        await rig.pill.wait("saving") { $0 == .saving }
        await advance(rig, by: VoicePillController.patience, until: .stillWriting)
        await advance(rig, by: .seconds(3), until: nil)
        model.release()
        await rig.pill.wait("the note is ready") { $0 == .ready(note) }
        await rig.plugin.deactivate()
    }

    /// Lets the pill's timer run out, once it is asleep.
    private func advance(_ rig: VoiceRig, by time: Duration, until state: VoicePillState?) async {
        await rig.fakes.pillClock.waitForSleepers(1)
        rig.fakes.pillClock.advance(by: time)
        await rig.pill.wait("the pill after \(time)") { $0 == state }
    }

    @Test func aRefusalShowsItsButtonAndGoesByItself() async throws {
        let rig = try VoiceRig()
        rig.fakes.installModel(false)
        try await rig.plugin.activate()
        await rig.plugin.pill.toggle()
        await rig.pill.wait("no model") { $0 == .refused(.noSpeechModel) }
        rig.pill.onAction(VoicePillAction.download)
        #expect(rig.shell.models == ["parakeet-ultra"])
        #expect(rig.pill.shown == nil)
        await rig.plugin.deactivate()
    }

    @Test func aDeniedMicrophoneLeadsToSystemSettings() async throws {
        let rig = try VoiceRig()
        rig.fakes.authorizer.set(.denied)
        try await rig.plugin.activate()
        await rig.plugin.pill.toggle()
        await rig.pill.wait("denied") { $0 == .refused(.microphoneDenied) }
        rig.pill.onAction(VoicePillAction.allow)
        await rig.shell.changed.wait("System Settings are opened") { !rig.shell.urls.isEmpty }
        #expect(rig.shell.urls == [VoiceNotesPlugin.microphoneSettings])
        await rig.plugin.deactivate()
    }

    /// The second press while the file is being written starts nothing and says so.
    @Test func theShortcutDuringSavingSaysSo() async throws {
        let (rig, _) = try await recording(seconds: 2)
        let save = rig.fakes.holdSave()
        let stopping = Task { await rig.plugin.pill.toggle() }
        await rig.pill.wait("saving") { $0 == .saving }
        await rig.plugin.pill.toggle()
        #expect(rig.pill.shown == .stillSaving)
        #expect(rig.fakes.microphone.starts == 1)
        save.release()
        await stopping.value
        await rig.plugin.deactivate()
    }

    @Test func aDictationThatStartsTakesTheBottomOfTheScreen() async throws {
        let (rig, note) = try await recording(seconds: 2)
        await rig.plugin.pill.toggle()
        await rig.pill.wait("ready") { $0 == .ready(note) }
        let dictation = try rig.fakes.claim.take(.dictation)
        await rig.pill.wait("the pill gives way") { $0 == nil }
        dictation.release()
        await rig.plugin.deactivate()
    }

    @Test func switchingOffHidesThePill() async throws {
        let (rig, _) = try await recording(seconds: 2)
        await rig.plugin.deactivate()
        #expect(rig.pill.shown == nil)
        #expect(rig.fakes.microphone.isOpen == false)
    }

    @Test func theMenuSaysWhetherItStartsOrEnds() async throws {
        let rig = try VoiceRig()
        try await rig.plugin.activate()
        let idle = try #require(rig.plugin.commands.first)
        #expect(idle.showsInMenu && String(localized: idle.title) == "Record Voice Note")
        await idle.run()
        #expect(rig.plugin.commands.first.map { String(localized: $0.title) } == "End Voice Note")
        await rig.push(seconds: 1)
        await idle.run()
        #expect(rig.plugin.commands.first.map { String(localized: $0.title) } == "Record Voice Note")
        await rig.plugin.deactivate()
    }

    @Test(arguments: [2.0, 30.0])
    func escapeDiscardsAShortNoteAtOnce(seconds: Double) async throws {
        let (rig, note) = try await recording(seconds: seconds)
        #expect(rig.shell.holdsEscape)
        rig.shell.pressEscape()
        await rig.pill.wait("discarded") { $0 == .discarded }
        #expect(!rig.shell.holdsEscape)
        #expect(try await rig.note(note) == nil)
        await rig.plugin.deactivate()
    }

    @Test func escapeAsksAboutALongNoteWhichGoesOnRecording() async throws {
        let (rig, note) = try await recording(seconds: 30.1)
        rig.shell.pressEscape()
        guard case .question = rig.pill.shown else {
            Issue.record("no question")
            return
        }
        await rig.push(seconds: 1)
        #expect(await rig.status().phase == .recording)
        // The second Escape closes the question.
        rig.shell.pressEscape()
        guard case .recording = rig.pill.shown else {
            Issue.record("the question stayed")
            return
        }
        // The ✕ asks like Escape; "Discard" throws the note away.
        rig.pill.onAction(VoicePillAction.cancel)
        rig.fakes.pillClock.advance(by: .milliseconds(500))
        rig.pill.onAction(VoicePillAction.discard)
        #expect(rig.pill.shown == .discarding)
        await rig.pill.wait("discarded") { $0 == .discarded }
        #expect(!rig.shell.holdsEscape)
        #expect(try await rig.note(note) == nil)
        await rig.plugin.deactivate()
    }

    private var isAsking: (VoicePillState?) -> Bool {
        {
            if case .question? = $0 { return true }
            return false
        }
    }

    /// The double-click time of the rig is half a second, counted from when the question was first shown.
    @Test func discardCountsOnlyOnceTheQuestionHasStoodForTheDoubleClickTime() async throws {
        let (rig, note) = try await recording(seconds: 31)
        rig.pill.onAction(VoicePillAction.cancel)
        rig.fakes.pillClock.advance(by: .milliseconds(300))
        // Audio that comes in redraws the question and does not start its time again.
        await rig.push(seconds: 1)
        rig.fakes.pillClock.advance(by: .milliseconds(199))
        rig.pill.onAction(VoicePillAction.discard)
        #expect(isAsking(rig.pill.shown))
        #expect(await rig.status().phase == .recording)
        rig.fakes.pillClock.advance(by: .milliseconds(1))
        rig.pill.onAction(VoicePillAction.discard)
        #expect(rig.pill.shown == .discarding)
        await rig.pill.wait("discarded") { $0 == .discarded }
        #expect(try await rig.note(note) == nil)
        await rig.plugin.deactivate()
    }

    @Test func aDoubleClickOnTheCrossThrowsNothingAway() async throws {
        let (rig, note) = try await recording(seconds: 31)
        // The second click lands where "Discard" appeared.
        rig.pill.onAction(VoicePillAction.cancel)
        rig.pill.onAction(VoicePillAction.discard)
        #expect(isAsking(rig.pill.shown))
        // "Keep Recording" counts at once.
        rig.pill.onAction(VoicePillAction.keep)
        #expect(!isAsking(rig.pill.shown))
        // Every new question takes its own time, however long ago the last one was.
        rig.fakes.pillClock.advance(by: .seconds(1))
        rig.pill.onAction(VoicePillAction.cancel)
        rig.pill.onAction(VoicePillAction.discard)
        #expect(isAsking(rig.pill.shown))
        #expect(await rig.status().phase == .recording)
        #expect(try await rig.note(note) != nil)
        await rig.plugin.deactivate()
    }

    @Test func aSecondQuickEscapeKeepsTheRecording() async throws {
        let (rig, note) = try await recording(seconds: 31)
        rig.shell.pressEscape()
        rig.shell.pressEscape()
        guard case .recording = rig.pill.shown else {
            Issue.record("the question stayed")
            return
        }
        #expect(await rig.status().phase == .recording)
        #expect(try await rig.note(note) != nil)
        await rig.plugin.deactivate()
    }

    @Test func theLimitWithinTheDoubleClickTimeSaves() async throws {
        var limits = VoiceRecorder.Limits()
        limits.longestSamples = 31 * 16_000
        let rig = try VoiceRig(limits: limits)
        try await rig.plugin.activate()
        await rig.plugin.pill.toggle()
        let note = try #require(await rig.status().note)
        await rig.push(seconds: 30.5)
        await rig.pill.wait("the recording pill") {
            if case .recording(let recording)? = $0 { return recording.elapsedMs >= 30_500 }
            return false
        }
        rig.shell.pressEscape()
        rig.pill.onAction(VoicePillAction.discard)
        rig.fakes.microphone.push(seconds: 1)
        await rig.pill.wait("saved by the limit") { $0 == .savedWith(.limit, note) }
        // A press that was still on its way, now late enough to count, finds no question.
        rig.fakes.pillClock.advance(by: .milliseconds(500))
        rig.pill.onAction(VoicePillAction.discard)
        #expect(rig.pill.shown == .savedWith(.limit, note))
        #expect(try await rig.note(note) != nil)
        await rig.plugin.deactivate()
    }

    @Test func theLimitClosesTheQuestionAndSaves() async throws {
        var limits = VoiceRecorder.Limits()
        limits.longestSamples = 31 * 16_000
        let rig = try VoiceRig(limits: limits)
        try await rig.plugin.activate()
        await rig.plugin.pill.toggle()
        let note = try #require(await rig.status().note)
        await rig.push(seconds: 30.5)
        await rig.pill.wait("the recording pill") {
            if case .recording(let recording)? = $0 { return recording.elapsedMs >= 30_500 }
            return false
        }
        rig.shell.pressEscape()
        rig.fakes.microphone.push(seconds: 1)
        await rig.pill.wait("saved by the limit") { $0 == .savedWith(.limit, note) }
        #expect(!rig.shell.holdsEscape)
        #expect(try await rig.note(note) != nil)
        await rig.plugin.deactivate()
    }

    @Test func whileSomebodyElseHoldsEscapeTheCrossIsAlwaysThere() async throws {
        let rig = try VoiceRig()
        rig.shell.escapeFree = false
        try await rig.plugin.activate()
        await rig.plugin.pill.toggle()
        await rig.pill.wait("recording") {
            if case .recording? = $0 { return true }
            return false
        }
        let pill = try #require(rig.pill.shown).pill
        #expect(pill.close?.visibility == .always)
        #expect(pill.accessibilityLabel.contains("✕ cancels"))
        #expect(rig.shell.claims == 0)
        await rig.plugin.deactivate()
    }

    @Test func switchingOffWithTheQuestionOpenSavesAndGivesEscapeBack() async throws {
        let (rig, note) = try await recording(seconds: 31)
        rig.shell.pressEscape()
        await rig.plugin.deactivate()
        #expect(rig.pill.shown == nil)
        #expect(!rig.shell.holdsEscape)
        try await rig.plugin.activate()
        #expect(try await rig.note(note) != nil)
        await rig.plugin.deactivate()
    }

    /// Two quick presses of the shortcut: no note, nothing left on the screen, Escape free.
    @Test func twoQuickPressesLeaveNothing() async throws {
        let rig = try VoiceRig()
        try await rig.plugin.activate()
        await rig.plugin.pill.toggle()
        await rig.plugin.pill.toggle()
        await rig.pill.wait("nothing on the screen") { $0 == nil && rig.pill.states.contains(.saving) }
        #expect(!rig.shell.holdsEscape)
        #expect(rig.fakes.claim.holder == nil)
        await rig.plugin.deactivate()
    }

    @Test(arguments: [
        VoicePillState.starting(asksForMicrophone: false), .recording(VoicePillRecording()),
        .question(VoicePillRecording()), .saving, .discarding, .stillSaving, .ready(UUID()),
        .noWords(UUID(), silent: true), .partWords(UUID()), .unreadable(UUID()), .wordsLater(UUID()),
        .savedWith(.limit, UUID()),
        .savedWith(.microphoneLost, nil), .savedWith(.diskFull, nil), .savedWith(.diskSlow, nil),
        .savedWith(.writeFailed, nil), .stillWriting, .nothingHeard, .discarded, .discardFailed(UUID()), .notSaved,
        .refused(.busy(.meeting)), .refused(.busy(.dictation)), .refused(.busy(.voiceNote)),
        .refused(.microphoneDenied), .refused(.noSpeechModel), .refused(.lowDisk), .refused(.libraryUnavailable),
        .refused(.microphoneUnavailable), .refused(.timedOut),
    ])
    func everyStateSaysSomethingAndCanBeLeft(state: VoicePillState) {
        let pill = state.pill
        #expect(!pill.accessibilityLabel.isEmpty)
        // A live pill has its stop or both answers; every other one goes by itself or waits for the recorder.
        switch state {
        case .recording: #expect(pill.stop != nil && pill.close != nil)
        case .question: #expect(pill.action != nil && pill.secondAction != nil)
        case .starting: #expect(pill.close?.visibility == .always)
        case .saving, .discarding, .stillSaving: #expect(state.hidesAfter(assisted: false) == nil)
        default:
            #expect(state.line?.isEmpty == false)
            #expect(state.hidesAfter(assisted: false) != nil)
        }
    }

    /// Neither "Note ready" nor "discarded": the note stays in the list without a recording to read.
    @Test func aRecordingThatCannotBeReadSaysSoAndOpensTheNote() {
        let note = UUID()
        let state = VoicePillState.unreadable(note)
        #expect(state.pill.text == "Recording can’t be read")
        #expect(state.pill.glyph == .attention)
        #expect(state.pill.action?.id == VoicePillAction.open)
        #expect(state.openedNote == note)
    }

    @Test func theCountdownStartsAtEighteenMinutes() {
        let before = VoicePillState.recording(VoicePillRecording(elapsedMs: 17 * 60_000 + 59_900)).pill
        #expect(before.live.last == .clock("17:59", amber: false))
        let after = VoicePillState.recording(VoicePillRecording(elapsedMs: 18 * 60_000)).pill
        #expect(after.live.last == .clock("Ends in 2:00", amber: true))
        // A microphone that hears nothing takes the place of the wave and the time; the countdown wins over the
        // name of a replaced microphone.
        let quiet = VoicePillState.recording(VoicePillRecording(elapsedMs: 18 * 60 * 1000, silent: true)).pill
        #expect(quiet.live.isEmpty && quiet.text == "The microphone hears nothing")
        let replaced = InputFallback(requestedName: "USB Microphone", usingName: "MacBook Pro Microphone")
        let late = VoicePillState.recording(VoicePillRecording(elapsedMs: 18 * 60 * 1000, fallback: replaced)).pill
        #expect(late.text == nil && late.badge && late.live.last == .clock("Ends in 2:00", amber: true))
    }

    @Test func voiceOverNeverHearsTheRunningTime() {
        let first = VoicePillState.recording(VoicePillRecording(elapsedMs: 100))
        let later = VoicePillState.recording(VoicePillRecording(elapsedMs: 61_000))
        #expect(first.announcement(after: nil) == "Recording started")
        #expect(later.announcement(after: first) == nil)
        #expect(later.announcement(after: .question(VoicePillRecording())) == nil)
        let silent = VoicePillState.recording(VoicePillRecording(elapsedMs: 11_000, silent: true))
        #expect(silent.announcement(after: first) == "The microphone hears nothing")
        #expect(silent.announcement(after: silent) == nil)
        #expect(
            VoicePillState.question(VoicePillRecording(elapsedMs: 40_000)).announcement(after: later)
                == "Discard recording?. Keep Recording. Discard")
        #expect(VoicePillState.discarded.announcement(after: .discarding) == "Recording discarded")
    }
}
