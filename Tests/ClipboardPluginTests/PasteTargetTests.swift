import Foundation
import LintelCore
import LintelKit
import Testing

@testable import ClipboardPlugin

/// Command-V only goes to the app that was in front before the panel opened.
@MainActor
@Suite struct PasteTargetTests {
    /// Return on an entry while `meanwhile` happens during the wait for the panel to close.
    private func pasted(
        previousApp: pid_t = 501, before: RunningApplication? = nil,
        meanwhile: @escaping @MainActor @Sendable (FakeWorkspace) -> Void = { _ in }
    ) async throws -> (posts: Int, confirmations: [String]) {
        let world = World()
        let harness = try PluginHarness(
            clock: ActingClock { wait in
                // Only the paste delay: the watcher's polling uses the same clock.
                guard wait > .milliseconds(150), wait < .milliseconds(250), let workspace = world.workspace else {
                    return
                }
                meanwhile(workspace)
            })
        world.workspace = harness.workspace
        harness.workspace.running = [501, 777]
        if let before { harness.workspace.frontmost = before }
        try await harness.plugin.activate()
        let store = try #require(harness.plugin.store)
        try store.insert(fresh("fake pasted text"))
        let candidate = try #require(
            try await harness.plugin.searchSource.search(TextNormalizer.query(""), filter: nil, limit: 1).first)
        let panel = FakePanel()
        try await harness.plugin.searchSource.actions(for: candidate)[0].perform(
            harness.actionContext(panel, previousApp: previousApp))
        #expect(harness.pasteboard.string() == "fake pasted text")
        let result = (harness.events.posts, panel.confirmations)
        await harness.tearDown()
        return result
    }

    @MainActor private final class World {
        var workspace: FakeWorkspace?
    }

    private nonisolated static let other = RunningApplication(processIdentifier: 777, name: "Other")

    @Test(arguments: [false, true])
    func anotherAppInFrontAfterTheWaitIsOnlyCopied(noApp: Bool) async throws {
        let result = try await pasted { $0.frontmost = noApp ? nil : Self.other }
        #expect(result.posts == 0)
        #expect(result.confirmations == ["Copied"])
    }

    @Test func theSameAppBackInFrontIsPastedInto() async throws {
        let editor = RunningApplication(processIdentifier: 501, name: "Editor")
        let result = try await pasted(before: Self.other) { $0.frontmost = editor }
        #expect(result.posts == 1)
        #expect(result.confirmations.isEmpty)
    }

    @Test func anotherWindowOfTheSameAppIsPastedInto() async throws {
        let result = try await pasted {
            $0.frontmost = RunningApplication(processIdentifier: 501, name: "Editor, second window")
        }
        #expect(result.posts == 1)
        #expect(result.confirmations.isEmpty)
    }
}
