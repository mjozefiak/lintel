# Settings on six pages and Add-ons, welcome, About and empty places in the new look

Extends: `.ai/specs/2026-11-04-lintel-main-window.md` (Settings mode, D3 and D7: the sidebar)
Extends: `.ai/specs/2026-11-24-first-run-onboarding.md` (the look only; its flow and wiring stay there)
Changes: `.ai/specs/2026-12-09-post-meeting-actions.md` (Connected apps is a part of the page Actions, not a page of its own; a model on this Mac that the user chose for actions wins over the writer of the notes)
Changes: `.ai/specs/2026-12-23-voice-notes.md` (its settings are sections of Meetings & notes, not `embeddedSettings`)
Takes from: `.ai/specs/2026-11-24-settings-ia-v2.md` (draft): sections in place of panes, one home for a setting, search. Where the two differ, this one is right.

> Status: **design, layout chosen by the owner on 2026-12-23.** Nothing is implemented; the code starts after beta 3.
> Tracking: LIN-147. Look: owner-approved mockup 2 (2026-12-23), Figma "Lintel Design System". Needs LIN-144 (buttons, type, layout tokens, sidebar) and #539 (Connected apps, actions settings); step 5 also needs `HumStage` from LIN-145.

## TLDR

**Who:** a person who looks for a setting, and a person who opens Lintel for the first time.
**Today:** settings are 12 panes in five groups. An add-on stands above dictation and meetings, the microphone and the model are chosen in two or three places, and the cards are drawn by macOS, so they do not follow Lintel's colours, corners or spacing. Welcome, About and the empty places each have their own look.
**Proposed (future behaviour):** six pages and Add-ons. Dictation, meetings and actions have a page each; the voice and the models, the shortcuts, and the rest are one page each. What is rarely used waits under "More options". Every page is drawn by one container. Welcome, About and empty places use the same buttons and cards, with Hum where nothing else is happening.
**What does not change:** no setting disappears, and every link that opens a pane still opens the right place. Nothing starts to leave the Mac because of the move.

## Decisions (2026-12-23)

| # | Decision | Whose |
|---|---|---|
| A | **Layout 1, the shorter version: six pages and Add-ons.** It replaces the earlier assumption of eight pages. *Not chosen:* one page with search; pages by kind of thing. | owner |
| B | Settings is one column, 660 pt wide, inside the main window. | owner |
| C | One Hum on a screen at most. While something records, Hum is only in the pill. | owner |
| D | **A connection that does not work yet is not shown in the app** (Linear, Jira, Google, Zapier). Its row comes with the release in which it works. No "Planned" rows. | owner |
| E | The same rule for the providers of the text model: only the ones that work are listed. | assumption |
| F | The switches that turn Dictation and Meetings off as a whole move from Features to the end of "More options" on their own pages. The mockup does not draw them. | assumption |
| G | Every setting of today that the mockup does not draw stays, under "More options" of its page; Speaker separation and the shortcut of the meetings list are visible, because their neighbours are. The permissions of an add-on show only while it is on. Removing a setting is a question to the owner, never part of a step. | assumption |
| I | **A model on this Mac that the user chose for finding actions wins, also when Claude writes the notes.** This replaces the rule that notes by Claude always send actions to Claude too (the Writer rules of the actions spec, D8). Without a choice for actions, that rule and D11 stand. | owner |
| H | **Different choices of the text model stay apart after the update.** They are joined only when the user clicks, after one sentence that says what goes out and to whom. | owner |

## Scope

**In:** the container and rows of every settings pane; the six pages, Add-ons and its sub-pages; one choice of microphone, speech model and text model; search in Settings; shortcuts in one place, with conflicts; welcome (the flow users see and the five-step window that exists only in the gallery); About; empty places of the main window; the buttons of the window layouts window and the dictation dictionary.

**Out:** removing a setting or changing a default; new retention rules; how a provider or a connected app works (their own tickets; this spec gives them the place); wiring the five-step welcome (its own spec, phases 3 and 4); the launcher's empty lists.

**Wording.** Only page names, "More options", "Open" and the texts that name a page (below) are new here. This spec quotes no sentence that describes what a feature does; the texts come from the string catalog as they are on `main` when a step is built.

## The pages

| Page (en / pl) | Id that is stored | Opens from today's pane |
|---|---|---|
| Dictation / Dyktowanie | `dictation` | Dictation |
| Meetings & notes / Spotkania i notatki | `meetings` | Meetings, Notes |
| Actions / Akcje | `actions` (new) | the actions settings and Connected apps of #539 |
| Voice & models / Głos i modele | `models` | Models |
| Shortcuts / Skróty | `shortcuts` (new) | none; new page |
| General & privacy / Ogólne i prywatność | `general` | General, Permissions, Advanced |
| Add-ons / Dodatki | `features`; a sub-page has its own id (`apps`, `files`, `clipboard`, `windows`) | Features, Apps, Files, Clipboard, Window Management |

The sidebar has a search field, the first three pages, a hairline, the next three, and Add-ons at the bottom. The hairline and the place of Add-ons are the only grouping; there are no group titles.

- **Actions is absent until actions are released** (`ActionsReleaseGate`). Until then there are five pages and Add-ons, and nothing on another page mentions actions.
- **A row that waits for its feature** stays out the same way: voice notes (LIN-139), "Count words and minutes" (LIN-146).

### Where today's settings go

"More" means under "More options" / „Więcej opcji”, folded when the page opens. A page has at most one fold, so the cells of a page in this column are one list; General & privacy has two, after the first group and after Updates, as in the mockup. The mockup says „Więcej”; the longer name reads better to VoiceOver.

| Page | Group and visible rows | More |
|---|---|---|
| **Dictation** | Dictate (shortcut) · Tidy up my text · *Model ›* · Vocabulary (count, Add Term…; "Open" shows the list) | |
| | *History:* Keep a history · Keep for | At most · Restore the clipboard after pasting · Dictation on or off |
| **Meetings & notes** | *Recording:* Record meeting (shortcut) · Suggest recording when a meeting starts · Your name | |
| | *After the meeting:* Write notes after each meeting · *Model ›* · *Actions ›* | |
| | *Keeping:* Keep meetings for · Keep recordings | Remind me to say I am recording · From the conversation (names) · Reduce echo from speakers · Show today's meetings on Start (LIN-146) · Apps you muted · Other apps that count as meetings · Wrap lines · Capture diagnostics · Meetings on or off · Voice notes on or off (when released) |
| | *Voice notes*, when released: shortcut · how new notes are arranged · *Model ›* · Keep voice notes for · Keep their recordings for | |
| **Actions** | Find actions after each meeting · *Model ›* · Keep done actions in the inbox for · Use my calendar for meetings | |
| | *Connected apps:* the apps that work in this version, each with its state, one button and its own options (for example "Send emails from") | |
| | What Lintel prepares and what waits for the user's approval (read only) | |
| **Voice & models** | Input device · Languages | |
| | *Speech to text:* the speech models with Download, Remove and the choice, "Use Downloaded Model" when a folder was picked · Speaker separation | Choose Folder…, for each model |
| | *Notes and tidying* (with "and actions" once actions are released): the text models and the choice; *another model for some jobs*. The row of a provider keeps all it says today: its state, Check Again, the sign-in command, what leaves the Mac with **Details**, before and after the choice, and the lines about the last meeting and earlier notes | Server address, one row for each job that has its own (dictation, actions), named after it · Claude program file (meetings) · Try it · Storage, Show in Finder |
| **Shortcuts** | Dictate · Record meeting · Record a voice note (when released) | |
| | *Less used:* dictation history · paste the last dictation unedited · the list of meetings | |
| | *Add-ons:* clipboard history · Launcher shortcut, with Open Keyboard Settings when Spotlight has the keys · *Window Management ›* | |
| **General & privacy** | Open at login · Show icon in the Dock · Text size | Show the welcome again |
| | *Permissions:* Microphone · Accessibility · System audio recording, with Test System Audio · the permissions of the add-ons that are on · Check Again | |
| | *Your data:* Count words and minutes (LIN-146) · Export All Notes… · Erase Data… | |
| | *Updates:* Version with Check Now, or the note that this copy has no updates · About… | Check automatically · Download and install automatically · Include beta versions |
| **Add-ons** | Clipboard · Apps · Files · Window Management, each with a switch and "Open" | Result order, Restore Default Order (with two or more searching add-ons on) · Reset Ranking… |
| | *Shortcuts:* clipboard history · Launcher shortcut | |

- **One home.** A stored value is changed in one place. "*Model ›*" and "*Actions ›*" only say what is chosen and open that place. The one exception is a **shortcut**: the main ones stand on the page of their feature and again on Shortcuts, as the same recorder over the same stored key.
- **Rows that merge.** Today Input device, Speech model, Languages and Test System Audio stand twice, and a text model is chosen in up to four places. Test System Audio is one row, in Permissions, from step 2B on (assumption). Step 3 makes one row of each of the others (see "One choice for all jobs").
- **Erase Data…** opens one sheet that lists what can be erased, with today's names: all data of Dictation or only its history; all data of Meetings or only the library, the temporary or the kept recordings; the numbers of Start ("Clear Numbers…" of LIN-146); note data; voice notes, when released; the data of each add-on. Each line opens the confirmation that exists today; its text and what it erases do not change here. An add-on's own page keeps its button too.
- **Vocabulary** opens as a sub-page of Dictation: "‹ Dictation" / „‹ Dyktowanie”, Use vocabulary, search, the list and the form of today.
- **An add-on's page** is its pane of today, whole, as a sub-page of Add-ons: the title of the pane and "‹ Add-ons" / „‹ Dodatki” above it; the sidebar keeps Add-ons selected. "Open" also works for an add-on that is off: its page is dimmed as today. Escape does what it does today and is not used for going back.
- "Always on" beside Notes is a label, not a setting, and goes with the Features pane.

### Links and stored ids

- `app.mainWindow.settingsPane`, `--qa-settings` and the id the shell passes for `PluginContext.openSettings` stay **today's** ids; a page is found from the id. `notes` opens Meetings & notes at "After the meeting"; `permissions` opens General & privacy at Permissions; `advanced` opens it at Updates. Nothing migrates.
- The window stores the id of the page, or of an add-on's sub-page. An older version of Lintel knows every id but `actions` and `shortcuts`, and treats those as any unknown id today: a link opens General; a stored one opens the first section of the window.
- A link to a part of a page scrolls to it, with VoiceOver on its heading. If the target stands under More options, the fold opens. `openModels` still ends on the model's row, on Voice & models.

### Banners and dots

A banner says that something has to be done: a permission, a model, a failure, "this feature is off". It stands under the title of the page of its feature. "Ready" gets no banner. When two features of one page have something to say (Meetings and Notes), there are two banners, each with the name of its feature, so one never hides the other.

**One change:** today the banner stands above the scroll view and is always visible. Now only the page title stays. The dot in the sidebar stays visible the whole time.

The dot is the worst state of what the page shows, with error above attention. A missing permission gives a dot and a banner on the page of the feature that needs it, and marks the row in Permissions without a second dot in the sidebar. For Add-ons the dot covers every add-on that is on, and the row of the add-on has the same dot. A page is never dimmed in the sidebar; a feature that is off dims its rows on the page, and they cannot be used, because their controls would open its stores; the switch and the shared values stay usable, and the banner offers "Turn On".

### Texts that name a page

The texts of the app change in the step that brings the pages, in both languages. The documents for users change later, in a small PR of their own:

| Where | Today | After |
|---|---|---|
| Slot of a layout | Settings → Window Management | Settings → Add-ons → Window Management / Ustawienia → Dodatki → Zarządzanie oknami |
| Notes are off for this meeting | Settings → Meetings | Settings → Meetings & notes / Ustawienia → Spotkania i notatki |
| Who finds actions (#539) | Settings → Meetings | Settings → Voice & models / Ustawienia → Głos i modele |
| Shortcut step of the welcome | Settings → General | Settings → Shortcuts / Ustawienia → Skróty |
| Permissions in the rail window | Settings → Privacy & data | Settings → General & privacy / Ustawienia → Ogólne i prywatność |
| Dictation history is off | Settings → Dictation | no change |
| `ShellPaneBanners` | "… in Features to use the shortcut", "Open … in the sidebar to finish setting up" | "… in Add-ons …" / „… w Dodatkach …”; the banner stands on the add-on's own page, so the second sentence goes |
| Buttons "Get It in Models", "Manage in Models", "Open Models" | the page is called Models | "Get It in Voice & Models" / „Pobierz w Głosie i modelach”, "Manage in Voice & Models" / „Zarządzaj w Głosie i modelach”, "Open Voice & Models" / „Otwórz Głos i modele” |
| `README.md` | Features, Models, General → Updates, Permissions, Files | the new names, in a PR that is merged **with the release that has the pages**, because it describes the released version |

A test reads the catalog in both languages: every "Settings → X" that is not about System Settings names an existing page or sub-page, and the old page names stand in no text that sends the user somewhere. A path put in at run time (`%@`) is checked on the banner itself.

## One choice for all jobs

**One row is a view of the choices that exist, not a new stored value.** Every job keeps its own keys, as today: the microphone and the speech model of dictation and of meetings, the text model of each job. The row reads them and writes them. So nothing is migrated, an older version of Lintel reads what it always read, and the rows change nothing in what Erase Data does.

**Microphone and speech model.** When dictation and meetings have the same value, there is one row. When they differ, the row shows the value of dictation, and a line says what meetings use, with "Use the Same" / „Używaj tego samego”. A new choice in the row is written to every job that had the same value. Voice notes, when released, are one more such job.

**Text model.** The jobs are: tidying up dictation, meeting notes, finding actions (when released), arranging voice notes (when released) and the agent in Notes. Four models are on top: Lintel's own, Claude, ChatGPT and Ollama; the other providers stand under "More models" / „Więcej modeli”; a connected one always stands on top. A row says whether the text stays on this Mac, from the chosen model and its address.

- **The same model** means the same provider **and** the same model of it. Claude with Sonnet and Claude with Opus are two choices; the row names the model.
- **The marked model** is the one that most jobs use now. Only a job that uses a text model now **and** can use a provider counts: tidying on Light uses no model, and the agent in Notes uses only Lintel's own. In a tie the order is: Lintel's own, the others on this Mac, then the providers in the order of the list. When no job counts, meeting notes count with their stored choice. The jobs with another model stand under "Another model for some jobs" / „Inny model do wybranych zadań”, which is open when there is such a job.
- **The agent in Notes** always has a line of its own there and is never changed by the main row.
- **After a choice** the row marks what most of the counted jobs use then. When that is not what the user picked, because some of them cannot use it, a line under the row says which jobs and what they use. A model that none of the counted jobs can use cannot be picked in the main row, and says so.
- **Choosing another model** changes the counted jobs that use the marked one, and only those. A job that uses no model now (it is off, or tidying is on Light) is not changed: it is listed with its stored model and the word "off", also when that model is the marked one, so it is seen before the job is turned on. Nothing remembers that a job was once set apart: a job that has the same model as the others changes with them. So every such change names the jobs it changes: in the sentence of consent when text starts to go out, otherwise in a line under the row, with Undo / „Cofnij”. "As above" / „Jak wyżej” and "Use for everything" / „Użyj do wszystkiego” do the same.
- **A job that cannot use the chosen model** keeps its own and is named. When the user chooses a model on this Mac while such a job still sends its text away, this is said **before** anything is written ("Meeting notes would still go to Anthropic") with two buttons: use Lintel's own model for that job (for actions, the model actions may use), or leave it.
- **A job that follows another one** is named with it. Without a choice of its own, finding actions goes to Claude when Claude writes the notes; with notes on this Mac it uses the actions model, or waits until one is chosen. So moving the notes to Claude or back names actions too, with what they will do.
- **Opening the page writes nothing.** Today the settings of dictation store the first server they find when they are opened. After step 3 a found server is offered for a click; until then the row says "Not chosen" / „Nie wybrano”.

**What never happens:**

1. **Text goes out without its own consent.** Consent belongs to a provider **and** a job. Before a choice sends the text of a job that did not send it to that provider, one sentence says what goes out and to whom, with the list of the jobs; cancelling changes nothing. The job checks its consent again right before it sends, as today. Consent for meeting notes covers actions, as decided in `2026-12-09-post-meeting-actions.md` (D11).
2. **The screen says "on this Mac" and the text goes out.** The row of a job says what the job really does. A model on this Mac chosen for finding actions is used also when Claude writes the notes (decision I). What counts as "on this Mac" is judged for actions as for every row, from the chosen model and its address. When the chosen model is missing, the job says so and waits; it never falls back to a provider. The actions work adds the value "on this Mac" and this order before actions are released.
3. **An update joins what the user kept apart** (decision H). The row shows the choice that works today: a missing or unknown value counts as what the job really does with it.

A provider that is not built yet has no row (decision E), so the list grows with the provider tickets.

## Search and shortcuts

**Search.** A field at the top of the sidebar, ⌘F while Settings is shown. It looks through the names of the rows and a list of other words for them, in English and Polish, whatever the system language, without regard to Polish letters. A result shows the row's name and its page; choosing it opens the page, opens the fold if needed, and marks the row for two seconds (without motion under Reduce Motion). Nothing found says so and offers to clear the field. Queries are not stored or logged.

**Shortcuts.** One row per command: its name, the keys, "Record new" and "Restore default" when it differs. Three cases are said in the row, not in a dialog:

| The new keys are | What happens |
|---|---|
| used by another command of Lintel | the row names it and offers to move the keys here; the other command is then without a shortcut, and its row says so |
| used by macOS (Spotlight, screenshots, input sources, as far as macOS tells) | the row says by what; they can still be kept |
| free | they work at once |

Stored names of shortcuts do not change (`KeyboardShortcuts_…`).

## The container

Every pane goes through `SettingsPane` (`Sources/LintelUI/Components/SettingsPane.swift`), a `Form`. Before step 1b it used `.formStyle(.grouped)`: macOS draws the cards of that style itself and ignores our fill and border, so the file recorded it as an exception. The exception is gone.

**`LintelFormStyle`**, a `FormStyle` in LintelUI, replaces `.grouped` in that one place. #539 brings a second `Form` with `.grouped` (`ConnectedAppsPane`); step 1 moves it to `SettingsPane`, and a source test allows `.formStyle(` only there. It goes through `ForEach(sections:)` over the form's content and draws, for each section, its header, one card with its rows, and its footer. The panes keep their `Section { }` code.

| Part | Rule |
|---|---|
| Column | 660 pt, the width of the cards **and** of the banner, centred; in a narrower window it fills the width with at least 24 pt on each side. `SettingsLayout` stays the one owner of the numbers; the difference between column and card (2 × 20 pt, cards of 640) goes, and `SettingsLayoutTests` with it |
| Card | `LintelBrand.card`, hairline border, radius 14, no shadow |
| Row | at least 52 pt high at M, 16 pt inside on each side, label on the left, control on the right, at least 16 pt between them. Height and insets come from the form style, not from the row styles, so a toggle inside another layout does not get them twice. A text field is 320 pt wide times the text scale where there is room, and goes down to 180 pt (not scaled) before it goes under its label |
| Between rows | a hairline inset by 16 pt |
| Section title | above the card, 13 pt semibold `ink`, 8 pt gap; 24 pt between sections |
| Explanation in a row | under the label, 11 pt, `secondaryText`, by one shared modifier: the lines set their own size today, so no style reaches them |
| Note (`SettingsFooter`, an error under a field) | belongs to the row above: no hairline between them, no minimum height. The view marks itself with a container value; the style never guesses from the type |
| Section without rows (collapsed Advanced) | its header only, no empty card |
| Control that does not fit | see below |

**A control that does not fit goes under the label.** A button's text never breaks into lines. This is a view of its own, `SettingsRowLayout` in LintelUI: it first tries label and control side by side, with the control at its one-line width and at least 200 pt (times the text scale) for the label; otherwise the control stands under the label, aligned left, and several controls wrap into as many lines as they need. The row styles use it, and so do rows built by hand.

It removes a known defect: at 880×560, text size XL and Polish, the three buttons in Permissions break into three lines each. `PermissionRow` is a hand-made `HStack`, which no style reaches, so step 1 moves it to `SettingsRowLayout`, together with the other hand-made rows that end in buttons: Clipboard (`ClipboardSettingsPane`), Files (the exclusion field), Windows (`+Advanced`, three rows), `signInCard` and `confirmCard` in `ProviderChoiceViews`, the paused and downloading states of `MeetingActionsBanner` (#539) and the rows of Connected apps. A row of buttons without a label (Add App… beside Restore Defaults or Reset List) fills the row from its leading edge and wraps when they do not fit in one line.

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

Today a plugin gives one whole pane. Pages made of rows from several places need smaller pieces.

- **LintelKit, additive:** `LintelPlugin.settingsSections() -> [SettingsSection]`, default `[]`. A `SettingsSection` has an id, a page, a position on it, a title, `isMore`, the list of its rows (`SettingsRowInfo`: id, title, other words for search) and its view. **The view is rows only, without a card or a heading;** the page draws the card, the title and "More options", because a card of today can have rows of two pages (in Dictation the shortcut and the speech model). The vocabulary stays whole, as a sub-page. Work that a page starts when it is shown runs once for each plugin on it, not once for each section. The page is an open set like `SettingsGroup` (raw `String`): `dictation`, `meetings`, `actions`, `models`, `general`, `addOns`. A plugin that gives no sections but has a `settingsPane()` is an add-on. A plugin with neither, that can be turned off, is a row with a switch under Add-ons and a line in Erase Data. Its switch, when it has sections, stands on the page it names in `settingsHomePage` (default: the page of its first section), which may also name a place on that page: Notes names Meetings & notes at "After the meeting". Voice notes gives sections on `meetings` when it is released. A page the shell does not know puts the section under Add-ons. The rule of `settingsPane()` holds for sections too: they may be read while the plugin is inactive, so they open no store and no Keychain item, start nothing and download nothing (`InactiveSettingsPaneTests`).
- **`settingsPane()` stays** and is what an add-on's sub-page shows. For Dictation, Meetings and Notes it is built from the same sections until step 2B, so nothing is written twice. `settingsGroup` stays in the contract, unused by the new sidebar.
- **`SettingsPages`** (LintelApp, pure): from the plugins' sections and the shell's own it gives the pages in their fixed order, their groups, the page of an id and the sidebar rows. No plugin id stands in it. The rows of Shortcuts come from the commands of the plugins: `PluginCommand` gets `shortcutPlace` (main, less used, own page, none; the default is none). The commands of an add-on stand under Add-ons; "own page" gives one row with a link to the page of the add-on, as Window Management has. It replaces the grouping in `SettingsSidebarModel`; the spoken labels and the dots stay there.
- **State per plugin.** `SettingsHostModel` has one `paneID`, one banner, one `isBusy` and one live refresh today, and an action in the banner acts on `paneID`. The model gets a value per plugin on the page (`SettingsPartState`: plugin id, banner, busy, needs live refresh); `perform` takes that id; the refresh after a permission is granted (#71) runs while any part needs it.
- **`SettingsHost`** keeps the one `ScrollView`. It draws the page title, the banners, then one container with the sections of the page. Only the page that is shown is built.
- **Choices of the jobs.** A port in LintelKit, `LintelPlugin.choiceJobs`, default `[]`: a job has a kind (microphone, speech, text), a title, whether it is on, what it can use, what it uses now, the job it follows, what it sends and to whom, the state of a provider, "try it", and a way to set a choice. The plugin owns the keys, the consent and every start of a program, as today; the shell draws the rows and calls the port. So `LintelApp` does not import `LintelProviders`, and the rule and the scan test of that layer stay as they are. Tests of the shell use jobs made in the test, never a real program.
- **`BACKWARD_COMPATIBILITY.md`** records the new members and values in the PR that adds them.
- **The sidebar rows can be pressed by VoiceOver, Voice Control and Switch Control.** A row that replaces its children for accessibility has its own `accessibilityAction`, like `SidebarRow`; the test that guards it covers the new files.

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

`EmptyStateView` gets a `figure`: `.none`, `.symbol(name)`, `.ring` or `.hum` (asleep, 84 pt). The default stays `.ring`, so nothing changes by accident. Sentences, help lines and buttons stay as they are, except two places drawn anew: the empty Meetings list ("Your meetings will show up here", and "Record Meeting" while nothing records) and a search that found nothing.

| Place | Figure |
|---|---|
| Nothing in the list yet: all notes, meetings or dictations, also when recording is off | Hum asleep |
| The feature is off ("Meetings are off.", "Dictation is off.") | none; the sentence, its help line and its button |
| The list is empty, and the preview beside it | the preview stays blank, as today |
| "Select a note to read it here" | none |
| Nothing found | Hum asleep, with a sentence, a help line, "Clear" and, outside All notes, the quiet "Search All Notes" |
| Locked, could not be read, the note is gone | a symbol, never Hum: Hum does not stand beside a problem |

Out of scope: the launcher's empty lists (no room for a figure) and `NoteEmptyState` in the full-window note, which has its own layout and gets only the shared buttons.

Hum asks `HumStage` before it is drawn. While a pill holds Hum, the empty place keeps the space and shows its sentence, so nothing jumps when the recording starts or ends. The shell also turns Hum off in the main window while the welcome window is open ("Show Again"), so two windows never have one each.

## Two more windows

The window layouts window and the dictation dictionary get the shared button styles, the new fields and card corners. No layout change. The `.borderedProminent` buttons in `MeetingHUD` and `SuggestionHUD` belong to LIN-145.

## Settings and data

No step adds a key, migrates anything or changes a default. The rows of step 3 write the keys that exist.

## Risks

| Risk | Answer |
|---|---|
| A setting is lost in the move | A list of every row title and accessibility identifier of all panes in a fixed set of states (features on and off, each notes provider, permissions granted and not, folds open) is recorded before step 2B and kept in the test. Every one is found on a page after it; a row that merges in step 3 is named in the test |
| Text starts to leave the Mac after the update | The rules in "One choice for all jobs", a test for each combination of today's choices, with missing and unknown values, and the second review for a `risk-high` PR |
| The own container loses what macOS gives for free (focus, VoiceOver, right-to-left) | The spike, the accessibility tree in the PR, QA by keyboard and VoiceOver |
| Two sessions change the same panes (actions settings, Connected apps) | Step 1 touches at least 12 pane files, `MeetingsSettingsPane` among them. So steps 1 and 2 start after beta 3, after #539 is merged and after the smaller PRs that touch the same rows and texts, in the order agreed with the session that owns those files |
| A long page opens slowly | Meetings & notes shows the rows of up to three plugins. `docs/perf.md` already has the budget "Settings pane switch in the main window < 100 ms", not measured yet. Step 2B adds a signpost from the choice to the first drawn frame and measures it there: release build with QA, median of 10 switches, before and after. Over 100 ms is fixed before merge |
| A user looks for the old name | Order and page names follow what people do, and every text that sends the user somewhere uses the new name |

## Implementation plan

Each step is one PR on its own `feat/` branch with gallery scenes in light and dark, M and XL, English and Polish. Reference pictures change only through the CI workflow, listed under "Golden changes".

1. **The container.** The spike, `LintelFormStyle`, the row and toggle styles, notes, `SettingsRowLayout` with the hand-made rows, everything in the table "What leans on the system form today", Connected apps on `SettingsPane`. After LIN-144 and #539. The panes keep their settings and the sidebar stays. Tests: column and banner share their edges, no button text on two lines in any pane at 880×560, XL, Polish, with the sign-in, confirm, paused and downloading states among the cases; a selected dictionary row reaches both edges of its card; no pane sets its own toggle style; `.formStyle(` stands only in `SettingsPane`; a collapsed section draws no card.
2. **The pages**, two PRs, after step 1.
   - **2A, nothing changes for the user:** `SettingsSection`, `SettingsPages`, the rows of Dictation, Meetings and Notes cut into sections, and their panes put together from the same rows in today's cards and order. Tests: the panes draw as before (no golden changes); the page of every known id, an unknown id, an unknown page.
   - **2B, the switch:** the sidebar, the six pages and Add-ons, sub-pages, Shortcuts with today's recorders, the Erase Data sheet, the state per plugin, the texts that name a page. Until step 3, Voice & models shows every choice of today under a heading of its job: dictation, meetings, the notes model, and who finds actions when the gate is open. Tests: links from the launcher, the status item, Dictation, Meetings and the models; the list of all settings before and after; the test of page names, and of the banner for one and for two features; dots; the button in the banner of Notes does nothing to Meetings and the other way round, and both refresh after a permission is granted; no Actions page and no word about actions while the gate is closed; no row for a connection that is not live. QA presses every sidebar row through Accessibility. Documents: `docs/qa.md`, the rules `app-shell-windows`, `plugin-contracts` and `ui-layer`, the comment on `SettingsGroup`, and D3 and D7 of the main window spec, marked as superseded.
3. **One choice for all jobs.** The microphone and the speech model first, then the text model together with the provider tickets (LIN-149, models on this Mac; LIN-127, providers with a key), in an order agreed with the session that owns them. Tests: opening the page writes nothing; two models of one provider are two choices; a job that cannot use the chosen model and still sends is named before anything is written; every change names its jobs; for every combination of today's values, missing and unknown ones too, each job does the same as before; no job gets a provider without its own consent; with only meeting notes on, choosing Claude marks Claude while the agent in Notes stays on its own model; a model that no counted job can use cannot be picked; a model on this Mac chosen for actions is used while Claude writes the notes, and a missing one sends nothing; Erase Data does the same as before. `risk-high`.
4. **Search and shortcut conflicts.** After 2B; does not wait for step 3. Tests: every visible row is found by its name in both languages; a result under a fold opens it; the three cases of a shortcut; moving keys leaves exactly one command with them.
5. **Welcome, About, empty places, the two windows.** After LIN-145 step 2b, and only when all three pills report to `HumStage`: the old suggestion and the old meeting pill do so after LIN-145 steps 3 and 4, or by the one line each that LIN-145 allows earlier. Tests: one Hum on every screen, none in a window while a pill has it, no Hum beside an error; every welcome step at XL in Polish.

**Rollback:** each step is reverted on its own. Nothing stays behind in the settings file but the id of a page.

## Acceptance

- Six pages and Add-ons, as in the mockup the owner chose; five and Add-ons while actions are not released.
- No setting disappears. Links to a given pane work.
- Only connections and providers that work are shown.
- After the update no text goes anywhere it did not go before, and the microphone and the models are the same.
- All panes use the shared parts, with no corners or spacing of their own.
- At most one Hum on a screen. While something records, Hum is only in the pill.
- The window layouts window and the dictation dictionary have the same buttons as the rest.
- Welcome fits its window in Polish and at XL.
