import AppKit
import LintelKit
import LintelTestSupport
import SwiftUI
import Testing

@testable import LintelApp
@testable import LintelUI

/// One Hum at a time (spec `2026-12-23-hum-pills`): the main window draws no Hum while a pill is on the screen.
@MainActor @Suite struct MainWindowHumStageTests {
    private final class Pill {}

    private func hums(in view: NSView) -> [HumLayerView] {
        view.subviews.flatMap { ($0 as? HumLayerView).map { [$0] } ?? hums(in: $0) }
    }

    @Test func theMainWindowsHumLeavesForAPillAndComesBackWithoutTheContentBeingBuiltAgain() async throws {
        let stage = HumStage()
        var built = 0
        let controller = MainWindowController(
            settings: InMemorySettingsStore(),
            sections: {
                [
                    WorkspaceSection(
                        id: "notes", title: "Notes", symbolName: "doc", order: 0, makeView: { AnyView(EmptyView()) })
                ]
            },
            settingsPanes: { ["general"] },
            // An off-screen "screen", so a test run never puts the window on the display.
            screens: { [NSRect(x: -10_000, y: -10_000, width: 1440, height: 875)] },
            frameAutosaveName: nil,
            makeContent: { _, _ in
                built += 1
                return AnyView(HumView(.idle, size: 84))
            },
            humStage: stage)
        controller.makeWindow = OffScreenShellWindow.holding
        controller.activatesApp = false
        defer { controller.close() }
        await controller.show()?.value
        let view = try #require(controller.window?.contentView)

        func settled(at count: Int) async -> Bool {
            await pollUntil("the window has \(count) Hum", guard: .seconds(10)) {
                view.layoutSubtreeIfNeeded()
                return hums(in: view).count == count
            }
        }
        #expect(await settled(at: 1))
        let pill = Pill()
        stage.pillAppeared(pill)
        #expect(await settled(at: 0))
        stage.pillLeft(pill)
        #expect(await settled(at: 1))
        #expect(built == 1)
    }
}
