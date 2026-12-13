# Loopback code to LintelSpeech (post-meeting actions, step 1.0)

Source doc: .ai/specs/2026-12-09-post-meeting-actions.md (Phase 1, step 1.0)

## Goal

Move the loopback-only HTTP client out of `DictationPlugin` into `LintelSpeech`, so that Meetings' "My server" actions writer (step 1.6) can use it without importing a plugin. No change in behaviour.

## Scope

- `LoopbackPolicy`, `LoopbackTransport` (with `HTTPTransport` and `TransportError`) and `EndpointProbe` (with `LLMEndpoint`) move from `Sources/DictationPlugin/` to `Sources/LintelSpeech/Loopback/` and become `public`.
- `DictationPlugin` uses them from there.
- Their tests move to `LintelSpeechTests`. The `URLProtocol` stub they share with `FormattingSettingsTests` moves to `LintelTestSupport`, so `LintelSpeechTests` takes that test-only dependency.
- A source scan keeps the moved types out of `DictationPlugin`.
- `CODE_REVIEW.md` and the `AGENTS.md` `LintelSpeech` and Dictation entries are updated.

## Non-goals

- Any behaviour change: addresses accepted, session configuration, redirects, probe ports, timeouts.
- Any other step of the spec (no contracts, no writer, no new consumer).
- New dependencies of a shipped target, new products, `CHANGELOG.md` (nothing user-visible).

## Implementation Plan

### Phase 1: Move

1. Move the three source files, make the API `public`, add the missing import in `DictationPlugin`.
2. Move the tests and the stub, add the placement scan.

### Phase 2: Docs

1. Update `AGENTS.md` and `CODE_REVIEW.md`.

## Risks

- A widened access level could change which declaration a name resolves to; the build and the unchanged test bodies cover it.
- `LoopbackStub` keeps one process-wide static state, as before. The move leaves one user suite in each of the two test targets.

## Progress

PR: #392

> Convention: `- [ ]` pending, `- [x]` done. Append ` — <commit sha>` when a step lands. Do not rename step titles.

### Phase 1: Move

- [x] 1.1 Move the loopback sources to LintelSpeech and make them public — ae9fee9f
- [x] 1.2 Move the loopback tests to LintelSpeechTests and add the placement scan — c709deb9

### Phase 2: Docs

- [x] 2.1 Update AGENTS.md and CODE_REVIEW.md — 8300eee7
