import SwiftUI

/// The one layout column of a settings page and the numbers of Lintel's own container (`LintelFormStyle`, spec
/// `2026-12-23-settings-welcome`, "The container"). The panes, their titles and the host's status banner take the
/// column through `settingsColumn()`, so their edges are the same.
public nonisolated enum SettingsLayout {
    /// A page with its margins: the width of the gallery's windows of one pane.
    public static var mainColumnWidth: CGFloat { formColumnWidth + 2 * formSideMargin }

    /// The width of the cards and of the banner in the column.
    public static let formColumnWidth: CGFloat = 660
    /// The least margin on each side of the column in a narrower window.
    public static let formSideMargin: CGFloat = 24
    /// Inside a card: on each side of a row, and of the hairline between rows.
    public static let rowInset: CGFloat = 16
    /// The least height of a row at Medium; it grows with the text size.
    public static let rowMinimumHeight: CGFloat = 52
    /// Above and below the content of a row that is higher than the least height.
    public static let rowVerticalPadding: CGFloat = 10
    /// The least width of a label beside its control, at Medium; it grows with the text size.
    public static let rowLabelMinimumWidth: CGFloat = 200
    /// Between a label and the control beside it.
    public static let rowLabelGap: CGFloat = 16
    /// Between two controls of a row, and between a label and the controls under it.
    public static let rowControlGap: CGFloat = 8
    /// Between a section's title or footer and its card.
    public static let sectionTitleGap: CGFloat = 8
    /// Between two sections.
    public static let sectionSpacing: CGFloat = 24
    /// Between a card and the line of the collapsible section under it.
    public static let disclosureSpacing: CGFloat = 12
    /// The width of a text field in a row: the upper bound grows with the text size (`settingsField()`).
    public static let fieldWidth: ClosedRange<CGFloat> = 180...320
    /// The least width of a control that takes what it is offered, as a progress bar or a slider does.
    public static let growingControlMinimumWidth: CGFloat = 120
}

extension View {
    /// Confines a settings pane, its title and its banner to the one column, so their edges are the same: centred,
    /// and in a narrower window filling it with the side margin on each side.
    public func settingsColumn() -> some View {
        frame(maxWidth: SettingsLayout.formColumnWidth)
            .padding(.horizontal, SettingsLayout.formSideMargin)
            .frame(maxWidth: .infinity)
    }
}
