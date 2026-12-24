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

## Recording, models and paste

`RecordingGesture` (tap/hold/menu/Esc state machine), `DictationController` (glue: microphone permission asked only on the key press, model check, Esc claim, HUD, paste), `DictationSession` (actor; VAD segments go to the engine while recording, the model loads in the background; a detector that threw makes an empty result `Failure.engine`, never "nothing was heard"), `SpeechEngine` (`ParakeetEngine` through FluidAudio `AsrModels.loadLocal`, never `downloadAndLoad`), `SileroVAD`, `MicrophoneCapture`, `TextPaster` (transient marker, guarded clipboard restore), `DictationHUDPanel` + `HUDState`, `ModelCatalog`/`ModelManager` (the only code that downloads: HTTPS to the Hugging Face allow list, pinned revisions, SHA-256 per file, resumable, atomic rename).

**Quitting and switching off.** `DictationController.stopCapture()` closes the microphone and drops the dictation (nothing of it is on disk); it waits for the microphone only (`DictationSession.closeMicrophone()`), never for the model. A dropped session (Esc, a failure, a quit) gives its model lease back apart from closing its microphone, so neither waits for the other. `shutDown()` waits for both and for `evictIdle()` at most `closeLimit`; a model that loads later is still given back and evicted. A dropped dictation starts nothing more with its text: `dropSession` calls `session.abandon()` before anything is awaited, and the question is asked directly before: a speech segment is handed to the engine lease (not again inside the lease's queue), a request to the user's server and its retry, a provider's process with the text, and a generation on this Mac (also before the model is taken for a chunk). Loading a model, which takes no audio or text, is not asked.

**Command-V only goes to the app meant for the text:** a dictation's to the app in front when the recording ends (Q6), the history's to the app the panel was opened over. Another app or none in front when the keystroke is due means the text is only copied.

**The previous clipboard (`TextPaster`).** The dictated text is written for this Mac only (`currentHostOnly`), pasted or only copied. The previous clipboard comes back after every paste, with the markers (plus the transient one) and the write options it had. Lintel's own write is read even when marked, and is recognised by `PasteboardClient.ownWriteOptions()` (the change count, never a marker), so a second dictation, or one after "Copy Markdown", gives it back; a marked copy of another app is neither read nor restored. While a restore still waits and our paste is still there, what it holds is reused instead of reading the clipboard.

## Settings pane

The Dictation settings pane (`DictationSettingsPane`): in the main window `DictationPaneContent` on the `SettingsPane` template with Basics (Dictate, Speech model with the `ModelChoiceRow` summary and "Use Downloaded Model" while a chosen folder is used, the Whisper language only for Whisper, "Tidy up my text" (Off, Light, Standard) and, at Standard, where it runs), Advanced (input device, restore the clipboard) and History (Keep a history, Keep for, At most, Clear History…); banner from `settingsStatus`, which only reads the model place and microphone that `DictationSettingsModel.refreshStatus()` caches on activation, pane appear and app activation (`AppActivationObserver`): "1 thing to do"/"2 things to do" with Get It in Models (`.models(packageID:)`) and Allow Microphone (`.plugin(id: "allowMicrophone")`, asks only on the click) for a missing model or a `.notDetermined` microphone, "History is paused" with Try Again (`.plugin(id: "retry")`) when the history cannot be opened, else Ready; a denied microphone or Accessibility is listed by the shell's derivation and counted in the title's number (`ThingsToDo` in `LintelUI`).

## Real-model tests

Real-model, real-download and real-LLM tests are off by default (`LINTEL_DICTATION_MODEL_FOLDER`, `LINTEL_DICTATION_DOWNLOAD`, `LINTEL_LLM_URL` + `LINTEL_LLM_MODEL`, `LINTEL_LLAMA_MODEL`, `LINTEL_LLM_DOWNLOAD`).
