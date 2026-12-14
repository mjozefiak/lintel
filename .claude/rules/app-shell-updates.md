---
paths:
  - "Sources/LintelApp/Install/**"
  - "Sources/LintelApp/Updates/**"
  - "Tests/LintelAppTests/Install/**"
  - "Tests/LintelAppTests/Updates/**"
---

# App shell: Move to Applications and in-app updates

## `Install/`

`Install/` (Move to Applications, spec `2026-11-19-updates-and-open-source-hygiene` step 4.2: `ApplicationLocation` (pure decision from the bundle URL: `/Applications` and `~/Applications` never prompt; a mounted disk image, App Translocation, Downloads and anywhere else do), `MoveToApplicationsPrompt` (the one alert at launch, release builds only, before the plugins start: Move, Don't Move, "Don't ask again" in `app.install.moveDeclined`; when the installed copy has a higher `CFBundleVersion` the alert offers to open that copy instead and replaces nothing; the folder comes from `InstallDestination.decide` (`~/Applications` when it holds an app, else `/Applications`, falling back to `~/Applications` when not writable; no administrator authorization, by owner decision); after a verified move the original goes to the Trash unless it ran from a disk image, read-only volume or App Translocation) and `MoveToApplications` over the ports `InstallFileManaging`, `RunningAppListing`, `QuarantineRemoving`, `AppRelaunching` and `BundleVersionReading`: refuses while a copy in Applications runs, copies with `ditto` to a staging name, removes the quarantine attribute, moves an old copy to the Trash (never deletes it), renames the staging copy into place, opens it and quits; a failed copy leaves the old copy in place; DEBUG-only `--qa-move-prompt` (with `--qa-move-scenario`) shows the alert over `QAInstallFakes` and moves nothing, see `docs/qa.md`);

## `Updates/`

`Updates/` (in-app updates, switched on since step 4.5: the `UpdateChecking` port, `SparkleUpdateChecker` (the only file that imports Sparkle), the pure `UpdaterStartPolicy` (starts only in a release build that runs from `/Applications` or `~/Applications`, is signed with a Team ID and has `SUPublicEDKey` in `Info.plist`; DEBUG and QA builds never start it and never write Sparkle's defaults), `UpdateChannel` (`app.updates.includeBeta`), `UpdateController` (owned by `AppDelegate`, handed to `AppCoordinator.attach`; with the owner's `SUPublicEDKey` the updater is on, it starts only after the welcome flow has closed (`welcomeIsPending` / `welcomeFinished()`, `OnboardingController.onClosed`) and Sparkle asks on the first launch (`SUPromptUserOnFirstLaunch`); Settings → General → Updates is `UpdatesSection` over `UpdatesSettingsModel`, the menu has "Check for Updates…"; QA `--qa-updates on|off`); gentle reminders: a scheduled check never opens a window, `SparkleUpdateChecker` reports it as `UpdateEvent.foundInBackground` and `StatusItemController` shows `UpdateBadgeView` (the accent dot in the top right corner of the menu bar item, accessibility label "Lintel, update available") and `StatusMenuBuilder` puts "Update Available: <version>…" first in the menu, which opens Sparkle's window; both go away on `reminderNoLongerNeeded`; the postponed relaunch (`shouldPostponeRelaunch`, `busyStateChanged`) has no busy source yet; tests use a fake `UpdateChecking`; DEBUG-only `--qa-update-available <version>` drives the reminder over `QA/QAUpdateChecker`, which creates nothing of Sparkle, see `docs/qa.md`);
