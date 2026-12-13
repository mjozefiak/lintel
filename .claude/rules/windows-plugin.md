---
paths:
  - "Sources/WindowsPlugin/**"
  - "Tests/WindowsPluginTests/**"
---

# Windows plugin

Read first: `Sources/WindowsPlugin/`, `Tests/WindowsPluginTests/`, `docs/windows-plugin.md` (the detail), `.ai/specs/2026-11-09-window-management.md`, `docs/decisions/0009-window-management-spike.md`.

## Model and engine

Registered, off by default. Workspaces are emulated by parking windows in a screen corner; layouts are strategies (`LayoutStrategy`, `LayoutRegistry`: Auto-tile, Zones, Free; a new kind is one type and one registry line, and declares its own `options`, `commands` and settings rows); `WindowEngine` is a pure reducer plus an effect executor on lanes (`LaneScheduler`, `EffectExecutor`), `JournalOwner` is the single writer of `state.json`, and recovery (`WindowRecovery`) runs outside the plugin lifecycle. Real Accessibility behaviour is manual (`docs/qa.md`).

## Focus (window management v2, Phase 0)

a command that acts on the focused window (`moveToWorkspace.*`, `move.*`, `toggleFloating`, the other layout commands) first reads `WindowClient.focusedWindow()` in `WindowsRuntime` (250 ms limit) and submits `.focusObserved` plus the command to the engine as one batch; the reducer keeps a most-recently-used list and a `pendingFocus` (the engine's own latest focus request wins over an observation of a hidden window for 1 s), `switchTo` hands the focus to the shown workspace's most recently used window, and a move is refused with the "No focused window" HUD when no visible managed window has the focus; `focusMismatches` and `focusReadTimeouts` are counters in Copy diagnostics.

## Shortcuts and QA

Shortcuts that type characters on the active keyboard layout stay registered and are named in a banner at the top of the pane (`ShortcutWarning`, "Use ⌃⌥ for these" changes only the flagged commands). **`--qa` does not cover the shortcut layer:** the QA hotkey registrar is the in-memory one, so Carbon registration and key translation are only tested with `InMemoryHotkeyRegistrar` plus a layout table (`WindowsShortcutWarningTests`) and by hand on an installed app; the DEBUG `--qa-command-file` route runs command ids through `PluginCommand.run` (the closure a shortcut calls) and `qa windows state` reads the result.
