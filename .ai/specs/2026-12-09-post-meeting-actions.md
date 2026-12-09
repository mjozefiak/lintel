# Post-meeting actions (v1)

Extends: `.ai/specs/2026-11-24-notes-explorer-main-window.md` (sidebar, preview tabs, Recently Deleted)
Extends: `.ai/specs/2026-11-25-minimal-hud.md` (the meeting pill after "End", OD-9)
Extends: `.ai/specs/2026-11-10-external-ai-providers.md` (a third consumer of `ProviderRunner`, ADR 0011)
Extends: `.ai/specs/2026-11-24-settings-ia-v2.md` (one more Settings page: Connected apps)

> Status: **design, waiting for owner decisions D1–D17** (asked 2026-12-09, see "Open questions for the owner"). Written 2026-12-09 from `origin/main` @ `15c160c7`. Docs only: no Swift code in this PR. Prose and identifiers in English; UI strings English + Polish, taken from the accepted prototype.
> **Owner rule (2026-11-19):** for post-meeting actions an agent makes no product or UX decision. The UI is built 1:1 from the accepted prototype; anything the prototype does not show is a question for the owner. Technical choices (modules, migrations, tests) are proposed here with a reason and can be vetoed.
> Prototype: `.ai/prototypes/lintel-actions/` (iteration 4, accepted by the owner on 2026-11-26 and again on 2026-12-09: "prototyp ok, puszczaj spec"). Decisions Q1–Q15 are in its `README.md`.
> Inputs: `.ai/specs/research/2026-11-26-actions-detection-spike.md` and `scripts/actions-eval/`; `.ai/specs/research/2026-11-23-proactive-meeting-actions-market.md`, `2026-11-23-user-added-integrations.md`, `2026-11-26-actions-competitors.md`, `2026-11-26-actions-mail-oauth.md`, `2026-12-09-actions-integration-breadth.md` (PR #380, branch `research/actions-integration-breadth`); the 2026-11-23 brainstorm decisions (as amended by the prototype README).

## 📝 TLDR

**Who:** office workers who leave a meeting with follow-ups to do: a recap email, a meeting to set up, a ticket to file.
**Today:** Lintel writes notes with a Tasks section. Every task has to be re-typed into mail, the calendar or a tracker, and some get lost.
**Proposed (future behaviour):** after the notes are written, the same AI that wrote them (this Mac or Claude) finds the meeting's actions and prepares each one as a ready card: the email already written, the event already set up, the ticket already filled in. Each card shows the sentence it came from and who said it, and the exact fields that will be sent. The user checks the card and approves it with one click; nothing is sent, booked or created before that click. Cards live in a new **Actions** tab of the meeting and in an **Actions** inbox in the sidebar; a small pill says when they are ready. Sending goes through a connected Google or Microsoft account, Calendar on this Mac, Jira (API token) and two curated MCP connectors (Linear, Asana), with "Open as Draft" always available for mail.
**Why:** the owner's product core is voice and notes; actions turn notes into done work, and no competitor documents a pre-approval card that shows the quote (`2026-11-26-actions-competitors.md`).

## ❓ Open questions for the owner (asked 2026-12-09, not answered yet)

Sent to L0 as `DECYZJA actions-spec` (`~/.lintel-agents/2026-12-09/DECYZJA-actions-spec.txt`, D1–D13; D14–D17 added after the first draft). **No answer below is a decision.** The spec is written so that each answer changes a bounded part, named in the last column. "REK" is the author's recommendation.

| # | Question | Options | REK | Changes |
|---|---|---|---|---|
| D1 | Where do recipients' and guests' email addresses come from? The prototype shows them; the model must not invent them and other speakers' words are blocked. | A macOS Contacts (asked at the first card that needs an address) · B contact search in the connected Google/Microsoft account (extra OAuth scope, longer Google review) · C only typed addresses plus the ones from the user's earlier approved actions · D attendees of the meeting's calendar invite (EventKit full access, opt-in like #274 Q3) | A + C | `AddressBook` port, entitlements (BC §4), Phase 1 step 1.6 |
| D2 | Breadth of integrations after v1 (research B0, options 1–4) | A nothing beyond the decided set · B curated remote-MCP catalogue as the breadth engine (each new app is a catalogue entry the owner approves) · C B plus "Send to my automation" (a webhook: a new egress target besides Claude) · D hosted unified API (needs a Lintel server, tokens outside the Keychain) | B | "Later" list, `MCPCatalog` governance |
| D3 | CRM and Slack (HubSpot 8/8, Salesforce 7/8, Slack 6/8 competitors; not in Q13; new card types not prototyped) | A no · B after v1, through curated MCP, after a prototype iteration for their cards · C in v1 | B | "Later" list |
| D4 | Is there a switch to turn action detection off? And with notes switched off? | A no switch · B "Find actions after each meeting" in Settings → Meetings, on by default · C the same, off by default; plus: no notes, no actions (yes / no) | B; yes | `plugins.meetings.actionsEnabled`, `ActionsAuthorization` |
| D5 | Screens the prototype does not show: Google/Microsoft sign-in waiting state, "Connect Jira" sheet (site, email, API token), Linear/Asana sign-in, Disconnect/Remove confirmation, where "Missing an app? Tell us which one." goes | A prototype iteration 5 before Phase 2 · B gallery scenes per phase, owner-approved before code · C agent designs from system patterns | A; the link opens the existing problem report with a preset subject | Step 2.1 gate |
| D6 | Undo (Q7 = A): deleting an event with guests after Google/Microsoft sent the invitations means guests get an invitation and then a cancellation; Jira often forbids deleting issues; Linear/Asana MCP may have no delete tool | A keep Q7 literally; a refused delete shows "Couldn't undo · Open in Jira" · B events with guests and tracker items wait 6 s before they are created (like mail's 10 s), so Undo never deletes; the toast looks the same · C B only for events with guests | B | `HoldPolicy`, "Execution, hold and undo" |
| D7 | Detection quality gate before release | A Claude: spike values on the spike corpus and an independent holdout; local: no worse than the spike baseline · B the same strict values for local (blocks local actions today) · C no gate | A | Step 0.6, `docs/perf.md` |
| D8 | Macs under 32 GB use the local Qwen3-4B (spike: 40–47 % of found actions with a wrong field). The decision "local makes full cards" does not tell 30B from 4B | A the same full cards with the 4B · B no actions with the 4B unless Claude is chosen | A (confirm) | `ActionsService` model choice |
| D9 | How long do done and dismissed actions stay in the inbox (the meeting's Actions tab keeps them)? | A until the inbox is left · B 7 days · C forever | B | `ActionInboxQuery` |
| D10 | The menu bar dot (Q15 = B) and the existing update dot | A one shared dot, no new menu item · B one dot plus a menu item "Actions to review (5)" | A | `StatusItemController` |
| D11 | Provider notice text (ADR 0011 amendment): add "to write notes and find actions" (text under "Consent") | A accept · B other wording | A | `providerChoice.dataLeavesComputer` |
| D12 | Jira Cloud only (email + API token), or also Data Center/Server (personal access token)? | A Cloud only · B Cloud + Data Center | A | `JiraConnector` |
| D13 | The sidebar's Actions row | A always shown while Meetings is on (count only while something waits) · B only while something waits | A | `NotesSidebarBlock` |
| D14 | A run interrupted mid-call (quit, crash, sleep) may or may not have reached Gmail/Jira; trying again could send twice. The prototype has "Didn't go through" with Try Again only | A a new line "Lintel couldn't confirm it went through. Check <app> before trying again." with Open <app> and Try Again · B treat it as "Didn't go through" (risk: a duplicate) | A | `ActionState.unknownOutcome`, copy |
| D15 | What the Actions tab shows for a meeting without detection (recorded before this feature, notes off, notes failed, a dictation) | A no Actions tab for such a meeting · B the tab with the notes' own failure sentence and Try Again · C the tab with "No actions in this meeting" | A | `PreviewTab` visibility rule |
| D16 | Ticket cards for a tracker the user never connected | A only for connected trackers (and ones disconnected later, which give "Jira isn't connected") · B always, with "Connect Jira…" on the card | A | detection prompt's target list |
| D17 | Both Google and Microsoft connected: which account sends? The prototype shows one | A one mail account at a time (connecting the second asks to replace the first) · B the card's "Sends from" line becomes a menu · C the account connected last | A | `ConnectorRegistry.mailTarget` |

## ✅ Decisions this spec builds on (owner, not asked again)

From the prototype README (Q1–Q15, 2026-11-26) and the 2026-11-23 brainstorm as amended by it:

- **Actions before chat**; chat is its own later brief. Scope is a proactive agent, not per-task buttons.
- **Approval is always a click, for every action** (Q11: no "always allow" / "ask less" in v1). **No bulk approval** (Q9).
- **Detection runs by itself after the notes** (Q14) and is done **by the provider that writes the notes** (local or Claude). The local model produces **the same full cards as Claude**, every field filled, with the field and quote guard (owner decision after the spike, PR #347).
- **Other-speaker guard:** the card shows who said the source sentence; no recipients, links or attachments are taken from another speaker's words. **Unsure speaker:** the card asks "Who will do it?".
- **Mail (Q1):** sends from Lintel through a connected Google or Microsoft account; an MCP mail connector from the curated list is an extra path; **Open as Draft** is always the fallback. **Calendar (Q2 = A + D):** events with guests through the Google/Microsoft account (later also a calendar connector); EventKit only for events without guests; with no account the event goes to Calendar on this Mac and the invitation opens as an email draft with an `.ics` file.
- **Delivery order:** draft → Microsoft → Google (the owner started Google verification in parallel) → MCP; Jira (API token in the Keychain) per the brief after MCP.
- **Q3 = C:** Actions tab in the meeting plus the Actions inbox in the sidebar. **Q4:** a meeting always opens on Notes; a task with an action shows a hover card with **Show in Actions**.
- **Q5 = A:** one open card at a time, fields editable at once. **Q6:** quote + speaker on the card plus Show in Transcript; **nothing about the source is added to the created email, event or ticket.** **Q7 = A:** mail held 10 s with Undo; event and ticket undone by deleting (see D6). **Q8 = A:** two filled buttons on the note screen are fine.
- **Q10:** after the audio is saved the pill shows only the closing ring; when notes and actions are both ready it becomes "Ready · 5 actions · Open ✕"; no macOS notification. **Q15 = B:** after 8 s the pill goes and a dot stays on the menu bar ring until the actions are opened.
- **Q12 = A.** **Q13:** curated MCP v1 = Linear + Asana (+ the mail connectors). MCP: the model picks the tool and arguments, the card shows them editable, Lintel's code executes after the click; **the provider CLI loads no MCP** (ADR 0011 isolation stays). No local stdio MCP servers; no tools from servers outside the curated list.
- **Consent:** choosing Claude for notes also covers action detection; ADR 0011 gets an amendment and the provider notice adds actions (wording: D11).
- **Not doing (prototype):** automatic sending to other people; taking addresses or links from another speaker; local stdio MCP servers; tools from servers outside the curated list.

## 📝 Problem Statement

Tasks agreed in a meeting are re-typed into mail, the calendar and Jira, and some are lost. Competitors either push action items automatically by rules with no per-item review (Circleback to Linear, Fireflies to Jira and Asana) or only save drafts (Fireflies' Email Assistant). Wrong owners are the main complaint in this market (market scan 2026-11-23). Lintel's notes already contain the tasks, and both note writers already exist (the built-in model and Claude through the CLI).

**Evidence that detection is good enough to try:** the spike measured Claude Sonnet at recall 1.00, precision 1.00, 0 trap proposals and 0.97–1.00 "every field right" on 16 synthetic meetings with 39 actions and 37 traps; the local Qwen3-30B at recall 0.82–0.95, precision 0.93–0.94, 1–2 traps per run and 0.73–0.78 "every field right" after the guard. The corpus is synthetic and in-sample (limits in the spike, section 6), so a holdout gate stays in the plan (D7).

**Riskiest belief (prototype):** that detection finds the right action with the right owner often enough for "approve" to beat "write it yourself". The local signal (approved ÷ (approved + dismissed + left waiting), and how much a field was edited) is stored locally and read by an owner-run script, never sent (no telemetry).

**First outward network writes.** Until now Lintel's only outward traffic was model downloads, the update feed and the provider CLI's own traffic (`RESEARCH-actions-code-map.md` §6, checked: `ModelDownloader`, `LoopbackTransport`, `ProviderProcess`, Sparkle; no other `URLSession` in `Sources/`). This feature sends user content to Google, Microsoft, Atlassian, Linear and Asana, after a click, and keeps OAuth tokens. That is why every phase with a connector is `risk-high`.

## 📝 Scope: Now / Later / Not doing

Taken from the prototype's shape section; the phase that delivers each item is in brackets.

**Now (v1):** mail, a calendar event (just for you or with guests), a Jira ticket and curated connectors (Linear, Asana) as cards [P1–P5]; edit in place [P1]; approve, dismiss, restore and undo [P1]; evidence with the speaker and Show in Transcript [P1]; the other-speaker and unsure-speaker cards [P1]; error and not-connected states that keep the draft [P1, filled per connector]; the Connected apps page [P1, rows added per connector]; the Actions tab, the Actions inbox, the task hover card, the pill and the menu bar dot [P1].

**Later:** more connectors (D2, D3), bulk approval (if the owner wants it), learning from edits, actions from dictations, chat over notes (own brief), "always allow" (removed by Q11), multiple accounts per app, calendar conflict checks through the accounts.

**Not doing:** automatic sending to other people; addresses or links from another speaker; local stdio MCP servers; tools from servers outside the curated list; a Lintel server, a token broker or a unified-API vendor (unless D2 = D); macOS notifications for actions.

## 📝 Proposed Solution

1. **Detection (Meetings).** When a meeting's notes job stores notes (`ok` or `partial`), `ActionsService` queues an action job for that meeting. It runs on the same writer that produced the notes: the built-in model through `LLMLease` at `background` priority, or Claude through `ProviderRunner` on the `background` lane with a new feature id. One separate request after the notes (not part of the notes prompt), so the notes prompt, its versions and quality gate G stay untouched. The answer is JSON; `ActionGuard` checks every proposal against the transcript and the rules of the spike (verbatim quote in one utterance, speaker from that line, persons named in the transcript, numbers said, **dates computed by code from the spoken phrase**, no address or link from another speaker); a failing field is emptied, a failing quote drops the proposal. The result is stored encrypted in `meetings.sqlite`.
2. **Cards (Notes section).** The Notes section reads actions through a new additive contract `ActionSource` (Meetings contributes one; Notes never imports Meetings). It draws the Actions tab, the inbox and the hover card from the prototype, with one open card at a time and fields edited in place. Every operation (edit, approve, dismiss, restore, undo, choose who) is a call on the source.
3. **Execution (shell).** Connections, tokens and network code live in a new library target `LintelConnectors` that only `LintelApp` depends on. Plugins reach it through a new port `PluginContext.connectors` (`ActionConnectors`): they hand over a typed draft and get a receipt or a closed failure. **No plugin ever sees a token.** Each app is one `Connector` type plus one registry line (`ConnectorRegistry`, like the Windows plugin's `LayoutRegistry`); each curated MCP server is one catalogue entry plus a Lintel-written tool binding.
4. **Settings → Connected apps** is a shell page over `ConnectorRegistry`, rows grouped as in the prototype ("Email and calendar", "Work tools").
5. **Pill and dot.** The meeting pill keeps the closing ring until the notes and the actions are both done, then shows "Ready · N actions · Open ✕" for 8 s; the menu bar ring keeps a dot until the actions are opened (Q10, Q15).

**Alternatives considered (technical, the author's choice; the owner may veto):**

- *A separate `ActionsPlugin` target that owns detection, storage and connectors.* Rejected for v1: detection needs the transcript, the speaker table and the notes writer of a specific meeting, which only Meetings has; an `ActionsPlugin` would need a large read contract into Meetings or would read `plugins.meetings.*` keys (coupling the repo forbids). Storage inside `meetings.sqlite` also gets trash, retention, Erase Data and the encryption key for free. Actions from dictations (Later) will be a second `ActionSource` in `DictationPlugin`, not a reason to split now.
- *Connectors inside `MeetingsPlugin`.* Rejected: connections are app-wide (one Google account for every source, a Settings page of the shell, later dictations), and keeping tokens out of plugin code is a smaller attack surface. Precedent: the shell already owns shared state that plugins only use through ports (`SharedModelInventory`, Keychain, pasteboard).
- *Detection in the same request as the notes.* Rejected: it changes the notes prompt (new gate G run, new prompt versions for both writers) and couples a notes failure to action failure. Cost: with Claude the transcript is sent twice (named in the consent amendment).
- *MSAL, the Google Sign-In SDK or the MCP Swift SDK as dependencies.* Rejected: each is a large package with its own keychain or networking policy; Lintel needs one OAuth 2.0 code flow with PKCE and a loopback redirect (RFC 8252) for all three, and an MCP client limited to `tools/list` and `tools/call` over Streamable HTTP. Own code, no new dependency, fully covered by tests with a fake transport.
- *Free tool choice from any MCP server tool list.* Rejected by owner decision 6 (curated list); in addition the server's own tool descriptions never go into the prompt (they are untrusted, MCP guidance), only Lintel's binding text.

**Market check.** Kept from the competitors: draft-never-sent-without-a-click copy (Fireflies: "Nothing is sent automatically"), a result shown as a link with one-way sync (Fireflies' Jira note), owner matched to an account by name with an "Unassigned" fallback, a per-connection default (project, issue type). Skipped: rule-based automatic routing (both), bulk "push past meetings" (Fireflies), Zapier as the long tail (D2), a vendor cloud holding tokens (all eight in B0).

## 📝 Architecture

```mermaid
flowchart LR
    classDef new fill:#e7f3ef,stroke:#2f7d6b;
    classDef changed fill:#fff4dc,stroke:#b07b10;
    meet["MeetingsPlugin: NotesService (changed) → ActionsService, ActionGuard, MeetingActionSource (new)"]:::changed
    kit["LintelKit: ActionSource, ActionItem…, ActionConnectors port, PreviewTab route kinds (new, additive)"]:::new
    notes["NotesPlugin: Actions tab, inbox, hover card, ActionCardView (new)"]:::changed
    shell["LintelApp: ConnectorHub, Connected apps page, menu bar dot (new/changed)"]:::changed
    conn["LintelConnectors (new library): Connector types, ConnectorRegistry, OAuth+PKCE, MCP client, ConnectorTransport, token store"]:::new
    prov["LintelProviders: ProviderFeatureID.meetingsActions (changed)"]:::changed
    speech["LintelSpeech: LLMLease (unchanged)"]
    meet --> kit
    notes --> kit
    shell --> kit
    shell --> conn
    conn --> kit
    meet --> prov
    meet --> speech
    meet -. "PluginContext.connectors (port)" .-> shell
    notes -. "PluginContext.actionSources" .-> meet
```

Takeaway: the only new target with network code is `LintelConnectors`, and only the composition root depends on it. Meetings produces drafts and stores them; Notes draws them; the shell executes them. The dependency rules of `AGENTS.md` hold: plugins import no plugin and no `LintelApp`; `LintelConnectors` imports only `LintelKit` and system frameworks.

### Components

| Component | Target | New/changed | Responsibility |
|---|---|---|---|
| `ActionsService` | `MeetingsPlugin/Actions/` | new | `@MainActor`; one job at a time; queued by `NotesService` after notes are stored; picks the writer per job like `NotesService.run` (`NotesService.swift:435-440`), the provider's authorization re-read before every process; stores the result; `actions_status` none → running → ok / empty / failed; cancelled and put back by `shutDown()`. |
| `ActionsPrompt` | `MeetingsPlugin/Actions/` | new | Versioned (`actions1`), ported from `scripts/actions-eval/prompt.py` v2 plus per-field source phrases (spike §5, last point); snapshot-tested; the user text carries the meeting date and weekday, the user's speaker label, the language, a 21-day calendar computed by code, the notes' Tasks lines (for linking), the list of **targets the user can act on** (from `connectors.targets`) and the transcript. |
| `ActionGuard` | `MeetingsPlugin/Actions/` | new | Pure. Port of `scripts/actions-eval/guard.py` and `dates.py` (`ActionDateResolver`), in the spirit of `NotesFactGuard`. Rules in "Detection guard". |
| `ActionMerger` | `MeetingsPlugin/Actions/` | new | Pure. One action per task: merges duplicates of the same kind and owner and keeps the latest deadline, assignee or withdrawal (the spike's main local weakness, §4.4–4.5). |
| `MeetingActionSource` | `MeetingsPlugin/Actions/` | new | The plugin's `ActionSource`: list per meeting, inbox list, edits, approve/dismiss/restore/undo, hold timers on an injected clock, calls `PluginContext.connectors`. |
| `ActionCardView`, `ActionsTabView`, `ActionsInboxView`, `TaskActionPopover` | `NotesPlugin/UI/Actions/` | new | The prototype's card, tab, inbox and hover card; colours only through `LintelBrand` (`NotesUIScanTests`). |
| `PreviewTab.actions` | `NotesPlugin/UI/Explorer/PreviewNotice.swift` | changed | Fourth tab: Notes · **Actions** · My notes · Transcript (prototype order), with the waiting count. Visibility per D15. |
| `ExplorerModel` destination `.actionsInbox` | `NotesPlugin/UI/Explorer/` | changed | The sidebar's Actions row opens the inbox (list grouped by meeting + the card on the right). |
| `ConnectorHub` | `LintelApp/Connectors/` | new | Owns `ConnectorRegistry` instances and connections; implements `ActionConnectors`; feeds the Connected apps page. |
| `ConnectedAppsPane` | `LintelApp/Settings/ConnectedApps/` | new | Settings page from the prototype (`screen=apps`). |
| `MenuBarAttention` | `LintelApp/StatusItemController.swift` | changed | ORs the actions dot with the existing update dot (`UpdateBadgeView`); D10. |
| `LintelConnectors` | new library target | new | `Connector` protocol, `ConnectorRegistry`, `ConnectorTransport`, `OAuthPKCEClient` + `LoopbackRedirectListener`, `MCPClient`, `MCPCatalog`, `ConnectorTokenStore`, the connectors themselves. No plugin, no `LintelApp`, no `LintelSpeech` import. |

### Connector model (scales to many apps)

The owner said on 2026-12-09 that breadth of integrations is a market must-have. Whatever D2 decides, v1 builds the model that makes an app cheap to add:

```swift
// LintelConnectors (planned). Each app = one type + one line in ConnectorRegistry.all.
public protocol Connector: Sendable {
    static var descriptor: ConnectorDescriptor { get }
    init(environment: ConnectorEnvironment)                       // transport, token store, clock, logger
    func status() async -> ConnectionStatus                        // notConnected, connected(account), expired, needsUpdate
    func connect(_ ui: ConnectInteraction) async throws(ConnectorError) -> ConnectionStatus
    func disconnect() async                                        // revoke when the app supports it, then delete secrets
    func targets() async -> [ConnectorTarget]                      // what detection may propose (kind + this connector)
    func fieldSpecs(for kind: ActionKind) -> [ActionFieldSpec]     // the card's fields, order, required ones
    func choices(for field: ActionFieldID, query: String) async throws(ConnectorError) -> [ActionChoice]
    func execute(_ draft: ActionDraft) async throws(ConnectorError) -> ConnectorReceipt
    func undo(_ receipt: ConnectorReceipt) async throws(ConnectorError)   // .unsupported when the app has no delete
}

public struct ConnectorDescriptor: Sendable {
    let id: ConnectorID              // "microsoft", "google", "calendar.mac", "mail.draft", "jira", "mcp.linear", "mcp.asana"
    let group: ConnectorGroup        // .mailAndCalendar, .workTools (the prototype's two groups)
    let kinds: Set<ActionKind>       // mail, event, task
    let auth: ConnectorAuth          // .none, .systemPermission(.calendarWriteOnly), .oauthPKCE(OAuthProfile),
                                     // .apiToken(TokenForm), .mcp(MCPServerEntry)
    let hosts: HostAllowlist         // every host this connector may call; checked per request
    let undo: UndoCapability         // .hold(seconds), .delete, .none (D6)
    let copy: ConnectorCopy          // row title, help line, "via" line, result line, error lines (string keys)
}

public enum ConnectorError: Error, Sendable, Equatable {   // closed; logged as a code, never with text
    case offline, notConnected, signInExpired, forbidden, notFound, rateLimited, timeout
    case needsField(ActionFieldID)          // e.g. Jira requires a component (the prototype's "Errors" state)
    case rejected(httpStatus: Int)          // a 4xx not mapped above
    case serverError(httpStatus: Int)       // 5xx
    case schemaChanged                      // MCP tool list no longer matches the binding
    case unknownOutcome                     // the call may have reached the app (D14)
    case unsupported                        // e.g. undo without a delete
}
```

- **MCP apps** are one generic `MCPConnector` built from a `MCPServerEntry` in `MCPCatalog.entries` (server URL, auth server allowlist, client registration mode, the bound tool name, a JSON-Schema fingerprint of its input, and a `ToolBinding` that maps card fields to tool arguments and back). A new curated MCP app = one catalogue line + one binding + the owner's approval of the list (decision 6). The server's own tool descriptions never reach the model.
- **Card fields are the connector's**, not the model's: the model fills the fields of the target it picked; code maps them to the API body or the tool's arguments; a property the binding does not name is never sent. The card shows exactly what will be sent (prototype: "Linear gets exactly these fields").
- **Failure states are shared:** every `ConnectorError` maps to one of the prototype's card states (table under "UI/UX").
- **One account per connector in v1.** Multiple accounts are "Later".
- **Options that would change owner decisions** (a webhook action, a broader MCP list, CRM/Slack, a unified API) are D2 and D3. The model above supports each of them as another `Connector` type without changing the contract; none is built without a decision.

### Detection

- **Trigger.** `NotesService.conclude` (`NotesService.swift:601`) gets a new dependency hook `notesStored(meetingID, origin)` called after `store.finishNotes` returned `.stored` with `ok` or `partial` (not `.storedStale`, which re-runs the notes first; not `.discarded`). `ActionsService.enqueue` then checks: actions not yet detected for this meeting (`actions_status = 'none'`), the meeting live (not trashed), the switch (D4), and that `MeetingNoteSource`'s owner is active. "Regenerate notes" does not re-run detection (cards may already be approved). A restart forgets queued jobs; `ActionsRecovery` turns `running` into `none` at `library.open()` so the next notes store or a launch pass (meetings `ready` with notes and `actions_status = 'none'` from the last 24 h) queues it again.
- **Writer.** The writer of that meeting's notes: `notes_provider` NULL → the built-in model (`LLMLease`, key as in `NotesPipeline`, `background`); `claude-code` → `ProviderRunner.run` with `feature: .meetingsActions`, lane `background`, the model of the notes (`notes_provider_model`'s alias). "Write on This Mac" for one meeting means local detection for that meeting. A missing local model leaves `actions_status = 'none'` and the pill ends as today ("Saved · Open").
- **Authorization** (`ActionsAuthorization`, read before every process like `ProviderNotesGenerator.swift:63-68`): denied when the notes provider is no longer the one the job was made for, when the switch is off (D4), or when the meeting was trashed.
- **Local context.** The notes track uses 8192 tokens (`LlamaRuntime(contextLength: 8192)`); a 30-minute meeting was about 15k tokens in the spike. Step 0.5 measures two variants on the spike corpus padded to meeting length: (a) windows of the utterance list that fit 8192 with the full Tasks list in every window, merged by `ActionMerger`; (b) one request at 16384 when the Mac's memory allows (a different lease key, so the notes model reloads once). The variant with the better "every field right" at an equal trap count wins; the choice and the numbers go into `docs/perf.md`.
- **Output.** Per action: `type` (`mail`, `event`, `task`), `target` (one of the listed targets), `quote`, `speaker`, `title`, the target's fields, a source phrase per field (`date_phrase`, `time_phrase`, the words naming each person), `condition`, `task` (the 1-based index of the notes' task it belongs to, or none).

### Detection guard (`ActionGuard`, pure)

Design requirements carried from the spike (§7, points 1–6) and the brainstorm:

1. **Quote:** a verbatim part of one utterance (case, diacritics and punctuation folded like `NotesFactGuard`), else the proposal is dropped. The speaker shown is that line's speaker, never the model's claim.
2. **Speaker role:** `self` (the line's speaker `is_self`), `other` (a resolved speaker who is not the user) or `unsure` (no speaker id, or a generic label such as "Speaker 2"/"Mówca 2" on a channel with more than one voice). `unsure` gives the "Who will do it?" card with the user, the named speakers of that channel (at most two) and "No one, dismiss".
3. **Other speaker:** when the role is `other`, every email address and link that appears only in another speaker's words is removed from the fields (the prototype's a4: **To** stays empty, the hint "She said an address. Type it here if it's right." is shown; no attachment is ever added). Addresses come from D1's source and from the user's own lines only.
4. **Persons:** named in the transcript (any grammatical case, the spike's matcher) or resolved from the address source (D1); the assignee of a ticket is the line's speaker when the promise is theirs, else the person named.
5. **Numbers:** a number in the title or text must be said (digits or words, `NotesNumberForms`).
6. **Dates and times:** computed by `ActionDateResolver` from the field's phrase; an ambiguous phrase (two readings) leaves the field empty for the user to choose; the model's own date is never used. A time must come from its `time_phrase` in the transcript (no two-line window: spike §5).
7. **Later changes:** `ActionMerger` keeps one action per (kind, owner, normalised title) with the latest phrase; a withdrawn promise ("…jednak wyśle dział obsługi, nie ja") removes the action when its quote is later than the promise.
8. **Text hygiene:** bidi and control characters stripped (`MarkdownText.strippingBidiAndControls`); no Markdown rendered on the card; no link is active; length caps per field.
9. **Nothing about the source is added** to the email, event or ticket (Q6).

### Execution, hold and undo

- **Approve** validates required fields (empty **To** → "Add who gets this email."; unsure speaker not chosen → "Choose who will do it."; Jira component missing → the field turns red), then:
  - **Mail through an account or an MCP mail connector:** state `holding` for 10 s with "Sending in N s · Undo" (Q7), then `running` → `done` or a failure. The hold timer runs in `MeetingActionSource` on an injected clock. Quitting Lintel during the hold cancels the send; the card is `ready` again on the next launch (nothing leaves).
  - **Event and ticket:** created at once and undone by deleting within 6 s (Q7 = A), **or held 6 s before they are created if D6 = B/C**. When the connector's `undo` is `.none` or a delete is refused, behaviour follows D6.
  - **Open as Draft** (mail, any state except expired): hands the fields to the system mail app (see "Network and secrets", draft row) and marks the action `done` with the result "Opened as a draft". No hold.
  - **No account, event with guests** ("Add and Draft Invitation"): the event goes to Calendar on this Mac and an email draft with an `.ics` file (METHOD:PUBLISH, so replies do not update the event; the prototype's sentence says so) opens in the mail app.
- **Running** is persisted before the network call (`state = running`, `started_at`). A run found `running` at launch never retries by itself: it becomes `unknownOutcome` (D14).
- **Dismiss** greys the row and offers **Restore**; a toast "Action dismissed · Undo" stays 6 s. **Restore** returns the card to `ready` or `needsYou`.
- **After each approval the next card that needs the user opens** (prototype `nextOpen`).
- **Result** after `done`: the prototype's line ("Sent at 11:52 · Open in Gmail", "Created SALES-142 · Open in Jira", "Added to Work · 2 invitations sent · Open in Calendar"). Edits in Lintel never change what was sent (one-way, "Changes in Lintel don't change what was sent.").
- **The receipt** (remote id, a link, the time) is stored; no content of the sent item is stored a second time.

## 📝 Network and secrets

This is the first feature that writes user content to external services. Every connection the app opens for it:

| Connector | Where (hosts, checked per request) | What is sent | When | Credential |
|---|---|---|---|---|
| Mail draft | none (system mail app) | the card's To, Cc, Subject, Message, and for an invitation an `.ics` file in a temporary `0700` folder deleted after 1 h | "Open as Draft", "Add and Draft Invitation" | none |
| Calendar on this Mac | none (EventKit, local) | title, date and time, description | Approve on an event without guests, or on an event with guests when no Google/Microsoft account is connected (Q2) | system permission: write-only calendar access |
| Microsoft 365 | `login.microsoftonline.com` (token endpoint, authority `common`), `graph.microsoft.com` | `POST /me/sendMail` (the email), `POST /me/events` (the event; Graph sends invitations to attendees at once and this cannot be configured), `DELETE /me/events/{id}` (undo), `GET /me` (the address shown in "Sends from"), calendar list for the Calendar field | after the click (and the hold), connect, refresh | OAuth 2.0 code flow + PKCE, public client, redirect `http://localhost:<port>`; delegated `Mail.Send`, `Calendars.ReadWrite`, `User.Read`, `offline_access` (no admin consent for these, research B1) |
| Google | `oauth2.googleapis.com` (token, revoke), `gmail.googleapis.com`, `www.googleapis.com` (Calendar v3), `openidconnect.googleapis.com` | `users.messages.send` (the email), `events.insert` with `sendUpdates=all` (the event), `events.delete` (undo), the user's address | after the click (and the hold), connect, refresh, disconnect (revoke) | OAuth 2.0 code flow + PKCE, desktop client, loopback `http://127.0.0.1:<port>`; `gmail.send` (sensitive), `calendar.events.owned` (to confirm in the Cloud Console scope picker), `openid email`; the Calendar field's list of calendars may need a read scope: checked in step 3.1, else the event goes to the primary calendar |
| Jira (Cloud, D12) | `<site>.atlassian.net` only (the site the user typed, `https`, host validated) | `POST /rest/api/3/issue` (project, type, summary, assignee account id, due date, component, description as ADF), create metadata and assignable-user search for the pickers, `DELETE /rest/api/3/issue/{key}` (undo, often not permitted: D6) | after the click, the pickers, connect (one `GET /rest/api/3/myself` check) | email + API token (Basic), typed by the user in the connect sheet (D5) |
| Linear (MCP) | the catalogue's server URL and the authorization server it advertises; any other discovered host is refused | `tools/list` (to check the binding's fingerprint), `tools/call` of the bound create tool with the card's fields only | connect, after the click | OAuth 2.1 per MCP authorization (pre-registration if the vendor offers it, else Client ID Metadata Document, else dynamic registration with `application_type: "native"`), PKCE, loopback redirect |
| Asana (MCP) | as Linear | as Linear | as Linear | as Linear; Asana requires a pre-registered app with an exact redirect URL (B0): a fixed loopback port is registered by the owner, checked in step 4.4 |
| Contacts (D1 = A) | none (Contacts framework, local) | — (reads names and addresses) | when a card needs an address | system permission: Contacts |

**Transport (`ConnectorTransport`).** An ephemeral `URLSession` per connector: no cookies, no URL cache, no credential storage; redirects refused (a 3xx is a failure); the system proxy is respected (company networks); every request's host must be in the connector's `HostAllowlist` (an MCP server's discovered authorization URLs too); request and response size limits (2 MB out, 1 MB in); a 15 s timeout per call. TLS uses the system defaults (no pinning: providers rotate certificates). The only file that creates a `URLSession` for connectors; a source scan test keeps it so, like `ProviderProcess` for processes.

**OAuth (`OAuthPKCEClient`).** Authorization code flow with PKCE (S256), `state` checked, the system browser opened with `NSWorkspace` (not an embedded web view), a `LoopbackRedirectListener` (Network framework) bound to `127.0.0.1` on an ephemeral port (a fixed port only where the app requires an exact redirect), accepting exactly one `GET /callback` within 5 minutes and answering with a static local page without external resources. The client IDs are public (desktop apps are public clients; no client secret ships) and are registered by the owner (see "Owner prerequisites").

**Tokens (`ConnectorTokenStore`).** Keychain generic passwords through the `KeychainClient` port, service `com.lintelapp.connectors`, account `<connector id>` (one account per connector in v1). The value is a versioned JSON (`{"v":1,"refresh":…,"access":…,"expiresAt":…,"scopes":[…],"account":"<address>"}`); for Jira the API token and email; for MCP the token set and the registration (client id). Access tokens are kept in memory and refreshed on expiry or a 401; a rotated refresh token is written at once. `KeychainClient` gets an additive `updateGenericPassword` (default: delete then add; the system client uses `SecItemUpdate`). Keychain errors other than `errSecItemNotFound` leave the connection in `expired`/`notConnected` and delete nothing (the same rule as `EncryptedDatabaseOpener`).

**Revoking consent.**
- *Disconnect* (Connected apps): Google tokens are revoked at `oauth2.googleapis.com/revoke`, an MCP server's tokens through its revocation endpoint when it advertises one; Microsoft public clients have no revoke call, so Lintel deletes its tokens and the help text says where the user can remove the app's access (account settings); Jira: the token is deleted locally and the user can revoke it in their Atlassian account. Then the Keychain item is deleted. Cards that needed the connector show "<App> isn't connected" and keep the draft.
- *Choosing "This Mac" for notes* ends future Claude detection; jobs already queued are refused by the authorization.
- *The detection switch* (D4) stops future detection; existing cards stay.
- *Erase Data* of Meetings deletes every action with the meetings; *Delete everything* in Privacy & data (settings-ia-v2) also disconnects every connector.

**Logs.** Closed codes only (`ConnectorLogCode`, `ActionsLogCode`): connector id, kind, state transitions, HTTP status class, durations, counts. Never: field values, addresses, names, titles, quotes, transcript or notes text, URLs with a query or path that names a project or person, server error bodies (they may echo content), tokens, the Jira site name. `NotesLogging`'s rule for hashed keys is reused for action keys.

**Offline.** No queue and no automatic retry: a call that finds no connection fails fast with `offline` and the card shows the prototype's "No internet connection · The email is kept here. Send it when you're back online." with **Try Again**. Connect and refresh fail the same way; a connection is never marked expired because the network was down. Detection with the built-in model works offline; with Claude it fails like a notes job and leaves `actions_status = 'failed'` (the pill ends as "Ready" with the count of what exists).

## 📝 Consent and the ADR 0011 amendment (draft, lands with Phase 0)

ADR 0011 (amendment of 2026-11-20) says the choice of the provider is the consent and that "whether a future feature inherits the choice is decided by the spec of that feature". This spec records the owner's brainstorm decision 10: **the Claude choice for notes also covers action detection.** Draft of the amendment "Post-meeting actions (2026-12-09)":

1. `ProviderFeatureID.meetingsActions` (`"meetings.actions"`) is a new consumer of `ProviderRunner`. It sends what the notes request sends (the transcript with speaker names, the approved dictionary terms of ADR 0013) plus the notes' Tasks lines, the meeting date and the list of the user's connected targets by type (for example "jira", "mcp.linear"; never an account address, site name or token), on the `background` lane, with an authorization closure that re-reads the notes provider and the detection switch before every process.
2. The provider notice gets the purpose (D11): EN "…leave this Mac and go to **%@** to write notes and find actions. Choosing this provider is your consent." PL "…opuszczają tego Maca i trafiają do **%@**, żeby napisać notatki i znaleźć akcje. Wybór tego dostawcy oznacza Twoją zgodę." `IsolationConsentUIScanTests` keeps tying the marker to the provider-choice UI.
3. **What this weakens (accepted risk, named, no mitigation proposed):** a user who chose Claude before the update starts sending the transcript a second time per meeting, for detection, with no new question (the same pattern as ADR 0013's vocabulary terms). The CLI still loads no MCP and no tools (isolation flags unchanged); detection asks Claude for JSON only.
4. **Execution is not a provider matter.** Sending to Google, Microsoft, Atlassian, Linear or Asana happens only after the user's click on a card and only to an app the user connected. Connecting an app is its own act (the OAuth consent screen or the token sheet).

## 📝 Data Model

All new data lives in the existing encrypted `Plugins/meetings/meetings.sqlite` (SQLCipher, key `com.lintelapp.meetings`); nothing new is unencrypted. One additive migration, registered after every released one:

**`v5-actions`**

```sql
ALTER TABLE meeting ADD COLUMN actions_status TEXT NOT NULL DEFAULT 'none';  -- none | running | ok | empty | failed
ALTER TABLE meeting ADD COLUMN actions_writer TEXT;          -- 'thisMac:<model id>' | 'cli:claude-code/<model>'
ALTER TABLE meeting ADD COLUMN actions_prompt_version TEXT;  -- 'actions1'
ALTER TABLE meeting ADD COLUMN actions_seen_at REAL;         -- the actions were opened (clears the menu bar dot, Q15)
CREATE TABLE meeting_action (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    uuid TEXT NOT NULL UNIQUE,                 -- ActionKey id: "meetings:<uuid>"
    meeting_id INTEGER NOT NULL REFERENCES meeting(id) ON DELETE CASCADE,
    ordinal INTEGER NOT NULL,                  -- order on the card list
    kind TEXT NOT NULL,                        -- mail | event | task (open set)
    connector TEXT NOT NULL,                   -- ConnectorID raw value
    state TEXT NOT NULL,                       -- ready | needsYou | holding | running | done | dismissed | failed | unknownOutcome
    failure TEXT,                              -- ConnectorError code, never text
    title TEXT NOT NULL,
    quote TEXT NOT NULL,
    quote_segment_id INTEGER REFERENCES meeting_segment(id) ON DELETE SET NULL,
    speaker_id INTEGER REFERENCES meeting_speaker(id) ON DELETE SET NULL,
    speaker_role TEXT NOT NULL,                -- self | other | unsure
    chosen_owner TEXT,                         -- the answer to "Who will do it?" (speaker id or 'self')
    task_ordinal INTEGER, task_hash TEXT,      -- link to the notes' Tasks line (hover card), checked on read
    proposed_json TEXT NOT NULL,               -- versioned fields as detected and guarded
    edited_json TEXT,                          -- the user's edits over proposed_json; NULL = not edited ("Edited" mark)
    flags_json TEXT NOT NULL DEFAULT '{}',     -- guard flags: otherSpeakerAddress, ambiguousDate, conditional…
    receipt_json TEXT,                         -- remote id, link, time; no content
    hold_until REAL, started_at REAL, decided_at REAL, done_at REAL,
    created_at REAL NOT NULL
);
CREATE INDEX meeting_action_on_meeting ON meeting_action(meeting_id, ordinal);
CREATE INDEX meeting_action_waiting ON meeting_action(state) WHERE state IN ('ready','needsYou','failed','unknownOutcome');
```

- **Lifecycle follows the meeting:** trash (`meeting.deleted_at`) hides its actions from the inbox and cancels a hold; restore brings them back; the 30-day purge, retention by age and Erase Data delete them by `ON DELETE CASCADE`. A trashed meeting is never sent to detection (like notes).
- **Persons in fields** keep a speaker reference where they came from a speaker, so an unapproved card shows the current label after a rename; approval freezes the text.
- **Older builds** never name the new columns or the table and lose nothing (BC §2 rule). A database with a newer migration is read-only, as today.
- **Keychain:** service `com.lintelapp.connectors` (new), one item per connector. Not part of Meetings' Erase Data; removed by Disconnect and by Privacy & data → Delete everything.
- **Settings keys (planned, final names after D4/D17):** `plugins.meetings.actionsEnabled` (Bool, default per D4), `app.connectors.mailAccount` (String connector id, only if D17 = A or C). DEBUG-only QA keys (not a contract): `plugins.meetings.qaActions`, `plugins.meetings.qaActionsAccount`, `app.connectors.qaFake`.
- **Entitlements and Info.plist (BC §4):** `com.apple.security.personal-information.calendars` with `NSCalendarsWriteOnlyAccessUsageDescription` (Phase 1); `com.apple.security.personal-information.addressbook` with `NSContactsUsageDescription` only if D1 includes A. No sandbox change; no network entitlement is needed outside the App Sandbox.

## 📝 API Contracts

### `LintelKit` (protected, additive, every addition with a default)

New file `Sources/LintelKit/ActionContract.swift` (planned):

| Addition | Shape | Default |
|---|---|---|
| `ActionKey` | `RawRepresentable` `"<plugin id>:<id>"`, like `NoteKey` | — |
| `ActionKind` | open set (`mail`, `event`, `task`), `String` raw values | — |
| `ActionState` | closed: `ready`, `needsYou`, `holding(until:)`, `running`, `done(ActionReceiptSummary)`, `dismissed`, `failed(ActionFailure)`, `unknownOutcome`, `notConnected`, `signInExpired` | — |
| `ActionItem` | key, `noteKey`, kind, `connectorID`, title, quote, `speaker: ActionSpeaker` (name, role `self`/`other`/`unsure`, candidates), `fields: [ActionField]`, `viaLine` (string key + argument), state, `isEdited`, `taskRef: ActionTaskRef?`, `createdAt` | — |
| `ActionField` / `ActionValue` | id, label key, value (`text`, `longText`, `people([ActionPerson])`, `date`, `timeRange`, `choice(ActionChoice)`, `empty`), `isRequired`, `isEditable`, `hint` key | — |
| `ActionSource` | `pluginID`; `actions(for: NoteKey) async throws -> [ActionItem]`; `inbox(after:limit:) async throws -> [ActionItem]`; `waitingCount() async -> Int`; `changes() -> AsyncStream<Void>`; `edit(_:field:value:)`; `chooseOwner(_:_:)`; `approve(_:) async throws -> ActionState`; `undo(_:)`; `dismiss(_:)`; `restore(_:)`; `openAsDraft(_:)`; `copyText(_:)`; `choices(_:field:query:)`; `markSeen(_ noteKey:)`; `detectionStatus(for: NoteKey) -> ActionDetectionStatus` (`none`, `finding`, `ready(count)`, `empty`, `failed`); `detectorName` ("This Mac" / "Claude", for the Connected apps footer) | — |
| `LintelPlugin.actionSources` | `[any ActionSource]` (declared in the protocol body) | `[]` |
| `PluginContext.actionSources` | `() -> [any ActionSource]` (active plugins only, mismatched ids dropped, like `activeNoteSources`) | `{ [] }` |
| `ActionConnectors` (port) | `targets() async -> [ActionTarget]`; `fieldSpecs(kind:connector:)`; `choices(connector:field:query:)`; `execute(_ draft: ActionDraft) async -> ActionExecution` (receipt or `ActionFailure`); `undo(_:) async -> ActionFailure?`; `status(of:) async -> ConnectionStatusSummary`; `changes() -> AsyncStream<Void>`; `openDraft(_:)`; `findPeople(named:) async -> [ActionPerson]` (D1) | `NoConnectors`: no targets; `execute` → `.notConnected` |
| `PluginContext.connectors` | `any ActionConnectors` | `NoConnectors()` |
| `PluginContext.setMenuBarAttention` | `(MenuBarAttention) -> Void` (`none`, `actionsWaiting`) | does nothing |
| `WorkspaceRoute.Kind.showActions` + `WorkspaceRoute.showActions(_ key: ActionKey?)` | opens the inbox (with the card when a key is given) | route value only |
| `KeychainClient.updateGenericPassword` | additive requirement | delete then add |

Defaults are tested in `LintelKitTests/ActionContractTests` (every plugin compiles without conforming; a context without a host has no sources, no connectors and a no-op attention).

### `LintelProviders` (in-tree, not protected)

`ProviderFeatureID.meetingsActions = "meetings.actions"`. The log code set is unchanged. `SourceScanTests` already allows `MeetingsPlugin`.

### `LintelConnectors` (in-tree, not protected)

`SourceScanTests` for the new target: imports only `LintelKit` and system frameworks; only `LintelApp`, `LintelAppTests` and `LintelConnectorsTests` depend on it; `ConnectorTransport.swift` is the only file that creates a `URLSession`; `OAuthPKCEClient` is the only file that opens a browser; no `fatalError`, `try!` or force unwrap; no logger call takes a non-`public` interpolation of a field value.

## 📝 UI/UX

Prototype: `.ai/prototypes/lintel-actions/` (iteration 4, `index.html` + `actions.js` + `README.md`), accepted by the owner on 2026-11-26 and re-confirmed on 2026-12-09. Accepted scope: the four screens and six states below, in light and dark, EN and PL. Strings come from `actions.js` `COPY.en` / `COPY.pl` word for word (new String Catalog keys with the prefix `actions.`; Polish verbs never assume the user's gender). After a phase's gallery contact sheet is approved, the SwiftUI gallery is the source of truth (owner decision 2026-11-23); the HTML only seeds it. Not in the prototype and therefore not built without D5: the connect flows and confirmations.

### Every screen and state of the prototype

| Prototype (`screen` / `state` / other) | What it shows | Built as | Gallery scene |
|---|---|---|---|
| `note`, tab Notes, any state | Meeting note opens on Notes (Q4); tasks with an action carry a small icon (mail, calendar, ticket; a check when done; amber while it needs the user); the hint "Point at a task to see the action Lintel prepared." is the task row's help text | `NotePreviewView` + `TaskActionMark` | `actions.notes-tab` (ready, done) |
| `note` + `pop=a1..a5` | Hover card after ~450 ms, or on Tab focus: type icon, title, "Email"/"Calendar"/"Jira ticket"/"Linear issue", status, key lines (To/Subject/first line; When/Guests; Project/Assignee/Due/Summary; Team/Priority), the guard or unsure note, **Show in Actions**; Esc closes; stays while the pointer is on it | `TaskActionPopover` (VoiceOver: the task's custom action "Show action") | `actions.hover` (mail, event, jira, guard, unsure) |
| `note`, tab Actions, `state=ready` | Header "5 actions · 2 need you" + "Check each one, then approve it."; rows (type icon, title, sub line, status Ready/Needs you, "Edited"); one open card: evidence ("You:" + quote + Show in Transcript), notices, the form, the "via" line, buttons (primary named by the result, Open as Draft for mail, Dismiss, ⌘↩ approve · ⌘⌫ dismiss); footer "Nothing is sent, booked or created until you click." | `ActionsTabView` + `ActionCardView` | `actions.tab.ready` (acct, mcp, nomail) |
| card a1 (mail, self) | To chips, Subject, Message; "Sends from anna.nowak@… (Google)." / "Sends through your mail connector, as you." / "No mail account is connected, so this opens as a draft in your mail app. Connect Google or Microsoft ›"; Send → 10 s "Sending in N s · Undo" | `ActionCardView` mail form | `actions.card.mail` (acct, mcp, nomail, holding) |
| card a2 (event with guests) | Title, When (date + time pickers), Guests chips, Where, Description, Calendar; "Google sends the invitations from your account." / "Through your calendar connector…" / "No Google or Microsoft account: … Replies won't update the event."; button "Add and Invite 2 People" / "Add and Draft Invitation" | event form | `actions.card.event-guests` (acct, mcp, nomail) |
| card s2 (event, mine) | No guests: "Goes to Calendar on this Mac. No one else is invited."; "Add to Calendar" | event form | `actions.card.event-mine` |
| card a3 (Jira) | Project + Type, Summary, Assignee + Due, Description; "Created in brightline.atlassian.net as you."; "Create in Jira" | task form (Jira fields) | `actions.card.jira` |
| card a4 (other speaker) | Guard notice "Ingrid Halvorsen asked for this" + "Lintel doesn't copy addresses or links from other people's words. Check who should get this email."; To empty with the hint; Send with To empty → "Add who gets this email." | guard notice | `actions.card.other-speaker` (empty, error) |
| card a5 (unsure speaker) | "Lintel isn't sure who said this" + "You and Marek Lis were on the same microphone. Who will do it?" + You / Marek Lis / No one, dismiss; approve without a choice → "Choose who will do it."; the assignee fills in from the answer | unsure notice | `actions.card.unsure` (asking, error, chosen) |
| card s1 (Linear, MCP) | Team + Priority, Summary, Description; "Through Linear's connector. Linear gets exactly these fields."; "Create in Linear" | task form (MCP binding) | `actions.card.linear` |
| `state=finding` | Progress ring 44 pt, "Finding actions in this meeting…", "You can keep working. Lintel lets you know when they're ready.", three placeholder rows; the meeting row says "Finding actions…" with the progress ring | `ActionsTabView.finding` | `actions.tab.finding` |
| `state=none` | Open ring, "No actions in this meeting", the explanation, **Show Notes** | `ActionsTabView.empty` (`EmptyStateView`) | `actions.tab.none` |
| `state=done` | Header "All done" + "4 done, 1 dismissed. Changes in Lintel don't change what was sent."; result lines with links (Open in Gmail / Calendar / Jira); dismissed row with Restore | result rows | `actions.tab.done` |
| `state=errors` | a1 failed: "No internet connection" + "The email is kept here. Send it when you're back online." + Try Again; a3 failed: "Jira needs a component for this project" + "Pick one below and try again." + the Component picker in red | failure notices | `actions.card.error-offline`, `actions.card.error-field` |
| `state=offline` | a3 "Jira isn't connected" + "Connect it to create this ticket. The draft stays here." + Connect Jira… + Copy Text; a1/a2 "Your Google sign-in expired" + "Sign in again to send this. Nothing was sent." + Sign In Again (no Open as Draft in this state) | not-connected notices | `actions.card.not-connected`, `actions.card.expired` |
| toasts | "Sending in N s · Undo", "Added to Calendar · Undo", "Created in Jira · Undo", "Created in Linear · Undo", "Action dismissed · Undo" (6 s; Esc closes) | the notes explorer's `UndoToast` | `actions.toast` |
| `screen=inbox` | Title "Actions" + "Everything Lintel prepared after your meetings, in one place."; rows grouped by meeting with time; the card on the right with "from" line; empty "Nothing to review" | `ActionsInboxView` | `actions.inbox` (ready, errors, offline, empty) |
| sidebar | "Actions" row with the waiting count between Dictations and Folders (Q3 = C; D13) | `NotesSidebarBlock` row | `notes.sidebar` (new variant) |
| `screen=apps` | Settings page "Connected apps": lead sentence; "Email and calendar": Google (address · "sends the emails and invites you approve", Connected/Disconnect or Sign In Again), Calendar on this Mac (Allowed), Microsoft 365 (Connect…), Other mail (through a connector); "Work tools": Jira (site · "your key is kept in your keychain", Connected/Remove or Not connected/Connect…), Linear, Asana; "Missing an app? Tell us which one." (D5); footer "Actions are found by the assistant that writes your notes: This Mac. Change it in AI assistant." | `ConnectedAppsPane` | `settings.connected-apps` (acct, mcp, nomail, offline) |
| `screen=after`, `phase=proc` | The pill shows only the closing ring; hover "Writing notes" then "Finding actions" | `MeetingHUDState.processing(.notes / .actions)` → `PillContent` | `ui.pill` meeting-processing variants |
| `screen=after`, `phase=ready` | "✓ Ready · 5 actions · Open ✕" (or "Ready" with no actions); Open goes to the meeting's Notes; after 8 s the pill goes and the menu bar ring keeps a dot until the actions are opened; ✕ closes early, the dot stays | `MeetingHUDState.ready(actions:)` + `MenuBarAttention.actionsWaiting` | `ui.pill` meeting-ready, menu bar dot |

Sizes and type follow `TextSize` (M/L/XL in the prototype); targets ≥ 24 pt; no information by colour alone (status words next to the amber icon); Verdigris only on the primary button, the selection and live state.

### Keyboard and accessibility

⌘↩ approves and ⌘⌫ dismisses the open card (only while the Actions tab or the inbox has focus, so ⌘⌫ in the list still deletes a note); Esc closes the hover card and a toast; Tab reaches every field and the hover card; ↑/↓ move between action rows; Return opens a row's card. VoiceOver: each row reads "Email, Email Ingrid a recap, ready" or "… needs you"; the card's evidence reads the speaker and quote; the countdown is announced once ("Sending in 10 seconds, Undo available"), not every second; the result line is announced. Reduce Motion: the rings are static (`LintelRingMotion.reduced`); the hover card appears without delay animation.

### What the card shows by `ConnectorError`

| Error | Card state (prototype copy) |
|---|---|
| `offline` | "Didn't go through" + "No internet connection" + "The email is kept here. Send it when you're back online." + Try Again |
| `needsField(id)` | "Didn't go through" + "<App> needs a <field> for this project" + the field in red |
| `notConnected` | "Not connected" + "<App> isn't connected" + Connect <App>… + Copy Text |
| `signInExpired` | "Sign in again" + "Your <account> sign-in expired" + Sign In Again |
| `timeout`, `serverError`, `forbidden`, `rejected`, `notFound`, `rateLimited`, `schemaChanged` | **not in the prototype**: listed for D5's iteration; until then "Didn't go through" + Copy Text |
| `unknownOutcome` | D14 |

## 📝 Delta

### Capability: meeting-pill-after-end

- **MODIFIED** "After End (OD-9)": WHEN a meeting's audio is saved and action detection will run THEN the pill keeps the closing ring through transcription, notes and detection, with the hover lines "Transcribing, N left", "Writing notes", "Finding actions"; WHEN the notes and the actions are both done THEN the pill shows "Ready · N actions · Open ✕" for 8 s (instead of "Saved · Open" for 3 s), and Open opens the meeting on Notes; WHEN detection does not run (switch off, no model, notes off) THEN the pill behaves as OD-9 today. Frozen by: `Tests/MeetingsPluginTests/UI/HUDStateTests.swift` (the `saved` state's text and duration; extended in step 1.1 before the change).
- **ADDED** "Menu bar dot for waiting actions": WHEN the Ready pill goes away (8 s or ✕) and actions of that meeting are waiting THEN the menu bar ring shows a dot until the meeting's Actions tab or the inbox is shown; no macOS notification is ever posted.

### Capability: meeting-preview-tabs

- **MODIFIED** "Preview tabs Notes · My notes · Transcript": WHEN a meeting has detection status other than none (D15) THEN the tabs are Notes · Actions · My notes · Transcript, the meeting still opens on Notes, and the Actions tab shows the waiting count. Frozen by: `Tests/NotesPluginTests/Explorer/ExplorerTests.swift` (tab list and first tab; a characterization test added in step 1.4 first).
- **ADDED** "Task hover card": WHEN the pointer rests ~450 ms on a Notes task linked to an action, or the task gets keyboard focus, THEN a card with the action's key fields and Show in Actions appears; Esc or leaving closes it.

### Capability: notes-sidebar

- **ADDED** "Actions row": WHEN Meetings is on THEN the Notes sidebar block shows "Actions" between Dictations and Folders with the waiting count (visibility per D13); selecting it shows the inbox.

### Capability: post-meeting-actions

- **ADDED** "Detection after notes": WHEN a meeting's notes are stored ok or partial, detection is on and the meeting is live THEN the notes' writer is asked once for actions and the guarded result is stored; WHEN Claude wrote the notes THEN the request goes through `ProviderRunner` with `meetings.actions` and is refused if the provider choice changed.
- **ADDED** "Nothing without a click": WHEN an action has not been approved THEN no email, event, ticket or tool call leaves Lintel; WHEN a mail is approved THEN it leaves only after a 10 s hold that Undo or quitting cancels.
- **ADDED** "Other-speaker guard": WHEN the quote's speaker is another participant THEN no address or link from their words is put in any field, and the card names who asked.
- **ADDED** "Unsure speaker": WHEN the quote's speaker is unresolved THEN the card asks who will do it and approve is refused until it is answered.
- **ADDED** "Not connected keeps the draft": WHEN the needed app is disconnected or its sign-in expired THEN the card keeps every field and offers connect or sign-in (and Copy Text for a tracker).

### Capability: settings-pages

- **MODIFIED** (settings-ia-v2) "Seven sidebar items": WHEN Settings is shown THEN the sidebar also has "Connected apps" between AI assistant and Privacy & data (prototype). Frozen by: the settings-ia-v2 catalog test (`SettingsPageCatalog` tests, when that spec's phase 1 lands; until then the current `SettingsPanes` order test).

### Capability: provider-consent

- **MODIFIED** "Provider notice": the sentence names both purposes (D11). Frozen by: `Tests/LintelProvidersTests/IsolationConsentUIScanTests.swift`.

## 📝 Edge Cases & Failure Scenarios

| Case | What happens | What the user sees |
|---|---|---|
| Notes fail or are discarded | No detection (Q14 "after the notes") | Pill as today; Actions tab per D15 |
| Notes regenerated later | Detection is not re-run; task links are re-checked by `task_hash` and dropped if the line changed | The hover icon disappears from a changed task |
| Speaker renamed while cards wait | Unapproved person fields follow the speaker's new label | New name on the card |
| Meeting trashed while a mail is holding | Hold cancelled, state back to `ready`, actions hidden | Toast disappears; restore brings the card back |
| Quit or crash during the 10 s hold | Nothing sent | Card `ready` next launch |
| Quit or crash during a call | `unknownOutcome` | D14 |
| Token refresh fails (revoked at the provider, password change) | Connection `expired` | "Your Google sign-in expired" on the cards that need it; Connected apps row "Sign in again" |
| Keychain locked or denied | Connection `notConnected` for the session, nothing deleted | "isn't connected" state |
| Google unverified-app limit (100 users lifetime) reached or app in Testing (7-day refresh tokens) | Sign-in fails | Connected apps shows the sign-in failure (copy: D5) |
| Microsoft tenant blocks unverified publishers | Admin consent required page in the browser | Sign-in did not finish (copy: D5) |
| MCP server changed its tool schema | `schemaChanged` before the call; nothing sent | "Didn't go through" + Copy Text (until D5) |
| MCP server advertises an authorization host outside the catalogue's allowlist | Refused during connect | Sign-in did not finish |
| Jira project needs a field Lintel does not show (custom required field) | `needsField` when it is a known field (component), else `rejected(400)` | Component in red, or "Didn't go through" + Copy Text |
| Jira delete not permitted (Undo) | D6 | D6 |
| Ambiguous date ("w przyszły wtorek" said on a Monday) | Date left empty | The When/Due field empty for the user to pick |
| Conditional promise ("If legal signs off…") | Proposed with `flags.conditional` | Card shows the quote; the condition is visible in the quote (no new UI) |
| Another speaker's own promise ("I'll file a ticket") | Proposed only as their task if a tracker is connected, assignee them, role `other` | Card names who said it |
| Very long meeting (> 2 h) | Local: windows (step 0.5); Claude: the descriptor's input budget, above it parts like `WholeNotesPipeline` and a code merge | Longer "Finding actions…" |
| Detection finds nothing | `actions_status = 'empty'` | "No actions in this meeting" |
| More than 20 actions | Kept, list scrolls | — |
| Two Lintel windows / inbox and tab open together | Both observe `ActionSource.changes()`; one open card per view | Same state in both |
| Offline with the built-in model | Detection works; execution fails fast | "No internet connection" on approve |
| Dictation note | No actions (Later) | No Actions tab |

## 📝 Risks & Impact Review

- **Protected contracts (BC §1–§5):** additive `LintelKit` contract (`ActionSource`, `ActionConnectors`, `MenuBarAttention`, `KeychainClient.updateGenericPassword`, route kind); one additive migration `v5-actions` with the previous-schema test; new keys under `plugins.meetings.*` and possibly `app.connectors.*`; new entitlements and usage strings (calendars, maybe contacts) that change the signed bundle's resource access (BC §4: the designated requirement does not change); new shortcuts ⌘↩ / ⌘⌫ inside the actions views (BC §5). Rollback: the migration is additive (an older build ignores it); the connectors keep tokens under a new Keychain service that an older build never reads.
- **Network and secrets:** first outward writes of user content and first long-lived third-party tokens. Mitigations: per-connector host allowlists in one transport file, PKCE, no client secrets, tokens only in the Keychain and only in the shell, closed log codes, source scans. Every connector phase is `risk-high` and carries the `SDLC.md` evidence table.
- **Prompt injection through meeting content:** any participant's words reach the model. Controls: the card shows every field that will be sent; no hidden fields; no address or link from another speaker; the tool is bound by Lintel, not described by the server; the model's output is data parsed by code; approval is always a click.
- **Wrong owner / wrong field (the market's top complaint):** the guard empties unsupported fields, dates come from code, the unsure-speaker card asks, every field is editable; the local model's measured error rate is accepted by the owner (full cards locally), with a release gate (D7).
- **Vendor dependencies outside the repo:** Google sensitive-scope verification (brand, privacy policy on a Lintel domain, demo video; "up to 10 days" plus resubmissions), Microsoft publisher verification for work tenants (Partner Program account), Asana's pre-registered MCP app, Linear/Asana MCP availability and tool names (not confirmed in B0). Each is an owner prerequisite before its phase ships to users; a phase may merge with its connector hidden.
- **Cost to the user's Claude limit:** one more request per meeting (spike: about 3–4k input tokens per meeting unpadded, about 9k padded, USD 0.12–0.59 per 16-meeting run).
- **Product direction calls kept apart from rule checks:** D2/D3 (breadth), D4 (switch), D6 (undo semantics) are product calls; nothing in this spec decides them.

## 📋 QA plan

- **QA routes (DEBUG only, `docs/qa.md`, not a contract):** `--qa-actions <ready|finding|none|done|errors|offline>` loads a fixture meeting store with the prototype's two meetings ("Client call: Nordlys Energy", "Weekly sales sync") and actions a1–a5, s1–s2 in that state (all names fictional, `*.example`); `--qa-actions-account <acct|mcp|nomail>` sets which connectors the fake hub reports; `--qa-actions-select <a1..a5|s1|s2>` opens a card; `--qa-actions-hover <id>` opens a hover card; `--qa-pill-after <proc|ready>` shows the after-meeting pill; `--qa-settings connectedApps`. The fake hub (`QAConnectorHub`) answers every call from fixtures and never opens a socket, a browser or the Keychain; `--qa` already isolates data, settings, Keychain and pasteboard.
- **Gallery:** every row of the screens-and-states table is a scene (light/dark × M/XL × en/pl), recorded on the CI runner (`gallery-goldens.yml`), goldens in Git LFS. A phase's scenes are approved by the owner before its code (gallery gate).
- **Automated:** guard and date resolver tables ported from `scripts/actions-eval/test_actions_eval.py`; prompt snapshots; parser fuzz over malformed JSON; `ActionMerger` cases from the spike (§4.4–4.6); the hold and undo timers on `TestClock`; every connector against a fake `ConnectorTransport` (request bodies byte-checked, host allowlist, redirect refusal, 401 → refresh → retry once, rotated refresh token written, offline mapping, size limits); OAuth listener (state mismatch, second request, timeout); MCP client against a scripted server (both protocol versions 2025-11-25 and 2026-07-28, SSE and JSON responses, schema fingerprint mismatch); source scans (one transport file, no logging of values, no `URLSession` elsewhere); the providers' "0 processes without a chosen provider" matrix extended to `meetings.actions`; TSan for `ConnectorHub` and `MeetingActionSource` (added to `CIWorkflowTests`).
- **Detection regression:** `Tests/MeetingsPluginTests/Fixtures/actions/` (the spike corpus) with `ActionsRegressionTests` (offline, recorded answers through the real guard); `RealActionsTests` (real model or real CLI, off by default, `LINTEL_ACTIONS_LLM_MODEL` / `LINTEL_ACTIONS_CLAUDE`, never in CI) for the gate (D7) and the holdout corpus.
- **Manual, owner only, real accounts:** sign in, send to a test address, invite a test guest, create and undo in a test Jira/Linear/Asana project, disconnect and check the Keychain item is gone, revoke at the provider and check "Sign in again". Agents never use the owner's real accounts and never send real mail; their QA runs on `QAConnectorHub`.

## 📋 Performance budgets (to add to `docs/perf.md`, all "not yet measured")

| What | Budget |
|---|---|
| Detection, Claude Sonnet, 30-minute meeting | p50 ≤ 10 s, p90 ≤ 20 s (spike padded: median 6.1 s, max 11.5 s) |
| Detection, local Qwen3-30B, 30-minute meeting, model warm | p50 ≤ 30 s (spike padded: median 9 s, max 31 s at 32k context) |
| Extra model loads for detection | 0 when the notes model is still warm (same lease key), else 1 |
| Open a card / switch cards | ≤ 50 ms |
| Actions tab with 20 actions, first render | ≤ 100 ms |
| Inbox with 200 actions | ≤ 200 ms |
| Approve → toast visible | ≤ 100 ms (the network call runs after) |
| A connector call | 15 s timeout; p50 ≤ 1.5 s on a normal connection |
| Memory at rest | no connector keeps a session or socket open between actions |

## 📋 Owner prerequisites (not agent work)

1. Register the OAuth clients: a Microsoft Entra multitenant public client ("Mobile and desktop", `http://localhost`), a Google Cloud desktop client with the consent screen (brand, home page and privacy policy on the Lintel domain, demo video, scope justifications), and the MCP registrations Linear/Asana need (Asana: pre-registered app with an exact loopback redirect). Client IDs are public and go into `Resources/Info.plist`; nothing secret is committed.
2. Google sensitive-scope verification (started by the owner 2026-11-26) before Google ships beyond 100 users; Microsoft publisher verification before promoting to work accounts.
3. If a curated MCP server supports only Client ID Metadata Documents: a static `client-metadata.json` on the Lintel website (GitHub Pages; a file, not a server that sees data).
4. Approve the curated MCP list (decision 6) and each later addition (D2).

## 📋 Phasing

Each phase is one `feat/` PR on `main`, starts with its gallery scenes and the owner-approved contact sheet, ships EN + PL strings, tests and the C1–C19 table for its screens, and leaves the app working. The feature stays invisible to users until step 1.10 flips `ActionsReleaseGate` (the same pattern as the Notes release gate of ADR 0008).

| Phase | Delivers | Risk | Depends on |
|---|---|---|---|
| 0 | Detection core (no UI): contracts, `v5-actions`, prompt, guard, merger, `ActionsService`, provider feature id, ADR 0011 amendment, gate measurement | risk-high (contract, migration, data to Claude) | D4, D7, D8, D11 |
| 1 | Cards without accounts: Actions tab, cards, inbox, hover card, pill and dot, Connected apps page (Calendar on this Mac + the rows that exist), Open as Draft, EventKit, `.ics` draft, `LintelConnectors` without network; release gate flip | risk-high (entitlements, BC §4/§5) | Phase 0, minimal-HUD Phase 3 (the meeting pill), D1, D6, D9, D10, D13, D14, D15, D16 |
| 2 | Microsoft: `ConnectorTransport`, `OAuthPKCEClient`, `ConnectorTokenStore`, Graph mail and calendar, Disconnect | risk-high (network, tokens) | Phase 1, D5, D17, owner prerequisite 1 |
| 3 | Google: the same OAuth client, Gmail send, Calendar insert/delete, revoke | risk-high | Phase 2, owner prerequisites 1–2 |
| 4 | Curated MCP: `MCPClient`, `MCPCatalog`, Linear and Asana bindings | risk-high | Phase 2, owner prerequisites 1, 3, 4 |
| 5 | Jira Cloud: token sheet, create, pickers, undo | risk-high | Phase 1, D5, D12 |

## 📋 Implementation Plan

### Phase 0: Detection core (no UI)

1. **0.1 Contracts.** `Sources/LintelKit/ActionContract.swift` with the table under "API Contracts", `PluginContext.actionSources`, `connectors`, `setMenuBarAttention`, the route kind, `KeychainClient.updateGenericPassword` (default delete + add; `SystemKeychainClient` uses `SecItemUpdate`; `InMemoryKeychainClient` and `QAFileKeychainClient` implement it). Tests: `ActionContractTests` (defaults; `ActionKey` round trip; `NoConnectors.execute` → `.notConnected`), keychain update tests for the three clients. BC §1 entry.
2. **0.2 Migration `v5-actions`.** Table, columns, indexes; `MeetingsStore+Actions.swift` (insert a detection result in one transaction, read per meeting and the inbox filtered by `meeting.deleted_at IS NULL`, edit, state transitions as single guarded `UPDATE`s like `MeetingsStore+Notes.swift`). Tests: previous-schema test with fixtures of every table (BC §2), cascade on delete, trash hides and restore shows, a newer schema opens read-only.
3. **0.3 Guard and dates.** `ActionDateResolver`, `ActionGuard`, `ActionMerger`, ported from `scripts/actions-eval/` with its unit tables, plus the other-speaker address rule and the speaker-role rule. Tests: every case of `test_actions_eval.py`, the spike's error examples §4.1–4.8 as fixtures, ambiguous phrases leave the field empty.
4. **0.4 Prompt and parser.** `ActionsPrompt` (`actions1`, snapshot `prompt-actions-v1.txt`), the target list from `connectors.targets()`, the Tasks lines, a JSON parser that rejects unknown types and caps lengths. Tests: snapshot, parser fuzz, the target list never carries an address or site.
5. **0.5 `ActionsService` and the trigger.** The `notesStored` hook in `NotesService.conclude`, the queue, the writer choice, `ProviderFeatureID.meetingsActions` with `ActionsAuthorization`, the local context variant behind a constant chosen by measurement, `ActionsRecovery`, `MeetingActionSource` (read and edit only; approve returns `.notConnected` until Phase 1), `plugins.meetings.actionsEnabled` per D4. Tests: queued only after a stored notes result, never for trashed or stale; refused when the provider changed between queue and start; "0 processes without a chosen provider" extended; cancellation on `shutDown()`; TSan.
6. **0.6 Gate and docs.** `ActionsRegressionTests` over the spike corpus; `RealActionsTests` (off by default); the owner-run gate per D7 (Claude on the corpus and a holdout written by an agent that has not seen the prompt; local baseline); the ADR 0011 amendment; `docs/perf.md` rows; AGENTS.md Meetings row; BC §2/§3 entries. Validation gate green.

### Phase 1: Cards without accounts

1. **1.1 Characterization tests first** for the HUD `saved` pill (`HUDStateTests`), the preview tabs (`ExplorerTests`) and the Settings page order (Delta "Frozen by").
2. **1.2 Gallery scenes** for every row of the screens-and-states table that this phase draws (all but the account-specific "via" lines, which use the fake hub), the hover card, toasts, inbox, Connected apps and the pill; owner approval of the contact sheet.
3. **1.3 `LintelConnectors` skeleton:** `Connector`, `ConnectorRegistry`, `ConnectorDescriptor`, `ConnectorError`, `MailDraftConnector` (mailto when the encoded URL is ≤ 2000 characters, else `NSSharingService(named: .composeEmail)`; an `.ics` always through the sharing service; verified on Mail and one other default mail app, results in the PR), `CalendarOnThisMacConnector` (EventKit write-only access asked on the first approve; undo by `remove` of the saved event, verified that write-only access allows it, else D6 applies), `IcsBuilder` (RFC 5545, METHOD:PUBLISH). `ConnectorHub` in `LintelApp` implementing `ActionConnectors`; `QAConnectorHub`. Entitlement `personal-information.calendars` + usage string (EN/PL). Tests: `.ics` golden, mailto encoding and length switch, EventKit through a fake store, source scans of the new target.
4. **1.4 Actions tab and card.** `PreviewTab.actions` (visibility D15), `ActionsTabView`, `ActionCardView` (all forms, guard and unsure notices, required-field errors, one open card, next card after approval, ⌘↩/⌘⌫), `MeetingActionSource.approve/undo/dismiss/restore/openAsDraft/copyText` with the hold on an injected clock. Tests: state machine on `TestClock` (10 s hold, Undo, quit during hold), required-field refusals, next-card order, edits marked "Edited", the result line.
5. **1.5 Notes tab marks and hover card.** `TaskActionMark`, `TaskActionPopover` (450 ms, focus, Esc), task links by `task_ordinal` + `task_hash`. Tests: link kept and dropped, keyboard focus opens it, VoiceOver custom action.
6. **1.6 Addresses (D1).** The chosen address source behind `ActionConnectors.findPeople`; entitlement and usage string if Contacts. Tests: resolution by name in any grammatical case through the transcript matcher, never from another speaker's line.
7. **1.7 Inbox and sidebar row.** `ExplorerModel` destination `.actionsInbox`, `ActionsInboxView`, the sidebar row (D13), retention of done rows (D9), `WorkspaceRoute.showActions`. Tests: grouping by meeting, trashed meetings hidden, counts, the route.
8. **1.8 Pill and dot.** `MeetingHUDState.processing(.notes / .actions)` and `.ready(actions:)` on the minimal-HUD meeting pill, 8 s, Open → `openNote`; `MenuBarAttention.actionsWaiting` ORed with the update dot (D10), cleared by `markSeen`. Tests: pill sequence on `TestClock`, OD-9 unchanged when detection does not run, the dot clears on the tab or the inbox.
9. **1.9 Connected apps page.** `ConnectedAppsPane` with the rows of the connectors in this build (Calendar on this Mac; mail draft has no row; the others appear with their phase), the footer from `ActionSource.detectorName`, the "Missing an app?" link (D5). Settings sidebar position per the Delta. Tests: catalog order, rows per registry.
10. **1.10 Release gate flip and docs.** `ActionsReleaseGate.enabled = true` as the last commit; `docs/qa.md` (routes), AGENTS.md rows (Meetings, Notes, shell, new target), BC §1–§5 entries, C1–C19 table, VoiceOver walk, screenshots light/dark EN/PL M/XL.

### Phase 2: Microsoft

1. **2.1 Connect screens** per D5 (gallery scenes or prototype iteration), owner approval.
2. **2.2 `ConnectorTransport`** (allowlist, no redirects, limits, timeouts, offline mapping) and **`OAuthPKCEClient` + `LoopbackRedirectListener`**. Tests: fake transport; listener state, timeout and single-use; PKCE vectors from RFC 7636.
3. **2.3 `ConnectorTokenStore`** (Keychain JSON v1, refresh, rotation, the error rule). Tests: refresh on 401 once, rotation written, a locked Keychain deletes nothing.
4. **2.4 `MicrosoftConnector`:** `/me`, `sendMail` (202, no id: the result links to Sent Items), `events` create/delete, calendar list, Disconnect (local delete + help text). Tests: request bodies byte-checked, error mapping (401 → expired after a failed refresh, 403 → forbidden, 429 → rate limited, 5xx), D17 rule.
5. **2.5 Docs and evidence:** `risk-high` evidence table, QA on `QAConnectorHub`, the owner's manual run with a real account listed as not done by agents.

### Phase 3: Google

1. **3.1 Scope check** in the Cloud Console picker (`gmail.send`, `calendar.events.owned`, whether listing calendars needs another scope); the decision on the Calendar field recorded in the PR.
2. **3.2 `GoogleConnector`:** RFC 2822 message build (UTF-8, encoded headers), `users.messages.send` (result link from the thread id), `events.insert` with `sendUpdates=all`, `events.delete` with `sendUpdates=all`, revoke on Disconnect. Tests: MIME golden files (Polish diacritics, long lines), error mapping, revoke called before the Keychain delete.
3. **3.3 Docs and evidence** as 2.5, plus the verification status and the unverified-user limit in the release notes.

### Phase 4: Curated MCP (Linear, Asana)

1. **4.1 `MCPClient`:** Streamable HTTP, `tools/list`, `tools/call`, protocol versions 2026-07-28 (no sessions; `MCP-Protocol-Version`, `Mcp-Method`, `Mcp-Name` headers) and 2025-11-25 (with `initialize` and the session header), JSON and SSE responses, no sampling, elicitation, roots or resources. Tests: scripted server for both versions, malformed and oversized responses.
2. **4.2 MCP authorization:** protected-resource and authorization-server discovery, registration order (pre-registered → CIMD → dynamic with `application_type: "native"`), PKCE, every discovered host checked against the entry. Tests: a server that advertises a foreign host is refused.
3. **4.3 `MCPCatalog` and bindings:** entries for Linear and Asana (URL, hosts, registration, bound tool, schema fingerprint, field mapping); `schemaChanged` before any call when the fingerprint differs. Tests: the mapping sends only bound properties; a changed schema sends nothing.
4. **4.4 Asana fixed-port redirect** if required, and the owner's registration. **4.5** Docs, evidence, gallery scenes for the Linear/Asana rows and cards.

### Phase 5: Jira Cloud

1. **5.1 Connect sheet** per D5; site validation (`https`, `*.atlassian.net`), `GET /rest/api/3/myself` check, token stored.
2. **5.2 `JiraConnector`:** create metadata for the project and type (required fields; `components` → `needsField`), assignable-user search for the assignee (by the speaker's name; no unique match → Unassigned), `POST /rest/api/3/issue` with an ADF description built in code (no Markdown passed through), undo by `DELETE` with the D6 rule, Remove. Tests: ADF golden, required-field mapping, 403 on delete.
3. **5.3 Docs and evidence**, gallery scenes for the Jira row and the not-connected card with a real connector behind the fake hub.

### Archive step

After Phase 5 merges: move this spec's Delta into the capability specs it modifies (minimal HUD OD-9, notes explorer tabs and sidebar, settings-ia-v2 sidebar) with a one-line pointer here, per the delta format.
