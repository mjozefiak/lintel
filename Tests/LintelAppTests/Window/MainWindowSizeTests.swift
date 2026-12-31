import AppKit
import LintelKit
import SwiftUI
import Testing

@testable import LintelApp

/// The smallest size of the main window holds, and gives way to a screen that is smaller (LIN-144).
@MainActor @Suite struct MainWindowSizeTests {
    private let main = NSRect(x: 0, y: 0, width: 1440, height: 875)
    private let minimum = MainWindowController.minimumSize

    // MARK: A saved frame

    private func restored(_ frame: NSRect, on screens: [NSRect]? = nil) -> NSRect {
        MainWindowController.validatedFrame(frame, screens: screens ?? [main])
    }

    @Test func aSavedSmallerFrameGrowsWhereItWas() {
        // The top-left corner, where the window buttons are, stays.
        let frame = restored(NSRect(x: 200, y: 200, width: 500, height: 500))
        #expect(frame == NSRect(x: 200, y: 140, width: 600, height: 560))
    }

    @Test func aGrownFrameStaysWhollyOnTheScreen() {
        let frame = restored(NSRect(x: 900, y: 10, width: 500, height: 400))
        #expect(frame == NSRect(x: 840, y: 0, width: 600, height: 560))
    }

    @Test func aFrameWithItsButtonsAboveTheScreenComesDown() {
        let frame = restored(NSRect(x: 100, y: 400, width: 1180, height: 720))
        #expect(frame == NSRect(x: 100, y: 155, width: 1180, height: 720))
    }

    @Test func aScreenSmallerThanTheMinimumWins() {
        let small = NSRect(x: 0, y: 0, width: 560, height: 500)
        #expect(restored(NSRect(x: 100, y: 100, width: 500, height: 420), on: [small]) == small)
        #expect(MainWindowController.smallestSize(on: small) == small.size)
        #expect(MainWindowController.smallestSize(on: main) == minimum)
        #expect(MainWindowController.smallestSize(on: nil) == minimum)
    }

    /// Half of a 1512 pt laptop screen, as a tiling shortcut leaves the window.
    private let half = NSRect(x: 756, y: 0, width: 756, height: 944)

    @Test func aSavedHalfScreenFrameStays() {
        let laptop = NSRect(x: 0, y: 0, width: 1512, height: 944)
        #expect(restored(half, on: [laptop]) == half)
        #expect(MainWindowController.smallestSize(on: laptop).width <= half.width)
    }

    // MARK: The window

    private final class Screens {
        var visible: [NSRect]
        init(_ visible: [NSRect]) { self.visible = visible }
    }

    private let offScreen = NSRect(x: -10_000, y: -10_000, width: 1440, height: 875)

    private func makeController(_ screens: Screens) -> MainWindowController {
        let section = WorkspaceSection(
            id: "notes", title: "Notes", symbolName: "doc", order: 0, makeView: { AnyView(Text("note")) })
        let controller = MainWindowController(
            settings: InMemorySettingsStore(), sections: { [section] }, settingsPanes: { ["general"] },
            screens: { screens.visible }, frameAutosaveName: nil,
            makeContent: { state, sections in
                guard state.mode == .workspace else { return AnyView(Text("settings")) }
                return AnyView(
                    MainWorkspaceView(sections: sections, section: sections[0], select: { _ in }, openSettings: {}))
            })
        controller.makeWindow = OffScreenShellWindow.holding
        controller.activatesApp = false
        return controller
    }

    /// What a turn of the run loop does to a window: this is when SwiftUI would write its own limits.
    private func draw(_ window: NSWindow) async throws {
        for _ in 0..<3 {
            window.updateConstraintsIfNeeded()
            window.layoutIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Off the display again: AppKit pulls a window that is on screen back to a real display.
    private func hiddenWindow(_ controller: MainWindowController) async throws -> NSWindow {
        await controller.showWorkspace("notes")?.value
        let window = try #require(controller.window)
        window.orderOut(nil)
        return window
    }

    @Test func theSmallestSizeHoldsOnceTheContentIsDrawnAndSwitched() async throws {
        let controller = makeController(Screens([offScreen]))
        defer { controller.close() }
        await controller.showWorkspace("notes")?.value
        let window = try #require(controller.window)
        try await draw(window)
        #expect(window.contentMinSize == minimum)
        await controller.showSettings("general")?.value
        try await draw(window)
        #expect(window.contentMinSize == minimum)
        await controller.showWorkspace("notes")?.value
        try await draw(window)
        #expect(window.contentMinSize == minimum)
        // The content still fills the window.
        let content = try #require(window.contentView)
        #expect(content.frame.size == window.frame.size)
        #expect(content.subviews.map(\.frame) == [content.bounds])
    }

    @Test func aWindowOnHalfAScreenIsAllowedThere() async throws {
        let laptop = NSRect(x: -10_000, y: -10_000, width: 1512, height: 944)
        let controller = makeController(Screens([laptop]))
        defer { controller.close() }
        let window = try await hiddenWindow(controller)
        let frame = NSRect(x: -9_244, y: -10_000, width: 756, height: 944)
        window.setFrame(frame, display: false)
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        try await draw(window)
        #expect(window.frame == frame)
        #expect(window.contentMinSize.width <= 756)
    }

    @Test func aScreenThatGotSmallerBringsTheWindowInside() async throws {
        let screens = Screens([offScreen])
        let controller = makeController(screens)
        defer { controller.close() }
        let window = try await hiddenWindow(controller)
        window.setFrame(NSRect(x: -9_900, y: -9_900, width: 1180, height: 720), display: false)
        let small = NSRect(x: -10_000, y: -10_000, width: 560, height: 500)
        screens.visible = [small]
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        try await draw(window)
        #expect(window.contentMinSize == small.size)
        #expect(window.frame == small)
    }

    @Test func aChangeOfScreenNeverGrowsOrMovesAWindowThatFits() async throws {
        let screens = Screens([offScreen])
        let controller = makeController(screens)
        defer { controller.close() }
        let window = try await hiddenWindow(controller)
        // Made small by a tiling tool, which does not ask for the smallest size.
        let tiled = NSRect(x: -10_000, y: -9_800, width: 480, height: 600)
        window.setFrame(tiled, display: false)
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        #expect(window.frame == tiled)
        // Moved to a second, smaller display by the user: the frame is theirs, the smallest size follows.
        let second = NSRect(x: -8_000, y: -10_000, width: 560, height: 500)
        screens.visible = [offScreen, second]
        let moved = NSRect(x: -7_990, y: -9_990, width: 540, height: 480)
        window.setFrame(moved, display: false)
        NotificationCenter.default.post(name: NSWindow.didChangeScreenNotification, object: window)
        #expect(window.frame == moved)
        #expect(window.contentMinSize == second.size)
    }
}
