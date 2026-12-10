# Post-meeting actions (v1)

Extends: `.ai/specs/2026-11-24-notes-explorer-main-window.md` (sidebar, preview tabs, Recently Deleted)
Extends: `.ai/specs/2026-11-25-minimal-hud.md` (the meeting pill after "End", OD-9)
Extends: `.ai/specs/2026-11-10-external-ai-providers.md` (a third consumer of `ProviderRunner`, ADR 0011)
Extends: `.ai/specs/2026-11-24-settings-ia-v2.md` (one more Settings page: Connected apps)
Supersedes: `.ai/specs/2026-11-25-meeting-speaker-names.md` — sections: the planned key `plugins.meetings.namesFromCalendar` (F3), replaced by the shared `plugins.meetings.useCalendar` (D23)

> Status: **design. Every owner question is decided: D1–D23 on 2026-12-09 in two rounds, R1–R4 on 2026-12-10 after the independent review B3** ("Owner decisions" below). What the accepted prototype does not show yet is the scope of **prototype iteration 5** (step 0.1), which the owner accepts before any code. The owner accepted every technical decision of the first draft on 2026-12-09; the technical choices added since (marked **V1–V5**: V1–V4 under "Dynamic cards", V5 in guard rule 3) can still be vetoed. Written 2026-12-09 from `origin/main` @ `15c160c7`, checked again against `69457473`; the review fixes of 2026-12-10 against `d00a996b`. Docs only: no Swift code in this PR. Prose and identifiers in English; UI strings English + Polish, taken from the accepted prototype.
> **Owner rule (2026-11-19):** for post-meeting actions an agent makes no product or UX decision. The UI is built 1:1 from the accepted prototype; anything the prototype does not show is a question for the owner. Technical choices (modules, migrations, tests) are proposed here with a reason and can be vetoed.
> Prototype: `.ai/prototypes/lintel-actions/` (iteration 4, accepted by the owner on 2026-11-26 and again on 2026-12-09: "prototyp ok, puszczaj spec"). Decisions Q1–Q15 are in its `README.md`.
> Inputs: `.ai/specs/research/2026-11-26-actions-detection-spike.md` and `scripts/actions-eval/`; `.ai/specs/research/2026-11-23-proactive-meeting-actions-market.md`, `2026-11-23-user-added-integrations.md`, `2026-11-26-actions-competitors.md`, `2026-11-26-actions-mail-oauth.md`, `2026-12-09-actions-integration-breadth.md` (PR #380, branch `research/actions-integration-breadth`); the 2026-11-23 brainstorm decisions (as amended by the prototype README).

## 📝 TLDR

**Who:** office workers who leave a meeting with follow-ups to do: a recap email, a meeting to set up, a ticket to file.
**Today:** Lintel writes notes with a Tasks section. Every task has to be re-typed into mail, the calendar or a tracker, and some get lost.
**Proposed (future behaviour):** after the notes are written, the same AI that wrote them (this Mac or Claude) finds the meeting's actions and prepares each one as a ready card: the email already written, the event already set up, the ticket already filled in. Each card shows the sentence it came from and who said it, and the exact fields that will be sent. The user checks the card and approves it with one click; nothing is sent, booked or created before that click. Cards live in a new **Actions** tab of the meeting and in an **Actions** inbox in the sidebar; a small pill says when they are ready. Sending goes through a connected Google or Microsoft account, Calendar on this Mac, Jira Cloud or Data Center (token), HubSpot, Salesforce and Slack (native cards), and the curated MCP catalogue: Linear and Asana, plus the Zapier and Make MCP servers, whose tools (the actions the user set up there, reaching thousands of apps) become **dynamic cards drawn from each tool's input schema**. A meeting can be saved to HubSpot or Salesforce with a fixed "Save to <CRM>…" button (R2). Every card can also go to one of the user's own webhooks ("Send to <automation>…"), and "Open as Draft" is always available for mail.
**Why:** the owner's product core is voice and notes; actions turn notes into done work, and no competitor documents a pre-approval card that shows the quote (`2026-11-26-actions-competitors.md`).

## ✅ Owner decisions 2026-12-09 and 2026-12-10 (D1–D23, R1–R4)

Asked as `DECYZJA actions-spec` (`~/.lintel-agents/2026-12-09/DECYZJA-actions-spec.txt`), answered by the owner through L0 in three rounds (D1–D13 and D14–D23 on 2026-12-09, R1–R4 on 2026-12-10 after review B3). Rows marked **≠ REK** differ from the author's recommendation. No question is open; the questions iteration 5 must answer are listed in step 0.1.

| # | Question | Decision | Where it lands |
|---|---|---|---|
| D1 | Where recipients' and guests' addresses come from | **D ≠ REK:** the guests of this meeting's calendar invite (EventKit, opt-in, D23); otherwise typed by hand on the card. No Contacts, no addresses remembered from earlier actions, no account contact search. | "Detection guard" 3–4, `MeetingInviteReader`, step 2.6 |
| D2 | Breadth after v1 | **C ≠ REK:** the curated MCP catalogue **plus a webhook action** (Zapier, Make, n8n); the owner accepts the webhook as a new egress target. Local options were evaluated and declined (D18). | Connector model, Phase 11 |
| D3 | CRM and Slack | **C ≠ REK:** HubSpot, Salesforce and Slack **in v1**, as native cards designed in iteration 5. | Scope, Phases 9–10 |
| D4 | Detection switch | **B:** "Find actions after each meeting" in Settings → Meetings, **on by default**; no notes, no actions. | `plugins.meetings.actionsEnabled` |
| D5 | Screens missing from the prototype | **A:** prototype iteration 5 (HTML) **before any code**. | Step 0.1 |
| D6 | Undo vs invitations already sent and refused deletes | **B:** events with guests and tickets/records **wait 6 s before they are created**; Undo never deletes them. **Events without guests keep Q7 = A** (created at once in Calendar on this Mac, Undo deletes that event). This follows from the owner's Q7 = A and the wording of question D6, which asked only about events with guests and tickets; it is not a new decision (provenance recorded by L0 in `DECYZJA-actions-spec.txt`, 2026-12-10). | "Execution, hold and undo", `HoldPolicy` |
| D7 | Detection gate | Claude: the strict gate (spike values on the corpus and a holdout). Local: **measure new candidate models on `scripts/actions-eval` before choosing the local actions model**; the local threshold: R4. | Step 0.2, step 1.7 |
| D8 | Local model class for actions | **Changed by the owner:** actions use **only a better local model** (30B class or the winner of D7); **never the 4B**. On a Mac too weak for it an **alert offers Claude or the user's own server** ("My server"), the server at the user's own quality risk. A capable Mac without the model: R1. | "Writer", `plugins.meetings.actionsWriter` |
| D9 | How long done and dismissed actions stay in the inbox | **A choice in Settings, default 7 days.** | `plugins.meetings.actionsInboxDays` |
| D10 | Actions dot vs update dot | **A:** one shared dot, no new menu item. | `StatusItemController` |
| D11 | Provider notice text | **A:** "…to write notes and find actions" accepted, not asked again. | Consent |
| D12 | Jira editions | **B ≠ REK:** Jira **Cloud and Data Center/Server** (personal access token). | Phases 7–8 |
| D13 | Sidebar Actions row | **A:** always shown while Meetings is on. | `NotesSidebarBlock` |
| D14 | A call interrupted mid-way (quit, crash, sleep) | **A:** a new line "Lintel couldn't confirm it went through. Check <app> before trying again." + **Open <app>** + **Try Again** (exact copy and layout from iteration 5). | `ActionState.unknownOutcome` |
| D15 | Actions tab for a meeting without detection (recorded before the feature, notes off, notes failed) | **A:** no Actions tab for such a meeting. | `PreviewTab` visibility |
| D16 | Cards for an app the user never connected | **A:** only connected apps are offered to detection; an app disconnected later shows "<App> isn't connected" on its cards. | The prompt's target list |
| D17 | Google and Microsoft both connected: which account sends | **B ≠ REK:** with two mail accounts the card's **"Sends from …" line becomes a menu** to pick the account. | `ActionDraft.account`, iteration 5 |
| D18 | Local options for more breadth (the owner's question on D2) | **C ≠ REK:** **nothing local** (no Reminders, Shortcuts, App Intents, URL schemes, local stdio MCP or AppleScript). The MCP catalogue and the webhook stay. The evaluation is in this spec's history (commit `68bdcb8a`). | Scope "Not doing" |
| D19 | How the model uses the webhook, and how breadth reaches many apps | **New option, accepted:** **dynamic cards from MCP**: one universal card drawn from the MCP tool's `inputSchema`; the catalogue also lists the **Zapier and Make MCP servers** (the user chooses actions there, so thousands of apps arrive as cards). The model picks the tool and its arguments; the card shows the schema's fields to edit. The **webhook is a button** "Send to <automation>…" on every card; the model never proposes cards for a webhook. The dynamic card's look (field types, long schemas, required fields, unsupported fields) comes from iteration 5. | "Dynamic cards from MCP tool schemas", Phases 5–6, Phase 11 |
| D20 | Webhook payload and number | **B ≠ REK:** several named webhooks (HTTPS only); the payload is the card's fields + the meeting's title and date **+ the quote and the speaker**; never the transcript or the notes. The add-webhook sheet says what leaves. | `WebhookConnector`, consent point 7 |
| D21 | CRM and Slack actions in v1 | **A:** HubSpot and Salesforce: log the meeting to a contact/company/deal (the notes' summary as the body) and create a follow-up task; Slack: a message to a channel or a person, **held 10 s** like mail. How the meeting is logged: R2. | Phases 9–10 |
| D22 | Where "My server" for actions may run | **A:** this Mac only (loopback, like dictation). | `ActionsWriter.server`, `LoopbackPolicy` |
| D23 | Calendar opt-in shared with speaker names (F3) | **A:** one switch **"Use my calendar for meetings"** (speaker names and action guests), **off by default**. | `plugins.meetings.useCalendar`, step 2.6 |

**Round 3, 2026-12-10 (after the independent review B3, `~/.lintel-agents/2026-12-09/REPORT-actions-b3.md`):**

| # | Question | Decision | Where it lands |
|---|---|---|---|
| R1 | D8: a Mac that can run the actions model but has not downloaded it | **First offer the download** (a Download button with the size); Claude and My server are the alternatives. Whether the alert has a "Not now" option, and when the alert appears, are **questions for prototype iteration 5**. | "Writer", step 0.1, step 1.6 |
| R2 | D21: logging the meeting in HubSpot/Salesforce has no quote | **Not a model proposal:** a fixed **"Save to <CRM>…"** button in the meeting's Actions tab opens a card with **the notes' summary as a visible, editable field**. The follow-up task and the Slack message stay model proposals with their quote. | "Execution", `origin = 'manual'`, Phase 10 |
| R3 | Q1: mail through an MCP connector (no phase built it) | **Moved to Later.** v1 mail = Google, Microsoft and the mail draft; a Zapier or Make MCP action can still send mail as a dynamic card. | Scope, UI table |
| R4 | D7 for the local model | Phase 0 measures new local models; **the owner sets the local threshold after the results**; until then the minimum is **not worse than the spike**. | Step 0.2, step 1.7 |

Context the owner was given with D19: in competing products a webhook or Zapier is a "meeting ready" push and the user builds the Zap; none shows a card to approve.

## ✅ Decisions this spec builds on (owner, not asked again)

From the prototype README (Q1–Q15, 2026-11-26) and the 2026-11-23 brainstorm as amended by it:

- **Actions before chat**; chat is its own later brief. Scope is a proactive agent, not per-task buttons.
- **Approval is always a click, for every action** (Q11: no "always allow" / "ask less" in v1). **No bulk approval** (Q9).
- **Detection runs by itself after the notes** (Q14) and is done **by the provider that writes the notes** (local or Claude). The local model produces **the same full cards as Claude**, every field filled, with the field and quote guard (owner decision after the spike, PR #347).
- **Other-speaker guard:** the card shows who said the source sentence; no recipients, links or attachments are taken from another speaker's words. **Unsure speaker:** the card asks "Who will do it?".
- **Mail (Q1):** sends from Lintel through a connected Google or Microsoft account; an MCP mail connector from the curated list is an extra path (**moved to Later by R3**, 2026-12-10); **Open as Draft** is always the fallback. **Calendar (Q2 = A + D):** events with guests through the Google/Microsoft account (later also a calendar connector); EventKit only for events without guests; with no account the event goes to Calendar on this Mac and the invitation opens as an email draft with an `.ics` file.
- **Delivery order:** draft → Microsoft → Google (the owner started Google verification in parallel) → MCP; Jira (API token in the Keychain) per the brief after MCP.
- **Q3 = C:** Actions tab in the meeting plus the Actions inbox in the sidebar. **Q4:** a meeting always opens on Notes; a task with an action shows a hover card with **Show in Actions**.
- **Q5 = A:** one open card at a time, fields editable at once. **Q6:** quote + speaker on the card plus Show in Transcript; **nothing about the source is added to the created email, event or ticket.** **Q7 = A:** mail held 10 s with Undo; for events with guests and tickets D6 = B replaced the delete with a 6 s hold before creating; events without guests keep Q7 = A (Undo deletes the event). **Q8 = A:** two filled buttons on the note screen are fine.
- **Q10:** after the audio is saved the pill shows only the closing ring; when notes and actions are both ready it becomes "Ready · 5 actions · Open ✕"; no macOS notification. **Q15 = B:** after 8 s the pill goes and a dot stays on the menu bar ring until the actions are opened.
- **Q12 = A.** **Q13:** curated MCP v1 = Linear + Asana (the mail connectors moved to Later by R3); **D19 (2026-12-09) adds the Zapier and Make MCP servers and the dynamic card**. MCP: the model picks the tool and arguments, the card shows them editable, Lintel's code executes after the click; **the provider CLI loads no MCP** (ADR 0011 isolation stays). No local stdio MCP servers; no tools from servers outside the curated list.
- **Consent:** choosing Claude for notes also covers action detection; ADR 0011 gets an amendment and the provider notice adds actions (wording: D11).
- **Not doing (prototype):** automatic sending to other people; taking addresses or links from another speaker; local stdio MCP servers; tools from servers outside the curated list.

## 📝 Problem Statement

Tasks agreed in a meeting are re-typed into mail, the calendar and Jira, and some are lost. Competitors either push action items automatically by rules with no per-item review (Circleback to Linear, Fireflies to Jira and Asana) or only save drafts (Fireflies' Email Assistant). Wrong owners are the main complaint in this market (market scan 2026-11-23). Lintel's notes already contain the tasks, and both note writers already exist (the built-in model and Claude through the CLI).

**Evidence that detection is good enough to try:** the spike measured Claude Sonnet at recall 1.00, precision 1.00, 0 trap proposals and 0.97–1.00 "every field right" on 16 synthetic meetings with 39 actions and 37 traps; the local Qwen3-30B at recall 0.82–0.95, precision 0.93–0.94, 1–2 traps per run and 0.73–0.78 "every field right" after the guard. The corpus is synthetic and in-sample (limits in the spike, section 6), so a holdout gate stays in the plan (D7).

**Riskiest belief (prototype):** that detection finds the right action with the right owner often enough for "approve" to beat "write it yourself". The local signal (approved ÷ (approved + dismissed + left waiting), and how much a field was edited) is stored locally and read by an owner-run script, never sent (no telemetry).

**First outward network writes.** Until now Lintel's only outward traffic was model downloads, the update feed and the provider CLI's own traffic (`RESEARCH-actions-code-map.md` §6, checked: `ModelDownloader`, `LoopbackTransport`, `ProviderProcess`, Sparkle; no other `URLSession` in `Sources/`). This feature sends user content to Google, Microsoft, Atlassian, Linear and Asana, after a click, and keeps OAuth tokens. That is why every phase with a connector is `risk-high`.

## 📝 Scope: Now / Later / Not doing

Taken from the prototype's shape section; the phase that delivers each item is in brackets.

**Now (v1):** mail, a calendar event (just for you or with guests), a ticket in Jira Cloud or Data Center, HubSpot and Salesforce, Slack (native cards; D3, D12, D21), the curated MCP catalogue (Linear and Asana with their prototype cards, Zapier and Make with dynamic cards from the tool schema; D19), "Send to <automation>…" to the user's named webhooks on every card (D2, D19, D20); the account menu when two mail accounts are connected (D17); the "Save to <CRM>…" button with the notes' summary (R2); edit in place; approve, dismiss, restore and undo; evidence with the speaker and Show in Transcript; the other-speaker and unsure-speaker cards; error and not-connected states that keep the draft; the Connected apps page; the Actions tab, the Actions inbox, the task hover card, the pill and the menu bar dot. The phase of each item is in "Phasing".

**Later:** mail and calendar through an MCP connector (R3: the prototype's "Sends through your mail connector" line and "Other mail" row), more catalogue entries (each approved by the owner), bulk approval (if the owner wants it), learning from edits, actions from dictations, chat over notes (own brief), "always allow" (removed by Q11), multiple accounts per app, calendar conflict checks through the accounts.

**Not doing:** automatic sending to other people; addresses or links from another speaker; anything local beyond Calendar on this Mac and the mail draft (D18 = C: no Reminders, Shortcuts, App Intents, URL schemes, local stdio MCP servers or AppleScript); tools from servers outside the curated list; the model proposing cards for a webhook (D19); a Lintel server, a token broker or a unified-API vendor (D2 = C); the 4B model for actions (D8); a "My server" off this Mac (D22); macOS notifications for actions.

## 📝 Proposed Solution

1. **Detection (Meetings).** When a meeting's notes job stores notes (`ok` or `partial`), `ActionsService` queues an action job for that meeting. It runs on the writer of the notes when that writer is Claude or a local model good enough for actions (D8); otherwise, on a Mac that can run the actions model but has not downloaded it, the user is first offered the download (R1), and on a Mac too weak for it the user chooses Claude or their own server in the D8 alert. The built-in model runs through `LLMLease` at `background` priority, Claude through `ProviderRunner` on the `background` lane with a new feature id. One separate request after the notes (not part of the notes prompt), so the notes prompt, its versions and quality gate G stay untouched. The answer is JSON; `ActionGuard` checks every proposal against the transcript and the rules of the spike (verbatim quote in one utterance, speaker from that line, persons named in the transcript, numbers said, **dates computed by code from the spoken phrase**, no address or link from another speaker); a failing field is emptied, a failing quote drops the proposal. The result is stored encrypted in `meetings.sqlite`.
2. **Cards (Notes section).** The Notes section reads actions through a new additive contract `ActionSource` (Meetings contributes one; Notes never imports Meetings). It draws the Actions tab, the inbox and the hover card from the prototype, with one open card at a time and fields edited in place. **One card renderer** draws every card from its list of typed fields: the native apps (mail, event, Jira, HubSpot, Salesforce, Slack, Linear, Asana) through a fixed layout that matches the prototype, any other catalogued MCP tool (Zapier, Make) through the **dynamic layout** built from the tool's input schema (D19). Every operation (edit, approve, dismiss, restore, undo, choose who) is a call on the source. Logging the meeting in a CRM is not a proposal: a fixed "Save to <CRM>…" button opens a card with the notes' summary (R2).
3. **Execution (shell).** Connections, tokens and network code live in a new library target `LintelConnectors` that only `LintelApp` depends on. Plugins reach it through a new port `PluginContext.connectors` (`ActionConnectors`): they hand over a typed draft and get a receipt or a closed failure. **No plugin ever sees a token.** Each native app is one `Connector` type plus one registry line (`ConnectorRegistry`, like the Windows plugin's `LayoutRegistry`); each curated MCP server is one catalogue entry, with an optional Lintel-written layout (Linear, Asana) or none (Zapier, Make: every tool the user enabled there becomes a dynamic card). Webhooks are not detection targets: every card offers "Send to <automation>…" (D19).
4. **Settings → Connected apps** is a shell page over `ConnectorRegistry`, rows grouped as in the prototype ("Email and calendar", "Work tools").
5. **Pill and dot.** The meeting pill keeps the closing ring until the notes and the actions are both done, then shows "Ready · N actions · Open ✕" for 8 s; the menu bar ring keeps a dot until the actions are opened (Q10, Q15).

**Alternatives considered (technical, the author's choice; the owner may veto):**

- *A separate `ActionsPlugin` target that owns detection, storage and connectors.* Rejected for v1: detection needs the transcript, the speaker table and the notes writer of a specific meeting, which only Meetings has; an `ActionsPlugin` would need a large read contract into Meetings or would read `plugins.meetings.*` keys (coupling the repo forbids). Storage inside `meetings.sqlite` also gets trash, retention, Erase Data and the encryption key for free. Actions from dictations (Later) will be a second `ActionSource` in `DictationPlugin`, not a reason to split now.
- *Connectors inside `MeetingsPlugin`.* Rejected: connections are app-wide (one Google account for every source, a Settings page of the shell, later dictations), and keeping tokens out of plugin code is a smaller attack surface. Precedent: the shell already owns shared state that plugins only use through ports (`SharedModelInventory`, Keychain, pasteboard).
- *Detection in the same request as the notes.* Rejected: it changes the notes prompt (new gate G run, new prompt versions for both writers) and couples a notes failure to action failure. Cost: with Claude the transcript is sent twice (named in the consent amendment).
- *MSAL, the Google Sign-In SDK or the MCP Swift SDK as dependencies.* Rejected: each is a large package with its own keychain or networking policy; Lintel needs one OAuth 2.0 code flow with PKCE and a loopback redirect (RFC 8252) for all three, and an MCP client limited to `tools/list` and `tools/call` over Streamable HTTP. Own code, no new dependency, fully covered by tests with a fake transport.
- *Free tool choice from any MCP server.* Rejected by owner decision 6 (curated list). Inside the catalogue the owner chose dynamic tool choice (D19): the model sees the tools of catalogued servers the user connected, reduced and capped by code (V1 under "Dynamic cards").
- *One hand-written binding per Zapier or Make action.* Impossible: the actions are the user's own, created in their Zapier or Make account; only a schema-driven card reaches them (D19).

**Market check.** Kept from the competitors: draft-never-sent-without-a-click copy (Fireflies: "Nothing is sent automatically"), a result shown as a link with one-way sync (Fireflies' Jira note), owner matched to an account by name with an "Unassigned" fallback, a per-connection default (project, issue type). Skipped: rule-based automatic routing (both), bulk "push past meetings" (Fireflies), a vendor cloud holding tokens (all eight in B0). Kept per D2 and D19: Zapier and Make as the long tail, but as cards the user approves (their MCP servers) or a webhook the user owns, always after a click; competitors use them only as a "meeting ready" push.

## 📝 Architecture

```mermaid
flowchart LR
    classDef new fill:#e7f3ef,stroke:#2f7d6b;
    classDef changed fill:#fff4dc,stroke:#b07b10;
    meet["MeetingsPlugin: NotesService (changed) → ActionsService, ActionGuard, MeetingActionSource (new)"]:::changed
    kit["LintelKit: ActionSource, ActionItem…, ActionConnectors port, PreviewTab route kinds (new, additive)"]:::new
    notes["NotesPlugin: Actions tab, inbox, hover card, ActionCardView with native and dynamic layouts (new)"]:::changed
    shell["LintelApp: ConnectorHub, Connected apps page, menu bar dot (new/changed)"]:::changed
    conn["LintelConnectors (new library): Connector types, ConnectorRegistry, OAuth+PKCE, MCP client + catalogue, ToolSchemaReducer, ConnectorTransport, token store"]:::new
    prov["LintelProviders: ProviderFeatureID.meetingsActions (changed)"]:::changed
    speech["LintelSpeech: LLMLease; LoopbackPolicy, LoopbackTransport, EndpointProbe moved here from DictationPlugin (step 1.0)"]:::changed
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

Takeaway: the only new target with network code is `LintelConnectors`, and only the composition root depends on it. Meetings produces drafts and stores them; Notes draws them; the shell executes them. The dependency rules of `AGENTS.md` hold: plugins import no plugin and no `LintelApp` (the "My server" writer uses dictation's loopback code only after step 1.0 moves it to `LintelSpeech`); `LintelConnectors` imports only `LintelKit` and system frameworks.

### Components

| Component | Target | New/changed | Responsibility |
|---|---|---|---|
| `ActionsService` | `MeetingsPlugin/Actions/` | new | `@MainActor`; one job at a time; queued by `NotesService` after notes are stored; picks the writer per job like `NotesService.run` (`NotesService.swift:435-440`), the provider's authorization re-read before every process; stores the result; `actions_status` none → running → ok / empty / failed; cancelled and put back by `shutDown()`. |
| `ActionsPrompt` | `MeetingsPlugin/Actions/` | new | Versioned (`actions1`), ported from `scripts/actions-eval/prompt.py` v2 plus per-field source phrases (spike §5, last point); snapshot-tested; the user text carries the meeting date and weekday, the user's speaker label, the language, a 21-day calendar computed by code, the notes' Tasks lines (for linking), the list of **targets the user can act on** (from `connectors.targets`: the native kinds of connected apps only (D16) and the reduced tools of connected catalogue MCP servers (D19, "Dynamic cards"); never a webhook) and the transcript. |
| `ActionGuard` | `MeetingsPlugin/Actions/` | new | Pure. Port of `scripts/actions-eval/guard.py` and `dates.py` (`ActionDateResolver`), in the spirit of `NotesFactGuard`. Rules in "Detection guard". |
| `MeetingInviteReader` | `MeetingsPlugin/Actions/` | new | EventKit read of the event that overlaps the recording, behind `plugins.meetings.useCalendar` (D23); matches a person named in the transcript to one guest (D1). Lives in Meetings, where speaker names F3 uses it too, so the shell never reads a `plugins.meetings.*` key. |
| `LoopbackPolicy`, `LoopbackTransport` (+ `HTTPTransport`), `EndpointProbe` | `LintelSpeech/Loopback/` | moved | From `Sources/DictationPlugin/`, unchanged behaviour, made `public`, so Meetings' "My server" writer can use them (step 1.0). `LintelSpeech` still depends on no repository target; `LintelCore` is ruled out (no network I/O). |
| `ActionMerger` | `MeetingsPlugin/Actions/` | new | Pure. One action per task: merges duplicates of the same kind and owner and keeps the latest deadline, assignee or withdrawal (the spike's main local weakness, §4.4–4.5). |
| `MeetingActionSource` | `MeetingsPlugin/Actions/` | new | The plugin's `ActionSource`: list per meeting, inbox list, edits, approve/dismiss/restore/undo, hold timers on an injected clock, calls `PluginContext.connectors`. |
| `ActionCardView`, `ActionsTabView`, `ActionsInboxView`, `TaskActionPopover` | `NotesPlugin/UI/Actions/` | new | The prototype's card, tab, inbox and hover card; colours only through `LintelBrand` (`NotesUIScanTests`). `ActionCardView` draws any `[ActionField]`: `ActionCardLayout.native(kind)` places the fields as the prototype does (mail, event, Jira, Linear; HubSpot, Salesforce, Slack and Asana from iteration 5), `.dynamic` places schema fields as iteration 5 shows. |
| `ActionFieldEditor` | `NotesPlugin/UI/Actions/` | new | One editor per `ActionValue` case (text, long text, people chips, date, time range, choice, number, switch, text list, unsupported); shared by both layouts, so a dynamic card and a native card edit a date the same way. |
| `SendToAutomationMenu` | `NotesPlugin/UI/Actions/` | new | "Send to <automation>…" on every card (D19): the user's named webhooks; hidden while none exists. |
| `PreviewTab.actions` | `NotesPlugin/UI/Explorer/PreviewNotice.swift` | changed | Fourth tab: Notes · **Actions** · My notes · Transcript (prototype order), with the waiting count. Shown when detection ran or runs (`running`, `ok`, `empty`); **no Actions tab** for a meeting without detection (D15 = A). Whether `failed` and `needsWriter` show the tab, and how, comes from iteration 5. |
| `ExplorerModel` destination `.actionsInbox` | `NotesPlugin/UI/Explorer/` | changed | The sidebar's Actions row opens the inbox (list grouped by meeting + the card on the right). |
| `ConnectorHub` | `LintelApp/Connectors/` | new | Owns `ConnectorRegistry` instances and connections; implements `ActionConnectors`; feeds the Connected apps page. |
| `ConnectedAppsPane` | `LintelApp/Settings/ConnectedApps/` | new | Settings page from the prototype (`screen=apps`). |
| `MenuBarAttention` | `LintelApp/StatusItemController.swift` | changed | ORs the actions dot with the existing update dot (`UpdateBadgeView`); D10. |
| `LintelConnectors` | new library target | new | `Connector` protocol, `ConnectorRegistry`, `ConnectorTransport`, `OAuthPKCEClient` + `LoopbackRedirectListener`, `MCPClient`, `MCPCatalog`, `ToolSchemaReducer` + `ToolArgumentValidator` (D19), `ConnectorTokenStore`, the connectors themselves. No plugin, no `LintelApp`, no `LintelSpeech` import. |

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
    func targets() async throws(ConnectorError) -> [ConnectorTarget] // what detection may propose: a native kind, or one MCP tool
    func fieldSpecs(for target: ConnectorTarget) -> [ActionFieldSpec] // the card's fields, order, required ones (from the schema for a tool)
    func choices(for field: ActionFieldID, query: String) async throws(ConnectorError) -> [ActionChoice]
    func execute(_ draft: ActionDraft) async throws(ConnectorError) -> ConnectorReceipt
}

public struct ConnectorDescriptor: Sendable {
    let id: ConnectorID              // "microsoft", "google", "calendar.mac", "mail.draft", "jira", "jira.dc", "slack",
                                     // "hubspot", "salesforce", "mcp.linear", "mcp.asana", "mcp.zapier", "mcp.make", "webhook"
    let group: ConnectorGroup        // .mailAndCalendar, .workTools (the prototype's two groups); more from iteration 5
    let kinds: Set<ActionKind>       // mail, event, task, record, message, tool (an MCP tool drawn from its schema)
    let layout: ActionCardLayoutID   // .native(kind) for the prototype's cards, .dynamic for schema-drawn tools
    let auth: ConnectorAuth          // .none, .systemPermission(.calendarWriteOnly), .oauthPKCE(OAuthProfile),
                                     // .apiToken(TokenForm), .mcp(MCPServerEntry)
    let hosts: HostAllowlist         // every host this connector may call; checked per request
    let hold: HoldPolicy             // 10 s for mail and Slack; 6 s for events with guests, tickets and records (D6 = B: undo = cancel
                                     // the hold, never a delete); none for an event without guests (Q7 = A: created at once, Undo
                                     // deletes it from Calendar on this Mac); dynamic cards and automations per V3
    let copy: ConnectorCopy          // row title, help line, "via" line, result line, error lines (string keys)
}

public enum ConnectorError: Error, Sendable, Equatable {   // closed; logged as a code, never with text
    case offline, notConnected, signInExpired, forbidden, notFound, rateLimited, timeout
    case needsField(ActionFieldID)          // e.g. Jira requires a component (the prototype's "Errors" state)
    case rejected(httpStatus: Int)          // a 4xx not mapped above
    case serverError(httpStatus: Int)       // 5xx
    case schemaChanged                      // the MCP tool's schema differs from the one the card was drawn from
    case unsupportedField(String)           // a required schema property the card cannot edit (D19, iteration 5)
    case unknownOutcome                     // the call may have reached the app (D14)
    case unsupported                        // the app or edition cannot do this kind (e.g. a Data Center without the field)
}
```

- **MCP apps** are one generic `MCPConnector` built from a `MCPServerEntry` in `MCPCatalog.entries` (server URL, auth server allowlist, client registration mode, and either a `ToolLayout` for named tools (Linear's and Asana's create tools: which schema properties appear, in which order, with which prototype labels, and fixed values) or none (Zapier, Make: every tool is drawn dynamically), and `allowedTools` (V2)). A new curated MCP server = one catalogue line + the owner's approval of the list (decision 6); a layout only when the prototype draws that app's card. Details under "Dynamic cards from MCP tool schemas".
- **Card fields are the connector's**, not the model's: the model fills the fields of the target it picked; code maps them to the API body or the tool's arguments; a property the card does not show is never sent. The card shows exactly what will be sent (prototype: "Linear gets exactly these fields").
- **Failure states are shared:** every `ConnectorError` maps to one of the prototype's card states (table under "UI/UX").
- **One account per connector in v1.** Multiple accounts are "Later".
- **Breadth (D2, D3, D19, 2026-12-09):** HubSpot, Salesforce and Slack are native connectors of this model (Phases 9–10); Zapier and Make reach the long tail through dynamic cards (Phase 6); the webhook is a destination on every card, not a target (Phase 11). No unified-API vendor, nothing local beyond Calendar on this Mac and the mail draft (D18 = C). Each new catalogue entry after v1 still needs the owner's approval.
- **Mail account (D17 = B).** With both Google and Microsoft connected, a mail card's "Sends from …" line is a menu of the two accounts; the choice is stored in the action's `edited_json` as `account` and sent in `ActionDraft.account`. Which account is preselected, and whether an event card's "sends the invitations" line gets the same menu, comes from iteration 5.

### Dynamic cards from MCP tool schemas (D19)

The owner's decision: one universal card drawn from an MCP tool's `inputSchema`, so the actions a user sets up in Zapier or Make (and any later catalogue server without a Lintel layout) become cards. The model picks the tool and its arguments; the card shows the schema's fields to edit; Lintel's code calls the tool after the click. The native cards (Google, Microsoft, Jira, HubSpot, Salesforce, Slack, Linear, Asana) keep their prototype layouts; under the hood they use the same field list and editors.

**Flow.** Connect (MCP authorization, Phase 5) → `tools/list` → `ToolSchemaReducer` turns each tool into a `ConnectorTarget.tool` (server id, tool name, title, reduced schema, fingerprint) → detection offers the targets → the model answers `target: "mcp.zapier/<tool name>"` with an `arguments` object → `ToolArgumentValidator` and `ActionGuard` → the card is drawn from the stored snapshot → approve → hold → `tools/list` checked again → `tools/call`.

**When the tool list is read.** At connect, and before each detection job (cached for 10 minutes). `tools/list` carries no meeting content, only the connection's token.

**Schema → card field** (`ToolSchemaReducer`, pure; a JSON Schema subset):

| Schema property | Card field (`ActionValue`) | Rule |
|---|---|---|
| `string` | `text` or `longText` | the choice between one and several lines, and the length cap shown, from iteration 5; `maxLength` enforced |
| `string` with `enum` | `choice` | only listed values; `default` preselected |
| `string`, `format: date` / `date-time` | `date` / `date` + time | filled only by `ActionDateResolver` from a spoken phrase (guard 6) |
| `string`, `format: email` | `people` | addresses only from the invite's guests or typing (guard 3–4, D1) |
| `string`, `format: uri` | `text` | a link only from the user's own lines or typing (guard 3, V5) |
| `number` / `integer` | `number` | `minimum` / `maximum` enforced; must be said (guard 5) |
| `boolean` | `switch` | `default` or off |
| `array` of `string` / of `enum` | `textList` / multi-`choice` | `maxItems` enforced |
| `const` | fixed, read-only | sent as declared |
| `type: [T, "null"]` (nullable) | as `T` | treated as optional; an empty field is left out, never sent as `null` |
| `enum` of numbers | `choice` | only listed values |
| `pattern` | the base type | not evaluated by Lintel (a server's regular expression could take unbounded time, ReDoS); the server validates, and a refusal is `rejected` |
| `$ref` to the schema's own `$defs` | the referenced type | resolved one level deep; deeper or cyclic references are `unsupported` |
| more than 40 properties | — | the first 40 in schema order (required ones first); the rest are `unsupported` |
| `object`, array of objects, `oneOf` / `anyOf` / `allOf`, a `$ref` outside the schema, `null` only | `unsupported` | an optional one is never sent; a required one makes the card unapprovable (`unsupportedField`) with Copy Text; both looks come from iteration 5 |

Required properties are marked as iteration 5 shows; approve is refused while one is empty. Properties the model left empty stay empty for the user. A long schema (many optional properties) is shown as iteration 5 decides (for example the required and filled fields first, the rest folded); nothing hidden is sent unless the user filled it.

**What reaches the model (V1, technical, vetoable).** For each offered tool: the server's catalogue name, the tool's name, `title`, `description` cut to 300 characters, and the reduced schema (property names, types, enums, required, property descriptions cut to 160 characters), bidi and control characters stripped, inside a fenced data block of the prompt; never the server's `instructions`, prompts or resources. This replaces the first draft's rule "the server's own tool descriptions never reach the model": without them the model cannot tell a Zapier action from another. It is a weaker control (a catalogued server's text, partly written by the user in their Zapier or Make account, enters the prompt); the remaining controls are the curated catalogue, the caps, every field visible on the card, and the click.

**Which tools are offered (V2, revised 2026-12-10 after review B3; technical, vetoable).** MCP tool annotations are untrusted hints (the protocol says clients must not base tool decisions on annotations from untrusted servers, and `destructiveHint` defaults to `true` whenever `readOnlyHint` is false), so **Lintel never uses an annotation to allow a tool or as a safety control**. The allowed set comes from Lintel's catalogue entry (`allowedTools`):
- **`.named([...])`** for a server with a Lintel layout (Linear, Asana): only the create tools Lintel names in step 5.6 are offered; an update, delete or archive tool of that server never is.
- **`.userConfigured`** for Zapier and Make: the actions the user enabled in their own Zapier or Make MCP setup are the allowlist (whether these servers expose only what the user enabled is checked in step 0.3; if they expose more, the rule for them goes back to the owner with the 0.3 results).
- **Narrowing only:** a tool with an explicit `readOnlyHint: true` is left out (it does nothing to approve, and a server that lies here only removes its own tool); `destructiveHint` is not read. A tool whose reduced schema has no supported property is left out.
- The safety of a user-built Zapier or Make action rests on the controls that do not trust the server: the curated catalogue, every sent value on the card, the hold (V3) and the click. "Undo never deletes" (D6) is about what Lintel itself does: Lintel never calls a delete tool of an MCP server. (The one delete Lintel makes is Undo of an event without guests in Calendar on this Mac, through EventKit, Q7 = A.)

Caps: at most 40 tools per server and about 6,000 tokens of tool text per request; beyond that the server's later tools are left out and Connected apps says how many (copy from iteration 5). Whether the user can switch single tools off in Connected apps is shown in iteration 5.

**Validation and guard.** `ToolArgumentValidator` drops properties the schema does not have and empties a value of the wrong type, outside an enum or range, or too long (never coerces it). `ActionGuard` applies rules 1–9 to every string and number the model filled, as on native cards.

**Native layouts and schema change.** A `ToolLayout` (Linear, Asana) stores the property names it expects. When `tools/list` shows its tool without one of them, or with a new required property, the tool is not offered and a waiting card gets `schemaChanged` until the layout is updated. Whether such a tool should instead fall back to the dynamic layout is a question for iteration 5.

**Server text on the card.** A tool's `title` and `description` are the server's words (a Zapier action may call itself "Create Jira ticket"). The "via" line always names the catalogue server in Lintel's own words. The tool title is shown as quoted data and never names the result button. The look is a question for iteration 5.

**Snapshot and schema change.** The reduced schema and its SHA-256 fingerprint are stored with the action (`proposed_json.schema`, `meeting_action.schema_fingerprint`), so opening a card needs no network. When the hold ends, `tools/list` is read again: a different fingerprint → `schemaChanged`, a missing tool → `notFound`; nothing is sent in either case.

**Execution.** `tools/call` with exactly the values on the card plus `const` values. A result with `isError: true` is `rejected`; the server's text is never shown or logged (it may echo content). The result line and its link come from iteration 5. A link in the result is server text: it is shown as text and opened only when its host is in the entry's allowlist.

**Hold (V3, proposal for iteration 5).** Lintel cannot know what a Zapier or Make action does (it may email people), so the author proposes the 10 s hold of mail for every dynamic card. The hold length and the toast's words are shown in iteration 5 and settled by its acceptance.

**Checked in step 0.3, before iteration 5 is accepted (moved from step 6.1 after review B3):** the Zapier and Make MCP server URLs and their authorization (OAuth, or a personal secret URL kept in the Keychain like a webhook URL), which shapes the connect screens of iteration 5; a real `tools/list` of a test account; whether the servers expose only the actions the user enabled (V2); whether a tool takes a free-text argument that the vendor's own AI interprets, in which case the card cannot show exactly what will happen. **If one does, how the dynamic card shows it is a question for the owner, asked with the 0.3 results.** Also the annotations the tools carry, rate limits and the per-task cost on the user's plan.

**Tool text goes to the actions writer (V4).** With Claude as the writer the tool names, titles, descriptions and schemas go to Anthropic with the transcript (consent point 1).

### Detection

- **Trigger.** `NotesService.conclude` (`NotesService.swift:601`) gets a new dependency hook `notesStored(meetingID, origin)` called after `store.finishNotes` returned `.stored` with `ok` or `partial` (not `.storedStale`, which re-runs the notes first; not `.discarded`). `ActionsService.enqueue` then checks: actions not yet detected for this meeting (`actions_status = 'none'`), the meeting live (not trashed), the switch (D4), and that `MeetingNoteSource`'s owner is active. "Regenerate notes" does not re-run detection (cards may already be approved). A restart forgets queued jobs; `ActionsRecovery` turns `running` into `none` at `library.open()` so the next notes store or a launch pass (meetings `ready` with notes and `actions_status = 'none'` from the last 24 h) queues it again.
- **Writer (D8).** `ActionsWriterPolicy` (pure) picks per job:
  - notes written by Claude (`notes_provider = 'claude-code'`) → Claude through `ProviderRunner.run` with `feature: .meetingsActions`, lane `background`, the notes' model alias;
  - notes written on this Mac and the **actions model** (the winner of step 0.2, "30B class or better") installed and fitting this Mac's memory → that model through `LLMLease` (`background`); the 4B is never used for actions;
  - **notes written on this Mac, the Mac can run the actions model (the memory floor of step 0.2) but has not downloaded it (R1)** → the offer comes first: **Download (<size>)**, with Claude and My server as the alternatives. Nothing downloads without the click (like the notes model). Meetings of this session left at `needsWriter` are queued once the model is installed (the notes model's watch pattern, `modelWatchInterval`);
  - otherwise the user's choice in `plugins.meetings.actionsWriter` (`claude` or `server`), set from the alert below; with no choice, no detection runs (`actions_status = 'needsWriter'`) and the pill ends as today ("Saved · Open").
  - **The alert** (copy and placement from iteration 5) offers, on a Mac too weak for the actions model, "Use Claude" (choosing it is consent for actions only; the notes stay on this Mac; the sentence of D11 is in the alert) and "Use my server" (the address field and its probe as in dictation's "My server", this Mac only (D22 = A, `LoopbackPolicy`); quality is the user's risk, said in the alert); on a capable Mac without the model the download comes first (R1). **Whether the alert has a third option such as "Not now", and when it appears, are questions for iteration 5 (R1).**
  - "Write on This Mac" for one meeting follows the same policy for that meeting. When the job starts and its writer is missing (the model was removed, no server or CLI was chosen), `actions_status` becomes `needsWriter`; when the server or CLI does not answer, `failed`. The job never switches to another writer by itself.
- **Authorization** (`ActionsAuthorization`, read before every process like `ProviderNotesGenerator.swift:63-68`): denied when the writer the policy gives now is not the one the job was made for (provider, `actionsWriter` or the server address changed), when the switch is off (D4), or when the meeting was trashed.
- **Local context.** The notes track uses 8192 tokens (`LlamaRuntime(contextLength: 8192)`); a 30-minute meeting was about 15k tokens in the spike. Step 1.5 measures, on the actions model chosen in step 0.2, two variants on the spike corpus padded to meeting length: (a) windows of the utterance list that fit 8192 with the full Tasks list in every window, merged by `ActionMerger`; (b) one request at 16384 when the Mac's memory allows (a different lease key, so the notes model reloads once). The variant with the better "every field right" at an equal trap count wins; the choice and the numbers go into `docs/perf.md`.
- **Output.** Per action: `type` (`mail`, `event`, `task`, `record`, `message`, `tool`), `target` (one of the listed targets; for a tool `<server id>/<tool name>`), `quote`, `speaker`, `title`, the target's fields (for a tool an `arguments` object keyed by schema property), a source phrase per field (`date_phrase`, `time_phrase`, the words naming each person), `condition`, `task` (the 1-based index of the notes' task it belongs to, or none).

### Detection guard (`ActionGuard`, pure)

Design requirements carried from the spike (§7, points 1–6) and the brainstorm:

1. **Quote:** a verbatim part of one utterance (case, diacritics and punctuation folded like `NotesFactGuard`), else the proposal is dropped. The speaker shown is that line's speaker, never the model's claim.
2. **Speaker role:** `self` (the line's speaker `is_self`), `other` (a resolved speaker who is not the user) or `unsure` (no speaker id, or a generic label such as "Speaker 2"/"Mówca 2" on a channel with more than one voice). `unsure` gives the "Who will do it?" card with the user, the named speakers of that channel (at most two) and "No one, dismiss".
3. **Other speaker:** when the role is `other`, every email address and link that appears only in another speaker's words is removed from the fields (the prototype's a4: **To** stays empty, the hint "She said an address. Type it here if it's right." is shown; no attachment is ever added). **Addresses come only from the meeting invite's guests or the user typing them (D1 = D):** an address said in the meeting, by anyone, the user included, is never put in a field. A link comes only from the user's own lines or the user typing it (**V5**: D1 does not cover links; technical, vetoable).
4. **Persons:** named in the transcript (any grammatical case, the spike's matcher); an address only from the meeting invite's guests (D1 = D, matched by name, a unique match only) or typed by the user; the assignee of a ticket is the line's speaker when the promise is theirs, else the person named.
5. **Numbers:** a number in the title or text must be said (digits or words, `NotesNumberForms`).
6. **Dates and times:** computed by `ActionDateResolver` from the field's phrase; an ambiguous phrase (two readings) leaves the field empty for the user to choose; the model's own date is never used. A time must come from its `time_phrase` in the transcript (no two-line window: spike §5).
7. **Later changes:** `ActionMerger` keeps one action per (kind, owner, normalised title) with the latest phrase; a withdrawn promise ("…jednak wyśle dział obsługi, nie ja") removes the action when its quote is later than the promise.
8. **Text hygiene:** bidi and control characters stripped (`MarkdownText.strippingBidiAndControls`); no Markdown rendered on the card; no link is active; length caps per field.
9. **Nothing about the source is added** to the email, event or ticket (Q6).

### Execution, hold and undo

- **Approve** validates required fields (empty **To** → "Add who gets this email."; unsure speaker not chosen → "Choose who will do it."; Jira component missing → the field turns red), then:
  - **Mail through a Google or Microsoft account** (the MCP mail connector is Later, R3): state `holding` for 10 s with "Sending in N s · Undo" (Q7), then `running` → `done` or a failure. The hold timer runs in `MeetingActionSource` on an injected clock. Quitting Lintel during the hold cancels the send; the card is `ready` again on the next launch (nothing leaves).
  - **Event with guests, ticket, CRM record and follow-up task (D6 = B):** state `holding` for 6 s with the prototype's toast ("Added to Calendar · Undo", "Created in Jira · Undo", …; CRM toasts from iteration 5), then created. Undo during the hold cancels; **Undo never deletes anything these created.** The toast's words stay the prototype's; only the timing changes.
  - **Event without guests (follows from Q7 = A and question D6, which covered only events with guests and tickets):** created in Calendar on this Mac at once, toast "Added to Calendar · Undo" for 6 s; Undo deletes that event through EventKit (the event id from the receipt). This is the only Undo that deletes, and only an event no one else was invited to.
  - **Slack message (D21 = A):** held 10 s like mail.
  - **Dynamic MCP card and "Send to <automation>…":** held as iteration 5 settles (V3: the author proposes 10 s, because Lintel cannot know what the action or the automation does).
  - **"Save to <CRM>…" (R2):** a fixed button in the meeting's Actions tab while HubSpot or Salesforce is connected (D16). It is not a model proposal: it opens a card with no quote and no speaker, whose fields are the record picker (contact, company or deal) and **the notes' summary as a visible, editable long-text field**; what is on the card is what is sent. It is stored as an action with `origin = 'manual'` and approved like a CRM record (6 s hold). The button's place and words and the card's look come from iteration 5. **What R2 does not settle, asked in iteration 5 (step 0.1):** whether and where the button appears for a meeting that has no Actions tab (D15 = A: recorded before the feature, detection off (D4), notes failed); whether a manual card counts in the inbox, the waiting count, the pill and the menu bar dot; what the summary field holds when the notes have no Summary paragraph. The follow-up task and the Slack message stay model proposals with their quote, and the prompt never offers "log the meeting" as a target.
  - **Send to <automation>… (D19, D20 = B):** available on every card that is `ready` or `needsYou` and while at least one webhook exists; the user picks a webhook, required fields are checked as for approve, the hold runs, then one `POST` (payload under "Network and secrets"). The card's own app is not called; the action becomes `done` with the result line from iteration 5.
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
| Microsoft 365 | `login.microsoftonline.com` (token endpoint, authority `common`), `graph.microsoft.com` | `POST /me/sendMail` (the email), `POST /me/events` (the event; Graph sends invitations to attendees at once and this cannot be configured), `GET /me` (the address shown in "Sends from"), calendar list for the Calendar field | after the click and the hold, connect, refresh | OAuth 2.0 code flow + PKCE, public client, redirect `http://localhost:<port>`; delegated `Mail.Send`, `Calendars.ReadWrite`, `User.Read`, `offline_access` (no admin consent for these, research B1) |
| Google | `oauth2.googleapis.com` (token, revoke), `gmail.googleapis.com`, `www.googleapis.com` (Calendar v3), `openidconnect.googleapis.com` | `users.messages.send` (the email), `events.insert` with `sendUpdates=all` (the event), the user's address | after the click (and the hold), connect, refresh, disconnect (revoke) | OAuth 2.0 code flow + PKCE, desktop client, loopback `http://127.0.0.1:<port>`; `gmail.send` (sensitive), `calendar.events.owned` (to confirm in the Cloud Console scope picker), `openid email`; the Calendar field's list of calendars may need a read scope: checked in step 3.1, else the event goes to the primary calendar |
| Jira Cloud (D12) | `<site>.atlassian.net` only (the site the user typed, `https`, host validated) | `POST /rest/api/3/issue` (project, type, summary, assignee account id, due date, component, description as ADF), create metadata and assignable-user search for the pickers | after the click, the pickers, connect (one `GET /rest/api/3/myself` check) | email + API token (Basic), typed by the user in the connect sheet (D5) |
| Linear (MCP) | the catalogue's server URL and the authorization server it advertises; any other discovered host is refused | `tools/list` (targets and the schema check), `tools/call` of the create tool with the card's fields only | connect, before detection (cached 10 min, no content), after the click and the hold | OAuth 2.1 per MCP authorization (pre-registration if the vendor offers it, else Client ID Metadata Document, else dynamic registration with `application_type: "native"`), PKCE, loopback redirect |
| Asana (MCP) | as Linear | as Linear | as Linear | as Linear; Asana requires a pre-registered app with an exact redirect URL (B0): a fixed loopback port is registered by the owner, checked in step 5.6 |
| Zapier, Make (MCP, D19) | the catalogue's server host and its advertised authorization host (checked in step 0.3); any other host refused | `tools/list`; `tools/call` of the tool the card names with the card's values only | as Linear | OAuth per MCP authorization, or a personal server URL kept in the Keychain as a secret (step 0.3) |
| Jira Data Center / Server (D12 = B) | the one host the user typed (`https` only; a company CA is trusted through the system keychain, no "ignore certificate" switch) | `POST /rest/api/2/issue` (Data Center has no ADF: the description is plain wiki text built in code), create metadata, user search by name, `GET /rest/api/2/myself` | after the click (and the 6 s hold), the pickers, connect | personal access token (`Authorization: Bearer`), typed in the connect sheet |
| Calendar invite of this meeting (D1 = D) | none (EventKit, local, read) | — (reads the guests' names and addresses of the event that overlaps the recording, `EKParticipant`, never the notes or description) | when a card needs an address, only while the opt-in is on (D23) | system permission: full calendar access (read), opt-in |
| HubSpot (D3 = C, D21) | `api.hubapi.com`, `app.hubspot.com` (OAuth), or its official remote MCP server if step 10.1 picks MCP | log the meeting as a note from the "Save to <CRM>…" card (R2: the notes' summary as a visible field the user may edit) and create a follow-up task (a model proposal with its quote), associated with a contact, company or deal (D21 = A); search those records by name for the pickers | after the click (and the hold), connect | OAuth 2.0 + PKCE (public app registered by the owner) |
| Salesforce (D3 = C, D21) | `login.salesforce.com` / `test.salesforce.com` and the org's `*.my.salesforce.com` returned by the token response only | log the meeting from the "Save to <CRM>…" card (R2: a completed Task or note with the summary field as its body; the object chosen in step 10.1) and create a follow-up Task (a model proposal), linked to a Contact, Account or Opportunity (D21 = A); SOQL search by name for the pickers | as HubSpot | OAuth 2.0 + PKCE through a connected app (owner prerequisite; many orgs must allow it) |
| Slack (D3 = C, D21) | `slack.com` (OAuth, Web API), or its official remote MCP server if step 9.1 picks MCP | `chat.postMessage` as the user (user token) to a channel or a person; `conversations.list` / `users.list` for the pickers | after the click and the 10 s hold, connect | OAuth 2.0 (user scopes `chat:write`, `channels:read`, `users:read`; Slack's PKCE for desktop apps to be confirmed in step 9.1) |
| Webhook (D2 = C, D19, D20 = B) | the HTTPS URL the user pasted for that webhook, that host only | `POST` of JSON (`{"v":1, "action": {kind, title, fields}, "meeting": {title, date}, "source": {quote, speaker}}`): the card's fields, the meeting's title and date, the quote and the speaker's name; **never the transcript or the notes**; plus, when the user set a secret, `X-Lintel-Timestamp` (Unix seconds) and `X-Lintel-Signature` (`sha256=` + hex HMAC-SHA256 with the secret over the bytes `<timestamp>.<body>`, so a receiver can refuse a replay); a manual card (R2) has no quote, so its payload has no `source` | after "Send to <automation>…" and the hold | the URL itself is a secret (Zapier/Make URLs are bearer links): stored in the Keychain, shown masked |
| My server for actions (D8, D22 = A) | `127.0.0.1` only (`LoopbackPolicy`, `LoopbackTransport`, moved to `LintelSpeech` in step 1.0) | the actions request (as the Claude request) | each detection job | none, or the server's own key |

**Transport (`ConnectorTransport`).** An ephemeral `URLSession` per connector (the loopback "My server" uses `LoopbackTransport`, moved from `DictationPlugin` to `LintelSpeech` in step 1.0 so Meetings can use it without importing a plugin): no cookies, no URL cache, no credential storage; redirects refused (a 3xx is a failure); the system proxy is respected (company networks); every request's host must be in the connector's `HostAllowlist` (an MCP server's discovered authorization URLs too); request and response size limits (2 MB out, 1 MB in); a 15 s timeout per call. TLS uses the system defaults (no pinning: providers rotate certificates). The only file that creates a `URLSession` for connectors; a source scan test keeps it so, like `ProviderProcess` for processes.

**OAuth (`OAuthPKCEClient`).** Authorization code flow with PKCE (S256), `state` checked, the system browser opened with `NSWorkspace` (not an embedded web view), a `LoopbackRedirectListener` (Network framework) bound to `127.0.0.1` and `::1` on an ephemeral port (Microsoft's registered redirect is `http://localhost`, which a browser may resolve to either address; step 3.1 checks it) (a fixed port only where the app requires an exact redirect), accepting exactly one `GET /callback` within 5 minutes and answering with a static local page without external resources. The client IDs are public (desktop apps are public clients; no client secret ships) and are registered by the owner (see "Owner prerequisites").

**Tokens (`ConnectorTokenStore`).** Keychain generic passwords through the `KeychainClient` port, service `com.lintelapp.connectors`, account `<connector id>` (one account per connector in v1). The value is a versioned JSON (`{"v":1,"refresh":…,"access":…,"expiresAt":…,"scopes":[…],"account":"<address>"}`); for Jira the API token and email; for MCP the token set and the registration (client id). Access tokens are kept in memory and refreshed on expiry or a 401; a rotated refresh token is written at once. `KeychainClient` gets an additive `updateGenericPassword` (default: delete then add; the system client uses `SecItemUpdate`). Keychain errors other than `errSecItemNotFound` leave the connection in `expired`/`notConnected` and delete nothing (the same rule as `EncryptedDatabaseOpener`).

**Revoking consent.**
- *Disconnect* (Connected apps): Google tokens are revoked at `oauth2.googleapis.com/revoke`, an MCP server's tokens through its revocation endpoint when it advertises one; Microsoft public clients have no revoke call, so Lintel deletes its tokens and the help text says where the user can remove the app's access (account settings); Jira: the token is deleted locally and the user can revoke it in their Atlassian account. Then the Keychain item is deleted. Cards that needed the connector show "<App> isn't connected" and keep the draft.
- *Choosing "This Mac" for notes* ends future Claude detection; jobs already queued are refused by the authorization.
- *The detection switch* (D4) stops future detection; existing cards stay.
- *Erase Data* of Meetings deletes every action with the meetings; *Delete everything* in Privacy & data (settings-ia-v2) also disconnects every connector.

**Logs.** Closed codes only (`ConnectorLogCode`, `ActionsLogCode`): connector id, kind, state transitions, HTTP status class, durations, counts. Never: field values, addresses, names, titles, quotes, transcript or notes text, URLs with a query or path that names a project or person, server error bodies (they may echo content), tokens, the Jira site name. `NotesLogging`'s rule for hashed keys is reused for action keys.

**Offline.** No queue and no automatic retry: a call that finds no connection fails fast with `offline` and the card shows the prototype's "No internet connection · The email is kept here. Send it when you're back online." with **Try Again**. Connect and refresh fail the same way; a connection is never marked expired because the network was down. Detection with the built-in model works offline; with Claude it fails like a notes job and leaves `actions_status = 'failed'` (the pill ends as "Ready" with the count of what exists).

## 📝 Consent and the ADR 0011 amendment (draft: the ADR text is written in step 1.7; the notice text changes only with the release gate flip, step 2.10)

ADR 0011 (amendment of 2026-11-20) says the choice of the provider is the consent and that "whether a future feature inherits the choice is decided by the spec of that feature". This spec records the owner's brainstorm decision 10: **the Claude choice for notes also covers action detection.** Draft of the amendment "Post-meeting actions (2026-12-09)":

1. `ProviderFeatureID.meetingsActions` (`"meetings.actions"`) is a new consumer of `ProviderRunner`. It sends what the notes request sends (the transcript with speaker names, the approved dictionary terms of ADR 0013) plus the notes' Tasks lines, the meeting date, the list of the user's connected targets by type (for example "jira", "mcp.linear"; never an account address, site name, webhook or token) and, for connected catalogue MCP servers, the reduced tools offered to detection (name, title, cut description and schema; D19, V1, V4), on the `background` lane, with an authorization closure that re-reads the notes provider and the detection switch before every process.
2. The provider notice gets the purpose (D11): EN "…leave this Mac and go to **%@** to write notes and find actions. Choosing this provider is your consent." PL "…opuszczają tego Maca i trafiają do **%@**, żeby napisać notatki i znaleźć akcje. Wybór tego dostawcy oznacza Twoją zgodę." `IsolationConsentUIScanTests` keeps tying the marker to the provider-choice UI. The string changes in the same PR that flips `ActionsReleaseGate` (step 2.10), never while the feature is invisible.
3. **What this weakens (accepted risk, named, no mitigation proposed):** once the release gate is on (never before: while it is off no action job is queued and no process starts), a user who chose Claude before the update starts sending the transcript a second time per meeting, for detection, with no new question (the same pattern as ADR 0013's vocabulary terms). Since D19 the request also carries the tool text of the user's connected Zapier, Make, Linear or Asana servers (named, accepted with D19). The CLI still loads no MCP and no tools (isolation flags unchanged); detection asks Claude for JSON only, and Lintel's code, not Claude, calls the tool after the click.
4. **Execution is not a provider matter.** Sending to Google, Microsoft, Atlassian, HubSpot, Salesforce, Slack, Linear, Asana, Zapier, Make or a webhook happens only after the user's click on a card and only to an app the user connected. Connecting an app is its own act (the OAuth consent screen, the token sheet or pasting a webhook URL).
5. **Claude for actions only (D8).** On a Mac where no local model is good enough for actions, the user may choose Claude for actions while the notes stay on this Mac. Choosing it in the alert is the consent; the alert carries the D11 sentence. The authorization re-reads `plugins.meetings.actionsWriter`.
6. **The user's own server (D8, D22 = A).** The request goes to a loopback address on this Mac only; it never leaves this Mac. Quality is the user's risk, said in the alert.
7. **Webhook (D2 = C, D20 = B).** A new egress target accepted by the owner on 2026-12-09: after "Send to <automation>…" the card's fields, the meeting's title and date, **the quote and the speaker's name** go to the URL the user pasted; never the transcript or the notes. This is the one place where something about the source leaves with an action (Q6 still holds for the email, event, ticket, record, message and tool call). What the user's automation does next is outside Lintel; the add-webhook sheet says what leaves (copy from iteration 5).

## 📝 Data Model

All new data lives in the existing encrypted `Plugins/meetings/meetings.sqlite` (SQLCipher, key `com.lintelapp.meetings`); nothing new is unencrypted. One additive migration, registered after every released one:

**`v6-actions`** (main already has `v5-speaker-names`, #352)

```sql
ALTER TABLE meeting ADD COLUMN actions_status TEXT NOT NULL DEFAULT 'none';  -- none | needsWriter | running | ok | empty | failed
ALTER TABLE meeting ADD COLUMN actions_writer TEXT;          -- 'thisMac:<model id>' | 'cli:claude-code/<model>' | 'server:<model>'
ALTER TABLE meeting ADD COLUMN actions_prompt_version TEXT;  -- 'actions1'
ALTER TABLE meeting ADD COLUMN actions_seen_at REAL;         -- the actions were opened (clears the menu bar dot, Q15)
CREATE TABLE meeting_action (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    uuid TEXT NOT NULL UNIQUE,                 -- ActionKey id: "meetings:<uuid>"
    meeting_id INTEGER NOT NULL REFERENCES meeting(id) ON DELETE CASCADE,
    ordinal INTEGER NOT NULL,                  -- order on the card list
    kind TEXT NOT NULL,                        -- mail | event | task | record | message | tool (open set)
    connector TEXT NOT NULL,                   -- ConnectorID raw value
    tool_name TEXT,                            -- the MCP tool for kind = tool (D19); NULL otherwise
    schema_fingerprint TEXT,                   -- SHA-256 of the reduced schema the card was drawn from (D19)
    origin TEXT NOT NULL DEFAULT 'detected',   -- detected | manual (the "Save to <CRM>…" card, R2)
    state TEXT NOT NULL,                       -- ready | needsYou | holding | running | done | dismissed | failed | unknownOutcome
    failure TEXT,                              -- ConnectorError code, never text
    title TEXT NOT NULL,
    quote TEXT,                                -- NULL only for origin = 'manual'
    quote_segment_id INTEGER REFERENCES meeting_segment(id) ON DELETE SET NULL,
    speaker_id INTEGER REFERENCES meeting_speaker(id) ON DELETE SET NULL,
    speaker_role TEXT,                         -- self | other | unsure; NULL only for origin = 'manual'
    chosen_owner TEXT,                         -- the answer to "Who will do it?" (speaker id or 'self')
    task_ordinal INTEGER, task_hash TEXT,      -- link to the notes' Tasks line (hover card), checked on read
    proposed_json TEXT NOT NULL,               -- versioned fields as detected and guarded
    edited_json TEXT,                          -- the user's edits over proposed_json; NULL = not edited ("Edited" mark)
    flags_json TEXT NOT NULL DEFAULT '{}',     -- guard flags: otherSpeakerAddress, ambiguousDate, conditional…
    receipt_json TEXT,                         -- remote id, link, time, or the webhook's id for "Send to <automation>"; no content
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
- **Settings keys (planned):** `plugins.meetings.actionsEnabled` (Bool, default `true`, D4), `plugins.meetings.actionsWriter` (String: `notes` default, `claude`, `server`; D8), `plugins.meetings.actionsServerURL` (String, loopback only, D22 = A), `plugins.meetings.actionsModel` (String, the local actions model id from step 0.2), `plugins.meetings.actionsInboxDays` (Int, default 7, D9; choices from iteration 5), and `plugins.meetings.useCalendar` (Bool, default `false`, D23 = A: "Use my calendar for meetings", read by action guests and by speaker names F3, which then uses it instead of the `namesFromCalendar` key its spec planned; neither is in code on `69457473`). The mail account of D17 = B is chosen per card, so no app-wide key. DEBUG-only QA keys (not a contract): `plugins.meetings.qaActions`, `plugins.meetings.qaActionsAccount`, `plugins.meetings.qaActionsWriter`, `app.connectors.qaFake`.
- **Keychain items** under `com.lintelapp.connectors`: one per connector account and one per webhook (`webhook:<uuid>`, the URL and the optional secret).
- **Entitlements and Info.plist (BC §4):** `com.apple.security.personal-information.calendars` with `NSCalendarsWriteOnlyAccessUsageDescription` (Phase 2) and `NSCalendarsFullAccessUsageDescription` (D1 = D, the invite's guests; shared with speaker names F3 behind one switch, D23 = A). No Reminders usage string (D18 = C). No Contacts entitlement (D1 = D). No sandbox change; no network entitlement is needed outside the App Sandbox.

## 📝 API Contracts

### `LintelKit` (protected, additive, every addition with a default)

New file `Sources/LintelKit/ActionContract.swift` (planned):

| Addition | Shape | Default |
|---|---|---|
| `ActionKey` | `RawRepresentable` `"<plugin id>:<id>"`, like `NoteKey` | — |
| `ActionKind` | open set (`mail`, `event`, `task`, `record`, `message`, `tool`), `String` raw values | — |
| `ActionState` | closed: `ready`, `needsYou`, `holding(until:)`, `running`, `done(ActionReceiptSummary)`, `dismissed`, `failed(ActionFailure)`, `unknownOutcome`, `notConnected`, `signInExpired` | — |
| `ActionItem` | key, `noteKey`, kind, `origin` (`detected`, `manual`: R2), `connectorID`, title, `quote?` and `speaker: ActionSpeaker?` (both `nil` only for a manual card) (name, role `self`/`other`/`unsure`, candidates), `fields: [ActionField]`, `layout: ActionCardLayout` (`native(ActionKind)` or `dynamic(toolTitle:)`), `viaLine` (string key + argument), `accountChoices: [ActionAccount]` (two or more → the "Sends from" menu, D17 = B), state, `isEdited`, `taskRef: ActionTaskRef?`, `createdAt` | — |
| `ActionField` / `ActionValue` | id, label (a string key for native fields, the schema's title or name as verbatim text for dynamic ones), value (`text`, `longText`, `people([ActionPerson])`, `date`, `timeRange`, `choice(ActionChoice)`, `choices([ActionChoice])`, `number`, `toggle`, `textList`, `unsupported(reason)`, `empty`), `isRequired`, `isEditable`, `hint` key, `constraints` (max length, range, max items) | — |
| `ActionSource` | `pluginID`; `actions(for: NoteKey) async throws -> [ActionItem]`; `inbox(after:limit:) async throws -> [ActionItem]`; `waitingCount() async -> Int`; `changes() -> AsyncStream<Void>`; `edit(_:field:value:)`; `chooseOwner(_:_:)`; `approve(_:) async throws -> ActionState`; `undo(_:)`; `dismiss(_:)`; `restore(_:)`; `openAsDraft(_:)`; `copyText(_:)`; `chooseAccount(_:_:)` (D17); `sendToAutomation(_:webhook:) async throws -> ActionState` (D19); `crmLogCard(for: NoteKey, connector:) async throws -> ActionItem` (R2: makes the "Save to <CRM>…" card with the notes' summary); `choices(_:field:query:)`; `markSeen(_ noteKey:)`; `detectionStatus(for: NoteKey) -> ActionDetectionStatus` (`none`, `finding`, `ready(count)`, `empty`, `failed`); `detectorName` ("This Mac" / "Claude", for the Connected apps footer) | — |
| `LintelPlugin.actionSources` | `[any ActionSource]` (declared in the protocol body) | `[]` |
| `PluginContext.actionSources` | `() -> [any ActionSource]` (active plugins only, mismatched ids dropped, like `activeNoteSources`) | `{ [] }` |
| `ActionDraft` | kind, connector, target (native kind, or tool name + schema fingerprint), field values, `account` (D17); the meeting's title and date, the quote and the speaker **only** in a draft for `sendToAutomation` (D20 = B; Q6: no other connector gets anything about the source) | — |
| `ActionConnectors` (port) | `targets() async -> [ActionTarget]`; `fieldSpecs(kind:connector:)`; `choices(connector:field:query:)`; `execute(_ draft: ActionDraft) async -> ActionExecution` (receipt or `ActionFailure`); `status(of:) async -> ConnectionStatusSummary`; `changes() -> AsyncStream<Void>`; `openDraft(_:)`; `automations() async -> [ActionAutomation]` (the named webhooks: id and name only, never the URL) and `sendToAutomation(_ draft: ActionDraft, automation:) async -> ActionExecution` (D19, D20) | `NoConnectors`: no targets, no automations; `execute` and `sendToAutomation` → `.notConnected` |
| `PluginContext.connectors` | `any ActionConnectors` | `NoConnectors()` |
| `PluginContext.setMenuBarAttention` | `(MenuBarAttention) -> Void` (`none`, `actionsWaiting`) | does nothing |
| `WorkspaceRoute.Kind.showActions` + `WorkspaceRoute.showActions(_ key: ActionKey?)` | opens the inbox (with the card when a key is given) | route value only |
| `KeychainClient.updateGenericPassword` | additive requirement | delete then add |

**Open and closed sets (BC §1).** `ActionKind` is open (`String` raw values; an unknown kind is drawn with the dynamic layout or not at all). `ActionValue` has the case `unsupported(reason)`, which every reader uses for a field type it does not know, so a field type added later is additive. `ActionState` is closed: a new case later is a breaking change, so step 1.1 starts only after iteration 5 is accepted (owner prerequisite 6) and its states are known. `ActionOrigin` (`detected`, `manual`), `ActionSpeaker.role`, `ActionDetectionStatus` and `MenuBarAttention` are closed, designed with iteration 5 like `ActionState`. Guest matching (D1) is not part of the port: it lives in `MeetingInviteReader` in Meetings.

Defaults are tested in `LintelKitTests/ActionContractTests` (every plugin compiles without conforming; a context without a host has no sources, no connectors and a no-op attention).

### `LintelProviders` (in-tree, not protected)

`ProviderFeatureID.meetingsActions = "meetings.actions"`. The log code set is unchanged. `SourceScanTests` already allows `MeetingsPlugin`.

### `LintelConnectors` (in-tree, not protected)

`SourceScanTests` for the new target: imports only `LintelKit` and system frameworks; only `LintelApp`, `LintelAppTests` and `LintelConnectorsTests` depend on it; `ConnectorTransport.swift` is the only file that creates a `URLSession`; `OAuthPKCEClient` is the only file that opens a browser; no `fatalError`, `try!` or force unwrap; no logger call takes a non-`public` interpolation of a field value.

## 📝 UI/UX

Prototype: `.ai/prototypes/lintel-actions/` (iteration 4, `index.html` + `actions.js` + `README.md`), accepted by the owner on 2026-11-26 and re-confirmed on 2026-12-09. Accepted scope: the four screens and six states below, in light and dark, EN and PL. Strings come from `actions.js` `COPY.en` / `COPY.pl` word for word (new String Catalog keys with the prefix `actions.`; Polish verbs never assume the user's gender). After a phase's gallery contact sheet is approved, the SwiftUI gallery is the source of truth (owner decision 2026-11-23); the HTML only seeds it. Everything iteration 4 does not show is designed first in **iteration 5** (D5 = A, step 0.1, which lists the scope) and accepted by the owner before any code; its rows are added to the table below in that PR.

### Every screen and state of the prototype

| Prototype (`screen` / `state` / other) | What it shows | Built as | Gallery scene |
|---|---|---|---|
| `note`, tab Notes, any state | Meeting note opens on Notes (Q4); tasks with an action carry a small icon (mail, calendar, ticket; a check when done; amber while it needs the user); the hint "Point at a task to see the action Lintel prepared." is the task row's help text | `NotePreviewView` + `TaskActionMark` | `actions.notes-tab` (ready, done) |
| `note` + `pop=a1..a5` | Hover card after ~450 ms, or on Tab focus: type icon, title, "Email"/"Calendar"/"Jira ticket"/"Linear issue", status, key lines (To/Subject/first line; When/Guests; Project/Assignee/Due/Summary; Team/Priority), the guard or unsure note, **Show in Actions**; Esc closes; stays while the pointer is on it | `TaskActionPopover` (VoiceOver: the task's custom action "Show action") | `actions.hover` (mail, event, jira, guard, unsure) |
| `note`, tab Actions, `state=ready` | Header "5 actions · 2 need you" + "Check each one, then approve it."; rows (type icon, title, sub line, status Ready/Needs you, "Edited"); one open card: evidence ("You:" + quote + Show in Transcript), notices, the form, the "via" line, buttons (primary named by the result, Open as Draft for mail, Dismiss, ⌘↩ approve · ⌘⌫ dismiss); footer "Nothing is sent, booked or created until you click." | `ActionsTabView` + `ActionCardView` | `actions.tab.ready` (acct, mcp, nomail) |
| card a1 (mail, self) | To chips, Subject, Message; "Sends from anna.nowak@… (Google)." / "No mail account is connected, so this opens as a draft in your mail app. Connect Google or Microsoft ›"; Send → 10 s "Sending in N s · Undo". The prototype's "Sends through your mail connector, as you." variant is Later (R3) | `ActionCardView` mail form | `actions.card.mail` (acct, nomail, holding) |
| card a2 (event with guests) | Title, When (date + time pickers), Guests chips, Where, Description, Calendar; "Google sends the invitations from your account." / "No Google or Microsoft account: … Replies won't update the event."; button "Add and Invite 2 People" / "Add and Draft Invitation". The "Through your calendar connector…" variant is Later (R3) | event form | `actions.card.event-guests` (acct, nomail) |
| card s2 (event, mine) | No guests: "Goes to Calendar on this Mac. No one else is invited."; "Add to Calendar" | event form | `actions.card.event-mine` |
| card a3 (Jira) | Project + Type, Summary, Assignee + Due, Description; "Created in brightline.atlassian.net as you."; "Create in Jira" | task form (Jira fields) | `actions.card.jira` |
| card a4 (other speaker) | Guard notice "Ingrid Halvorsen asked for this" + "Lintel doesn't copy addresses or links from other people's words. Check who should get this email."; To empty with the hint; Send with To empty → "Add who gets this email." | guard notice | `actions.card.other-speaker` (empty, error) |
| card a5 (unsure speaker) | "Lintel isn't sure who said this" + "You and Marek Lis were on the same microphone. Who will do it?" + You / Marek Lis / No one, dismiss; approve without a choice → "Choose who will do it."; the assignee fills in from the answer | unsure notice | `actions.card.unsure` (asking, error, chosen) |
| card s1 (Linear, MCP) | Team + Priority, Summary, Description; "Through Linear's connector. Linear gets exactly these fields."; "Create in Linear" | task form (MCP `ToolLayout`) | `actions.card.linear` |
| `state=finding` | Progress ring 44 pt, "Finding actions in this meeting…", "You can keep working. Lintel lets you know when they're ready.", three placeholder rows; the meeting row says "Finding actions…" with the progress ring | `ActionsTabView.finding` | `actions.tab.finding` |
| `state=none` | Open ring, "No actions in this meeting", the explanation, **Show Notes** | `ActionsTabView.empty` (`EmptyStateView`) | `actions.tab.none` |
| `state=done` | Header "All done" + "4 done, 1 dismissed. Changes in Lintel don't change what was sent."; result lines with links (Open in Gmail / Calendar / Jira); dismissed row with Restore | result rows | `actions.tab.done` |
| `state=errors` | a1 failed: "No internet connection" + "The email is kept here. Send it when you're back online." + Try Again; a3 failed: "Jira needs a component for this project" + "Pick one below and try again." + the Component picker in red | failure notices | `actions.card.error-offline`, `actions.card.error-field` |
| `state=offline` | a3 "Jira isn't connected" + "Connect it to create this ticket. The draft stays here." + Connect Jira… + Copy Text; a1/a2 "Your Google sign-in expired" + "Sign in again to send this. Nothing was sent." + Sign In Again (no Open as Draft in this state) | not-connected notices | `actions.card.not-connected`, `actions.card.expired` |
| toasts | "Sending in N s · Undo", "Added to Calendar · Undo", "Created in Jira · Undo", "Created in Linear · Undo", "Action dismissed · Undo" (6 s; Esc closes) | `ActionToast`, new in step 2.4. No toast view exists in `Sources/` today: only the pill gallery state `message-undo` (`Sources/LintelUI/Gallery/LintelPillGallery.swift:249-250`) describes a planned notes-explorer `UndoToast`. If that view lands first, the actions toast uses it instead | `actions.toast` |
| `screen=inbox` | Title "Actions" + "Everything Lintel prepared after your meetings, in one place."; rows grouped by meeting with time; the card on the right with "from" line; empty "Nothing to review" | `ActionsInboxView` | `actions.inbox` (ready, errors, offline, empty) |
| sidebar | "Actions" row with the waiting count between Dictations and Folders (Q3 = C; D13) | `NotesSidebarBlock` row | `notes.sidebar` (new variant) |
| `screen=apps` | Settings page "Connected apps": lead sentence; "Email and calendar": Google (address · "sends the emails and invites you approve", Connected/Disconnect or Sign In Again), Calendar on this Mac (Allowed), Microsoft 365 (Connect…); the prototype's "Other mail (through a connector)" row is Later (R3) and not built in v1; "Work tools": Jira (site · "your key is kept in your keychain", Connected/Remove or Not connected/Connect…), Linear, Asana (Zapier, Make, Slack, HubSpot, Salesforce and the webhooks from iteration 5); "Missing an app? Tell us which one." (D5); footer "Actions are found by the assistant that writes your notes: This Mac. Change it in AI assistant." | `ConnectedAppsPane` | `settings.connected-apps` (acct, mcp, nomail, offline) |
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
| `timeout`, `serverError`, `forbidden`, `rejected`, `notFound`, `rateLimited`, `schemaChanged`, `unsupportedField` | **not in iteration 4**: designed in iteration 5 (D5 = A); no code before it |
| `unknownOutcome` | D14 = A: "Lintel couldn't confirm it went through. Check <app> before trying again." + Open <app> + Try Again (layout from iteration 5) |

## 📝 Delta

### Capability: meeting-pill-after-end

- **MODIFIED** "After End (OD-9)": WHEN a meeting's audio is saved and action detection will run THEN the pill keeps the closing ring through transcription, notes and detection, with the hover lines "Transcribing, N left", "Writing notes", "Finding actions"; WHEN the notes and the actions are both done THEN the pill shows "Ready · N actions · Open ✕" for 8 s (instead of "Saved · Open" for 3 s), and Open opens the meeting on Notes; WHEN detection does not run (switch off, no model, notes off) THEN the pill behaves as OD-9 today. Frozen by: `Tests/MeetingsPluginTests/UI/HUDStateTests.swift` (the `saved` state's text and duration; extended in step 2.1 before the change).
- **ADDED** "Menu bar dot for waiting actions": WHEN the Ready pill goes away (8 s or ✕) and actions of that meeting are waiting THEN the menu bar ring shows a dot until the meeting's Actions tab or the inbox is shown; no macOS notification is ever posted.

### Capability: meeting-preview-tabs

- **MODIFIED** "Preview tabs Notes · My notes · Transcript": WHEN detection ran or runs for a meeting (`running`, `ok`, `empty`; D15 = A) THEN the tabs are Notes · Actions · My notes · Transcript, the meeting still opens on Notes, and the Actions tab shows the waiting count; WHEN no detection ran THEN the tabs stay as today. Frozen by: `Tests/NotesPluginTests/Explorer/ExplorerTests.swift` (tab list and first tab; a characterization test added in step 2.1 first).
- **ADDED** "Task hover card": WHEN the pointer rests ~450 ms on a Notes task linked to an action, or the task gets keyboard focus, THEN a card with the action's key fields and Show in Actions appears; Esc or leaving closes it.

### Capability: notes-sidebar

- **ADDED** "Actions row": WHEN Meetings is on THEN the Notes sidebar block shows "Actions" between Dictations and Folders with the waiting count (visibility per D13); selecting it shows the inbox.

### Capability: post-meeting-actions

- **ADDED** "Detection after notes": WHEN a meeting's notes are stored ok or partial, detection is on and the meeting is live THEN the notes' writer is asked once for actions and the guarded result is stored; WHEN Claude wrote the notes THEN the request goes through `ProviderRunner` with `meetings.actions` and is refused if the provider choice changed.
- **ADDED** "Nothing without a click": WHEN an action has not been approved THEN no email, event, ticket or tool call leaves Lintel; WHEN a mail is approved THEN it leaves only after a 10 s hold that Undo or quitting cancels.
- **ADDED** "Other-speaker guard": WHEN the quote's speaker is another participant THEN no address or link from their words is put in any field, and the card names who asked.
- **ADDED** "Addresses only from the invite or typing" (D1): WHEN an address is said in the meeting, by anyone THEN it is never put in a field; WHEN the calendar switch is on and a named person is the one matching guest of the meeting's invite THEN that guest's address is filled in.
- **ADDED** "Download offer for the actions model" (R1): WHEN the notes are written on this Mac, the Mac can run the actions model and the model is not downloaded THEN Lintel offers its download (with the size) first, with Claude and My server as alternatives, and downloads nothing without the click.
- **ADDED** "Save to <CRM>" (R2): WHEN HubSpot or Salesforce is connected and the meeting's Actions tab is shown THEN the tab shows "Save to <CRM>…" (other places, counts and the empty-summary case: iteration 5), which opens a card with the notes' summary as an editable field; only what is on the card is sent, after the click and the 6 s hold.
- **ADDED** "Unsure speaker": WHEN the quote's speaker is unresolved THEN the card asks who will do it and approve is refused until it is answered.
- **ADDED** "Not connected keeps the draft": WHEN the needed app is disconnected or its sign-in expired THEN the card keeps every field and offers connect or sign-in (and Copy Text for a tracker).
- **ADDED** "Dynamic card from a tool schema" (D19): WHEN the model proposes a tool of a connected catalogue MCP server THEN the card shows that tool's schema fields with the proposed values, and only the values on the card are sent after the click; WHEN the tool's schema changed since detection THEN nothing is sent and the card shows the schema-changed state.
- **ADDED** "Send to <automation>" (D19, D20): WHEN the user has at least one webhook THEN every waiting card offers "Send to <automation>…", which posts the card's fields, the meeting's title and date, the quote and the speaker, and never the transcript or the notes.
- **ADDED** "Two mail accounts" (D17): WHEN Google and Microsoft are both connected THEN a mail card's "Sends from" line is a menu of the two accounts and the email leaves from the chosen one.

### Capability: settings-pages

- **MODIFIED** (settings-ia-v2) "Seven sidebar items": WHEN Settings is shown THEN the sidebar also has "Connected apps" between AI assistant and Privacy & data (prototype). Frozen by: the settings-ia-v2 catalog test (`SettingsPageCatalog` tests, when that spec's phase 1 lands; until then the current `SettingsPanes` order test).

### Capability: provider-consent

- **MODIFIED** "Provider notice": the sentence names both purposes (D11). Frozen by: `Tests/LintelProvidersTests/IsolationConsentUIScanTests.swift`.

## 📝 Edge Cases & Failure Scenarios

| Case | What happens | What the user sees |
|---|---|---|
| Notes fail or are discarded | No detection (Q14 "after the notes") | Pill as today; no Actions tab (D15 = A) |
| Notes regenerated later | Detection is not re-run; task links are re-checked by `task_hash` and dropped if the line changed | The hover icon disappears from a changed task |
| Speaker renamed while cards wait | Unapproved person fields follow the speaker's new label | New name on the card |
| Meeting trashed while a mail is holding | Hold cancelled, state back to `ready`, actions hidden | Toast disappears; restore brings the card back |
| Quit or crash during the 10 s hold | Nothing sent | Card `ready` next launch |
| Quit or crash during a call | `unknownOutcome` | "Lintel couldn't confirm it went through…" + Open <app> + Try Again (D14 = A) |
| Token refresh fails (revoked at the provider, password change) | Connection `expired` | "Your Google sign-in expired" on the cards that need it; Connected apps row "Sign in again" |
| Keychain locked or denied | Connection `notConnected` for the session, nothing deleted | "isn't connected" state |
| Google unverified-app limit (100 users lifetime) reached or app in Testing (7-day refresh tokens) | Sign-in fails | Connected apps shows the sign-in failure (copy from iteration 5) |
| Microsoft tenant blocks unverified publishers | Admin consent required page in the browser | Sign-in did not finish (copy from iteration 5) |
| MCP server changed its tool schema | `schemaChanged` before the call; nothing sent | State from iteration 5 |
| A Zapier or Make action was removed by the user after detection | `notFound` before the call; nothing sent | State from iteration 5 |
| A tool's schema has a required property of an unsupported type | `unsupportedField`; the card cannot be approved | Copy Text; look from iteration 5 |
| The user's Zapier or Make account has more tools than the cap | Later tools are not offered | Connected apps says how many (copy from iteration 5) |
| A webhook is deleted while a card is holding for it | Hold cancelled, card back to its state | Toast disappears |
| Two mail accounts, one expires | The menu still lists it; choosing it shows "Your <account> sign-in expired" | Prototype expired state |
| MCP server advertises an authorization host outside the catalogue's allowlist | Refused during connect | Sign-in did not finish |
| Jira project needs a field Lintel does not show (custom required field) | `needsField` when it is a known field (component), else `rejected(400)` | Component in red, or "Didn't go through" + Copy Text |
| Ambiguous date ("w przyszły wtorek" said on a Monday) | Date left empty | The When/Due field empty for the user to pick |
| Conditional promise ("If legal signs off…") | Proposed with `flags.conditional` | Card shows the quote; the condition is visible in the quote (no new UI) |
| Another speaker's own promise ("I'll file a ticket") | Proposed only as their task if a tracker is connected, assignee them, role `other` | Card names who said it |
| Very long meeting (> 2 h) | Local: windows (step 1.5); Claude: the descriptor's input budget, above it parts like `WholeNotesPipeline` and a code merge | Longer "Finding actions…" |
| Detection finds nothing | `actions_status = 'empty'` | "No actions in this meeting" |
| More than 20 actions | Kept, list scrolls | — |
| Two Lintel windows / inbox and tab open together | Both observe `ActionSource.changes()`; one open card per view | Same state in both |
| Offline with the built-in model | Detection works; execution fails fast | "No internet connection" on approve |
| Dictation note | No actions (Later) | No Actions tab |
| Mac too weak for the actions model, no writer chosen (D8) | `actions_status = 'needsWriter'`, nothing runs | The alert (when it appears: iteration 5, R1); the choice in Settings → Meetings |
| Mac can run the actions model, not downloaded (R1) | `actions_status = 'needsWriter'`; queued once the model is installed in this session | The download offer with its size first; Claude and My server as alternatives |
| Event without guests, Undo within 6 s (Q7 = A) | The event is deleted from Calendar on this Mac | Card back to `ready` |
| Linear or Asana changed the tool behind a native layout | Tool not offered; a waiting card gets `schemaChanged` | State from iteration 5 |
| Own server unreachable (D8) | `actions_status = 'failed'` | Pill ends "Ready"; the Meetings pane's server status line (as dictation's) |
| Meeting with no calendar event, or opt-in off (D1) | No guest addresses | **To**/**Guests** empty for the user to type |
| Webhook returns non-2xx or times out | `rejected` / `timeout` after the hold | Card state from iteration 5 |
| Jira Data Center behind a VPN that is down | `offline` (the host does not resolve) | "No internet connection" unless iteration 5 says otherwise |

## 📝 Risks & Impact Review

- **Protected contracts (BC §1–§5):** additive `LintelKit` contract (`ActionSource`, `ActionConnectors`, `MenuBarAttention`, `KeychainClient.updateGenericPassword`, route kind); one additive migration `v6-actions` with the previous-schema test; new keys under `plugins.meetings.*` (`useCalendar` shared with speaker names F3); new entitlements and usage strings (calendars only) that change the signed bundle's resource access (BC §4: the designated requirement does not change); new shortcuts ⌘↩ / ⌘⌫ inside the actions views (BC §5). Rollback: the migration is additive (an older build ignores it); the connectors keep tokens under a new Keychain service that an older build never reads.
- **Network and secrets:** first outward writes of user content and first long-lived third-party tokens. Mitigations: per-connector host allowlists in one transport file, PKCE, no client secrets, tokens only in the Keychain and only in the shell, closed log codes, source scans. Every connector phase is `risk-high` and carries the `SDLC.md` evidence table.
- **Prompt injection through meeting content:** any participant's words reach the model. Controls: the card shows every field that will be sent; no hidden fields; no address or link from another speaker; the tool is bound by Lintel, not described by the server; the model's output is data parsed by code; approval is always a click.
- **Wrong owner / wrong field (the market's top complaint):** the guard empties unsupported fields, dates come from code, the unsure-speaker card asks, every field is editable; the local model's measured error rate is accepted by the owner (full cards locally), with a release gate (D7).
- **Vendor dependencies outside the repo:** Google sensitive-scope verification (brand, privacy policy on a Lintel domain, demo video; "up to 10 days" plus resubmissions), Microsoft publisher verification for work tenants (Partner Program account), Asana's pre-registered MCP app, Linear/Asana MCP availability and tool names (not confirmed in B0). Each is an owner prerequisite before its phase ships to users; a phase may merge with its connector hidden.
- **Cost to the user's Claude limit:** one more request per meeting (spike: about 3–4k input tokens per meeting unpadded, about 9k padded, USD 0.12–0.59 per 16-meeting run).
- **Nothing runs before the feature is visible:** `ActionsReleaseGate` exists from step 1.5 and is off until step 2.10, so no transcript is sent a second time and the consent text does not change early.
- **Scope grew with D2/D3/D12:** v1 now has eleven code phases after the design phase. Each phase ships on its own; the release gate (step 2.10) can open with the phases that are done.
- **The webhook hands data to the user's own automation, including the quote and the speaker** (D2, D20 = B): Lintel cannot see where it goes next; the add-webhook sheet says what leaves.
- **Dynamic cards (D19):** tool text from catalogued servers enters the prompt (V1), and what a Zapier or Make action does is not known to Lintel (V3, and a possible free-text argument interpreted by the vendor's AI, checked in step 0.3 before iteration 5 is accepted). Controls: the catalogue and its allowed-tools rule (V2; MCP annotations are hints, never a control), caps, schema snapshot and re-check, every sent value on the card, the click.
- **Product direction calls kept apart from rule checks:** D1–D23 and R1–R4 are the owner's; V1–V5 are technical and can be vetoed; what iteration 5 shows is decided by its acceptance.

## 📋 QA plan

- **QA routes (DEBUG only, `docs/qa.md`, not a contract):** `--qa-actions <ready|finding|none|done|errors|offline>` loads a fixture meeting store with the prototype's two meetings ("Client call: Nordlys Energy", "Weekly sales sync") and actions a1–a5, s1–s2 in that state (all names fictional, `*.example`); `--qa-actions-account <acct|mcp|nomail|two-mail|automation>` sets which connectors the fake hub reports (`two-mail`: Google and Microsoft, D17; `automation`: a fake Zapier server with fixture tools and two webhooks, D19); `--qa-actions-select <a1..a5|s1|s2>` opens a card; `--qa-actions-hover <id>` opens a hover card; `--qa-pill-after <proc|ready>` shows the after-meeting pill; `--qa-settings connectedApps`; `--qa-actions-writer <capable|notDownloaded|weak|claude|server>` shows the R1 download offer, the D8 alert and the writer states. Iteration 5 states (connect flows, CRM/Slack/webhook cards, the new error states) get their routes in the phase that builds them. The fake hub (`QAConnectorHub`) answers every call from fixtures and never opens a socket, a browser or the Keychain; `--qa` already isolates data, settings, Keychain and pasteboard.
- **Gallery:** every row of the screens-and-states table is a scene (light/dark × M/XL × en/pl), recorded on the CI runner (`gallery-goldens.yml`), goldens in Git LFS. A phase's scenes are approved by the owner before its code (gallery gate).
- **Automated:** guard and date resolver tables ported from `scripts/actions-eval/test_actions_eval.py`; prompt snapshots; parser fuzz over malformed JSON; `ActionMerger` cases from the spike (§4.4–4.6); the 10 s and 6 s holds and their cancel on `TestClock` (nothing reaches the fake transport before the hold ends); every connector against a fake `ConnectorTransport` (request bodies byte-checked, host allowlist, redirect refusal, 401 → refresh → retry once, rotated refresh token written, offline mapping, size limits); OAuth listener (state mismatch, second request, timeout); MCP client against a scripted server (both protocol versions 2025-11-25 and 2026-07-28, SSE and JSON responses, schema fingerprint mismatch); `ToolSchemaReducer` and `ToolArgumentValidator` tables and hostile schemas; the webhook payload golden; source scans (one transport file, no logging of values, no `URLSession` elsewhere); the providers' "0 processes without a chosen provider" matrix extended to `meetings.actions`, with a "release gate off, Claude chosen, notes stored → 0 jobs, 0 processes" row; TSan for `ConnectorHub` and `MeetingActionSource` (added to `CIWorkflowTests`).
- **Detection regression:** `Tests/MeetingsPluginTests/Fixtures/actions/` (the spike corpus) with `ActionsRegressionTests` (offline, recorded answers through the real guard); `RealActionsTests` (real model or real CLI, off by default, `LINTEL_ACTIONS_LLM_MODEL` / `LINTEL_ACTIONS_CLAUDE`, never in CI) for the gate (D7) and the holdout corpus.
- **Manual, owner only, real accounts:** sign in, send to a test address, invite a test guest, create (and cancel during the hold) in test Jira Cloud and Data Center, Linear, Asana, HubSpot, Salesforce and Slack workspaces, run a test Zapier and Make action from a dynamic card, a test webhook (a request bin the owner controls; check the payload has the quote and speaker and no transcript or notes), disconnect and check the Keychain item is gone, revoke at the provider and check "Sign in again". Agents never use the owner's real accounts and never send real mail; their QA runs on `QAConnectorHub`.

## 📋 Performance budgets (to add to `docs/perf.md`, all "not yet measured")

| What | Budget |
|---|---|
| Detection, Claude Sonnet, 30-minute meeting | p50 ≤ 10 s, p90 ≤ 20 s (spike padded: median 6.1 s, max 11.5 s) |
| Detection, local actions model (step 0.2 winner), 30-minute meeting, model warm | p50 ≤ 30 s (spike, Qwen3-30B padded: median 9 s, max 31 s at 32k context) |
| Extra model loads for detection | 1 per job when the actions model is not the notes model (another lease key: it evicts the warm notes model, one resident model at a time); 0 only if step 0.2 picks the notes model. The actions model's peak memory goes into `docs/perf.md` |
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
4. Approve the curated MCP list (decision 6; Linear, Asana, Zapier, Make after D19) and each later addition (D2).
5. Register the HubSpot public app, the Salesforce connected app and the Slack app (D3); Slack and HubSpot app review if they are listed publicly.
6. Accept prototype iteration 5 (D5) before Phase 1 starts.
7. A Zapier and a Make test account with fixture actions only, before step 0.3 (and for the manual run); whatever they need for a desktop MCP client (a registration, or nothing when the user's own server URL is enough), found in step 0.3. Without the test accounts step 0.3 records the public documentation only and names the gap.

## 📋 Phasing

Phase 0 is design and measurement only (no app code, owner decision D5 = A and D7). Every later phase is one `feat/` PR on `main`, starts with its gallery scenes and the owner-approved contact sheet (built from iteration 5), ships EN + PL strings, tests and the C1–C19 table for its screens, and leaves the app working. `ActionsReleaseGate` (the pattern of the Notes release gate, ADR 0008) exists from step 1.5 and is off: while it is off no action job is queued and no process or request starts, so a Claude user's transcript is not sent a second time and the D11 notice does not change before the feature is visible. Step 2.10 flips it, only after the D7 gate passed (results linked in that PR); connector phases after it ship each connector hidden until its owner prerequisites are met.

| Phase | Delivers | Risk | Depends on |
|---|---|---|---|
| 0 | **Prototype iteration 5** (HTML, the scope in step 0.1), **local model measurement** (D7, R4) and **the Zapier and Make check** (step 0.3, before iteration 5 is accepted) | none (design and `scripts/` only; `docs` PRs) | — (D1–D23 answered) |
| 1 | Detection core (no UI): contracts, `v6-actions`, prompt, guard, merger, `ActionsService`, writer policy (D8), provider feature id, ADR 0011 amendment text, `ActionsReleaseGate` (off), the loopback move (step 1.0, its own refactor PR) | risk-high (contract, migration, data to Claude) | Phase 0 |
| 2 | Cards without accounts: Actions tab, the card renderer with native layouts, inbox, hover card, pill and dot, Connected apps page, Open as Draft, Calendar on this Mac, `.ics` draft, invite guests (D1, D23), `LintelConnectors` without network; release gate flip. Four PRs, 2a–2d (step list below) | risk-high (entitlements, BC §4/§5) | Phase 1, minimal-HUD Phase 3 (the meeting pill) |
| 3 | Microsoft: `ConnectorTransport`, `OAuthPKCEClient`, `ConnectorTokenStore`, Graph mail and calendar, Disconnect | risk-high (network, tokens) | Phase 2, owner prerequisite 1 |
| 4 | Google: Gmail send, Calendar insert, revoke, the two-account menu (D17 = B) | risk-high | Phase 3, owner prerequisites 1–2 |
| 5 | MCP core and dynamic cards: `MCPClient`, MCP authorization, `MCPCatalog`, `ToolSchemaReducer`, `ToolArgumentValidator`, the dynamic layout, the prompt's tool section; Linear and Asana with their prototype layouts | risk-high (network, prompt surface V1) | Phase 3, owner prerequisites 1, 3, 4 |
| 6 | Zapier and Make MCP (D19): catalogue entries, connect, the cap and the Connected apps rows | risk-high | Phase 5, step 0.3, owner prerequisites 4, 7 |
| 7 | Jira Cloud: token sheet, create, pickers | risk-high | Phase 2 (transport from Phase 3) |
| 8 | Jira Data Center / Server (D12 = B): PAT sheet, REST v2, wiki-text description | risk-high | Phase 7 |
| 9 | Slack (D3 = C, D21 = A), native card | risk-high | Phase 3 (or 5 if MCP), owner prerequisite 5 |
| 10 | HubSpot and Salesforce (D3 = C, D21 = A), native cards | risk-high | Phase 3 (or 5 if MCP), owner prerequisite 5 |
| 11 | Webhook: "Send to <automation>…" on every card (D2 = C, D19, D20 = B) | risk-high (new egress target) | Phase 3 |

Order follows the owner's delivery order (draft → Microsoft → Google → MCP → Jira), with the v1 additions of 2026-12-09 (dynamic cards with Zapier and Make, Jira Data Center, Slack, CRM, webhook) after it. Phases 7–11 do not depend on each other beyond the table and can run in parallel.

## 📋 Implementation Plan

### Phase 0: Design and measurement (no app code)

1. **0.1 Prototype iteration 5** in `.ai/prototypes/lintel-actions/` (a new version, iteration 4 kept unchanged), light and dark, EN and PL, every state clickable like iteration 4. Scope (D5 = A and every decision of 2026-12-09 that changes a screen):
   - **Dynamic card (D19):** one card drawn from a tool schema with every field type of the schema table (text, long text, choice, date, date and time, people, number, switch, list, fixed value), required fields and their refusal, an unsupported optional field and an unsupported required field (`unsupportedField`), a long schema (many optional fields), the "via" line ("Through Zapier's connector…"), the result line, the toast and the hold (V3), and the states `schemaChanged` and `notFound`. **Questions for the owner here:** how the tool's own title (server text) is shown beside Lintel's "via" line; whether a native-layout tool whose schema changed falls back to the dynamic layout; and, if step 0.3 finds a free-text argument interpreted by the vendor's AI, how the card shows it.
   - **Zapier and Make in Connected apps (D19):** connect, the list of the user's tools (and whether single tools can be switched off), the "N tools not offered" line of the cap (V2), Disconnect.
   - **"Send to <automation>…" (D19, D20 = B):** the button or menu on every card with one and with several webhooks, its hold and result line; the add-webhook sheet (name, HTTPS URL, optional secret, the sentence that says what leaves: the card's fields, the meeting's title and date, the quote and the speaker, never the transcript or the notes), rename, test, remove.
   - **Two mail accounts (D17 = B):** the "Sends from" menu, which account is preselected, and whether an event card's invitation line gets the same menu.
   - **Native cards (D3, D21 = A, R2):** HubSpot and Salesforce: the **"Save to <CRM>…" button** in the Actions tab and its card with **the notes' summary as a visible, editable field** (R2), and the follow-up task card (a model proposal with its quote); Slack (message, 10 s hold), Asana; their toasts and result lines. **Questions for the owner here (consequences of R2 it did not settle):** whether and where "Save to <CRM>…" appears for a meeting without an Actions tab (D15 = A: recorded before the feature, detection off, notes failed); whether a manual CRM card counts in the inbox, the waiting count, the pill and the dot; what the summary field holds when the notes have no Summary paragraph.
   - **Connect flows:** Google and Microsoft sign-in waiting and failed, including Google's unverified-app limit and a Microsoft tenant that needs admin consent; Jira Cloud and Data Center sheets; MCP sign-in; HubSpot, Salesforce, Slack sign-in; Disconnect/Remove confirmations; "Missing an app?" (D5).
   - **Error states without a design:** `timeout`, `serverError`, `forbidden`, `rejected`, `notFound`, `rateLimited`, `schemaChanged`, `unsupportedField`, and D14's unknown outcome ("Lintel couldn't confirm it went through. Check <app> before trying again." + Open <app> + Try Again).
   - **Detection states:** whether and how the Actions tab shows a failed detection and `needsWriter` (D15 = A already removes the tab when no detection ran).
   - **Settings:** the D8 alert and its Settings → Meetings row: on a Mac that can run the actions model, the download offer with its size first (R1); Claude for actions only; My server on this Mac (D22 = A). **Questions for the owner here (R1):** whether the alert has a third option such as "Not now", and when it appears. Also the inbox-days choice (D9) and the switch "Use my calendar for meetings" (D23 = A).
   The owner accepts after the results of step 0.3 are in; the "Every screen and state" table gets the new rows in the same PR.
2. **0.2 Local actions model measurement (D7, D8).** Add candidate GGUF models runnable on llama.cpp b11600 (for example Qwen3-30B-A3B as the baseline, Qwen3-32B, Gemma 3 27B, Mistral Small 3.x 24B, gpt-oss-20b, and any newer open model of that class available on the day; the list and the quantisations are recorded) to `scripts/actions-eval` and run each on the spike corpus padded to meeting length plus an independent holdout written by an agent that has not seen the prompt: recall, precision, traps, "every field right", latency, peak memory. The results go to the owner, who sets the local threshold from them (R4). Until then the minimum is "not worse than the spike": on the same corpus, each metric at least the spike's lowest Qwen3-30B value (recall 0.82, precision 0.93, "every field right" 0.73 after the guard) and traps at most its highest (2 per run). This reading of "not worse" is technical and can be vetoed. The best model that meets the threshold becomes the actions model (`LLMModelCatalog` entry with pinned revision and SHA-256 in step 1.6) with the memory floor that decides "too weak" for D8. Results to `.ai/specs/research/` (synthetic data only; no meeting data in the repo).
3. **0.3 Zapier and Make MCP check (moved from step 6.1 after review B3; before iteration 5 is accepted).** For each server, recorded in `.ai/specs/research/`: the server URL and how a desktop client authorizes (OAuth per MCP authorization with which registration, or a personal secret URL); a real `tools/list` on the owner's test account (owner prerequisite 7; fixture actions only, no meeting content is sent); whether the server exposes only the actions the user enabled (V2); each tool's argument shape, and **whether any argument is free text that the vendor's own AI interprets**; the annotations the tools carry; rate limits and the per-task cost. A free-text argument, or a server that exposes more than the user enabled, goes to the owner as a question with the results, before iteration 5 is accepted.

### Phase 1: Detection core (no UI)

1. **1.0 Loopback code to `LintelSpeech`** (its own refactor PR before 1.1, no change in behaviour). Move `LoopbackPolicy`, `LoopbackTransport` (with `HTTPTransport` and `TransportError`) and `EndpointProbe` (with `LLMEndpoint`) from `Sources/DictationPlugin/` to `Sources/LintelSpeech/Loopback/` and make them `public`; `DictationPlugin` uses them from there. Their tests move to `LintelSpeechTests`; `LintelSpeechTests`' manifest and import scans still pass (Foundation only, no repository target); `CODE_REVIEW.md` and the AGENTS.md `LintelSpeech` and Dictation entries are updated. Tests: the moved tests unchanged and green; a source scan that no `LoopbackTransport` is left in `DictationPlugin`.
2. **1.1 Contracts.** Starts only after iteration 5 is accepted (owner prerequisite 6), so the closed `ActionState` is designed first ("Open and closed sets"). `Sources/LintelKit/ActionContract.swift` with the table under "API Contracts", `PluginContext.actionSources`, `connectors`, `setMenuBarAttention`, the route kind, `KeychainClient.updateGenericPassword` (default delete + add; `SystemKeychainClient` uses `SecItemUpdate`; `InMemoryKeychainClient` and `QAFileKeychainClient` implement it). Tests: `ActionContractTests` (defaults; `ActionKey` round trip; `NoConnectors.execute` → `.notConnected`), keychain update tests for the three clients. BC §1 entry.
3. **1.2 Migration `v6-actions`.** Table, columns, indexes; `MeetingsStore+Actions.swift` (insert a detection result in one transaction, read per meeting and the inbox filtered by `meeting.deleted_at IS NULL`, edit, state transitions as single guarded `UPDATE`s like `MeetingsStore+Notes.swift`). Tests: previous-schema test with fixtures of every table (BC §2), cascade on delete, trash hides and restore shows, a newer schema opens read-only. `origin = 'manual'` rows accept a NULL quote and speaker role; `detected` rows do not.
4. **1.3 Guard and dates.** `ActionDateResolver`, `ActionGuard`, `ActionMerger`, ported from `scripts/actions-eval/` with its unit tables, plus the address rule of D1 (addresses only from the invite's guests or typing, never from anyone's words), the link rule (V5) and the speaker-role rule. Tests: every case of `test_actions_eval.py`, the spike's error examples §4.1–4.8 as fixtures, ambiguous phrases leave the field empty; an address said by the user is not filled in.
5. **1.4 Prompt and parser.** `ActionsPrompt` (`actions1`, snapshot `prompt-actions-v1.txt`), the target list from `connectors.targets()` (connected apps only, D16 = A; the tool section arrives in Phase 5), the Tasks lines, a JSON parser that rejects unknown types and caps lengths. Tests: snapshot, parser fuzz, the target list never carries an address, site, webhook or token, nor a "log the meeting" CRM target (R2).
6. **1.5 `ActionsService`, the trigger and the release gate.** The `notesStored` hook in `NotesService.conclude`, the queue, `ProviderFeatureID.meetingsActions` with `ActionsAuthorization`, the local context variant behind a constant chosen by measurement, `ActionsRecovery`, `MeetingActionSource` (read and edit only; approve returns `.notConnected` until Phase 2), `plugins.meetings.actionsEnabled` (default on, D4), and `ActionsReleaseGate.enabled = false`: while it is off `ActionsService.enqueue` queues nothing and no process or request starts. Tests: gate off → 0 jobs and 0 processes with Claude chosen and notes stored; queued only after a stored notes result, never for trashed or stale; refused when the writer changed between queue and start; "0 processes without a chosen provider" extended; cancellation on `shutDown()`; TSan.
7. **1.6 Writer policy (D8, R1).** `ActionsWriterPolicy` (pure), the actions model in `LLMModelCatalog` (from step 0.2; downloaded in Settings → Models like the notes model, never by itself), `plugins.meetings.actionsWriter` / `actionsServerURL` / `actionsModel`, the server writer over `LoopbackTransport` from `LintelSpeech` (step 1.0; loopback only, D22 = A), `actions_status = 'needsWriter'`, the download offer state for a capable Mac without the model (R1) and the queueing of waiting meetings once it is installed; the 4B is never chosen. Tests: the policy table (notes by Claude; local model present, absent on a capable Mac (→ offer download), absent on a weak Mac (→ alert), too large for memory; choice claude/server/none), a non-loopback server address refused, a missing writer at job start gives `needsWriter`, never another writer.
8. **1.7 Gate and docs.** `ActionsRegressionTests` over the spike corpus; `RealActionsTests` (off by default); the owner-run gate (D7: Claude on the corpus and on the holdout, each: recall ≥ 0.90, precision ≥ 0.95, 0 trap proposals, "every field right" ≥ 0.90; the local actions model: the owner's threshold from step 0.2, until then not worse than the spike, R4); the ADR 0011 amendment text (D11 accepted; points 5–7 for Claude-for-actions, own server and webhook; the notice string itself changes in step 2.10); `docs/perf.md` rows; AGENTS.md Meetings row; BC §2/§3 entries. Validation gate green.

### Phase 2: Cards without accounts

Four PRs, each behind the release gate and each leaving the app working: **2a** = 2.1–2.4 (characterization tests, scenes, `LintelConnectors` skeleton, the Actions tab and card with Open as Draft and Calendar on this Mac); **2b** = 2.5 and 2.7 (hover card, inbox, sidebar row); **2c** = 2.8 and 2.9 (pill and dot, Connected apps, the D8 alert and R1 offer); **2d** = 2.6 and 2.10 (invite guests, release gate flip).

1. **2.1 Characterization tests first** for the HUD `saved` pill (`HUDStateTests`), the preview tabs (`ExplorerTests`) and the Settings page order (Delta "Frozen by").
2. **2.2 Gallery scenes** from iterations 4 and 5 for everything this phase draws (cards, tab states, hover card, toasts, inbox, Connected apps, the pill, the D8 alert and Settings row, the D9 choice), over the fake hub; owner approval of the contact sheet.
3. **2.3 `LintelConnectors` skeleton:** `Connector`, `ConnectorRegistry`, `ConnectorDescriptor`, `ConnectorError`, `MailDraftConnector` (mailto when the encoded URL is ≤ 2000 characters, else `NSSharingService(named: .composeEmail)`; an `.ics` always through the sharing service; verified on Mail and one other default mail app, results in the PR), `CalendarOnThisMacConnector` (EventKit write-only access asked on the first approve), `IcsBuilder` (RFC 5545, METHOD:PUBLISH). `ConnectorHub` in `LintelApp` implementing `ActionConnectors`; `QAConnectorHub`. Entitlement `personal-information.calendars` + usage string (EN/PL). Tests: `.ics` golden, mailto encoding and length switch, EventKit through a fake store, source scans of the new target.
4. **2.4 Actions tab and card.** `PreviewTab.actions` (no tab without detection, D15 = A), `ActionsTabView`, `ActionCardView` with `ActionFieldEditor` and the native layouts (all forms, guard and unsure notices, required-field errors, one open card, next card after approval, ⌘↩/⌘⌫), `MeetingActionSource.approve/dismiss/restore/openAsDraft/copyText` with the 10 s and 6 s holds on an injected clock (D6 = B) and the event without guests created at once with an Undo that deletes it (Q7 = A), `ActionToast`, the `unknownOutcome` line (D14 = A). Tests: state machine on `TestClock` (holds, Undo cancels, quit during a hold sends nothing, Undo of an event without guests deletes exactly that event through the fake EventKit store), required-field refusals, next-card order, edits marked "Edited", the result line.
5. **2.5 Notes tab marks and hover card.** `TaskActionMark`, `TaskActionPopover` (450 ms, focus, Esc), task links by `task_ordinal` + `task_hash`. Tests: link kept and dropped, keyboard focus opens it, VoiceOver custom action.
6. **2.6 Invite guests (D1 = D).** `MeetingInviteReader` in `MeetingsPlugin` (EventKit full access, read only, behind `plugins.meetings.useCalendar`, the one switch "Use my calendar for meetings" shared with speaker names F3, off by default, D23 = A): the event overlapping the recording, its participants without the current user; it matches a person named in the transcript to one guest (unique match only); the shell port has no people search and never reads `plugins.meetings.*`. `NSCalendarsFullAccessUsageDescription` (EN/PL): whichever of speaker names F3 and this step lands first adds it and `Permission.calendars`; the other reuses them. Tests: overlap rules, no match / two matches → empty field, opt-in off → no EventKit call, never an address from another speaker's words.
7. **2.7 Inbox and sidebar row.** `ExplorerModel` destination `.actionsInbox`, `ActionsInboxView`, the sidebar row (always visible, D13), retention of done rows from `plugins.meetings.actionsInboxDays` (default 7, D9) with its Settings choice, `WorkspaceRoute.showActions`. Tests: grouping by meeting, trashed meetings hidden, counts, the days setting, the route.
8. **2.8 Pill and dot.** `MeetingHUDState.processing(.notes / .actions)` and `.ready(actions:)` on the minimal-HUD meeting pill, 8 s, Open → `openNote`; the actions dot ORed with the update dot (D10 = A), cleared by `markSeen`. Tests: pill sequence on `TestClock`, OD-9 unchanged when detection does not run, the dot clears on the tab or the inbox.
9. **2.9 Connected apps page and the D8 alert.** `ConnectedAppsPane` with the rows of the connectors in this build, the footer from `ActionSource.detectorName`, "Missing an app?" per iteration 5; the D8 alert and the Settings → Meetings actions rows (switch, writer, "Use my calendar for meetings"). Settings sidebar position per the Delta. Tests: catalog order, rows per registry, the alert shown once and only when no capable writer exists.
10. **2.10 Release gate flip and docs.** `ActionsReleaseGate.enabled = true` as the last commit, only after the D7 gate of step 1.7 passed (results linked in the PR); the provider notice text of D11 changes in the same PR; `docs/qa.md` (routes), AGENTS.md rows (Meetings, Notes, shell, new target), BC §1–§5 entries, C1–C19 table, VoiceOver walk, screenshots light/dark EN/PL M/XL.

### Phase 3: Microsoft

1. **3.1 `ConnectorTransport`** (allowlist, no redirects, limits, timeouts, offline mapping) and **`OAuthPKCEClient` + `LoopbackRedirectListener`**. Tests: fake transport; listener state, timeout and single-use; the listener answers on both `127.0.0.1` and `::1` (a `http://localhost` redirect resolved either way arrives); PKCE vectors from RFC 7636.
2. **3.2 `ConnectorTokenStore`** (Keychain JSON v1, refresh, rotation, the error rule). Tests: refresh on 401 once, rotation written, a locked Keychain deletes nothing.
3. **3.3 `MicrosoftConnector`:** `/me`, `sendMail` (202, no id: the result links to Sent Items), `events` create (after the 6 s hold), calendar list, Disconnect (local delete + help text), connect screens from iteration 5. Tests: request bodies byte-checked, error mapping (401 → expired after a failed refresh, 403 → forbidden, 429 → rate limited, 5xx).
4. **3.4 Docs and evidence:** `risk-high` evidence table, QA on `QAConnectorHub`, the owner's manual run with a real account listed as not done by agents.

### Phase 4: Google

1. **4.1 Scope check** in the Cloud Console picker (`gmail.send`, `calendar.events.owned`, whether listing calendars needs another scope); the decision on the Calendar field recorded in the PR.
2. **4.2 `GoogleConnector`:** RFC 2822 message build (UTF-8, encoded headers), `users.messages.send` (result link from the thread id), `events.insert` with `sendUpdates=all` after the hold, revoke on Disconnect; the "Sends from" menu when Microsoft is connected too (D17 = B, preselection from iteration 5), the chosen account sent in `ActionDraft.account`. Tests: MIME golden files (Polish diacritics, long lines), error mapping, revoke called before the Keychain delete, the menu appears only with two accounts and the email leaves from the chosen one.
3. **4.3 Docs and evidence** as 3.4, plus the verification status and the unverified-user limit in the release notes.

### Phase 5: MCP core and dynamic cards (Linear, Asana)

1. **5.1 `MCPClient`:** Streamable HTTP, `tools/list`, `tools/call`, protocol versions 2026-07-28 (no sessions; `MCP-Protocol-Version`, `Mcp-Method`, `Mcp-Name` headers) and 2025-11-25 (with `initialize` and the session header), JSON and SSE responses, no sampling, elicitation, roots or resources. Tests: scripted server for both versions, malformed and oversized responses.
2. **5.2 MCP authorization:** protected-resource and authorization-server discovery, registration order (pre-registered → CIMD → dynamic with `application_type: "native"`), PKCE, every discovered host checked against the entry. Tests: a server that advertises a foreign host is refused.
3. **5.3 `ToolSchemaReducer` and `ToolArgumentValidator`** (pure): the schema table under "Dynamic cards", the allowed-tools rule (V2: `allowedTools` from the catalogue; an explicit `readOnlyHint: true` only narrows; `destructiveHint` is not read) and caps, the fingerprint. Tests: a tool without annotations is offered under `.userConfigured`; a tool not named by a `.named` entry is never offered whatever its annotations say; one case per schema row, unsupported constructs, `const` and `default`, a hostile schema (deep nesting, huge enums, bidi in titles) is cut or refused, wrong-type and out-of-range values emptied, unknown properties dropped.
4. **5.4 Prompt tool section and guard:** `ActionsPrompt` gets the fenced tool block (V1; prompt version `actions2`, new snapshot), the parser reads `arguments`, `ActionGuard` runs on tool fields. Tests: snapshot, the block never carries a server `instructions` text, a URL or a token; guard cases on tool fields; the regression corpus gets tool cases with a fake catalogue.
5. **5.5 Dynamic layout and execution:** `ActionCardLayout.dynamic` from iteration 5, the schema snapshot in `proposed_json`, the re-check at the end of the hold (`schemaChanged`, `notFound`), `tools/call` with exactly the card's values, the hold of V3 as accepted in iteration 5. Tests: nothing reaches the fake server before the hold ends or after a changed fingerprint; the sent arguments equal the card's values byte for byte.
6. **5.6 `MCPCatalog` with Linear and Asana** (URL, hosts, registration, `allowedTools: .named` with only their create tools, `ToolLayout` matching prototype card s1 and the iteration 5 Asana card, the layout's expected properties and the `schemaChanged` rule), the Asana fixed-port redirect if required and the owner's registration. **5.7** Docs, evidence, gallery scenes for the dynamic card (every iteration 5 state), the Linear/Asana rows and cards.

### Phase 6: Zapier and Make MCP (D19)

1. **6.1 Re-check of step 0.3**, recorded in the PR: the findings of 0.3 (URL, authorization, tool shape, free-text arguments, what the server exposes, limits) still hold, and the owner's answers to any 0.3 question are applied. **6.2** Catalogue entries (no layout: every tool is a dynamic card), connect, the tool list and cap line in Connected apps per iteration 5, Disconnect. Tests: a scripted Zapier-like and Make-like server (tool list changes, removed tool, cap reached), the secret URL never logged or shown in full. **6.3** Docs (a short how-to in `docs/`), evidence, gallery.

### Phase 7: Jira Cloud

1. **7.1 Connect sheet** from iteration 5; site validation (`https`, `*.atlassian.net`), `GET /rest/api/3/myself` check, token stored.
2. **7.2 `JiraConnector` (Cloud):** create metadata for the project and type (required fields; `components` → `needsField`), assignable-user search for the assignee (by the speaker's name; no unique match → Unassigned), `POST /rest/api/3/issue` with an ADF description built in code (no Markdown passed through) after the 6 s hold, Remove. Tests: ADF golden, required-field mapping.
3. **7.3 Docs and evidence**, gallery scenes for the Jira row and the not-connected card.

### Phase 8: Jira Data Center / Server (D12 = B)

1. **8.1 Edition detection and connect sheet** (iteration 5): a typed `https` host, `GET /rest/api/2/serverInfo` to tell Data Center from Cloud, PAT stored; no "ignore certificate" option.
2. **8.2 `JiraDataCenterConnector`** (shares field mapping with Cloud, REST v2, wiki-text description built in code, user search by name). Tests: v2 request bodies, wiki escaping, a Cloud URL typed into the Data Center sheet is routed to Cloud.
3. **8.3 Docs and evidence** (the owner tests on a real Data Center if one is available; else marked not tested).

### Phase 9: Slack (D3 = C, D21 = A)

1. **9.1 Route decision:** Slack's official remote MCP server (if it exists with a post-message tool and allows a native client) or the Web API with OAuth; recorded with the reason; the card is the native one from iteration 5 either way. **9.2** `SlackConnector` (or catalogue entry + `ToolLayout`): channel and person pickers, `chat.postMessage` as the user after the 10 s hold. Tests: request bodies, mention escaping (no `@channel`/`@here` from the model; the guard strips them), error mapping. **9.3** Docs, evidence, gallery.

### Phase 10: HubSpot and Salesforce (D3 = C, D21 = A)

1. **10.1 Route decision per app** (official remote MCP vs REST) as in 9.1, and the object used to log the meeting. **10.2** `HubSpotConnector`: record pickers (contact, company, deal by name), the "Save to <CRM>…" button and card (R2: `ActionSource.crmLogCard`, the summary as an editable field, `origin = 'manual'`) and the follow-up task (a model proposal) after the hold. **10.3** `SalesforceConnector`: login and `instance_url` from the token response only, the logged meeting from the "Save to <CRM>…" card (R2) and the follow-up Task linked to Contact/Account/Opportunity, SOQL with bound parameters only. Tests: bodies, SOQL escaping, instance host allowlist from the token only, the logged meeting carries exactly the card's summary field (an edit is sent as edited). **10.4** Docs, evidence, gallery.

### Phase 11: Webhook, "Send to <automation>…" (D2 = C, D19, D20 = B)

1. **11.1 `WebhookConnector`:** named webhooks in Connected apps (add with the sentence of what leaves, rename, test with a sample payload, remove), URL and secret in the Keychain (`webhook:<uuid>`), HTTPS only, the host of the pasted URL only, the JSON payload under "Network and secrets" (card fields, meeting title and date, quote and speaker; never the transcript or the notes), the timestamp and HMAC-SHA256 signature headers when a secret is set, 2xx = done, after the hold accepted in iteration 5. **11.2** `SendToAutomationMenu` on every waiting card and `ActionSource.sendToAutomation`. Tests: payload golden (the quote and speaker present, no transcript or notes text, no field the card does not show), signature vectors over timestamp and body, http URL refused, redirect refused, the menu hidden with no webhook. **11.3** Docs (a short how-to for Zapier, Make and n8n webhooks in `docs/`), evidence, gallery.

### Archive step

After Phase 11 merges: move this spec's Delta into the capability specs it modifies (minimal HUD OD-9, notes explorer tabs and sidebar, settings-ia-v2 sidebar) with a one-line pointer here, per the delta format.
