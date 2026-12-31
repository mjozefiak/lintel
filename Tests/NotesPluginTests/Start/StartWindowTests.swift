import AppKit
import LintelKit
import LintelTestSupport
import LintelTestWindows
import SwiftUI
import Testing

@testable import NotesPlugin

/// The main window is only ordered out when it is closed: SwiftUI ends no `.task` and calls no `onDisappear`, so
/// Start has to stop its own clock and reads, and read again when the window comes back.
@MainActor
@Suite("Start: a window that is not on screen")
struct StartWindowTests {
    @Test func nothingRunsWhileTheWindowIsClosedAndOpeningReadsAgain() async throws {
        let meetings = ScriptedNoteSource("meetings", items: [StartFixtures.meeting("a", secondsAgo: 3_600)])
        let clock = ManualClock()
        defer { clock.finish() }
        let library = NoteLibrary(box: SourceBox([meetings]))
        let workspace = NotesWorkspaceModel(
            environment: NotesWorkspaceModel.Environment(
                library: library, pasteboard: RecordingPasteboard(), saver: ScriptedSaver(),
                sourceSetChanges: { AsyncStream { _ in } }))
        let model = StartModel(
            environment: StartModel.Environment(
                library: library, sourceSetChanges: { AsyncStream { _ in } }, now: { StartFixtures.now },
                calendar: StartFixtures.calendar, locale: Locale(identifier: "en_US"), clock: clock))
        let view = StartView(
            model: model, workspace: workspace, recording: StartRecording(recorder: { nil }), host: StartHost())

        // Off every screen and borderless, so a test run never shows it.
        let window = OffScreenWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 800, height: 600), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        defer {
            window.contentView = nil
            window.close()
        }
        window.show()
        #expect(
            await pollUntil("the first read and the clock") {
                model.meetings.titles == ["a"] && clock.sleeperCount == 1 && workspace.explorer.counts.all == 1
            })

        // What closing the main window does (`isReleasedWhenClosed = false`).
        window.orderOut(nil)
        // No clock, and nobody left who listens to the source: a change from here on can reach no read.
        #expect(
            await pollUntil("the clock stops and nobody listens") {
                clock.sleeperCount == 0 && meetings.changeStreams == 0
            })
        meetings.items += [StartFixtures.meeting("b", secondsAgo: 1_800)]
        meetings.signalChange()
        #expect(model.meetings.titles == ["a"])

        window.show()
        #expect(
            await pollUntil("it reads again and the clock runs") {
                model.meetings.titles == ["a", "b"] && clock.sleeperCount == 1 && workspace.explorer.counts.all == 2
            })
    }

    /// The meetings plugin signals no change when a recording starts, only when it ends: without its own read
    /// Start would call a recording's whole length the first day.
    @Test func aRecordingThatStartsIsReadWithoutAChangeSignal() async throws {
        let meetings = ScriptedNoteSource("meetings", items: [])
        let clock = ManualClock()
        defer { clock.finish() }
        let library = NoteLibrary(box: SourceBox([meetings]))
        let workspace = NotesWorkspaceModel(
            environment: NotesWorkspaceModel.Environment(
                library: library, pasteboard: RecordingPasteboard(), saver: ScriptedSaver(),
                sourceSetChanges: { AsyncStream { _ in } }))
        let model = StartModel(
            environment: StartModel.Environment(
                library: library, sourceSetChanges: { AsyncStream { _ in } }, now: { StartFixtures.now },
                calendar: StartFixtures.calendar, locale: Locale(identifier: "en_US"), clock: clock))
        let recorder = StartFakeRecorder()
        let view = StartView(
            model: model, workspace: workspace, recording: StartRecording(recorder: { recorder }), host: StartHost())
        let window = OffScreenWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 800, height: 600), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        defer {
            window.contentView = nil
            window.close()
        }
        window.show()
        #expect(await pollUntil("the first day") { model.isFirstDay })

        // As the recorder does it: the meeting's row is there when the status says it records; nothing is signalled.
        meetings.items = [StartFixtures.meeting("a", secondsAgo: 0)]
        let key = Fixtures.key("meetings", "a")
        recorder.set(.recording(key: key, since: StartFixtures.now, hearing: .everyone, warning: nil))
        #expect(
            await pollUntil("the running meeting") {
                !model.isFirstDay && model.meetings.titles == ["a"]
            })
    }
}
