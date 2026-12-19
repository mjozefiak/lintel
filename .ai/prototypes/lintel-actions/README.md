# lintel-actions: post-meeting actions (prototype, iteration 4, accepted by the owner 2026-11-26)

Clickable HTML prototype for the owner's vision of 2026-11-26: after a meeting you get **ready-to-run actions**, not a to-do list. The email is already written, the meeting is already set up, the Jira ticket is already filled in. You check each one and approve it with one click, all in one place. **Nothing here is decided until the owner picks it** (owner rule 2026-11-19: no default is accepted for actions or chat). This is design only, with no Swift code and no spec. The spec comes after the owner accepts the prototype and after the detection-quality spike (brainstorm decision 9).

- Open: `cd .ai/prototypes/lintel-actions && python3 -m http.server 8771 --bind 127.0.0.1`, then `http://127.0.0.1:8771/index.html`. Opening `index.html` directly also works.
- Built on the accepted direction sketch `.ai/prototypes/lintel-direction` (owner decisions 2026-11-24: notes explorer as the main view, the working ring, warm neutrals, Verdigris only on the primary button, the selection and live state, neutral links, Notes · My notes · Transcript tabs) and on spec #255 (`.ai/specs/2026-11-24-notes-explorer-main-window.md`). The tokens and primitives are copied unchanged from `lintel-direction/lintel.html`.
- Toolbar (not part of the design): screen, state, **Account** (Google/Microsoft, connector (MCP), no account; Q1 and Q2 decided), theme, language (EN/PL), text size (M/L/XL), Reset.
- Query: `?screen=note|inbox|apps|after&tab=notes|actions|mine|transcript&pop=a1..a5&phase=proc|ready&state=ready|finding|none|done|errors|offline&mail=acct|mcp|nomail&theme=light|dark&lang=en|pl&ts=m|l|xl&sel=a1..a5|s1|s2&chrome=0`.
- All names, addresses, companies and data are fictional (`*.example`).

> **Iteration 5 (spec #381, step 0.1, accepted by the owner on 2026-12-10) is in `index-v5.html`.** Iteration 4 (`index.html`, `actions.js`) is unchanged and stays openable. See "Iteration 5" at the end of this file.
> **Iteration 6 (LIN-49 / #425, the new Stage 1 screens, owner acceptance pending, except variant v2 of "Needs you" and the file promise, approved 2026-12-19) is in `index-v6.html`.** Iterations 4 and 5 are unchanged. See "Iteration 6" at the end of this file.

## What you can click

- **Meeting note → Notes tab** (Q4): the meeting always opens on Notes. A task that has an action shows a small icon (mail, calendar, ticket, or a check when done, amber while it needs you). Pointing at the task for about half a second, or focusing it with Tab, opens a card with the action's details and **Show in Actions**. Esc closes it.
- **Meeting note → Actions tab**: five actions from "Client call: Nordlys Energy". Click a row to open its card. The fields are editable in place. **Send** starts a 10-second countdown with **Undo**. "Add to Calendar" and "Create in Jira" finish at once and show Undo for 6 seconds. **Dismiss** greys the row out and offers Restore. **Show in Transcript** jumps to the sentence the action came from. ⌘↩ approves and ⌘⌫ dismisses the open card. After each approval the next card that needs you opens.
- **Other speaker** (a4): Ingrid said an email address. The card says who asked, leaves **To** empty, and Send asks you to add the recipient.
- **Unsure speaker** (a5): two people were on the same microphone. The card asks "Who will do it?" (You, Marek Lis, or No one, dismiss). The assignee fills in from the answer.
- **States**: Finding (ring closing and placeholder rows), None found, All done (results with "Open in Jira / Calendar / Gmail" links), Errors (no internet for mail, Jira needs a component), Not connected (Jira not connected, Google sign-in expired; the draft stays).
- **Actions inbox** (Q3 = C: the Actions tab plus this inbox in the sidebar): one list of every waiting action across meetings, with the card on the right.
- **Connected apps** (Settings): Google, Calendar on this Mac, Microsoft 365, other mail through a connector, Jira, Linear, Asana (Q13).
- **After the meeting** (Q10): once the audio is saved, the pill shows only the closing ring (#273 pill family, OD-9); hovering says "Writing notes" / "Finding actions". When notes and actions are both ready it becomes "Ready · 5 actions · Open ✕". No macOS notification. The screen plays the sequence on open ("Play again"); the caption switches the phase. After 8 s the pill goes and a dot stays on the menu bar ring until the actions are opened (Q15 = B).

## Decisions applied

From the 2026-11-23 brainstorm (not asked again), as the 2026-11-26 decisions below amend it: actions before chat; **approval is always a click, for every action** (the 2026-11-23 "always allow" graduation for actions that affect only the user is replaced by Q11: not in v1); actions are found by the provider that writes the notes; the other-speaker guard takes no recipients, links or attachments from someone else's words; when the speaker is uncertain, the card asks; Jira uses an API token in the Keychain; MCP only from a Lintel-curated list. The 2026-11-23 v1 targets for mail and the calendar (a draft in the user's mail client, EventKit only) are replaced by Q1 and Q2 below.

**Owner decision 2026-11-26 (Q1, mail)**: the main path sends from Lintel through a connected **Google or Microsoft** account. Sending through an **MCP mail connector** from the curated list is an extra path. **Open as Draft** is always the fallback. If Google or Microsoft app verification blocks for long, start with the paths that need no verification (MCP, draft). The OAuth research is in `.ai/specs/research/2026-11-26-actions-mail-oauth.md`.

**Owner decisions 2026-11-26 (Q2–Q4)**:
- **Q2 = A + D.** Events with guests go through the connected Google/Microsoft account, later also through a calendar connector (MCP). EventKit (Calendar on this Mac) is only for events without guests. Without an account, the event goes to Calendar on this Mac and the invitation opens as an email draft with an `.ics` file (toolbar "Account → No account").
- **Delivery order for sending:** draft → Microsoft → Google (the owner starts Google verification now, in parallel) → MCP.
- **Q3 = C.** The Actions tab in the note plus the Actions inbox in the sidebar.
- **Q4 = changed by the owner.** A meeting always opens on Notes. A task linked to an action shows, on hover after a short delay, a card with the action's details and a way into the Actions section.

**Owner decisions 2026-11-26 (Q5–Q15)**:
- Q5 = A: one open card at a time, fields editable at once.
- Q6: quote + speaker on the card before approval, plus Show in Transcript. **Nothing is added to the created ticket, invitation or email** (no trace of the source); the fixture descriptions no longer say "Agreed on the client call…".
- Q7 = A (mail held 10 s with Undo; event and ticket undone by deleting). Q8 = A (both buttons filled). Q9: no bulk approval in v1.
- Q10 = changed by the owner: the pill after the recording (above), no macOS notification.
- Q11: "ask less" is **not in v1**: the state, the offer and the Settings section "When Lintel may act without asking" are removed.
- Q12 = A. Q13 = Linear + Asana (+ the mail connectors). Q14 = A (detection runs by itself after the notes).
- **Q15 = B**: the Ready pill goes after 8 s, then a dot on the menu bar ring until the actions are opened; no macOS notification.

**Owner decision 2026-11-26 (detection model, after the spike in PR #347)**: the built-in local model produces **the same full cards as Claude**, with every field filled, although the spike measured more wrong fields locally. The spike's suggested hybrid (local cards without prefilled fields) is not taken. The field and quote guard still applies, and approval is always a click. The prototype therefore shows one card design whichever provider writes the notes.

**The owner accepted the direction on 2026-11-26.** Next: the spec (no spec in this PR), built on this prototype and the detection spike (PR #347).

## Shape (om-ux-shape, short)

**Recommendation.** After notes are written, Lintel lists the meeting's actions as cards in the note, with one card open at a time. Each card shows the sentence it came from and who said it, the exact fields that will be sent, and one filled button that names the result ("Send", "Add and Invite 2 People", "Create in Jira"). The decisive trade-off is one open card at a time against seeing everything expanded. It keeps a single primary button on screen and makes each approval a real check, at the cost of one click to open each card.

**Problem.** Tasks agreed in a meeting have to be re-typed into mail, the calendar and Jira, and some get lost. Competitors either push items automatically by rules (Circleback to Linear, Fireflies to Jira and Asana) or only save drafts (Fireflies' Email Assistant). Neither documents a pre-approval card that shows the quote (`.ai/specs/research/2026-11-26-actions-competitors.md`). Wrong owners are the main complaint in this market (market scan 2026-11-23).

**Outcome.** The user handles a meeting's follow-ups from Lintel within the hour, without opening other apps. Signal (local only, no telemetry): approved ÷ (approved + dismissed + left waiting) per meeting, and how much a field was edited before approval. Guardrail: nothing goes to another person without a click, and no recipient comes from another speaker's words.

**Now.** Mail, a calendar event (just for you or with guests), a Jira ticket and one curated connector (Linear) as cards; edit in place; approve, dismiss, restore and undo; evidence with the speaker; the other-speaker and unsure-speaker cards; errors and not-connected states that keep the draft; the Connected apps page.
**Later.** More connectors, bulk approval (if the owner wants it), learning from edits, actions from dictations, chat over notes (its own brief).
**Not doing.** Automatic sending to other people; taking addresses or links from another speaker; local stdio MCP servers; tools from servers outside the curated list.

**Riskiest belief.** That detection finds the right actions with the right owner often enough for "approve" to beat "write it yourself". The parallel spike (brainstorm decision 9) measures this. If most cards need heavy edits, the cards become prefilled drafts and the copy stops saying "ready".

## Open questions for the owner

None. Q1–Q15 are decided (above).

## Design notes

- **Two filled buttons on the note screen** (Record Meeting + approve): kept, owner Q8 = A.
- **Speaker labels are gender-neutral** ("Ty:" / "You:"). Polish verbs never assume the user's gender.
- **No timestamps in notes** (owner 2026-11-19). The card shows the quote and "Show in Transcript", with no time.
- Calendar conflict checks are not shown: write-only calendar access cannot read events. Through a Google or Microsoft account it becomes possible (Q2).

## Evidence limits

The prototype is HTML that represents native controls, so fonts and controls are approximate. Checked in Chrome: light and dark, EN and PL, every state, and the approve, undo, dismiss, restore and speaker-choice flows. Iterations 2–4 also checked: the task hover card and Show in Actions, the no-account event card, the pill sequence and the 8 s dot. Not checked: XL text on every state, VoiceOver, Increase Contrast. Competitor UIs were not inspected directly, only their documentation (see the research file).

## Process note (om-mockup-prototype)

The brief asks for a prototype in the style of the accepted app design, in `.ai/prototypes/lintel-actions/`, so this prototype departs from the skill's defaults on purpose: it uses the brand tokens instead of a neutral wireframe, and a single folder instead of `revision-NNN` with `prototype.json`. Each iteration is a commit on `docs/actions-prototype`. The toolbar's **Reset** button returns to the start of the selected state and clears your edits. Synthetic panels were not used: the owner is the reviewer. Every simulated value is fictional and is not research evidence.

## Iteration 5 (spec #381, step 0.1, accepted by the owner with the answers I1–I25 on 2026-12-10)

Open: `cd .ai/prototypes/lintel-actions && python3 -m http.server 8771 --bind 127.0.0.1`, then `http://127.0.0.1:8771/index-v5.html`. It is the iteration-4 prototype plus everything step 0.1 of the spec lists. The code is `actions-v5.js` (the iteration-4 core, with hooks), `v5-copy.js` (EN and PL strings and fictional data), `v5-cards.js`, `v5-apps.js`, `v5-settings.js`, `v5.css`. No build step. All names and addresses are fictional (`*.example`). Google and Microsoft consent pages are not drawn: Lintel's own waiting and failed sheets describe the browser step.

**Owner rule: the agent decided nothing here.** The first version of this iteration showed every open choice as a variant (questions I1 to I25, `DECYZJA-actions-proto.txt`). The owner answered on 2026-12-10; the variants and their tags are gone and each screen shows the answer (next section). Nothing is left open in the prototype. **The owner accepted iteration 5 with these answers on 2026-12-10** (spec amendment 1, PR #390). One later owner decision changed its copy: round 5 H2 (2026-12-10) added the sentence "Suggestions use tasks from your Zapier plan, also these checks." (PL "Propozycje zużywają zadania z Twojego planu Zapiera, także te sprawdzenia.") to the Zapier suggestions connect sheet (`v5-apps.js`, `zapierAgent`).

Query (adds to the iteration-4 one): `errSel=timeout|serverError|forbidden|rejected|notFound|rateLimited|schemaChanged|schemaNative|unsupportedField|unknownOutcome`, `item=nordlys|sync|pipe|old`, `screen=note|inbox|apps|settings|after`, `svc=google|microsoft|jira|linear|asana|zapier|zapierAgent|make|hubspot|salesforce|slack|webhook|webhookEdit|disconnect|remove|missing` with `ph=start|waiting|failed|limit|admin|testing|insecure|ok`, `ed=cloud|dc`, `auth=oauth|url` (Zapier only), `zp=open`, `zag=on|off` (Zapier suggestions), `crm=hubspot|salesforce|both|none`, `hooks=none|one|several`, `sum=yes|no`, `det=none|failed|needsWriter`, `mac=strong|strongdl|weak`, `mail=acct|both|nomail` (R3: there is no `mcp`), `sendFrom=last|google|microsoft`, `days=1|7|30|forever`, `cal=on|off`. The old `q=` and `i1=`…`i25=` parameters are ignored.

### Decisions of iteration 5 (owner, 2026-12-10)

Recommendations were taken unless marked "changed".

| Q | Decision |
|---|---|
| I1 | The vendor's tool title sits in the "via" line: "It runs “<title>” with exactly these fields." |
| I2 | **Changed.** A native card whose schema changed (`schemaNative`) becomes the standard dynamic form with the notice "Check each field", and it can be approved. |
| I3 | **Changed.** A free-text argument that the vendor's AI reads is flagged with a warning on the field; the card can be approved. The tool stays offered in Connected apps. |
| I4 | **Changed.** "Save to <CRM>…" is not offered for a meeting without an Actions tab (no detection ran, D15). It exists only on the Actions tab of a meeting with actions. |
| I5 | A manual CRM card does not count in the inbox, the sidebar count, the pill or the dot. |
| I6 | The summary field is empty with a hint when the notes have no summary. |
| I7 | "Not now" asks once. After it, only the quiet bar "Actions are paused" in Settings → Meetings, and the Actions tab points to Settings. |
| I8 | The writer choice sits inline in the meeting's Actions tab. |
| I9 | The hold toast counts down: "Creating in Jira in 6 s". |
| I10 | The empty address hint is long and names the setting. |
| I11 | Error copy: title plus explanation, buttons depend on the code. |
| I12 | A failed detection shows in the Actions tab with "Try Again". |
| I13 | No per-tool switches for Zapier and Make. |
| I14 | Webhooks are in the "Automations" group with Zapier and Make. |
| I15 | **Own answer.** Settings → Connected apps has "Send emails from": Last used (default), or one of the two accounts. The mail card's "Sends from" menu always lets you change it, and the card never waits for a choice. (Where the setting sits was not specified: it is in Connected apps, under Email and calendar, while two accounts are connected.) |
| I16 | The event card has no account menu: the picked calendar decides. |
| I17 | "Send to <automation>…" is a button in the button row (a menu of names when there are several). |
| I18 | "Missing an app?" opens a problem report with the subject "Missing app:". |
| I19 | A long schema shows required and filled fields first, the rest folded ("Show N more fields"). |
| I20 | An unsupported optional field is left out, with one line. A required one stays visible and blocks the card (`unsupportedField`). |
| I21 | A dynamic card holds 10 s before it runs. |
| I22 | **Changed.** "Keep done actions in the inbox for": 1, 7, 30 days or forever (default 7). |
| I23 | A Zapier suggestion that was not turned on says so in a notice on the card. |
| I24 | **Changed.** One click, "Enable and Run in Zapier", with the 10 s hold. Undo during the hold turns nothing on (the toast says so). |
| I25 | "Zapier suggestions" is its own row in Connected apps with its own Connect or Disconnect. |

### What was added

- **Dynamic card from an MCP schema (D19).** One field renderer draws every field type: text, long text, choice, date, date and time, people, number with limits, switch, list, fixed value and an unsupported field. Required fields carry `*`. Examples: Zapier "Add lead to Google Sheet" (all types, required "Deal size" left empty because it was not said), Make "Create Trello card" (17 fields, two unsupported; folded), a Zapier AI free-text card (flagged field). The "via" line, the 10 s hold and the errors below are drawn on it.
- **More cards:** HubSpot task and Salesforce task ("Create in <CRM>"), Slack message, Asana task, and the manual "Save to <CRM>…" button with the notes' summary as a visible, editable field (R2). Two new meetings in the list: "Pipeline review: Q1 deals" (all the above) and "Quarterly check-in with Fjord Logistics" (no detection, D15, no Actions tab).
- **Errors (every code of the spec, plus D14).** Toolbar row "Error on the open card". `unknownOutcome` uses the D14 copy verbatim with Open <app> and Try Again. `schemaNative` is the one that is not an error any more: the card turns into the standard form (I2).
- **Detection states (D15, D8, R1).** Quarterly check-in with no detection (no Actions tab), failed detection, needs a writer.
- **Two mail accounts (D17 = B).** "Sends from" is a menu on the mail card when Google and Microsoft are both connected, preselected by the Settings choice (I15).
- **Zapier in two modes (owner decision Z1).** *Managed*: the dynamic card from the schema (p1, p6). *Suggestions* (agentic): a separate connector with its own card look (p7, "Create page in Notion"): a header with the two app tiles and "fields checked in Zapier just now". The model may suggest an action you have not turned on in Zapier; the card says so, and one click enables and runs it. Toolbar switch "Zapier suggestions" and `zag=off` show the meeting without it. Make is toolbox only, connected by pasting a token like Jira (Z2, Z3).
- **"Send to <automation>…" (D19, D20).** The button or menu on a card, the sentence of what leaves (fields, title, date, quote and speaker; not the transcript or notes) and a 10 s hold that ends with "Sent to <name>".
- **Connected apps.** Groups Email and calendar (with "Send emails from"), Work tools, Automations; Zapier (managed) with its tool list and the cap of 40; Zapier suggestions; Make; HubSpot, Salesforce, Slack; webhooks (add, edit, test, remove).
- **Connect sheets.** Google (waiting, failed, the unverified-app limit), Microsoft and Salesforce and Slack (admin consent with "Copy Request for Admin"), Jira Cloud and Data Center (insecure address, wrong token), Linear, Asana, HubSpot, Zapier and Zapier suggestions (OAuth and secret link, both labelled "pending step 0.3": not an owner question), Make (paste a toolbox token), add and edit a webhook (https only, test), Disconnect and Remove (Cancel is the default), "Missing an app?".
- **Settings → Meetings.** "Find actions after each meeting" (D4, on), the writer (D8/R1: download offer with its size first on a Mac that can run the model, Claude with the D11 sentence, My server on this Mac only with the address and probe, "Not now"), keep done actions in the inbox (D9) and "Use my calendar for meetings" (D23).
- **Hold wording (D6 = B)** for tickets, records and events with guests, and the empty address hint (D1 = D, D23 off).

The prototype starts with "My calendar" On so the iteration-4 cards keep their addresses. The product default is Off (D23). The toolbar shows both.

### Rows for the "Every screen and state" table of spec #381 (added on acceptance, not in this PR)

| Prototype (`screen` / other) | What it shows | Built as | Gallery scene |
|---|---|---|---|
| `note`, `item=pipe`, tab Actions | Dynamic cards from a schema: every field type, required `*`, folded long schema, unsupported fields, via line, hold | `ActionCardView` field renderer | `actions.card.dynamic` (all types, long, unsupported) |
| `errSel=<code>` | Each connector error on its card, D14 copy for `unknownOutcome`; `schemaNative` as the standard form with a notice | `ActionCardView` error notice | `actions.card.error` (one per code) |
| `item=pipe`, `crm=…` | "Save to <CRM>…" and its manual card with the summary field | manual record card | `actions.card.crm-manual` |
| cards p3, p4, p5 | HubSpot or Salesforce task, Slack message, Asana task | typed cards | `actions.card.crm-task`, `.slack`, `.asana` |
| card p7 | Zapier suggestion not turned on: notice, one-click enable and run | typed card | `actions.card.zapier-suggestion` |
| `item=old&det=…` | No detection (no Actions tab), failed detection, needs a writer | `ActionsTabView` states | `actions.tab.detection` |
| `mail=both` | "Sends from" menu on the mail card, "Send emails from" in Settings | mail form, Settings pane | `actions.card.mail-accounts` |
| `hooks=…` | "Send to <automation>…" and its hold | card button | `actions.card.webhook` |
| `screen=apps` | Connected apps groups, Zapier and Make tools, Zapier suggestions, webhooks | Settings pane | `settings.apps` |
| `screen=apps&svc=…&ph=…` | Every connect sheet, webhook sheet, Disconnect, Remove, Missing an app | sheets | `settings.apps.sheet.*` |
| `screen=settings` | Meetings pane: find actions, writer, download offer, inbox days, calendar | Settings pane | `settings.meetings.actions` |

### Evidence limits (iteration 5)

Checked in headless Chrome and a browser session in light and dark, EN and PL: every error code, every connect sheet and its phases, the detection and Settings states, the cards, the two-account mail card and the "Send emails from" setting. Evidence screenshots are in `evidence-v5/` on the author's machine and not committed. Not checked: text size L and XL on the new screens, VoiceOver, Increase Contrast, Reduce Motion. The prototype does not model real Google, Microsoft or MCP behaviour.

## Iteration 6 (LIN-49, GitHub #425, E1-02): the new Stage 1 screens. Proposal, owner acceptance pending

Open: `cd .ai/prototypes/lintel-actions && python3 -m http.server 8771 --bind 127.0.0.1`, then `http://127.0.0.1:8771/index-v6.html`. Iterations 4 (`index.html`) and 5 (`index-v5.html`) are unchanged and stay openable: iteration 6 is only new files (`index-v6.html`, `v6.css`, `v6-copy.js`, `v6-states.js`, `v6-cards.js`, `v6-models.js`, `v6-shell.js`) that load the iteration-5 core and extend it through its hooks. No build step, no network access, no external resource (every request goes to the same local server; `grep` for `http` in the new files finds only fictional `*.example` hosts and the `http://` example of a refused address). All names and hosts are fictional.

**This is a proposal for the owner to accept in this PR.** What the owner decided before (D18, D22, the ADR 0011 amendment of 2026-12-18, "Stage 1: Jira Cloud only, Zapier managed only") is applied as decided. What the spec and ADR leave to this mock-up (wording, look, the cut-answer warning, the 30-minute marker) is marked **Proposal** in the caption under each screen, and every guess of mine is marked **Assumption** below.

### What was added

1. **Apple Reminders card and permission** (D18). A new item "Hiring check-in: design team" (`item=rem`) with two reminder cards: a ready one, and one that needs you. Title, due day and list are editable. The line under the form says Lintel adds a reminder only when you approve it. macOS asks for full access on the first click on Add to Reminders (drawn as an approximation, labelled as one); "Don't Allow" leaves the card with an "access is off" notice and Open System Settings; the done state has Undo for 6 seconds. Settings → Connected apps has a new "Reminders on this Mac" row (not asked / allowed / off).
2. **Event with no length said** (spec row): the event card shows 30 minutes with a "Lintel's suggestion" chip, the sentence "Nobody said how long. Lintel suggests 30 minutes. Change it if you like.", and a length menu.
3. **"Some tasks may be missing"** above the task list with **Search Again** and **Show Notes**: idle, searching, and searching did not help.
4. **Settings → AI assistant** (new screen) with every route in one place: built-in model, Ollama, LM Studio, Claude through your own `claude` program, Claude with an API key, your own HTTPS server, and a "What leaves this Mac" panel that follows the choice. Ollama and LM Studio each have: running, not running, no model, checking. A narrow-window variant is included.
5. **Claude API key sheet**: provider, key field, where the key is kept (keychain only), what is sent (and "Never audio or dictionary terms"), pay-per-use, Test Connection (sends the key only), and four errors: key not accepted, no access to the model, out of credit or too many requests, no internet.
6. **Own HTTPS server sheet and consent**: the address, the key, the **host name in large type before anything is sent** ("Lintel will send to ai.brightline.example"), the consent list, and the errors: http refused, redirect refused, not reachable, key not accepted. A long host name is shown in full in the host box and cut in the middle on the button.

Toolbar (not part of the design): "Jump to a state" list, captions on/off, and the per-screen switches. `chrome=0` hides the toolbar (the screenshots use it). Every state has a direct link through URL parameters.

### Decisions applied (and where they come from)

| Decision | Source | Where it shows |
|---|---|---|
| Apple Reminders is allowed; full access is asked on the first approve; Undo removes exactly that reminder; the title and due date are what is sent | spec `2026-12-09-post-meeting-actions` D18 (PR #496) | Reminders card, macOS question, Settings row |
| Own AI server over https with a key: https only, redirects refused, the exact host named in the notice, key only in the Keychain, connection test only on click and carrying the key but no content, no silent fallback, choosing the recipient is the consent | D22 and the ADR 0011 amendment of 2026-12-18 | own-server sheet, key sheet, AI assistant footer |
| Never sent to a remote recipient: audio and dictionary terms | D22 | both sheets ("Never audio or dictionary terms") |
| "With a key you pay per use" and "the host may not be the last recipient" are named as weakenings | ADR 0011 | both sheets |
| Event with no length said: 30 minutes, marked as Lintel's suggestion | spec row | event card |
| Model's answer cut: warning line plus a re-search button; the look and EN text come from the mock-up | spec row | "Some tasks may be missing" |
| Claude by two routes: the user's own `claude` program and an API key | owner answer | AI assistant pane |
| Jira Cloud only; Zapier managed only | owner answer, Stage 1 | the Cloud/Data Center switch and the Zapier suggestions row are gone from Connected apps in this iteration |
| Calendar consent: "Lintel adds an event to your calendar only when you approve it." / "Lintel dodaje wydarzenie do Twojego kalendarza dopiero wtedy, gdy je zatwierdzisz." | DECISIONS round 4 | the consent line of the event card |
| Q2 = B1 route badges plus the new `coming` status | owner answer | **Not applied to app screens.** B1 and `coming` are the website catalog model, not an app-screen concept (see assumptions) |

### Assumptions (marked "Assumption" so the owner can reject them)

- A reminder is created **at once** with Undo for 6 seconds, like an event without guests. The spec does not say whether Reminders hold like mail.
- "Needs you" for a reminder means an **unclear day** ("by next Friday" can be two Fridays): Lintel does not guess, leaves the day empty and blocks the button until you choose a day or "No day, add it anyway".
- The macOS question is drawn from the purpose string; macOS has no write-only access for reminders (unlike calendar), so the system asks for full access. The real wording belongs to macOS.
- The key sheet's closed error set is four codes (not accepted, no access, out of credit or too many requests, offline). A real server may say more.
- Cards you edited or approved survive a re-search (the strip says so).
- The AI assistant pane lives in Settings (the iteration-5 footnotes already say "Change it in AI assistant"); the placement is not decided.
- Ollama (port 11434) and LM Studio (port 1234) behaviour and wording come from their documentation, not from a running app: Ollama loads a model on demand, so its real "empty" state is "no model downloaded" (the fix is `ollama pull <model>`); LM Studio lists only loaded models when just-in-time loading is off, which is what "no model loaded" means.
- The B1/`coming` badges are not drawn on app screens (see above).

### Proposals for the owner (wording and look that the spec leaves open)

- The 30-minute marker: a "Lintel's suggestion" chip next to the time plus one explanatory sentence. The 30 minutes are decided; the mark and its wording are not.
- The EN warning text "Some tasks may be missing" (alternative: "Lintel may have missed some tasks"). The PL text is the owner's.
- What happens after a failed second search: the strip says searching again found nothing more and points to Notes. A third search is allowed.
- Whether typing a different host later asks anything (ADR 0011, "Not decided here"). Until decided it asks nothing; the mock-up does the same.
- A Reminders analogue of the calendar consent sentence: "Lintel adds a reminder to Reminders only when you approve it."
- The inline "who writes the notes" choice in the Meetings pane (iteration 5) does not yet list the new routes; it should read from the AI assistant pane.

### Keyboard and checks

Tab reaches every new button in reading order; while a sheet or the macOS question is open, the window behind it is not reachable (`inert`) and Esc closes a sheet. Typing in the address or key field enables Test Connection, names the typed host and clears an old result. Checked in headless Chrome: all new flows (approve → macOS question → allow or deny → try again, the day choice, Search Again, Check Again, both sheets from Add Key / Set Up through test and save, Esc) pass, there are no console errors, and the only origin requested is the local server.

### Evidence

`screenshots-v6/` holds every state below in 4 variants (EN and PL, light and dark), named `<id>-<lang>-<theme>.png`; states marked **XL** also have `<id>-xl-<lang>-<theme>.png` at text size XL. `screenshots-v6/INDEX.md` says what each shows. The PNGs here are palette-compressed (256 colours) to keep the PR small; the full-colour originals are on the author's machine. The list of states is `v6-states.js` (it also feeds the "Jump to a state" list).

| State (id) | Query |
|---|---|
| `reminders-ready` (XL) | `screen=note&tab=actions&item=rem&sel=r1` |
| `reminders-needs-you` | `screen=note&tab=actions&item=rem&sel=r2` |
| `reminders-access-request` (XL) | `screen=note&tab=actions&item=rem&sel=r1&dlg=1` |
| `reminders-access-denied` (XL) | `screen=note&tab=actions&item=rem&sel=r1&rperm=denied` |
| `reminders-done` | `screen=note&tab=actions&item=rem&sel=r2&state=done&rperm=allowed&rtoast=1` |
| `settings-reminders-not-asked` | `screen=apps&rperm=before` |
| `settings-reminders-allowed` | `screen=apps&rperm=allowed` |
| `settings-reminders-denied` | `screen=apps&rperm=denied` |
| `event-length-suggestion` (XL) | `screen=note&tab=actions&sel=a2&h30=on&tall=1` |
| `actions-missing-idle` (XL) | `screen=note&tab=actions&sel=none&trunc=idle` |
| `actions-missing-searching` | `screen=note&tab=actions&sel=none&trunc=searching` |
| `actions-missing-no-help` | `screen=note&tab=actions&sel=none&trunc=failed` |
| `ai-overview` (XL) | `screen=ai` |
| `ai-ollama-not-running` (XL) | `screen=ai&ollama=down&chosen=ollama` |
| `ai-ollama-no-model` | `screen=ai&ollama=nomodel&chosen=ollama` |
| `ai-ollama-checking` | `screen=ai&ollama=checking&chosen=ollama` |
| `ai-lmstudio-not-running` (XL) | `screen=ai&lms=down&chosen=lms` |
| `ai-lmstudio-no-model` | `screen=ai&lms=nomodel&chosen=lms` |
| `ai-narrow` | `screen=ai&ollama=down&chosen=ollama&narrow=1` |
| `ai-claude-key-saved` | `screen=ai&key=saved&chosen=key` |
| `claude-key-empty` (XL) | `screen=ai&sh=claudekey&sp=start` |
| `claude-key-filled` | `screen=ai&sh=claudekey&sp=filled` |
| `claude-key-testing` | `screen=ai&sh=claudekey&sp=testing` |
| `claude-key-works` | `screen=ai&sh=claudekey&sp=ok` |
| `claude-key-rejected` (XL) | `screen=ai&sh=claudekey&sp=invalid` |
| `claude-key-no-access` | `screen=ai&sh=claudekey&sp=noaccess` |
| `claude-key-no-credit` | `screen=ai&sh=claudekey&sp=limit` |
| `claude-key-offline` | `screen=ai&sh=claudekey&sp=offline` |
| `ai-own-server-saved` (XL) | `screen=ai&srv=saved&chosen=server` |
| `server-sheet-empty` | `screen=ai&sh=server&sp=start` |
| `server-sheet-host-named` (XL) | `screen=ai&sh=server&sp=filled` |
| `server-sheet-testing` | `screen=ai&sh=server&sp=testing` |
| `server-sheet-works` (XL) | `screen=ai&sh=server&sp=ok` |
| `server-sheet-http-refused` | `screen=ai&sh=server&sp=http` |
| `server-sheet-redirect-refused` | `screen=ai&sh=server&sp=redirect` |
| `server-sheet-unreachable` | `screen=ai&sh=server&sp=unreachable` |
| `server-sheet-key-rejected` | `screen=ai&sh=server&sp=badkey` |
| `server-sheet-long-host` | `screen=ai&sh=server&sp=ok&long=1` |
| `needs-reason-person` (XL) | `screen=note&tab=actions&item=ny&sel=n1&tall=1` |
| `needs-reason-speaker` | `screen=note&tab=actions&item=ny&sel=n2&tall=1` |
| `needs-reason-words` | `screen=note&tab=actions&item=ny&sel=n3&tall=1` |
| `needs-confirmed` | `screen=note&tab=actions&item=ny&sel=n1&conf=n1&tall=1` |
| `needs-list` | `screen=note&tab=actions&item=ny&sel=none` |
| `needs-list-one-confirmed` | `screen=note&tab=actions&item=ny&sel=none&conf=n1` |
| `file-promise-mail` (XL) | `screen=note&tab=actions&item=fp&sel=f1&tall=1` |
| `file-promise-no-name` | `screen=note&tab=actions&item=fp&sel=f2&tall=1` |
| `file-promise-text-says-attached` | `screen=note&tab=actions&item=fp&sel=f3&tall=1` |
| `file-promise-slack` | `screen=note&tab=actions&item=fp&sel=f4&tall=1` |
| `file-promise-list` | `screen=note&tab=actions&item=fp&sel=none` |


New query parameters: `item=rem`, `rperm=before|allowed|denied`, `dlg=1` (the macOS question), `rtoast=1`, `h30=on|off`, `trunc=off|idle|searching|failed`, and for the AI assistant `screen=ai` with `chosen=mac|ollama|lms|cli|key|server`, `ollama=` and `lms=running|down|nomodel|checking`, `key=none|saved`, `srv=none|saved`, `sh=claudekey|server` with `sp=start|filled|testing|ok|invalid|noaccess|limit|offline` (key sheet) or `sp=start|filled|testing|ok|http|redirect|unreachable|badkey` (server sheet), `narrow=1`, `long=1`, `cap=0|1` (captions). The iteration-4 and iteration-5 parameters still work; iteration 6 sets `hooks=none` unless you pass `hooks=`, because it is not about webhooks.

### "Needs you" with a reason and a confirmation (PROPOSAL, superseded by variant v2 below)

A new item "Planning call: Fjord Logistics" (`item=ny`) with three cards that wait for you, one for each reason. Every card says **why** in plain words, shows **what Lintel used**, and has **"Everything is right"** next to the approve button, so you can confirm without editing. Everything marked "Proposal" is wording and look for the owner to accept or change; nothing here is a decision.

| Reason (plain words) | Card | What the card says | What "Everything is right" does |
|---|---|---|---|
| A person Lintel is not sure about ("unread person") | Email to Sigrid | "Lintel isn't sure who Sigrid is. The invite has two guests called Sigrid. Lintel chose the one who spoke in this meeting." Lintel used: Sigrid Dahl · sigrid.dahl@fjord.example (from the invite) | Keeps that address. |
| A speaker Lintel could not tell ("unsure speaker") | Jira ticket | "Lintel couldn't tell who said this. Two people shared one microphone… Lintel assumed you." Lintel used: Anna Nowak (you) as the assignee | Keeps you as the assignee. |
| A detail nobody said ("sentence without words") | Reminder | "Nobody said when. The sentence has no day or time, so Lintel left the day empty." Lintel used: no due day | Adds the reminder without a due day. |

States: each reason (`needs-reason-*`), after the confirmation (`needs-confirmed`: the card is Ready, a quiet line says "You confirmed what Lintel used. Nothing was changed.", no "Edited" mark), and the list of several cards (`needs-list`: every row says its reason under "Needs you"; `needs-list-one-confirmed`: one card is Ready, two still wait). Changing a field yourself also makes the card Ready and shows "Edited" (what the L0 note for #419 describes); that one is already in the prototype, not new.

URL: `item=ny`, `sel=n1|n2|n3|none`, `conf=` a list of confirmed cards (for example `conf=n1,n3`). XL text is shown for `needs-reason-person`.

**Open questions (shown under every state in the caption, and for the owner here):**

1. **Is the confirmation saved?** If you read the card again later, does it stay Ready? (Known: a saved card stays "Needs you" when it is read; a change you make may make it Ready, for now with the gate closed.) The mock-up shows the confirmation as kept only because the URL remembers it.
2. **What does "Edited" show after a confirmation with no edit?** The mock-up shows nothing.
3. **May Approve stay on before you confirm?** The mock-up keeps it on (a person can approve right away); the other option is to turn it on only after "Everything is right".
4. **Is my reading of the three reasons right?** I read "unread person" as a person Lintel could not match with certainty, "unsure speaker" as a speaker Lintel guessed, and "sentence without words" as a detail nobody said (here: the day). The spec says an unsure speaker gets the "Who will do it?" card; here Lintel assumes you and you confirm. Which one do we want?
5. **Is a pre-picked person acceptable?** The spec takes an address only from a unique match with the invite; here the invite is ambiguous and Lintel picks one of two, which would need an owner decision.

### "The promise needs a file, the text says nothing" (PROPOSAL, superseded by variant v2 below; from the attachment report lin52)

Lintel adds no attachments, but a promise like "I'll email Sigrid the price list" needs a file, and the mail text may say nothing about one (17 of 35 mails in the holdouts, per the report). New item "Follow-up call: Fjord Logistics" (`item=fp`, fictional) with four cards. Everything marked "Proposal" is wording and look for the owner to accept or change.

| State | What the card shows |
|---|---|
| `file-promise-mail` | The mail text says nothing about a file. Note: **"Add a file: new price list"** (the name comes from a field of the model's answer) and "Lintel doesn't add attachments. Open the draft and add the file yourself." **Open as Draft** is the main button instead of Send; the line under the form says "Opens as a draft in your mail app. Nothing is sent." |
| `file-promise-no-name` | The model gave no name: the note says only **"Add a file"**. |
| `file-promise-text-says-attached` | The second safeguard: the mail text itself says "attached" / "w załączniku". Note: "Lintel doesn't add attachments. This email says a file is attached. Open the draft and add the file yourself, or change the text." The note follows the text: after the sentence is changed, it becomes the file note above. A word like "dołączy cały zespół" does not trigger it. |
| `file-promise-slack` | A message with no draft: the same note (the Slack version), and **Copy Text** instead of Send in Slack. |
| `file-promise-list` | The four cards in the list; all are Ready. |

Send is gone on these cards, and the keyboard shortcut for approve does nothing, so nothing is sent without a file being added by hand. The texts "Add a file: …" and "Lintel doesn't add attachments. Open the draft and add the file yourself." are the proposal from the report; the Slack and second-safeguard sentences are mine, in the same words.

**Open questions (in the caption under every state):**

1. After you add the file by hand, should Lintel know (for example an "I added it" button)? The mock-up shows nothing after the draft is opened, because nothing is known.
2. Is the card **Ready** (as here, with the note) or **Needs you** while the file is missing? A Needs you card would also hold the "Everything is right" button of the other proposal.
3. Where does the file name come from when the model gives none? Here: "Add a file". The model field (`"file": "new price list"`) is a prompt change in LIN-53, not a decision here.

### Variant v2 of "Needs you" and the file promise: APPROVED by the owner on 2026-12-19 (`nv=2`, `v6-needs2.js`)

The owner approved variant v2 with **two corrections**. It replaces the two proposals above (`needs-reason-*`, `file-promise-*`), which stay in the prototype as they were and are superseded; `nv=2` switches v2 on.

- **(a) Two possible people:** nothing is chosen; two buttons with name and address; the choice closes the question. **Choosing is not an edit:** after a choice the card has **no "Edited" mark** (it shows only when you change something yourself). **(b) Send and Open as Draft** stay off until the reason has an answer (a person is chosen, the speaker is confirmed). **(c) "Everything is right"** only where there is something to confirm (the unsure speaker), and it is saved for good ("Confirmed and saved. Lintel keeps this answer.").
- **A reminder with no day is Ready.** Apple Reminders without a due day is a normal card, not "Needs you". There is no question about a day and no "No day" button: a quiet line says "No due day. The reminder is added without one." and Add to Reminders is on. (The earlier v2 asked for a day with three buttons; those two states, `v2-needs-day` and `v2-needs-day-chosen`, are gone.)
- **File promise:** in the list the card is **Needs you** with the reason **"Add a file"**; **Open as Draft is on** (the exception to (b): it settles the matter); there is **no "I added the file" button**, because Lintel cannot check it. Slack stays as in the pull request (Stage 2): no new Slack state, and its card still carries the Proposal mark.
- States (`v2-*`, 8): `v2-needs-person` (XL), `v2-needs-person-chosen`, `v2-needs-speaker`, `v2-needs-speaker-confirmed`, `v2-reminder-no-day`, `v2-needs-list`, `v2-file-list`, `v2-file-mail` (XL). URL: `item=ny|fp`, `nv=2`, `sel=…`, `pick=1|2`, `conf=n2`. (`day=` no longer exists.)
- **Still open:** does the list need a count of what is left? Taken over as it was, not decided by the owner: changing the assignee instead of confirming also counts as an answer (here: yes). The card marks "Edited" for a day typed into the form: that is an edit you made.
- **Closed by the owner's answer:** the choice shows "Edited" (no, it does not); "No day" as a button (no, the card is Ready); whether Lintel should know the file was added (no); whether a card with a missing file is Ready or Needs you (Needs you).
- **Checked (headless Chrome, own file server):** clicking through each path: choosing a person (no "Edited", Ready, both buttons on, the address lands in "To"), a real edit afterwards (the mark shows), "Everything is right" (Ready, no mark), the reminder with no day (Ready, no day question, button on), the file promise (Open as Draft on, no "I added" button, no Proposal mark on the three mail cards); EN and PL, 40 checks, 0 page errors, only requests to the own origin.

### Mail texts promise no attachment (checked)

Lintel adds no attachments, so no example mail may say a file is attached or will be attached. Searched `załącz`, `attach`, `enclos`, `dołączę go` in every script and README of the prototype, and in the visible text and mail fields of all 44 states in EN and PL:

- **Fixed (iteration 6):** the "Sigrid" mail said "W załączeniu nowy cennik. Zastępuje ten z marca." / "Here is the new price list. It replaces the one from March." Both promised a file, and "replaces the one from March" is not in the transcript. Now: "zgodnie z ustaleniami wracam z nowym cennikiem." / "Following up on the new price list we discussed."
- **Fixed in iteration 6 only:** the contract mail to Nordlys' lawyer (`a4`, from iteration 4/5) said "I'll attach it before sending." / "Dołączę go przed wysłaniem." That line would be sent to the recipient. Iteration 6 now says "I will send it as soon as it is ready." / "Prześlę go, gdy tylko będzie gotowy." Iterations 4 and 5 stay unchanged, as accepted by the owner (`actions.js`, `actions-v5.js` still contain the old line; no iteration 6 state shows it as typed text).
- **Left as is:** README line "takes no recipients, links or attachments from someone else's words" (a rule, not an example) and `v5-apps.js` / `v6-models.js` "dołączone/dołączają" (about meetings and dictionary terms, not files).
- **Result of the search over all 44 states × EN/PL (88 pages): 0 hits.** The states of the file-promise proposal below talk about attachments on purpose (the note says Lintel adds none; one example mail says "attached" to show the second safeguard).

### Dates and numbers (checked, not assumed)

- **Weekdays.** Every date with a weekday in the prototype was computed with `datetime`: Fri 27 Nov 2026, Fri 4 Dec 2026, Wed 2 Dec 2026, Mon 14 Dec 2026 and Fri 8 Jan 2027 are right; **12 January 2027 is a Tuesday** (1 January 2027 is a Friday), not the Monday that iterations 4 and 5 show. Iteration 6 shows "Tue 12 Jan 2027" / "wt. 12 sty 2027" on the kick-off card and in the CRM sheets, in every state; the iteration-4 and iteration-5 files still say Monday, because those iterations stay as they were. Years are 2026 for November and December and 2027 for January (the prototype's "today" is late November 2026).
- **Counts.** Polish nouns follow the real rule: 1 = *akcja*, 2–4 = *akcje* (but 12–14 = *akcji*), everything else = *akcji* (0, 5–21, 25–31), and 22–24 are *akcje* again; guests: 1 *gość*, otherwise *gości*; people: 1 *osobę* / 2–4 *osoby* / 5+ *osób*. A status counter next to a verb is written as "label: number" so no verb has to agree with a number: **"Akcje: 5 · Czeka na Ciebie: 2"** (not "2 czeka na Ciebie"). English: "1 action", "1 needs you", "1 guest", "1 person". The check runs the prototype's own functions for 0, 1, 2, 3, 4, 5, 11, 12, 13, 14, 21, 22, 23, 24 and 25 (`window.LA6NUM`, in `v6-copy.js`); the core strings of iteration 5 that were wrong ("1 actions", "2 akcji" in "Lintel prepared …", "Dodaj i zaproś 5 osoby") are overridden in iteration 6 only.

### States not shown, and why

- A **successful re-search** (new tasks appear): needs real model output; the mock-up stops at "did not help".
- The **narrow window** is shown for the AI assistant pane only; the real minimum width of the main window is not known to the mock-up.
- A separate **"adding…" state** of the Reminders card: the mock-up adds the reminder at once and shows the done state with Undo.
- **Empty and long-content states** of every list are not repeated; the long host name is the one long-content case that is new.
- The **real macOS question** and the real LM Studio and Ollama windows: drawn or described from documentation, not captured.

### Evidence limits (iteration 6)

Checked in headless Chrome in light and dark, EN and PL, and at text size XL for the states marked XL. Not checked: VoiceOver, Increase Contrast, Reduce Motion, text size L, real app behaviour, the exact macOS system wording, LM Studio's UI wording in the app (taken from its documentation). Inherited from iteration 5: the Settings search field placeholder is cut at text size XL.
