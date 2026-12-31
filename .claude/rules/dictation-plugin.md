---
paths:
  - "Sources/DictationPlugin/**"
  - "Tests/DictationPluginTests/**"
---

# Dictation plugin: recording, HUD, settings pane

Read first: `Sources/DictationPlugin/`, `Tests/DictationPluginTests/`, `.ai/specs/2026-11-01-voice-dictation.md`, `docs/decisions/0003-speech-engine.md`, `docs/decisions/0004-dictation-formatting.md`.

## Basics

The audio, engine, model-download and llama.cpp types named below and in `dictation-cleanup.md` (`MicrophoneCapture`, `ParakeetEngine`, `SileroVAD`, `ModelCatalog`/`ModelManager`, `LlamaRuntime`, `KeepWarmRuntime`, ...) live in `Sources/LintelSpeech/` since the shared-speech extraction (ADR 0006); the plugin keeps the policy around them. Enabled by default since 2026-11-24.

## HUD pill (minimal HUD spec `2026-11-25-minimal-hud`, Phase 2)

The dictation HUD is a `LintelPill` in a fixed transparent 580 × 56 pt non-activating panel (`PillHoverHost`: the pill's pixels take the pointer, the rest passes clicks through); `HUDState.pill(elapsed:microphoneLineVisible:)` maps every state (`nil` for a partial cleanup, OD-4), `HUDModel` owns the hover (`PillHoverModel`), the 3 s replaced-microphone line (OD-11, `InputFallback.pillLine` in `LintelSpeech`) and the buttons (`HUDPillAction`), `HUDPlacement` puts the pill's bottom edge 48 pt above the visible frame; the gallery scene is `dictation.hud-pills` (`DictationPlugin+HUDGallery.swift`, DEBUG), the QA keys `plugins.dictation.qaHUDHover` / `qaHUDReduceMotion` are in `docs/qa.md`.

The pill is led by Hum (spec `2026-12-23-hum-pills`): the face, the sign beside it, the amber dot and the sizes come from `PillContent` and `LintelPill` in `LintelUI`, so a plugin state only names its `PillGlyph`. `DictationHUDView` keeps one timeline for every state, so Hum cross-fades from face to face, and gives the pill a new identity after the panel was hidden, so the old face is never shown on the next dictation.

## Recording, models and paste

`RecordingGesture` (tap/hold/menu/Esc state machine), `DictationController` (glue: microphone permission asked only on the key press, model check, Esc claim, HUD, paste), `DictationSession` (actor; VAD segments go to the engine while recording, the model loads in the background; a detector that threw makes an empty result `Failure.engine`, never "nothing was heard"), `SpeechEngine` (`ParakeetEngine` through FluidAudio `AsrModels.loadLocal`, never `downloadAndLoad`), `SileroVAD`, `MicrophoneCapture`, `TextPaster` (transient marker, guarded clipboard restore), `DictationHUDPanel` + `HUDState`, `ModelCatalog`/`ModelManager` (the only code that downloads: HTTPS to the Hugging Face allow list, pinned revisions, SHA-256 per file, resumable, atomic rename).

**Quitting and switching off.** `DictationController.stopCapture()` closes the microphone and drops a dictation that is still recording (nothing of it is on disk); it waits for the microphone only (`DictationSession.closeMicrophone()`), never for the model. A quit while the text is composed, or ready and not yet pasted, neither pastes nor copies it; with the history on it goes to the history (`pasteResult` `.failed`), as spoken when the formatter had not finished (`DictationSession.transcript()`, which sends nothing more to a formatter), within `closeLimit` (the host's capture budget is 3 s, so a model still loading may lose it); with the history off nothing is saved. Escape does nothing while the text is composed. Switching Dictation off is unchanged. A dropped session (Esc, a failure, a quit) gives its model lease back apart from closing its microphone, so neither waits for the other. `shutDown()` waits for both and for `evictIdle()` at most `closeLimit`; a model that loads later is still given back and evicted. A dropped dictation starts nothing more with its text: `dropSession` calls `session.abandon()` before anything is awaited, and the question is asked directly before: a speech segment is handed to the engine lease (not again inside the lease's queue), a request to the user's server and its retry, a provider's process with the text, and a generation on this Mac (also before the model is taken for a chunk). Loading a model, which takes no audio or text, is not asked.

**Command-V only goes to the app meant for the text:** a dictation's to the app in front when the recording ends (Q6), the history's to the app the panel was opened over. Another app or none in front when the keystroke is due means the text is only copied.

**The previous clipboard (`TextPaster`).** The dictated text is written for this Mac only (`currentHostOnly`), pasted or only copied. The previous clipboard comes back after every paste, with the markers (plus the transient one) and the write options it had. Lintel's own write is read even when marked, and is recognised by `PasteboardClient.ownWriteOptions()` (the change count, never a marker), so a second dictation, or one after "Copy Markdown", gives it back; a marked copy of another app is neither read nor restored. While a restore still waits and our paste is still there, what it holds is reused instead of reading the clipboard.

## Sleep, lock and user switch

`WorkspaceClient.observeUserAway` (the app's `SessionPresenceMonitor`: sleep, wake, session switch, and the screen lock from two undocumented distributed notifications with `.deliverImmediately`; a display that only sleeps is not away) tells `DictationController` when the user cannot see the session. A recording then ends at once (`DictationSession.closeForInterruption()`, the audio stays in memory and is composed now or after the wake), and **nothing is pasted**: not the recording's text, and not a text that was still being composed or waited for the shortcut's keys (`TextPaster.paste(mayPaste:)`, `.withheld`, pasteboard untouched). The history closure gets the entry (`pasteResult` `.failed`) also while the history is off, because it also counts the words; only when it says it did not store the text is the text copied (this Mac only, transient, no restore). The pill (`HUDState.interrupted`, 8 s, no button) waits until the user is back; nothing said means no pill. Tests use `FakeWorkspace.setAway` and nothing sleeps or locks.

## VoiceOver and Switch Control (LIN-145)

`AnnouncementGate` (`DictationHUD.swift`) is what VoiceOver hears: a recording's words only when they change, the countdown (`HUDState.countdownAnnouncement`) once when it begins (the number on the pill and in its label keeps changing: `DictationSession` sends `limitApproaching` at each whole second, from the recorded samples), a state that ends by itself every time it is shown, with the pill button's name after the line. A pill with a button stays `HUDState.assistedButtonDuration` (20 s) instead of 3 s while VoiceOver or Switch Control runs (`HUDState.hidesAfter(assisted:)`; `DictationHUDPanel` asks `NSWorkspace` at every show, tests inject the answer). Voice Control has no such answer in AppKit, so it gets the normal times. A press on a pill's button runs its action and then hides the pill, with or without VoiceOver (a pill the action shows itself stays; ✕ is the controller's). The pill never takes the keyboard, so a new button on it needs a path that does not go through the pill.

## Settings pane

The Dictation settings pane (`DictationSettingsPane`): in the main window `DictationPaneContent` on the `SettingsPane` template with Basics (Dictate, Speech model with the `ModelChoiceRow` summary and "Use Downloaded Model" while a chosen folder is used, the Whisper language only for Whisper, "Tidy up my text" (Off, Light, Standard) and, at Standard, where it runs), Advanced (input device, restore the clipboard) and History (Keep a history, Keep for, At most, Clear History…); banner from `settingsStatus`, which only reads the model place and microphone that `DictationSettingsModel.refreshStatus()` caches on activation, pane appear and app activation (`AppActivationObserver`): "1 thing to do"/"2 things to do" with Get It in Models (`.models(packageID:)`) and Allow Microphone (`.plugin(id: "allowMicrophone")`, asks only on the click) for a missing model or a `.notDetermined` microphone, "History is paused" with Try Again (`.plugin(id: "retry")`) when the history cannot be opened, else Ready; a denied microphone or Accessibility is listed by the shell's derivation and counted in the title's number (`ThingsToDo` in `LintelUI`).

## Real-model tests

Real-model, real-download and real-LLM tests are off by default (`LINTEL_DICTATION_MODEL_FOLDER`, `LINTEL_DICTATION_DOWNLOAD`, `LINTEL_LLM_URL` + `LINTEL_LLM_MODEL`, `LINTEL_LLAMA_MODEL`, `LINTEL_LLM_DOWNLOAD`).
