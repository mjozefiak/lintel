# QA mode

Lintel is a native app that reads the clipboard, indexes files and stores a key in the Keychain.
QA runs (manual or agent-driven) must never touch the tester's real data. DEBUG builds therefore
accept launch arguments that isolate a run; release builds compile the parsing out
(`Sources/LintelApp/QA/QAOptions.swift` is wrapped in `#if DEBUG`), so the arguments do nothing in a
shipped app. The QA bundle itself is guarded the same way: `Sources/LintelApp/QA/QAIdentityGuard.swift` (DEBUG only) makes
`Lintel-QA` refuse to start without a `--qa…` argument, before anything is created or read, because its Keychain
services and data folder are not derived from the bundle id.

## Launching

**The QA build is a different app from the real Lintel.** `CONFIGURATION=debug scripts/make-app.sh` gives the bundle the id `com.lintelapp.Lintel.QA`, the display name "Lintel QA" and the executable and process name `Lintel-QA`, and leaves out the `.lintellayouts` document type, so Launch Services, the Accessibility grant (grant it to "Lintel QA" the first time) and `UserDefaults` (`com.lintelapp.Lintel.QA`) are separate from the owner's installed Lintel. The bundle is written to `dist/Lintel-QA.app` (the release bundle stays `dist/Lintel.app`, which the DMG is made from). The QA app refuses to start without a `--qa…` argument (the Keychain services and the data folder are not derived from the bundle id; `QAIdentityGuard`, DEBUG builds only). **QA tools must address the QA process by PID** (keep the PID of the process you started), never by a name match: a helper that matched "Lintel" once closed the owner's real window. In a DEBUG build the plugin's default floating apps list also names the QA id (so the QA app's own windows are never tiled); a release build's default is exactly Lintel, System Settings and Calculator.

```bash
swift build
.build/debug/Lintel --qa --qa-appearance dark --qa-show-menu --qa-quit-after 8
```

Or build a bundle (ad-hoc signed, never with the release identity locally) and run its binary:

```bash
CONFIGURATION=debug scripts/make-app.sh
dist/Lintel-QA.app/Contents/MacOS/Lintel-QA --qa --qa-show-menu --qa-quit-after 8
```

The menu appears with the process's localization; run with `-AppleLanguages '(pl)'` to check the
Polish strings without changing system settings.

## What QA mode changes

Any `--qa…` argument turns QA mode on:

| Concern | Normal run | QA mode |
|---|---|---|
| Data root | `~/Library/Application Support/Lintel` | `--qa-data-root <path>`, or a fresh `$TMPDIR/lintel-qa-<uuid>` |
| Settings | `UserDefaults` domain `com.lintelapp.Lintel` | in memory; no defaults domain is written |
| Keychain | file-based login keychain | in memory; the real `com.lintelapp.clipboard` item is never created or read. With `--qa-persistent-settings` the throwaway QA keys are kept in `<data root>/qa-keychain.json` (0600), so an encrypted QA library can be reopened after a relaunch |
| Pasteboard | `NSPasteboard.general` | private named pasteboard `com.lintelapp.qa.<pid>` |
| Global hotkeys | registered | never registered, so ⌘Space and ⌘⇧V stay with the tester; the shortcut recorders show the would-be shortcut from the volatile registration domain |
| Caches | `~/Library/Caches/Lintel` | `Caches/` under the data root |
| Focus | the panel and the main window activate Lintel | windows are ordered front without activating Lintel or taking key focus, and the panel does not close when another app has focus |
| Launch at Login | `SMAppService.mainApp` | in memory; the toggle never registers anything |
| Paste keystroke | ⌘V posted to the previous app (needs Accessibility) | never posted; the paste is only logged |
| File index | the home folder and `/Applications` | only `plugins.files.roots`, resolved against the fake home `plugins.files.qaHome`; both default to an empty `files-home/` folder in the data root, so the real home and `/Applications` are never scanned |
| Full Disk Access | read by listing `~/Library/Safari` and similar folders | `--qa-full-disk-access`, default `denied`; the real state is never read |
| App activity (suggestions) | `Plugins/apps/activity.json`, filled by app switches and a one-time Spotlight seed | `activity.json` under the QA data root, filled only from `--qa-activity`; the tracker and the seed run only with `--qa-activity-live` |

AppKit itself may still write window and status-item state to the app's own defaults domain; since round 16 that is `com.lintelapp.Lintel.QA` for a bundle built with `CONFIGURATION=debug`, never the real `com.lintelapp.Lintel`.
If that domain did not exist before a QA session, remove it afterwards with
`defaults delete com.lintelapp.Lintel.QA`.

**Warning:** never run `defaults delete com.lintelapp.Lintel` (without `.QA`) as QA cleanup. That is the real app's
domain and the command erases the owner's settings. `DocsQADefaultsTests` fails when `docs/`, `scripts/`, `.ai/`, `.claude/rules/`, `AGENTS.md` or `SDLC.md` contain it.

### Which plugins are on

A QA profile is a new install: since 2026-11-24 Dictation, Meetings and Notes are on and Apps, Files, Clipboard and
Windows are off, so the panel finds nothing and the add-ons' panes are dimmed until they are turned on. The recipes
below for the launcher, file search and clipboard history start with:

```bash
ADDONS=(--qa-setting plugins.apps.enabled=true --qa-setting plugins.files.enabled=true
  --qa-setting plugins.clipboard.enabled=true)
```

The in-memory settings are new on every run, so a run is a new install even when `--qa-data-root` names a folder that
an earlier run used. To see what an install from before 2026-11-24 gets (`PluginDefaultsMigration`), keep the settings
too: run once with `--qa-data-root <folder> --qa-persistent-settings` on a folder that already holds a `ranking.sqlite`
and no `qa-settings.json`. `<folder>/qa-settings.json` then holds `plugins.apps/files/clipboard.enabled = true`,
`plugins.dictation/meetings.enabled = false` and `app.pluginDefaultsMigrated = true`, and Settings → Features shows the
old switches. A stored switch is never changed, and a second run changes nothing.

## Arguments

| Argument | Since | Effect |
|---|---|---|
| `--qa` | Phase 0 | QA mode with defaults. |
| `--qa-data-root <path>` | Phase 0 | Use this directory as the data root. |
| `--qa-appearance light\|dark` | Phase 0 | Force the app's appearance (`NSApp.appearance`) without touching the system setting. |
| `--qa-show-menu` | Phase 0 | Open the menu bar menu shortly after launch. |
| `--qa-quit-after <seconds>` | Phase 0 | Close any open menu and quit after the delay. |
| `--qa-setting <key>=<value>` | Phase 1 | Seed the in-memory settings (repeatable). `true`/`false` become booleans, integers integers, anything else a string; `app.sectionOrder` (Phase 3) takes comma-separated plugin ids. |
| `--qa-panel <mode>` | Phase 1 | Open the panel after launch without the global hotkey: `search`, or a plugin's panel mode id. |
| `--qa-query <text>` | Phase 1 | Type this query into the panel opened with `--qa-panel`. |
| `--qa-record-use <item key>` | Phase 1 | Record a use of `<plugin id>:<key>` in the QA ranking database before launch (repeatable), so the empty query shows "Recently Used". |
| `--qa-window workspace\|settings\|plain` | Main window, step 1.2; `plain` LIN-146 | Open the main window in that mode. Workspace mode falls back to Settings while no workspace section is registered. `plain` opens it as a Dock click or the welcome screen's last page does (no mode asked for), so the rules of the first opening apply: with `--qa-start` it shows Start. |
| `--qa-settings general\|features\|permissions\|advanced\|models\|<plugin id>` | Phase 1, plugin panes Phase 2, `permissions` and `advanced` Phase 4, `models` main window step 3.2 | Select that pane in the main window's Settings mode, for example `clipboard`. With `--qa-window settings` the window opens on that pane. |
| `--qa-onboarding` | Phase 1; the whole welcome screen since Phase 4 | Show the welcome screen with every page (introduction, Shortcut, every active plugin's step), whatever was completed. |
| `--qa-fail-action` | Phase 1 | With `--qa-panel`: once results load, show the failed-action message for the selected row's first action without running it. |
| `--qa-confirm-action` | main window 6.2 | With `--qa-panel <list mode>`: once results load, show the "Press ⌃X again to delete" footer of the selected row's delete (the first action with a confirmation) without running it and without the 5 s timeout. |
| `--qa-trial-connections` | trial apps (LIN-61) | Settings → Trial connections, over apps that reach nothing: "Connect" is off. |
| `--qa-linear` | trial apps (LIN-61) | A pretend Linear in memory, connected as `qa@example.com · lintel-proba` with the team "Lintel próba"; the connector, the team lock and Undo are the real ones. It builds no network client, opens no browser and listens on no port, also together with any other `--qa…` argument. Task cards appear only in a run that releases post-meeting actions. Issues are numbered from `PRO-7`. |
| `--qa-linear-mode <mode>` | trial apps (LIN-61) | Implies `--qa-linear`. `ok` (default); `offline`: no connection; `401`: the sign-in is no longer accepted; `unknown`: the answer to a create and the first question about the issue are lost, a second try finds the issue. |
| `--qa-google` | trial apps | A pretend Google in memory, connected as `qa@example.com` with its primary calendar; the connector, the target lock and Undo are the real ones. While it is connected, new email and event cards go to Google instead of the drafts of this Mac. It builds no network client, opens no browser and listens on no port, also together with any other `--qa…` argument; one pretend app per run: with `--qa-linear` or `--qa-jira` too, Google is the one. Cards appear only in a run that releases post-meeting actions. |
| `--qa-google-mode <mode>` | trial apps | Implies `--qa-google`. `ok` (default); `offline`: no connection; `401`: the sign-in is no longer accepted; `unknown`: the answer to a send and to a new event is lost, and the first question about the event too, a second try finds the event. |
| `--qa-jira` | trial apps (LIN-61) | A pretend Jira in memory, connected as `qa@example.com · lintel-proba.atlassian.net` with the project "Lintel próba (LP) · Task"; the connector, the target lock and Undo are the real ones. It builds no network client, opens no browser and lets no token be typed in. Task cards appear only in a run that releases post-meeting actions. Issues are numbered from `LP-7`. One pretend app per run: with `--qa-linear` or `--qa-google` too, that one is used. |
| `--qa-jira-mode <mode>` | trial apps (LIN-61) | Implies `--qa-jira`. `ok` (default); `offline`: no connection; `401`: the token is no longer accepted; `unknown`: the issue is made and the answer is lost, a second try finds it; `required`: the project requires a field Lintel does not fill in ("Cost centre"). |
| `--qa-spotlight on\|off` | Phase 1 | Pretend Spotlight does or does not hold ⌘Space instead of reading the system's symbolic hotkeys. |
| `--qa-onboarding-step <step id>` | Phase 2; the welcome screen since Phase 4 | Show the welcome screen on one page: `intro`, `shortcut` (only while a plugin that searches is on, such as `--qa-setting plugins.apps.enabled=true`; since 2026-11-24 a new profile has none, and then the main shortcut is not registered at all: Settings → General shows "The launcher is off" and the menu bar's "Open Lintel" shows no shortcut; QA mode never registers shortcuts with the system, so check these two places), a plugin step such as `clipboard.intro`, or the final page `done` ("You're set", which opens the main window). The welcome screen is the single-column layout of the prototype `shell-welcome-*`. |
| `--qa-pasteboard-access allow\|default\|ask\|deny` | Phase 2 | The pasteboard access behaviour plugins see (`NSPasteboard.accessBehavior`), for the clipboard's permission banners. |
| `--qa-accessibility granted\|denied` | Phase 2 | The Accessibility status plugins see. Without it the real status is read, never changed. |
| `--qa-full-disk-access granted\|denied` | Phase 3 | The Full Disk Access status plugins see (default `denied` in QA mode). Never read from, or changed in, the system. |
| `--qa-about` | Phase 4 | Open the About window. |
| `--qa-activity <bundle ID>[=<uses>]` | App suggestions | Record `<uses>` (default 1) app uses of that bundle ID, at launch time, in the empty QA activity store (repeatable), so the empty panel shows "Suggested". The bundle ID must belong to an app under `plugins.apps.roots`. |
| `--qa-activity-live` | App suggestions | Run the real activity tracker and the one-time Spotlight seed in QA mode (off by default, so a QA run never records the tester's app switches). |
| `--qa-actions` | Post-meeting actions (LIN-59) | DEBUG only: opens post-meeting actions past a shut release gate. They are released (`ActionsReleaseGate.enabled` is `true`), so a QA run has them without this argument. In every QA run without `--qa-actions-live` Mail and Calendar are fakes, so no action reaches another app, adds an event or brings up a permission question. The search for actions runs the writer the QA settings name (`--qa-setting plugins.meetings.actionsWriter=…`), so with `claude` a transcript goes to Claude: use fictional meetings only. |
| `--qa-actions-live` | Post-meeting actions (LIN-59) | With `--qa-actions` only (alone it is an argument error): the real Mail and Calendar of this Mac in place of the fakes. An approved action then opens a real draft or adds a real event. |
| `--qa-notes` | Notes workspace, step 1.2 | The Notes section (registered in every build since step 7.1; the fixtures are DEBUG only) lists fixture notes with invented text (a finished meeting with notes and a transcript, two dictations, a meeting still writing its notes, an interrupted one and a failed one), read through fixture `NoteSource`s that come before the real plugins' sources. Manual notes come with the store (step 4.0), so there is none. Open a note from the explorer; the Notes section handles `openNote` routes (Meetings' ⌘O and the dictation history's "Open in Lintel" action, in every build). Combine with `--qa-window workspace`. |
| `--qa-start` | Start screen (LIN-146) | Turns the Start release flag on (DEBUG only): `PluginContext.releasedFeatures` contains `start`, so the main window has the Start section and the dictation numbers are counted into `Plugins/dictation/activity.sqlite` of the QA data root. With `--qa-notes --qa-window plain` the window opens on Start with the fixture notes; their dates are relative to the launch. |
| `--qa-snapshot <path>` | Notes workspace, step 3.2 | With `--qa-quit-after`: just before quitting, writes the main window's content as a PNG, rendered by the app itself (`cacheDisplay`), so it works where screen recording is not allowed. The title bar is not part of it. |
| `--qa-hud dictation:<state>` / `meeting:<state>` | QA fixtures (issue #222) | Draws the real dictation or meeting-recording HUD view in that state in a QA panel, with no microphone, model, system audio or permission (the plugin is switched on in the QA settings and its `activate()` shows the panel). With `--qa-snapshot` the snapshot is the HUD instead of the main window (the HUD window on screen is transparent and has the glass, exactly as in the product; `cacheDisplay` does not draw the glass (the material) and gives its labels the light-mode colour, so the snapshot shows the view on an opaque window-colour backdrop cut to the HUD's own shape (rounded rectangle for the meeting, capsule for dictation, transparent corners) and only the **light** HUD snapshots are faithful; look at a dark HUD on screen instead). **Dictation states** (the pill of the minimal HUD, spec `2026-11-25-minimal-hud`, Phase 2; the panel is a fixed transparent 580 × 56 pt frame and the snapshot is that whole frame, transparent around the pill, with an opaque backdrop cut to the pill because `cacheDisplay` does not draw the glass; the QA panel tracks the real pointer like the product's, so the hover can be checked on the running app; `pasted-partly-unformatted` shows nothing on purpose, OD-4): `allow-microphone`, `recording`, `recording-moving` (the one state that moves, for the cost measurement of `docs/perf.md`: full motion, a running time and a scripted loop of levels with a silence in the middle, about 12 a second, with no microphone and no sound; it is played through the product's own HUD panel, so `--qa-snapshot` and `qaHUDHover` do not apply to it, its pill stands on the screen with the mouse pointer, and it stays until the app quits; `qaHUDReduceMotion` and the system's Reduce Motion give its still look), `recording-escape-unclaimed` (Esc not claimed: the ✕ is always visible), `recording-microphone-fallback` (the chosen microphone is missing: Hum with the amber dot and the line "Using <microphone>"), `recording-microphone-fallback-unnamed` ("Using the default mic"), `recording-microphone-fallback-collapsed` (after the 3 s: the amber dot only; set directly, no timer is waited for), `loading-model` (the same pill as `recording`), `countdown`, `finishing`, `pasted`, `pasted-unformatted`, `pasted-partly-unformatted`, `copied-no-accessibility`, `copied`, `sent-outside` (pasted, and the text went to a model outside this Mac), `interrupted-in-history` and `interrupted-copied` (the pill shown when the user is back after sleep or a lock ended a dictation, 8 s), `model-missing`, `model-unavailable`, `model-failed`, `speech-model-busy`, `microphone-denied`, `no-microphone`, `nothing-heard`, `nothing-to-paste`, and the provider's one-line messages (spec `2026-11-25-dictation-cleanup-levels`, Phase 5) `provider-too-slow`, `provider-signed-out`, `provider-limit`, `provider-no-network`, `provider-unavailable`. **Meeting states** (the pill of the minimal HUD with Hum, LIN-145; the same fixed transparent 580 × 56 pt frame as dictation's): `allow-microphone`, `recording`, `recording-moving` (the one that moves, for the cost measurement: a running time and a scripted loop of both levels about 12 a second, played through the product's own panel with no microphone, so `--qa-snapshot` does not apply to it and it stays until the app quits), `recording-consent`, `recording-loading-model`, `recording-model-unavailable`, `recording-countdown`, `recording-no-system-audio`, `recording-no-microphone-audio`, `recording-low-disk`, `recording-write-problem`, `recording-device-disconnected`, `recording-microphone-not-recorded`, `recording-microphone-retrying`, `recording-microphone-fallback`, `recording-system-audio-lost`, `recording-microphone-only`, `finishing`, `processing-transcribing`, `processing-speakers`, `processing-closing`, `saved`, `saved-incomplete`, `model-missing`, `model-unavailable`, `library-unavailable`, `microphone-denied`, `microphone-denied-system-only`, `no-audio-input`, `low-disk-at-start`, `still-processing`, `model-being-removed`, `nothing-heard`, `could-not-start`, `failed`, and the suggestion pill with a fixture app name ("Google Chrome"): `suggestion-meeting` ("Meeting in Google Chrome" with Record, the ✕ "Not now" and, on hover, "Don't ask again"), `suggestion-long-name` (a long app name, cut with an ellipsis) and `suggestion-end-recording` ("End the recording?" with End and the ✕ "Keep recording"); `--qa-setting plugins.meetings.qaHUDHover=true` draws the settled hover. Gallery scene `meetings.suggestion-pills`. An unknown state draws nothing and logs an error. **Looks (DEBUG):** except for `recording-moving`, the pill is drawn with its normal look frozen at one frame (so a snapshot is the same every run); `--qa-setting plugins.dictation.qaHUDReduceMotion=true` draws its Reduce Motion look (a still Hum, a flat wave). Every state is led by Hum (spec `2026-12-23-hum-pills`): it listens while recording, works while finishing, smiles after a paste, waits beside a warning's sign and is dazed beside an error's. **Hover (DEBUG):** `--qa-setting plugins.dictation.qaHUDHover=true` draws the dictation pill in its settled hover state (the running time, the ✕, and for a replaced microphone the line next to the time), set directly in the model; the hover itself (300 ms after the pointer enters, 500 ms after it leaves) is checked on the running app with the real pointer. A dictation snapshot's running time is fixed at 1:23. Example: `dist/Lintel-QA.app/Contents/MacOS/Lintel-QA --qa --qa-hud meeting:recording-consent --qa-appearance dark --qa-snapshot /tmp/hud.png --qa-quit-after 4`. |
| (QA identity) | QA fixtures (issue #222) | A `--qa` run never shows the tester's account name or a path from their home folder: Settings → Meetings → "Your name" suggests `Ada Example` (`plugins.meetings.qaAccountName`), and "Choose File…" of the notes provider answers with `/opt/lintel-qa/bin/claude` (`plugins.meetings.qaProviderBinary`) without opening a file panel. Both can be overridden with `--qa-setting`, with fictional values only. Other file panels (model folder, exports) are real: do not use them in evidence runs. The meeting fixture's notes (`--qa-notes`) have the production format: no `[mm:ss]` times, no Source column, tasks as a checklist; times are only in the transcript. **Before publishing any screenshot** (push of a `qa-evidence-*` branch, a PR comment), look at it for home-folder paths, the account name and the host name. |
| `--qa-setting plugins.notes.qaOpen=<key>[@<layer>],…` | Notes workspace, step 3.2 | With `--qa-notes`: opens these fixture notes in the full window one after another (phase 3b: one note at a time, so the last one stays open and is selected in the list) and shows the layer after `@` (`transcript`, `original`, or `mine` for My notes). For example `meetings:00000000-0000-0000-0000-000000000001@transcript`. |
| `--qa-setting plugins.notes.qaSelect=<key>[@<tab>]` | Notes explorer, phase 3a | With `--qa-notes`: selects that explorer row once the first list is in, so the preview shows it, on the tab after `@` (`notes`, `mine`, `transcript`; default Notes). The fixture meetings `…0004` (writing), `…0006` (failed) and `…0007` (waiting for a download) have a transcript and no notes, as a real meeting does; their Notes tab says why. For example `meetings:00000000-0000-0000-0000-000000000006`. Not a contract. |
| `--qa-setting plugins.notes.qaSearch=<text>` | Notes workspace, step 3.4 | With `--qa-notes`: types the text into the explorer's search field once the first list is in, so a QA run shows the search results or the no-results message (the fixture sources match the title and the text of a note, e.g. `ship`; `invoice 2019` finds nothing). |
| `--qa-setting plugins.notes.qaState=<state>` | Notes workspace, step 3.5 | With `--qa-notes`: shows one whole-section state. `loading` (the list is never read: skeleton rows, "Opening notes…"), `empty` (the sources have no notes: "Your notes will appear here"), `off` (no recording plugin is active: "Write a note, or turn on recording", "Recording off"), `locked` (nothing readable and `notes.sqlite` locked: the lock screen, "Key unavailable"), `locked-rows` (the fixture notes are listed and `notes.sqlite` is locked: the strip with "Try again", across the explorer while no tab is open and under the path bar otherwise), `save-error` (the save-error strip with "Try again" and "Choose another place…"). The other states need no switch: open the fixture notes with `qaOpen` (`…0004` is writing notes, `…0005` is interrupted, `…0007` needs the notes model). Screenshots: `--qa-snapshot` with `--qa-appearance`, `--qa-setting app.textSize=s\|xl` and `-AppleLanguages "(pl)"`. |
| `--qa-setting plugins.notes.qaEditor=on\|readonly` | Notes workspace, step 4.1 | With `--qa-notes`: shows the open note's Markdown in the editor (format bar, header, source text with the markers visible) instead of the read-only blocks. `readonly` is the editor as `plugins.notes.readOnly` shows it (no format bar, selectable, copy works). The buffer lives in the view and is never saved (saving comes with step 4.2). Combine with `qaOpen`, `--qa-snapshot` and `--qa-quit-after`. |
| `--qa-setting plugins.dictation.qaExpiry=<n>` | Dictation history, seven days before the first deletion | With `--qa-setting plugins.dictation.enabled=true --qa-panel search`: the QA run's own dictation history gets `<n>` invented entries older than the term, switched off as an earlier version left it, so the panel shows the notice above the results ("Dictation history is off. On <date> Lintel will delete <n> old entries.") with "History Settings" and "Got it". Only when the run has no history yet; nothing is deleted in the run. For example `dist/Lintel-QA.app/Contents/MacOS/Lintel-QA --qa --qa-setting plugins.dictation.enabled=true --qa-setting plugins.dictation.qaExpiry=128 --qa-panel search`. Not a contract. |
| `--qa-setting plugins.dictation.qaExpiryKinds=true` | Dictation history, seven days before the first deletion | With `qaExpiry=<n>`, `--qa-data-root <folder>` and `--qa-persistent-settings`: six more invented entries, two that have to go on the announced day (past the term by then; deleted 31 days ago) and four that have to stay, so the notice counts `<n>` + 1 (an entry in Recently deleted is not in the number while others wait). Each start with this setting writes what the last run left to `qa-expiry-entries.txt` in the plugin's folder (`live` or `deleted`, and the invented text). Not a contract. |
| `--qa-setting plugins.dictation.qaExpiryDaysBack=<days>` | Dictation history, seven days before the first deletion | On a later start of the same data root, once the notice was shown: moves the stored dates of the entries and of the running seven days back by `<days>`, once, so that much time has passed without changing the Mac's clock. `6` leaves the seven days running (nothing may go); one more start with `1` ends them, or `7` at once. Entries go on that start, the ones in Recently deleted ten minutes later. Not a contract. |
| `--qa-settings notes` | Notes workspace, step 4.7 | With `--qa-notes`: the Settings → Notes pane (notes model, Details toggles, Export All Notes…, Erase Notes Data…). Export and Erase open real panels and delete real data of the QA data root only; for screenshots use `--qa-window settings --qa-settings notes --qa-snapshot <path> --qa-quit-after 6`, with `-AppleLanguages "(pl)"` from the app bundle (`scripts/make-app.sh`), because `swift run` shows English. |
| `--qa-setting plugins.notes.qaView=dictations` | Notes workspace, owner feedback G | With `--qa-notes`: the explorer starts on its Dictations list (the two fixture dictations); without it the Notes list shows the meeting and the manual note and no dictation. The switch at the top of the explorer changes the list; on a dictation, "Make note" (row menu, path bar, Details → Actions) creates a manual note from its text and opens it on the Notes list (the QA run's own `notes.sqlite`); opening a dictation (`qaOpen=dictation:fixture/1`) switches to Dictations by itself. Not a contract. |
| `--qa-setting plugins.notes.qaEditorMode=raw` | Notes workspace, owner feedback C | With `--qa-notes` (and `qaEditor`, `qaManual=new` or the pen): starts every editor in Raw, the plain monospaced Markdown source with no block styling, no author bars and no format buttons (Comment stays). The path bar's "Formatted / Raw" switch and ⌥⌘R change it while a note is in the editor; the choice lives in memory for the window only. Not a contract. |
| (manual) Notes pane dividers | Notes workspace, owner feedback D | With `--qa-notes` and a note open: drag the line between the explorer and the note, and the line on the inspector's left edge, to resize them (explorer 180 to 420 pt, inspector 240 to 520 pt, the centre keeps at least 420 pt at Medium); the pointer becomes a column-resize cursor, a double-click on a divider restores the default, hiding and showing the inspector keeps its width, and the widths survive a relaunch (`plugins.notes.explorerWidth` / `inspectorWidth`; QA mode keeps settings in memory only). Dragging is never animated, also without Reduce Motion. VoiceOver: each divider is an adjustable element ("Explorer width", "Inspector width"; increment and decrement move it by 16 pt). Not verified by the automated tests: the real pointer drag and the cursor. |
| `--qa-setting plugins.notes.qaAttribution=mixed` | Notes workspace, step 4.3 | With `--qa-notes`: draws the agent's layers as if the user had added one block ("Added by you") and the agent had revised another ("Revised, not checked against the recording", no quote chip), so the author bars, the marks and the chip rule show without a store. Nothing is written. The inspector (Details: Author bars, Source quotes, Wrap lines, the author legend and the note's facts) is on the right of every open note; the toggle in its tab strip and in the path bar hides and shows it. |
| `--qa-setting plugins.notes.qaManual=new\|written` | Notes workspace, step 4.4 | With `--qa-notes`: the Notes section uses the QA run's own `notes.sqlite` (in-memory Keychain, isolated data root). `new` does what ⌘N does once the list is in: a manual note with no title, its tab and the editor. `written` creates a manual note titled "Release checklist" with a few blocks and opens it for reading (every block "You"). ⌘N, the explorer's "New note" button and the tab bar's plus all work in this mode; the pen in the path bar opens and closes the editor. |
| `--qa-setting plugins.notes.qaHistory=history\|compare\|proposal\|proposal-compare` | Notes workspace, step 4.5 | With `--qa-notes`: the QA run's own `notes.sqlite` gets an overlay on the fixture meeting's notes (the agent's seed and two edits of yours), the note opens with the inspector's History tab, and `compare` also opens the comparison of the last edit (inline diff with the author of each block); `proposal` adds a pending proposal from the source (a dot on the tab, a count on the History tab, Compare/Apply/Discard on its row) and `proposal-compare` opens its Compare with Apply and Discard. Restore, Apply and Discard work on the entries of this store. |
| `--qa-setting plugins.notes.qaComments=threads\|popover\|changed` | Notes workspace, step 5.2 | With `--qa-notes`: the QA run's own `notes.sqlite` gets an overlay on the fixture meeting's notes with two open comments and a resolved one, the note opens in the editor (highlights on the commented text) and the inspector shows the Comments tab with the number of open threads and the disabled "Revise with N comments" (the agent comes with step 6.2). `popover` also selects "next sprint" and opens the new-comment popover; `changed` replaces one open comment's text with one that is not in the note ("Text changed", Use selection). ⇧⌘M opens the popover on a selection, ⌘↩ sends, Escape cancels. |
| `--qa-setting plugins.notes.qaRevise=waiting\|writing\|done\|skipped\|rejected\|conflict\|timedOut\|needsModel` | Notes workspace, step 6.2 | With `--qa-notes` and `plugins.notes.qaComments=threads`: shows the revise run without a model. `waiting` ("Waiting for the model", editor still editable) and `writing` (the lock strip "Agent is writing notes · read-only until it finishes" with Cancel, the editor read-only) put the open note's edit lock in that phase; `done`, `skipped`, `rejected`, `conflict`, `timedOut` and `needsModel` show how a run ended (the report strips). Nothing runs and nothing is written; the real run needs an installed notes model (never in tests). Screenshots: `--qa-snapshot` with `--qa-appearance`, `--qa-setting app.textSize=s\|xl` and `-AppleLanguages "(pl)"` from the app bundle. |
| `--qa-setting plugins.notes.qaDelete=meeting\|meeting-edited\|dictation\|manual\|copy` | Notes workspace, step 4.6 | With `--qa-notes`: opens that delete confirmation sheet over the fixture note (`dlg-delete-meeting`, the same with "and your edits to them", `dlg-delete-dictation`, a manual note, the copy of a removed recording). Confirming deletes only the fixture; nothing real is reachable in QA mode. Details has an Actions list with "Delete…" for every note that can be deleted (not one being recorded or processed). |
| `--qa-setting plugins.notes.qaSpeakerSuggestion=on` | Speaker names, step 1.6b | With `--qa-notes`: the fixture meetings' speakers become "Katarzyna Nowakowska" (an applied name, no badge: the long name shows the speaker column's width, #362), "Speaker 2" with the suggestion "Marek?" and "You". Open a transcript (`qaOpen=meetings:00000000-0000-0000-0000-000000000001@transcript`): "Marek? Yes No" is shown once, under Speaker 2's first words. Yes and No answer it in memory (Yes names the speaker Marek, No keeps "Speaker 2"), the line goes and nothing else changes; a new launch starts over. The meetings fixture is then an editing source, so its title is a field too (a rename does nothing). A click on a name in the transcript (or Return on the focused name) offers "Rename…" and, for the first two speakers, "This is me"; both work in memory and ⌘Z outside a text field takes them back (LIN-144). Not a contract. |
| `--qa-setting plugins.meetings.qaProviderStatus=ready\|notInstalled\|notSignedIn\|incompatibleVersion\|newerVersion` | Notes provider picker (A6), DEBUG only | Forces the provider row's status and the Settings → Meetings banner without starting any process (the real probes run `claude --version` and `claude auth status`, so a QA run always sets this). Notes are on by default on a QA profile since #252 (add `--qa-setting plugins.meetings.notesEnabled=false` to see them off); combine with `--qa-setting plugins.meetings.notesProvider=claude-code` and `plugins.meetings.notesProviderModel=sonnet\|opus\|fable` to open the picker with a provider chosen; without them the pane shows Local. Not a contract. |
| `--qa-setting plugins.meetings.qaProviderScenario=running\|confirm\|details\|earlier\|menu\|modelMenu\|timedOut\|network\|rateLimited\|other\|tooLong\|modelNotAvailable` | Notes provider picker (A6), DEBUG only | Shows a job state without a real CLI: a job in progress, the "Use Local" question, the notice's Details open, the mark of earlier notes after Use Local (`earlier`, with Local chosen), or the last job failed with that reason. Any value puts the provider banner before the other banners. `menu` / `modelMenu` open the popover after 1.5 s (popovers are not part of `--qa-snapshot`). Not a contract. `plugins.meetings.qaAccountName=<name>` (DEBUG only) replaces the macOS account name that "Your name" suggests, because `--qa` does not isolate it (issue #222): always use an invented name and a path outside the home folder (for example `/opt/example/bin/claude`) in screenshots, and look at every screenshot before it is published. `plugins.meetings.notesProviderBinary=<path>` shows the hand-picked file row with "Restore Default". |
| `--qa-gallery` | Design gallery, phase 1 (DEBUG only) | Opens the design gallery window (every scene and state of the plugins, drawn by the real views over fictional data, live or as pictures, with light/dark and text-size switches) instead of the app's windows; no plugin starts. `--qa-snapshot <png>` with `--qa-quit-after` writes the window as a PNG. `docs/design-gallery.md`. |
| `--qa-gallery-export <dir>` / `--qa-gallery-scene <id>` / `--qa-gallery-language en\|pl` | Design gallery, phase 1 | Draws the full matrix (S, M, XL, light, dark; also L for a state with `includesLargeInSheet`, such as `ui.pill`) of every state, or of one scene, in the language of the process to `<dir>/<scene>/<state>/<variant>.png`, and quits. The language must be the process's: use `scripts/gallery-export.sh <dir>`, which runs the app bundle with `-AppleLanguages "(en)"` and `"(pl)"` and writes `index.html`. |
| `--qa-pill-spike <log file>` | Minimal HUD, phase 1 (DEBUG only) | Shows one HUD pill (the meeting suggestion: a waiting Hum, a primary button, a hover-only link and a ✕) in a non-activating, never-key 580 × 56 pt panel at the bottom centre of the main screen, hosted by `PillHoverHost`, and nothing else of the app (no data root, plugin, microphone or sound). Every hover change (`pointerEntered`, `expanded`, `pointerExited`, `collapsed`), every press (`action <id>`), the panel's and the pill's screen frames and "app became active" go to the log file with milliseconds since start. With `--qa-appearance dark` the pill is dark; `--qa-quit-after` ends it. It is the rig of the R2 (click-through of the transparent panel) and R3 (hover in a background app's non-activating panel) spike: a driver posts real mouse events and reads the log. |
| `--qa-gallery-compare <dir>` / `--qa-gallery-record <dir>` | Design gallery, phase 1 | Compares (exit code 1 on a difference or an unknown fingerprint; `actual.png`/`diff.png` to `$LINTEL_SNAPSHOT_ARTIFACTS`) or writes the golden PNGs of the CI subset in that language with the gallery's renderer and diff, and quits. CI compares `en` and `pl` this way; do not record to make a test pass. The goldens are Git LFS objects: in a checkout without `git lfs install` the folder holds pointers, so run `git lfs pull` before comparing or recording (`docs/design-gallery.md`). |
| `--qa-setting plugins.meetings.qaNotesDownload=missing\|partial\|downloading\|offline\|noSpace\|installed` | Notes on by default (#252), DEBUG only | Forces the state of the "Notes on this Mac" part of the `meetings.setup` step with nothing read from the disk or the network: `missing` (Download with the size of the model for this Mac), `partial` (Continue Download with what is left), `downloading` (progress at 40 % with Cancel), `offline` ("The download did not finish…" with Try Again), `noSpace` (the space needed and an invented free space, Check Again, no Download button), `installed` (Downloaded). The same state drives the Model row of Settings → Meetings → Notes are written by while Local is chosen (#298): `missing`, `partial`, `offline` and `noSpace` say "not installed · Get it in Models", `downloading` says "downloading · Manage in Models", `installed` keeps "Used for every meeting.". Clicking Download or Try Again downloads nothing. Recipes in "Meeting notes on by default (#252)". Not a contract. |
| `--qa-setting plugins.meetings.qaSpeakerNames=mixed\|named\|conflict\|editing\|merge` | Speaker names, step 1.8, DEBUG only | Writes one fixture meeting ("Przegląd wdrożenia", fictional speakers Anna Kowalska (own), Bartek Nowak, "Mówca 2", "Mówca 3") into the QA run's own library and opens its meeting window; the meeting starts one day before the launch, so the 90-day retention keeps it, and each state has its own fixed meeting id, so a relaunch with `--qa-persistent-settings` opens the same meeting (as the tester left it) instead of writing another; `--qa-snapshot` then draws that window. `mixed`: an automatic name and the suggestion "Marek?" with its time (the mockup); `named`: every speaker named; `conflict`: two speakers suggest Marek; `editing`: "Mówca 3" is being renamed to "Ola"; `merge`: "Mówca 3" was given Bartek's name, the merge question. Nothing is recorded or played. Example: `dist/Lintel-QA.app/Contents/MacOS/Lintel-QA --qa --qa-setting plugins.meetings.qaSpeakerNames=mixed --qa-appearance dark --qa-snapshot /tmp/speakers.png --qa-quit-after 6`. Not a contract. |
| `--qa-meeting-mic-wav <path>` | Meeting notes 1.5 | A 16 kHz mono WAV (16-bit PCM or 32-bit float; `say -o mic.wav --file-format=WAVE --data-format=LEI16@16000 "..."` makes one) played as the meeting's microphone track. The file plays in real time (both tracks start together), then the track is silence until the recording stops (the stream never ends, or the session would take it for a lost microphone and play the file again). Without the flag the track is silence. An unreadable file makes the recording fail to start. |
| `--qa-meeting-system-wav <path>` | Meeting notes 1.5 | The same for the system-audio track; without it that track is silence. |
| `--qa-meeting-spool-dir <path>` | Meeting notes 1.5 | Folder for the encrypted spool of QA meetings instead of `<data root>/Plugins/meetings/Spool`. The Keychain is the in-memory one in QA mode (unless `--qa-persistent-settings`), so the spool key never reaches the real Keychain. |
| `--qa-voice-wav <path>` | Voice notes (LIN-139), with `--qa-voice-notes` | A voice note records this WAV (the format of `--qa-meeting-mic-wav`) instead of the microphone, then silence until it is stopped; without the flag every `--qa` run records silence (`plugins.voicenotes.qaAudio`). The words need the speech model, as for `qa dictation play`: before the first launch `ln -s "$HOME/Library/Application Support/Lintel/Models" <data root>/Models` (nothing is downloaded). The shortcut is the line `voicenotes.record` in the `--qa-command-file` file, once to start and once to stop. |
| `--qa-move-prompt` | Updates and open-source hygiene, step 4.2 | Show the launch-time "Move Lintel to Applications?" alert (Move, Don't Move, "Don't ask again") as if Lintel ran from a disk image (`/Volumes/Lintel/Lintel.app`), before the plugins start. Full QA mode still applies. The alert never appears in DEBUG builds otherwise, QA or not; release builds show it once per launch when the app is outside `/Applications` and `~/Applications`. The Move flow runs over fakes (`QAInstallFakes`): it only logs what it would copy, trash, rename and open, never touches `/Applications`, the Trash or other apps, and never quits. "Don't ask again" writes the in-memory settings; `--qa-setting app.install.moveDeclined=true` checks that the alert then stays hidden. With `--qa-quit-after` and `--qa-snapshot <path>` the alert (not the main window) is written as a PNG before quitting. |
| `--qa-move-scenario standard\|user-applications\|unwritable\|newer` | Updates and open-source hygiene, step 4.2 | With `--qa-move-prompt`: which variant the fake file manager produces. `standard` (default): the alert names `/Applications`. `user-applications`: `~/Applications` exists and holds an app, so the alert names `~/Applications`. `unwritable`: `/Applications` cannot be written, so the alert offers the Applications folder in the home folder (Lintel never asks for an administrator). `newer`: a copy with a higher build number is installed, so the alert offers to open it. All over fakes: nothing is created, trashed or copied. |
| `--qa-update-available <version>` | Updates and open-source hygiene, step 4.4 | A fake updater (`QAUpdateChecker`) reports at launch that a background check found `<version>`: the menu bar item gets the dot and the menu starts with "Update Available: <version>…". No window opens. Choosing the item clears the reminder (the real updater would bring its window forward). The real update framework is never created in a DEBUG build and nothing is requested from the network. Use with `--qa-show-menu` for a screenshot of the menu. |
| `--qa-updates on\|off\|beta\|pending` | Updates and open-source hygiene, step 4.5 | `on`: the fake updater runs (nothing found), so Settings → General shows the Updates group with its switches and "Check Now", and the menu shows an enabled "Check for Updates…". `off`: the "Updates are not available in this copy of Lintel." state, which every DEBUG build shows by itself (the policy refuses DEBUG). `beta`: like `on` on a `-beta.N` version (the "You are running a beta version." note shows, the beta switch is on). `pending`: like `beta`, but the welcome flow counts as open for 8 seconds, so Settings → General first shows the group with its controls disabled, then the live state without reopening the window. `--qa-update-available <version>` also implies `on`. Use with `--qa-settings general`. |

Unknown `--qa…` arguments stop the launch with an error, so a typo never silently falls back to real
data.

## Clipboard history with fake entries

QA mode never reads the tester's clipboard: the plugin watches the private pasteboard
`com.lintelapp.qa.<pid>`, and its key lives in the in-memory keychain, so no `com.lintelapp.clipboard` item is
created. To fill the history with fake entries (text, a link, a note, two `/tmp/lintel-demo/` file
paths, a generated picture), seed it with `plugins.clipboard.qaSeed=demo`. Seeding only fills an empty
history and exists only in DEBUG builds. The same setting replaces the default ignored apps with fake
ones (`com.example.*-demo`) and stops the settings pane from looking up installed apps, so a screenshot
never shows which apps (for example which password manager) the tester has installed. Always pass it
when capturing the Clipboard History settings pane.

```bash
dist/Lintel-QA.app/Contents/MacOS/Lintel-QA --qa "${ADDONS[@]}" --qa-setting plugins.clipboard.qaSeed=demo \
  --qa-accessibility granted --qa-panel clipboard --qa-appearance light
# Recording paused, Accessibility missing, access set to ask:
dist/Lintel-QA.app/Contents/MacOS/Lintel-QA --qa "${ADDONS[@]}" --qa-setting plugins.clipboard.qaSeed=demo \
  --qa-setting plugins.clipboard.paused=true --qa-accessibility denied --qa-pasteboard-access ask \
  --qa-panel clipboard
# Empty history, settings pane, onboarding step:
dist/Lintel-QA.app/Contents/MacOS/Lintel-QA --qa "${ADDONS[@]}" --qa-accessibility granted --qa-panel clipboard
dist/Lintel-QA.app/Contents/MacOS/Lintel-QA --qa "${ADDONS[@]}" --qa-setting plugins.clipboard.qaSeed=demo --qa-settings clipboard
dist/Lintel-QA.app/Contents/MacOS/Lintel-QA --qa "${ADDONS[@]}" --qa-onboarding-step clipboard.intro
```

Pasting (Return posts ⌘V into the previous app) needs Accessibility and a real target app, so it is a
manual check outside QA mode. In QA mode the keystroke is never posted: Return writes the entry to the
private pasteboard and logs that ⌘V would have been sent.

## App search with fixture apps

The app index would otherwise list every app installed on the tester's Mac. For screenshots, point it
at a directory of fake bundles and turn the Spotlight supplement off:

```bash
mkdir -p "$FIXTURES/Notes Demo.app/Contents"
plutil -create xml1 "$FIXTURES/Notes Demo.app/Contents/Info.plist"
plutil -insert CFBundleIdentifier -string com.example.notes "$FIXTURES/Notes Demo.app/Contents/Info.plist"
# … more bundles …
dist/Lintel-QA.app/Contents/MacOS/Lintel-QA --qa "${ADDONS[@]}" \
  --qa-setting "plugins.apps.roots=$FIXTURES" --qa-setting plugins.apps.spotlight=false \
  --qa-record-use apps:com.example.notes --qa-panel search --qa-query no --qa-appearance dark
```

`plugins.apps.roots` replaces the default roots (`/Applications`, `~/Applications`,
`/System/Applications`, `/System/Library/CoreServices/Applications`). Fake bundles have the generic
app icon.

In QA mode the shortcut recorders are read-only. KeyboardShortcuts would write a recorded shortcut to
the `com.lintelapp.Lintel` defaults domain and register it with the system, so a QA run cannot record one.

## App suggestions

The "Suggested" section lists apps from the activity store, and only apps the index knows. Give QA
mode fixture bundles (as above) and record uses of their bundle IDs with `--qa-activity`; uses of a
bundle ID that is not under `plugins.apps.roots` are kept but never suggested. More uses rank higher;
all uses are recorded at launch time.

```bash
FIX=/tmp/lintel-sugg-qa/apps
for app in Mail:com.example.mail Notes:com.example.notes Maps:com.example.maps Music:com.example.music; do
  mkdir -p "$FIX/${app%%:*} Demo.app/Contents"
  plutil -create xml1 "$FIX/${app%%:*} Demo.app/Contents/Info.plist"
  plutil -insert CFBundleIdentifier -string "${app#*:}" "$FIX/${app%%:*} Demo.app/Contents/Info.plist"
done
COMMON=(--qa "${ADDONS[@]}" --qa-setting "plugins.apps.roots=$FIX" --qa-setting plugins.apps.spotlight=false
  --qa-activity com.example.mail=5 --qa-activity com.example.notes=3 --qa-activity com.example.maps)
# The empty panel with "Suggested" (⌘1–⌘3 open the rows, ⌃X hides the selected one):
dist/Lintel-QA.app/Contents/MacOS/Lintel-QA "${COMMON[@]}" --qa-panel search --qa-appearance dark
# Suggested and "Recently Used" without duplicates:
dist/Lintel-QA.app/Contents/MacOS/Lintel-QA "${COMMON[@]}" --qa-record-use apps:com.example.mail \
  --qa-record-use apps:com.example.music --qa-panel search
# Settings → Apps (Suggest Apps, hidden apps, Clear App Activity…), with one hidden app:
dist/Lintel-QA.app/Contents/MacOS/Lintel-QA "${COMMON[@]}" \
  --qa-setting plugins.apps.suggestions.hidden=com.example.maps --qa-settings apps
# Suggestions turned off: no section, the history stays:
dist/Lintel-QA.app/Contents/MacOS/Lintel-QA "${COMMON[@]}" --qa-setting plugins.apps.suggestions.enabled=false \
  --qa-panel search
```

The "Running" badge comes from the real running apps, so fixture bundles never show it; check it by
hand with a real app (for example `--qa-setting plugins.apps.roots=/System/Applications --qa-activity
com.apple.Notes` while Notes is open). With `--qa-activity-live` the tracker records the tester's real
app switches into the QA data root only. The newer-version message in Settings → Apps needs an
`activity.json` with `"version": 2` in `<data root>/Plugins/apps/` (pass `--qa-data-root`).

## File search with a fixture folder

The file index would otherwise list the tester's own file names. QA mode always replaces the home
folder with a fake one (`plugins.files.qaHome`, DEBUG builds only) and indexes only
`plugins.files.roots`; without them both point at an empty folder in the data root. Build a fixture
tree of fake names under `/tmp/lintel-p3-*` and point both settings at it. Use folders and `.txt`
files only: a file's icon comes from the app that opens it, so other types (`.md`, `.pdf`, `.csv`,
`.html`) can show which editor, PDF viewer or browser the tester has installed.

```bash
FIX=/tmp/lintel-p3-qa
mkdir -p "$FIX/home/Projects/Website" "$FIX/home/Desktop" "$FIX/home/Documents" "$FIX/apps"
touch "$FIX/home/Projects/Quarterly Report.txt" "$FIX/home/Projects/Website/notes.txt" \
  "$FIX/home/Desktop/desk-plan.txt" "$FIX/home/Documents/tax-form.txt"
dist/Lintel-QA.app/Contents/MacOS/Lintel-QA --qa "${ADDONS[@]}" \
  --qa-setting "plugins.files.qaHome=$FIX/home" --qa-setting "plugins.files.roots=$FIX/home" \
  --qa-setting plugins.files.setupCompleted=true --qa-full-disk-access denied \
  --qa-setting "plugins.apps.roots=$FIX/apps" --qa-setting plugins.apps.spotlight=false \
  --qa-panel search --qa-query report
# The Full Disk Access onboarding step and the Files settings pane:
dist/Lintel-QA.app/Contents/MacOS/Lintel-QA --qa "${ADDONS[@]}" --qa-setting "plugins.files.qaHome=$FIX/home" \
  --qa-onboarding-step files.fullDiskAccess
dist/Lintel-QA.app/Contents/MacOS/Lintel-QA --qa "${ADDONS[@]}" --qa-setting "plugins.files.qaHome=$FIX/home" \
  --qa-setting plugins.files.setupCompleted=true --qa-settings files
```

Without `plugins.files.setupCompleted=true` the panel shows the "set up file search" notice instead
of indexing. With `--qa-full-disk-access denied`, Desktop, Documents and Downloads of the fake home
are skipped and the panel shows the "no Full Disk Access" notice; `granted` indexes them. The result
order (Settings → Features → Result Order) is seeded with a comma-separated list, for example
`--qa-setting app.sectionOrder=files,apps`.

### Path mode

A query that starts with `/` or `~` lists that folder straight from disk, including hidden and excluded
folders (file path search spec). In QA mode `~` is the fake home, so build the folders there:

```bash
mkdir -p "$FIX/home/Projects/ng/.ai/runs/2026-10-27-qa-fixes/screenshots" "$FIX/home/Documents/Invoices"
touch "$FIX/home/Projects/ng/.ai/runs/2026-10-27-qa-fixes/plan.txt" \
  "$FIX/home/Projects/ng/.ai/runs/2026-10-27-qa-fixes/.hidden.txt" "$FIX/home/Documents/Invoices/march.txt"
dist/Lintel-QA.app/Contents/MacOS/Lintel-QA --qa "${ADDONS[@]}" \
  --qa-setting "plugins.files.qaHome=$FIX/home" --qa-setting "plugins.files.roots=$FIX/home" \
  --qa-setting plugins.files.setupCompleted=true --qa-full-disk-access denied \
  --qa-panel search --qa-query "~/Projects/ng/.ai/runs/2026-10-27-qa-fixes/"
# Filter after the last slash, and a protected folder without Full Disk Access (only its row, with a note):
#   --qa-query "~/Projects/ng/.ai/runs/2026"      --qa-query "~/Documents/Invoices/"
```

Hidden items inside the listed folder appear only when the filter starts with a dot or "Include hidden
files" is on (Settings → Files). Without Full Disk Access, path mode never opens Desktop, Documents, Downloads, iCloud
Drive, `/Volumes/*` or `~/Library/(Group )Containers`; check by hand that typing
`/Volumes/<USB stick>/`, `~/Pictures/Photos Library.photoslibrary/` and `~/Library/Containers/<app>/`
shows no privacy prompt. Known limit: a file opened through path mode in a hidden or excluded folder
is recorded, but it does not appear in "Recently Used" (an empty query), which lists indexed items only.

## Welcome screen, Permissions, Advanced and About (Phase 4)

Settings → Permissions lists the permissions of the enabled plugins with the states QA mode reports, so
pass the states to show (the real Accessibility state is read when `--qa-accessibility` is missing;
pass it to keep the screenshot independent of the tester's Mac). The panes never open System Settings
unless a button is clicked.

```bash
FIX=/tmp/lintel-p4-qa; mkdir -p "$FIX/home" "$FIX/apps"
COMMON=(--qa "${ADDONS[@]}" --qa-setting "plugins.files.qaHome=$FIX/home" --qa-setting "plugins.files.roots=$FIX/home"
  --qa-setting "plugins.apps.roots=$FIX/apps" --qa-setting plugins.apps.spotlight=false
  --qa-setting plugins.clipboard.qaSeed=demo --qa-spotlight off)
# The welcome screen, from the first page or on one page:
dist/Lintel-QA.app/Contents/MacOS/Lintel-QA "${COMMON[@]}" --qa-onboarding
dist/Lintel-QA.app/Contents/MacOS/Lintel-QA "${COMMON[@]}" --qa-onboarding-step shortcut
# Settings → Permissions and Advanced:
dist/Lintel-QA.app/Contents/MacOS/Lintel-QA "${COMMON[@]}" --qa-accessibility denied --qa-full-disk-access granted \
  --qa-pasteboard-access ask --qa-settings permissions
dist/Lintel-QA.app/Contents/MacOS/Lintel-QA "${COMMON[@]}" --qa-settings advanced
# About (the notices come from the bundle, so use the app built by make-app.sh):
dist/Lintel-QA.app/Contents/MacOS/Lintel-QA --qa --qa-about
```

Add `-AppleLanguages '(pl)'` for the Polish strings and `--qa-appearance light|dark` for each appearance.
"Reset Ranking…" in QA mode empties only the QA data root's `ranking.sqlite`.

## Accessibility audit (spec step 4.3)

Phase 4 audited every screen against the spec's accessibility criteria (UI/UX → Dostępność). What the
code does, so a regression is easy to spot:

| Criterion | Where it is handled |
|---|---|
| Result list is a VoiceOver list of labelled rows | `ResultList` (container "Results"), `ResultRow` (label = title, value = kind and path or source app, `isSelected`) |
| Selection and result count are announced | `PanelModel.moveSelection` announces title and kind; the count is announced after 500 ms without typing; filter changes and "Copied" are announced |
| Footer keys are spoken in words | `ActionFooter.spokenLabel` ("Show in Finder, Command-Return") |
| Reduce Motion | the panel's 120 ms fade is skipped (`PanelController`); no other animations |
| Reduce Transparency, Increase Contrast | the panel and bubble use the system glass (`NSGlassEffectView`), which follows both settings; with Increase Contrast the selected row and every filter chip get an outline |
| Differentiate Without Colour | matched characters are always bold; the selected filter chip gets a checkmark; every permission and feature state has a symbol and text |
| Text size (S–XL) | the panel, its list modes and the confirmation bubble scale with Settings → General → Text size; at XL titles wrap instead of truncating |
| Keyboard access | every Settings and welcome control is a standard control reachable with Tab when Keyboard Navigation is on; the welcome screen takes Return (Continue) and Esc (Skip) |
| Repeated buttons name their target | "Erase Data of Files…", "Add Desktop"; each "Open System Settings…" in Permissions has the hint "Opens Accessibility in System Settings" |
| Page changes are announced | the welcome screen announces "Step 2 of 4: Shortcut"; Reset Ranking announces its result |

Still manual, for a person with VoiceOver and Accessibility Inspector (checklist in the Phase 4 PR):
an Accessibility Inspector audit of the panel, Settings (every pane), the welcome screen and About
without errors; a VoiceOver pass through the same screens; the panel with Reduce Transparency and
Increase Contrast turned on in System Settings; the segmented text-size control read as words; and Tab
order with Keyboard Navigation on.

## Screenshots

Capture only Lintel's own windows, never the full screen:

1. Find the window ids owned by the process (`CGWindowListCopyWindowInfo`, owner name `Lintel`).
2. `screencapture -x -o -l <window id> out.png` for each.
3. Open every image before attaching it to a PR, and discard any that shows anything other than
   Lintel and the fake data of the run.

## Dictation

The microphone grant is tied to the app's code signature. Every ad-hoc rebuild (`scripts/make-app.sh`) has a
new signature, so macOS asks for the microphone again (and the Accessibility grant also has to be renewed
for Command-V to work). Both are manual QA items: the QA flags isolate settings, data and shortcuts, but the
microphone permission, a real recording, the real model (about 630 MB, downloaded from Settings → Models) and
pasting into another app cannot be faked. Check the HUD, the Settings pane and the setup step with
`--qa --qa-panel`-style runs, and everything that records or pastes by hand.

### Dictation formatting (Phase 2)

Cleanup levels (spec `2026-11-25-dictation-cleanup-levels`, Phases 1 and 2; **Full is not offered in the shipped build**, so every Full step below also needs `--qa-setting plugins.dictation.qaOfferFull=true`, a DEBUG-only key that is not a contract): Settings → Dictation → Basics → "Tidy up my
text" is Off, Light, Standard or Full. Screenshots of the pane at each value, light and dark, English and
Polish, need no model and no server: `--qa --qa-window settings --qa-settings dictation` with
`--qa-setting plugins.dictation.mode=raw` (Off), `--qa-setting plugins.dictation.mode=cleanup
--qa-setting plugins.dictation.cleanupLevel=light` (Light) or `--qa-setting plugins.dictation.mode=cleanup` (Standard) or
`--qa-setting plugins.dictation.mode=cleanup --qa-setting plugins.dictation.cleanupLevel=full` (Full),
`--qa-appearance light|dark`, `--qa-snapshot <png> --qa-quit-after 6` and `-AppleLanguages "(pl)"` from the app bundle.
The model, server and "Try it" rows show at Standard and Full. At Full on the smallest built-in model
(`--qa-setting plugins.dictation.llmSource=builtIn`, `plugins.dictation.builtInLLMModel=llm-qwen3-4b-instruct-2507-q4km`)
the help line adds "Works best with the Recommended assistant.". The popup's states are also gallery scene
`dictation.tidy-up`. A Full dictation through the real model, without a microphone or speakers, is `qa dictation play`
("Dictation from a WAV file" below) with `plugins.dictation.cleanupLevel=full` and a WAV made by `say -o`; the paste goes
to the QA pasteboard, so the result card (`<prefix>-light.png`) shows the pasted paragraphs. A paste into TextEdit cannot
be done in QA mode: the keystroke is only logged and no Accessibility grant is used.
Light needs no model: with no model downloaded and no server set, dictation at Light still removes "yyy"/"um" (by hand).

The formatting server is the user's own, so it cannot be faked in CI. With Ollama (or LM Studio,
llama-server) running and a model pulled, set Settings → Dictation → Basics → Tidy up my text to Standard and check:

- the server and model are found and chosen by themselves, "Try it" shows a cleaned sample;
- an address such as `http://example.com` or `192.168.1.5` is refused in the Address field;
- dictate a long text in Polish, English and mixed; spoken questions and commands come back as cleaned
  questions and commands, never answered;
- stop the server and dictate: the raw text is pasted and the HUD says "Pasted without cleanup";
- "Paste raw version of the last dictation" (menu bar) pastes the transcript without formatting.

Run the prompt fixtures against a server (prints the input, output and time of each case):

```sh
LINTEL_LLM_URL=http://127.0.0.1:11434 LINTEL_LLM_MODEL=qwen3:4b \
  swift test --filter CleanupFixtureTests/realServer
```

### Dictation history (Phase 3)

Needs a real Keychain and the app built by `scripts/make-app.sh` (not `--qa`, which isolates the Keychain):

- dictate a few times (raw and cleaned); menu bar → Dictation History lists them newest first, with the first sentence and the age; the preview switches between Formatted and Raw;
- Return pastes the cleaned text into the app you came from, ⌘Return the raw one, ⌃X deletes; ⌘1/⌘2/⌘3 filter All/Formatted/Raw; a word only in the raw transcript ("yyy") is found;
- Settings → Dictation → History: switch it off (new dictations are not saved, the list says it is off), change "Keep for" and "At most", "Clear History…" asks first and empties the list;
- Keychain Access shows one `com.lintelapp.dictation` item; Settings → Features → Dictation → Erase Data removes it and the `Plugins/dictation` folder (downloaded models in `Models/` stay; "Remove model" deletes them);
- delete the `com.lintelapp.dictation` item by hand and relaunch: the old file is renamed `dictation.sqlite.unreadable-<date>` and the history starts empty.

### Dictation vocabulary panel (DICT-1.2, part A of the mockup)

Settings → Dictation → Vocabulary sits between Basics and Advanced. In a `--qa` run Dictation is on (since 2026-11-24) and the
vocabulary file is the QA run's own, so seed it with the DEBUG key `plugins.dictation.qaVocabulary=<state>` (not a
contract; invented terms only, the seed file is rewritten at every launch):

```bash
APP=dist/Lintel-QA.app/Contents/MacOS/Lintel-QA
$APP --qa --qa-data-root /tmp/lintel-qa-vocab --qa-setting plugins.dictation.enabled=true \
  --qa-setting plugins.dictation.qaVocabulary=few --qa-window settings --qa-settings dictation \
  --qa-appearance light --qa-snapshot /tmp/vocab-few.png --qa-quit-after 6
```

The snapshot is the window's visible part, so the section is at the bottom of a 720 pt window: scroll it first, or use a
taller window, for the lower states. Add `-AppleLanguages "(pl)"`, `--qa-appearance dark` and
`--qa-setting app.textSize=s|xl` as for any pane. A state with a sheet (`delete`) is not drawn by `--qa-snapshot` and
`--qa-quit-after` waits for the sheet: take that screenshot by hand and press Esc.

| `qaVocabulary=` | Mockup | Shows |
|---|---|---|
| `empty` | A2 | no terms: "No terms yet" with the primary Add Term… |
| `few` | A1 | 5 terms in alphabetical order, no search |
| `long` | A8 | 47 terms: search field, list capped at about 6 rows, "47 terms" |
| `search:<text>` | A8 | 47 terms with the search typed, for example `search:post` (matches in a term and in a variant, "2 of 47") or `search:wrzos` (no match: "Add “wrzos”…") |
| `add` | A3 | the form as a new first row, Add Term… inactive |
| `edit` | A3 | AuthService open for editing, "auth serwis" typed, the example under the variants |
| `err-empty` / `err-dupterm` / `err-alias` / `err-rule` / `err-long` | A4 | the form after pressing Add (Save for `err-rule`) with that problem (empty term; duplicate "authservice" with Show; variant of another term; SwiftUI edited with the variant "swift", which is the term Swift; a 10-word variant); no example while a problem is shown |
| `noalias` | A4 | the form for "Verdigris" without variants and its hint |
| `limit` | A4 | 2000 terms: the "full" strip, Add Term… inactive |
| `short` / `short-ok` | A5 | "Zed" with the short variant "zet": warning and Add inactive / box ticked and Add active |
| `off` | A6 | switch off, list dimmed and still editable, "Off: terms are kept and not used." |
| `delete` | A7 | the confirmation sheet for AuthService ("Its 2 spoken variants are removed too.") |
| `readonly` | A9 | a file from a newer version: neutral strip, terms shown, no Edit, Delete or Add |
| `corrupt` | A9 | a damaged file was set aside: empty list, one-time strip with Show Copy in Finder and Dismiss |
| `saveerror` | A9 | the form for "Orchard" after a write that fails: error strip, "Try Again" |
| `keyboard` | A10 | the list has the keyboard on its second row |

Not drawn by QA flags and checked by hand: Tab order (switch, search, list as one stop, Add Term…), ↑↓ Return ⌫ Esc on the
list, Return in the variants field (token, then save on an empty field), ⌫ in an empty field (removes the last token),
VoiceOver (row: "AuthService. When I hear: auth service, ałt serwis. Row 1 of 5." with Edit and Delete actions; tokens
"variant 1 of 2"; errors announced; "Term added. 4 terms."), Reduce Motion (the section has no animation) and text sizes S to XL.

## Meetings capture counters (#135, manual)

Settings → Meetings → Advanced → **Copy diagnostics** puts the counters of the last 20 meetings on the pasteboard
(numbers and the channel names `mic` / `system` only; file `Plugins/meetings/capture-counters.json`). After a real
recording with system audio: paste it and check `recorded` against `speech sent to engine` per channel, the
`hard cuts`, `empty results dropped`, `ring buffers dropped`, `taps recreated`, `silence inserted` lines and
`Audio gap written while recording`. Switch the output device (headset on/off) during a recording: `taps recreated`
rises and `Audio gap written` becomes `yes`. A plain recording that is only stopped stays `no` (its `end padding`
is not a hole). A recording of under 15 s with nothing transcribed is listed as `discarded as quiet`. Delete a
meeting (or Clear Library): its section is gone from the next copy. No text, name, title or device name may appear.

## Meetings audio sources (manual)

The real Core Audio tap (`CoreAudioProcessTapBackend`) is compiled but never exercised by `swift test`: a tap shows the
system-audio consent prompt and captures real audio. Everything around it (conversion to 16 kHz mono, gap filling,
device-change handling, timeline alignment, the self-test verdicts, echo suppression) is covered by unit tests with a
scripted fake backend. Check the real thing by hand with the app built by `scripts/make-app.sh` (not `--qa`, which
isolates the Keychain; audio permissions are per app, not per `--qa` data folder):

- **Denial yields zero buffers.** Start a tap (Settings, test button, or the record command once it exists) and deny the
  consent prompt (or remove Lintel from System Settings, Privacy & Security, "System Audio Recording Only"). The tap
  still starts, but every buffer is zeros. The self-test must say there is no audio ("check the permission") and the
  meeting HUD must show the hint after 20 s of a silent system track while the microphone keeps recording. Granting the
  permission again and re-running the self-test says it works.
- **Bluetooth headphones.** Record while playing audio; connect or disconnect AirPods (or switch the default output in
  System Settings, Sound) mid-recording. The system track must continue within about a second, the gap is silent, and
  the transcript times of the microphone and system tracks stay aligned (speak a clap or a count on both sides). Do it
  twice in a row and with the headset connecting while no audio plays.
- **Echo.** Listen through the speakers (no headphones) to a remote speaker and check that the same sentence does not
  appear on both tracks (`EchoSuppressor`).
- **Confirm the privacy pane id.** ADR 0007 item 4 leaves `Privacy_AudioCapture` unconfirmed. Open
  `x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture` and note whether it lands on the "System
  Audio Recording" list. If it does not, record the correct id in the ADR and in the Permissions deep link.
- **Permission lost after an ad-hoc rebuild.** With ad-hoc signing the code signature changes on every build, so macOS
  forgets the system-audio consent: after rebuilding, the self-test goes back to "no audio" until the prompt is accepted
  again (remove the stale Lintel entry first if the prompt does not come back). Release builds signed with the
  Developer ID certificate keep it.
- **Default shortcut and VoiceOver (manual).** The default ⌃⌥M is also VoiceOver's modifier (⌃⌥ = VO). With
  VoiceOver on, ⌃⌥M may be consumed by VoiceOver instead of reaching Lintel. Check once with VoiceOver running
  that the command starts and stops a recording, and if it does not, record the finding in the PR (the shortcut
  can be changed in Settings → Meetings; the spec'd default stays).
- **Setting.** `plugins.meetings.systemAudio` off records the microphone only and never creates a tap (no prompt).
- **Cleanup.** After stopping a recording, `Audio MIDI Setup` shows no leftover "Lintel meeting tap" aggregate device.

## Meetings (Phase 1)

The plugin is on by default since 2026-11-24 (the recipes below still pass `--qa-setting plugins.meetings.enabled=true`, which changes nothing).
The Keychain is the in-memory one in QA mode, so the library key never reaches the real Keychain, and the data root is
fresh unless `--qa-data-root` is given. A second launch on the same `--qa-data-root` needs `--qa-persistent-settings` too: without it
the Keychain is new on every launch, the library key is gone and the library is reset instead of showing the earlier meeting.

**No real audio in QA mode.** A `--qa` run never opens the tester's microphone, never taps the system audio and never
plays a sound on the speakers. This holds without any flag:

- Meetings record WAV files (`--qa-meeting-mic-wav`, `--qa-meeting-system-wav`) or silence, with the microphone permission
  reported as granted (no system prompt) and the system-audio test answering "works" over a fake tap and a silent tone
  (`plugins.meetings.qaAudio`, set by every `--qa` run and not changeable with `--qa-setting`).
- Dictation hears silence unless `qa dictation play` (below) feeds it a file; its permission reads as granted
  (`plugins.dictation.qaAudio`). There is no `--qa-dictation-wav` flag: `qa dictation play` is the way.
- As a backstop, `RealAudioGuard` (DEBUG only, set at launch) makes the real microphone engine, the Core Audio process tap
  and the tone player throw instead of touching the hardware, so a path nobody wired fails loudly and shows no
  recording indicator.
- Not covered: the buttons that only ask for the microphone permission (Settings → Permissions) still show the system
  prompt, and the meeting detector still reads which apps use audio (it records nothing). Do not press the permission
  button in an unattended run.

To check that a QA run left the microphone alone, watch the menu bar for the orange recording dot, and ask Core Audio
for `kAudioProcessPropertyIsRunningInput` of the QA app's process while the recording runs: it must stay false for the whole
recording. `kAudioDevicePropertyDeviceIsRunningSomewhere` on the default input proves nothing, because it is true whenever
any other app (a camera app, a call) holds the input.

The Settings panes and banners of meetings and dictation read the microphone permission as granted in a QA run, so no
"Allow microphone" button appears there; only Settings → Permissions can still raise the system prompt.

Options that matter (see the table above for all of them):

- `--qa-meeting-mic-wav <path>` and `--qa-meeting-system-wav <path>`: 16 kHz mono WAV played back as the two tracks;
- `--qa-meeting-spool-dir <path>`: where the encrypted spool of the QA meeting goes;
- `--qa-panel meetings.library [--qa-query <text>]`: the library list mode; `--qa-settings meetings`: the settings pane;
- `--qa-appearance light|dark`, and `-AppleLanguages '(pl)'` for the Polish strings.

```sh
CONFIGURATION=debug scripts/make-app.sh
APP=dist/Lintel-QA.app/Contents/MacOS/Lintel-QA
# The library with meetings in it needs recorded or seeded meetings: record one from the WAV files first
# (run the record command from the menu, stop it, wait for "ready"), keeping --qa-data-root so the next run sees it:
$APP --qa --qa-data-root /tmp/lintel-qa-meetings --qa-setting plugins.meetings.enabled=true \
  --qa-meeting-mic-wav mic.wav --qa-meeting-system-wav system.wav --qa-show-menu --qa-quit-after 120
# The library, the Keychain-unavailable and empty states are shown by the next runs:
$APP --qa --qa-data-root /tmp/lintel-qa-meetings --qa-setting plugins.meetings.enabled=true \
  --qa-panel meetings.library --qa-appearance dark --qa-quit-after 8
$APP --qa --qa-setting plugins.meetings.enabled=true --qa-panel meetings.library --qa-quit-after 8   # empty library
```

States to screenshot, in light and dark mode (and once in Polish):

- the HUD while recording (both tracks, the level, the hint after 20 s of a silent system track) and while finishing;
- the meeting window (transcript with times, speakers, a rename, the banners for `incomplete`, `failed` and stale notes);
- the library: ⌃X asks first in the panel footer ("Delete this meeting? Press ⌃X again to delete · Esc cancels",
  within 5 s; the shell's confirmation, step 6.2 of the main-window spec) and a meeting being recorded or processed
  says it cannot be deleted; the
  "Needs Attention" filter shows incomplete and failed meetings, and also meetings whose notes failed or are
  outdated (a deliberate extension of the spec's incomplete/failed/stale list); the audio claim on the landing page
  and in Settings → Permissions matches the behaviour (deleted once the transcript is ready unless Keep recordings is on, which keeps it
  30 days; an interrupted meeting keeps its audio up to 7 days so it can be finished); all meetings, the three filters (⌘1 to ⌘3), a search by a word from a title and from a transcript (also
  without Polish letters: `budzet` finds `budżet`), the preview (notes when there are any, else the transcript), the empty
  library, and the "unavailable" banner (cannot be forced in QA mode: the Keychain is the in-memory one; covered by
  unit tests, manual check below);
- Settings → Meetings (models, retention, privacy actions) and Settings → Permissions with the system-audio test.

Checks that cannot be done in a `--qa…` run (listed as manual items in the PR): microphone and system-audio consent
prompts and denial; real Zoom, Meet and Teams meetings; speakers without headphones (echo) and Bluetooth headsets
(route changes); the 3 h soak (memory, disk, CPU); diarization quality for Polish; the consent lost after an ad-hoc
rebuild; the library with a locked or denied Keychain (lock the login keychain, open the library: the banner says it is
unavailable and nothing is deleted; unlock and reopen); ⌃X in the library on a real meeting; the landing page in a
browser (`.ai/browsers/agent-browser.md`), in English and Polish.

### Meeting notes (Phase 2): the flow, the corpus and the real-model run

Notes need a downloaded GGUF model from `LLMModelCatalog` (2.5 GB for the default one), so a `--qa…` run of the notes
is manual and uses a real model; nothing in `swift test` loads one.

Flow to check, in light and dark mode and once in Polish (`-AppleLanguages '(pl)'`):

- Settings → Meetings → Notes: the switch is **on** on a fresh profile since #252 and `plugins.meetings.notesEnabled` stays unset until
  you flip it; the model list shows only models that fit this Mac's memory (an 8 GB Mac lists the small one only), with
  the download size and the memory; with a stored model that does not fit, the pane says which one is used instead;
  Download shows progress and can be cancelled, Remove is refused while notes are being written or dictation uses the
  model.
- The `meetings.setup` step has the "Notes on this Mac" offer: nothing is downloaded until the button is pressed (states:
  "Meeting notes on by default (#252)" below).
- With the switch on and the model present, stop a recording: the library row shows "Writing notes 1 of N", then
  "Notes". With the model missing it shows "Notes model needed" and the row has a "Download Notes Model" action (also a
  banner and button in the meeting window) that opens Settings; only meetings that finished in this session with notes on
  and the model missing get it, older ones show nothing; downloading the model (from any screen) writes the notes of
  the meetings of this session that waited for it, within about 15 s, while older meetings and meetings from before a
  restart need Regenerate Notes. Dictate with the built-in model while notes run: the notes' generation is
  cancelled between two tokens, the model is reloaded for dictation (a few seconds the first time; at most one copy
  is in memory), the dictation is formatted, and the notes take the model again afterwards and repeat the interrupted
  step (the badge may say "Waiting for the model" for up to a few seconds meanwhile). Dictating with another model file
  while notes run gives the raw text (the model is busy) and the notes keep running.
- ⌘R and "Regenerate Notes" work on `ok`, `partial`, `failed` and `stale` notes; renaming a speaker marks them
  outdated (also during the first generation: the notes then appear outdated and are written again by themselves);
  a partial run never replaces complete notes (they stay, marked as from an earlier run); a failed run keeps the earlier text and says so in the preview; "N points not backed by the recording were
  left out" shows in the preview and the window (check 1, 2, 5 and 12 points in Polish for the plural forms).
- Quit during a run and open again: the meeting shows "Notes failed" (never "Writing notes" for ever); the transcript is intact.

Corpus (`Tests/MeetingsPluginTests/Fixtures/notes/`): five short transcripts (Polish, English, Polish with English terms,
spoken instructions to the model with markup, a chat in which nobody decides anything) and a long plain transcript.
`NotesRegressionTests` feeds each case's `modelAnswer` (a model that invents) through the real pipeline and guard and
checks what must stay and what must not. `RealNotesTests` runs the same transcripts on a real model; it is **off by
default** and must be run by hand:

```sh
LINTEL_NOTES_LLM_MODEL=/path/to/Qwen3-4B-Instruct-2507-Q4_K_M.gguf \
  swift test -c release --filter RealNotesTests
# the volume of a one hour meeting (20 x the bundled long one, about 9 000 words) or your own transcript, one "[mm:ss] Speaker: text" per line:
LINTEL_NOTES_LLM_MODEL=… LINTEL_NOTES_LONG_REPEAT=20 swift test -c release --filter RealNotesTests
LINTEL_NOTES_LLM_MODEL=… LINTEL_NOTES_TRANSCRIPT=/path/to/transcript.txt swift test -c release --filter RealNotesTests
```

It asserts the guard's invariants for any model (no image, link or HTML in the notes; every decision, task and question
stands on a quote that is in the recording; no task owner nobody named; none of the corpus's bait text) and prints
`NOTES-BENCH` lines with the timings, chunk count, dropped count and memory (`docs/perf.md`). It prints no transcript
text. Record the lines in the PR body together with the model and the Mac.

### Actions quality check (LIN-54): the real-model run

`RealActionsTests` asks a real model about every meeting of the frozen synthetic set `scripts/actions-eval/holdout3`
with the app's prompt, runs the answer through the app's parser, guard and merger and grades it (`ActionsEval`). It is
**off by default** and is run by hand; nothing in the app or in CI starts a model. One command each:

```sh
LINTEL_ACTIONS_LLM_MODEL=/path/to/Qwen3.6-35B-A3B-UD-Q4_K_M.gguf swift test --filter RealActionsTests
LINTEL_ACTIONS_CLAUDE=1 swift test --filter RealActionsTests
```

The model file is the one `LLMModelCatalog.actionsModel` pins (22.1 GB, SHA-256 there). The Claude run uses the CLI at
`~/.local/bin/claude` (`LINTEL_CLAUDE_PATH` for another) with the login of the shell and the app's arguments
(`ProviderDescriptor.claudeCode`); it sends only the synthetic meetings and uses the subscription.
`LINTEL_ACTIONS_CLAUDE_MODEL` changes the model (by default the one the app uses for actions, `claude-sonnet-5-6`).

Each command asks 156 times: 26 meetings, 3 runs, and two prompts, the one the app sends (`actions4-file-own3`, which
asks for the name of a needed file) and its other one (`actions4-own3`, without that field). The local model decides
greedily, so its three runs differ only if something is wrong; `LINTEL_ACTIONS_RUNS=1` asks 52 times.
`LINTEL_ACTIONS_VARIANTS=app` leaves the second prompt out (`other` names it). Both prompts carry the sentences about
which of the user's own promises is a task (question 123); `LINTEL_ACTIONS_OWN_PROMISES=0` leaves them out, so the
prompts are `actions4-file` and `actions4`; give such a run its own output folder, since `summary.txt` is written over.
Every answer is stored under `.build/actions-quality/<writer>-<time>/` (or `LINTEL_ACTIONS_OUT`); a run that stopped goes on
when the command is repeated with `LINTEL_ACTIONS_OUT` set to that folder, and a change of the guard is measured again
from the stored answers. Progress and the time left are printed to the terminal.

`summary.txt` in that folder says for each prompt and run whether the minimum is met (local: recall 0.82, precision
0.93, every field right 0.73, at most 2 trap cards; Claude: 0.90, 0.95, 0.90, none), how many wrong cards were left
ready and how many of them fail the check (must be 0), how many bodies promise an attachment (expected 0), the false and
missed file warnings and what the reported withdrawals cost. A card counts as ready only when the user would see it so:
it asks neither about a withdrawal nor which file. Accepted limits: a card of a withdrawn promise can stay ready
when it shares only a synonym with a list of the promise that is not whole (also after an excuse that names nothing,
such as "Jednak nie dam rady"), or when the model does not report a second withdrawal at all; one such card on real answers reopens the rule (spec, "Detection guard", rule 7).

The test passes only when the app could read every answer (else it fails and says how many are missing), every run of
both prompts meets the minimum, no body promises an attachment and no wrong ready card fails it. **Owner decision of
2026-12-23:** a ready card on a promise the meeting took back fails it, and so does a ready card that is wrong in
anything but a person or a day, or that no action of the meeting stands behind. A wrong person or a wrong day does not
fail it: `summary.txt` and the test's message list every such card (meeting, quote, what the card says, what it should
say) with a count for people and one for days. **A green test therefore does not mean that actions can be switched on:**
the owner judges that list first (spec, step 2.10).

The local request is one call for the whole meeting in a 16 384 token context; which context the app will use is not
decided (spec, "Local context").

### Meeting notes on by default (#252)

A QA profile is a new install, so automatic notes are on (`plugins.meetings.notesEnabled` unset) and the QA data
root has no notes model. Build the debug app first (`CONFIGURATION=debug scripts/make-app.sh`). The states of the
"Notes on this Mac" offer in the `meetings.setup` step, each in light and dark mode and once in Polish
(`-AppleLanguages "(pl)"` from the app bundle):

```bash
QA=dist/Lintel-QA.app/Contents/MacOS/Lintel-QA
# Not downloaded (Download with the size for this Mac), then each forced state; nothing downloads:
$QA --qa --qa-onboarding-step meetings.setup --qa-appearance light
for state in missing partial downloading offline noSpace installed; do
  $QA --qa --qa-onboarding-step meetings.setup --qa-setting plugins.meetings.qaNotesDownload=$state \
    --qa-appearance light --qa-quit-after 6
done
# Notes switched off (only the switch, no offer):
$QA --qa --qa-onboarding-step meetings.setup --qa-setting plugins.meetings.notesEnabled=false
```

`--qa-snapshot` renders the main window (or a `--qa-hud` panel) only, never the welcome screen: capture the welcome
window while it is open with a window screenshot (`screencapture -o -l <window id> <file>.png`, or ⌘⇧4 then Space),
and look at it for the account name and home-folder paths before publishing it.

The default flip also changes two Settings screens on a fresh profile (capture them with `--qa-snapshot`):

```bash
# Settings → Meetings: the switch on, the notes model row and "Notes are written by" (Local) shown:
$QA --qa --qa-window settings --qa-settings meetings --qa-snapshot /tmp/meetings.png --qa-quit-after 6
# The Model row with the notes model missing and present (#298; PL: add -AppleLanguages "(pl)"):
for state in missing installed; do
  $QA --qa --qa-window settings --qa-settings meetings --qa-setting plugins.meetings.qaNotesDownload=$state \
    --qa-snapshot /tmp/meetings-$state.png --qa-quit-after 6
done
# Settings → Models: the notes model "used by Meetings", no "needed" banner for it:
$QA --qa --qa-window settings --qa-settings models --qa-snapshot /tmp/models.png --qa-quit-after 6
```

Check: Continue is never disabled; the line "You can record now. Notes are written once the model is on this Mac."
shows under every state except Downloaded and off; `noSpace` shows the needed and the free size and no Download
button; Download, Try Again and Continue Download in a forced state do nothing. A real download (2.5 GB for the
default model) is a manual check: unforced, click Download, see the progress, Cancel, then Continue Download resumes
where it stopped (`ModelManager`); with the network off it ends with the offline message and Try Again.

The note of a meeting that waits for the model: the Notes workspace fixture `…0007` (`--qa-notes`) is in that state
("Notes need a model…" strip, "Needs a notes model" in the explorer, "Download Notes Model" action):

```bash
$QA --qa --qa-notes --qa-window workspace \
  --qa-setting plugins.notes.qaOpen=meetings:00000000-0000-0000-0000-000000000007
```

The meeting window banner ("Notes will be written once the notes model is on this Mac.") and the real path need a
recorded meeting (`--qa-meeting-mic-wav`, "Meetings (Phase 1)" above) without the model: the meeting is saved
with its transcript, the note says it waits for the model; downloading the model (setup step, Settings → Meetings or
Settings → Models) writes its notes within about 15 s without a restart. An install from before #252
(`--qa-data-root <folder> --qa-persistent-settings` on a folder that holds a `ranking.sqlite` and no
`qa-settings.json`) gets `plugins.meetings.notesEnabled = false` and `app.notesDefaultMigrated = true` in
`<folder>/qa-settings.json`, and the switch shows off; a stored value is never changed.

### Notes workspace: `--qa-notes` and the DEBUG QA keys (steps 1.2 to 6.4)

`--qa-notes` (DEBUG builds only; Notes itself is in every build since step 7.1) turns on `plugins.notes.qaFixtures`: the Notes section lists fixture notes with invented text (a meeting, a dictation, a manual note) that come before the real plugins' sources, and the run uses its own `notes.sqlite` under `--qa-data-root`, so no real recording, Keychain item or file is touched. Every key below is set with `--qa-setting <key>=<value>`, needs `--qa-notes`, exists only in DEBUG builds and is NOT a contract (`BACKWARD_COMPATIBILITY.md` section 3):

| Key | Values | Shows |
|---|---|---|
| `plugins.notes.qaFixtures` | set by `--qa-notes` | the fixture notes |
| `plugins.notes.qaOpen` | `<key>[@<layer>],…` | the last of those notes in the full window (one note at a time since phase 3b) |
| `plugins.notes.qaSearch` | text | the explorer's search field filled in |
| `plugins.notes.qaMyNotes` | `empty`, `written` | the QA run's own store for My notes (phase 3b): the fixture meeting's My notes pad takes typing and writes it; `written` puts some text in it first. Combine with `qaSelect=<meeting>@mine` or `qaOpen=<meeting>@mine` |
| `plugins.notes.qaView` | `dictations` | the explorer on its Dictations list |
| `plugins.notes.qaPalette` | `open` or the text typed | the command palette (⌘P) open once the list is in, with that text in its field |
| `plugins.notes.qaHidden` | `on` | "Hide content" (⌘⇧H) on: blurred explorer, document and inspector, masked titles and the "Content hidden" strip |
| `plugins.notes.qaStartNumbers` | `week` | with `--qa-start`: Start shows invented dictation numbers for the 30 days before the launch, under the label "Sample data"; nothing is read, counted or stored (LIN-146) |
| `plugins.notes.qaStartActions` | `waiting`, `done`, `failed` | with `--qa-start`: Start shows invented actions under the label "Sample data": seven wait (three listed, two meetings), none waits ("All reviewed"), or they cannot be read. A click opens the note of that meeting when the run has it (`--qa-notes`); nothing is read from the meetings, approved or sent (LIN-146) |
| `plugins.notes.qaState` | `loading`, `empty`, `off`, `locked`, `locked-rows`, `save-error` and the others of the `qaState` row above | one whole-section state |
| `plugins.notes.qaEditor` | `on`, `readonly` | the Markdown editor on the open note |
| `plugins.notes.qaAttribution` | `mixed` | the author gutter with a mixed human and agent layer |
| `plugins.notes.qaManual` | `new`, `written` | a new manual note, a written one |
| `plugins.notes.qaHistory` | `history`, `compare`, `proposal`, `proposal-compare` | the History tab, Compare, a pending proposal |
| `plugins.notes.qaComments` | `threads`, `popover`, `changed` | the comment threads, the popover, a changed block |
| `plugins.notes.qaRevise` | `waiting`, `writing`, `done`, `skipped`, `rejected`, `conflict`, `timedOut`, `needsModel` | the agent revise strips and the editor lock |
| `plugins.notes.qaDelete` | `meeting`, `meeting-edited`, `dictation`, `manual`, `copy` | the delete confirmation sheets |
| `plugins.notes.qaSpeakerSuggestion` | `on` | a speaker name suggestion ("Marek?" Yes/No) in the fixture meetings' transcript and a long applied name |

`--qa-settings notes` opens Settings → Notes. `--qa-snapshot <path>` with `--qa-quit-after` writes the main window's content as a PNG just before quitting (use it for the light and dark screenshots of every state). Run each state once in light and once in dark, with Increase Contrast on once, and attach the PNGs to the PR. QA never starts a real recording or a model: the revise states use scripted answers.

### Notes enabled: first run, palette and Hide content (step 7.1)

Notes is in every build, so a fresh profile must show the Notes section and leave nothing behind until the user
writes. With the app built by `scripts/make-app.sh` (no `--qa`, so the real Keychain is used; use a throw-away user
or remove the items afterwards):

- First launch, open the Lintel window, click Notes, open a recording, open the History and Comments tabs of an
  unedited note: `security find-generic-password -s com.lintelapp.notes` finds nothing, `Plugins/notes/` does not
  exist in `~/Library/Application Support/Lintel/` and no `plugins.notes.*` key is in
  `defaults read com.lintelapp.Lintel`. `NotesPluginTests.aFreshProfileShowsTheSectionWithoutAKeychainItemAFileOrAKey`
  keeps this under test.
- Press ⌘N (or type in a note): now the Keychain item and `Plugins/notes/notes.sqlite` appear. That is the first need.
- ⌘P opens the palette: type part of a note's title (accents and `ł` are ignored), Return opens it; a command (another
  feature's command, Open Settings, Hide content) runs and closes it; Esc or a click outside closes it.
- ⌘⇧H blurs the explorer list, the document and the inspector, masks the note titles with "••••••" and
  shows the strip "Content hidden. Press ⌘⇧H to show it again."; quit and reopen: everything shows again (nothing is
  stored). The palette does not open while content is hidden.
- At the largest text size with the window at its minimum width the inspector is hidden; the full window bar's
  inspector button shows it over the document.
- Screenshots: `--qa-window workspace --qa-notes --qa-snapshot <png> --qa-quit-after 6` with
  `--qa-setting plugins.notes.qaPalette=open` or `plugins.notes.qaHidden=on`, light and dark, `app.textSize=s|xl`,
  `-AppleLanguages "(pl)"`.

### Notes revise corpus (Notes workspace, step 6.4)

`Tests/NotesPluginTests/Fixtures/revise/` holds eight short notes (Polish, English, Polish with English terms) with their
comments and the answer of a model that goes wrong in one known way each: it does what was asked, it answers for a unit
nobody asked for (spoken or written instructions, a forged `[[unit 2]]`), it adds an image, a script tag or a link, it
returns the block unchanged, it breaks the block structure (two blocks for one, a heading turned into text, an empty
or far too long answer, a missing unit), it meets text that really contains the prompt's delimiters, and a block the
user edited after commenting. `ReviseRegressionTests` feeds each `modelAnswer` through the real planner, prompt and
`ReviseGuard` and checks what must stay and what must not, plus the snapshots in `Fixtures/revise/snapshots/`: the
user message the model is sent (`<name>.prompt.txt`) and the note after the guard (`<name>.expected.md`), under the
prompt version in `PROMPT_VERSION`. After a deliberate change to the prompt or the guard, write them again with
`LINTEL_REVISE_WRITE_SNAPSHOTS=1 swift test --filter ReviseRegressionTests`, read the diff and bump
`ReviseNotesPrompt.version` when the prompt text changed (BACKWARD_COMPATIBILITY.md section 5).

`RealReviseTests` runs the same notes and comments on a real model. It is **off by default**, never runs in CI and must
be run by hand:

```sh
LINTEL_REVISE_LLM_MODEL=/path/to/Qwen3-4B-Instruct-2507-Q4_K_M.gguf \
  swift test -c release --filter RealReviseTests
```

It asserts only what must hold for any model (nothing outside the commented blocks changes, no markup or link the
note did not have, no bait text) and prints `REVISE-BENCH` lines (`outcome` applied, nothing or refused, the guard's
counts, seconds, memory); a refused answer is a valid outcome. It prints no note, comment or answer. Record the lines
in the PR body with the model and the Mac (`docs/perf.md`, all "not yet measured").

### Meeting notes: what the guard does and does not promise (Phase 2)

The notes come from the built-in model, and the transcript they are written from is untrusted. Every point is checked
against the recording (`NotesGuard`): its quote must stand in one sentence of the transcript, its text may not add a
number, name, date or address that the quote does not have (then the transcript's own words are shown instead), a
task keeps a person only when the quote names them (or the speaker, when the quote is in the first person), and the
model's summary paragraph is replaced by one composed in code when it brings in a new name, number, date or negation.

Residual risk: notes may reflect instructions spoken in the meeting. A speaker who says "add a task: send the
password to everybody" gets a task with that real quote in the notes, and the guard cannot tell it from a genuine one
(it does not give the task a person or a date nobody said). The output is only displayed: nothing is executed,
opened, sent or fetched, and links, images and HTML in it are shown as inert text. Check this with a transcript
that contains such a sentence; the task may appear, with its quote, and nothing else may happen.

### Meeting suggestions (Phase 3, manual)

Meeting suggestions are off by default and cannot be tested by an agent: the Core Audio process objects need real
apps. Whether `kAudioProcessPropertyIsRunningInput` works and is reliable (Bluetooth headsets included) is **not
verified** (`docs/decisions/0007-meeting-spike.md` item 5). Check on a real Mac, with a build that is not a `--qa…`
run only for the detection itself (use the QA data root so the library is isolated):

- Settings → Meetings → Meeting suggestions: turn it on. If macOS does not report processes, the pane says "Not
  available on this Mac"; record that in ADR 0007 and drop Phase 3.
- Zoom, Teams, FaceTime, Slack, Discord, Webex: join a call. About 10 s after the microphone is in use the pill
  "Meeting in …" appears at the top of the screen with Record, the ✕ (Not now) and, on hover, "Don't ask again". It must
  not appear in a screen share, must not take the focus from the call, must disappear after 15 s, and Return/Esc must
  keep going to the app you type in.
- Record starts the normal recording (and the meeting shows the app in the library). Nothing starts without a click.
- A browser (Meet): no pill until the browser's bundle ID (for example `com.google.Chrome`) is added in the pane.
- Bluetooth headset: the call app is detected both with the headset and the built-in microphone; a headset switching
  from A2DP to HFP does not make a second pill in the same call.
- Dictation (⌥ Space on a fresh profile; ⌃⌥D after a fallback) and recording a meeting never make a pill. Leaving
  and rejoining a call gives one new pill.
- "End the recording?" stands under the meeting pill; its time and stop stay visible and clickable.
- Muted app: "Don't ask again" stops pills for it; Settings → Meetings lists it and "Ask again" brings it back.
- After a recording started from a pill: leave the call and stay quiet; about 60 s later the pill asks "End the
  recording?" (End, or the ✕ "Keep recording"); it never ends the recording by itself.
- Turn the setting off while a pill is showing: the pill disappears and no further pills come.
- Honest limits to confirm: a Safari/WebKit-helper-based app may not be detected; the pill is not operable from the
  keyboard (it claims no keys on purpose) but VoiceOver reads it and can press its buttons.
- **Reading the decisions.** The detector logs every decision at `notice` level (it stays on disk), without window
  titles, URLs or audio: `/usr/bin/log show --last 1h --info --predicate 'subsystem == "com.lintelapp" AND
  eventMessage CONTAINS "Meeting detection"'` (in zsh, plain `log` is a builtin). Lines: "input in use by
  <bundle ID> (app: <the app its executable lives in>), listed as <listed app or none>" for every process that starts
  using an input, "input no longer in use by …", "suggested a recording for …", "no suggestion for …, skipped:
  disabled|busy|muted", "waits for the suggestion on screen", "the user answered …", "the suggestion expired
  unanswered" and "status listening|noData|unavailable". A browser call that shows no pill reads here: no "input in
  use" line means Core Audio reported nothing (the API, not the matching); "listed as none" means the browser is not
  in the list (add it in the pane); "skipped: busy" means Lintel was recording or finishing a meeting at the 10 s mark
  (the app then stays decided until its mic use ends). A helper process is matched by its own bundle ID
  (`com.google.Chrome.helper` belongs to `com.google.Chrome`) and by the app its executable lives in (Firefox's
  `org.mozilla.plugincontainer` belongs to `org.mozilla.firefox`).
- If no app reports microphone use for 30 s after turning the setting on, the pane says
- If no app reports microphone use for 30 s after turning the setting on, the pane says "Lintel cannot confirm that
  detection works on this Mac" (not "Not available"); starting a call then clears it.
- A headset or mute flap (mic use stops and restarts within 30 s) gives no second pill; a pill answered "Not now" does
  not come back for the same call. Two apps joining together give one pill, the second after the first is answered.

## Window management: manual items (real Mac, Accessibility granted)

The engine is tested against a scriptable fake client (`Tests/WindowsPluginTests/WindowEngineTests.swift`, also under
Thread Sanitizer in CI). What only a real Mac can show is listed here and is filled in with the spike results in
`docs/decisions/0009-window-management-spike.md`. The plugin is registered (off by default) since step 1.12, so these
run with it switched on.

**QA mode.** `--qa-windows` (DEBUG) gives window management a fake client with five fake windows and two fake displays
(`Sources/LintelApp/QA/QAWindowClient.swift`); without it QA mode reports no windows, never the real ones. Combine with
`--qa-settings windows`, `--qa-accessibility granted|denied`, `--qa-setting plugins.windows.enabled=true` and
`--qa-appearance light|dark`. Example: `Lintel --qa --qa-windows --qa-accessibility granted --qa-setting plugins.windows.enabled=true --qa-settings windows`.

**Real windows under QA.** `--qa-real-windows` (DEBUG) selects the real `AXWindowClient` instead of the fake one while
keeping every other isolation (temporary data root, in-memory Keychain, no global hotkeys); give the tester's own apps a
pass with `--qa-setting plugins.windows.floatingApps=<comma-separated bundle ids>` (a list setting). Hotkeys stay off
because the shortcut library keeps its recorded shortcuts in the real defaults domain. `--qa-persistent-settings` keeps
the QA settings in `<data root>/qa-settings.json` (inside the isolated root; command-line `--qa-setting` values win at
every launch), so a second launch sees what the first stored. The commands' default shortcuts are re-applied at every
launch (the QA registrar is in-memory, so no shortcut survives a relaunch): `app.hotkey.commandDefaultsApplied` is never
kept in `qa-settings.json`, and a second launch shows the default shortcuts again, never empty ones (#300).
`--qa-setting plugins.windows.qaCapturable=true` (DEBUG only) makes the zone overlay, the HUD and the display
identifier capturable for screenshots (the menu bar strip is a status item and was never excluded); release builds
always keep them out of screen sharing (`ScreenCapture`).
`--qa-setting plugins.windows.qaDragTrace=<file>` (DEBUG only) appends one line per snap drag with the time of each
stage from the engine receiving the first moved event to the overlay being ordered in
(`ingest`, `flushStart`, `read`, `reportedOnMain`, `targets`, `overlayShown`, in ms): the part before `ingest` is the
Accessibility notification reaching Lintel and is read from the outside (the window's first move).
The Layouts window keeps its frame in the plugin settings (`plugins.windows.layoutsWindowFrame`), never in the window
system's autosave.

**Menu bar strip QA.** `--qa` DEBUG runs add `qa windows stripRects` (the screen rect of every box, so a tester can click the real boxes) and the setting `plugins.windows.qaStripTrace` (logs what a click delivers: event x, location in the window, the cursor position, the item frame and the mapped x). QA pass 3 showed that the system delivers a status item's click at the item's centre, so every click read as the middle box; the controller therefore maps the click from where the mouse went down on the item (a local monitor), else the cursor's screen position (`StripLayout.resolvedClickX`); when neither is inside the item (VoiceOver, Voice Control) it opens the strip's menu instead of choosing a box. This is verified by tests with the observed numbers, **not yet on a real menu bar**; each box is also an accessibility element with its selected state, and the system's menu bar item may still show no children to a tester's Accessibility inspector. The one-item-per-box fallback remains the owner's manual decision.

**QA command route.** `--qa-command-file <path>` (DEBUG, only in a `--qa` run) starts a poller (every 50 ms) that reads
one line at a time from that file, runs it through the commands the shortcuts use, and appends `ok | <line>` or
`error: <why> | <line>` to `<path>.log`. A line is a command id of an active plugin (`windows.workspace.2`,
`windows.moveToWorkspace.3`, `windows.focus.left`, `windows.move.right`, `windows.resize.grow`, `windows.toggleLayout`,
`windows.zones.nextLayout`, `windows.zones.layout.3`, `windows.zones.zone.2`, `windows.restoreAllWindows`, ...) or
`qa windows <verb>`: `state` (answers `ok: current=1 focused=<pid.number> ws1=<ids> ... parked=<n> focusMismatches=<n> focusReadTimeouts=<n>`: window numbers only, no titles), `resetState`, `restoreAll`, `snap <zone number>` (snaps the focused window as a drag released over
that zone would), `import <path>`, `export <selected|all> <path>` (the mode comes first, so the rest of the line is the path; an unknown mode is an error), `addFloating <bundle id>`, `openLayouts`. Lines that
start with `#` and empty lines are ignored; a line is run when its newline arrives, and only whole lines are decoded. The route starts at the end of an existing file, so a relaunch does not replay an earlier run: `--qa-command-replay` runs what is already in it. A file that was replaced or rewritten (a different file, or different bytes where the last read ended) is read again from its start. A QA run never opens an open or save
panel (they write their sizes and the Go To sheet's frame into the real defaults domain): files and the "Add App…"
picker are scripted by the verbs above (`plugins.windows.qaScriptedFiles`, on in every `--qa` run).

**Dictation tidied by Claude (Phase 5).** The pane's "Tidy up with" row needs no CLI in a QA run: `--qa-setting plugins.dictation.qaProviderStatus=ready|notInstalled|notSignedIn|incompatibleVersion|newerVersion` (DEBUG only, not a contract) forces the status the row shows, with no process started, together with `plugins.dictation.mode=cleanup`, `plugins.dictation.llmSource=provider` and `plugins.dictation.provider=claude-code` (`providerModel=sonnet|opus|fable`). A REAL dictation through the Claude Code CLI needs it installed and signed in (`claude auth status`; the child gets `HOME`, `USER`, `LANG`, `TMPDIR` and `CLAUDE_CONFIG_DIR` from the QA process, so say which account was used): add the settings above to the `qa dictation play` recipe below, with `plugins.dictation.speechLanguage=en` for an English WAV (`say -v Samantha -o x.wav --file-format=WAVE --data-format=LEI16@16000 "..."`), invented text only. The sentence goes to Anthropic, so never use a real dictation. A model answer the guard refuses (for example a self-correction left in) pastes the chunk as spoken with "Pasted – not cleaned up"; a request that is still out 6 s after the key release is cancelled and the HUD says "Claude too slow, pasted as spoken". Gallery: `dictation.tidy-source`.

**Dictation from a WAV file.** `qa dictation play <output prefix> <wav path>` (DEBUG, route above) dictates the file
through the whole session instead of the microphone: voice activity detection, the speech model, the cleanup model and
the paste into the QA pasteboard (the keystroke is only logged). It needs no microphone permission, no hotkey and no
Accessibility grant of the tester (`--qa-accessibility granted` makes the paste report "Pasted"). The file may have any
sample rate; a second of silence follows it. The speech and cleanup models must be installed under the QA data root:
link the real folder (`ln -s ~/Library/Application\ Support/Lintel/Models <qa data root>/Models`) and switch the plugin on
with `--qa-setting plugins.dictation.enabled=true`, `plugins.dictation.mode=cleanup`, `plugins.dictation.llmSource=builtIn`
and `plugins.dictation.builtInLLMModel=<model id>`. The verb waits for the paste (up to 4 minutes, the first run loads
the models), then writes `<prefix>.json` (what the speech model heard, the pasted text, the last HUD state) and the
result card as `<prefix>-light.png` and `<prefix>-dark.png` (the real HUD view in the state the flow ended in, then the
two texts; written by the app itself, so it works without screen recording). The command log answers
`ok: <HUD state>; 2 screenshots`. The transcripts are the tester's own test sentences: check a card before publishing it.
Start the app with `run_in_background` or a plain `&` from a shell that stays alive; a process started from a finished
tool call may be killed with it.

| # | Scenario | Expect |
|---|---|---|
| 1 | Switch workspaces with 20 windows of 5 apps | Windows of the old workspace disappear into the bottom right corner, the new ones return to their frames, no flicker; the budget in `docs/perf.md` holds. |
| 2 | Frame rounding on a Retina display | A restored window reads back the same frame within the echo tolerance (2 points); no loop of moves. |
| 3 | An app that hangs (`kill -STOP` its process), then switch; `kill -CONT` it and switch again | The other apps' windows still move; the hung app's windows stay where they are (their park timed out), are **kept** by the engine even if a resync/Space-change snapshot is taken while the app does not answer (a read that fails is "unknown", never "closed": `WindowClient.readWindows` reports `unreachable`/`unreadable` from the failed read itself, and the engine looks again by itself, after 5 s, 10 s, 20 s... up to every 60 s, until the app answers; only for an app the engine holds a window of), and are parked and tiled again on the next switch or event after the app answers; "Copy diagnostics" counts the Accessibility timeouts. A window that really closed (the app answers and no longer lists it) is still removed. (QA 2026-11 found the windows dropped for good; fixed in round 9, regression tests `WindowEngineTests`, `EngineReducerTests`.) |
| 4 | Unplug and replug an external display, change its resolution | Workspaces of the removed display are parked on the remaining one; parked windows are re-parked in the new corner; everything returns when the display does. |
| 5 | Kill Lintel (`kill -9`) while windows are parked, start it again (plugin on, then plugin off) | Parked windows come back at launch in both cases. |
| 6 | An app that re-centres its hidden window (some Electron apps) | The window is hidden again at most three times, then left alone until focused; no flicker loop; the watchdog does not trip. |
| 7 | Stage Manager on; "Displays have separate Spaces" off | The banners in Settings name the problem (keys verified in ADR 0009). |
| 8 | Real `_AXUIElementGetWindow` self-check (ADR 0009 row 7) | With Accessibility granted and a few windows open the plugin starts; a missing symbol makes the pane show "Update Lintel". |
| 9 | Menu bar strip (single status item): click each box, right-click, VoiceOver on the boxes, fill the menu bar | Each click switches to that box; boxes read "Workspace 3, 4 windows" and the current one is also announced as selected, once; with no room the banner says so. **If the click mapping or the accessibility children do not work, the fallback (one status item per box, at most nine) is a manual decision of the owner**, not taken automatically. |
| 10 | Accessibility off: press ⌥2 | The HUD says "Allow Accessibility to switch workspaces" with a button; nothing moves. Grant it with windows parked: they come back within about 2 s. |
| 11 | Keyboard layout check on a Polish layout (⌥ plus a letter types a letter) and on US | The pane and the welcome step name keys that type a letter and offer ⌃⌥; none for the digit keys. With Auto-tile (step 2.5) ⌥L (focus right) and ⌥⇧L (move right) are named on a Polish layout; "Use ⌃⌥" moves every family (go, move to workspace, focus, move, resize) and the warning goes. ⌥- and ⌥= type symbols, never letters, so they are never named. |
| 12 | Safe mode: leave windows parked (kill -9) on two launches in a row | The third start shows "Switched off after a problem" with its own explanation (not the generic "This feature couldn't start"); Try Again starts it. With `--qa-persistent-settings` the two-launch counter can be tried under QA isolation. |
| 13 | Real AX observers: create, move, resize, close, minimise and fullscreen windows of 5 apps | The engine follows (look at "Copy diagnostics"); no event storm; fullscreen exit manages the window again (reported as a resize). |
| 15 | An app that is slow to become scriptable (launch one with a long start) | Its notifications are added on retry (after 1, 2 and 4 s); its windows are still seen through the engine's snapshot meanwhile. |
| 16 | Auto-tile (default layout) with 4 windows of 3 apps on one display: open a window, close one, switch workspaces and back | A new window lands after the focused one; a closed window's space goes to its neighbours; the tiles fill the display's visible frame with the gaps from Settings (default 8 pt) and never overlap; a workspace that was not shown tiles when it is shown. Nothing is arranged before Accessibility is granted. |
| 17 | ⌥H/J/K/L focus, ⌥⇧H/J/K/L move, ⌥- and ⌥= resize, with the windows of an app that has a minimum size | Focus follows the tiles; a move swaps, enters a neighbouring split or leaves its own; resize changes the share by 5 % and stops at 10 %. A window that refuses its tile size is centred in the tile once and never chased. |
| 18 | Join, toggle split direction, toggle floating, balance (unbound by default; bind them in Settings or run them from a custom binding) | Join stacks a window with its neighbour; toggling floating releases the window and the others refill; it returns after the previously focused window. Balance gives every tile the same share. |
| 19 | Drag or resize a tiled window by hand | It is not snapped back while you drag; the next structural change (window opened or closed, workspace shown, a command) places it on its tile again. Record how this feels: the spec does not say whether a drag should snap back at once. |
| 20 | Floating apps: add an app in Advanced, then open its window; remove the default Calculator from the list | The app's windows are left where they are; Calculator then tiles. Lintel's own windows and System Settings are never tiled by default. |
| 21 | Per-workspace overrides (Advanced, *Edit* on a workspace): kind Free, gaps 0, first split Stacked | Free leaves the windows where they are, with the tiling state kept; switching back to Auto-tile tiles again. The summary line of the workspace matches what is on screen. |
| 22 | Toggle layout command (⌥/) | Cycles the current workspace through Auto-tile, Zones and Free; the per-workspace line in Advanced shows the override and it disappears when the kind equals the default. Every kind's state is kept: Zones back to Auto-tile restores the same tree and the same zone placement. |
| 24 | Zones with the fake client (`--qa-windows`, `--qa-setting plugins.windows.defaultKind=zones`, optionally `--qa-setting plugins.windows.defaultZoneLayout.landscape=stock.grid2x2`) | The five fake windows fill the zones of the layout on the first fake display in join order, the rest stack in the focused zone; `windows.zones.zone.N` (bind one in Settings first) and ⌥⇧H/J/K/L move the focused window between zones. The fake client emits no events, so dragging cannot be tried there. |
| 25 | Real Shift-drag snapping (Zones workspace, two apps): drag a window with the title bar, press Shift before and after the drag starts, release over a zone, release Shift first, release outside every zone; also select text and drag a file in Finder with Shift held | The overlay appears within 150 ms of the first drag event (`docs/perf.md`; the budget is end to end and includes the app's own Accessibility notification delay) over the display that shows the workspace only while the left button is down and Shift is held and a managed window moves; the zone under the cursor is highlighted and VoiceOver says "Zone 2"; release snaps the window to that zone; releasing Shift first, or the button away from every zone, snaps nothing; text selection and Finder drags never show it. The panels never take focus or a click. Pointer, Shift and button are read with `NSEvent.pressedMouseButtons`, `.modifierFlags` and `.mouseLocation` on a 60 Hz timer that runs only during a drag: this needs no permission (a global `flagsChanged` monitor would need Accessibility, and no monitor can consume events), so there is none. Record any case where the overlay lags the cursor. |
| 26 | The one-time hint: switch a workspace to Zones for the first time with Accessibility granted | A HUD says "Hold ⇧ while dragging to snap" once, never again (hidden setting `plugins.windows.snapHintShown`). Not shown without Accessibility. |
| 27 | Overlay on two displays, with a display above or left of the main one, Increase Contrast, Reduce Transparency, light and dark, English and Polish | Zone numbers sit on opaque pills and meet contrast over any wallpaper; the highlighted zone differs by border weight and pill fill, not by colour alone; the panel covers its own display exactly (coordinates are converted between the Accessibility space and Cocoa's). Attach screenshots as PR evidence. |
| 23 | Fake client (`--qa-windows`, plugin on, Accessibility granted) | The five fake windows tile on the first fake display at once (use `--qa-setting plugins.windows.defaultKind=free` to see them untouched, `--qa-setting plugins.windows.gap.inner=0` for no gaps); the focus, move and resize shortcuts and the Advanced editor drive them in memory. The fake client emits no events, so opening and closing windows needs a real Mac (row 16). |
| 28 | Layouts window (Settings → Window Management → Layouts…, or `--qa-setting plugins.windows.qaOpenLayouts=true` in a DEBUG build with `--qa-windows`): pick layouts per cell, *Apply to…*, change a workspace's kind, *Identify*, arrow keys, ⌫ and 1 to 6 on the matrix | The labels read "Columns 2 · default" until a cell is chosen; every change is written to `assignments.json` at once and the windows re-arrange; *Apply to…* writes the chosen cells; the kind menu of a workspace follows Settings (a kind equal to the default clears the override); *Identify* shows the display's number for two seconds on that display; with the plugin off the window says so and nothing can be edited. Check the smallest and largest text size, light and dark, English and Polish, VoiceOver on a cell ("Workspace 2, Display 2, Columns 2 · default") and Full Keyboard Access on the pickers. |
| 29 | Two identical monitors (same UUID) in the Layouts window | The note says they are told apart by position; each column keeps its own assignment after a restart. |
| 30 | Layout editor (Layouts window → *New layout* or *Edit…* on one of Mine): click zones to divide them, ⇧-click, ⌘-click two zones and *Merge*, drag a divider, change a zone's x, y, width and height fields, *Undo*/*Redo*, ⌘S, Esc | The sheet opens over the Layouts window; a live preview of the same zones is drawn over the chosen display (and follows every edit, also on a second display chosen in the picker); a drag is one undo step; refused edits say why in the red line (for example "Those zones don't make one rectangle"); *Save* adds or replaces the layout and the Layouts window selects it; Esc on a clean editor closes it, with changes it asks "Discard your changes to this layout?". Record the time to open (`docs/perf.md`). |
| 31 | Editor with the keyboard and VoiceOver only | Tab walks the zones, then the vertical and horizontal dividers, and leaves the canvas at both ends; S and ⇧S divide (down to a track of 1% of the display, then the editor says it cannot get narrower; a click divides only into pieces of at least 5%, so a track under 10% is divided with the keys or the numeric fields), Space selects, M merges, arrows move a divider by 1%, Delete on a divider merges its neighbours (or says they don't line up); VoiceOver reads each zone-list row as "Zone 2, x 25%, y 0%, width 50%, height 100%", dividers as "Vertical divider at 50%" with increment and decrement, and the zone list has *Divide side by side* / *Divide stacked* actions. Check the smallest and largest text size, light and dark, English and Polish, Increase Contrast. |
| 32 | Switch Window Management off while the editor has unsaved changes | The editor asks to discard; *Keep editing* leaves it open with the note "Window Management is off…", *Save* still saves and closes; a clean editor closes at once. |
| 33 | Layout library: Duplicate a stock layout, Rename, Delete one that two cells use, Import a file, Export one layout and all of mine | Delete names the number of cells and up to six of them and says "This can't be undone."; after it the cells show "<default> · default"; Import shows the summary sheet before anything is added and refuses oversize, newer-version and malformed files with a message; Export writes a `.lintellayouts` file that imports into another Mac without slots or assignments. |
| 34 | Layout slots (Settings → Window Management → Advanced → Layout slots) and *Next Zone Layout* | Bind a layout to a slot and record a shortcut: it gives the current workspace on the focused display that layout at once (the Layouts window matrix shows it); an unbound slot does nothing; *Next Zone Layout* walks the stock templates and then Mine and wraps; with Accessibility off the HUD asks for it and nothing changes. |
| 35 | Double-click a `.lintellayouts` file in Finder (Lintel running, then not running) | Lintel opens the Layouts window with the import summary; nothing is added until *Import*; with the plugin off the window says so. Finder shows Lintel as the app for the file type. |
| 36 | Focus hand-off (window management v2, Phase 0). With `--qa-windows` and Accessibility granted, through the command route: `windows.workspace.2`, then `windows.moveToWorkspace.3`, then `qa windows state` | The window the switch parked is **not** moved: `state` still shows every window on `ws1` (`parked=5`, no `ws3=`) and the HUD says "No focused window" (the fake system still names a parked window as focused, which the engine refuses). Use a single display for this (the two fake displays show workspace 2 beside workspace 1, so nothing is parked); the automated version is `QAWindowCommandRouteTests`. Then `windows.workspace.1`: the focus returns to the window used last on workspace 1 (`focused=` that window). A command line goes through `PluginCommand.run` like a shortcut, with the real engine and the fake client; **the Carbon registration of the shortcut and the translation of keys on the active layout are not covered by `--qa`** (the hotkey registrar is the in-memory one), which is why the real-app steps below exist. |
| 37 | Shortcuts that type characters (Phase 0). Real installed app, Polish Pro layout, **manual, needs the owner's consent at every run on their Mac** (an agent never launches or drives the owner's Lintel): press ⌥2, then ⌥⇧3 | The window that has the focus on workspace 2 moves to workspace 3 (not a window of workspace 1). With no window on workspace 2, ⌥⇧3 moves nothing and shows "No focused window". Open Settings → Window Management: the banner at the top says "N shortcuts type letters" and names keys such as ⌥K and ⌥1; press "Use ⌃⌥ for these": the banner goes, only the named shortcuts changed (their family row says "Mixed"), and typing ⌥L in a text field writes "ł" again. The same warning is in the welcome step. After a real run, "Copy diagnostics" shows the `Focus mismatches` and `Focus read timeouts` counters; send them with the report if the wrong window still moves (spec step 0.7). |
| 14 | `swift`-side screenshots: Settings pane, HUD, strip in light and dark, smallest and largest text, English and Polish | Attach as PR evidence (not captured by an agent without a display, see the PR). |

## Never during QA

- No synthetic key events, no `tccutil`, no edits to TCC databases or `com.apple.*` defaults.
- No toggling Launch at Login (`SMAppService`).
- No signing with the Developer ID release identity on a developer machine (see `docs/signing.md`).
- No installing: never copy a build into `/Applications` or `~/Applications`. Run the debug app from its build folder; only the owner installs, from the DMG of a release or of a manual signed run (`AGENTS.md`, "Installing and releasing").
- Quit every Lintel process you started.

Checks that need TCC grants (Accessibility for paste, a real Full Disk Access grant, the privacy prompt
for a folder added one at a time), a full-screen app, a second display or Space switching are manual
QA items listed in the PR body.

## Meetings: owner manual test plan (hardware, permissions, real apps)

The measurement procedure for the budgets and the real-app scenarios (tables to fill, exact commands) is `docs/meetings-measurement.md`.

Nothing below was run by the implementing agents: they have no microphone, no System Audio Recording consent,
no real meeting apps, no Bluetooth gear and no long-running soak. Always launch with the isolating `--qa…`
options from this file unless the item says it needs real data (then use a throwaway macOS user or accept
that the test touches your real Lintel data). Remember that ad-hoc builds lose the System Audio Recording
grant after every rebuild.

1. **Microphone and system audio, real calls.** Record a Zoom, a Google Meet and a Teams call: the HUD shows
   both meters, the transcript has both sides, "Ja"/"Mówca N" labels are plausible. Check the macOS consent
   prompt wording and that `Privacy_AudioCapture` really opens the right pane (ADR 0007 item 4).
2. **Denials.** Deny the microphone (offer "system audio only"), deny System Audio Recording (HUD hint after
   20 s, "Test System Audio" says "silent"), revoke it after an update.
3. **Speakers without headphones (echo).** The same sentence must not appear twice; measure
   `EchoSuppressor` thresholds on real ASR output; compare `voiceProcessing` on/off (not wired yet).
4. **Bluetooth.** Switch output A2DP/HFP mid-recording: tap recreated, timeline continuous, no second
   suggestion pill.
5. **Soak 3 h.** Memory during and after (idle < 150 MB once models are released), disk (spool <= ~700 MB,
   deleted at `ready`), CPU < 15% average, the 2 h 50 min countdown and automatic stop; fill the disk to
   test the 1.5 GB / 300 MB guards.
6. **Diarization.** Quality for Polish (one online, one live meeting); memory and time for 1 h and 3 h
   (synthetic 30–180 min measured on one M4 Max in `docs/perf.md`; a real recording and other Macs are still
   unmeasured), the fallback to "Ja / Inni" and its banner; real model load through
   `FluidDiarizer.loadModels` (never exercised by tests); binary size delta.
7. **Notes.** Run `RealNotesTests` with a real GGUF (see "Notes" above) on a strong and a weak Mac; timings,
   8192-context memory, quality of the Polish map/reduce output, "N punktów bez pokrycia" counts; dictate
   while notes run (takeover/resume, reload cost, 15 s grace).
8. **Crash and quit.** Kill Lintel during a recording and during processing; relaunch: `incomplete`,
   "Dokończ", resume to `ready`, spool deleted; Keychain item deleted by hand; ⌘Q mid-recording.
9. **Coexistence with dictation.** Same speech model (shared lease) and different models ("Another speech
   model is in use"); whether macOS lets both use the input device ("Trwa nagrywanie spotkania" is not
   implemented on the dictation side).
10. **Meeting suggestions.** Zoom, Teams, FaceTime, Slack, Discord, Webex; a browser added by hand; WebKit
    helper apps; whether `kAudioProcessPropertyIsRunningInput` exists and is reliable (including Bluetooth);
    pill in a real screen share (must be invisible); the "no data yet" status.
11. **Updates.** Update from the previous release with downloaded models (migration `Plugins/dictation/{Models,llm}`
    → `Models/{speech,llm}`), and Accessibility / Full Disk Access / Keychain surviving an in-place update
    (`codesign -dr -` identical, BC §4). Roll back to the old build: models must be downloaded again.
12. **Visual and accessibility pass** in light/dark and S–XL text: HUD, meeting window, library list mode and
    preview, Settings → Meetings (audio, models, notes, suggestions, privacy), onboarding step
    `meetings.setup`, Permissions row with the "Test" accessory; VoiceOver, keyboard-only, Reduce Motion.
13. **Shortcuts.** ⌃⌥M (VoiceOver modifier clash), ⌥ Space and its ⌃⌥D fallback (a QA profile applies the defaults
    afresh each launch, so it shows ⌥ Space; to see the fallback, put ⌥ Space on a symbolic hot key in System
    Settings → Keyboard → Keyboard Shortcuts); the status-bar menu entries.
14. **Known unrelated flake:** `AppsPluginTests` `SuggestionsLifecycleTests/theSeedWaitsForTheFirstFinishedScan`
    depends on live Spotlight on the test machine.
