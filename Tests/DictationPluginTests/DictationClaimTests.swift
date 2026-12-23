import Foundation
import LintelKit
import Testing

@testable import DictationPlugin
@testable import LintelSpeech

/// Dictation and the app's one `RecordingClaim`: held from the key press until the dictation is over, refused
/// only while a voice note records, and unchanged next to a meeting.
@MainActor
@Suite struct DictationClaimTests {
    typealias Rig = DictationControllerTests.Rig

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<1000 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    private func isRecording(_ rig: Rig) -> Bool { rig.hud.milestones.contains("recording") }

    @Test func theClaimIsHeldFromTheKeyPressUntilTheTextIsPasted() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        let gate = Gate()
        rig.engine.transcribeGate = gate
        let controller = rig.controller()
        controller.menu()
        #expect(rig.claim.holder == .dictation)
        #expect(throws: RecordingClaim.Refusal(holder: .dictation)) { try rig.claim.take(.voiceNote) }
        await waitUntil { isRecording(rig) }
        controller.menu()
        await waitUntil { rig.hud.milestones.contains("finishing") }
        // The pill is still up while the text is produced.
        #expect(rig.claim.holder == .dictation)
        gate.open()
        await waitUntil { rig.hud.milestones.contains("pasted") }
        #expect(rig.claim.holder == nil)
        #expect(!controller.isBusy)
    }

    @Test(arguments: DictationRestartTests.Ending.allCases)
    func everyEndingGivesTheClaimBack(ending: DictationRestartTests.Ending) async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        let controller = rig.controller()
        try await DictationRestartTests().end(ending, rig, controller)
        // A dropped recording gives the claim back once its microphone is closed.
        await waitUntil { rig.claim.holder == nil }
        #expect(rig.claim.holder == nil)
    }

    @Test(arguments: [true, false])
    func nothingStartsWhileAVoiceNoteRecords(fromTheMenu: Bool) async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        let note = try rig.claim.take(.voiceNote)
        let controller = rig.controller()
        if fromTheMenu {
            controller.menu()
        } else {
            controller.keyEvent(.down)
            controller.keyEvent(.up)
        }
        #expect(!controller.isBusy)
        #expect(controller.busyReason == nil)
        #expect(rig.claim.holder == .voiceNote)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(rig.audioStarted == 0)
        #expect(rig.hud.states.isEmpty)
        #expect(rig.escapeHandler == nil)

        note.release()
        controller.menu()
        await waitUntil { isRecording(rig) }
        #expect(rig.audioStarted == 1)
        controller.cancel()
        await waitUntil { rig.claim.holder == nil }
        #expect(rig.claim.holder == nil)
    }

    @Test func duringAMeetingADictationWorksAsItDid() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        let meeting = try rig.claim.take(.meeting)
        let controller = rig.controller()
        controller.menu()
        await waitUntil { isRecording(rig) }
        controller.menu()
        await waitUntil { rig.hud.milestones.contains("pasted") }
        #expect(rig.hud.milestones == ["recording", "finishing", "pasted"])
        #expect(rig.paste.pasteboard.string() == "segment 1")
        // The dictation gave back its own place only.
        #expect(rig.claim.holder == .meeting)
        meeting.release()
        #expect(rig.claim.holder == nil)
    }

    @Test func switchingThePluginOffMidRecordingGivesTheClaimBack() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        let meeting = try rig.claim.take(.meeting)
        let controller = rig.controller()
        controller.menu()
        await waitUntil { isRecording(rig) }
        await controller.shutDown()
        #expect(rig.claim.holder == .meeting)
        meeting.release()
        #expect(rig.claim.holder == nil)
    }

    enum Check: CaseIterable, Sendable {
        case permissionPrompt, modelLookup
    }

    /// The plugin is switched off while a start is still checking: the microphone stays closed.
    @Test(arguments: Check.allCases)
    func aStartThatIsStillCheckingWhenThePluginGoesOffRecordsNothing(during check: Check) async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        let controller = rig.controller()
        var shutDown: Task<Void, Never>?
        switch check {
        case .permissionPrompt:
            rig.authorizer.access.withLock { $0 = .notDetermined }
            controller.menu()
            await controller.shutDown()
        case .modelLookup:
            // Queued from inside the check, so it runs while the model folder is being looked up.
            rig.onPackage = { shutDown = Task { await controller.shutDown() } }
            controller.menu()
            await waitUntil { shutDown != nil }
            await shutDown?.value
        }
        #expect(rig.claim.holder == nil)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(rig.audioStarted == 0)

        // Nor does a press that reaches the controller afterwards.
        controller.cancel()
        controller.menu()
        #expect(!controller.isBusy)
        #expect(rig.claim.holder == nil)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(rig.audioStarted == 0)
    }

    @Test func thePluginsShareTheAppsClaim() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        let dependencies = DictationController.Dependencies(
            authorizer: rig.authorizer, models: rig.models, package: { [package = rig.package] in package },
            customFolder: { nil },
            makeSession: { folder, _ in
                DictationSession(
                    audio: ScriptedAudioInput(seconds: 1), vad: RangeVAD([]), engine: rig.engine,
                    modelFolder: folder)
            },
            lease: rig.lease, paster: rig.paste.paster(), hud: rig.hud, claimEscape: { _ in .inactive },
            openSettings: {}, clock: rig.paste.clock)
        #expect(dependencies.claim === RecordingClaim.shared)
    }

    @Test func quickStartsAndStopsLeaveTheClaimFree() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        let controller = rig.controller()
        for round in 0..<60 {
            controller.menu()
            for _ in 0..<(round % 4) { await Task.yield() }
            switch round % 3 {
            case 0: controller.cancel()
            case 1: controller.menu()
            default:
                try? await Task.sleep(for: .milliseconds(2))
                controller.cancel()
            }
            await waitUntil { !controller.isBusy && rig.claim.holder == nil }
            #expect(rig.claim.holder == nil, "round \(round)")
        }
    }
}
