import AppKit
import Foundation
import LintelKit
import LintelTestSupport
import SwiftUI
import Testing

@testable import LintelUI
@testable import NotesPlugin

/// A meetings recorder as Start sees it: it counts starts and stops, can hold a start, refuse it, and says its status.
@MainActor
final class StartFakeRecorder: LiveRecorder {
    let pluginID: PluginID = "meetings"
    private(set) var starts = 0
    private(set) var stops = 0
    /// Thrown by the next `start()`.
    var refusal: (any Error)?
    /// Held until the test lets the start end.
    var gate: Gate?
    private(set) var current = LiveRecordingStatus.idle
    /// How many streams were asked for.
    private(set) var subscriptions = 0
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
        let (stream, continuation) = AsyncStream.makeStream(of: LiveRecordingStatus.self)
        continuation.yield(current)
        continuations.append(continuation)
        subscriptions += 1
        return stream
    }

    func start() async throws {
        starts += 1
        await gate?.pass()
        if let refusal { throw refusal }
        set(
            .recording(key: Fixtures.key("meetings", "now"), since: StartFixtures.now, hearing: .everyone, warning: nil)
        )
    }

    func stop(writeNotes: Bool) async {
        stops += 1
        set(.idle)
    }

    func retryNotes(_ key: NoteKey) async throws {}

    func set(_ new: LiveRecordingStatus) {
        current = new
        for continuation in continuations { continuation.yield(new) }
    }

    /// What the meetings plugin does when it is switched off: `.idle`, then every stream ends. The same object serves
    /// the next activation.
    func detach() {
        set(.idle)
        for continuation in continuations { continuation.finish() }
        continuations = []
    }

    /// What the meetings plugin's record command does: the same press ends a recording that runs.
    var toggleCommand: CommandInfo {
        CommandInfo(
            title: LocalizedStringResource("Record Meeting / Stop Recording"),
            run: { [self] in
                Task {
                    if case .idle = current { try? await start() } else { await stop(writeNotes: true) }
                }
            })
    }
}

/// A workspace that only remembers what it was asked to open.
@MainActor
final class OpenedPages: WorkspaceClient {
    private(set) var urls: [URL] = []
    var opened: LintelTestSupport.CountLatch?

    nonisolated init() {}
    var frontmostApplicationPID: pid_t? { nil }
    func open(_ url: URL) async throws {
        urls.append(url)
        opened?.increment()
    }
    func revealInFinder(_ urls: [URL]) {}
}

@MainActor
@Suite("Start: Record a meeting")
struct StartRecordingTests {
    private final class Announced {
        var sentences: [String] = []
    }

    private func recording(_ recorder: StartFakeRecorder, _ announced: Announced = Announced()) -> StartRecording {
        StartRecording(recorder: { recorder }, announce: { announced.sentences.append($0) }, isOnScreen: { true })
    }

    @Test(arguments: [true, false])
    func aRefusalIsSaidByStartOnlyWhileItsRowIsOnScreen(onScreen: Bool) async {
        let recorder = StartFakeRecorder()
        recorder.refusal = LiveRecordingFailure.noAudioInput
        let recording = StartRecording(recorder: { recorder }, announce: { _ in }, isOnScreen: { onScreen })
        recording.press()
        await recording.attempt?.value
        #expect(recorder.windowSays == [onScreen])
        #expect(recording.failure == (onScreen ? .noAudioInput : nil), "what the pill says is not said twice")
    }

    @Test func theFirstDaysMeetingRowMarksWhereTheRefusalIs() async {
        let recorder = StartFakeRecorder()
        recorder.refusal = LiveRecordingFailure.noAudioInput
        let recording = StartRecording(recorder: { recorder }, announce: { _ in })
        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 800, height: 600), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(
            rootView: StartFirstDay(
                features: [.meeting], isNarrow: false, dictationShortcut: nil, meetingCommand: nil,
                recording: recording, openSettings: {}, voice: StartVoiceRecording()))
        window.contentView?.layoutSubtreeIfNeeded()
        defer {
            window.contentView = nil
            window.close()
        }
        #expect(recording.place.view?.window === window)
        // The window was never shown, so the pill has to say it.
        recording.press()
        await recording.attempt?.value
        #expect(recorder.windowSays == [false])
        #expect(recording.failure == nil)
    }

    @Test func twoPressesStartOnceAndNeverStop() async {
        let recorder = StartFakeRecorder()
        let recording = recording(recorder)
        recording.press()
        await recording.attempt?.value
        recording.press()
        await recording.attempt?.value
        #expect(recorder.starts == 1)
        #expect(recorder.stops == 0)
        #expect(recording.isBusy)
    }

    @Test func aPressWhileOneStartsDoesNothing() async {
        let recorder = StartFakeRecorder()
        let gate = Gate()
        gate.hold()
        recorder.gate = gate
        let recording = recording(recorder)
        recording.press()
        await gate.held.wait()
        #expect(recording.isBusy)
        let first = recording.attempt
        recording.press()
        gate.release()
        await first?.value
        await recording.attempt?.value
        #expect(recorder.starts == 1)
        #expect(recorder.stops == 0)
    }

    /// Started with the shortcut while Start is on screen: the row is off and a press changes nothing.
    @Test func aRunningRecordingIsLeftAlone() async {
        let recorder = StartFakeRecorder()
        recorder.set(
            .recording(key: Fixtures.key("meetings", "m"), since: StartFixtures.now, hearing: .everyone, warning: nil))
        let recording = recording(recorder)
        let following = Task { await recording.follow() }
        defer { following.cancel() }
        #expect(await waitForObserved("the recorder's status") { recording.isBusy })
        recording.press()
        await recording.attempt?.value
        #expect(recorder.starts == 0)
        #expect(recorder.stops == 0)

        recorder.set(.idle)
        #expect(await waitForObserved("the row comes back") { !recording.isBusy })
    }

    @Test func aRefusedStartIsShownAndAnnounced() async {
        let recorder = StartFakeRecorder()
        recorder.refusal = LiveRecordingFailure.microphoneDenied
        let announced = Announced()
        let recording = recording(recorder, announced)
        recording.press()
        await recording.attempt?.value
        #expect(recording.failure == .microphoneDenied)
        #expect(announced.sentences == ["Microphone not allowed"])
        // The row works again, and the next press takes the old sentence away.
        #expect(!recording.isBusy)
        recorder.refusal = nil
        recording.press()
        await recording.attempt?.value
        #expect(recording.failure == nil)
    }

    @Test func anyOtherErrorSaysThatItCouldNotStart() async {
        struct Broken: Error {}
        let recorder = StartFakeRecorder()
        recorder.refusal = Broken()
        let announced = Announced()
        let recording = recording(recorder, announced)
        recording.press()
        await recording.attempt?.value
        #expect(recording.failure == .other)
        #expect(announced.sentences == ["The recording could not start"])
    }

    /// Where the sidebar's Record button can send a refusal, Start can too.
    @Test func aRefusalWithAFixLeadsThere() async {
        var models = 0
        var pages: [String] = []
        let recorder = StartFakeRecorder()
        let recording = StartRecording(
            recorder: { recorder }, announce: { _ in }, openModels: { models += 1 },
            openURL: { pages.append($0.absoluteString) }, isOnScreen: { true })

        recorder.refusal = LiveRecordingFailure.modelMissing
        recording.press()
        await recording.attempt?.value
        recording.fixFailure()
        #expect(models == 1)
        #expect(pages.isEmpty)
        #expect(recording.failure == nil)

        recorder.refusal = LiveRecordingFailure.microphoneDenied
        recording.press()
        await recording.attempt?.value
        recording.fixFailure()
        #expect(pages == ["x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"])
        #expect(models == 1)
        #expect(recording.failure == nil)
    }

    @Test func aRefusalWithoutAFixStaysUnderTheRow() async {
        var went = 0
        let recorder = StartFakeRecorder()
        let recording = StartRecording(
            recorder: { recorder }, announce: { _ in }, openModels: { went += 1 }, openURL: { _ in went += 1 },
            isOnScreen: { true })
        recorder.refusal = LiveRecordingFailure.lowDisk
        recording.press()
        await recording.attempt?.value
        #expect(StartRecording.fix(.lowDisk) == nil)
        recording.fixFailure()
        #expect(went == 0)
        #expect(recording.failure == .lowDisk)
    }

    /// The fixes go through what the context already has.
    @Test func thePluginLeadsThroughTheContext() async {
        var models: [String?] = []
        let workspace = OpenedPages()
        let opened = LintelTestSupport.CountLatch()
        workspace.opened = opened
        let recorder = StartFakeRecorder()
        let plugin = NotesPlugin(
            context: makeStartContext(
                recorder: { recorder }, openModels: { models.append($0) }, workspace: workspace))

        // The plugin's own row is on no screen here, so the refusal is put under it.
        plugin.startRecording.preview(failure: .modelMissing)
        plugin.startRecording.fixFailure()
        #expect(models == [nil])

        plugin.startRecording.preview(failure: .microphoneDenied)
        plugin.startRecording.fixFailure()
        #expect(await opened.wait(atLeast: 1))
        #expect(workspace.urls.map(\.absoluteString).first?.hasSuffix("Privacy_Microphone") == true)
    }

    /// The user ended it (the pill's cancel): nothing to say.
    @Test func aCancelledStartSaysNothing() async {
        let recorder = StartFakeRecorder()
        recorder.refusal = CancellationError()
        let announced = Announced()
        let recording = recording(recorder, announced)
        recording.press()
        await recording.attempt?.value
        #expect(recording.failure == nil)
        #expect(announced.sentences.isEmpty)
        #expect(!recording.isBusy)
    }

    /// What the shell hands out right now, and the signal that it may have changed.
    private final class Shell {
        var recorder: StartFakeRecorder?
        /// How often the recorder was asked for.
        private(set) var asked = 0
        let changes: AsyncStream<Void>
        private let changed: AsyncStream<Void>.Continuation

        init() { (changes, changed) = AsyncStream.makeStream(of: Void.self) }

        func signal() { changed.yield() }

        @MainActor func recording(_ announced: Announced = Announced()) -> StartRecording {
            let changes = changes
            return StartRecording(
                recorder: { [self] in
                    asked += 1
                    return recorder
                }, changes: { changes },
                announce: { announced.sentences.append($0) }, isOnScreen: { true })
        }
    }

    private func running(_ id: String) -> LiveRecordingStatus {
        .recording(key: Fixtures.key("meetings", id), since: StartFixtures.now, hearing: .everyone, warning: nil)
    }

    /// At app launch the window may be open before Meetings runs.
    @Test func aRecorderThatComesUpLaterIsFollowed() async {
        let shell = Shell()
        let recording = shell.recording()
        let began = LintelTestSupport.CountLatch()
        let following = Task { await recording.follow { began.increment() } }
        defer { following.cancel() }
        #expect(await pollUntil("Start looked for a recorder") { shell.asked > 0 })
        #expect(!recording.isAvailable)

        let recorder = StartFakeRecorder()
        shell.recorder = recorder
        shell.signal()
        recorder.set(running("m"))
        #expect(
            await waitForObserved("the running recording") {
                recording.isAvailable && recording.isBusy
            })
        #expect(await began.wait(atLeast: 1))
    }

    @Test func aRecorderSwitchedOffAndOnAgainIsFollowedAnew() async {
        let shell = Shell()
        let recorder = StartFakeRecorder()
        recorder.set(running("m"))
        shell.recorder = recorder
        let recording = shell.recording()
        let began = LintelTestSupport.CountLatch()
        let following = Task { await recording.follow { began.increment() } }
        defer { following.cancel() }
        #expect(await waitForObserved("the running recording") { recording.isBusy })

        shell.recorder = nil
        recorder.detach()
        shell.signal()
        #expect(
            await waitForObserved("Meetings off") {
                !recording.isAvailable && !recording.isBusy
            })

        shell.recorder = recorder
        shell.signal()
        recorder.set(running("n"))
        #expect(await waitForObserved("the next recording") { recording.isBusy })
        #expect(await began.wait(atLeast: 2))
    }

    /// A warning, or less of the call heard, is the same recording: nothing is read for it.
    @Test func aWarningOfTheSameRecordingReadsNothing() async {
        let recorder = StartFakeRecorder()
        recorder.set(running("m"))
        let recording = recording(recorder)
        var began = 0
        let following = Task { await recording.follow { began += 1 } }
        defer { following.cancel() }
        #expect(await waitForObserved("the running recording") { recording.isBusy })
        recorder.set(
            .recording(
                key: Fixtures.key("meetings", "m"), since: StartFixtures.now, hearing: .microphoneOnly,
                warning: .silence))
        // Statuses arrive in order, so once the end is applied the warning has been dealt with.
        recorder.set(.idle)
        #expect(await waitForObserved("the end") { !recording.isBusy })
        #expect(began == 1)
    }

    /// A change of another plugin subscribes again; the recording that runs is the same one, so nothing is read for it.
    @Test func aChangeElsewhereDoesNotReadTheSameRecordingAgain() async {
        let shell = Shell()
        let recorder = StartFakeRecorder()
        recorder.set(running("m"))
        shell.recorder = recorder
        let recording = shell.recording()
        var began = 0
        let following = Task { await recording.follow { began += 1 } }
        defer { following.cancel() }
        #expect(await waitForObserved("the running recording") { recording.isBusy })

        shell.signal()
        #expect(await pollUntil("subscribed again") { recorder.subscriptions == 2 })
        // Statuses arrive in order, so once the end is applied the replayed recording has been dealt with.
        recorder.set(.idle)
        #expect(await waitForObserved("the end") { !recording.isBusy })
        #expect(began == 1)
    }

    /// Switched off while a start waits: it fails, and there is no row left to say it under.
    @Test func aRecorderThatWentAwaySaysNothing() async {
        let shell = Shell()
        let recorder = StartFakeRecorder()
        let gate = Gate()
        gate.hold()
        recorder.gate = gate
        recorder.refusal = LiveRecordingFailure.other
        shell.recorder = recorder
        let announced = Announced()
        let recording = shell.recording(announced)
        recording.press()
        await gate.held.wait()
        shell.recorder = nil
        gate.release()
        await recording.attempt?.value
        #expect(recording.failure == nil)
        #expect(announced.sentences.isEmpty)
    }

    /// The first day starts through the recorder; the meetings command (which also stops) only gives the shortcut.
    @Test func thePluginStartsThroughTheRecorder() async {
        let recorder = StartFakeRecorder()
        var commandRuns = 0
        let command = CommandInfo(
            title: LocalizedStringResource("Record Meeting / Stop Recording"), run: { commandRuns += 1 })
        let plugin = NotesPlugin(context: makeStartContext(commands: [command], recorder: { recorder }))
        plugin.startRecording.press()
        await plugin.startRecording.attempt?.value
        #expect(recorder.starts == 1)
        #expect(commandRuns == 0)
    }

    /// The plugin hands the row the shell's signal, so a Meetings that starts later is found.
    @Test func thePluginFollowsTheSignalOfTheShell() async {
        let shell = Shell()
        let changes = shell.changes
        let plugin = NotesPlugin(
            context: makeStartContext(recorder: { shell.recorder }, sourcesChanged: { changes }))
        let following = Task { await plugin.startRecording.follow() }
        defer { following.cancel() }
        let recorder = StartFakeRecorder()
        recorder.set(running("m"))
        for _ in 0..<20 { await Task.yield() }
        shell.recorder = recorder
        shell.signal()
        #expect(await waitForObserved("the running recording") { plugin.startRecording.isBusy })
    }
}
