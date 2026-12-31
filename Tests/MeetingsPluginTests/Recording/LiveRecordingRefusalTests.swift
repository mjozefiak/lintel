import Foundation
import LintelAudio
import LintelKit
import LintelSpeech
import LintelTestSupport
import Testing

@testable import MeetingsPlugin

/// A start that does not happen is said once and never not at all (LIN-145): the window that waits and is on screen
/// says it, and for every other start the pill does, for every reason there is.
@MainActor
@Suite(.endsControllerRigs) struct LiveRecordingRefusalTests {
    enum Reason: CaseIterable, Sendable {
        case libraryUnavailable, modelMissing, modelUnavailable, modelBeingRemoved
        case microphoneDenied, microphoneDeniedWithoutSystemAudio, microphoneRefused,
            microphoneRefusedWithoutSystemAudio
        case noAudioInput, lowDisk, stillProcessing, couldNotStart

        var problem: MeetingHUDState.Problem {
            switch self {
            case .libraryUnavailable: .libraryUnavailable
            case .modelMissing: .modelMissing
            case .modelUnavailable: .modelUnavailable
            case .modelBeingRemoved: .modelBeingRemoved
            case .microphoneDenied, .microphoneRefused: .microphoneDenied(offersSystemOnly: true)
            case .microphoneDeniedWithoutSystemAudio, .microphoneRefusedWithoutSystemAudio:
                .microphoneDenied(offersSystemOnly: false)
            case .noAudioInput: .noAudioInput
            case .lowDisk: .lowDiskAtStart
            case .stillProcessing: .stillProcessing
            case .couldNotStart: .couldNotStart
            }
        }

        var failure: LiveRecordingFailure {
            switch self {
            case .libraryUnavailable: .libraryUnavailable
            case .modelMissing, .modelUnavailable: .modelMissing
            case .modelBeingRemoved: .modelBusy
            case .microphoneDenied, .microphoneDeniedWithoutSystemAudio, .microphoneRefused,
                .microphoneRefusedWithoutSystemAudio:
                .microphoneDenied
            case .noAudioInput: .noAudioInput
            case .lowDisk: .lowDisk
            case .stillProcessing: .stillProcessing
            case .couldNotStart: .other
            }
        }

        /// A recorder whose next start fails for this reason.
        @MainActor func rig() throws -> RecorderRig {
            let systemAudio: [String: SettingValue] =
                switch self {
                case .microphoneDeniedWithoutSystemAudio, .microphoneRefusedWithoutSystemAudio:
                    ["plugins.meetings.systemAudio": .bool(false)]
                default: [:]
                }
            let access: MicrophoneAccess =
                switch self {
                case .microphoneDenied, .microphoneDeniedWithoutSystemAudio: .denied
                case .microphoneRefused, .microphoneRefusedWithoutSystemAudio: .notDetermined
                default: .granted
                }
            let rig = try RecorderRig(
                systemAudio, access: access,
                keychainError: self == .libraryUnavailable ? .accessDenied : nil)
            switch self {
            case .modelMissing: rig.controller.lookup = .missing
            case .modelUnavailable: rig.controller.lookup = .unavailable
            case .modelBeingRemoved: rig.controller.activity.beginModelRemoval()
            case .microphoneRefused, .microphoneRefusedWithoutSystemAudio: rig.controller.authorizer.deny()
            case .noAudioInput: rig.controller.behaviour.startError = MeetingSessionError.noAudioInput
            case .lowDisk:
                rig.controller.behaviour.startError = SpoolError.insufficientDiskSpace(available: 0, required: 1)
            case .stillProcessing: rig.controller.behaviour.startError = MeetingSessionError.anotherSessionActive
            case .couldNotStart: rig.controller.behaviour.startError = NSError(domain: "test", code: 1)
            case .libraryUnavailable, .microphoneDenied, .microphoneDeniedWithoutSystemAudio: break
            }
            return rig
        }
    }

    @Test(arguments: Reason.allCases)
    func aWindowOnScreenSaysItAndThePillDoesNot(reason: Reason) async throws {
        let rig = try reason.rig()
        await #expect(throws: reason.failure) { try await rig.recorder.start(saysRefusal: { true }) }
        #expect(!rig.controller.hud.states.contains(.problem(reason.problem)))
        #expect(!rig.controller.hud.isShowing)
        #expect(rig.controller.controller.phase == .idle)
        #expect(rig.recorder.currentStatus == .idle)
        #expect(rig.recorder.currentDetails == LiveRecordingDetails())
    }

    /// The window was closed or left, or the caller never says anything itself (`start()`): the pill says it.
    @Test(arguments: Reason.allCases, [false, true])
    func thePillSaysItWhenNobodyInAWindowDoes(reason: Reason, plainStart: Bool) async throws {
        let rig = try reason.rig()
        await #expect(throws: reason.failure) {
            if plainStart {
                try await rig.recorder.start()
            } else {
                try await rig.recorder.start(saysRefusal: { false })
            }
        }
        #expect(rig.controller.hud.last == .problem(reason.problem))
        #expect(rig.controller.hud.isShowing)
    }

    /// The shortcut and the menu both run the record command, which toggles; the suggestion's button starts from the
    /// app it saw.
    @Test(arguments: Reason.allCases, [false, true])
    func theCommandAndTheSuggestionAreSaidByThePill(reason: Reason, suggestion: Bool) async throws {
        let rig = try reason.rig()
        if suggestion {
            rig.controller.controller.start(fromSuggestionOf: "us.zoom.xos")
        } else {
            rig.controller.controller.toggle()
        }
        await eventually("the pill's sentence") { rig.controller.hud.last == .problem(reason.problem) }
        #expect(rig.controller.hud.isShowing)
    }

    /// A window that said one refusal does not silence the next one, which nobody in a window waits for.
    @Test(arguments: Reason.allCases)
    func theNextStartFromElsewhereIsSaidByThePillAgain(reason: Reason) async throws {
        let rig = try reason.rig()
        await #expect(throws: reason.failure) { try await rig.recorder.start(saysRefusal: { true }) }
        rig.controller.controller.toggle()
        await eventually("the pill's sentence") { rig.controller.hud.last == .problem(reason.problem) }
        #expect(rig.controller.hud.isShowing)
    }

    /// The window is asked when there is a reason, not when the button was pressed: it may have closed meanwhile.
    @Test func theWindowIsAskedAtTheMomentOfTheRefusal() async throws {
        let rig = try RecorderRig(access: .notDetermined)
        rig.controller.authorizer.deny()
        let prompt = Latch()
        rig.controller.authorizer.holdAnswers(until: prompt)
        let onScreen = Shared(true)
        let start = Task {
            try await rig.recorder.start(saysRefusal: { onScreen.get() })
        }
        await eventually("the question") { rig.controller.hud.last == .allowMicrophone }
        onScreen.update { $0 = false }
        prompt.open()
        await #expect(throws: LiveRecordingFailure.microphoneDenied) { try await start.value }
        #expect(rig.controller.hud.last == .problem(.microphoneDenied(offersSystemOnly: true)))
        #expect(rig.controller.hud.isShowing)
        // The pill's offer works: nothing took the pending decision away.
        #expect(rig.controller.controller.phase == .awaitingMicrophoneDecision)
    }

    /// A voice note records (LIN-139): the meeting does not start, the pill says why once, also when the window that
    /// asked was closed meanwhile, and the note records on.
    @Test(arguments: [false, true])
    func thePillSaysThatAVoiceNoteRecordsWhenNobodyInAWindowDoes(plainStart: Bool) async throws {
        let rig = try RecorderRig()
        let note = try rig.controller.claim.take(.voiceNote)
        defer { note.release() }
        await #expect(throws: LiveRecordingFailure.noteRecording) {
            if plainStart {
                try await rig.recorder.start()
            } else {
                try await rig.recorder.start(saysRefusal: { false })
            }
        }
        #expect(rig.controller.hud.states == [.problem(.noteRecording)])
        #expect(rig.controller.hud.isShowing)
        #expect(rig.controller.claim.holder == .voiceNote)
        #expect(rig.controller.sessions.isEmpty)
    }

    @Test func aWindowOnScreenSaysThatAVoiceNoteRecordsAndThePillDoesNot() async throws {
        let rig = try RecorderRig()
        let note = try rig.controller.claim.take(.voiceNote)
        defer { note.release() }
        await #expect(throws: LiveRecordingFailure.noteRecording) {
            try await rig.recorder.start(saysRefusal: { true })
        }
        #expect(rig.controller.hud.states.isEmpty)
        #expect(!rig.controller.hud.isShowing)
        #expect(rig.controller.controller.phase == .idle)
        #expect(rig.recorder.currentStatus == .idle)
        #expect(rig.controller.claim.holder == .voiceNote)
    }

    /// The window is on screen when Record is pressed and closed before the answer. The test holds the main actor
    /// from the press until it waits, so the window closes in between on every run.
    @Test func thePillSaysThatAVoiceNoteRecordsWhenTheWindowClosedAfterThePress() async throws {
        let rig = try RecorderRig()
        let note = try rig.controller.claim.take(.voiceNote)
        defer { note.release() }
        let onScreen = Shared(true)
        let start = Task { try await rig.recorder.start(saysRefusal: { onScreen.get() }) }
        #expect(rig.controller.hud.states.isEmpty)
        onScreen.update { $0 = false }
        await #expect(throws: LiveRecordingFailure.noteRecording) { try await start.value }
        #expect(rig.controller.hud.states == [.problem(.noteRecording)])
        #expect(rig.controller.hud.isShowing)
    }

    /// The shortcut, the menu and the suggestion's button have no window to say it.
    @Test(arguments: [false, true])
    func theCommandAndTheSuggestionSayThatAVoiceNoteRecords(suggestion: Bool) async throws {
        let rig = try RecorderRig()
        let note = try rig.controller.claim.take(.voiceNote)
        defer { note.release() }
        if suggestion {
            rig.controller.controller.start(fromSuggestionOf: "us.zoom.xos")
        } else {
            rig.controller.controller.toggle()
        }
        #expect(rig.controller.hud.states == [.problem(.noteRecording)])
        #expect(rig.controller.hud.isShowing)
    }

    /// The shortcut of an earlier activation, or a hook nobody waits behind, takes nothing from the pill.
    @Test func onlyAWaitingStartOfThisActivationTakesARefusal() async throws {
        let rig = try RecorderRig()
        #expect(!rig.recorder.takeRefusal(.noAudioInput, from: UUID()))
        rig.controller.behaviour.startError = MeetingSessionError.noAudioInput
        await #expect(throws: LiveRecordingFailure.noAudioInput) {
            try await rig.recorder.start(saysRefusal: { true })
        }
        #expect(!rig.recorder.takeRefusal(.noAudioInput, from: UUID()))
    }
}
