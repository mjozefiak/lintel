---
paths:
  - "Sources/LintelApp/*.swift"
  - "Sources/LintelApp/Panel/**"
  - "Sources/LintelApp/Search/**"
  - "Sources/LintelApp/Hotkeys/**"
  - "Sources/LintelApp/Brand/**"
  - "Sources/LintelApp/QA/**"
  - "Sources/LintelApp/Ports/**"
  - "Sources/LintelApp/Migration/**"
  - "Tests/LintelAppTests/*.swift"
---

# App shell: launch, panel, search, hotkeys

- `PluginRegistry`, `PluginHost` (`busyReason`: the first non-nil `busyReason` over every plugin that is not `failed` (a switched-off one too, because a meeting can outlive the switch-off), `.recording` first; `UpdateController` asks it before an update relaunches and, only while a relaunch is held back, polls it every 5 s; Meetings and Dictation report it, Notes does not: a quit cancels its revise run cleanly; lifecycle, `failed` state, per-source budget via `SourceRunner`; quitting runs `stopCapture()` of every plugin at once before the windows flush and the plugins are deactivated, one after another), `AppCoordinator` (composition root), `StatusItemController`, `AppEnvironment` (data and caches roots, DI port implementations, `ranking.sqlite`), `Migration/LegacyDataMigration` (the one-time move of the pre-rename folders and `UserDefaults` values, run before the new folders exist), `DockPresence` (activation policy from `app.showInDock`), `Brand/` (`LintelMark`: the ring mark as a SwiftUI shape, the menu bar template image; the colour tokens are in `LintelUI`), `SettingsKeys`, DEBUG-only `QA/QAOptions.swift` and `QA/QAIdentityGuard.swift` (the QA bundle `com.lintelapp.Lintel.QA` / `Lintel-QA`, built to `dist/Lintel-QA.app` by `CONFIGURATION=debug scripts/make-app.sh`, refuses to start without a `--qa…` argument, first thing in `main()`); Once `stopCapture()` or `stop()` begins, the host activates no plugin (launch, toggle, after "Erase Data"): quitting is final (`closeForQuit`).
- `Search/SearchCoordinator` and `Search/SectionOrder` (sections follow `app.sectionOrder`, then `manifest.order`; the active plugins' `searchStatus` lines are shown above the results; the empty query also runs the active plugins' `suggestionSources` through `SuggestionSourceAdapter` and shows up to 5 in a "Suggested" section above "Recently Used", never ranked, opened with ⌘1–⌘5);
- `Panel/` (`LauncherPanel`, `PanelController`, `PanelModel`, `LauncherView`, `SearchField`, `IconCache`; `TextSize` is in `LintelUI`);
- `Hotkeys/` (`HotkeyService`, `SymbolicHotkeys`, `HotkeyShortcut`, the KeyboardShortcuts registrar);

## Commands, panel modes and hotkeys

A plugin command with `panelMode` set toggles that panel mode instead of running. A list panel mode (`PanelMode` with a `PanelModeSource`) gets the shell's list, preview, filters (⌘1–⌘9) and action footer; its results are never ranked by the shell nor recorded in `ranking.sqlite`. An action with `ResultAction.confirmation` (step 6.2) only asks on the first press: `PanelModel.pendingConfirmation` turns the footer into the prompt with "Press ⌃X again to delete · Esc cancels" and announces it; the same action on the same row within `PanelModel.confirmationTimeout` (5 s) runs it, and Esc, hiding or losing focus, a list reload after which that row is no longer the selected one (a reload for an unrelated reason keeps it), typing, a filter, a selection change, another action or the timeout cancel it without running anything (`DeleteConfirmationTests`; `--qa-confirm-action` shows it for QA). `PluginContext.makeShortcutRecorder` gives plugin settings panes the per-command shortcut recorder. A command with `onKeyEvent` gets key-down and key-up synchronously and in order from one `HotkeyRegistrar.setKeyEventHandler` stream (`AppCoordinator.deliver` hides the panel before `.down`), and `PluginContext.claimEscapeKey` hands out the single temporary Escape claim (`HotkeyService.claimEscape`, a Carbon hot key that reports a refused registration as inactive); enabling a plugin shows its pending onboarding steps at once. `LauncherPanel: NSPanel` is built once and shown on hotkey (< 50 ms budget). Default hotkey ⌘Space, or ⌃⌥Space when Spotlight holds it, confirmed in a first-launch recorder step (Q10); a user-chosen shortcut always wins; the main shortcut is registered only while an active plugin has search sources (Apps, Files or Windows; owner decision 2026-11-24, `HotkeyService.setMainShortcutActive` from `AppCoordinator.syncCommands`), and the stored shortcut is kept while it is not.
