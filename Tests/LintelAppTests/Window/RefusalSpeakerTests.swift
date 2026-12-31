import Foundation
import LintelKit
import LintelSpeech
import LintelTestSupport
import Observation
import Testing

@testable import LintelApp
@testable import MeetingsPlugin
@testable import NotesPlugin

/// Who says that a recording did not start (LIN-145): exactly one of the recording panel, the control that was
/// pressed and the pill, for every way to start and every state of the window. The plugin, its recorder and
/// controller and the three window models are the real ones; nothing is captured or drawn.
@Suite(.timeLimit(.minutes(5))) struct RefusalSpeakerTests {
    /// The shortcut and the menu both run the record command.
    nonisolated enum Path: Sendable {
        case command, suggestion, sidebar, start, panel

        var isOutsideTheWindow: Bool { self == .command || self == .suggestion }
    }

    nonisolated enum Window: Sendable {
        /// The window shows the Notes section, with the sidebar.
        case onNotes
        /// The window shows Start, with the sidebar.
        case onStart
        /// On Notes and visible, while the keyboard is elsewhere: the search panel, or a strip behind a call.
        case behind
        /// On Notes, its window key, in an app that is not the active one.
        case inactive
        /// Closed, minimised, on another desktop or covered.
        case notVisible
        /// Seen at the press, gone before the answer.
        case closedDuringStart
    }

    nonisolated enum Speaker: Sendable { case panel, sidebar, start, pill }

    nonisolated enum Reason: CaseIterable, Sendable {
        /// Known before anything is asked.
        case noSpeechModel
        /// Known after the system's microphone prompt.
        case microphoneRefused
        /// The same with call audio on, where the pill would offer to record the others only.
        case microphoneRefusedWithCallAudio
    }

    nonisolated struct Row: Sendable, CustomTestStringConvertible {
        var path: Path
        var window: Window
        var speaker: Speaker

        var testDescription: String { "\(path) \(window) -> \(speaker)" }
    }

    nonisolated static let table: [Row] = [
        Row(path: .command, window: .onNotes, speaker: .panel),
        Row(path: .command, window: .behind, speaker: .pill),
        Row(path: .command, window: .inactive, speaker: .pill),
        Row(path: .command, window: .onStart, speaker: .pill),
        Row(path: .command, window: .notVisible, speaker: .pill),
        Row(path: .command, window: .closedDuringStart, speaker: .pill),
        Row(path: .suggestion, window: .onNotes, speaker: .panel),
        Row(path: .suggestion, window: .behind, speaker: .pill),
        Row(path: .suggestion, window: .inactive, speaker: .pill),
        Row(path: .suggestion, window: .onStart, speaker: .pill),
        Row(path: .suggestion, window: .notVisible, speaker: .pill),
        Row(path: .suggestion, window: .closedDuringStart, speaker: .pill),
        Row(path: .sidebar, window: .onNotes, speaker: .panel),
        Row(path: .sidebar, window: .behind, speaker: .panel),
        Row(path: .sidebar, window: .onStart, speaker: .sidebar),
        Row(path: .sidebar, window: .closedDuringStart, speaker: .pill),
        Row(path: .start, window: .onStart, speaker: .start),
        Row(path: .start, window: .closedDuringStart, speaker: .pill),
        Row(path: .panel, window: .onNotes, speaker: .panel),
        Row(path: .panel, window: .behind, speaker: .panel),
        Row(path: .panel, window: .closedDuringStart, speaker: .pill),
    ]

    @Test(arguments: table, Reason.allCases)
    func exactlyOnePlaceSaysIt(row: Row, reason: Reason) async throws {
        let rig = try await Rig(reason: reason)
        defer { rig.env.tearDown() }
        rig.show(row.window, for: row.path)

        try await rig.press(row.path)
        if row.window == .closedDuringStart { rig.screen.close() }
        rig.gate.open()

        await waitForObserved("somebody says it") { !rig.speakers.isEmpty }
        await rig.settle()

        // The refused microphone with the call still recordable is a question the pill asks: see below.
        let isPillsQuestion = row.path.isOutsideTheWindow && reason == .microphoneRefusedWithCallAudio
        #expect(rig.speakers == [isPillsQuestion ? .pill : row.speaker])
        rig.following?.cancel()
        await rig.plugin.deactivate()
    }

    nonisolated static let outsideStarts: [(Path, Window)] = [
        (.command, .onNotes), (.command, .behind), (.command, .onStart), (.command, .notVisible),
        (.suggestion, .onNotes), (.suggestion, .behind), (.suggestion, .onStart), (.suggestion, .notVisible),
    ]

    @Test(arguments: outsideStarts)
    func theOfferToRecordTheOthersIsThePillsAlone(path: Path, window: Window) async throws {
        let rig = try await Rig(reason: .microphoneRefusedWithCallAudio)
        defer { rig.env.tearDown() }
        rig.show(window, for: path)
        // What the panel said of an earlier attempt, to see it go.
        _ = rig.panel.takesRefusal(.lowDisk, fromWindow: true)

        try await rig.press(path)
        rig.gate.open()

        await waitForObserved("the pill asks") { rig.pill.saidARefusal }
        #expect(rig.pill.states.last == .problem(.microphoneDenied(offersSystemOnly: true)))
        await rig.settle()
        #expect(rig.speakers == [.pill])

        // Nobody answers for 20 s (the pill hides by itself), then "✕": neither leaves a sentence in the window.
        #expect(rig.pill.states.last?.hidesAfter(assisted: false) == .seconds(20))
        try #require(rig.plugin.controller).perform(.dismiss)
        await rig.settle()
        #expect(rig.panel.failure == nil && rig.sidebar.failure == nil && rig.start.failure == nil)
        rig.following?.cancel()
        await rig.plugin.deactivate()
    }

    @Test func onlyTheOthersRecordsWithoutTheMicrophoneAndThePanelShowsIt() async throws {
        let rig = try await Rig(reason: .microphoneRefusedWithCallAudio)
        defer { rig.env.tearDown() }
        rig.show(.onNotes, for: .command)

        try await rig.press(.command)
        rig.gate.open()
        await waitForObserved("the pill asks") { rig.pill.saidARefusal }
        try #require(rig.plugin.controller).perform(.recordSystemAudioOnly)

        await waitForObserved("the panel shows the recording") { rig.panel.key != nil }
        #expect(rig.panel.content?.recording != nil)
        #expect(rig.panel.failure == nil)
        guard case .recording(_, _, let hearing, _) = rig.panel.status else {
            Issue.record("not recording: \(rig.panel.status)")
            return
        }
        #expect(hearing == .callOnly)
        rig.following?.cancel()
        await rig.plugin.deactivate()
    }

    /// A refusal that moved no status (no speech model) leaves nothing for the next attempt.
    @Test func aRefusalOfAnEarlierAttemptDoesNotComeBack() async throws {
        let held = Latch()
        let rig = try await Rig(
            reason: .noSpeechModel, whileStarting: { await held.wait("the test lets the session start") })
        defer { rig.env.tearDown() }
        rig.show(.onNotes, for: .command)
        try await rig.press(.command)
        rig.gate.open()
        await waitForObserved("the panel says it") { rig.panel.failure != nil }
        #expect(!rig.pill.saidARefusal)

        rig.screen.speechModelMissing = false
        try await rig.press(.command)
        await waitForObserved("the next attempt is starting") { rig.panel.status == .starting }
        // The command again: the user ends it.
        try await rig.press(.command)
        held.open()
        await rig.settle()

        #expect(rig.panel.failure == nil)
        rig.following?.cancel()
        await rig.plugin.deactivate()
    }

    /// A recording that captures nothing: it writes the meeting's row, which is what a start waits for.
    nonisolated struct RowOnlySession: RecordingSession {
        let request: MeetingSessionRequest
        let events: AsyncStream<MeetingSessionEvent>
        private let continuation: AsyncStream<MeetingSessionEvent>.Continuation
        private let whileStarting: @MainActor @Sendable () async -> Void

        init(
            _ request: MeetingSessionRequest,
            whileStarting: @escaping @MainActor @Sendable () async -> Void = {}
        ) {
            self.request = request
            self.whileStarting = whileStarting
            (events, continuation) = AsyncStream.makeStream(of: MeetingSessionEvent.self)
        }

        func start() async throws -> Int64 {
            await whileStarting()
            return try request.store.insertMeeting(uuid: "row-only", startedAt: Date(), speechModelID: request.modelID)
        }

        func finish() async -> MeetingSessionOutcome {
            let outcome = MeetingSessionOutcome(result: .discarded, meetingID: nil)
            continuation.yield(.finished(outcome))
            continuation.finish()
            return outcome
        }
    }

    // MARK: Rig

    /// Which of the window's places can be seen at this moment, and whether the user is in the window.
    final class Screen {
        var panel = false
        var sidebar = false
        var start = false
        var appActive = false
        var windowKey = false
        var speechModelMissing = false

        func close() {
            panel = false
            sidebar = false
            start = false
            windowKey = false
        }
    }

    @Observable final class Pill: HUDPresenter {
        private(set) var states: [MeetingHUDState] = []
        func show(_ state: MeetingHUDState) { states.append(state) }
        func hide() {}
        func dismissMessage() {}

        var saidARefusal: Bool {
            states.contains { if case .problem = $0 { true } else { false } }
        }
    }

    struct Prompt: MicrophoneAuthorizer {
        let grants: Bool
        func status() -> MicrophoneAccess { .notDetermined }
        func requestAccess() async -> Bool { grants }
    }

    final class Rig {
        let env: TestEnvironment
        let plugin: MeetingsPlugin
        let pill = Pill()
        let screen = Screen()
        /// Holds the answer until the test has changed what can be seen.
        let gate = Latch()
        private(set) var sidebar: SidebarRecorderModel!
        private(set) var start: StartRecording!
        private(set) var panel: RecordingPanelModel!
        private(set) var following: Task<Void, Never>?

        /// `reason` `nil`: nothing stands in the way and the recording runs.
        init(
            reason: Reason?, clock: TestClock? = nil, opensWindow: Bool? = nil, panelSeen: Bool = true,
            showLiveRecording: @escaping @MainActor @Sendable () -> Bool = { false },
            whileStarting: @escaping @MainActor @Sendable () async -> Void = {}
        ) async throws {
            env = try TestEnvironment()
            if reason == .microphoneRefused {
                env.settings.setValue(.bool(false), forKey: "plugins.meetings.systemAudio")
            }
            plugin = MeetingsPlugin(
                context: env.environment.makeContext(
                    for: MeetingsPlugin.manifest, showLiveRecording: showLiveRecording))
            if let opensWindow { plugin.opensWindow = opensWindow }
            let pill = pill
            let gate = gate
            let screen = screen
            screen.speechModelMissing = reason == .noSpeechModel
            plugin.adjustControllerDependencies = { dependencies in
                dependencies.hud = pill
                dependencies.authorizer = Prompt(grants: reason == nil || reason == .noSpeechModel)
                dependencies.makeSession = { RowOnlySession($0, whileStarting: whileStarting) }
                if let clock {
                    dependencies.clock = clock
                    // Only the reminder's sleeps come due while a test ticks.
                    dependencies.silentMicrophoneAfter = .seconds(1000)
                    dependencies.silentSystemAfter = .seconds(1000)
                }
                dependencies.speechModel = {
                    await gate.wait("the test lets the start go on")
                    return screen.speechModelMissing
                        ? .missing : .ready(modelID: "parakeet-ultra", folder: TestDirectory.root)
                }
            }
            try await plugin.activate()
            let plugin = plugin
            sidebar = SidebarRecorderModel(
                recorder: { plugin.liveRecorder }, announce: { _ in }, isOnScreen: { screen.sidebar })
            sidebar.refresh()
            start = StartRecording(
                recorder: { plugin.liveRecorder }, announce: { _ in }, isOnScreen: { screen.start })
            panel = RecordingPanelModel(
                recorder: { plugin.liveRecorder }, changes: { AsyncStream { $0.finish() } }, openModels: {},
                openURL: { _ in }, now: { Date() })
            panel.isOnScreen = { screen.panel }
            panel.isAppActive = { screen.appActive }
            panel.isWindowKey = { screen.windowKey }
            panel.isTyping = { false }
            panel.announce = { _ in }
            guard panelSeen else { return }
            follow()
            let following = panel!
            await waitForObserved("the panel follows the recorder") { following.details != nil }
        }

        /// What the panel's view does once it is on screen; before that the recorder knows of no panel.
        func follow() {
            let panel = panel!
            following = Task { await panel.follow() }
        }

        func show(_ window: Window, for path: Path) {
            screen.appActive = window != .inactive
            screen.windowKey = window != .behind
            switch window {
            case .onNotes, .behind, .inactive: (screen.panel, screen.sidebar, screen.start) = (true, true, false)
            case .onStart: (screen.panel, screen.sidebar, screen.start) = (false, true, true)
            case .notVisible: screen.close()
            // Where the press is made from.
            case .closedDuringStart: show(path == .start ? .onStart : .onNotes, for: path)
            }
        }

        func press(_ path: Path) async throws {
            switch path {
            case .command: await (try #require(plugin.commands.first { $0.id == "meetings.record" })).run()
            case .suggestion: try #require(plugin.controller).start(fromSuggestionOf: "us.zoom.xos")
            case .sidebar: sidebar.press()
            case .start: start.press()
            case .panel: panel.perform(.tryAgain)
            }
        }

        /// Everything the press set off has had its turn.
        func settle() async {
            await sidebar.attempt?.value
            await start.attempt?.value
            await panel.attempt?.value
            await waitForObserved("the panel has the recorder's last word") {
                panel.status == plugin.liveRecorderAdapter.currentStatus
            }
            for _ in 0..<20 { await Task.yield() }
        }

        /// Every place that says the refusal now.
        var speakers: [Speaker] {
            var found: [Speaker] = []
            if panel.failure != nil { found.append(.panel) }
            if sidebar.failure != nil { found.append(.sidebar) }
            if start.failure != nil { found.append(.start) }
            if pill.saidARefusal { found.append(.pill) }
            return found
        }
    }
}
