import AppKit
import LintelKit
import LintelTestSupport
import SwiftUI
import Testing

@testable import LintelApp
@testable import MeetingsPlugin
@testable import NotesPlugin

/// The main window comes up for a recording (LIN-145) only when all three hold: the start was made outside the
/// window, the window is closed and the reminder is on. It takes neither the keyboard nor the activation.
/// The plugin asks for it only with `MeetingsPlugin.opensWindowForRecording`, which is off until the owner decides.
@Suite(.timeLimit(.minutes(5))) struct LiveRecordingWindowTests {
    typealias Rig = RefusalSpeakerTests.Rig
    typealias Path = RefusalSpeakerTests.Path

    nonisolated enum Before: CaseIterable, Sendable { case closed, open, minimised, hidden }

    private final class Window {
        let controller: MainWindowController
        private(set) var activations = 0
        private(set) var opened = 0

        init(settings: InMemorySettingsStore = InMemorySettingsStore()) {
            let sections = ["start", "notes"].enumerated().map { index, id in
                WorkspaceSection(
                    id: id, title: "Section", symbolName: "doc", order: index, makeView: { AnyView(EmptyView()) })
            }
            controller = MainWindowController(
                settings: settings, sections: { sections }, settingsPanes: { ["general"] },
                // An off-screen "screen", so a test run never puts the window on the display.
                screens: { [NSRect(x: -10_000, y: -10_000, width: 1440, height: 875)] }, frameAutosaveName: nil,
                makeContent: { _, _ in AnyView(EmptyView()) })
            controller.makeWindow = OffScreenShellWindow.holding
            controller.activate = { [weak self] in self?.activations += 1 }
        }

        /// How often the window was asked to take the keyboard; never before there is a window.
        var keyboardRequests: Int { (controller.window as? OffScreenShellWindow)?.keyboardRequests ?? 0 }

        /// As the shell answers `PluginContext.showLiveRecording`.
        func showLiveRecording() -> Bool {
            let did = controller.showWithoutActivating("notes")
            if did { opened += 1 }
            return did
        }

        func set(_ before: Before) async {
            guard before != .closed else { return }
            await controller.showWorkspace("start")?.value
            if before == .minimised { controller.window?.miniaturize(nil) }
            if before == .hidden {
                controller.window?.orderOut(nil)
                controller.isAppHidden = { true }
            }
            activations = 0
        }
    }

    @Test(arguments: [Path.command, .suggestion, .sidebar, .start], Before.allCases)
    func itComesUpOnlyForAStartFromOutsideAClosedWindow(path: Path, before: Before) async throws {
        for reminds in [true, false] {
            let window = Window()
            defer { window.controller.close() }
            await window.set(before)
            let wasVisible = window.controller.isVisible
            // Opening the window the ordinary way, as `set` does, asks for the keyboard.
            let askedBefore = window.keyboardRequests
            #expect(window.controller.mayShowUnasked == (before == .closed), "\(before)")
            let rig = try await Rig(reason: nil, opensWindow: true) { window.showLiveRecording() }
            defer { rig.env.tearDown() }
            rig.env.settings.setValue(.bool(reminds), forKey: "plugins.meetings.consentReminder")

            try await rig.press(path)
            rig.gate.open()
            await waitForObserved("the recording runs") { rig.panel.key != nil }

            let comesUp = path.isOutsideTheWindow && before == .closed && reminds
            #expect(window.opened == (comesUp ? 1 : 0), "reminder \(reminds)")
            // Minimising animates, so what a minimised window says of itself just after is not steady.
            if before != .minimised {
                #expect(window.controller.isVisible == (comesUp || wasVisible), "reminder \(reminds)")
            }
            #expect(window.activations == 0)
            #expect(window.keyboardRequests == askedBefore, "reminder \(reminds)")
            if comesUp {
                #expect(window.controller.state?.section == "notes")
            } else if before != .closed {
                #expect(window.controller.state?.section == "start", "a window that is there stays as it is")
            }
            rig.following?.cancel()
            await rig.plugin.deactivate()
        }
    }

    @Test(arguments: [Path.command, .suggestion])
    func asBuiltTheClosedWindowStaysClosed(path: Path) async throws {
        let window = Window()
        defer { window.controller.close() }
        let rig = try await Rig(reason: nil) { window.showLiveRecording() }
        defer { rig.env.tearDown() }

        try await rig.press(path)
        rig.gate.open()
        await waitForObserved("the recording runs") { rig.panel.key != nil }
        await rig.settle()

        #expect(window.opened == 0)
        #expect(window.controller.window == nil)
        rig.following?.cancel()
        await rig.plugin.deactivate()
    }

    /// Over the Start screen of a first opening too, and the next plain opening keeps the recording's place.
    @Test func theRecordingWinsOverStartAtTheFirstOpening() async {
        let window = Window()
        defer { window.controller.close() }
        #expect(window.controller.showWithoutActivating("notes"))
        #expect(window.controller.state?.section == "notes")
        window.controller.close()
        await window.controller.show()?.value
        #expect(window.controller.state?.section == "notes")
    }

    @Test func nothingComesUpForASectionThatIsNotThere() {
        let window = Window()
        #expect(!window.controller.showWithoutActivating("elsewhere"))
        #expect(window.controller.window == nil)
    }

    @Test func thePluginContextAsksTheSectionsBeforeAnyWindowIsMade() async throws {
        let test = try TestEnvironment()
        defer { test.tearDown() }
        let coordinator = AppCoordinator(
            environment: test.environment, pluginTypes: [RoutedPlugin.self], registrar: InMemoryHotkeyRegistrar(),
            occupiedShortcuts: { [] }, launchAtLogin: NoLaunchAtLogin())
        await coordinator.host.start()
        let plugin = try #require(coordinator.host.entries.first?.plugin as? RoutedPlugin)
        // This section draws no recording, so nothing comes up.
        #expect(!plugin.context.showLiveRecording())
        #expect(plugin.offered == [.showLiveRecording])
        await coordinator.host.stop()
    }
}
