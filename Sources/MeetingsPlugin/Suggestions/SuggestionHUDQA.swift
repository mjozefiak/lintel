#if DEBUG
import AppKit
import LintelUI
import SwiftUI

/// DEBUG only, `--qa-hud meeting:suggestion-…` (`plugins.meetings.qaHUD`): the real `SuggestionHUDView` in a panel
/// like the product's, with a fixture app name, so QA can look at it without a call app that uses the microphone.
/// Unlike the product's panel it may be captured (no `sharingType`), so `--qa-snapshot` and a screenshot show it.
/// It starts nothing and keeps no timer, and its buttons do nothing. Not a contract.
@MainActor
final class SuggestionHUDQA {
    /// `plugins.meetings.qaHUDHover` (DEBUG): the pill is drawn in its hover state.
    static let hoverSettingName = "qaHUDHover"

    static let prompts: [(name: String, prompt: SuggestionPrompt)] = [
        ("suggestion-meeting", .meeting(bundleID: "com.google.Chrome", appName: "Google Chrome")),
        (
            "suggestion-long-name",
            .meeting(bundleID: "com.microsoft.teams2", appName: "Microsoft Teams (work or school)")
        ),
        ("suggestion-end-recording", .endRecording(appName: "Google Chrome")),
    ]

    static func prompt(named name: String) -> SuggestionPrompt? { prompts.first { $0.name == name }?.prompt }

    private let model = SuggestionHUDModel()
    private var panel: NSPanel?

    /// Shows the prompt; `false` for a name that is not a suggestion's. `hover` draws the settled hover state.
    @discardableResult
    func show(named name: String, hover: Bool = false) -> Bool {
        guard let prompt = Self.prompt(named: name) else { return false }
        let panel = panel ?? makePanel()
        self.panel = panel
        // A still Hum, so a snapshot is the same every run.
        model.reducesMotion = true
        model.show(prompt)
        model.hover.settle(expanded: hover)
        if let frame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            panel.setFrameOrigin(model.origin(visibleFrame: frame, textSize: AppTextSize.current()))
        }
        panel.orderFrontRegardless()
        return true
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: PillMetrics.panelSize),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.identifier = NSUserInterfaceItemIdentifier(MeetingHUDQA.panelIdentifier)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isFloatingPanel = true
        // The panel is transparent like the real one. Only `cacheDisplay` (the `--qa-snapshot` PNG) gets a backdrop,
        // cut to the pill (its frame, which the hover model keeps), because it does not draw the glass.
        let hover = model.hover
        let host = PillHoverHost(rootView: SuggestionHUDView(model: model), hover: hover)
        host.backdropShape = { [weak host] bounds in
            let frame = hover.pillFrame
            guard !frame.isEmpty else { return NSBezierPath() }
            let flipped = host?.isFlipped ?? true
            let rect = NSRect(
                x: frame.minX, y: flipped ? frame.minY : bounds.height - frame.maxY, width: frame.width,
                height: frame.height)
            return SnapshotBackdropHostingView<SuggestionHUDView>.roundedPath(rect, radius: rect.height / 2)
        }
        panel.contentView = host
        return panel
    }
}
#endif
