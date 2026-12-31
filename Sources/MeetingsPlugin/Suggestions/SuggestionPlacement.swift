import Foundation
import LintelUI

/// Where the suggestion panel stands (spec `2026-11-25-minimal-hud`, "Positions", and P7 of
/// `2026-12-23-hum-pills`): the pill under the menu bar, and "End the recording?" under the meeting pill so that
/// its time and stop stay visible. The distances are the pill's, not the panel's: the transparent panel is taller
/// than the pill.
enum SuggestionPlacement {
    /// Between the menu bar and the pill, and between the meeting pill and the question under it.
    static let gap: CGFloat = 8

    /// - Parameter meetingPill: the height of the meeting pill on the screen, to stand under it; `nil` without one.
    static func origin(
        visibleFrame: CGRect, panelSize: CGSize, pillHeight: CGFloat, under meetingPill: CGFloat?
    ) -> CGPoint {
        let taken = meetingPill.map { gap + $0 } ?? 0
        let pillTop = visibleFrame.maxY - taken - gap
        return CGPoint(
            x: visibleFrame.midX - panelSize.width / 2,
            y: pillTop - pillHeight - (panelSize.height - pillHeight) / 2)
    }

    /// The height of the meeting pill that stays on the screen, from what the meeting HUD was last shown. A state
    /// that ends by itself does not count: its panel goes without saying so, and nothing asks to end then.
    @MainActor static func meetingPillHeight(_ state: MeetingHUDState?) -> CGFloat? {
        guard let state, state.hidesAfter == nil else { return nil }
        return PillMetrics.height(AppTextSize.current())
    }
}
