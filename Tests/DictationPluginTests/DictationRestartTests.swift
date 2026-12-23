import Foundation
import LintelKit
import Testing

@testable import DictationPlugin
@testable import LintelSpeech

/// However one dictation ends (done, cancelled, failed, microphone gone, plugin off), the controller is idle
/// and the next one records and pastes.
@MainActor
@Suite struct DictationRestartTests {
    typealias Rig = DictationControllerTests.Rig

    enum Ending: CaseIterable, Sendable {
        case pasted, cancelled, cancelledBeforeItStarted, releasedDuringTheChecks, microphoneDidNotStart,
            modelDidNotLoad, nothingHeard, microphoneLost, noModel, microphoneDenied
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<1000 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    /// Whether the HUD showed `milestone` after its first `count` states.
    private func shows(_ rig: Rig, _ milestone: String, after count: Int) -> Bool {
        rig.hud.states.dropFirst(count).contains { state in
            switch (state, milestone) {
            case (.recording, "recording"), (.pasted, "pasted"), (.problem, "problem"): true
            default: false
            }
        }
    }

    private func end(_ ending: Ending, _ rig: Rig, _ controller: DictationController) async throws {
        switch ending {
        case .pasted:
            controller.menu()
            await waitUntil { shows(rig, "recording", after: 0) }
            controller.menu()
            await waitUntil { shows(rig, "pasted", after: 0) }
        case .cancelled:
            controller.menu()
            await waitUntil { shows(rig, "recording", after: 0) }
            controller.cancel()
        case .cancelledBeforeItStarted:
            controller.menu()
            controller.cancel()
        case .releasedDuringTheChecks:
            controller.keyEvent(.down)
            rig.now += .milliseconds(900)
            controller.keyEvent(.up)
            await waitUntil { !controller.isBusy }
        case .microphoneDidNotStart:
            rig.microphoneFails = true
            controller.menu()
            await waitUntil { shows(rig, "problem", after: 0) }
            rig.microphoneFails = false
        case .modelDidNotLoad:
            rig.engine.loadFails = true
            controller.menu()
            await waitUntil { shows(rig, "problem", after: 0) }
            rig.engine.loadFails = false
        case .nothingHeard:
            let ranges = rig.ranges
            rig.ranges = []
            controller.menu()
            await waitUntil { shows(rig, "recording", after: 0) }
            controller.menu()
            await waitUntil { shows(rig, "problem", after: 0) }
            rig.ranges = ranges
        case .microphoneLost:
            // What was said is still finished and pasted.
            rig.microphoneEndsEarly = true
            controller.menu()
            await waitUntil { shows(rig, "pasted", after: 0) }
            rig.microphoneEndsEarly = false
        case .noModel:
            let folder = rig.directory.url.appending(path: "Models/fixture")
            let aside = rig.directory.url.appending(path: "aside")
            try FileManager.default.moveItem(at: folder, to: aside)
            controller.menu()
            await waitUntil { shows(rig, "problem", after: 0) }
            try FileManager.default.moveItem(at: aside, to: folder)
        case .microphoneDenied:
            rig.authorizer.access.withLock { $0 = .denied }
            controller.menu()
            await waitUntil { shows(rig, "problem", after: 0) }
            rig.authorizer.access.withLock { $0 = .granted }
        }
    }

    @Test(arguments: Ending.allCases)
    func theNextDictationRecordsAndPastes(after ending: Ending) async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        let controller = rig.controller()
        try await end(ending, rig, controller)
        #expect(!controller.isBusy)

        let before = rig.hud.states.count
        let posts = rig.paste.events.posts
        controller.menu()
        await waitUntil { shows(rig, "recording", after: before) }
        #expect(shows(rig, "recording", after: before))
        controller.menu()
        await waitUntil { shows(rig, "pasted", after: before) }
        #expect(shows(rig, "pasted", after: before))
        #expect(rig.paste.events.posts == posts + 1)
    }

    @Test func aDictationAfterAShutDownMidRecordingWorksInANewController() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        let first = rig.controller()
        first.menu()
        await waitUntil { shows(rig, "recording", after: 0) }
        await first.shutDown()

        let before = rig.hud.states.count
        let second = rig.controller()
        second.menu()
        await waitUntil { shows(rig, "recording", after: before) }
        second.menu()
        await waitUntil { shows(rig, "pasted", after: before) }
        #expect(shows(rig, "pasted", after: before))
    }
}
