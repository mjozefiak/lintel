import AppKit
import LintelKit
import SwiftUI
import Testing

@testable import LintelApp
@testable import NotesPlugin

/// The first opening of the main window after launch shows Start when there is a Start section (spec
/// `2026-12-23-start-screen`, S5). A route or "Settings…" keeps its own place, and without the section nothing
/// changes.
@MainActor
@Suite struct FirstOpeningTests {
    private final class Recorder {
        var states: [MainWindowState] = []
        var last: MainWindowState? { states.last }
    }

    private static let withStart = ["start", "notes"]

    private func makeController(
        settings: InMemorySettingsStore, sections ids: [String] = withStart, recorder: Recorder
    ) -> MainWindowController {
        let sections = ids.enumerated().map { index, id in
            WorkspaceSection(
                id: id, title: "Section", symbolName: "doc", order: index, makeView: { AnyView(EmptyView()) })
        }
        let controller = MainWindowController(
            settings: settings,
            sections: { sections },
            settingsPanes: { ["general", "clipboard"] },
            // An off-screen "screen", so a test run never puts the window on the display.
            screens: { [NSRect(x: -10_000, y: -10_000, width: 1440, height: 875)] },
            frameAutosaveName: nil,
            makeContent: { state, _ in
                recorder.states.append(state)
                return AnyView(EmptyView())
            })
        controller.makeWindow = OffScreenShellWindow.holding
        controller.activatesApp = false
        return controller
    }

    private func store(mode: MainWindowState.Mode, section: String = "notes", pane: String = "clipboard")
        -> InMemorySettingsStore
    {
        let settings = InMemorySettingsStore()
        MainWindowState(mode: mode, section: section, settingsPane: pane).save(to: settings)
        return settings
    }

    @Test func aPlainOpeningShowsStart() async {
        let recorder = Recorder()
        let controller = makeController(settings: store(mode: .workspace), recorder: recorder)
        defer { controller.close() }
        await controller.show()?.value
        #expect(recorder.last?.mode == .workspace)
        #expect(recorder.last?.section == "start")
    }

    @Test func aStoredSettingsModeDoesNotWin() async {
        let recorder = Recorder()
        let controller = makeController(settings: store(mode: .settings), recorder: recorder)
        defer { controller.close() }
        await controller.show()?.value
        #expect(recorder.last?.mode == .workspace)
        #expect(recorder.last?.section == "start")
    }

    @Test func aRouteWins() async {
        let recorder = Recorder()
        let controller = makeController(settings: InMemorySettingsStore(), recorder: recorder)
        defer { controller.close() }
        await controller.showWorkspace("notes")?.value
        await controller.show()?.value
        #expect(recorder.states.map(\.section) == ["notes", "notes"])
    }

    @Test func settingsWins() async {
        let recorder = Recorder()
        let controller = makeController(settings: InMemorySettingsStore(), recorder: recorder)
        defer { controller.close() }
        await controller.showSettings("clipboard")?.value
        await controller.show()?.value
        #expect(recorder.states.map(\.mode) == [.settings, .settings])
    }

    @Test func theSecondOpeningRestoresThePlace() async {
        let recorder = Recorder()
        let controller = makeController(settings: InMemorySettingsStore(), recorder: recorder)
        defer { controller.close() }
        await controller.show()?.value
        await controller.showWorkspace("notes")?.value
        controller.close()
        await controller.show()?.value
        #expect(recorder.states.map(\.section) == ["start", "notes", "notes"])
    }

    @Test func theStoredPaneSurvives() async {
        let recorder = Recorder()
        let controller = makeController(settings: store(mode: .settings), recorder: recorder)
        defer { controller.close() }
        await controller.show()?.value
        #expect(recorder.last?.settingsPane == "clipboard")
        await controller.showSettings()?.value
        #expect(recorder.last?.mode == .settings)
        #expect(recorder.last?.settingsPane == "clipboard")
    }

    @Test func withoutStartNothingChanges() async {
        let recorder = Recorder()
        let controller = makeController(settings: store(mode: .settings), sections: ["notes"], recorder: recorder)
        defer { controller.close() }
        await controller.show()?.value
        #expect(recorder.last?.mode == .settings)
        #expect(recorder.last?.settingsPane == "clipboard")
    }

    /// QA reaches the first opening's rules through `--qa-window plain`; the two modes keep their meaning.
    @Test func thePlainWindowArgumentAsksForNoMode() throws {
        let plain = try #require(try QAOptions.parse(["--qa-window", "plain"]))
        #expect(plain.opensWindowPlainly)
        #expect(plain.windowMode == nil)
        #expect(try QAOptions.parse(["--qa-window", "workspace"])?.opensWindowPlainly == false)
    }

    /// The shell and the plugin that draws Start spell the flag and the section id the same way.
    @Test func theShellAndThePluginUseTheSameWord() {
        #expect(StartScreenFlag.feature == NotesPlugin.startFeature)
        #expect(StartScreenFlag.sectionID == NotesPlugin.startFeature)
    }
}
