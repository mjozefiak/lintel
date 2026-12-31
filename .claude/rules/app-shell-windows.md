---
paths:
  - "Sources/LintelApp/Settings/**"
  - "Sources/LintelApp/Window/**"
  - "Sources/LintelApp/Permissions/**"
  - "Sources/LintelApp/Onboarding/**"
  - "Sources/LintelApp/About/**"
  - "Tests/LintelAppTests/Settings/**"
  - "Tests/LintelAppTests/Window/**"
  - "Tests/LintelAppTests/Permissions/**"
  - "Tests/LintelAppTests/Onboarding/**"
  - "Tests/LintelAppTests/Models/**"
---

# App shell: main window, Settings, Permissions, Onboarding

## `Settings/`

`Settings/` (SwiftUI panes shown by the main window's Settings mode; `SettingsPanes` lists the shell panes (`SettingsShellPane`) and the plugin panes (`SettingsPluginPane`, inactive plugins drawn dimmed): General, Features with the Result Order list, every active plugin's own pane, Permissions (the enabled plugins' `requiredPermissions`, their states and System Settings deep links) and Advanced (Reset Ranking); `AppSettings`, Launch at Login);

## `Permissions/`

`Permissions/` (first-run spec 2026-11-24, Phase 2: `PermissionGrantService`, the `@Observable` source of permission states for Settings → Permissions, which re-reads every second while the pane is open and when Lintel becomes active (a plugin banner waiting for Accessibility or the microphone has its own one-second check in `SettingsHostModel.liveTick`), and carries out Allow per `PermissionGrantPlan`; `AccessibilityAccess` (Accessibility = `AXIsProcessTrusted()`, paste also accepts `CGPreflightPostEventAccess()`; #71); the pure `SettingsWindowTracker` and `PermissionHelperSession` that the floating helper panel will use, with `SystemWindowList` as the only `CGWindowListCopyWindowInfo` call, keeping bounds, layer and owner PID only; the helper panel views come after the SwiftUI gallery);

## `Onboarding/` and `About/`

`Onboarding/` (the welcome screen: `WelcomeFlow` with an introduction and the Shortcut step on first launch, then the active plugins' pending `onboardingSteps`, each shown until finished or skipped; the single column `WelcomeColumnView` (spec `2026-12-23-settings-welcome`: a window as high as its page, at most the screen's visible height, moved back on screen when it grows past an edge; Hum on the first and the final page, and none in the main window while it is open) with the final "You're set" page that opens the main window; `WelcomeFlow` and the `WelcomeFooter` actions drive it; and `OnboardingDownloadCoordinator` (first-run spec 2026-11-24, step 4.4: the speech packages the chosen goal's active plugins report through `modelUsage`, downloaded in the background after the goal step with a free-space check first and `ModelManager` resume; the notes model is never fetched here, and no view or caller is wired yet); also the first-run flow's unwired pure parts of spec `2026-11-24-first-run-onboarding` Phase 3, which no view reads yet: `OnboardingFlow` (the goal page's three choices, the pages per goal, the primary button that names the next page, Skip only on a plugin step, Back, completion and the Escape rule as data, and `goalWrites` — only `plugins.<id>.enabled = false` for a plugin whose steps all serve the other goal) and `OnboardingDisplayPolicy` (when the flow opens, from `app.onboarding.flowVersion`: a new install shows it, an install that finished the old welcome screen and never chose a goal (`app.onboarding.goal` absent) is pinned to `1` once, a stored version is never rewritten, and `ranking.sqlite` is deliberately not consulted), with `OnboardingGoal`, `OnboardingStep.goal`/`primaryActionTitle` and `LintelPlugin.permissionReason(for:)` in `LintelKit`); `About/` (the About window with `Resources/THIRD_PARTY_NOTICES.txt`);

## `Window/`

`Window/` (the main window of ADR 0008, enabled in every build since step 6.3a; `--qa-window workspace|settings` and `--qa-settings <pane>` are DEBUG-only QA arguments: `MainWindowController` (one window with Workspace and Settings modes; the visible section's `willHide` is awaited before every mode switch, close and quit), `MainWindowState` (mode, section and pane in `app.mainWindow.*`), `MainWindowRouter` (Dock, ⌘,, "Settings…", `openModels` and `openNote`), `MainMenuController` + `MainMenuPolicy` (the main menu while the main window is key));


## Settings host and Models pane

`Settings/Host/SettingsHost` (the main window's Settings mode: sidebar, the one `StatusBanner` above the pane, banner actions run by the shell, re-read on pane appear, every `PluginHost` change, the plugin's `resultsChanged` through `PluginStatusRelay` (one read per plugin within 100 ms), app activation and after an action) and `Settings/Components/` (`StatusDerivation`, pure: host state first, then the worse of the plugin's `settingsStatus` and the denied readable permissions, the derived ok "Ready" banner when nothing is wrong; the sidebar dot is the same banner's attention or error level, and the sidebar and panes are rebuilt on every `PluginHost` change; `StatusBanner`; `ShellPaneBanners`, pure: the General, Features and Permissions banners; the host also draws each pane's title above the banner; General, Features and Advanced are on the `SettingsPane` template) and `Settings/Models/` (`ModelsPane` + `ModelRow` + `ModelsPaneModel` over the `ModelInventory` port, real one `SharedModelInventory` over `ModelManagers.shared` and the shared leases; "used by" from every plugin's `modelUsage`; a catalog entry marked `onDemand` (the actions model) has a row only while some usage names it or it, or a part of it, is on disk; it never downloads by itself again, so its removal question has its own words, by whether a selected usage names it (`actionsModelRemovalConfirmation`); removal goes through `ModelManager.delete(_:unless:)` with the OR of `isInUse` of every usage of the same `ModelKind` plus the lease check, holding all their `reserveRemoval`s and evicting an idle warm model first; "N models are needed" comes from enabled plugins' required, selected usages through `SettingsHostModel.shellBanners`). The old toolbar `SettingsWindowController` and its legacy panes no longer exist (step 6.3b). The host's `ScrollView` is what moves a pane: a `ScrollViewReader` inside a pane does not reach it, so the Models pane brings the row `openModels` asked for into view itself (`OuterScrollAnchor`, `ModelsPaneScrollTests`, which draws the real host).
