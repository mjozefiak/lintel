# Start screen: what waits, today's meetings, dictation numbers

Extends: `.ai/specs/2026-11-24-notes-explorer-main-window.md` (one more section of the main window)
Extends: `.ai/specs/2026-12-09-post-meeting-actions.md` (a second place that shows waiting actions)
Supersedes: the rule "Calendar access is write-only" (`AGENTS.md`, `.claude/rules/connectors.md`) for one reader, by the owner decision C1 below

> Status: **design. The owner decided S1–S6, C1 and C2 (2026-12-23); S7 is an assumption.** Part 1a of step 1 (the screen without actions) is built behind the switch, which is off.
> Tracking: LIN-146. Look: owner-approved mockup 2 (2026-12-23), Figma "Lintel Design System".

## TLDR

**Who:** a person who opens Lintel between meetings.
**Today:** the window opens on a list of notes. What needs a decision is one click away, and nothing says what comes next.
**Proposed (future behaviour):** a first row "Start" in the sidebar. It shows how many actions wait, a line of the day with the recorded meetings, the waiting actions, the last notes, and small numbers about dictation. After a click on "Show…" or the switch in Settings, and the consent of macOS, the line of the day also has today's meetings from the calendar of this Mac.
**Why:** the actions feature only pays off when people see that something waits.

## Owner decisions (2026-12-23)

| # | Decision |
|---|---|
| S1 | The top of the screen is what waits for the user. |
| S2 | The numbers are: words this week, pace, days in a row, and a 30-day wave. |
| S3 | The calendar is optional: shown only after consent, and the screen is complete without it. |
| S4 | From Start, one click runs **only safe actions**: those that stay on this Mac or open a draft (mail draft, event without guests, Reminders). Every other card has "Review…" / "Sprawdź…", which opens the full card. *Declined:* all actions from Start. |
| S5 | Lintel opens on **Start the first time the window opens after Lintel starts**, then on the place where the user left it. *Declined:* always the last place, as before. |
| S6 | Start is **built now, behind a switch that is off** (as voice notes were), so nobody sees it. It is turned on when the actions are on in the app and the owner agrees. |
| S7 | ⌘N (new note) and ⌘P (go to a note) work on Start too and take the user to Notes, because Lintel opens on Start (S5). *Assumption of 2026-12-23, not the owner's decision; the owner is told and can change it until step 1 is merged.* |
| C1 | Lintel may **read today's events** after the user asks for it (the two clicks in C2) and macOS consents, only on this Mac, and stores nothing of them. |
| C2 | The macOS question asks for **full access**, as macOS has no read-only level. Accepted, with our explanation in that question and only after a click: "Show…" on Start, or turning on "Show today's meetings on Start" in Settings. |

## Scope

**In:** the Start section, its states, the numbers with their switch and Clear, today's events from the calendar.
**Out:** voice notes as such (their row on the first day and their notes appear when that feature is released), editing or creating events from Start, reading guests (that stays step 2.6 of the actions spec with its own switch), weekly summaries, notifications, any network access.

## The screen

Everything is drawn from the approved mockup; this section only settles behaviour.

1. **Heading.** "3 actions to review" / "3 akcje do sprawdzenia", with Hum at 84 pt. The number is the sum of `ActionSource.waitingCount()`, the same as the Actions row in the sidebar. "All reviewed" / "Wszystko sprawdzone" appears only when `inbox` was read without an error and nothing waits: `waitingCount()` cannot throw, and Meetings answers 0 for a store that is closed or locked. After an error the heading is today's date alone, and the actions block says that it could not be read, with Try Again. Second line: the next event of today that has not started ("Pipeline review in 25 minutes"; from 60 minutes on "at 14:30"), else today's date.
2. **Line of the day.** Recorded meetings of today (solid) and calendar events that have not ended (dashed), with a mark for now. The range is 8:00–16:00 and grows by whole hours to hold everything shown. Items that overlap use a second lane; a third becomes "+N". A click on a recorded meeting with waiting actions filters the list below to that meeting ("From the meeting: …", "Show all"); without waiting actions it opens the note. A calendar event is not a button.
3. **Waiting for you.** The first three actions that wait, then "Show all" → `WorkspaceRoute.showActions(nil)`. An action waits when it is not manual and its state is `ready`, `needsYou`, `failed`, `unknownOutcome`, `notConnected` or `signInExpired`, the set that `waitingCount()` counts; one tested function names it. `inbox` also returns finished and dismissed cards, so pages are read until three are found or it ends. A click on a card opens it: `showActions(key)`.

   The button on the card:

   **Built so far (2026-12-26): one button of S4, for a mail that can only be a draft.** "Open as Draft" (`actions.button.openAsDraft`) stands on a card only when all of this holds: the action is a mail on Lintel's own mail card, `ready`, with no question; no account could send it (`accountChoices` is empty); no earlier try of it may have gone through (`unconfirmedEarlierTry`: only the full card warns of that); somebody is in "To", everybody there has a name, and nobody is in "Cc" (the card of Start shows "To" only); content is not hidden. An address is not needed: the draft leaves a person without one out, so under the "To" line the card says who has none, in the full card's own sentence (`actions.noAddress`), before the click, to VoiceOver on the card and on the button, and after it. It calls `ActionSource.openAsDraft(_:revision:shownAccountID:)` with the drawn revision and no account, never `approve`, and one click asks for one draft. An opened card stays in its place with "Opened as a draft" and no button, is not counted, and goes when Start is left, when the next draft opens, on a new day, or when the source lists it as waiting again. A draft that did not open leaves the card waiting with "Review…", and says so where the source did not change the state: Start does not try again. This step uses `openAsDraft` and adds no `oneClick`. The rest of S4 (an event without guests with "Undo", Reminders) comes later and is not declined.

   The table is the whole of S4, as designed:

   | State | Button |
   |---|---|
   | `ready` mail that can only be a draft, also with no address for somebody in "To" (built, see above) | "Open as Draft": `openAsDraft(_:revision:shownAccountID:)` with the revision that is drawn |
   | `ready` and `oneClick` (S4, see Architecture; not built) | the action itself ("Open Draft"): `approve(_:revision:shownAccountID:)` with the revision that is drawn |
   | `needsYou`, only the speaker is unsure | the question the full card asks (one shared string); opens the card |
   | everything else: `ready` without `oneClick`, any other `needsYou` (a mail that asks for an address among them), `failed`, `unknownOutcome`, `notConnected`, `signInExpired` | "Review…"; opens the card |

   Trying again after an unknown result could add an event twice, so it is never one click from Start. A card that was started from Start stays in its place, with Undo, while it is held or running and until its Undo ends; only then does the next one move up. Holds, Undo and errors are those of the source; when Undo ends comes from the same place as on the full card (`ActionToast`, step 2.4 of the actions spec), never from a time of its own.
4. **Last notes.** Three newest notes and meetings that have no waiting action. Dictations are not notes here. A click opens the note.
5. **Numbers.** See below. Pointing at a bar shows that day; the wave has one VoiceOver summary.

**States:** normal day; no calendar (the "Show today's meetings" row above Last notes); all reviewed; first day; Meetings off (no actions column, no recorded meetings, no "Record a meeting" row; Last notes takes the full width); Dictation off (no numbers, no dictation row); a source that fails (its block says so with Try Again, the others stay). Loading never shows a zero.

**First day:** no notes, no meetings and no dictated words. "Where shall we start?" with one row per feature that is on, showing the shortcut the user really has.

**Narrow window (< 640 pt):** one column; the line of the day becomes a list.

**Hide content (⌘⇧H)** also covers Start: titles, quotes and event names are masked. The mode lives in the Notes section, one more reason to build Start there. The menu shows only the items of the section on screen, so Start contributes the item too, together with ⌘N and ⌘P (S7).

**Hum** is not drawn while something records.

**Record button.** In the mockup it is above "Start". The shell draws it above all section blocks (LIN-144, part 2), not the Notes block, which comes after Start.

**What opens (S5).** Only the first opening after launch is changed, and only when nothing asked for a place: a route or an explicit "Settings…" (⌘,) wins and uses the first opening up. A stored Settings mode does not win: a plain first opening shows Start.

## Numbers

**What is stored:** one row per day: the day, the number of words, the milliseconds recorded. No text, app, language or time of day. A new file `Plugins/dictation/activity.sqlite` (0600, not encrypted, like `ranking.sqlite`): a separate file, because `dictation.sqlite` is closed when history is off, and the numbers must be able to work without the history and without a Keychain question.

```sql
CREATE TABLE activity_day (
    day TEXT PRIMARY KEY,             -- 'YYYY-MM-DD', Gregorian, local calendar when the dictation ended
    words INTEGER NOT NULL DEFAULT 0,
    recorded_ms INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE activity_meta (
    id INTEGER PRIMARY KEY CHECK (id = 1),
    created_at REAL NOT NULL,         -- when the file was made
    fill TEXT NOT NULL                -- 'done' or 'skipped'
);
```

**When:** only while counting is on (see Control), and where a finished dictation is handed to the history, before the history decides whether to keep it. The words are counted as in the notes list (`DictationNoteMapping.wordCount`, the text that was pasted). A cancelled or empty dictation counts nothing. Pasting from the history again counts nothing.

**Formulas** (pure functions in `LintelCore`; day and calendar are arguments):

- **Words this week:** the sum from the first day of the current week (the user's calendar decides whether that is Monday or Sunday) to today.
- **Pace:** words this week ÷ recorded minutes this week, rounded. Shown from one recorded minute on; the time includes pauses, so the label says "per minute", not "speaking speed".
- **Days in a row:** consecutive calendar days with at least one word, ending today, or yesterday when today has none yet. Weekends count as days. Shown from 2.
- **Wave:** the last 30 calendar days with today last; the height is relative to the largest day; a day without words is a dot.
- **The row:** drawn only when at least one of those 30 days has a word. Otherwise there is no row, not "0 words" over thirty dots.

Days are compared as calendar dates, never as 24 hours, so a clock change does not break a row. A stored day is never moved when the time zone changes; after a flight west a stored day can be "tomorrow", and such a day is left out of every formula until it comes. A dictation that crosses midnight belongs to the day it ended.

**Existing users:** *(assumption until the owner answers: there is no fill. The numbers start at zero and no history entry is read for them. The fill described here is built and tested but switched off by one constant, `DictationSettings.fillsNumbersFromHistory`. Before it is switched on, one case needs a decision: with counting off no file is made, so a later start would still fill, against "never tried again".)* With the fill on, the file and its `activity_meta` row are made in one transaction, together with the days filled from the live history entries (not the ones in Recently deleted) with `created_at` before that moment. `fill` is `skipped` when the history is off or locked then, or counting is off, and it is never tried again. So a dictation is counted either by the fill or when it ends, never by both, and an install whose history was locked starts from zero.

**Control:** *(from step 2B of `2026-12-23-settings-welcome.md` on: the switch is "Count words and minutes" on General & privacy, and "Clear Numbers…" is a line of Erase Data; the key stays)* Settings → Dictation, next to the history settings: "Count dictated words" and "Clear Numbers…". **The counting does not depend on the dictation history** (owner decision 130 A, 2026-12-28): one switch and one key, `plugins.dictation.countsWords` (Bool, default `true`), the same with the history on and off. Off means nothing is counted and the row is not drawn; the numbers already stored stay until Clear. "Clear History" keeps the numbers, and its confirmation says so. Clear deletes the days and keeps `activity_meta`, so the numbers do not come back from the history. Erase Data removes everything with the folder; `DictationPlugin.eraseData()` closes this file first. Days older than 400 are deleted when a day is written.

## Calendar

### What changes

Until now Lintel could only add events. After C1 there is **one** reader, for **today**. The code that adds events does not change, but **both share one macOS consent**, so an answer given on Start also decides about adding.

| | Adding an approved event | Showing today |
|---|---|---|
| Who | `CalendarOnThisMacConnector` | `TodayEventsReader` (new) |
| Asked | on the first approve | on "Show…" on Start or its switch in Settings, never by itself |
| macOS access | write-only | full (macOS has no read-only level) |
| Reads | nothing | title, start, end of today's events |
| Switch | approving | `plugins.notes.showsCalendar` (Bool, default `false`) |

The row is shown only until it is answered once (`calendarAsked`), whatever the table says; turning the switch off later does not bring it back. What "Show…" does depends on what macOS already knows:

| Status | Row on Start | "Show…" | Adding approved events |
|---|---|---|---|
| `notDetermined` | shown | macOS asks for full access | allowed after a yes; **refused after a no** |
| `writeOnly` | shown | macOS asks for full access | works now; **expected to keep working after a no** (step 3 confirms) |
| `fullAccess` | shown while the switch is off | turns the switch on, no question | works |
| `denied` | shown until used once | macOS does not ask again: opens System Settings and turns the switch on, so events appear when the user allows access there and comes back, or after Lintel is opened again (see step 3) | refused until then |
| `restricted` | not shown | | refused |

**The cost of a no** depends on whether macOS has asked before:

- **Never asked (`notDetermined`).** One status covers reading and adding, so a no also stops Lintel from adding approved events to Calendar on this Mac. The connector then answers `notConnected` or `forbidden`, as after any refusal today, and the card's sentence leads to System Settings.
- **Adding already allowed (`writeOnly`).** Adding is expected to keep working. Apple's [TN3153](https://developer.apple.com/documentation/technotes/tn3153-adopting-api-changes-for-eventkit-in-ios-macos-and-watchos) says about a refused upgrade: "Your app still has write-only calendar access." and that further calls do not ask again. That section describes the question macOS shows by itself to apps built with an older SDK; Lintel asks with `requestFullAccessToEvents`, for which no page states the result, so step 3 confirms it by hand before release.

**What the row says before the system's window.** The text under "Show today's meetings" is chosen by the status, so the user reads it before the click:

| Status | English | Polish |
|---|---|---|
| all | Lintel reads the calendar on this Mac. Nothing leaves your computer. | Lintel odczyta kalendarz tego Maca. Nic nie opuści komputera. |
| + `notDetermined` | If you say no when macOS asks, Lintel can't add events to Calendar either. To turn it back on: System Settings → Privacy & Security → Calendars. | Jeśli odmówisz, gdy macOS zapyta, Lintel nie będzie też mógł dodawać wydarzeń do Kalendarza. Włączysz to z powrotem tutaj: Ustawienia systemowe → Prywatność i ochrona → Kalendarze. |
| + `writeOnly` | If you say no, Lintel can still add events you approve. | Jeśli odmówisz, Lintel nadal będzie mógł dodawać zatwierdzone wydarzenia. |
| `denied`, instead of both | macOS doesn't let Lintel use your calendar. Turn it on in System Settings → Privacy & Security → Calendars. | macOS nie pozwala Lintelowi korzystać z kalendarza. Włącz to tutaj: Ustawienia systemowe → Prywatność i ochrona → Kalendarze. |
| `writeOnly` after the question was answered, only in Settings | Lintel can add events, but not read them. For today's meetings, choose full access in System Settings → Privacy & Security → Calendars. | Lintel może dodawać wydarzenia, ale ich nie czyta. Aby widzieć dzisiejsze spotkania, wybierz pełny dostęp tutaj: Ustawienia systemowe → Prywatność i ochrona → Kalendarze. |

The same sentences stand under the switch in Settings → Notes. Turning the switch on there is the same as "Show…": it asks macOS where macOS still asks, and sets `calendarAsked`. In `denied`, and in `writeOnly` after an answer (also when the user lowers full access to adding only), macOS no longer asks, and the button reads "Open System Settings" / "Otwórz Ustawienia systemowe". The `writeOnly` sentence ships only after the check in step 3 confirms it.

*Considered, not chosen:* on a fresh install asking for adding first and for full access right after, so that a no to the second keeps adding. It shows two system windows in a row and asks for something the user did not request.

Apple's documentation says that an app with write-only access must ask for full access separately, and that a store which was asked for events before the consent must be `reset()`. The question is a method of `EKEventStore`, so the reader makes its store on "Show…", asks with it, and resets it before the first read. `EventKitCalendarStore` keeps its own store and already treats `.fullAccess` as `allowed`.

macOS calls this "full access" in its own question. Our text there must say what Lintel does with it: "Lintel shows today's events on its Start screen. It reads them on this Mac and doesn't store them." / "Lintel pokazuje dzisiejsze wydarzenia na ekranie startowym. Czyta je na tym Macu i ich nie zapisuje."

### Rules

1. Events are read and observed only with the switch on **and** the status `fullAccess`. In every other case only the authorization status is read, so a read can never bring up a question by itself. macOS is asked only by a click: "Show…" on Start, or turning the switch on in Settings.
2. The predicate is today, from local midnight to the next midnight. Left out: all-day events, cancelled ones, and ones the user declined. To know the last, the reader looks at the current user's own answer; it reads no other participant.
3. The reader returns values with a title, start and end. No guests, notes, address, link, calendar name or event id leaves the reader.
4. Values live in memory while the window is open. They are never written to a file, setting, `ranking.sqlite` or log, never searched, and never given to a model, a provider, a connector or another plugin.
5. It reads again when the window opens or Lintel becomes active, on `EKEventStoreChanged`, and at midnight. It observes only while rule 1 allows it and the window is open. No polling.
6. Lintel never changes or deletes an event through the reader. What Undo does with an event Lintel just added belongs to the actions spec; note that with write-only access an app cannot delete even its own events (TN3153).
7. **After a refusal** the row on Start goes away and does not return. Settings → Notes (from step 2B of `2026-12-23-settings-welcome.md` on: Meetings & notes, More options) has "Show today's meetings on Start", and when macOS refuses, a button to System Settings. A no in the system question leaves the switch off. If consent is taken away later, the events disappear, the switch stays on and Settings says what is missing, so they come back with the consent. macOS may apply a change made in System Settings only after Lintel is quit; step 3 measures it, and if so the sentences for `denied` and `writeOnly` say it.
8. A QA run (`--qa…`) uses a fake reader and never EventKit.

### Beside the planned meeting switch

`plugins.meetings.useCalendar` (D23 of the actions spec, not built yet) reads **guests** of a recorded meeting. It stays a separate switch: a yes to "show my day" is not a yes to reading who was invited, and the other way round. Both use the same macOS consent, `Permission.calendars` and `NSCalendarsFullAccessUsageDescription`; whichever lands first adds them. When step 2.6 lands, the text of the macOS question has to name both uses.

### Places that say "write-only" and change in the same PR as the reader

- `Resources/Info.plist`, `Resources/InfoPlist.xcstrings` (en, pl): the new usage text. The write-only text stays.
- `Tests/LintelAppTests/ShellTests.swift`: today it asserts that there is no full-access text; it will pin the new one in both languages.
- `CalendarEventStore.swift`: the comment "it never reads one" gets its scope (the connector).
- `.ai/specs/2026-12-09-post-meeting-actions.md` and `2026-11-25-meeting-speaker-names.md`: "whichever lands first" now has three candidates; both get a pointer here.
- `Resources/Lintel.entitlements`, `Resources/Lintel-adhoc.entitlements`: comments only. The entitlement is already there, so the designated requirement does not change (checked with `codesign -dr -`).
- `AGENTS.md`, `.claude/rules/connectors.md`, `BACKWARD_COMPATIBILITY.md` section 4, `docs/qa.md` if the QA run gets an argument, the README permissions table, release notes.
- The privacy text on the website, which lives in its own repository: before the release that contains the reader, not after.

## Architecture

- **Start is a second `WorkspaceSection` of `NotesPlugin`** (id `start`, ordered before Notes). Opening notes, the recorder and Hide content are there today; the action card and the inbox will be there when the actions spec is built (today `NotesPlugin` uses neither `ActionItem` nor `ActionSource`, and the shell does not fill `PluginContext.actionSources` yet). Notes cannot be turned off, so Start is always there. *Rejected:* Start in `LintelApp`; it would need copies of the card and of Hide content.
- **The first one-click button needs no contract change** (2026-12-26): a mail draft is what `ActionSource.openAsDraft` already does, so Start decides by the card's values (`StartActions.opensDraft`, no connector ids). `oneClick` below is for the rest of S4.
- **`LintelKit`, additive, with defaults:**
  - **`ActionItem.oneClick: Bool`** (init default `false`). The kind and the connector do not tell whether an action is safe: a mail is a draft through one connector and is sent through another, and an event card of this Mac can have guests. `NotesPlugin` must not know connector ids. So the connector answers for the exact draft (`ActionConnectors.isOneClick(_:)`, default `false`), the source copies the answer, and it is part of `revision`: a card that gets a guest is a new revision and loses the button.
  - **`PluginContext.openRoute: (WorkspaceRoute) -> Bool`** (default `false`). Today a plugin can only ask for `openNote`, and `NotesWorkspaceModel.handle` refuses every other route. The actions spec needs `showActions` too (steps 2.7 and 2.8); whichever lands first adds it.
  - **`ActivitySource`**: `days(from:to:) async throws -> [ActivityDay]` (day, words, milliseconds) and `changes() -> AsyncStream<Void>`, offered through `LintelPlugin.activitySource` (default `nil`) and read through `PluginContext.activitySources` (active plugins only, default none).
  - **port `TodayEvents`** (`access()`, `requestAccess()`, `events()`, `changes()`), default "unavailable". The EventKit implementation is in `LintelApp/Ports/`. **The shell hands the real one only to the plugin `notes`**; every other plugin gets the default, tested for each registered plugin.
  - **`Permission.calendars`** (from the speaker-names spec). Notes lists it in `requiredPermissions` only while `showsCalendar` is on, and always in `acknowledgedPermissions`, so a refusal of an optional calendar is no warning banner. That field belongs to `SettingsStatus`, which Notes does not offer today: step 3 adds it, and makes the calendar optional in `PermissionRowState.isOptional`, where only Full Disk Access is now. `PermissionStatus` has no write-only: with that access the row in Settings → Permissions reads "Not granted", with the line "Lintel can add events, not read them".
- **Settings keys** (protected): `plugins.notes.showsCalendar`, `plugins.notes.calendarAsked` (Bool: the row on Start was answered), `plugins.dictation.countsWords`. `app.mainWindow.section` can hold `start`; an older build falls back to the first section.
- **Documents that change with the code:** `BACKWARD_COMPATIBILITY.md` sections 1 (contracts), 2 (`activity.sqlite`), 3 (keys and `start`), 4 (calendar) and 5 (what the window opens on; today "restores its mode, section and pane"); `SECURITY.md`, which says the dictation store is encrypted: the new file is not, and holds only numbers; `.claude/rules/dictation-history.md` and `notes-plugin.md`.
- **Order of the first section:** with nothing stored the window opens on the first section, so new users get Start without new code. S5 adds one check at the first opening after launch.

## Steps

Each is one PR on a `feat/` branch. They depend on LIN-144 (buttons, titles) and Hum's drawing (LIN-145).

1. **Screen with actions and notes.** The section, heading, line of the day with recorded meetings, waiting actions, last notes, all states without the numbers and the calendar, narrow window, Hide content, gallery scenes. It can be built in two parts: first without the actions column and Hum, then with them. *Condition for turning the switch on (S6):* the actions are released in the app, their card is merged, steps 1 and 2 are on `main`, and the owner agrees. With the switch off nothing of Start is visible and no file of its numbers is made.
   Tests: which three actions and notes are shown; routes of every click; the revision passed to `approve`; the button for every `ActionState`; `oneClick` for a mail draft, a mail sent through an account, an event without and with guests, `dynamic`, `zapierSuggestion` and an unknown connector; the card stays until its Undo ends; a locked store never reads "All reviewed"; more than one page of finished cards; S5 with a route, with "Settings…" and with a stored Settings mode; ⌘⇧H on Start; Meetings off; a failing source leaves the others; overlapping meetings.
2. **Numbers.** The store, counting, one-time fill, formulas, the row on Start, switch and Clear.
   Tests: history off counts nothing unless the user turns the counting on; text never reaches the file (the bytes of the file and its `-wal` are searched for a short sentinel and for the app's bundle id); 23- and 25-hour days, midnight, a changed time zone, week starting on Monday and Sunday, an empty today; a day that is still "tomorrow"; the fill with the history open, off and locked, with counting off, with trashed entries, and with a dictation right after it; no fill after Clear; Clear, Erase Data, retention; file mode 0600.
3. **Calendar.** Port, reader, consent, dashed events, "in 25 minutes", settings row, every place listed above.
   Tests: no EventKit call before the click (counting fake); every row of the status table and the sentence shown for it, in both languages; refusal hides the row for good; consent withdrawn; no read and no observer unless the switch is on and the status is `fullAccess` (switch on with `denied` and with `writeOnly`: zero calls); the switch in Settings asks like "Show…"; the port is "unavailable" for every plugin but `notes`; no banner after a refusal; all-day, cancelled and declined events left out; a source scan that only the reader and `EventKitCalendarStore` import EventKit, that the reader has no `save` or `remove`, and that event titles reach no logger; `ShellTests` for both texts.
   Manual, on the owner's Mac or a separate macOS user, as consent cannot be scripted: a fresh install; a refusal there followed by approving an event; an install that already allowed adding events, with a yes and with a no (expected: `writeOnly` stays and an approved event is still added); consent given, and withdrawn, in System Settings while Lintel runs. With screenshots. If a no does take away an existing write-only access, the `writeOnly` sentence is wrong: it is changed and the owner is told before the step is merged.

Every step: light and dark, English and Polish, text sizes M and XL, keyboard and VoiceOver, golden pictures recorded by CI and looked at before they are committed.

## Risks

| Risk | Answer |
|---|---|
| macOS asks for "full access" although Lintel only reads today | The usage text says what is read; the reader cannot write (source scan); the screen is complete without it. |
| On a Mac that was never asked, a refusal on Start also stops adding events | The row says so before the system's window, with the place to turn it back on; the card leads there too. |
| Start becomes a dashboard nobody reads | Fixed content from the mockup; no settings for its layout; anything new needs an owner decision. |
| Two places can approve one action | Already solved in the contract: a stale revision starts nothing. |
| The numbers feel like tracking | Numbers only, on this Mac, a switch and Clear in one place, and the texts say it. |
| Titles of private events are visible when the screen is shared | Optional, and ⌘⇧H masks them. |

## Changelog

- 2026-12-23: first draft.
- 2026-12-23: the owner answered the two open questions (S4, S5) and accepted the full-access question of macOS (C2).
- 2026-12-23: the owner confirmed the second place that may bring up the macOS question: the switch "Show today's meetings on Start" in Settings (C2).
- 2026-12-23: independent review of `8b673666`: the cost of a refusal, `oneClick`, the button per state, the fill marker, missing contracts and documents.
- 2026-12-23: the sentence before the system's window (owner), and what a refused upgrade from write-only does (TN3153).
- 2026-12-23: the owner agreed to build Start now behind a switch that is off (S6); ⌘N and ⌘P on Start as an assumption (S7).
- 2026-12-24: part 1a: the section behind the switch, the date, the line of the day with recorded meetings, the last notes, the first day, the narrow window, Hide content, the first opening (S5). No actions, numbers, calendar or Hum.
- 2026-12-24: part 2b: the row of numbers on Start, read through `activitySources` (the shell does not fill it yet, so the row shows only over sample data), and Hum in the header and on the first day, always waiting. In a narrow window Hum stands over the date.
- 2026-12-24: part 1b: the waiting actions, the heading with their number, the meeting filter and `PluginContext.openRoute`. Start only opens: every card has "Review…", so no `oneClick` and no `approve` yet; "Show all" of the whole inbox came later (2026-12-26).
- 2026-12-26: "Show all" opens the list of all actions (`showActions(nil)`, LIN-146). It stands while more actions wait than the column lists and a source looks for actions; under a meeting filter the same words only clear the filter, and VoiceOver calls the first one "Show all actions".
- 2026-12-26: "Open as Draft" on a ready mail that can only be a draft (LIN-146, the first step of S4). It uses `openAsDraft` and adds no `oneClick`; the rest of S4 comes later and is not declined.
- 2026-12-26: the first day's voice note row (LIN-146) shows the shortcut the user has and starts a recording (`VoiceRecording.start`, only starts). While a meeting or a dictation holds the microphone it is off and says so in the words of the Record button of the Notes list; why a start did not happen is said by the voice note pill, as for that button.
- 2026-12-26: part 2a: the numbers are counted and shown (behind the switch), with the two Settings rows and `LintelPlugin.activitySource`. Two assumptions until the owner answers: switching the dictation history off stops the counting too, unless the user turns it on by itself; and there is no first fill from the history. No numbers row when no word was dictated in the last 30 days.
- 2026-12-26: "Open as Draft" no longer needs an address (LIN-146): Lintel knows none by itself, so on a fresh meeting the button never showed. Like the full card, the card of Start now says who in "To" has none. Anybody in "Cc", with an address or not, leaves "Review…", as does a person in "To" without a name.
