import AppKit
import LintelUI
import Observation
import SwiftUI

/// The state the suggestion pill's view reads, and everything its panel does besides the window: the hover, the
/// report to `HumStage` and where the pill stands. Apart from the panel, so a test drives it without a window.
@MainActor @Observable
final class SuggestionHUDModel {
    var prompt = SuggestionPrompt.meeting(bundleID: "", appName: "")
    var reducesMotion = false
    /// Which showing of the panel this is. The pill takes a new identity with it: the panel is kept while it is
    /// hidden, and a pill that appears again must not cross-fade from the face Hum had before.
    private(set) var presentation = 0
    /// The height of the meeting pill on the screen, `nil` without one.
    @ObservationIgnored var meetingPillHeight: CGFloat?
    @ObservationIgnored var onAction: (SuggestionAction) -> Void = { _ in }
    @ObservationIgnored let hover: PillHoverModel
    /// Where this pill says it is on the screen, so Lintel's windows and older pills draw no second Hum.
    @ObservationIgnored let stage: HumStage
    @ObservationIgnored private var isShown = false

    /// - Parameters:
    ///   - stage: the app's `HumStage`; a test passes its own.
    ///   - sleep: the time of the hover (300 / 500 ms); a test passes a manual clock's.
    init(
        stage: HumStage = .shared,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.stage = stage
        hover = PillHoverModel(sleep: sleep)
    }

    /// The pill is on the screen with `new`. Another question collapses the hover.
    func show(_ new: SuggestionPrompt) {
        if !isShown { presentation += 1 }
        if !isShown || new != prompt { hover.reset() }
        isShown = true
        prompt = new
        stage.pillAppeared(self)
    }

    /// The panel went away.
    func hide() {
        isShown = false
        hover.reset()
        stage.pillLeft(self)
    }

    /// A button of the pill was pressed (or its accessibility action ran).
    func perform(_ id: String) {
        guard let action = SuggestionAction(rawValue: id), prompt.actions.contains(action) else { return }
        onAction(action)
    }

    /// Where the panel goes on the screen with `visibleFrame`.
    func origin(visibleFrame: CGRect, textSize: TextSize) -> CGPoint {
        var above: CGFloat?
        if case .endRecording = prompt { above = meetingPillHeight }
        return SuggestionPlacement.origin(
            visibleFrame: visibleFrame, panelSize: PillMetrics.panelSize, pillHeight: PillMetrics.height(textSize),
            under: above)
    }
}

/// The meeting suggestion: a pill at the top of the screen with one line and clickable buttons. A non-activating
/// panel, so the app the user is meeting in keeps the focus; a fixed transparent 580 × 56 pt frame, of which only
/// the pill takes the mouse. It differs from the recording HUD in two ways the spec asks for: it is **not** shown in
/// screen sharing (`sharingType = .none`; the people on the call must not see "Meeting in …"), and it claims **no
/// keys**: no global Return or Escape, no key monitor, no shortcut on its buttons, so it cannot take a keystroke
/// from the app the user is typing in. Disappearing after 15 s is the detector's job (it owns the clock).
@MainActor
final class SuggestionHUDPanel: SuggestionPresenter {
    private let model = SuggestionHUDModel()
    private var panel: NSPanel?
    /// The visible frame of the screen the pill was put on when it appeared.
    private var screenFrame: CGRect?
    private let reducesMotion: () -> Bool

    init(
        onAction: @escaping (SuggestionAction) -> Void,
        reducesMotion: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    ) {
        self.reducesMotion = reducesMotion
        model.onAction = onAction
    }

    func show(_ prompt: SuggestionPrompt) {
        model.reducesMotion = reducesMotion()
        model.show(prompt)
        let panel = panel ?? makePanel()
        self.panel = panel
        // The screen is chosen when the pill appears, so it does not jump when the mouse moves.
        if !panel.isVisible { screenFrame = Self.screenWithTheMouse() }
        place(panel)
        panel.orderFrontRegardless()
        NSAccessibility.post(
            element: panel, notification: .announcementRequested,
            userInfo: [
                NSAccessibility.NotificationUserInfoKey.announcement: prompt.announcement,
                NSAccessibility.NotificationUserInfoKey.priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
    }

    func hide() {
        panel?.orderOut(nil)
        model.hide()
    }

    /// The meeting pill grows and shrinks with its second line; the question under it moves with it, up and down
    /// only.
    func meetingPillChanged(height: CGFloat?) {
        guard height != model.meetingPillHeight else { return }
        model.meetingPillHeight = height
        if let panel, panel.isVisible { place(panel) }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: PillMetrics.panelSize),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        // The meeting pill's level: that pill stands above this one (`SuggestionPlacement`), so neither covers the
        // other.
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isFloatingPanel = true
        // Hidden from screen sharing and recording: only the person at the Mac sees it.
        panel.sharingType = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.contentView = PillHoverHost(
            rootView: HumPillScope(model.stage, pill: model) { SuggestionHUDView(model: model) }, hover: model.hover)
        return panel
    }

    /// Top centre of the screen chosen, under the menu bar (where the recording HUD sits too).
    private func place(_ panel: NSPanel) {
        guard let screenFrame else { return }
        panel.setFrameOrigin(model.origin(visibleFrame: screenFrame, textSize: AppTextSize.current()))
    }

    private static func screenWithTheMouse() -> CGRect? {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        return screen?.visibleFrame
    }
}

struct SuggestionHUDView: View {
    let model: SuggestionHUDModel

    var body: some View {
        LintelTextSizeScope(size: AppTextSize.current) {
            PillHoverRoot(model.prompt.pill, hover: model.hover, onAction: { model.perform($0) })
                .id(model.presentation)
                .environment(\.lintelRingMotion, model.reducesMotion ? .reduced : .system)
        }
    }
}
