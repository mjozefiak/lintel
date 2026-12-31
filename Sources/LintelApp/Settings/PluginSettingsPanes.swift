import LintelKit
import SwiftUI

extension PluginHost {
    /// The plugins' own Settings panes, in plugin order, the pane of a disabled or failed plugin included (drawn
    /// dimmed; `settingsPane()` must not open stores or start work, `BACKWARD_COMPATIBILITY.md` section 1).
    func settingsPanes() -> [SettingsPluginPane] {
        entries.compactMap { entry in
            guard let view = entry.plugin.settingsPane() else { return nil }
            return SettingsPluginPane(
                id: entry.manifest.id.rawValue,
                title: String(localized: entry.manifest.displayName),
                symbolName: entry.manifest.symbolName,
                view: view,
                isActive: entry.state.isActive,
                group: entry.manifest.settingsGroup,
                order: entry.manifest.order
            )
        }
    }

    /// What every plugin gives to the pages of Settings, a disabled or failed one included: reading it, like
    /// `settingsPane()`, opens no store and starts nothing.
    func settingsPagesPlugins() -> [SettingsPages.Plugin] {
        entries.map { entry in
            SettingsPages.Plugin(
                id: entry.manifest.id.rawValue,
                order: entry.manifest.order,
                sections: entry.plugin.settingsSections(),
                home: entry.plugin.settingsHomePage,
                hasPane: entry.plugin.settingsPane() != nil,
                canBeDisabled: entry.manifest.canBeDisabled
            )
        }
    }
}
