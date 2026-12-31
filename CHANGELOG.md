# Changelog

All notable user-visible changes to Lintel are listed here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Each release has a `## [x.y.z] - YYYY-MM-DD`
section (pre-releases use `x.y.z-beta.N`).

## [Unreleased]

### Added

- **Actions.** After a meeting, Lintel prepares emails and calendar events from what was agreed. They are on the meeting's Actions tab. Lintel carries out none of them until you click.
- Actions need meeting notes. Claude finds them (Claude Code 2.1.354 or newer, signed in to your paid account), and the transcript goes to Anthropic for it. On a Mac with at least 48 GB of memory, a model on this Mac can find them instead after you download it (about 22 GB) and choose it; the transcript then stays on it.
- If you choose Claude for meeting notes, it also finds actions, unless you chose **Not now** or another model for actions. If you chose Claude before this version, it starts with meetings that end after Lintel has shown you a notice about it. If your notes are written on this Mac, choose what finds actions in Settings → Meetings.
- Email: **Open as Draft** opens it in your mail app. You send it there.
- Calendar: the event goes to Calendar on this Mac and invites no one. Guests' names are written in its description. If you add guests' addresses, an email draft with the invitation also opens.
- **Undo**: during the 6 seconds before the event is added to Calendar.
- Lintel does not always know who is meant, especially when speakers have no names or someone was not at the meeting. Before you send, compare the recipient with the quote on the card.
- With similar names, such as Carl and Carla, Lintel can mix people up or leave one of the actions out. Compare the cards with the meeting's notes.
- If the Actions tab of a meeting shows **Find Actions**, it searches that meeting.
- To stop looking for actions, turn off Settings → Meetings → **Find actions after each meeting**.
- Meetings, actions after a meeting: a card for Calendar on this Mac says that the event goes to your default calendar, and that others will see it if that calendar is shared.
- Meetings, actions after a meeting: on a Mac with 48 GB of memory or more, a model on this Mac can find the actions; it misses some and a card may be wrong, so every card asks to be checked.
- **Start** screen: today's meetings, actions waiting for you, last notes and words dictated this week. To stop the counting, turn off Settings → Dictation → **Count words and minutes**.
- **Cancel Dictation** in the menu bar menu while you record a dictation.
- In this version, Lintel doesn’t send emails or invitations itself and doesn’t create tasks in other apps.

### Changed

- Meetings: notes written by Claude list more of a long conversation: up to 40 next steps and 25 decisions, growing with how much was said. A short conversation keeps 15 and 10. Notes already saved stay as they are.
- Notes: a section with more than ten items shows how many it has beside its heading.
- Dictation with VoiceOver: the start of the countdown before the recording limit is announced, and an announcement names the pill's button. With VoiceOver or Switch Control, a pill with a button stays 20 seconds instead of 3. With or without VoiceOver, the pill now goes as soon as its button is pressed.
- Buttons across Lintel now share one shape, a rounded capsule, and grow with the text size. Titles in Settings are larger, and the search field in Notes is rounded to match. When there is little room, the status banner in Settings and the note preview put their buttons under the text.
- Main window: the sidebars of the window and of Settings now have the window's own colour, and the selected row is a capsule. While Meetings is on, a Record button sits at the top of the sidebar and starts a meeting; if it cannot start, it says why. The separate strip with the "Lintel" title above the workspace is gone, as it already was in Settings.
- Notes: the list is easier to read. Titles and details are larger, and the selected note has darker text. When the list is narrow, the time moves under the title, so long words no longer break in the middle; at the Large and Extra Large text sizes the list is also a little wider at its narrowest. The status bar has the window's own colour.
- Settings: every page has the same look, with white cards, larger rows and section titles, and a button that does not fit moves under its label instead of breaking its words.
- Dictation: the pill has a new look, with Lintel's mascot Hum in place of the ring: it shows when Lintel listens, works, is done or needs you.
- Meetings: the recording pill has the same new look. It shows the time, one wave of both tracks and the stop button; hovering it shows a meter per track and "End". A problem takes the place of the time as one short line. After you end a recording it says "Saving" or "Transcribing" (hover for more), and "Saved" has "Open". With the microphone denied the button reads "Only the others", and the new command "Hide Recording Message" in the menu closes that message. With VoiceOver or Switch Control, a meeting pill with a button stays at least 20 seconds.
- Meetings: "tell the participants you are recording" and the reason why a recording did not start are said by the main window only when you started the recording there or are in that window at that moment; in every other case the pill says it, also when the window is partly visible behind your call. A start that does not work is explained in one place.
- Meetings: while a model on this Mac writes the notes, Settings now says under the model what its notes may miss or get wrong.

### Fixed

- Settings → Models opened for one model, for example by a "Get It in Models" button, now scrolls to that model.
- Dictation: the countdown before the 20-minute limit now counts down.

### Removed

- Meetings: the "Copy message" button that copied a sentence about the recording is gone, and so is the "Message copied at …" line in a meeting's window. The reminder to tell people you are recording stays. The times already stored in your meetings are left untouched.

## [0.1.0-beta.4] - 2026-12-30

### Changed

- Dictation: with history switched off, "Keep for", "At most" and "Clear History…" also apply to the entries already saved.
- Dictation: if your history was already switched off before this update and stays off, the search window says how many old entries Lintel will delete and on which day, at least seven days before it first deletes any.
- Notes: a meeting's notes say how many points were left out after Lintel checked them.
- Notes: search reads less for each meeting it finds. In a long list of results the later rows may be listed without the matching sentence.
- Meetings: Settings no longer shows the "Reduce echo from speakers" switch. It did not change anything yet, so it is hidden until it does.

### Fixed

- File search no longer misses files after Lintel was quit in the middle of a scan. It scans again at the next start.
- Files added or changed just before Lintel starts now show up in file search. This can take about a minute.
- After this update, Lintel scans your files once more.
- Notes: while some notes are slow to load, the others stay in the list, and it says that it is still waiting or that some could not be read.
- Meetings: the buttons of the recording pill stay whole when there is one more beside End recording.
- When Notes is locked, Clear Library, Clear History and Erase Data of Meetings and Dictation say that copies in Notes will not be deleted.
- Notes: the kept copy of a removed recording shows as “Recording removed” right away (for a dictation, when the dictation history is on), and the open list and its counts update by themselves.

## [0.1.0-beta.3] - 2026-12-27

### Changed

- The welcome screen and About now say that everything runs on this Mac by default. The welcome screen adds that the text of meetings or dictations goes to Anthropic if you choose Claude, and that audio never does.
- Clipboard history and Settings → Permissions: the texts say more exactly which copied content is left out and what Accessibility is used for.
- Claude for meeting notes and dictation: Lintel tells Claude Code to leave your system version, shell and the date out of its requests (Claude Code 2.1.353 or newer) and runs it from a temporary folder, so the folder's path does not hold your Mac account name. The Claude program still adds your Claude account's email and ID, installation and session IDs, its version, your system and processor, and the consent texts now say so.

### Fixed

- Dictation: pressing Escape, switching Dictation off, or cancelling and pressing the shortcut again while a dictation was still starting now leaves the microphone off.
- Meetings: the microphone is no longer left on after a meeting when starting the microphone had failed.
- Settings: VoiceOver, Voice Control and Switch Control can switch pages in the Settings sidebar, and use "Back to Workspace".
- Notes: the Comments and History tabs of a meeting that was interrupted no longer stay on their loading text.
- Meetings, Notes, clipboard history and dictation history: text of deleted entries could stay in the encrypted search index on this Mac. The index is now rebuilt after deletes, once Lintel is not in use for a moment (never during a recording or a dictation), and this version rebuilds it once for earlier deletions, the first time each history is opened (a history that is switched off is not opened).
- Meetings: speaker recognition now works for meetings up to 3 hours (it used to stop at 90 minutes and split speakers into you and others); if the Mac has too little free memory for a meeting of 30 minutes or more, or recognising one track takes longer than about 3.5 minutes for a short recording (up to about 21 minutes for a 3-hour meeting) while the Mac is awake, the meeting is split into you and others instead. Unless "Keep recordings" is on, its audio is then deleted as usual, so the speakers cannot be recognised later.
- Meetings: when Lintel finishes a meeting a second time (after a crash, or with "Finish" or "Finish Transcript") and recognises the speakers again, the speaker you marked with "This is me" stays marked and the names you gave stay, when it can match those speakers again; before, the mark went back to the speaker on your microphone.
- Meetings: finishing a meeting again no longer removes the speakers it had already recognised or replaces them with you and others, also when speaker recognition is off by then.
- Meeting notes written by Claude: a very large number in the meeting or in the notes no longer makes Lintel quit.
- Meeting notes written by Claude: a point with a time said as a compound Polish hour ("wpół do dwudziestej pierwszej") is no longer removed.
- Meetings: after "Clear Library", the number of meetings in Settings is correct also when a later step of the clean-up fails.
- Notes: a copy that has your comments stays when its meeting or dictation is deleted, also when the comments are resolved.
- Notes: Undoing a change in a note is now saved. Before, the note could be stored as it was before the undo.
- Notes: Coming back to a note you are editing now shows its latest text.
- Meetings: audio that no longer belongs to any meeting is no longer deleted at once; it is kept encrypted for at least 30 days (longer when Lintel is rarely open), unless you clear the library or erase the data, and then deleted.
- Meetings and Dictation: Lintel stops sending to Claude when you delete the meeting, switch automatic notes off (notes you asked for are still written), or choose Off or Light during a dictation.
- Meeting notes: "Write on This Mac" also holds when the same notes are written again right after.
- Dictation with "My server": Lintel no longer picks by itself a model that does not run on this Mac, and says so when the one in use runs elsewhere, also in the pill after a dictation; until a model is chosen, your text is tidied without one.
- Meetings: quitting Lintel during a recording now closes the microphone at once and saves the audio first, and when speech detection fails, the recording goes on, the pill says "Still recording, finish the text later", and the meeting is left for you to finish instead of passing as quiet or finished.
- Meeting notes: when a recording ends because you quit Lintel or switch Meetings off, its notes are written the next time Lintel runs with Meetings and automatic notes on. With Claude, Lintel starts this only once (as with all notes, a request that fails is repeated once), only if Claude is still chosen, and not for a meeting you deleted.
- Quitting while the language model on this Mac is working, for example on meeting notes, stops it and frees it first, waiting at most 5 seconds.
- Dictation: once a dictation is interrupted (Escape while recording, quitting Lintel or switching Dictation off), Lintel starts no new send of its text.
- Dictation gives your previous clipboard back about a second after it pastes, also when you copied it in Lintel. It does not come back when another app marked it as confidential (a password, for example), because Lintel never reads that, when it is larger than 20 MB, or when you quit Lintel within that second; the dictated text then stays on the clipboard. Dictation pastes only into the app that was in front when the recording ended. Text that Lintel puts on the clipboard after a dictation, and transcripts copied with Lintel's copy buttons, stay out of Universal Clipboard.
- Dictation: Erase Data also forgets the choice of Claude and the model of your own server; choose them again to use them.

## [0.1.0-beta.2] - 2026-12-10

### Added

- Notes: **My notes**. Each meeting has a My notes tab where you write your own notes, next to the notes Lintel writes and the transcript. Only you write there: Lintel never changes them. They are saved as you type, and if saving fails Lintel says so, keeps your text and keeps trying.
- Dictation: **Tidy up my text** replaces the "Clean up text" switch in Settings → Dictation with a choice of Off, Light and Standard. Light only removes filler words such as "yyy", "eee", "um" and "uh" and never changes your words; it runs on this Mac without a model, as fast as pasting the raw text. Standard is the cleanup you had before (Cleanup prompt v2). If you had "Clean up text" on, you stay on Standard; if you had it off, you stay on Off.

- Dictation: you can now choose **Claude** in Settings → Dictation → **Tidy up with**, next to This Mac and My server, for the Standard and Full levels. It uses your own Claude Code and is always in the Tidy up with menu; once you choose it, the row says whether it is installed and signed in, with Check Again. The text you dictate is sent to Anthropic through it; the sound stays on your Mac, and nothing else (no app name, window title, clipboard, selection or your vocabulary) is sent. If Claude takes longer than 6 seconds after you release the key, the text it has not tidied is pasted as you said it and a short line says so. Nothing is sent unless you choose Claude; your choice is separate from the one for meeting notes.

- Dictation: a **Full** level of Tidy up my text (email layout, paragraphs for a long dictation, smoother style) is built and tested but not offered yet (its instructions keep corrections at least at Standard's level, lay out a greeting and sign-off whenever you say them, keep a number the way you said it and never guess a word they do not know; on the measured set it meets every quality target); it appears in the popup when it passes its quality checks.

- Dictation: a check that a name or a vocabulary word survives the cleanup is built and tested but off; in the measurement it added more fallback than its limit, so nothing changes yet.

- Notes: when Lintel suggests a name for a speaker, the meeting's transcript asks once, under that speaker's first words ("Marek?" with Yes and No), and the answer goes to the meeting.

- Meetings: **speaker names from the conversation**. When someone introduces themselves or is addressed by name, Lintel uses that name in the transcript and the notes. Settings → Meetings → Speaker names has "Your name" and a "From the conversation" switch (on by default). In a meeting's Speakers list you can click a name to change it (Return saves, Esc cancels); a name another speaker already has asks whether to merge them.
- The disk image has a designed window with the Lintel artwork.

### Changed

- Notes: a note now opens across the whole window (Return, a double click or Open), with "‹ All notes" to go back (⌘[ or Esc; ⌘W also goes back first). The note tabs and the path bar are gone: one note is open at a time, and the list remembers which one you were reading. An "Ask agent" run keeps going when you go back to the list.
- Notes: the Notes section now has a sidebar with All notes, Meetings and Dictations (with counts), a list grouped by day with a ring and one line of facts per note, and a preview of the selected note with the tabs Notes, My notes and Transcript. A search stays in the list you are in, and "Search All Notes" widens it. Empty lists say what to do next. The window has a Settings row at the bottom of the sidebar.
- Lintel now recognises the language of meetings automatically, with a "Languages" row in the Dictation and Meetings settings (a list of the languages you speak, shared by both). Short phrases that were written in the wrong language are corrected when the meeting ends. If you had picked a language for the Whisper model, it is now the first language on your list; choose "Always one language" to keep it fixed. Dictation does not detect the language yet: Whisper dictation keeps using Polish unless you edit the list or choose "Always one language"; automatic detection for dictation comes later.
- On a new install the dictation shortcut is **⌥ Space** (⌃⌥D when a macOS shortcut, another Lintel shortcut or an app that reserves it exclusively already holds it). If you used Lintel before this version, your dictation shortcut stays as it was. **⌥ Space is then a global shortcut, so it no longer types a non-breaking space ("twarda spacja") in other apps** while dictation is on; you can change it in Settings → Dictation → Dictate.
- Meeting notes now follow a topic layout: topics, decisions made and next steps. Notes written by a provider (Claude) start with a short intro; notes written by the model on this Mac, since notes prompt 7, have no intro, so the model never adds a sentence of its own about the meeting. They also show more of the points it checked (up to six per topic instead of ten in all). Notes written earlier stay as they are.
- On a new install, Dictation and Meetings are on, and app search, file search and clipboard history are add-ons that you turn on in Settings → Features. If you used Lintel before this version, every switch stays as it was.
- The welcome screen starts with dictation and meeting notes. It asks for the launcher shortcut only when app search, file search or window management is on; the shortcut stays in Settings → General and works only while one of them is on.
- On a new install, Lintel writes notes after each meeting with the model on this Mac; nothing is sent anywhere. The welcome screen offers the notes model download (with its size, and with the space needed when the disk is too full). Until the model is downloaded, meetings are recorded and saved as before and say that their notes are written once the model is on this Mac; meetings recorded since Lintel started get their notes as soon as the download finishes. If you used Lintel before this version, the notes switch stays as it was.

- Dictation: the recording indicator is now a small pill with only what you need: the ring or wave while you speak, and the running time and a ✕ when you point at it. Problems (a missing model, a denied microphone, a replaced microphone, Claude taking too long) appear as one short line, only when they happen.
- Dictation cleanup (Standard) keeps numbers, dates and other details as you said them and drops spoken self-corrections ("Tuesday, no, Wednesday" becomes "Wednesday").

### Fixed

- Settings → Features no longer says "All set" while a feature that is on still needs something: the banner names those features, the same ones that have a dot in the sidebar.
- Settings → Features → Result order lists only the features that are on, so a new install does not show a list for a launcher that is off.
- The feature switches in Settings → Features respond to VoiceOver's activate action and to Switch Control, like the other switches.
- Notes: the transcript's speaker column is as wide as the longest name (up to a limit, then the name wraps), so a full name such as "Anna Kowalska" is no longer cut, also at the largest text size.
- A meeting that was waiting for the notes model is no longer forgotten when Lintel restarts: it still says that its notes need the model, and it gets its notes when the model is downloaded.
- A meeting that waits for the notes model no longer loses its notes when the model is downloaded while Lintel is saving that wait: they are written as soon as the download finishes.

- Settings → Permissions and the Dictation and Meetings banners notice a change in Accessibility within about a second, without restarting Lintel.
- Meetings: a microphone that does not start is retried (after the start, on every change of the default input and with "Try again") and the recording keeps going; Lintel only says "Your microphone is not being recorded" when it really is not.
- Meetings: the start of a remote speaker's sentence is no longer lost before speech recognition picks it up.
- Meetings: a meeting that is finished later (after a crash or from the library) is transcribed with the speech model it was recorded with, never with the one chosen in Settings at that moment, so one meeting never mixes two engines.
- Meetings: correcting the language of short phrases at the end of a meeting uses the speech model that is already in memory and never loads a large model in the background.
- Meetings → Settings: the notes model row says when the model is missing and takes you to Models.
- Meeting notes: times, decimal numbers, dates and compound hours are checked against the recording correctly, so correct points are no longer removed.
- Dictation: a second dictation waits until the clipboard has been restored from the first, so your clipboard is not overwritten.
- The log no longer records the name or the identifier of your microphone, only a hash.

## [0.1.0-beta.1] - 2026-11-22

The first public beta.

### Added

- Lintel is signed with an Apple Developer ID and notarized, so macOS opens it without the Gatekeeper block. If you ran an earlier test build, grant Microphone, Accessibility, Screen & System Audio Recording and Full Disk Access to Lintel once more.
- Launcher panel on a global shortcut (Command-Space, or Control-Option-Space when Spotlight holds it) with fast app search, fuzzy matching and frecency ranking.
- App suggestions on an empty query, based on how long each app has been in front.
- File search by name with its own index kept fresh through FSEvents, and path search for queries that start with `/` or `~`. Indexing starts after the Full Disk Access step.
- Clipboard history in an encrypted store, with a list and preview, paste into the previous app, and controls for ignored apps, retention and clearing.
- Dictation (off by default) with on-device speech recognition, a recording HUD, paste into the active app, an encrypted history, and optional cleanup of the text by a built-in local model or a local server.
- Meeting recording (off by default) with microphone and system audio, speaker labels and notes written by a local model. Audio and text stay on this Mac.
- Notes workspace that brings meeting notes, transcripts and dictations together, with search, history and restore.
- Window management (off by default).
- Main window, a Settings window with Permissions and Advanced panes (Reset Ranking), and an About window with third-party notices.
- Welcome screen that sets the shortcut and walks through the steps of the features you enable.
- English and Polish interface.
- Lintel offers to move itself to Applications (or to your home folder's Applications when the system one is not writable) when it starts from a disk image or Downloads. It never replaces a newer installed copy, and moves the original to the Trash after the new copy is checked.
- In-app updates. Lintel asks once, after the welcome screen, whether it may check for updates, and makes no update request before you answer. Settings → General → Updates has automatic checks, automatic downloads, beta versions (on by default in a beta) and Check Now. Updates are signed and checked before they are installed, and your permissions stay granted across them. An update that is ready waits until a recording or its processing ends before it restarts Lintel.

### Changed

- Meeting notes (prompt v6): a task is listed once and small-talk tasks are left out, questions that do not say what they ask about and reports of a problem without a cause or fix are left out, and when the final organising step fails the topics shown are spread over the whole meeting instead of the first ones.
- Pounce is now called Lintel, with a new icon and brand colors.
