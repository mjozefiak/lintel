# lintel-actions: post-meeting actions (prototype, iteration 4, accepted by the owner 2026-11-26)

Clickable HTML prototype for the owner's vision of 2026-11-26: after a meeting you get **ready-to-run actions**, not a to-do list. The email is already written, the meeting is already set up, the Jira ticket is already filled in. You check each one and approve it with one click, all in one place. **Nothing here is decided until the owner picks it** (owner rule 2026-11-19: no default is accepted for actions or chat). This is design only, with no Swift code and no spec. The spec comes after the owner accepts the prototype and after the detection-quality spike (brainstorm decision 9).

- Open: `cd .ai/prototypes/lintel-actions && python3 -m http.server 8771 --bind 127.0.0.1`, then `http://127.0.0.1:8771/index.html`. Opening `index.html` directly also works.
- Built on the accepted direction sketch `.ai/prototypes/lintel-direction` (owner decisions 2026-11-24: notes explorer as the main view, the working ring, warm neutrals, Verdigris only on the primary button, the selection and live state, neutral links, Notes · My notes · Transcript tabs) and on spec #255 (`.ai/specs/2026-11-24-notes-explorer-main-window.md`). The tokens and primitives are copied unchanged from `lintel-direction/lintel.html`.
- Toolbar (not part of the design): screen, state, **Account** (Google/Microsoft, connector (MCP), no account; Q1 and Q2 decided), theme, language (EN/PL), text size (M/L/XL), Reset.
- Query: `?screen=note|inbox|apps|after&tab=notes|actions|mine|transcript&pop=a1..a5&phase=proc|ready&state=ready|finding|none|done|errors|offline&mail=acct|mcp|nomail&theme=light|dark&lang=en|pl&ts=m|l|xl&sel=a1..a5|s1|s2&chrome=0`.
- All names, addresses, companies and data are fictional (`*.example`).

> **Iteration 5 (spec #381, step 0.1, accepted by the owner on 2026-12-10) is in `index-v5.html`.** Iteration 4 (`index.html`, `actions.js`) is unchanged and stays openable. See "Iteration 5" at the end of this file.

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
