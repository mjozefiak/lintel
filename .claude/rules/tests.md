---
paths:
  - "Tests/**"
---

# Tests

Read first: `Tests/<Target>Tests/`.

## Rules for every test

Swift Testing (`import Testing`).

## Shared waiting helpers (`LintelTestSupport`, a test target adds it to its `dependencies`)

`TestClock` (manual time with atomic sleeper registration and cancellation; `advance(by:)`, `sleeperCount`, `waitForSleepers`, and the adapters `sleeper`, `date(origin:)`, `continuousNow(base:)` for ports that are not a `Clock`), `ImmediateClock` (sleeps end at once, with a spin guard), `NeverClock` (ends only by cancellation, on a continuation), `CountLatch`, `Latch`, `ChangeBell`, `waitForObserved` (`@Observable` state on the main actor) and `pollUntil` (last resort). Every wait takes a `guard` (default 60 s; `HangGuard`: a latch or a bell calls a wait hung only when the main actor and the pool have also come round 50 times, so a starved CI runner is not a hang) that only turns a hang into one `Issue` at the caller's line and a `false` result, answers cancellation with `false`, and never counts yields; a test must not assert on the guard. New tests use these instead of a private clock, gate or poll loop; existing copies migrate in later PRs. `LintelTestSupportTests` runs in CI under TSan once the step is added to `ci.yml`.

## Speed

A test harness that opens databases calls `DatabaseFactory.skipDiskSyncForTests()` (DEBUG, one way for the process): waiting for the disk was most of the time of the database-heavy tests. No file in `Sources/` may call it (`SkipDiskSyncTests`). A suite that computes for seconds without a suspension takes `.ownThread` (`MeetingsPluginTests`): it runs on a few threads beside the cooperative pool, so it keeps no state between its tests and a limit on its time counts `ownTime`. A fake that records a call a test waits for fires the signal that wait listens to; otherwise the wait lasts until its 60 s guard.

## Coverage and CI

CI runs `swift test` only (plus `--sanitize=thread` for the `FileIndex` and `PluginHost` tests); tests needing Accessibility, Full Disk Access, UI tests and benchmarks are local/manual with results in the PR body.
