---
paths:
  - "Sources/LintelProviders/**"
  - "Tests/LintelProvidersTests/**"
---

# External AI providers (`LintelProviders`)

## Scope

`LintelProviders` (spec `2026-11-10-external-ai-providers`, ADR 0011; wired into `MeetingsPlugin` (the notes provider, `Sources/MeetingsPlugin/MeetingsSystem.swift:56-60`) and `DictationPlugin` (the tidy-up provider, spec `2026-11-25-dictation-cleanup-levels` Phase 5, `Sources/DictationPlugin/DictationProviders.swift`)) runs an external AI provider's CLI as a child process behind a consent check.

## Parts

Parts: `ProviderDescriptor` (Claude Code only; the one place the argv is made, `isolationProblems` names every missing isolation flag and every forbidden one, `classify`/`parseOutput` sort the JSON on stdout and stderr into the closed `ProviderFailure`; `isolationVerified` is `true` for `claudeCode` (`ProviderDescriptor.swift:142`; the doc comment at :121 still says `false`), so a run starts only after `ProviderRunner` has checked the argv and asked the consumer's authorization), `ProviderLocator` (fixed directories, symbolic links resolved first, owner and write-bit checks, no shell, no user `PATH`), `ProviderProcess` (`posix_spawn` in its own process group, stdin only, a new empty `0700` working directory (below), environment allowlist with `USER` plus the descriptor's fixed variables (they keep the Mac's details out of the request; check them with `scripts/provider-canary/request.py` before a release and on a new CLI range), output limits, timeout and cancel kill the whole group, signalled only while the leader is unreaped; non-blocking pipes, so a grandchild that left the group cannot hold a run open longer than 2 s after the leader exits; the only file that starts a process), `ProviderGate` (one run at a time per provider and `ProviderLane`, FIFO inside a lane: `background`, the default, is Meetings and the probes; `interactive` is dictation, so a long notes run never delays a dictation chunk; `ProviderRequest.lane` and the `lane:` of `status(of:)` / `report(of:)` default to `background`), `ProviderRunner.run` (the only way to run a process with content: refuses on an unverified descriptor or an argv with a problem, then asks the consumer's `ProviderAuthorization` twice for every start: after the queue, and again directly before the process, because the version probe of a hand-picked binary may take 30 s in between) and `ProviderSystem` (`live` / `quiet`, the quiet process counts starts and starts nothing). No `fatalError`, `try!` or force unwrap. Not a protected contract: in-tree.

**Working directory.** The path goes to the CLI, so no folder above it holds the account name or a project's `.claude/`: each consumer has one folder, `lintel-provider-<hash of its caches directory>`, in the system's temporary directory, and each process gets a new directory in it, removed after the process. The folder is made again when the system removed it, and a run ends with `launchFailed` unless it is a real directory of this user with mode `0700`, not a link. `sweepStaleWorkspaces()` removes what a crash left, in the background: it reads this folder and the caches directory, never the temporary directory itself (it can hold hundreds of thousands of entries), and a run of the consumer waits for it (`ProviderSweeps`; a cancelled run stops waiting at once, so quitting never waits for a sweep).
