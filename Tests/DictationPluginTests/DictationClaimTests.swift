import Foundation
import LintelKit
import LintelTestSupport
import Synchronization
import Testing

@testable import DictationPlugin
@testable import LintelSpeech

/// A microphone whose `start` is still busy when the user stops, and then fails.
private final class FailingSlowInput: AudioInput {
    struct Failure: Error {}

    let gate = Gate()
    private let starting = Mutex(false)

    var isStarting: Bool { starting.withLock { $0 } }

    func start(onLevel: @escaping @Sendable (Float) -> Void) async throws -> AsyncStream<[Float]> {
        starting.withLock { $0 = true }
        await gate.wait()
        throw Failure()
    }

    func stop() async {}
}

/// A microphone that hangs: neither `start` nor `stop` comes back until the gate opens.
private final class HungInput: AudioInput {
    let gate = Gate()
    private let state = Mutex((starting: false, open: false))

    var isStarting: Bool { state.withLock { $0.starting } }
    var isOpen: Bool { state.withLock { $0.open } }

    func start(onLevel: @escaping @Sendable (Float) -> Void) async throws -> AsyncStream<[Float]> {
        state.withLock { $0.starting = true }
        await gate.wait()
        state.withLock { $0.open = true }
        return AsyncStream { $0.finish() }
    }

    func stop() async {
        await gate.wait()
        state.withLock { $0.open = false }
    }
}

/// A microphone that opens although it was stopped, and then takes its time to close.
private final class SlowClosingInput: AudioInput {
    let opens = Gate()
    let closes = Gate()
    private let state = Mutex((starting: false, open: false, stops: 0))

    var isStarting: Bool { state.withLock { $0.starting } }
    var isOpen: Bool { state.withLock { $0.open } }
    var stops: Int { state.withLock { $0.stops } }

    func start(onLevel: @escaping @Sendable (Float) -> Void) async throws -> AsyncStream<[Float]> {
        state.withLock { $0.starting = true }
        await opens.wait()
        state.withLock { $0.open = true }
        return AsyncStream { $0.finish() }
    }

    func stop() async {
        state.withLock { $0.stops += 1 }
        guard isOpen else { return }
        await closes.wait()
        state.withLock { $0.open = false }
    }
}

/// Dictation and the app's one `RecordingClaim`: held from the key press until the dictation is over and its
/// microphone is closed, refused only while a voice note records, and unchanged next to a meeting.
@MainActor
@Suite(.timeLimit(.minutes(5))) struct DictationClaimTests {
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
        // The pill is still up while the text is produced, and no voice note starts yet (Q7).
        #expect(rig.claim.holder == .dictation)
        #expect(throws: RecordingClaim.Refusal(holder: .dictation)) { try rig.claim.take(.voiceNote) }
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
        // The shortcut does not die silently: the pill says who records.
        #expect(rig.hud.states == [.problem(.noteRecording)])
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

    // MARK: While the microphone opens

    /// The first recording gets `input`, every later one a microphone that works at once.
    private func rig(opening input: any AudioInput) throws -> Rig {
        let rig = try Rig()
        let seconds = rig.audioSeconds
        var made = 0
        rig.makeInput = {
            made += 1
            return made == 1 ? input : ScriptedAudioInput(seconds: seconds, fallback: nil)
        }
        return rig
    }

    /// Time for what follows a stop to run.
    private func pause() async {
        try? await Task.sleep(for: .milliseconds(100))
    }

    private func expectNoVoiceNote(_ rig: Rig, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(rig.claim.holder == .dictation, sourceLocation: sourceLocation)
        #expect(
            throws: RecordingClaim.Refusal(holder: .dictation), sourceLocation: sourceLocation
        ) { try rig.claim.take(.voiceNote) }
    }

    @Test func escapeWhileTheMicrophoneOpensKeepsTheClaimUntilItIsClosed() async throws {
        let input = SlowOpeningInput()
        let rig = try rig(opening: input)
        defer { rig.tearDown() }
        let controller = rig.controller()
        controller.menu()
        await waitUntil { input.isStarting }
        controller.cancel()
        #expect(!controller.isBusy)
        await pause()
        expectNoVoiceNote(rig)
        input.gate.open()
        await waitUntil { rig.claim.holder == nil }
        #expect(rig.claim.holder == nil)
        #expect(input.hasOpened && !input.isOpen)
    }

    /// Both at once: the dropped dictation gives the model back without waiting for its slow microphone, and no
    /// voice note starts before that microphone is closed.
    @Test func aSlowMicrophoneKeepsTheClaimButNotTheModel() async throws {
        let input = SlowOpeningInput()
        let rig = try rig(opening: input)
        defer { rig.tearDown() }
        let controller = rig.controller()
        controller.menu()
        await waitUntil { input.isStarting && rig.engine.isLoaded }
        controller.cancel()
        for _ in 0..<1000 where rig.engine.isLoaded {
            await rig.lease.evictIdle()
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(!rig.engine.isLoaded)
        expectNoVoiceNote(rig)
        input.gate.open()
        await waitUntil { rig.claim.holder == nil }
        #expect(throws: Never.self) { _ = try rig.claim.take(.voiceNote) }
        #expect(input.hasOpened && !input.isOpen)
    }

    /// A model load cannot be interrupted: the claim does not wait for it, only for the microphone.
    @Test func aSlowModelDoesNotKeepTheClaimOfAClosedMicrophone() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        let load = Gate()
        rig.engine.loadGate = load
        let controller = rig.controller()
        controller.menu()
        await waitUntil { isRecording(rig) }
        controller.cancel()
        await waitUntil { rig.claim.holder == nil }
        #expect(rig.claim.holder == nil)
        #expect(!rig.engine.isLoaded)
        load.open()
    }

    /// The old dictation's microphone and the new dictation hold a place each, whichever is over first.
    @Test(arguments: [true, false])
    func aCancelAndANewPressEachKeepTheirOwnPlace(newOneEndsFirst: Bool) async throws {
        let input = SlowOpeningInput()
        let rig = try rig(opening: input)
        defer { rig.tearDown() }
        let controller = rig.controller()
        controller.menu()
        await waitUntil { input.isStarting }
        controller.cancel()
        controller.menu()
        await waitUntil { rig.audioStarted == 2 }
        await pause()
        if newOneEndsFirst {
            controller.menu()
            await waitUntil { rig.hud.milestones.contains("pasted") }
            #expect(!controller.isBusy)
            expectNoVoiceNote(rig)
            input.gate.open()
        } else {
            input.gate.open()
            await waitUntil { input.hasOpened && !input.isOpen }
            await pause()
            // The old one gave back its own place only.
            expectNoVoiceNote(rig)
            controller.menu()
        }
        await waitUntil { rig.claim.holder == nil }
        #expect(rig.claim.holder == nil)
        #expect(!input.isOpen)
    }

    @Test(arguments: [true, false])
    func switchingThePluginOffWhileTheMicrophoneOpensKeepsTheClaim(cancelledFirst: Bool) async throws {
        let input = SlowOpeningInput()
        let rig = try rig(opening: input)
        defer { rig.tearDown() }
        let controller = rig.controller()
        controller.menu()
        await waitUntil { input.isStarting }
        if cancelledFirst { controller.cancel() }
        var done = false
        let shutDown = Task {
            await controller.shutDown()
            done = true
        }
        await pause()
        // Switching off is over only when the microphone is closed.
        #expect(!done)
        expectNoVoiceNote(rig)
        input.gate.open()
        await shutDown.value
        #expect(rig.claim.holder == nil)
        #expect(!input.isOpen)
    }

    /// Switching off, and so quitting, gives up on a hung microphone after `closeLimit`: the model is back by then,
    /// the place in the claim only once the microphone is closed.
    @Test(arguments: [true, false])
    func aMicrophoneThatNeverAnswersDoesNotStopTheSwitchOff(cancelledFirst: Bool) async throws {
        let input = HungInput()
        let rig = try rig(opening: input)
        defer { rig.tearDown() }
        let clock = TestClock()
        rig.closeClock = clock
        // The model stays warm for good, so nothing but `shutDown()` puts it out of memory.
        let warm = NeverClock()
        rig.lease = SpeechEngineLease(sleep: { try await warm.sleep(for: $0) })
        let controller = rig.controller()
        controller.menu()
        await waitUntil { input.isStarting && rig.engine.isLoaded }
        if cancelledFirst { controller.cancel() }
        var done = false
        let shutDown = Task {
            await controller.shutDown()
            done = true
        }
        await waitUntil { clock.sleeperCount == 1 }
        #expect(clock.sleeperCount == 1, "shutDown() put no limit on its wait")
        // `shutDown()` itself puts the model out of memory, next to the wait for the microphone and not before it.
        await waitUntil { !rig.engine.isLoaded }
        #expect(!rig.engine.isLoaded)
        clock.advance(by: .seconds(1))
        await pause()
        #expect(!done)
        clock.advance(by: .seconds(1))
        await waitUntil { done }
        #expect(done)
        expectNoVoiceNote(rig)
        input.gate.open()
        await shutDown.value
        await waitUntil { rig.claim.holder == nil }
        #expect(rig.claim.holder == nil)
        #expect(!input.isOpen)
    }

    /// `start()` closes a microphone that opened late, and so does the close: it must not be over before that.
    @Test func aCloseIsOverOnlyWhenALateOpenedMicrophoneIsClosed() async throws {
        let input = SlowClosingInput()
        let session = DictationSession(
            audio: input, vad: RangeVAD([]), engine: FakeEngine(), modelFolder: URL(filePath: "/tmp/none"),
            lease: SpeechEngineLease())
        let starting = Task { try await session.start() }
        await waitUntil { input.isStarting }
        var closed = false
        let closing = Task {
            await session.closeMicrophone()
            closed = true
        }
        await waitUntil { input.stops == 1 }
        input.opens.open()
        await pause()
        #expect(input.isOpen)
        #expect(!closed)
        input.closes.open()
        await closing.value
        try await starting.value
        #expect(!input.isOpen)
    }

    @Test func aModelThatFailsWhileTheMicrophoneOpensKeepsTheClaimUntilItIsClosed() async throws {
        let input = SlowOpeningInput()
        let rig = try rig(opening: input)
        defer { rig.tearDown() }
        let controller = rig.controller()
        controller.menu()
        await waitUntil { input.isStarting }
        rig.sessionEvents[0](.loadFailed(busy: false))
        await waitUntil { !controller.isBusy }
        await pause()
        expectNoVoiceNote(rig)
        input.gate.open()
        await waitUntil { rig.claim.holder == nil }
        #expect(rig.claim.holder == nil)
        #expect(!input.isOpen)
    }

    @Test(arguments: [true, false])
    func anOpeningThatFailsGivesTheClaimBackAfterItFailed(cancelledFirst: Bool) async throws {
        let input = FailingSlowInput()
        let rig = try rig(opening: input)
        defer { rig.tearDown() }
        let controller = rig.controller()
        controller.menu()
        await waitUntil { input.isStarting }
        if cancelledFirst { controller.cancel() }
        await pause()
        expectNoVoiceNote(rig)
        input.gate.open()
        await waitUntil { rig.claim.holder == nil }
        #expect(rig.claim.holder == nil)
        #expect(rig.hud.milestones.contains("problem:noMicrophone") != cancelledFirst)
    }
}
