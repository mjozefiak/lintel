# Contracts for post-meeting actions (step 1.1)

Source doc: .ai/specs/2026-12-09-post-meeting-actions.md (Phase 1, step 1.1; "API Contracts", "Open and closed sets", amendment 1)

## Goal

Add the `LintelKit` contracts that detection (Meetings), the cards (Notes) and the connectors (shell) will share, so the next steps can be built against them. Nothing uses them yet and nothing changes for users.

## Scope

- `Sources/LintelKit/ActionContract.swift`: the types, `ActionSource`, the port `ActionConnectors` and its default `NoConnectors`.
- `LintelPlugin.actionSources` (default `[]`); `PluginContext.actionSources`, `connectors`, `setMenuBarAttention` (defaults: none, `NoConnectors()`, does nothing).
- `WorkspaceRoute.Kind.showActions` and `WorkspaceRoute.showActions(_:)`.
- `KeychainClient.updateGenericPassword` (default: read, then delete and add), implemented by `SystemKeychainClient` (`SecItemUpdate`), `InMemoryKeychainClient` and `QAFileKeychainClient`.
- Tests: `ActionContractTests`, keychain update tests for the default and the three clients.
- `BACKWARD_COMPATIBILITY.md` section 1 and the `AGENTS.md` "Plugin contracts" row.

## Non-goals

- Any other step: migration, guard, prompt, service, connectors target, UI, strings, settings keys.
- Shell wiring of the new `PluginContext` values: no plugin has an `ActionSource` yet and `ConnectorHub` is step 2.3.
- New behaviour the spec's table does not list. The few members the listed ones cannot work without are named with their reasons in the PR body; other gaps are only reported there.

## Implementation Plan

### Phase 1: Contracts

1. The keychain requirement, its default and the three clients, with tests.
2. `ActionContract.swift`, the plugin, context and route additions, with tests.

### Phase 2: Docs

1. `BACKWARD_COMPATIBILITY.md` section 1 and `AGENTS.md`.

## Risks

- `LintelKit` is protected: every addition must leave existing plugins, call sites and test doubles compiling unchanged. The full build and suite prove it.
- The default keychain update is not atomic: an add that fails after the delete leaves no item. It throws, and the shell's clients override it.

## Progress

PR: #393

> Convention: `- [ ]` pending, `- [x]` done. Append ` — <commit sha>` when a step lands. Do not rename step titles.

### Phase 1: Contracts

- [x] 1.1 Add KeychainClient.updateGenericPassword with its default and the three clients — 26fa6485
- [x] 1.2 Add ActionContract.swift with the plugin, context and route additions — 21f43d05

### Phase 2: Docs

- [x] 2.1 Update BACKWARD_COMPATIBILITY.md section 1 and AGENTS.md — ca99705f
