import AppKit
import LintelKit
import LintelTestSupport
import LintelTestWindows
import SwiftUI
import Testing

@testable import NotesPlugin

private let information =
    "New: Lintel finds actions after meetings. Claude writes your notes, so the transcript of each new meeting goes "
    + "to Anthropic once more to find them. You can turn this off in Settings."

/// A window whose cover the test sets and tells of, as AppKit does. Off every screen, AppKit's own answer would be
/// that it is covered.
private final class CoverableWindow: OffScreenWindow {
    private var isCovered = false

    override var occlusionState: NSWindow.OcclusionState { isCovered ? [] : [.visible] }

    func cover(_ covered: Bool) {
        isCovered = covered
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: self)
    }
}

/// The information that Claude looks for actions too (owner decision of 2026-12-28): on Start and above the notes
/// list, counted as shown only in a window the user could see, closed for good by its ✕.
@MainActor
@Suite("Notes: the information about the actions", .timeLimit(.minutes(1)))
struct ActionsNewsBarTests {
    private final class Routes { var all: [WorkspaceRoute] = [] }

    private func workspace(
        _ source: ScriptedActionSource, routes: Routes = Routes(), notes: [any NoteSource] = []
    ) -> NotesWorkspaceModel {
        var environment = NotesWorkspaceModel.Environment(
            library: NoteLibrary(box: SourceBox(notes)), pasteboard: RecordingPasteboard(), saver: ScriptedSaver(),
            sourceSetChanges: { AsyncStream { _ in } }, now: { Fixtures.epoch })
        environment.actionSources = { [source] }
        environment.openRoute = { route in
            routes.all.append(route)
            return true
        }
        return NotesWorkspaceModel(environment: environment)
    }

    @Test("it stands on Start and above the list, not in the full window and not over the inbox")
    func whereItStands() async {
        let source = ScriptedActionSource()
        source.notice = .anthropic
        let model = workspace(source)
        #expect(model.startStrips.isEmpty && model.explorerStrips.isEmpty)

        await model.actions.readSearchNotice()

        #expect(model.startStrips.map(\.text) == [information])
        #expect(model.explorerStrips.map(\.text) == [information])
        #expect(model.explorerStrips.first?.actions.map(\.title) == ["Settings"])
        #expect(model.explorerStrips.first?.isDismissible == true)
        #expect(!model.strips.contains { $0.text == information }, "the full window's bar")
        model.showInbox()
        #expect(model.explorerStrips.isEmpty)
        #expect(source.calls.isEmpty, "reading it is not showing it")
    }

    @Test("Settings opens the actions' card and leaves it; ✕ closes it for good")
    func itsTwoClicks() async throws {
        let source = ScriptedActionSource()
        source.notice = .anthropic
        let routes = Routes()
        let model = workspace(source, routes: routes)
        await model.actions.readSearchNotice()

        let strip = try #require(model.explorerStrips.first)
        await model.perform(try #require(strip.actions.first?.id))
        #expect(routes.all == [.showActionsSettings("meetings")])
        #expect(!model.explorerStrips.isEmpty)
        #expect(source.calls.isEmpty)

        model.dismissStrip(strip.id)
        #expect(model.explorerStrips.isEmpty && model.startStrips.isEmpty, "at once")
        await source.dismissed.wait(atLeast: 1)
        #expect(source.calls == [.dismissSearchNotice])
        await model.actions.readSearchNotice()
        #expect(model.explorerStrips.isEmpty)
    }

    enum Screen: CaseIterable { case list, start }

    @Test(
        "a screen that only exists shows nothing; in a window that is shown it does, hidden content too",
        arguments: Screen.allCases)
    func countsOnlyOnScreen(screen: Screen) async {
        await inWindow(screen) { window, source in
            #expect(!source.calls.contains(.searchNoticeWasShown))

            window.show()

            #expect(await pollUntil("the information is told as shown") { wasShown(source) })
        }
    }

    @Test("a wholly covered window does not count, and counts once it is uncovered", arguments: Screen.allCases)
    func countsOnceUncovered(screen: Screen) async {
        await inWindow(screen) { window, source in
            window.cover(true)
            window.show()
            await turns()
            #expect(!wasShown(source), "covered")

            window.cover(false)

            #expect(await pollUntil("the information is told as shown") { wasShown(source) })
        }
    }

    private func wasShown(_ source: ScriptedActionSource) -> Bool { source.calls.contains(.searchNoticeWasShown) }

    private func turns() async {
        for _ in 0..<20 { await Task { @MainActor in }.value }
    }

    /// The screen with the information, content hidden, in a window that is not ordered in yet.
    private func inWindow(_ screen: Screen, _ run: (CoverableWindow, ScriptedActionSource) async -> Void) async {
        let source = ScriptedActionSource()
        source.notice = .anthropic
        let meetings = ScriptedNoteSource("meetings", items: [StartFixtures.meeting("a", secondsAgo: 3_600)])
        let model = workspace(source, notes: [meetings])
        model.hidesContent = true
        // Off every screen and borderless, so a test run never shows it.
        let window = CoverableWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 900, height: 600), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view(screen, model))
        defer {
            window.contentView = nil
            window.close()
        }
        window.contentView?.layoutSubtreeIfNeeded()
        await turns()
        await run(window, source)
    }

    @ViewBuilder private func view(_ screen: Screen, _ workspace: NotesWorkspaceModel) -> some View {
        switch screen {
        case .list: NotesSectionView(model: workspace)
        case .start:
            StartView(
                model: StartModel(
                    environment: StartModel.Environment(
                        library: NoteLibrary(box: SourceBox([])), sourceSetChanges: { AsyncStream { _ in } },
                        now: { StartFixtures.now }, calendar: StartFixtures.calendar,
                        locale: Locale(identifier: "en_US"), clock: ManualClock())),
                workspace: workspace, recording: StartRecording(recorder: { nil }), host: StartHost())
        }
    }

    @Test("the button of its settings goes where the shell takes it")
    func theButtonFromTheModel() async {
        let rig = ActionsRig()
        rig.source.notice = .anthropic
        await rig.model.readSearchNotice()
        rig.model.openNoticeSettings()
        #expect(rig.settings.routes == [.showActionsSettings("meetings")])
        #expect(rig.settings.plain == 0)
    }

    @Test("an older meeting says why it waits, and its button finds the actions")
    func anOlderMeeting() async {
        let rig = ActionsRig()
        rig.source.put([], for: ActionCards.note, status: .needsWriter(asked: false))
        rig.source.offer = .anthropic
        rig.source.wait = .olderThanChoice
        let following = await rig.follow(ActionCards.note)
        defer { following.cancel() }

        #expect(rig.model.content.searchWait == .olderThanChoice)
        #expect(rig.model.content.searchButton(for: .anthropic) == "Find Actions")
        #expect(
            ActionStrings.detectOlderText(.olderThanChoice) == "This meeting is older than your choice of model.")
        #expect(
            ActionStrings.detectOlderText(.olderThanAutomaticSearch)
                == "This meeting ended before Lintel started looking for actions by itself.")
    }

    @Test("a meeting that waits for another reason is asked with Find Actions too")
    func anotherReason() async {
        let rig = ActionsRig()
        rig.source.put([], for: ActionCards.note, status: .needsWriter(asked: false))
        rig.source.offer = .anthropic
        let following = await rig.follow(ActionCards.note)
        defer { following.cancel() }

        #expect(rig.model.content.searchWait == nil)
        #expect(rig.model.content.searchButton(for: .anthropic) == "Find Actions")
    }
}
