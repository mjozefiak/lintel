---
paths:
  - "Tests/**"
---

# Tests

Read first: `Tests/<Target>Tests/`.

## Rules for every test

Swift Testing (`import Testing`).

## Shared waiting helpers (`LintelTestSupport`, a test target adds it to its `dependencies`)

`TestClock` (manual time with atomic sleeper registration and cancellation; `advance(by:)`, `sleeperCount`, `waitForSleepers`, and the adapters `sleeper`, `date(origin:)`, `continuousNow(base:)` for ports that are not a `Clock`), `ImmediateClock` (sleeps end at once, with a spin guard), `NeverClock` (ends only by cancellation, on a continuation), `CountLatch`, `Latch`, `ChangeBell`, `waitForObserved` (`@Observable` state on the main actor) and `pollUntil` (last resort). Every wait takes a `guard` (default 60 s; `HangGuard`: a latch or a bell calls a wait hung only when the main actor and the pool have also come round 50 times, so a starved CI runner is not a hang) that only turns a hang into one `Issue` at the caller's line and a `false` result, answers cancellation with `false`, and never counts yields; a test must not assert on the guard. A test that sends a click to a window sends it inside `SharedMouse.hold` (one mouse for the process: a press while another test's button is down is lost). New tests use these instead of a private clock, gate or poll loop; existing copies migrate in later PRs. `LintelTestSupportTests` runs in CI under TSan once the step is added to `ci.yml`.

## Windows in tests (`LintelTestWindows`, a test target adds it to its `dependencies`)

A test never shows a window on a screen and never takes the keyboard from another app: it uses `OffScreenWindow` or `OffScreenPanel` (`show()`, `showAsKey()`, `takeKey()`; the window says it is key without the system), and gives app code its windows through the `makeWindow` parameters. `LintelTestSupportTests/TestWindowSourceTests` scans the test sources and lists the few tests that need the real keyboard. Test windows are also transparent, because AppKit moves one onto a screen to show its sheet; with `LINTEL_TEST_WINDOWS_LOG=1` the helper prints every sheet and popover it got and every window the system made key.

## Coverage and CI

CI runs `swift test` only (plus `--sanitize=thread` for the `FileIndex` and `PluginHost` tests); tests needing Accessibility, Full Disk Access, UI tests and benchmarks are local/manual with results in the PR body.
