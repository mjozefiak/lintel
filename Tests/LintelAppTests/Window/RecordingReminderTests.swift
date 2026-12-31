import LintelKit
import LintelTestSupport
import Testing

@testable import LintelApp
@testable import MeetingsPlugin
@testable import NotesPlugin

/// "Tell the participants you are recording" (LIN-145): the recording panel takes it over from the pill only for a
/// start made in the window or with the user in it, decided once when the recording runs; else the pill reminds for
/// its whole 8 s, whatever is done with the window then.
@Suite(.timeLimit(.minutes(5))) struct RecordingReminderTests {
    typealias Rig = RefusalSpeakerTests.Rig
    typealias Path = RefusalSpeakerTests.Path

    nonisolated enum Window: Sendable {
        /// The user is in the window, on Notes.
        case onNotes
        /// On Notes and visible, while the keyboard is elsewhere: the search panel, or a strip behind a call.
        case behind
        /// On Notes, its window key, in an app that is not the active one.
        case inactive
        /// The user is in the window, on Start.
        case onStart
        /// Closed, minimised, on another desktop or covered.
        case closed
        /// On Notes with a note across the window or the inbox, so no panel is drawn.
        case noPanelDrawn
        /// Seen at the press, closed before the recording runs.
        case closedDuringStart
    }

    nonisolated struct Row: Sendable, CustomTestStringConvertible {
        var path: Path
        var window: Window
        var pill: Bool

        var testDescription: String { "\(path) \(window) -> \(pill ? "pill" : "panel")" }
    }

    nonisolated static let table: [Row] = [
        Row(path: .command, window: .onNotes, pill: false),
        Row(path: .command, window: .behind, pill: true),
        Row(path: .command, window: .inactive, pill: true),
        Row(path: .command, window: .onStart, pill: true),
        Row(path: .command, window: .closed, pill: true),
        Row(path: .command, window: .noPanelDrawn, pill: true),
        Row(path: .suggestion, window: .onNotes, pill: false),
        Row(path: .suggestion, window: .behind, pill: true),
        Row(path: .suggestion, window: .closed, pill: true),
        Row(path: .sidebar, window: .onNotes, pill: false),
        Row(path: .sidebar, window: .behind, pill: false),
        Row(path: .sidebar, window: .onStart, pill: true),
        Row(path: .sidebar, window: .closedDuringStart, pill: true),
        Row(path: .start, window: .onStart, pill: true),
        Row(path: .start, window: .closedDuringStart, pill: true),
        Row(path: .panel, window: .onNotes, pill: false),
        Row(path: .panel, window: .behind, pill: false),
    ]

    private final class ShellWindowFake {
        var screen: RefusalSpeakerTests.Screen?
        var window = Window.onNotes
        private(set) var asked = 0

        /// As the shell answers: only a closed window comes up, and it does not get the keyboard.
        func showLiveRecording() -> Bool {
            asked += 1
            guard window == .closed else { return false }
            screen?.panel = true
            return true
        }
    }

    private struct Run {
        let rig: Rig
        let clock: TestClock
        let shell: ShellWindowFake

        private static func reminds(_ state: MeetingHUDState) -> Bool {
            if case .recording(let recording) = state { recording.showsConsent } else { false }
        }

        /// The reminder the pill shows now.
        var pillReminds: Bool { rig.pill.states.last.map(Self.reminds) ?? false }
        var pillEverReminded: Bool { rig.pill.states.contains(where: Self.reminds) }

        /// The panel draws its line.
        var panelDraws: Bool {
            guard case .recording = rig.panel.status else { return false }
            return rig.screen.panel && !rig.panel.isElsewhere() && rig.panel.details?.remindsToTellOthers == true
        }

        /// Until the pill's eight seconds are being counted.
        func counting() async {
            await clock.waitForSleepers(1, dueWithin: .seconds(8))
        }

        /// The whole time of the pill, from its start: there through the seventh second, gone after the eighth.
        func expectThePillFor8Seconds() async {
            await waitForObserved("the pill reminds") { pillReminds }
            await counting()
            clock.advance(by: .seconds(7))
            #expect(pillReminds)
            clock.advance(by: .seconds(1))
            await waitForObserved("the pill's time is over") { !pillReminds }
        }

        func end() async {
            rig.following?.cancel()
            await rig.plugin.deactivate()
            rig.env.tearDown()
        }
    }

    /// `opensWindow` `nil`: as the app is built.
    private func start(
        _ path: Path, _ window: Window, reminds: Bool = true, opensWindow: Bool? = true, panelSeen: Bool = true,
        whileStarting: @escaping @MainActor @Sendable (Rig?) -> Void = { _ in }
    ) async throws -> Run {
        let clock = TestClock()
        let shell = ShellWindowFake()
        shell.window = window
        weak var made: Rig?
        let rig = try await Rig(
            reason: nil, clock: clock, opensWindow: opensWindow, panelSeen: panelSeen,
            showLiveRecording: { shell.showLiveRecording() }, whileStarting: { whileStarting(made) })
        made = rig
        shell.screen = rig.screen
        rig.env.settings.setValue(.bool(reminds), forKey: "plugins.meetings.consentReminder")
        switch window {
        case .onNotes: rig.show(.onNotes, for: path)
        case .behind: rig.show(.behind, for: path)
        case .inactive: rig.show(.inactive, for: path)
        case .onStart: rig.show(.onStart, for: path)
        case .closed: rig.screen.close()
        case .noPanelDrawn:
            rig.show(.onNotes, for: path)
            rig.panel.isElsewhere = { true }
        case .closedDuringStart: rig.show(path == .start ? .onStart : .onNotes, for: path)
        }
        try await rig.press(path)
        if window == .closedDuringStart { rig.screen.close() }
        rig.gate.open()
        await waitForObserved("the recording runs") {
            if case .recording? = rig.pill.states.last { !panelSeen || rig.panel.key != nil } else { false }
        }
        return Run(rig: rig, clock: clock, shell: shell)
    }

    @Test(arguments: table)
    func theWindowTakesTheReminderOverOnlyWithTheUserInIt(row: Row) async throws {
        let run = try await start(row.path, row.window)
        if row.pill {
            await run.expectThePillFor8Seconds()
        } else {
            #expect(run.panelDraws)
            run.clock.advance(by: .seconds(8))
            #expect(!run.pillEverReminded)
        }
        #expect(try #require(run.rig.plugin.controller).phase == .recording)
        await run.end()
    }

    /// Decided once: going into the window or closing it later does not cut the pill's time short.
    @Test func goingIntoTheWindowOrClosingItLeavesThePillItsTime() async throws {
        let run = try await start(.command, .behind)
        await waitForObserved("the pill reminds") { run.pillReminds }
        await run.counting()
        run.rig.screen.windowKey = true
        run.clock.advance(by: .seconds(3))
        #expect(run.pillReminds)
        run.rig.screen.close()
        run.clock.advance(by: .seconds(4))
        #expect(run.pillReminds)
        run.clock.advance(by: .seconds(1))
        await waitForObserved("the pill's time is over") { !run.pillReminds }
        await run.end()
    }

    /// A menu-bar app's usual day: no window was made yet. One opened now draws its line beside the pill's.
    @Test func aWindowFirstOpenedDuringTheEightSecondsDoesNotCutThemShort() async throws {
        let run = try await start(.command, .closed, opensWindow: nil, panelSeen: false)
        await waitForObserved("the pill reminds") { run.pillReminds }
        await run.counting()
        run.rig.show(.onNotes, for: .command)
        run.rig.follow()
        await waitForObserved("the panel shows the recording") { run.rig.panel.key != nil }
        #expect(run.pillReminds && run.panelDraws)
        await run.expectThePillFor8Seconds()
        await run.end()
    }

    @Test(arguments: [Path.command, .sidebar], [Window.onNotes, .behind, .closed])
    func aReminderThatIsOffIsShownNowhere(path: Path, window: Window) async throws {
        guard path.isOutsideTheWindow || window != .closed else { return }
        let run = try await start(path, window, reminds: false)
        #expect(!run.pillEverReminded)
        #expect(run.rig.panel.details?.remindsToTellOthers != true)
        #expect(run.shell.asked == 0, "no window comes up for a reminder that is off")
        await run.end()
    }

    @Test func switchedOffWhileTheRecordingStartsItIsNeverShown() async throws {
        let run = try await start(.command, .closed) { rig in
            rig?.env.settings.setValue(.bool(false), forKey: "plugins.meetings.consentReminder")
        }
        run.clock.advance(by: .seconds(8))
        #expect(!run.pillEverReminded)
        await run.end()
    }

    @Test func switchedOffWhileThePillRemindsTheLineStillGoesOut() async throws {
        let run = try await start(.command, .closed)
        await waitForObserved("the pill reminds") { run.pillReminds }
        run.rig.env.settings.setValue(.bool(false), forKey: "plugins.meetings.consentReminder")
        await run.expectThePillFor8Seconds()
        await run.end()
    }

    /// As built (`MeetingsPlugin.opensWindowForRecording` off): no window comes up.
    @Test(arguments: [Path.command, .suggestion])
    func asBuiltThePillRemindsAtOnceWithTheWindowClosed(path: Path) async throws {
        let run = try await start(path, .closed, opensWindow: nil)
        await run.expectThePillFor8Seconds()
        #expect(run.shell.asked == 0)
        #expect(!run.rig.screen.panel, "nothing came up")
        await run.end()
    }

    @Test(arguments: [Path.command, .suggestion])
    func asBuiltTheWindowTheUserIsInReminds(path: Path) async throws {
        let run = try await start(path, .onNotes, opensWindow: nil)
        #expect(!run.pillEverReminded && run.panelDraws)
        #expect(run.shell.asked == 0)
        await run.end()
    }
}
