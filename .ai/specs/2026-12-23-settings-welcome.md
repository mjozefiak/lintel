# Settings on eight pages, welcome, About and empty places in the new look

Extends: `.ai/specs/2026-11-04-lintel-main-window.md` (Settings mode, D3 and D7: the sidebar)
Extends: `.ai/specs/2026-11-24-first-run-onboarding.md` (the look only; its flow and wiring stay there)
Takes one idea from: `.ai/specs/2026-11-24-settings-ia-v2.md` (draft): today's panes shown on new pages

> Status: **design. No open questions.** Nothing is implemented.
> Tracking: LIN-147. Look: owner-approved mockup 2 (2026-12-23), Figma "Lintel Design System". Needs LIN-144 (buttons, type, layout tokens, sidebar) and, for step 3, `HumStage` from LIN-145 (step 2b).

## TLDR

**Who:** a person who looks for a setting, and a person who opens Lintel for the first time.
**Today:** settings are 12 panes in five groups, an add-on stands above dictation and meetings, and the cards are drawn by macOS, so they do not follow Lintel's colours, corners or spacing. Welcome, About and the empty places each have their own look.
**Proposed (future behaviour):** eight pages in one list. Every page is drawn by one container: a title, cards with hairlines, one kind of row. Welcome, About and empty places use the same buttons and cards, with Hum where nothing else is happening.
**What does not change:** no setting disappears, is renamed or changes its value, and every link that opens a pane still opens it.

## Owner decisions (2026-12-23)

| # | Decision |
|---|---|
| A | The new look **and** eight pages now, with today's settings only moved. *Declined:* the new look on today's 12 panes; the full rebuild of the draft of 2026-11-24. |
| B | Settings is one column, 660 pt wide, inside the main window. |
| C | One Hum on a screen at most. While something records, Hum is only in the pill. |

## Scope

**In:** the container and rows of every settings pane; the eight pages, their sidebar and the add-ons' sub-pages; welcome (the flow users see and the five-step window that exists only in the gallery); About; empty places of the main window; the buttons of the window layouts window and the dictation dictionary.

**Out:** moving a single setting between panes, one shared model, retention in one place, search in settings, key migrations (all in the draft of 2026-11-24); wiring the five-step welcome (its own spec, phases 3 and 4); the content of Connected apps (LIN-57); the launcher's empty lists.

**Wording.** Only page names, "Add-on settings" and "Open" are new here. This spec quotes no sentence that describes what a feature does; the texts come from the string catalog as they are on `main` when a step is built.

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

- **Stored ids do not change.** `app.mainWindow.settingsPane`, `PluginContext.openSettings` and `--qa-settings` keep today's pane ids. A page is found from the pane, never the other way round, so nothing migrates, and an older version of Lintel opens the same pane. An id nobody knows opens General, as today.
- **A link to a pane** opens its page. When the page has two parts the link scrolls to the part and moves VoiceOver to its heading. The link to a model's row (`openModels`) works as today.
- **Meetings & notes** shows the two panes one after the other, each with its own Advanced and data card. In the mockup the Notes card stands before Advanced; a plugin's pane is not cut in two for that. Notes gets the heading "Notes" / „Notatki” in place of "Basics".
- **Add-ons.** The first card keeps every feature with its switch, Dictation and Meetings included. "Add-on settings" / „Ustawienia dodatków” has a row with "Open" / „Otwórz” for each add-on that has a pane. A sub-page has the title of the pane and a "‹ Add-ons" / „‹ Dodatki” button above it; the sidebar keeps Add-ons selected. Escape does what it does today and is not used for going back.
- **An add-on that is off** still has its row, with "Off", and its sub-page is dimmed as its pane is today.
- **Which page a plugin belongs to comes from its manifest**, never from a plugin id in the shell (the rule of `SettingsSidebarModel`): see Architecture. A plugin that says nothing is an add-on.

### Banners and dots

A banner belongs to a pane, as today (`StatusDerivation`), and stands at the top of its part. On a page with one pane that is under the title. On Meetings & notes a problem of Notes stands at the head of Notes, so a problem of Meetings never hides it. The sidebar dot is the worst of the page's panes, with error above attention; for Add-ons it covers every sub-page, and the row of the add-on has the same dot. A page is dimmed in the sidebar only when all its panes are off, so Meetings & notes and Add-ons never are.

### Texts that name a page

Five texts in the catalog name a page. Three of them (General, Dictation, Privacy & data) are right after the change; two are not and change in the same step: "Settings → Meetings & notes" / „Ustawieniach → Spotkania i notatki”, "Settings → Add-ons → Window Management" / „Ustawieniach → Dodatki → Zarządzanie oknami”. A test reads the catalog in both languages: every "Settings → X" that is not about System Settings names an existing page or sub-page.

## The container

Every pane goes through `SettingsPane` (`Sources/LintelUI/Components/SettingsPane.swift`), which is a `Form` with `.formStyle(.grouped)`. macOS draws the cards of that style itself and ignores our fill and border; the file records it as an exception. The exception goes away.

**`LintelFormStyle`**, a `FormStyle` in LintelUI, replaces `.grouped` in that one place. It goes through `ForEach(sections:)` over the form's content and draws, for each section, its header, one card with its rows, and its footer. The panes keep their `Section { }` code.

| Part | Rule |
|---|---|
| Column | 660 pt, centred; in a narrower window it fills the width with at least 24 pt on each side. The banner has the same width: `SettingsLayout` stays the one owner of the numbers |
| Card | `LintelBrand.card`, hairline border, radius 14, no shadow |
| Row | at least 52 pt high at M, 16 pt inside on each side, label on the left, control on the right, at least 16 pt between them |
| Between rows | a hairline inset by 16 pt |
| Section title | above the card, 13 pt semibold `ink`, 8 pt gap; 24 pt between sections |
| Explanation in a row | under the label, 11 pt, `secondaryText` |
| Note (`SettingsFooter`, an error under a field) | belongs to the row above: no hairline between them, no minimum height. The view marks itself with a container value; the style never guesses from the type |
| Section without rows (collapsed Advanced) | its header only, no empty card |
| Control that does not fit | see below |

**A control that does not fit goes under the label.** A button's text never breaks into lines. A row first tries label and control side by side, with the control at its one-line width and at least 200 pt (times the text scale) for the label; otherwise the control stands under the label, aligned left. This removes a known defect: at 880×560, text size XL and Polish, the three buttons in Permissions break into three lines each.

**Rows that lean on the system form.** Most rows are `LabeledContent`, `Toggle` or our `MenuPicker`; they get one `LabeledContentStyle` and one `ToggleStyle` from the form style. Bare `Picker`s (one in General, two in Clipboard) and the bare address `TextField` in Dictation get their label on the left only from the system form; they are wrapped in `LabeledContent`. A row that is neither (a list entry with Remove, a field with Add, a model's row) is drawn as it is, at the full width of the card. `.toggleStyle(.switch)` written in the panes wins over the container's style, so it is removed there, and a source test keeps it out.

**Accessibility stays at least as good as the system form.** A row reads as its label, then its control with that label as its name; section titles are headings; Tab visits the controls from top to bottom; a disabled part is said to be dimmed. Step 1 records the accessibility tree of three panes before and after and puts the difference in the PR.

**Spike first.** Step 1 starts with a throw-away test of four things that the documentation does not settle: custom views with several rows, or with a whole `Section` inside (`UpdatesSection`), are still seen as rows and sections; container values arrive through them; focus and the shortcut recorders work outside the system form; a pane keeps its state when a section appears or goes. If the first or the last fails, the fallback is explicit `SettingsCard { }` and `SettingsRow { }` views in place of `Section` and `LabeledContent`, pane by pane, with the same look. The PR says which way was taken.

## Architecture

- **LintelKit, additive:** `SettingsPlacement`, a struct with a page and a position on it (`Int`, lower is higher up), and `PluginManifest.settingsPlacement: SettingsPlacement?`, an init parameter with the default `nil` = add-on. The page is an open set like `SettingsGroup` (raw `String`), with `dictation` and `meetings`. Dictation declares `dictation`; Meetings declares `meetings` at 0 and Notes `meetings` at 10. `order` is not used for this: it puts Notes first, which is right for the features list. `settingsGroup` stays in the contract, unused by the new sidebar. `BACKWARD_COMPATIBILITY.md` records the new members in the same PR.
- **`SettingsPages`** (LintelApp, pure): from the plugins' items and the shell's panes it gives the pages in their fixed order, the parts of each page, the page of a pane id and the sidebar rows. It replaces the grouping in `SettingsSidebarModel`; the spoken labels and the dots stay there. A page the shell does not know makes the plugin an add-on.
- **`SettingsHost`** keeps the one `ScrollView`, draws the page title, then each part: banner, pane, dimming and `disabled` for an inactive plugin. The part's rule stays: `settingsPane()` of an inactive plugin opens no store and no Keychain item (`InactiveSettingsPaneTests`). Panes are still built only when their page is shown.
- **Updates.** `UpdatesSection` moves from `GeneralPane` to the top of the page About & help. Its model and keys do not change.

## Welcome

Two flows exist. Users see the single column of `OnboardingController` (intro, the shortcut, one step per plugin that has one, the last page). The window with the step rail is in the gallery only. Both get the look; neither changes its steps, their order, what they ask for or when.

- **First and last page:** Hum at 112 pt, listening on the first, done on the last; title 25 pt, one line of text.
- **Steps:** title, text, one card with a row per thing to allow or download. Rows are the settings rows, with the same rule for a control that does not fit.
- **Footer:** Skip and Back on the left as quiet buttons, the one filled button on the right. The footer is always visible; the content scrolls above it when it has to.
- **Step rail (gallery window):** Hum at 84 pt at the bottom of the rail, in place of the ring at the top. A page there has no Hum of its own.
- **Size:** the window takes the height of its content up to the visible height of the screen. Test: every step in Polish at XL fits the width with nothing cut, on a 1280×800 display.
- Hum moves only while it appears; with Reduce Motion it stands still.

## About

The real app icon, the version, one line, two links and the card with third-party notices, which scrolls inside and can be selected. New title style, links and card; no Hum, because the icon is the figure here.

## Empty places

`EmptyStateView` gets a `figure`: `.hum` (asleep, 84 pt), or `.ring` as today. The default stays `.ring`, so nothing changes by accident.

| Place | Figure |
|---|---|
| A list with nothing in it yet (no notes, no meetings, an empty folder) | Hum asleep, one sentence, one button |
| The list is empty and the preview beside it | the preview stays blank, as today |
| "Select a note to read it here" | the sentence only; the list beside it is not empty |
| Nothing found | the sentence and its button, no figure |
| Locked, could not be read, the note is gone | the sign and the sentence, never Hum: Hum does not stand beside a problem |
| Empty lists in the launcher panel | unchanged: there is no room for a figure |

Hum asks `HumStage` before it is drawn. While a pill holds Hum, the empty place keeps the space and shows its sentence, so nothing jumps when the recording starts or ends.

## Two more windows

The window layouts window and the dictation dictionary get the shared button styles, the new fields and card corners. No layout change. The three remaining `.borderedProminent` buttons in Meetings (`MeetingHUD`, `SuggestionHUD`, `ProviderChoiceViews`) belong to LIN-145 and the actions work, not here.

## Settings and data

No new key, no migration, no change of a default. `app.mainWindow.settingsPane` may now hold the id of an add-on whose sub-page was open; it always could, because every plugin has had a pane.

## Risks

| Risk | Answer |
|---|---|
| A setting is lost in the move | A test lists every row title and accessibility identifier of all panes before and after step 2; the two lists are equal |
| The own container loses what macOS gives for free (focus, VoiceOver, right-to-left) | The spike, the accessibility tree in the PR, QA by keyboard and VoiceOver |
| Two sessions change the same panes (actions settings, Connected apps) | Step 1 changes the container and four rows, not the panes. Step 2 starts after #539 is merged |
| A long page opens slowly | Meetings & notes builds two panes at once. Step 2 measures the time from click to drawn page against today's Meetings; more than 100 ms on top is fixed before merge |
| A user looks for the old name | Order and page names follow what people do; "Permissions" and "Models" stay as section titles on their pages |

## Implementation plan

Each step is one PR on its own `feat/` branch with gallery scenes in light and dark, M and XL, English and Polish. Reference pictures change only through the CI workflow, listed under "Golden changes".

1. **The container.** The spike, `LintelFormStyle`, the row and toggle styles, notes, the rule for a control that does not fit, the four wrapped rows. Today's panes and the sidebar stay. Tests: column and banner share their edges, no button text on two lines in any pane at 880×560, XL, Polish; no pane sets its own toggle style; a collapsed section draws no card.
2. **Eight pages.** `SettingsPlacement`, `SettingsPages`, the sidebar, two-part pages, sub-pages, updates on About & help, the two texts that name an old page. After #539. Tests: page of every known pane id, an unknown id, an unknown page value; links from the launcher, the status item, Dictation, Meetings and Models; the list of all settings before and after; the arrow test; dots and dimming; `docs/qa.md` and `.claude/rules/app-shell-windows.md` say the new pages.
3. **Welcome, About, empty places, the two windows.** After LIN-145 step 2b. Tests: one Hum on every screen, none in a window while a pill has it, no Hum beside an error; every welcome step at XL in Polish.

**Rollback:** each step is reverted on its own. Step 2 leaves nothing behind in the settings file.

## Acceptance

- No setting disappears and none is renamed. Links to a given pane work.
- All panes use the shared parts, with no corners or spacing of their own.
- At most one Hum on a screen. While something records, Hum is only in the pill.
- The window layouts window and the dictation dictionary have the same buttons as the rest.
- Welcome fits its window in Polish and at XL.
