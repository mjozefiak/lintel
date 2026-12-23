# Start screen: what waits, today's meetings, dictation numbers

Extends: `.ai/specs/2026-11-24-notes-explorer-main-window.md` (one more section of the main window)
Extends: `.ai/specs/2026-12-09-post-meeting-actions.md` (a second place that shows waiting actions)
Supersedes: the rule "Calendar access is write-only" (`AGENTS.md`, `.claude/rules/connectors.md`) for one reader, by the owner decision C1 below

> Status: **draft, design only. S1–S3 and C1 are decided by the owner (2026-12-23); Q1 and Q2 are open.**
> Tracking: LIN-146. Look: owner-approved mockup 2 (2026-12-23), Figma "Lintel Design System".

## TLDR

**Who:** a person who opens Lintel between meetings.
**Today:** the window opens on a list of notes. What needs a decision is one click away, and nothing says what comes next.
**Proposed (future behaviour):** a first row "Start" in the sidebar. It shows how many actions wait, a line of the day with the recorded meetings, the waiting actions, the last notes, and small numbers about dictation. After a click on "Show…" and the consent of macOS, the line of the day also has today's meetings from the calendar of this Mac.
**Why:** the actions feature only pays off when people see that something waits.

## Owner decisions (2026-12-23)

| # | Decision |
|---|---|
| S1 | The top of the screen is what waits for the user. |
| S2 | The numbers are: words this week, pace, days in a row, and a 30-day wave. |
| S3 | The calendar is optional: shown only after consent, and the screen is complete without it. |
| C1 | Lintel may **read today's events** after the user clicks "Show…" and macOS consent, only on this Mac, and stores nothing of them. |

## Open owner questions

| # | Question | Options | Recommendation |
|---|---|---|---|
| Q1 | The card on Start is short: it shows the title and the quote, not every field that will be sent. Which actions may run from Start with one click? | **A:** only those that stay on this Mac or open a draft (mail draft, event without guests, Reminders); every other card has "Review…", which opens the full card. **B:** all actions, as on the full card. | **A.** The actions spec promises that the user sees the exact fields before anything is sent. The mockup only shows cards that fit A. |
| Q2 | What does Lintel open on? | **A:** Start the first time the window opens after Lintel starts, then the place where the user left it. **B:** always where the user left it, as today. | **A.** A person who last read a note would otherwise not see what waits. |

Until they are answered, phase 1 is built with A in both; each is one tested function, so the other answer is a small change.

## Scope

**In:** the Start section, its states, the numbers with their switch and Clear, today's events from the calendar.
**Out:** voice notes as such (their row on the first day and their notes appear when that feature is released), editing or creating events from Start, reading guests (that stays step 2.6 of the actions spec with its own switch), weekly summaries, notifications, any network access.

## The screen

Everything is drawn from the approved mockup; this section only settles behaviour.

1. **Heading.** "3 actions to review" / "3 akcje do sprawdzenia", with Hum at 84 pt. The number is the sum of `ActionSource.waitingCount()`, the same as the Actions row in the sidebar. With none: "All reviewed" / "Wszystko sprawdzone". Second line: the next event of today that has not started ("Pipeline review in 25 minutes"; from 60 minutes on "at 14:30"), else today's date.
2. **Line of the day.** Recorded meetings of today (solid) and calendar events that have not ended (dashed), with a mark for now. The range is 8:00–16:00 and grows by whole hours to hold everything shown. Items that overlap use a second lane; a third becomes "+N". A click on a recorded meeting with waiting actions filters the list below to that meeting ("From the meeting: …", "Show all"); without waiting actions it opens the note. A calendar event is not a button.
3. **Waiting for you.** The first three items of `ActionSource.inbox` that wait (no manual cards), then "Show all" → `WorkspaceRoute.showActions(nil)`. A click on a card opens it: `showActions(key)`. The button on the card follows Q1 and calls `approve(_:revision:shownAccountID:)` with the revision that is drawn; holds, Undo and errors are those of the source, and Start draws the state it is told. `needsYou` with an unsure speaker shows "Who said it?", which opens the card.
4. **Last notes.** Three newest notes and meetings that have no waiting action. Dictations are not notes here. A click opens the note.
5. **Numbers.** See below. Pointing at a bar shows that day; the wave has one VoiceOver summary.

**States:** normal day; no calendar (the "Show today's meetings" row above Last notes); all reviewed; first day; Meetings off (no actions column, no recorded meetings, no "Record a meeting" row; Last notes takes the full width); a source that fails (its block says so with Try Again, the others stay). Loading never shows a zero.

**First day:** no notes, no meetings and no dictated words. "Where shall we start?" with one row per feature that is on, showing the shortcut the user really has.

**Narrow window (< 640 pt):** one column; the line of the day becomes a list.

**Hide content (⌘⇧H)** also covers Start: titles, quotes and event names are masked. The mode lives in the Notes section, one more reason to build Start there.

**Hum** is not drawn while something records.

## Numbers

**What is stored:** one row per day: the day, the number of words, the milliseconds recorded. No text, app, language or time of day. A new file `Plugins/dictation/activity.sqlite` (0600, not encrypted, like `ranking.sqlite`): a separate file, because `dictation.sqlite` is closed when history is off, and the numbers must work without the history and without a Keychain question.

```sql
CREATE TABLE activity_day (
    day TEXT PRIMARY KEY,             -- 'YYYY-MM-DD', Gregorian, local calendar when the dictation ended
    words INTEGER NOT NULL DEFAULT 0,
    recorded_ms INTEGER NOT NULL DEFAULT 0
);
```

**When:** where a finished dictation is handed to the history, before the history decides whether to keep it. The words are counted as in the notes list (`DictationNoteSource.wordCount`, the text that was pasted). A cancelled or empty dictation counts nothing. Pasting from the history again counts nothing.

**Formulas** (pure functions in `LintelCore`; day and calendar are arguments):

- **Words this week:** the sum from the first day of the current week (the user's calendar decides whether that is Monday or Sunday) to today.
- **Pace:** words this week ÷ recorded minutes this week, rounded. Shown from one recorded minute on; the time includes pauses, so the label says "per minute", not "speaking speed".
- **Days in a row:** consecutive calendar days with at least one word, ending today, or yesterday when today has none yet. Weekends count as days. Shown from 2.
- **Wave:** the last 30 calendar days with today last; the height is relative to the largest day; a day without words is a dot.

Days are compared as calendar dates, never as 24 hours, so a clock change does not break a row. A stored day is never moved when the time zone changes. A dictation that crosses midnight belongs to the day it ended.

**Existing users:** once, when the file is created and the history is open, the days are filled from the entries the history still has. The marker is written in the same transaction, and only entries from before that moment are read, so nothing counts twice. If the history is locked, the numbers start from zero.

**Control:** Settings → Dictation, next to the history settings: "Count dictated words" (`plugins.dictation.countsWords`, Bool, default `true`) and "Clear Numbers…". Off means nothing is counted and the row is not drawn; the numbers already stored stay until Clear. "Clear History" keeps the numbers, and its confirmation says so. Erase Data removes them with the folder. Days older than 400 are deleted when a day is written.

## Calendar

### What changes

Until now Lintel could only add events. After C1 there is **one** reader, for **today**, and the write path stays as it is.

| | Adding an approved event | Showing today |
|---|---|---|
| Who | `CalendarOnThisMacConnector` | `TodayEventsReader` (new) |
| Asked | on the first approve | on "Show…" on Start, never by itself |
| macOS access | write-only | full (macOS has no read-only level) |
| Reads | nothing | title, start, end of today's events |
| Switch | approving | `plugins.notes.showsCalendar` (Bool, default `false`) |

Apple's documentation says that an app with write-only access must ask for full access separately, and that the store must be `reset()` after the answer when it was used before it. Therefore the reader has a store of its own, made only after consent. After the user allows full access, adding events works without another question (`.fullAccess` is already `allowed` in `EventKitCalendarStore`).

macOS calls this "full access" in its own question. Our text there must say what Lintel does with it: "Lintel shows today's events on its Start screen. It reads them on this Mac and doesn't store them." / "Lintel pokazuje dzisiejsze wydarzenia na ekranie startowym. Czyta je na tym Macu i ich nie zapisuje."

### Rules

1. No EventKit call before the click on "Show…", and none while the switch is off, except reading the authorization status.
2. The predicate is today, from local midnight to the next midnight. Left out: all-day events, cancelled ones, and ones the user declined. To know the last, the reader looks at the current user's own answer; it reads no other participant.
3. The reader returns values with a title, start and end. No guests, notes, address, link, calendar name or event id leaves the reader.
4. Values live in memory while the window is open. They are never written to a file, setting, `ranking.sqlite` or log, never searched, and never given to a model, a provider, a connector or another plugin.
5. It reads again when the window opens or Lintel becomes active, on `EKEventStoreChanged`, and at midnight. No timer.
6. Lintel never changes or deletes an event through the reader. The one delete stays the Undo of an event Lintel just added.
7. **After a refusal** the row on Start goes away and does not return. Settings → Notes has "Show today's meetings on Start", and when macOS refuses, a button to System Settings. If consent is taken away later, the events disappear and the switch turns off.
8. A QA run (`--qa…`) uses a fake reader and never EventKit.

### Beside the planned meeting switch

`plugins.meetings.useCalendar` (D23 of the actions spec, not built yet) reads **guests** of a recorded meeting. It stays a separate switch: a yes to "show my day" is not a yes to reading who was invited, and the other way round. Both use the same macOS consent, `Permission.calendars` and `NSCalendarsFullAccessUsageDescription`; whichever lands first adds them. When step 2.6 lands, the text of the macOS question has to name both uses.

### Places that say "write-only" and change in the same PR as the reader

- `Resources/Info.plist`, `Resources/InfoPlist.xcstrings` (en, pl): the new usage text. The write-only text stays.
- `Tests/LintelAppTests/ShellTests.swift`: today it asserts that there is no full-access text; it will pin the new one in both languages.
- `CalendarEventStore.swift`: the comment "it never reads one" gets its scope (the connector).
- `Resources/Lintel.entitlements`, `Resources/Lintel-adhoc.entitlements`: comments only. The entitlement is already there, so the designated requirement does not change (checked with `codesign -dr -`).
- `AGENTS.md`, `.claude/rules/connectors.md`, `BACKWARD_COMPATIBILITY.md` section 4, the README permissions table, release notes.
- The privacy text on the website, which lives in its own repository: before the release that contains the reader, not after.

## Architecture

- **Start is a second `WorkspaceSection` of `NotesPlugin`** (id `start`, ordered before Notes). Cards, opening notes, the recorder and Hide content are already there, and `PluginContext` already gives it `noteSources`, `actionSources` and `liveRecorder`. The shell gets no new knowledge. With Notes off there is no Start, as there is no Notes section today. *Rejected:* Start in `LintelApp`; it would need copies of the card and of Hide content.
- **`LintelKit`, additive, with defaults:**
  - `DictationActivity` (a day's words and milliseconds) and `LintelPlugin.activitySource: (any ActivitySource)?` (default `nil`) with `PluginContext.activitySources` (default none). Active plugins only, like `noteSources`.
  - port `TodayEvents` (`access`, `requestAccess()`, `events(on:)`, `changes()`), default "unavailable". The EventKit implementation is in `LintelApp/Ports/`, so no plugin imports EventKit for it.
  - `Permission.calendars` (from the speaker-names spec). Every `switch` over `Permission` and the row in Settings → Permissions follow.
- **Settings keys** (protected): `plugins.notes.showsCalendar`, `plugins.notes.calendarAsked` (Bool: the row on Start was answered), `plugins.dictation.countsWords`. `app.mainWindow.section` can hold `start`; its meaning does not change.
- **Order of the first section:** with nothing stored the window opens on the first section, so new users get Start without new code. Q2 = A adds one check at the first opening after launch; a route (open this note, show actions) always wins.

## Steps

Each is one PR on a `feat/` branch. They depend on LIN-144 (buttons, titles) and Hum's drawing (LIN-145).

1. **Screen with actions and notes.** The section, heading, line of the day with recorded meetings, waiting actions, last notes, all states without the numbers and the calendar, narrow window, Hide content, gallery scenes. *Entry condition:* the actions are released in the app and their card is merged.
   Tests: which three actions and notes are shown; routes of every click; the revision passed to `approve`; Q1 per action kind; Q2 with and without a route; Meetings off; a failing source leaves the others; overlapping meetings.
2. **Numbers.** The store, counting, one-time fill, formulas, the row on Start, switch and Clear.
   Tests: history off still counts; text never reaches the file (its bytes are searched for a sentinel); 23- and 25-hour days, midnight, a changed time zone, week starting on Monday and Sunday, an empty today; the fill runs once and does not double; Clear, Erase Data, retention; file mode 0600.
3. **Calendar.** Port, reader, consent, dashed events, "in 25 minutes", settings row, every place listed above.
   Tests: no EventKit call before the click (counting fake); refusal hides the row for good; consent withdrawn; write-only → full; all-day, cancelled and declined events left out; a source scan that only the reader and `EventKitCalendarStore` import EventKit, that the reader has no `save` or `remove`, and that event titles reach no logger; `ShellTests` for both texts.
   Manual, on the owner's Mac or a separate macOS user, as consent cannot be scripted: a fresh install, an install that already allowed adding events, a refusal, and withdrawal in System Settings, with screenshots.

Every step: light and dark, English and Polish, text sizes M and XL, keyboard and VoiceOver, golden pictures recorded by CI and looked at before they are committed.

## Risks

| Risk | Answer |
|---|---|
| macOS asks for "full access" although Lintel only reads today | The usage text says what is read; the reader cannot write (source scan); the screen is complete without it. |
| Start becomes a dashboard nobody reads | Fixed content from the mockup; no settings for its layout; anything new needs an owner decision. |
| Two places can approve one action | Already solved in the contract: a stale revision starts nothing. |
| The numbers feel like tracking | Numbers only, on this Mac, a switch and Clear in one place, and the texts say it. |
| Titles of private events are visible when the screen is shared | Optional, and ⌘⇧H masks them. |

## Changelog

- 2026-12-23: first draft.
