import AppKit
import LintelUI
import Observation
import SwiftUI

/// Shows the voice note's pill. The window in the app, a recording fake in tests.
@MainActor
protocol VoicePillPresenter: AnyObject {
    /// A button of the pill was pressed (`VoicePillAction`).
    var onAction: (String) -> Void { get set }
    func show(_ state: VoicePillState, announcement: String?)
    func hide()
}

@MainActor @Observable
final class VoicePillModel {
    var state: VoicePillState?
    var motion: LintelRingMotion = .system
    /// Which showing of the panel this is: a pill that appears again must not cross-fade from its old face.
    private(set) var presentation = 0
    @ObservationIgnored private var wasCleared = false
    @ObservationIgnored let hover = PillHoverModel(sleep: { try await Task.sleep(for: $0) })
    @ObservationIgnored var onAction: (String) -> Void = { _ in }

    /// A change of state (not a level update of one recording) collapses the hover.
    func apply(_ new: VoicePillState) {
        if wasCleared {
            wasCleared = false
            presentation += 1
        }
        if case .recording? = state, case .recording = new {} else { hover.reset() }
        state = new
    }

    func clear() {
        wasCleared = true
        hover.reset()
    }
}

/// The voice note's `LintelPill` at the bottom of the screen with the mouse, where the dictation's stands. A
/// non-activating panel: it never takes the focus from the app the user works in.
@MainActor
final class VoicePillPanel: VoicePillPresenter {
    /// The pill's bottom edge above the visible frame's bottom edge, as the dictation's.
    static let bottomInset: CGFloat = 48

    var onAction: (String) -> Void = { _ in }
    let model = VoicePillModel()
    private var panel: NSPanel?
    private let orderFront: (NSPanel) -> Void
    private let orderOut: (NSPanel) -> Void
    /// Where this pill says it is on the screen, so there is one Hum at a time.
    private let stage: HumStage

    /// - Parameters:
    ///   - orderFront: puts the panel on screen; a test keeps it off.
    ///   - orderOut: takes the panel off screen.
    ///   - stage: the app's `HumStage`; a test passes its own.
    init(
        orderFront: @escaping (NSPanel) -> Void = { $0.orderFrontRegardless() },
        orderOut: @escaping (NSPanel) -> Void = { $0.orderOut(nil) },
        stage: HumStage = .shared
    ) {
        self.orderFront = orderFront
        self.orderOut = orderOut
        self.stage = stage
        model.onAction = { [weak self] id in self?.onAction(id) }
    }

    func show(_ state: VoicePillState, announcement: String?) {
        model.motion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .reduced : .system
        model.apply(state)
        let panel = panel ?? makePanel()
        self.panel = panel
        // A level update does not move a pill that is on the screen.
        if !panel.isVisible { position(panel) }
        orderFront(panel)
        stage.pillAppeared(self)
        if let announcement { post(announcement, from: panel) }
    }

    func hide() {
        model.clear()
        if let panel { orderOut(panel) }
        stage.pillLeft(self)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: PillMetrics.panelSize),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isFloatingPanel = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.contentView = PillHoverHost(
            rootView: HumPillScope(stage, pill: self) { VoicePillView(model: model) }, hover: model.hover)
        return panel
    }

    /// Bottom centre of the screen the mouse is on.
    private func position(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let frame = screen?.visibleFrame else { return }
        let height = PillMetrics.height(AppTextSize.current())
        panel.setFrameOrigin(
            CGPoint(
                x: frame.midX - panel.frame.width / 2,
                y: frame.minY + Self.bottomInset - (panel.frame.height - height) / 2))
    }

    private func post(_ text: String, from panel: NSPanel) {
        NSAccessibility.post(
            element: panel, notification: .announcementRequested,
            userInfo: [
                NSAccessibility.NotificationUserInfoKey.announcement: text,
                NSAccessibility.NotificationUserInfoKey.priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
    }
}

struct VoicePillView: View {
    let model: VoicePillModel

    var body: some View {
        LintelTextSizeScope(size: AppTextSize.current) {
            if let state = model.state {
                PillHoverRoot(state.pill, hover: model.hover, onAction: { model.onAction($0) })
                    .environment(\.lintelRingMotion, model.motion)
                    .id(model.presentation)
            }
        }
    }
}
