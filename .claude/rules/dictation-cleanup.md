---
paths:
  - "Sources/DictationPlugin/*Formatt*.swift"
  - "Sources/DictationPlugin/Cleanup*.swift"
  - "Sources/DictationPlugin/LightCleaner.swift"
  - "Sources/DictationPlugin/Segmenter.swift"
  - "Sources/DictationPlugin/SpokenNumbers.swift"
  - "Sources/DictationPlugin/TermCheck.swift"
  - "Sources/DictationPlugin/Provider*.swift"
  - "Sources/DictationPlugin/DictationProviders.swift"
  - "Sources/LintelSpeech/Loopback/**"
  - "Sources/DictationPlugin/Tidy*.swift"
  - "Sources/DictationPlugin/DictationSettings.swift"
  - "Sources/DictationPlugin/DictationPlugin.swift"
  - "Sources/DictationPlugin/DictationSession.swift"
  - "Tests/DictationPluginTests/*Cleanup*.swift"
  - "Tests/DictationPluginTests/*Formatt*.swift"
  - "Tests/DictationPluginTests/*Provider*.swift"
  - "Tests/DictationPluginTests/*Eval*.swift"
  - "Tests/DictationPluginTests/FullLevelTests.swift"
  - "Tests/DictationPluginTests/TermCheckTests.swift"
  - "Tests/LintelSpeechTests/Loopback*.swift"
  - "Tests/DictationPluginTests/Fixtures/cleanup/**"
  - "scripts/dictation-eval/**"
---

# Dictation plugin: cleanup levels, formatting, providers

## Cleanup levels (spec `2026-11-25-dictation-cleanup-levels`, Phases 1 and 2)

`plugins.dictation.cleanupLevel` (`DictationSettings.CleanupLevel`: `light`/`standard`/`full`, missing or unknown = `standard`) sits next to `mode`, which stays the on/off switch (`raw` = Off); `effectiveLevel` is `nil` while `mode == .raw`, a stored `full` runs as Standard while `DictationSettings.fullIsOffered` (also `DictationSettings(_:offersFull:)`) is off, which it is since the Phase 2 measurement (2026-11-26: Full v1 missed the self-correction target, 57 % against Standard's 71 %, and two more; v3 meets every Full target on the owner's corpus but the owner has not decided to offer it, so it stays off; a DEBUG build turns it on with `plugins.dictation.qaOfferFull`), and `usesModel` is true for Standard and Full. `DictationPlugin.formatter(settings:…)` picks by the effective level: `LightCleaner` (a pure `TextFormatter` that removes the fixed PL/EN filler tokens `yyy yy eee ee eem yhm um uh erm uhm` and nothing else: no repetition, no "no/więc/jakby/tak", no digit, no vocabulary word (`protectedWords`), a text without fillers comes back byte for byte; no model, no server, no lease, `prepare()` does nothing) for Light, the server or built-in formatter for Standard and Full (the level goes into `LocalLLMFormatter(level:)` / `BuiltInFormatter(level:)`, so the prompt and the guard limits are the level's), none for Off.

## Full (owner decision 2026-11-26)

Standard plus the layout of a message (a spoken greeting and sign-off on their own lines, whatever the length of the message since Full v2, 2026-11-26; a message with neither stays one line), paragraphs for a longer dictation with several thoughts, and a smoothed style; never new content, never a cut. `CleanupPrompt.system(for:)` / `examples(for:)` / `version(for:)` (Standard = `system` / `examples` / `version` 2, byte for byte as before; Full = `fullSystem` (Standard's rule text word for word plus the Full rules) + `fullExamples` + `fullBaseExamples` (Standard's pairs with numbers kept as words) + `fullClosingExamples` (the self-corrections, last), `fullVersion` 3 (v3: a number keeps the form the transcript has, a clock time as hours and minutes is written "15:45", an unknown word is never guessed), snapshot `prompt-full-v3.txt`, the snapshots of v1 and v2 stay as history), `FormatterGuard.check(input:output:level:)` (at Full: the wider plain range `fullPlainLengthRange`, `InventedLayout` = a greeting or sign-off the speaker did not say, `SpokenNumbers.lostNumbers` = a number that is gone, self-correction chunks exempt; Standard's check is unchanged).

## Term check (spec Phase 3, built, off)

`TermCheck` (`TermCheck.swift`) and `FormatterGuard.Reason.lostTerm`: at Standard and Full a vocabulary term or spoken variant the transcript holds (`check(…vocabulary:)`, passed by `LocalLLMFormatter` / `BuiltInFormatter` from the plugin's `protectedWords`) and a capitalised word that does not start a sentence must come back (case and diacritics folded, a name may be inflected by its stem, a chunk with a self-correction signal is exempt). `FormatterGuard.checksTerms` is `false`: measured 2026-11-27 (Standard v2 and Full v1, built-in Qwen3 4B) it adds one chunk of fallback on the owner's corpus (2.4 points of 42, over the 2-point limit) and one on FLEURS EN (1.7 of 60), and keeps no term the baseline did not, so nothing changes for users; the owner decides, turning it on is that constant. `scripts/dictation-eval/check_terms.py` counts the corpus terms and `LINTEL_DICTATION_EVAL_VOCAB` gives the eval a vocabulary.

## History and the "Tidy up my text" row

`recordHistory` writes Light as `format_mode = clean` with `formatter_model = nil`. The pane's "Tidy up my text" popup is `TidyUpRow` (`FormattingSettingsModel.choice`: Off/Light/Standard/Full, Full only while offered (`choices`), writes both keys; the model, server and "Try it" rows show for Standard and Full, and Full on the smallest catalog model adds "Works best with the Recommended assistant.", `showsSmallModelHint`) and its gallery scene is `dictation.tidy-up` (`DictationPlugin+Gallery.swift`, DEBUG).

## Eval scripts

`scripts/dictation-eval/run.sh --level light|standard|full` measures a level offline (Light needs no model); `--source provider` (Phase 4, off unless `LINTEL_DICTATION_EVAL_PROVIDER=claude-code` and `LINTEL_DICTATION_EVAL_PROVIDER_MODEL` are set) sends each chunk through `ProviderRunner` to the real Claude Code CLI, replays the session's chunk times and records the latency from the key release (`DictationProviderEval.swift`, offline tests over a fake `ProviderSystem`; `scripts/dictation-eval/provider_summary.py` prints p50/p90 against the release limits (Standard and Full 6 s, owner decision 2026-11-27) and the provider failures apart; public text only, the owner's corpus needs consent, A14) and `scripts/dictation-eval/check_full.py` counts what Full must not do (invented greeting or sign-off, lost number or word, a short item without a spoken greeting or sign-off that gets a line break; the literal count is printed too) from the raw transcripts and the results.

## Formatting with a server (Phase 2)

Phase 2 formatting: `LoopbackPolicy` (pure; only `127.x.x.x`, `[::1]`, `localhost` rewritten to `127.0.0.1`, plain `http`), `LoopbackTransport` (ephemeral session, no proxy/cache/cookies, redirects refused, every URL checked) and `EndpointProbe` (`GET /v1/models` on 11434, 1234, 9931 and the Settings address), all three in `Sources/LintelSpeech/Loopback/` (the plugin only uses them), `Segmenter` (chunks of about 40 to at most 60 words), `TextFormatter` (`RawFormatter`, `LocalLLMFormatter`), `CleanupPrompt` (versioned, snapshot-tested), `FormatterGuard`; a chunk the model cannot clean comes back raw, and `dictation.pasteLastRaw` pastes the raw transcript of the last dictation (kept in memory only).

**A server on this Mac may run a model elsewhere** (Ollama's cloud models). `EndpointProbe` also reads `GET /api/tags` and answers `ModelLocality` per model (`onThisMac` only for an entry with the size and digest of a file and no `remote_model`/`remote_host`; a name ending in `cloud` is `elsewhere`; anything else is `unknown`). "On this Mac" means "the server says so": a tunnel on the same port to a server on another computer looks the same, and Lintel cannot tell. What a server answered holds until Lintel quits, also "cannot say"; only a server that was not reached is asked again. Lintel takes by itself only a model that is `onThisMac`; the user may pick any, and the pane says so under it. Until a model is chosen the server source tidies with `LightCleaner`, and the pane says to choose one. The server formatter asks `serverTarget` for every chunk and before its second try, so Off, Light or another source chosen during a dictation sends nothing more. "Erase Data" forgets the server's model and keeps its address. A choice that is `elsewhere` stays: `OutsideModelNotice` reads the list beside a dictation (never ahead of the paste), the pill says `sentOutside` once per launch, only when that dictation's text may have reached the server (only a failed connection, with which nothing arrived, takes that back; no HTTP status does), and the Settings status asks for attention. The line comes before "pasted without cleanup" on purpose (lead's decision): with a server that always fails it would otherwise never be shown, while a failed cleanup shows in the text and at the next dictation. A copy, a problem and the provider's line come before it.

## Built-in LLM (Phase 4)

Phase 4 built-in LLM: `LLMRuntime` (port), `LlamaRuntime` (actor on its own serial queue over llama.cpp: greedy sampling, the model's chat template, cancellation between tokens, no logging of prompts or answers), `KeepWarmRuntime` (loads on the first request or `warmUp()`, frees after `keepWarmMinutes`), `BuiltInFormatter` (a `TextFormatter` over `KeepWarmRuntime`: the same `CleanupPrompt`, `Segmenter` and `FormatterGuard` as the server formatter, `prepare()` loads the model while the user speaks, a missing model, a load or decode error or the time limit gives the raw chunk; `FirstResult.within` gives up without waiting for an uninterruptible load), settings `plugins.dictation.llmSource` and `plugins.dictation.builtInLLMModel`, `LLMModelCatalog` (the downloadable GGUF models, compiled in: pinned revision and SHA-256, a one-file `ModelPackage` each, installed by a second `ModelManager` into `Plugins/dictation/llm/`; no user-chosen GGUF files; Settings → Dictation → Basics offers "Built-in (Lintel)" next to "My server"; the catalog models that fit the Mac's memory are downloaded and removed in Settings → Models, and `FormattingSettingsModel` keeps the choice of source and model).

## Provider source (spec `2026-11-25-dictation-cleanup-levels`, Phase 5; risk-high: the dictated text leaves the Mac)

`plugins.dictation.llmSource = provider` with its own `plugins.dictation.provider` + `providerModel` (never inherited from Meetings; choosing Claude in Settings → Dictation → Tidy up with is the consent, no window). `DictationSettings.effectiveSource(for:builtInInstalled:offered:)` says where a level runs: the provider only for the levels in `ProviderLevels.offered` (`[.standard, .full]`, owner decision 2026-11-26) while a selection is valid, else the local fallback (the built-in model when installed, else the server, else nothing); the stored source is never rewritten. `ProviderFormatter` (a `TextFormatter` over `ProviderRunner.run` on the `interactive` lane, the same `CleanupPrompt`, `Segmenter` and `FormatterGuard` as the local formatters; messages flattened by the `cli1` rule the Phase 4 measurement used; its authorization re-reads the settings before every process) never sees the focus context, vocabulary, clipboard, selection, window title or audio (`ProviderFormatterTests` check the bytes and the source); a failure is one closed `FallbackReason` (`tooSlow`, `provider(notSignedIn|rateLimited|network|unavailable)`), never the provider's words. `DictationSession.releaseDeadline` (`ProviderLevels.releaseDeadline`: Standard and Full 6 s from the key release (owner decision 2026-11-27, Standard was 4 s), on an injected clock) cancels the requests still out and pastes those chunks as spoken; `HUDState.pastedAsSpoken` is the one-line problem message, and the normal state shows nothing about the provider. History `formatter_model` is `cli:<provider>/<model>`. The pane's `TidySourceRows` (the "Tidy up with" menu, listing Claude always (its descriptor names it, and nothing starts), "Add a provider…" disabled; the fixed sentence; the status line under the chosen provider, whose two probes run only once the user chose it as the source, one at a time, off the way of the server list) has its gallery scene `dictation.tidy-source`. No manual binary path for dictation.
