import AppKit
import LintelTestSupport
import Testing

@testable import DictationPlugin
@testable import LintelUI

/// One Hum at a time (spec `2026-12-23-hum-pills`): the real HUD panel takes Hum from Lintel's windows while its pill
/// is on the screen and gives it back at every end of a dictation. A report that is missed would leave the windows
/// without Hum until Lintel quits. Each test has its own stage, and the panel is never put on screen.
@MainActor @Suite struct DictationHumStageTests {
    @MainActor private final class Screen {
        let stage = HumStage()
        let clock = TestClock()
        var controller: DictationController?

        private(set) lazy var panel = DictationHUDPanel(
            onCancel: { [unowned self] in controller?.cancel() }, onOpenSettings: {}, reducesMotion: { false },
            usesAssistiveTechnology: { false }, sleep: clock.sleeper, orderFront: { _ in }, orderOut: { _ in },
            postAnnouncement: { _, _ in }, stage: stage)

        /// Waits until the pill says `text` to VoiceOver, which tells the states apart.
        func shows(_ text: String) async -> Bool {
            await waitForObserved("the pill says \(text)") {
                panel.model.state.accessibilityLabel().hasPrefix(text)
            }
        }

        /// The pill goes by itself after its time.
        func pillEnds(after delay: Duration) async {
            await clock.waitForSleepers(1)
            clock.advance(by: delay)
            await waitForObserved("Hum is free") { stage.windowsMayDrawHum }
        }
    }

    private func dictating() async throws -> (DictationControllerTests.Rig, DictationController, Screen) {
        let rig = try DictationControllerTests.Rig()
        let screen = Screen()
        rig.presenter = screen.panel
        let controller = rig.controller()
        screen.controller = controller
        #expect(screen.stage.windowsMayDrawHum)
        controller.menu()
        #expect(await screen.shows("Dictation, recording"))
        #expect(!screen.stage.windowsMayDrawHum)
        return (rig, controller, screen)
    }

    @Test func aPastedDictationGivesHumBackWhenItsPillGoes() async throws {
        let (rig, controller, screen) = try await dictating()
        defer { rig.tearDown() }
        controller.menu()
        #expect(await screen.shows("Pasted"))
        #expect(!screen.stage.windowsMayDrawHum, "the finished pill has Hum")
        await screen.pillEnds(after: .milliseconds(600))
        #expect(screen.stage.windowsMayDrawHum)
    }

    @Test func aProblemGivesHumBackWhenItsPillGoes() async throws {
        let rig = try DictationControllerTests.Rig()
        defer { rig.tearDown() }
        rig.authorizer.access.withLock { $0 = .denied }
        let screen = Screen()
        rig.presenter = screen.panel
        let controller = rig.controller()
        screen.controller = controller
        controller.menu()
        #expect(await screen.shows("No microphone access"))
        #expect(!screen.stage.windowsMayDrawHum)
        await screen.pillEnds(after: .seconds(3))
        #expect(screen.stage.windowsMayDrawHum)
    }

    @Test func aPillsButtonGivesHumBackAtOnce() async throws {
        let screen = Screen()
        screen.panel.show(.problem(.microphoneDenied))
        #expect(!screen.stage.windowsMayDrawHum)
        screen.panel.model.perform(HUDPillAction.openSettings)
        #expect(screen.stage.windowsMayDrawHum)
    }

    @Test func theCrossGivesHumBack() async throws {
        let (rig, _, screen) = try await dictating()
        defer { rig.tearDown() }
        screen.panel.model.perform(HUDPillAction.cancel)
        #expect(screen.stage.windowsMayDrawHum)
    }

    @Test func escapeGivesHumBackAlsoWithThePointerOnThePill() async throws {
        let (rig, _, screen) = try await dictating()
        defer { rig.tearDown() }
        screen.panel.model.hover.pointer(inside: true)
        let escape = try #require(rig.escapeHandler)
        escape()
        #expect(screen.stage.windowsMayDrawHum)
    }

    @Test func quittingGivesHumBack() async throws {
        let (rig, controller, screen) = try await dictating()
        defer { rig.tearDown() }
        await controller.stopCapture()
        #expect(screen.stage.windowsMayDrawHum)
    }

    /// `DictationPlugin.deactivate()` ends the dictation through `shutDown()`.
    @Test func switchingThePluginOffGivesHumBack() async throws {
        let (rig, controller, screen) = try await dictating()
        defer { rig.tearDown() }
        await controller.shutDown()
        #expect(screen.stage.windowsMayDrawHum)
    }

    /// A newer pill (a meeting suggestion) takes Hum from the dictation pill, which draws its ring until that one
    /// goes. The panel is handed to `orderFront` and never put on screen.
    @Test func aNewerPillTakesHumFromTheDictationPill() async throws {
        let stage = HumStage()
        var window: NSPanel?
        let panel = DictationHUDPanel(
            onCancel: {}, onOpenSettings: {}, reducesMotion: { true }, usesAssistiveTechnology: { false },
            orderFront: { window = $0 }, orderOut: { _ in }, postAnnouncement: { _, _ in }, stage: stage)
        panel.show(.recording(.init(level: 0.5)))
        let content = try #require(window?.contentView)
        func hums(in view: NSView) -> [HumLayerView] {
            view.subviews.flatMap { ($0 as? HumLayerView).map { [$0] } ?? hums(in: $0) }
        }
        func settled(at count: Int) async -> Bool {
            await pollUntil("the dictation pill has \(count) Hum", guard: .seconds(10)) {
                content.layoutSubtreeIfNeeded()
                return hums(in: content).count == count
            }
        }
        #expect(await settled(at: 1))
        let newer = NSObject()
        stage.pillAppeared(newer)
        #expect(await settled(at: 0))
        stage.pillLeft(newer)
        #expect(await settled(at: 1))
        panel.hide()
        #expect(stage.windowsMayDrawHum)
    }

    /// A partial cleanup has no pill (OD-4), so it never takes Hum, also right after one that had.
    @Test func aStateWithoutAPillNeverTakesHum() {
        let screen = Screen()
        screen.panel.show(.pastedUnformatted(all: false))
        #expect(screen.stage.windowsMayDrawHum)
        screen.panel.show(.finishing)
        #expect(!screen.stage.windowsMayDrawHum)
        screen.panel.show(.pastedUnformatted(all: false))
        #expect(screen.stage.windowsMayDrawHum)
    }
}
