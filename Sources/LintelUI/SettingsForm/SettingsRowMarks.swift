import SwiftUI

/// What a row of a settings form says about itself to `LintelFormStyle` (spec `2026-12-23-settings-welcome`, "The
/// container"). The view marks itself; the style never guesses from the type. The marks are container values, so they
/// reach the style also from inside a view that gives several rows.
extension ContainerValues {
    @Entry var lintelSettingsNote = false
    @Entry var lintelSettingsRowToEdges = false
    /// On a section: the line of a collapsible section, which stands nearer to the card above it.
    @Entry var lintelSettingsNearPrevious = false
    /// On a view of a section header: it is the title (`settingsSectionHeader()`).
    @Entry var lintelSettingsSectionTitle = false
}

extension View {
    /// A note that belongs to the row above it (a footer, an error under a field): no hairline between them and no
    /// minimum height.
    public func settingsNote() -> some View { containerValue(\.lintelSettingsNote, true) }

    /// A row that runs to both edges of its card (a list with a selection): no inset and no minimum height, so the
    /// content keeps an inset of its own.
    public func settingsRowToEdges() -> some View { containerValue(\.lintelSettingsRowToEdges, true) }
}
