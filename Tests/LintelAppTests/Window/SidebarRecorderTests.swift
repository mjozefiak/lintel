import AppKit
import Foundation
import LintelKit
import LintelTestSupport
import SwiftUI
import Testing

@testable import LintelApp
@testable import LintelUI

/// A live recording the test drives: what `start()` answers, how long it takes and what the status says.
@MainActor
private final class ScriptedRecorder: LiveRecorder {
    let pluginID: PluginID = "scripted"
    private(set) var starts = 0
    /// Thrown by `start()`.
    var refusal: (any Error)?
    /// `start()` waits for it, when set.
    var gate: Latch?
    private var value: LiveRecordingStatus = .idle
    private var continuations: [AsyncStream<LiveRecordingStatus>.Continuation] = []
    /// What the window answered when it was asked whether it says a refusal.
    private(set) var windowSays: [Bool] = []

    /// As the meetings recorder does it: the caller is asked once there is a reason.
    func start(saysRefusal: @escaping @MainActor () -> Bool) async throws {
        do {
            try await start()
        } catch {
            windowSays.append(saysRefusal())
            throw error
        }
    }

    func status() -> AsyncStream<LiveRecordingStatus> {
        let (stream, continuation) = AsyncStream.makeStream(
            of: LiveRecordingStatus.self, bufferingPolicy: .bufferingNewest(1))
        continuations.append(continuation)
        continuation.yield(value)
        return stream
    }

    func push(_ status: LiveRecordingStatus) {
        value = status
        for continuation in continuations { continuation.yield(status) }
    }

    func start() async throws {
        starts += 1
        if let gate { await gate.wait() }
        if let refusal { throw refusal }
        let key = NoteKey(pluginID: pluginID, id: "1")
        push(.recording(key: key, since: .distantPast, hearing: .everyone, warning: nil))
    }

    func stop(writeNotes: Bool) async {}
    func retryNotes(_ key: NoteKey) async throws {}
}

private struct Unknown: Error {}

/// A plugin that records, for the wiring of the shell.
private final class SidebarRecordingPlugin: LintelPlugin {
    static let manifest = PluginManifest(
        id: "scripted", displayName: "Scripted", symbolName: "record.circle", order: 1)
    private let recorder: ScriptedRecorder

    init(context: PluginContext) { recorder = ScriptedRecorder() }

    var liveRecorder: (any LiveRecorder)? { recorder }

    /// The language model is the selected one of its kind and not the recording's; of the speech models only the
    /// selected, required one is.
    var modelUsage: [ModelUsage] {
        [
            ModelUsage(packageID: "notes-llm", kind: .llm, role: "Notes", isRequired: true, isSelected: true),
            ModelUsage(packageID: "other-speech", kind: .speech, role: "Speech", isRequired: false, isSelected: false),
            ModelUsage(packageID: "extra-speech", kind: .speech, role: "Speech", isRequired: false, isSelected: true),
            ModelUsage(packageID: "speech", kind: .speech, role: "Speech", isRequired: true, isSelected: true),
        ]
    }
}

@MainActor
@Suite("Main window: the sidebar's Record button")
struct SidebarRecorderTests {
    @MainActor private final class Rig {
        var recorder: ScriptedRecorder?
        var openedModels: [PluginID] = []
        var openedURLs: [URL] = []
        var announced: [String] = []
        /// Whether the sidebar's notice would be seen.
        var isOnScreen = true
        lazy var model: SidebarRecorderModel = {
            var navigation = SidebarRecorderModel.Navigation()
            navigation.openModels = { [unowned self] in openedModels.append($0) }
            navigation.openURL = { [unowned self] in openedURLs.append($0) }
            return SidebarRecorderModel(
                recorder: { [unowned self] in recorder }, navigation: navigation,
                announce: { [unowned self] in announced.append($0) },
                isOnScreen: { [unowned self] in isOnScreen })
        }()

        init(records: Bool = true) {
            if records { recorder = ScriptedRecorder() }
        }

        /// Presses and waits until the start is over and the recorder's status is back.
        func press() async {
            model.press()
            await model.attempt?.value
        }
    }

    private func key() -> NoteKey { NoteKey(pluginID: "scripted", id: "1") }

    @Test("without a recording there is no button, and a press does nothing")
    func noRecorderNoButton() async {
        let rig = Rig(records: false)
        rig.model.refresh()
        #expect(rig.model.state == nil)
        await rig.press()
        #expect(rig.model.state == nil && rig.model.failure == nil)
    }

    @Test("the button goes away with its plugin and comes back with it")
    func theButtonFollowsThePlugin() async {
        let rig = Rig()
        rig.model.refresh()
        #expect(rig.model.state == .ready)
        let recorder = rig.recorder
        rig.recorder = nil
        rig.model.refresh()
        #expect(rig.model.state == nil)
        rig.recorder = recorder
        rig.model.refresh()
        #expect(rig.model.state == .ready)
    }

    @Test("a refusal is the window's to say only while its notice would be seen", arguments: [true, false])
    func aRefusalIsSaidByTheWindowOnlyWhileItIsOnScreen(onScreen: Bool) async {
        let rig = Rig()
        rig.isOnScreen = onScreen
        rig.recorder?.refusal = LiveRecordingFailure.noAudioInput
        rig.model.refresh()
        await rig.press()
        #expect(rig.recorder?.windowSays == [onScreen])
        // What the pill says is not kept here as well.
        #expect(rig.model.failure == (onScreen ? .noAudioInput : nil))
        #expect(rig.announced == (onScreen ? [RecordFailureCopy.sentence(.noAudioInput)] : []))
    }

    @Test("the window closed while the start was under way says nothing")
    func theWindowIsAskedWhenThereIsAReason() async {
        let rig = Rig()
        let gate = Latch()
        rig.recorder?.gate = gate
        rig.recorder?.refusal = LiveRecordingFailure.microphoneDenied
        rig.model.refresh()
        rig.model.press()
        rig.isOnScreen = false
        gate.open()
        await rig.model.attempt?.value
        #expect(rig.recorder?.windowSays == [false])
    }

    @Test("a recorder that was replaced meanwhile is not answered for")
    func aReplacedRecorderIsNotTheWindowsToSay() async {
        let rig = Rig()
        let first = rig.recorder
        let gate = Latch()
        first?.gate = gate
        first?.refusal = LiveRecordingFailure.other
        rig.model.refresh()
        rig.model.press()
        rig.recorder = nil
        rig.model.refresh()
        gate.open()
        await rig.model.attempt?.value
        #expect(first?.windowSays == [false])
    }

    @Test("the sidebar's button marks where its notice is, and without a shown window it says nothing")
    func theSidebarMarksItsNotice() async {
        let recorder = ScriptedRecorder()
        recorder.refusal = LiveRecordingFailure.noAudioInput
        let model = SidebarRecorderModel(recorder: { recorder }, announce: { _ in })
        model.refresh()
        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 240, height: 200), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: SidebarRecordBlock(model: model, state: .ready))
        window.contentView?.layoutSubtreeIfNeeded()
        defer {
            window.contentView = nil
            window.close()
        }
        #expect(model.place.view?.window === window)
        model.press()
        await model.attempt?.value
        #expect(recorder.windowSays == [false])
    }

    @Test("one press starts one recording")
    func onePressStartsOnce() async {
        let rig = Rig()
        rig.model.refresh()
        await rig.press()
        #expect(rig.recorder?.starts == 1)
        #expect(await waitForObserved("the recording to show") { rig.model.state == .recording })
        #expect(rig.model.failure == nil)
    }

    @Test("a second press while the first is starting starts nothing more")
    func doublePressStartsOnce() async {
        let rig = Rig()
        let gate = Latch()
        rig.recorder?.gate = gate
        rig.model.refresh()
        rig.model.press()
        let first = rig.model.attempt
        #expect(rig.model.state == .recording)
        rig.model.press()
        gate.open()
        await first?.value
        await rig.model.attempt?.value
        #expect(rig.recorder?.starts == 1)
    }

    /// Every status of the contract: a start and a recording take no press; a meeting being written or one that
    /// failed leaves the button as it was, and no sentence of its own.
    @Test func everyStatusHasItsButton() async {
        let rig = Rig()
        rig.model.refresh()
        // Each status changes the button, so each one is seen to arrive (the stream keeps only the newest).
        let recording = LiveRecordingStatus.recording(
            key: key(), since: .distantPast, hearing: .microphoneOnly, warning: .silence)
        let cases: [(LiveRecordingStatus, SidebarRecordState)] = [
            (.starting, .recording),
            (.processing(key: key(), progress: 0.5), .ready),
            (recording, .recording),
            (.failed(key: key(), reason: .discarded), .ready),
            (.starting, .recording),
            (.failed(key: nil, reason: .other), .ready),
            (recording, .recording),
            (.idle, .ready),
        ]
        for (status, expected) in cases {
            rig.recorder?.push(status)
            #expect(await waitForObserved("\(status)") { rig.model.state == expected }, "\(status)")
            #expect(rig.model.failure == nil, "\(status)")
        }
    }

    @Test("while a meeting is being written the button works and shows why the start was refused")
    func processingAllowsThePress() async {
        let rig = Rig()
        rig.recorder?.refusal = LiveRecordingFailure.stillProcessing
        rig.model.refresh()
        rig.recorder?.push(.processing(key: key(), progress: nil))
        await rig.press()
        #expect(rig.recorder?.starts == 1)
        #expect(rig.model.failure == .stillProcessing)
        #expect(await waitForObserved("the button to be ready") { rig.model.state == .ready })
    }

    nonisolated private static let failures: [LiveRecordingFailure] = [
        .microphoneDenied, .alreadyRecording, .libraryUnavailable, .modelMissing, .stillProcessing, .noAudioInput,
        .lowDisk, .modelBusy, .noteRecording, .discarded, .other,
    ]

    @Test("every refusal says why and leaves the button ready", arguments: failures)
    func everyRefusalIsSaid(_ failure: LiveRecordingFailure) async {
        let rig = Rig()
        rig.recorder?.refusal = failure
        rig.model.refresh()
        await rig.press()
        #expect(rig.model.failure == failure)
        #expect(rig.announced == [RecordFailureCopy.sentence(failure)])
        #expect(await waitForObserved("the button to be ready") { rig.model.state == .ready })
        #expect(rig.model.failure == failure, "the status that came back hid the reason")
    }

    @Test("each refusal has its own sentence")
    func theSentencesDiffer() {
        let sentences = Self.failures.map(RecordFailureCopy.sentence)
        #expect(Set(sentences).count == Self.failures.count, "\(sentences)")
        #expect(sentences.allSatisfy { !$0.isEmpty })
    }

    @Test("the microphone's button is short and is spoken with the page's name")
    func theMicrophoneButtonIsShortAndNamesThePageAloud() {
        #expect(RecordFailureCopy.title(.microphoneSettings) == "Open Settings")
        #expect(RecordFailureCopy.spokenTitle(.microphoneSettings) == "Open Microphone Settings")
        #expect(RecordFailureCopy.spokenTitle(.models) == RecordFailureCopy.title(.models))
    }

    @Test("a start the user ended says nothing and leaves the button ready")
    func aCancelledStartSaysNothing() async {
        let rig = Rig()
        rig.recorder?.refusal = CancellationError()
        rig.model.refresh()
        await rig.press()
        #expect(rig.recorder?.starts == 1)
        #expect(await waitForObserved("the button to be ready") { rig.model.state == .ready })
        #expect(rig.model.failure == nil && rig.announced.isEmpty)
    }

    @Test("an error the contract does not name gets the generic sentence")
    func unknownErrorIsOther() async {
        let rig = Rig()
        rig.recorder?.refusal = Unknown()
        rig.model.refresh()
        await rig.press()
        #expect(rig.model.failure == .other)
    }

    @Test("a missing model leads to Models, a denied microphone to its System Settings page")
    func theFixesLeadToTheirPlace() async {
        for failure in Self.failures {
            let rig = Rig()
            rig.recorder?.refusal = failure
            rig.model.refresh()
            await rig.press()
            rig.model.fixFailure()
            switch failure {
            case .modelMissing:
                #expect(rig.openedModels == ["scripted"] && rig.openedURLs.isEmpty)
                #expect(rig.model.failure == nil)
            case .microphoneDenied:
                #expect(rig.openedURLs == [Permission.microphone.settingsURL] && rig.openedModels.isEmpty)
                #expect(rig.model.failure == nil)
            default:
                #expect(RecordFailureCopy.fix(failure) == nil, "\(failure)")
                #expect(rig.openedModels.isEmpty && rig.openedURLs.isEmpty, "\(failure)")
                #expect(rig.model.failure == failure, "\(failure)")
            }
        }
    }

    @Test("the reason goes when the user closes it, presses again, or a recording starts some other way")
    func theReasonDoesNotStay() async {
        let rig = Rig()
        rig.recorder?.refusal = LiveRecordingFailure.lowDisk
        rig.model.refresh()
        await rig.press()
        rig.model.dismissFailure()
        #expect(rig.model.failure == nil)
        #expect(await waitForObserved("the button to be ready") { rig.model.state == .ready })

        await rig.press()
        #expect(rig.model.failure == .lowDisk)
        #expect(await waitForObserved("the button to be ready") { rig.model.state == .ready })
        let gate = Latch()
        rig.recorder?.gate = gate
        rig.model.press()
        #expect(rig.model.failure == nil, "a new press keeps the old reason")
        gate.open()
        await rig.model.attempt?.value
        #expect(await waitForObserved("the button to be ready") { rig.model.state == .ready })
        #expect(rig.model.failure == .lowDisk)

        rig.recorder?.push(.starting)
        #expect(await waitForObserved("the reason to go") { rig.model.failure == nil })
    }

    /// Where the recorder goes after the refusal, one step at a time, and whether the reason outlives it.
    struct Aftermath: Sendable, CustomTestStringConvertible {
        let failure: LiveRecordingFailure
        let before: LiveRecordingStatus
        let after: LiveRecordingStatus
        let stays: Bool

        var testDescription: String { "\(failure), then \(after)" }
    }

    nonisolated private static let busy = NoteKey(pluginID: "scripted", id: "1")
    nonisolated private static let aftermaths: [Aftermath] = [
        Aftermath(
            failure: .stillProcessing, before: .processing(key: busy, progress: nil), after: .idle, stays: false),
        Aftermath(
            failure: .stillProcessing, before: .processing(key: busy, progress: nil),
            after: .failed(key: busy, reason: .other), stays: false),
        Aftermath(
            failure: .stillProcessing, before: .processing(key: busy, progress: nil),
            after: .processing(key: busy, progress: 0.5), stays: true),
        Aftermath(
            failure: .alreadyRecording, before: .processing(key: busy, progress: nil), after: .idle, stays: false),
        Aftermath(
            failure: .alreadyRecording, before: .processing(key: busy, progress: nil),
            after: .failed(key: nil, reason: .other), stays: false),
        Aftermath(failure: .lowDisk, before: .processing(key: busy, progress: nil), after: .idle, stays: true),
    ]

    @Test("a reason about what the recorder was doing goes when it stops doing it", arguments: aftermaths)
    func theReasonGoesWhenItIsNoLongerTrue(_ aftermath: Aftermath) async {
        let rig = Rig()
        rig.recorder?.refusal = aftermath.failure
        rig.model.refresh()
        rig.recorder?.push(aftermath.before)
        await pollUntil("the first status") { rig.model.status == aftermath.before }
        await rig.press()
        #expect(rig.model.failure == aftermath.failure)
        rig.recorder?.push(aftermath.after)
        await pollUntil("the next status") { rig.model.status == aftermath.after }
        #expect(rig.model.failure == (aftermath.stays ? aftermath.failure : nil))
    }

    /// A start refused while the recorder says it is at rest (a session of an earlier activation still processes)
    /// keeps its reason: nothing ended.
    @Test func aReasonGivenAtRestStays() async {
        for failure in [LiveRecordingFailure.stillProcessing, .alreadyRecording] {
            let rig = Rig()
            rig.recorder?.refusal = failure
            rig.model.refresh()
            await rig.press()
            #expect(await waitForObserved("the button to be ready") { rig.model.state == .ready })
            #expect(rig.model.failure == failure)
        }
    }

    @Test("the missing model's button leads to the speech model the recording's plugin uses")
    func theModelsFixNamesTheMissingPackage() async throws {
        let rig = try TestEnvironment()
        defer { rig.tearDown() }
        let coordinator = AppCoordinator(
            environment: rig.environment, pluginTypes: [SidebarRecordingPlugin.self],
            registrar: InMemoryHotkeyRegistrar(), occupiedShortcuts: { [] }, launchAtLogin: NoLaunchAtLogin())
        await coordinator.host.start()
        #expect(AppCoordinator.recordingModelPackage(coordinator.host, of: "scripted") == "speech")
        #expect(AppCoordinator.recordingModelPackage(coordinator.host, of: "nobody") == nil)
        await coordinator.host.stop()
    }

    @Test("a plugin switched off while it starts leaves no button and no reason behind")
    func switchedOffWhileStarting() async {
        let rig = Rig()
        let gate = Latch()
        rig.recorder?.gate = gate
        rig.recorder?.refusal = LiveRecordingFailure.other
        rig.model.refresh()
        rig.model.press()
        let attempt = rig.model.attempt
        rig.recorder = nil
        rig.model.refresh()
        #expect(rig.model.state == nil)
        gate.open()
        await attempt?.value
        #expect(rig.model.state == nil && rig.model.failure == nil)
    }

    @Test("switching the plugin off and on in the running app removes the button and brings it back")
    func theShellRefreshesTheButtonOnEveryPluginChange() async throws {
        let rig = try TestEnvironment()
        defer { rig.tearDown() }
        let coordinator = AppCoordinator(
            environment: rig.environment, pluginTypes: [SidebarRecordingPlugin.self],
            registrar: InMemoryHotkeyRegistrar(), occupiedShortcuts: { [] }, launchAtLogin: NoLaunchAtLogin())
        let model = coordinator.sidebarRecorder
        #expect(model.state == nil)
        await coordinator.host.start()
        #expect(await waitForObserved("the button to appear") { model.state == .ready })
        await coordinator.host.setEnabled(false, for: "scripted")
        #expect(await waitForObserved("the button to go") { model.state == nil })
        await coordinator.host.setEnabled(true, for: "scripted")
        #expect(await waitForObserved("the button to return") { model.state == .ready })
        await coordinator.host.stop()
    }

    @Test("the rail's button says what it does: its word is its spoken label and tooltip")
    func theRailSaysItsWord() {
        #expect(SidebarRecordButton.title(for: .ready) == "Record")
        #expect(SidebarRecordButton.title(for: .recording) == "Recording")
    }
}
