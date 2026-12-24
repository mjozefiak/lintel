import Foundation
import LintelKit
import Testing

@testable import DictationPlugin

/// Command-V only goes to the app the text is meant for.
@MainActor
@Suite struct PasteTargetTests {
    private static let other = RunningApplication(
        processIdentifier: 777, bundleIdentifier: "com.example.other", name: "Other")

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<1000 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    private func started() async throws -> (DictationControllerTests.Rig, DictationController) {
        let rig = try DictationControllerTests.Rig()
        rig.paste.workspace.running = [501, 777]
        let controller = rig.controller()
        controller.menu()
        await waitUntil { rig.hud.milestones.contains("recording") }
        return (rig, controller)
    }

    private func settle(_ rig: DictationControllerTests.Rig) async {
        await waitUntil { rig.hud.last?.hidesAfter != nil }
    }

    @Test func anotherAppInFrontAfterTheRecordingEndedIsNotPastedInto() async throws {
        let (rig, controller) = try await started()
        defer { rig.tearDown() }
        controller.menu()
        // Before the transcript is ready.
        rig.paste.workspace.frontmost = Self.other
        await settle(rig)
        #expect(rig.hud.milestones == ["recording", "finishing", "copied"])
        #expect(rig.paste.events.posts == 0)
        #expect(rig.paste.pasteboard.string() == "segment 1")
    }

    @Test func theAppInFrontWhenTheRecordingEndsGetsTheText() async throws {
        let (rig, controller) = try await started()
        defer { rig.tearDown() }
        rig.paste.workspace.frontmost = Self.other
        controller.menu()
        await settle(rig)
        #expect(rig.hud.milestones == ["recording", "finishing", "pasted"])
        #expect(rig.paste.events.posts == 1)
    }

    @Test func theHistoryPastesOnlyIntoTheAppThePanelWasOpenedOver() async throws {
        let rig = try DictationControllerTests.Rig()
        defer { rig.tearDown() }
        rig.paste.workspace.running = [501, 777]
        rig.paste.workspace.frontmost = Self.other
        await rig.controller().pasteFromHistory("from the history", into: 501)
        #expect(rig.paste.events.posts == 0)
        #expect(rig.paste.pasteboard.string() == "from the history")
    }

    @Test func theAppThatIsBackInFrontGetsTheText() async throws {
        let (rig, controller) = try await started()
        defer { rig.tearDown() }
        let editor = rig.paste.workspace.frontmost
        controller.menu()
        rig.paste.workspace.frontmost = Self.other
        rig.paste.workspace.frontmost = editor
        await settle(rig)
        #expect(rig.hud.milestones == ["recording", "finishing", "pasted"])
        #expect(rig.paste.events.posts == 1)
    }
}
