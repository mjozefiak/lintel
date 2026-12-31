import AppKit
import LintelSpeech
import LintelTestSupport
import SwiftUI
import Testing

@testable import DictationPlugin
@testable import LintelUI

/// Hum in the dictation HUD (spec `2026-12-23-hum-pills`): a change of face inside one dictation cross-fades, and a
/// pill that appears again never fades from the face of the one before. The panel is kept while it is hidden, so both
/// are checked on the view the panel hosts, in a window that is never put on screen.
@MainActor @Suite(.serialized) struct DictationHUDFaceTests {
    @MainActor private struct Hosted {
        let model = HUDModel()
        let host: NSView
        let window: NSWindow

        init() {
            // `_accessibilityReduceMotion` is SwiftUI's settable twin of the system setting, so the test does not
            // depend on how this Mac is set.
            host = NSHostingView(
                rootView: DictationHUDView(model: model).environment(\._accessibilityReduceMotion, false))
            window = NSWindow(
                contentRect: NSRect(origin: .zero, size: DictationHUDView.panelSize), styleMask: [.borderless],
                backing: .buffered, defer: true)
            window.contentView = host
        }

        /// The Hum on screen once it shows `pose`.
        func hum(_ pose: HumPose) async -> HumLayerView? {
            func find(_ view: NSView) -> [HumLayerView] {
                (view as? HumLayerView).map { [$0] } ?? view.subviews.flatMap(find)
            }
            var found: HumLayerView?
            _ = await pollUntil("Hum shows \(pose)", guard: .seconds(10)) {
                host.layoutSubtreeIfNeeded()
                found = find(host).first { $0.drawing?.pose == pose && $0.window != nil }
                return found != nil
            }
            return found
        }
    }

    /// The running time ticks each second while recording, and nothing ticks otherwise.
    @Test func theClockTicksOnlyWhileRecording() {
        let start = Date(timeIntervalSinceReferenceDate: 1000)
        let now = start.addingTimeInterval(2.5)
        let ticking = Array(HUDClockSchedule(since: start).entries(from: now, mode: .normal).prefix(3))
        #expect(ticking.map { $0.timeIntervalSince(start) } == [2, 3, 4])
        #expect(Array(HUDClockSchedule(since: nil).entries(from: now, mode: .normal).prefix(3)) == [now])
    }

    /// Which date the view's clock runs from, through the panel as the controller drives it: finishing, a hidden
    /// panel and every other state have none, and a second recording starts its own.
    @Test func theViewsClockStartsWithARecordingOnly() {
        let panel = DictationHUDPanel(
            onCancel: {}, onOpenSettings: {}, reducesMotion: { false }, usesAssistiveTechnology: { false },
            orderFront: { _ in }, orderOut: { _ in }, postAnnouncement: { _, _ in })
        #expect(panel.model.clockStart == nil)
        panel.show(.recording(.init()))
        #expect(panel.model.clockStart != nil)
        panel.model.recordingStartedAt = .distantPast
        panel.show(.recording(.init(level: 0.5)))
        #expect(panel.model.clockStart == .distantPast, "a level update keeps the time")
        panel.show(.finishing)
        #expect(panel.model.clockStart == nil)
        panel.show(.recording(.init()))
        #expect(panel.model.clockStart != nil && panel.model.clockStart != .distantPast)
        panel.hide()
        #expect(panel.model.clockStart == nil)
        panel.show(.recording(.init()))
        #expect(panel.model.clockStart != nil)
        panel.hide()
    }

    private func recording(_ model: HUDModel) {
        model.recordingStartedAt = Date()
        model.apply(.recording(.init(level: 0.5)))
    }

    @Test func oneDictationKeepsOneHumAndCrossFadesItsFace() async throws {
        let hud = Hosted()
        recording(hud.model)
        let listening = try #require(await hud.hum(.listening))
        #expect(listening.faceFades == 0)
        hud.model.apply(.finishing)
        let working = try #require(await hud.hum(.thinking))
        #expect(working === listening)
        #expect(working.faceFades == 1)
        hud.model.apply(.pasted)
        let done = try #require(await hud.hum(.done(showsCheck: true)))
        #expect(done === listening)
        #expect(done.faceFades == 2)
    }

    @Test func aPillThatAppearsAgainDoesNotFadeFromTheFaceBefore() async throws {
        let hud = Hosted()
        hud.model.apply(.pasted)
        let pasted = try #require(await hud.hum(.done(showsCheck: true)))
        // The panel is hidden, then shows the next state.
        hud.model.clear()
        hud.model.apply(.problem(.nothingHeard))
        let next = try #require(await hud.hum(.idle))
        #expect(next !== pasted)
        #expect(next.faceFades == 0)
    }
}
