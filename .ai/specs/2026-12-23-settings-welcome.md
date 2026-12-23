# Settings on eight pages, welcome, About and empty places in the new look

Extends: `.ai/specs/2026-11-04-lintel-main-window.md` (Settings mode, D3 and D7: the sidebar)
Extends: `.ai/specs/2026-11-24-first-run-onboarding.md` (the look only; its flow and wiring stay there)
Takes one idea from: `.ai/specs/2026-11-24-settings-ia-v2.md` (draft): today's panes shown on new pages

> Status: **design. One assumption waits for the owner: row A below.** Nothing is implemented.
> Tracking: LIN-147. Look: owner-approved mockup 2 (2026-12-23), Figma "Lintel Design System". Needs LIN-144 (buttons, type, layout tokens, sidebar) and #539 (Connected apps, actions settings); step 3 also needs `HumStage` from LIN-145.

## TLDR

**Who:** a person who looks for a setting, and a person who opens Lintel for the first time.
**Today:** settings are 12 panes in five groups, an add-on stands above dictation and meetings, and the cards are drawn by macOS, so they do not follow Lintel's colours, corners or spacing. Welcome, About and the empty places each have their own look.
**Proposed (future behaviour):** eight pages in one list. Every page is drawn by one container: a title, cards with hairlines, one kind of row. Welcome, About and empty places use the same buttons and cards, with Hum where nothing else is happening.
**What does not change:** no setting disappears, is renamed or changes its value, and every link that opens a pane still opens it.

## Decisions and one assumption (2026-12-23)

| # | Decision |
|---|---|
| A | **Assumption, not yet confirmed by the owner; to be answered before step 1:** the new look **and** eight pages now, with today's settings only moved. *The other option:* the new look on today's 12 panes. The full rebuild of the draft of 2026-11-24 is not proposed. |
| B | Settings is one column, 660 pt wide, inside the main window. |
| C | One Hum on a screen at most. While something records, Hum is only in the pill. |

## Scope

**In:** the container and rows of every settings pane; the eight pages, their sidebar and the add-ons' sub-pages; welcome (the flow users see and the five-step window that exists only in the gallery); About; empty places of the main window; the buttons of the window layouts window and the dictation dictionary.

**Out:** moving a single setting between panes, one shared model, retention in one place, search in settings, key migrations (all in the draft of 2026-11-24); wiring the five-step welcome (its own spec, phases 3 and 4); the content of Connected apps (LIN-57); the launcher's empty lists.

**Wording.** Only page names, "Add-on settings", "Open" and the texts that name a page (below) are new here. This spec quotes no sentence that describes what a feature does; the texts come from the string catalog as they are on `main` when a step is built.

## The pages

| Page (en / pl) | Shows today's panes | Id that is stored |
|---|---|---|
| General / Ogólne | `general`, without the updates section | `general` |
| Dictation / Dyktowanie | `dictation` | `dictation` |
| Meetings & notes / Spotkania i notatki | `meetings`, then `notes` | `meetings`, `notes` |
| AI assistant / Asystent AI | `models` | `models` |
| Connected apps / Połączone aplikacje | the pane of #539; the row is absent until that pane is in the app | that pane's id |
| Privacy & data / Prywatność i dane | `permissions` | `permissions` |
| Add-ons / Dodatki | `features`, then the card "Add-on settings" | `features`; a sub-page has its own id (`apps`, `files`, `clipboard`, `windows`) |
| About & help / O programie i pomoc | the updates section, then `advanced` | `advanced` |

- **Stored ids do not change.** `app.mainWindow.settingsPane`, `PluginContext.openSettings` and `--qa-settings` keep today's pane ids. A page is found from the pane, never the other way round, so nothing migrates, and an older version of Lintel opens the same pane, if it has that pane. An id nobody knows behaves as today: a link opens General; a stored one opens the first section of the window, and General only when there is no section.
- **A link to a pane** opens its page. When the page has two parts a link to the first part opens the top of the page with VoiceOver on the page title; a link to a later part scrolls to it, with VoiceOver on its heading. The link to a model's row (`openModels`) works as today.
- **Meetings & notes** shows the two panes one after the other, each with its own Advanced and data card. In the mockup the Notes card stands before Advanced; a plugin's pane is not cut in two for that. The host draws a heading over every part but the first, from the plugin's `displayName`, then the part's banner, then the pane; so the shell knows no plugin id. Notes loses its own heading "Basics", which would stand right under "Notes".
- **Add-ons.** The first card keeps every feature with its switch, Dictation and Meetings included. "Add-on settings" / „Ustawienia dodatków” has a row with "Open" / „Otwórz” for each add-on that has a pane. A sub-page has the title of the pane and a "‹ Add-ons" / „‹ Dodatki” button above it; the sidebar keeps Add-ons selected. Escape does what it does today and is not used for going back.
- **An add-on that is off** still has its row, with "Off", and its sub-page is dimmed as its pane is today.
- **Which page a plugin belongs to comes from its manifest**, never from a plugin id in the shell (the rule of `SettingsSidebarModel`): see Architecture. A plugin that says nothing is an add-on.

### Banners and dots

A banner belongs to a pane, as today (`StatusDerivation`), and stands at the top of its part. On a page with one part that is under the title. On Meetings & notes a banner of Notes stands under the heading "Notes", so it cannot be taken for one of Meetings, and a problem of Meetings never hides it.

**One change:** today the banner stands above the scroll view and is always visible. Now only the page title stays; the banner scrolls with its part. The dot in the sidebar stays visible the whole time.

The sidebar dot is the worst of the page's panes, with error above attention. For Add-ons it covers the features pane and every sub-page, and the row of the add-on has the same dot. The features pane already reports problems of Dictation and Meetings, so one problem can give two dots, as today. A page is dimmed in the sidebar only when all its panes are off, so Meetings & notes and Add-ons never are.

### Texts that name a page

The texts of the app change in step 2, in both languages, together with the pages. The two documents for users change later, in a small PR of their own:

| Where | Today | After |
|---|---|---|
| Texts with an arrow: six after #539 (five today) | "Settings → Window Management", "Settings → Meetings" (two after #539) | "Settings → Add-ons → Window Management" / „Ustawieniach → Dodatki → Zarządzanie oknami”, "Settings → Meetings & notes" / „Ustawieniach → Spotkania i notatki”. General, Dictation and Privacy & data are right already |
| `ShellPaneBanners` | "… in Features to use the shortcut", "Open … in the sidebar to finish setting up" | "… in Add-ons to use the shortcut" / „… w Dodatkach, aby używać skrótu”; "Finish setting up in Settings → <path>." / „Dokończ konfigurację w Ustawieniach → <ścieżka>.”, because add-ons are no longer in the sidebar |
| Buttons "Get It in Models", "Manage in Models", "Open Models" (`ModelChoiceRow`, `MeetingsPlugin+Status`, `DictationPlugin`, `SpeechLanguagesSheet`, the two states in Notes) | the page is called Models | "Get It in AI Assistant" / „Pobierz w Asystencie AI”, "Manage in AI Assistant" / „Zarządzaj w Asystencie AI”, "Open AI Assistant" / „Otwórz Asystenta AI” |
| `README.md`, `docs/index.html` | Features, Models, General → Updates, Permissions, Files | the new names, in a PR that is merged **with the release that has the pages**: both describe the released version, and the website is published from `main` |

A test reads the catalog in both languages: every "Settings → X" that is not about System Settings names an existing page or sub-page, and the old page names stand in no text that sends the user somewhere. The list of keys it checks is written in the test.

## The container

Every pane goes through `SettingsPane` (`Sources/LintelUI/Components/SettingsPane.swift`), which is a `Form` with `.formStyle(.grouped)`. macOS draws the cards of that style itself and ignores our fill and border; the file records it as an exception. The exception goes away.

**`LintelFormStyle`**, a `FormStyle` in LintelUI, replaces `.grouped` in that one place. #539 brings a second `Form` with `.grouped` (`ConnectedAppsPane`); step 1 moves it to `SettingsPane`, and a source test allows `.formStyle(` only there. It goes through `ForEach(sections:)` over the form's content and draws, for each section, its header, one card with its rows, and its footer. The panes keep their `Section { }` code.

| Part | Rule |
|---|---|
| Column | 660 pt, the width of the cards **and** of the banner, centred; in a narrower window it fills the width with at least 24 pt on each side. `SettingsLayout` stays the one owner of the numbers; the difference between column and card (2 × 20 pt, cards of 640) goes, and `SettingsLayoutTests` with it |
| Card | `LintelBrand.card`, hairline border, radius 14, no shadow |
| Row | at least 52 pt high at M, 16 pt inside on each side, label on the left, control on the right, at least 16 pt between them. Height and insets come from the form style, not from the row styles, so a toggle inside another layout does not get them twice. A text field is 180 to 320 pt wide |
| Between rows | a hairline inset by 16 pt |
| Section title | above the card, 13 pt semibold `ink`, 8 pt gap; 24 pt between sections |
| Explanation in a row | under the label, 11 pt, `secondaryText` |
| Note (`SettingsFooter`, an error under a field) | belongs to the row above: no hairline between them, no minimum height. The view marks itself with a container value; the style never guesses from the type |
| Section without rows (collapsed Advanced) | its header only, no empty card |
| Control that does not fit | see below |

**A control that does not fit goes under the label.** A button's text never breaks into lines. This is a view of its own, `SettingsRowLayout` in LintelUI: it first tries label and control side by side, with the control at its one-line width and at least 200 pt (times the text scale) for the label; otherwise the control stands under the label, aligned left. The row styles use it, and so do rows built by hand.

It removes a known defect: at 880×560, text size XL and Polish, the three buttons in Permissions break into three lines each. `PermissionRow` is a hand-made `HStack`, which no style reaches, so step 1 moves it to `SettingsRowLayout`, together with the other hand-made rows that end in buttons: Clipboard (`ClipboardSettingsPane`), Files (the exclusion field), Windows (`+Advanced`, three rows), `signInCard` and `confirmCard` in `ProviderChoiceViews`, the paused and downloading states of `MeetingActionsBanner` (#539) and the rows of Connected apps. A row of buttons without a label (Add App… beside Restore Defaults or Reset List) puts them one under the other when they do not fit.

**What leans on the system form today.** `LabeledContent`, `Toggle` and our `MenuPicker` get their look from the row styles. The rest is changed by hand in step 1:

| What | Where |
|---|---|
| Label on the left only thanks to the system form: wrap in `LabeledContent` | `Picker` in General (1) and Clipboard (2), the address `TextField` in Dictation |
| `.toggleStyle(.switch)`, which wins over the container's style: remove; a source test keeps it out of panes and allows `.checkbox` in sheets | 24 places in 12 files, 2 more with #539 |
| Negative margins that let a selected row and the form's background reach the edges of the card: replace by the mark "to the edges" (below); the content keeps an inset of 16 pt of its own | `VocabularyListView.cardInset` and `cardVerticalTrim`, also in `VocabularyFormView` |
| A negative margin that only undoes the system form's top gap: remove | `headerlessLift` in Advanced |
| Gap tuned to the system form's sections: replace by the 24 pt rule | `SettingsDisclosureSection.collapsedGap` |

A row that is none of these (a list entry, a model's row) is drawn as it is, at the full width of the card inside the 16 pt insets. A row can mark itself **"to the edges"** with a container value; the style then gives it no inset and no minimum height. The dictionary's list and form use it.

**Accessibility stays at least as good as the system form.** A row reads as its label, then its control with that label as its name; section titles are headings; Tab visits the controls from top to bottom; a disabled part is said to be dimmed. Step 1 records the accessibility tree of three panes before and after and puts the difference in the PR.

**Spike first.** The documentation does not settle these; step 1 starts with a throw-away test of each and says in the PR what came out:

| Question | If not |
|---|---|
| Custom views with several rows, or with a whole `Section` inside (`UpdatesSection`), are still seen as rows and sections; `.disabled` and `.opacity` on a `Section` still work | explicit `SettingsCard { }` and `SettingsRow { }` in place of `Section` and `LabeledContent`, pane by pane, the same look |
| A pane keeps its state when a section appears or goes | the same |
| Focus, the shortcut recorders and dragging in Result Order work outside the system form | the same, only for the pane that fails |
| The container values (note, "to the edges") reach the form style from inside a view with several rows | they become parameters of an explicit row (`SettingsRow(note:)`, `SettingsRow(toEdges:)`) |
| `ScrollViewReader` inside `ModelsPane` still scrolls the host's `ScrollView` to a model's row | the reader moves to the host, which gets the row's id from the router |
| The row styles do not leak into sheets, popovers and menus | one modifier, `lintelPlainRows()`, on the content of each sheet and popover that a pane opens |

If the first or the second answer is no, every pane changes and step 1 is split: the container with the shell's panes first, then the plugins' panes.

## Architecture

- **LintelKit, additive:** `SettingsPlacement`, a struct with a page and a position on it (`Int`, lower is higher up), and `PluginManifest.settingsPlacement: SettingsPlacement?`, an init parameter with the default `nil` = add-on. The page is an open set like `SettingsGroup` (raw `String`), with `dictation` and `meetings`. Dictation declares `dictation`; Meetings declares `meetings` at 0 and Notes `meetings` at 10. The voice notes plugin (LIN-139), if it gets a pane, declares `meetings` at 5. `order` is not used for this: it puts Notes first, which is right for the features list. `settingsGroup` stays in the contract, unused by the new sidebar. `BACKWARD_COMPATIBILITY.md` records the new members in the same PR.
- **`SettingsPages`** (LintelApp, pure): from the plugins' items and the shell's panes it gives the pages in their fixed order, the parts of each page, the page of a pane id and the sidebar rows. It replaces the grouping in `SettingsSidebarModel`; the spoken labels and the dots stay there. A page the shell does not know makes the plugin an add-on.
- **State per part.** `SettingsHostModel` has one `paneID`, one banner, one `isBusy` and one live refresh today, and an action in the banner acts on `paneID`. On a page with two parts the button of one would act on the other. The model gets a value per part (`SettingsPartState`: pane id, banner, busy, needs live refresh); `perform` takes the part's id; the refresh after a permission is granted (#71) runs while any part needs it.
- **`SettingsHost`** keeps the one `ScrollView`, draws the page title, then each part: heading (not over the first), banner, pane, dimming and `disabled` for an inactive plugin. The part's rule stays: `settingsPane()` of an inactive plugin opens no store and no Keychain item (`InactiveSettingsPaneTests`). Panes are still built only when their page is shown.
- **Updates.** `UpdatesSection` moves from `GeneralPane` to the top of the page About & help. Its model and keys do not change. The refresh loop that stands on `GeneralPane` today moves with it.

## Welcome

Two flows exist. Users see **the column**: `OnboardingController`, 600 pt wide (intro, the shortcut, one step per plugin that has one, the last page). **The rail window** (820×580, five steps) is in the gallery only. Both get the look; neither changes its steps, their order, what they ask for or when.

| | The column | The rail window |
|---|---|---|
| Hum | 112 pt on the first page (`idle`) and the last (`done`); the steps between have none | 84 pt, `idle`, at the bottom of the rail, in place of the ring at the top; above the download line when there is one. The pages have none |
| Footer | Skip and Back on the left as quiet buttons, the one filled button on the right | Back on the left, the one filled button on the right; no Skip, as today |
| Size | the height of its content, up to the visible height of the screen; then the content scrolls and the footer stays | fixed, as today; the content scrolls and the footer stays |

- **Pages:** title 25 pt, one line of text; steps have one card with a row per thing to allow or download, with `SettingsRowLayout`.
- **Hum** is LIN-145's `HumView` with its poses and its motion, nothing added; with Reduce Motion it stands still. LIN-145 says that `LintelRing` stays on the onboarding pages: this spec replaces that for the rail; the rings on the cards of the pages stay.
- **Test:** every step in Polish at XL fits the width with nothing cut, on a 1280×800 display.

## About

The real app icon, the version, one line, two links and the card with third-party notices, which scrolls inside and can be selected. New title style, links and card; no Hum, because the icon is the figure here.

## Empty places

`EmptyStateView` gets a `figure`: `.none`, `.symbol(name)`, `.ring` or `.hum` (asleep, 84 pt). The default stays `.ring`, so nothing changes by accident. Sentences, help lines and buttons stay as they are: a place that has no button today gets none.

| Place | Figure |
|---|---|
| Nothing in the list yet: all notes, meetings or dictations, also when recording is off | Hum asleep |
| The feature is off ("Meetings are off.", "Dictation is off.") | none; the sentence, its help line and its button |
| The list is empty, and the preview beside it | the preview stays blank, as today |
| "Select a note to read it here" | none |
| Nothing found | none |
| Locked, could not be read, the note is gone | a symbol, never Hum: Hum does not stand beside a problem |

Out of scope: the launcher's empty lists (no room for a figure) and `NoteEmptyState` in the full-window note, which has its own layout and gets only the shared buttons.

Hum asks `HumStage` before it is drawn. While a pill holds Hum, the empty place keeps the space and shows its sentence, so nothing jumps when the recording starts or ends. The shell also turns Hum off in the main window while the welcome window is open ("Show Again"), so two windows never have one each.

## Two more windows

The window layouts window and the dictation dictionary get the shared button styles, the new fields and card corners. No layout change. The `.borderedProminent` buttons in `MeetingHUD` and `SuggestionHUD` belong to LIN-145.

## Settings and data

No new key, no migration, no change of a default. `app.mainWindow.settingsPane` may now hold the id of an add-on whose sub-page was open; it always could, because every plugin has had a pane.

## Risks

| Risk | Answer |
|---|---|
| A setting is lost in the move | A test lists every row title and accessibility identifier of all panes in a fixed set of states (features on and off, each notes provider, permissions granted and not, Advanced open) before and after step 2; the two lists are equal |
| The own container loses what macOS gives for free (focus, VoiceOver, right-to-left) | The spike, the accessibility tree in the PR, QA by keyboard and VoiceOver |
| Two sessions change the same panes (actions settings, Connected apps) | Step 1 touches at least 12 pane files, `MeetingsSettingsPane` among them. So steps 1 and 2 both start after #539 is merged and after the session that owns those files agrees |
| A long page opens slowly | Meetings & notes builds two panes at once. `docs/perf.md` already has the budget "Settings pane switch in the main window < 100 ms", not measured yet. Step 2 adds a signpost from the choice to the first drawn frame and measures it there: release build with QA, median of 10 switches, before and after. Over 100 ms is fixed before merge |
| A user looks for the old name | Order and page names follow what people do, and every text that sends the user somewhere uses the new name |

## Implementation plan

Each step is one PR on its own `feat/` branch with gallery scenes in light and dark, M and XL, English and Polish. Reference pictures change only through the CI workflow, listed under "Golden changes".

1. **The container.** The spike, `LintelFormStyle`, the row and toggle styles, notes, `SettingsRowLayout` with the hand-made rows, everything in the table "What leans on the system form today", Connected apps on `SettingsPane`. After LIN-144 and #539. The panes keep their settings and the sidebar stays. Tests: column and banner share their edges, no button text on two lines in any pane at 880×560, XL, Polish, with the sign-in, confirm, paused and downloading states among the cases; a selected dictionary row reaches both edges of its card; no pane sets its own toggle style; `.formStyle(` stands only in `SettingsPane`; a collapsed section draws no card.
2. **Eight pages.** `SettingsPlacement`, `SettingsPages`, the sidebar, two-part pages, sub-pages, updates on About & help, the state per part, the texts that name a page. After step 1. Tests: page of every known pane id, an unknown id, an unknown page value; links from the launcher, the status item, Dictation, Meetings and Models; the list of all settings before and after; the test of page names; dots and dimming; the button in the banner of Notes does nothing to Meetings and the other way round, and both refresh after a permission is granted. Documents: `docs/qa.md`, the rules `app-shell-windows`, `plugin-contracts` and `ui-layer`, the comment on `SettingsGroup`, and D3 and D7 of the main window spec, marked as superseded.
3. **Welcome, About, empty places, the two windows.** After LIN-145 step 2b, and only when all three pills report to `HumStage`: the old suggestion and the old meeting pill do so after LIN-145 steps 3 and 4, or by the one line each that LIN-145 allows earlier. Tests: one Hum on every screen, none in a window while a pill has it, no Hum beside an error; every welcome step at XL in Polish.

**Rollback:** each step is reverted on its own. Step 2 leaves nothing behind in the settings file.

## Acceptance

- No setting disappears and none is renamed. Links to a given pane work.
- All panes use the shared parts, with no corners or spacing of their own.
- At most one Hum on a screen. While something records, Hum is only in the pill.
- The window layouts window and the dictation dictionary have the same buttons as the rest.
- Welcome fits its window in Polish and at XL.
