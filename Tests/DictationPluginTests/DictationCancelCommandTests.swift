import Foundation
import LintelKit
import Testing

@testable import DictationPlugin

/// "Cancel Dictation" in the menu bar menu: there while a recording runs, and nowhere else.
@MainActor
@Suite struct DictationCancelCommandTests {
    @Test func theMenuOffersItOnlyWhileARecordingRuns() async throws {
        let harness = try DictationHarness()
        defer { harness.tearDown() }
        let plugin = DictationPlugin(context: harness.context)
        #expect(plugin.menuOnlyCommands.isEmpty)
        let rig = try DictationControllerTests.Rig()
        defer { rig.tearDown() }
        let controller = rig.controller()
        plugin.relay.controller = controller
        #expect(plugin.menuOnlyCommands.isEmpty)

        controller.menu()
        let cancel = try #require(plugin.menuOnlyCommands.first)
        #expect(plugin.menuOnlyCommands.count == 1)
        #expect(cancel.showsInMenu)
        #expect(cancel.defaultShortcut == nil)
        #expect(cancel.onKeyEvent == nil)
        // Not among the commands that get shortcuts, a row in Settings or a place in the palette.
        #expect(!plugin.commands.contains { $0.id == cancel.id })

        await cancel.run()
        #expect(!controller.isBusy)
        #expect(plugin.menuOnlyCommands.isEmpty)
        #expect(rig.paste.events.posts == 0)

        // A click on the item of a menu that stayed open starts nothing.
        await cancel.run()
        #expect(!controller.isBusy)
    }

    @Test func itIsGoneOnceTheTextIsBeingProduced() throws {
        let harness = try DictationHarness()
        defer { harness.tearDown() }
        let plugin = DictationPlugin(context: harness.context)
        let rig = try DictationControllerTests.Rig()
        defer { rig.tearDown() }
        let controller = rig.controller()
        plugin.relay.controller = controller

        controller.menu()
        #expect(plugin.menuOnlyCommands.count == 1)
        controller.menu()
        #expect(controller.busyReason == .processing)
        #expect(plugin.menuOnlyCommands.isEmpty)
        controller.cancel()
    }
}
