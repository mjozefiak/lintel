import AppKit
import LintelTestSupport
import Testing

@testable import LintelUI
@testable import VoiceNotesPlugin

/// One Hum at a time (spec `2026-12-23-hum-pills`): the voice note's real panel takes Hum from Lintel's windows while
/// its pill is on the screen, and gives it to a newer pill. The test has its own stage, and the panel is never put on
/// screen.
@MainActor @Suite struct VoiceHumStageTests {
    @Test func aNewerPillTakesHumFromTheVoicePill() async throws {
        let stage = HumStage()
        var window: NSPanel?
        let panel = VoicePillPanel(orderFront: { window = $0 }, orderOut: { _ in }, stage: stage)
        panel.show(.recording(VoicePillRecording(elapsedMs: 1_000)), announcement: nil)
        #expect(!stage.windowsMayDrawHum)
        let content = try #require(window?.contentView)
        func hums(in view: NSView) -> [HumLayerView] {
            view.subviews.flatMap { ($0 as? HumLayerView).map { [$0] } ?? hums(in: $0) }
        }
        func settled(at count: Int) async -> Bool {
            await pollUntil("the voice pill has \(count) Hum", guard: .seconds(10)) {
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
}
