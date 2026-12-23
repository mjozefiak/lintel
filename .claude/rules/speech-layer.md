---
paths:
  - "Sources/LintelSpeech/**"
  - "Tests/LintelSpeechTests/**"
---

# Speech layer (`LintelSpeech`)

## Audio and engines

`LintelSpeech` (ADR 0006, extracted from `DictationPlugin` without a change of behaviour) is the shared speech layer: `AudioPorts` (`AudioInput`, `SpeechEngine`, `VoiceActivityDetector`, `SampleStore`), `MicrophoneCapture` (a stored input device that is not listed, e.g. an unplugged USB microphone, never fails a capture: `InputDeviceResolution` makes it record from the default input and report an `InputFallback` through `InputFallbackReporting`; the choice and its name stay in `plugins.<id>.inputDevice` / `inputDeviceName`, and both HUDs name the devices, never a UID).

An `AVAudioEngineConfigurationChange` (a new default output, a monitor hot-plugged, a sample-rate change) is not a lost microphone: the capture builds a new engine on the same device (or on the default input when the chosen one is gone) and the stream goes on with the gap filled with silence; it ends, and dictation reports `.audioLost`, only when no input can be started again (`CaptureEngine` is the seam the tests fake), `ParakeetEngine` + `SileroVAD` + `LazyVAD` (`VADTuning`: thresholds and times of the segmentation, FluidAudio's defaults unless a caller passes its own; Meetings uses 0.5/0.35 through `MeetingVAD.tuning` and sends 300 ms before and 200 ms after every range through `SegmentWindow`, never more than the 15 s window; issue #135), `WhisperKitEngine` + `SwitchingEngine` + `RepetitionFilter`, `ModelCatalog` / `LLMModelCatalog`, `ModelManager` + `ModelDownloader`, and the llama.cpp runtime (`LLMRuntime` with the neutral `ChatMessage`, `LlamaRuntime(contextLength:)`, `generateResult` with the token-limit flag, `KeepWarmRuntime`), and the loopback-only HTTP client for a server on this Mac (`Loopback/`, moved from `DictationPlugin` by step 1.0 of spec `2026-12-09-post-meeting-actions` without a change of behaviour: `LoopbackPolicy`, `LoopbackTransport` with `HTTPTransport` and `TransportError`, `EndpointProbe` with `LLMEndpoint`; used by `DictationPlugin`, `LoopbackPlacementTests` keeps a copy from coming back there, and the tests that stub the network use `LoopbackStub` from `LintelTestSupport`). Everything a plugin uses is `public`.

## Models and leases

`ModelManagers.shared` hands out one `ModelManager` per directory (installs and deletes run one at a time). `SpeechEngineLease.shared` and `LLMLease.shared` own every engine/LLM load and unload: key `(model id, folder)` / `(model id, context length)` shared by a counter, one resident model, `ModelLeaseError.busy` for another key while a lease is active (an idle warm model is replaced at once), keep-warm from the last release, `isWarm(modelID:folder:)` for a caller that must pick a model without a load holding the lease (the language repair does, issue #315), `interactive` before `background` in one queue, a running `background` generation cancelled between tokens and retried, and a `.spool` result when the background speech queue holds 60 s of audio; their tests run under TSan in CI. `DictationPlugin` goes through them (`KeepWarmRuntime` is a thin adapter over `LLMLease`).

## Who is recording

`RecordingClaim.shared` (spec `2026-12-23-voice-notes`, Recording) is the app's one answer to "who is recording", for plugins that never import each other. A voice note records alone; a meeting and a dictation do not exclude each other. `take(_:)` returns a `Token` that gives back its own place only (also when it is dropped), or throws a `Refusal` that names the holder (no user text); `holder` and `changes()` are the read side for a player. **Held:** a dictation from the key press until it is over (its pill is on screen until then); a meeting from its start, with or without a microphone, until the capture is over (`processing`), not until the meeting is saved. A new recorder takes it before it opens a microphone and releases it on every way out. Its tests run under TSan in CI.

## Language building blocks

**Language building blocks** (spec `2026-11-23-automatic-language-detection`, phase 1, not wired into any plugin yet, so nothing changes for users): `Sources/LintelSpeech/Language/` holds `SpeechLanguageCatalog` (Whisper's languages with script and `parakeetSupported`), `ScriptHint` (the future replacement of `ParakeetLanguage`), `TextScript`, `TextLanguageIdentifier` + `NaturalLanguageIdentifier` (Apple `NaturalLanguage`), `LanguageProfile`, `SuspectSegmentPolicy` + `BackChannelPhrases`, `SpeechEngineRouter` and `SpeechRequestOptions`; every transcription request carries its own options (`SpeechEngine.transcribe(_:options:)`, `SpeechLease.transcribe(_:options:)`) because the lease shares one engine, and `WhisperKitEngine` can pick the language among the listed ones only (`WhisperLanguageDetection.swift`). Real-model and corpus tests are off by default (`LINTEL_LANGUAGE_WHISPER_FOLDER`, `LINTEL_LANGUAGE_EVAL_AUDIO` + `LINTEL_LANGUAGE_EVAL_OUT`).
