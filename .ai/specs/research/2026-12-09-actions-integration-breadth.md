# How meeting-notes competitors support so many apps, and what it means for Lintel (2026-12-09)

Sources accessed 2026-12-09. Method: web search with summarised results (no page was read in full, no account was created, nothing was submitted). Many claims below come from Zapier's own catalogue pages and vendor blogs, which are marketing. Labels: **Confirmed** (an official vendor page said it, as reported by the search summary), **Secondary** (third-party page only), **Not confirmed** (not found or sources conflict). Counts change often; quote none of them without re-checking the live page.

## Summary

1. Nobody in this market has "hundreds of apps" natively. Where an official number exists it is small: Fireflies says 60+ (main page) or 100+ (other pages, conflicting), the rest list a handful of named native apps (Slack, a CRM or two, one or two task tools).
2. The "thousands of apps" in marketing is Zapier (8,000-10,000+ depending on the page, conflicting) plus webhooks and a public API. It is a multiplier owned by someone else, and it needs the user to build a Zap.
3. Every competitor checked also has an MCP route, but several of those are Zapier-hosted MCP bridges, not the vendor's own server. Own MCP servers confirmed or reported: Circleback, Fireflies, Granola (read-only), Read AI, Fathom (secondary).
4. The "must-have" native set is small and stable: Slack, HubSpot, Salesforce, one task tool (Linear, Asana, Jira, ClickUp, Notion), Notion/Docs, and calendar/video (Zoom, Meet, Teams). Everything else is Zapier.
5. All of these competitors are cloud products: the vendor's server holds OAuth tokens, receives webhooks and runs jobs. Lintel has no server, so only some of the strategies carry over.
6. Strategies that work with no Lintel server: user-run local OAuth with PKCE to each app's API, remote MCP servers with OAuth (the client holds the token), and a user-supplied webhook URL. Unified APIs and embedded Zapier need a backend or a partner contract, and send the user's content through a third party.
7. Recommended shape (options in section 5): ship a few native cards (already decided: Google/Microsoft mail, calendar, Jira, Linear, Asana) and add breadth through a curated remote-MCP list and an "Send to webhook" action, which covers the Zapier/Make long tail without Lintel running anything.

## 1. Numbers and the list

"Native" means the vendor built and runs the connector. "Via Zapier" means the connector exists only as a Zapier app (Zapier built it or the vendor published it there; either way the user needs a Zapier account and Zapier runs the data).

| Product | Official count | Native (named) | Via Zapier / API / MCP | Sources |
|---|---|---|---|---|
| Circleback | No count found (Not confirmed) | Slack, Notion, HubSpot, Salesforce, Linear, Attio (Confirmed, own docs/llms.txt); Asana, PostHog, Ashby, Intercom "and more" through "Ask Circleback" connectors (Confirmed, release post) | Zapier, Make, API, CLI, webhooks, own MCP server `circleback.ai/api/mcp` (Confirmed, llms.txt). Jira is not native: custom connector, Zapier or Make (Confirmed, earlier research) | https://circleback.ai/llms.txt ; https://circleback.ai/releases/ask-circleback-to-do-things-in-your-apps ; https://zapier.com/apps/circleback/integrations |
| Fireflies | "60+" on the main integrations page, "100+" on other official pages (conflict) | Jira, Asana, Slack, Salesforce, HubSpot, Notion and others (Confirmed in guides read earlier) | Zapier ("9,000+" on Zapier's page), webhooks, public API (Not confirmed from this pass), official MCP `api.fireflies.ai/mcp` with OAuth, 19 tools, all plans (Secondary: directory listing) | https://fireflies.ai/integrations ; https://fireflies.ai/integrations/salesforce ; https://docs.fireflies.ai/getting-started/mcp-configuration ; https://zapier.com/apps/fireflies/integrations |
| Otter | No count found | Salesforce, HubSpot (via OtterPilot for Sales), Slack, SharePoint export, RingCentral, Snowflake, Outreach (Confirmed on otter.ai/integrations and HubSpot listing, partial) | Zapier (10,000+ on Zapier's page); the Otter MCP shown is a Zapier bridge, no official Otter MCP found; no official public API found (Not confirmed) | https://otter.ai/integrations ; https://ecosystem.hubspot.com/marketplace/apps/otter-ai ; https://zapier.com/apps/otterai/integrations |
| Fathom | No count found | Zoom, Slack, HubSpot, Salesforce, Close (Confirmed, help centre); Asana (Secondary only) | Zapier; public API with SDKs, webhooks (Standard Webhooks signing) and an MCP server (Secondary: ZoomInfo article, Softr docs). Notion/ClickUp/Pipedrive appear only through Zapier | https://help.fathom.video/en/articles/296384 ; https://pipeline.zoominfo.com/sales/fathom-integrations ; https://zapier.com/apps/fathom/integrations |
| tl;dv | No count found | HubSpot, Salesforce, Pipedrive, ClickUp (Confirmed on tl;dv pages; native CRM on Pro and up) | Zapier ("5,000+" on a tl;dv page, "10,000+" on Zapier's); Make: Not confirmed | https://tldv.io/integrations/apps/salesforce/ ; https://tldv.io/blog/clickup-integrations/ ; https://zapier.com/apps/tldv/integrations |
| Read AI | No count found | Slack, Teams, HubSpot, Salesforce, Notion, Confluence, Jira, Linear (Confirmed: read.ai pages and support "Premium Integrations") | Zapier (a single trigger, "New Meeting Notes", in Zapier's MCP view); own MCP server advertised on read.ai/integrations | https://read.ai/integrations ; https://support.read.ai/hc/en-us/sections/34093258479507-Premium-Integrations ; https://zapier.com/mcp/read-ai |
| Avoma | No count found | Pipedrive, Zoho CRM, HubSpot, Salesforce, Copper (Confirmed, help centre) | Zapier ("2,000+" in Avoma's own help article, "10,000+" on Zapier's); client key and secret generated by an org admin; public REST API docs: Not confirmed | https://help.avoma.com/integrations ; https://help.avoma.com/avoma-integration-with-zapier |
| Granola | No count found | Slack, Notion, HubSpot, Affinity, Attio (Confirmed, own docs; paid plans, tier wording conflicts) | Zapier; own MCP server (read the user's notes), personal read-only API keys, workspace keys on higher plans (Confirmed, docs.granola.ai; plan terms conflict) | https://docs.granola.ai/help-center/sharing/integrations ; https://docs.granola.ai/help-center/integrations-api-it-admin-guide |

Take-away: "native" is roughly 4-10 apps per product. The big numbers belong to Zapier.

## 2. How the width is achieved

| Mechanism | Who uses it (from section 1) | What it needs on the vendor side | Own server needed? |
|---|---|---|---|
| Hand-built native connectors | All eight, for CRM, Slack, one task tool | OAuth app registrations per provider, token storage, refresh, webhooks or polling, a job runner for "after each meeting" automations | Yes. Tokens live in the vendor's cloud; automations run there ("after each matching meeting", Circleback docs) |
| Zapier (and Make) as the multiplier | All eight | A published Zapier app (triggers, sometimes actions) and a public API or webhooks to back it | Yes for the vendor (it must expose triggers). Zapier's cloud runs the Zap |
| Webhooks and public API | Circleback, Fireflies, Fathom, Granola (read-only) | Event delivery, signing (Fathom: Standard Webhooks), API keys | Yes |
| Vendor's own MCP server | Circleback, Fireflies, Read AI, Granola, Fathom (secondary) | A remote HTTP MCP endpoint with OAuth; mostly read/search tools plus some writes | Yes, but this is the vendor exposing its data to other agents, the opposite direction to what Lintel needs |
| "Ask" connectors that call other apps | Circleback ("Ask Circleback to do things in your apps": Notion, Linear, Asana, Attio, HubSpot, PostHog, Ashby, Intercom "and more") | The vendor acts as an MCP/connector client to those apps | Yes, the vendor's cloud holds the connections. Whether it is built on a unified API or on MCP clients: Not confirmed |
| Unified API / integration platforms (Merge, Nango, Paragon, Pipedream Connect, Composio, Zapier White Label) | No competitor was seen naming one. Not confirmed for any of the eight | See section 4 | Yes (hosted), except Nango's limited free self-host |
| Marketplace listings (HubSpot app marketplace, Notion integrations, Slack directory) | Circleback, Otter, Read AI, Fathom | Partner review per marketplace | Yes (the vendor's backend does the work); the listing is distribution, not breadth |

Observed pattern (Secondary/inference): the long tail is deliberately delegated to Zapier. Avoma's help centre even quotes "2,000+" services through Zapier, i.e. the count a vendor shows depends on which Zapier number was current when the page was written.

## 3. What is must-have on the market

Cells: **N** native (confirmed above), **Z** only via Zapier or API (per the sources above), **-** nothing found. This is a snapshot of what the searches surfaced, not a full audit.

| Product | CRM (HubSpot / Salesforce) | Tasks (Jira / Linear / Asana / ClickUp / Notion) | Slack / Teams | Mail and calendar | Docs (Notion, Google Docs, SharePoint) | Own MCP or API |
|---|---|---|---|---|---|---|
| Circleback | N / N (+ Attio) | Linear N, Asana (connector), Notion N, Jira Z | Slack N | Calendar for meetings; mail drafts in its own editor | Notion N, Google Docs N | MCP, API, CLI |
| Fireflies | N / N | Jira N, Asana N, Notion N | Slack N | Email Assistant (Gmail/Outlook drafts) | Notion N | MCP, webhooks |
| Otter | N / N | Z | Slack N | - | SharePoint N, Notion Z | - (Zapier MCP only) |
| Fathom | N / N (+ Close) | Z (Asana: Secondary) | Slack N | - | Z | API, webhooks, MCP (Secondary) |
| tl;dv | N / N (+ Pipedrive) | ClickUp N, others Z | Z | - | Z | - |
| Read AI | N / N | Jira N, Linear N, Notion N | Slack N, Teams N | - | Confluence N | MCP |
| Avoma | N / N (+ Pipedrive, Zoho, Copper) | Z | Z | - | Z | Client key (REST docs: Not confirmed) |
| Granola | N (HubSpot) | Notion N | Slack N | - | Notion N | MCP, read-only API |

Frequency ranking (count of the eight with a native connector): **CRM (HubSpot 8/8 incl. Granola, Salesforce 7/8)**, **Slack 6/8**, **Notion 4/8**, **Jira 2/8 plus Circleback's request path**, **Linear 2/8**, **Asana 1-2/8**, **ClickUp 1/8**. Calendar and video platforms are the input side for all of them and are not counted here.

Implication (inference): the market's "must-have" is CRM plus Slack, and task tools are split. Lintel's Q13 choice (Jira, Linear, Asana, mail, calendar) is a task-and-mail set. It has no CRM and no Slack. Neither is in the accepted prototype; a CRM or Slack card is a product decision, not a research finding.

## 4. Lintel is different: strategy-by-strategy assessment

Lintel constraints: local macOS app, no Lintel server, tokens only in Keychain, notes leave the Mac only to the provider the user chose (Claude), approval is a click, MCP only from a Lintel-curated list, no local stdio MCP servers (decision 6 and the Q-decisions in `.ai/prototypes/lintel-actions/README.md`).

| Strategy | Works without a Lintel server? | What leaves the Mac, and to whom | Cost | Time to ship | Privacy risk |
|---|---|---|---|---|---|
| **A. Native OAuth + PKCE straight to each app's API** (loopback redirect, token in Keychain) | Yes. Needs one OAuth client registration per app; no client secret in the app. Some providers want a secret or review (Google/Microsoft app verification, see `2026-11-26-actions-mail-oauth.md`) | The approved card's fields, to that app only | Free (rate limits of the app). Engineering per app: roughly one connector per app | Slow per app (days to weeks each; verification can take longer) | Lowest: no third party. Token theft risk is local only |
| **B. Remote MCP servers with OAuth, from a Lintel-curated list** | Yes. Lintel is the MCP client and holds the token. Needs a way to register a client: Linear says OAuth 2.1 with dynamic client registration; Asana requires pre-registering an MCP app and an exact redirect URL; Atlassian Rovo uses OAuth 2.1; MCP spec 2025-11-25 prefers Client ID Metadata Documents, which need a Lintel-hosted HTTPS metadata URL (a static file, not a server that sees data) (Secondary and earlier research) | The approved card's fields, to the app's own MCP endpoint | Free; the server vendor's plan limits apply (Atlassian may need an admin to allow API-token auth) | Medium: one generic client, then a list entry per app plus a card-to-tool mapping each. Tool names and schemas differ and change (Atlassian create-issue tool name: Not confirmed) | Low-medium: tool descriptions come from a third-party server; the curated list and the approval card reduce prompt-injection risk. Annotations are untrusted per MCP guidance |
| **C. User's own webhook URL (Zapier / Make / n8n)** | Yes. A bearer URL stored in Keychain; a fixed JSON schema | The approved card (and the user may choose to add the quote) to the user's Zapier/Make/n8n, which then forwards to any app the user wired up | Free for Lintel; the user's Zapier plan counts tasks (Zapier MCP: 2 tasks per tool call; Zapier's own promo of free MCP 2026-11-23 to 2027-01-05 is Secondary) | Fast: one action type, one settings row, a test button | Medium: content goes to Zapier or Make (a second third party, not Claude). Needs a clear card line "Sent to Zapier". No result feedback unless the hook answers synchronously |
| **D. Unified APIs: Merge, Nango, Paragon, Pipedream Connect, Composio, Zapier White Label** | Mostly no: all but Nango's free self-host are hosted backends that hold tokens or at least brokers; they are built for a SaaS backend, not a desktop app with a per-user Keychain. Nango's free self-host gives authorization only, no actions or unified API (Secondary); a "bring your own keys per user" mode with no vendor backend: not found for any of them | The card fields plus the user's identity for each connection, through the vendor's cloud | Merge: per linked account, a plan around $650/month for the first 10 (Secondary, conflicting). Nango: per connection per month (a third-party summary: $0.29 each, $50 credit; Secondary). Pipedream: 100 external users included then $2 each (pricing page, Secondary summary). Composio: tool-call plans with conflicting overage figures. Zapier White Label: limited access, no price published | Fast to a long catalogue (Pipedream "3,000+" APIs, Composio "1,000+" toolkits, vendor claims) but requires a Lintel account system or an anonymous device identity | Highest: a vendor sees every action, and Lintel would need to run or buy a backend, which contradicts "no server" |
| **E. Lintel as an MCP server / API for other tools** (the competitors' direction) | Local only (stdio is out of scope per decision), so not applicable now | n/a | n/a | n/a | Not part of the "many apps" question. Notes: Circleback, Fireflies, Granola and Read AI do this to be reachable from Claude and ChatGPT |
| **F. macOS-native bridges: Shortcuts / App Intents, Calendar via EventKit, mailto and `.ics`** | Yes | A text payload to a user-owned shortcut | Free | Fast | Medium: the user owns the shortcut's steps; Lintel cannot preview them. Policy fit ("no runtime loading") is ambiguous, see `2026-11-23-user-added-integrations.md` section 2.3 |

Notes on feasibility:
- Competitors' own automations ("after each matching meeting, push to Linear") are the ones that need a server. Lintel's accepted flow (the user approves each card, Lintel is open on the Mac) does not, which is what makes A, B and C viable.
- MCP gives the best breadth per unit of work only if there is a curated list. The 2026-11-23 research already records that most hosts have no approval step by default and that tool annotations are untrusted; Lintel's card is the approval step.
- Strategy D is the only one that makes the number of apps scale into the thousands, and the only one that conflicts with the architecture.

## 5. Options for the owner (no decision is taken here)

Each option states what it changes in existing owner decisions.

**Option 1: Depth first, as decided.** Ship the already decided set (Google/Microsoft mail, calendar, Jira, Linear, Asana) through strategy A, with the curated MCP connectors for mail from Q1 as the extra path. Market the number honestly ("5 apps, each one ready to approve").
- Plus: no change to any decision, strongest privacy story, quality over count.
- Minus: the marketing count is lowest among all products compared (competitors show 60+ to thousands).
- Changes: nothing.

**Option 2: Curated MCP catalogue (strategy B) as the breadth engine.** One generic MCP client and a Lintel-maintained list of remote servers (for example Linear, Asana, Atlassian, Notion, Slack, HubSpot where their remote servers exist; availability for each is Not confirmed here). Each entry is a card template that maps fields to a tool schema.
- Plus: adds an app by writing a list entry and a template, no backend; matches decision 6 (list chosen by Lintel) and "no stdio".
- Minus: each remote server needs its own OAuth registration and review; tool schemas drift; per-app QA remains; the count grows slowly (a few per release).
- Changes: nothing in decision 6, but it makes MCP a main path rather than an extra one for Jira/Linear/Asana, which Q13 describes as native cards. The owner would decide whether Q13's three become MCP-backed or stay native.

**Option 3: "Send to webhook" action (strategy C) for the long tail, next to Option 1 or 2.** A card type "Send to your automation": the user pastes a Zapier, Make or n8n URL once; the card shows exactly the JSON that will be posted and where it goes.
- Plus: one week of work reaches the "thousands of apps" claim honestly through Zapier/Make; no OAuth reviews; no Lintel server.
- Minus: the user must build the Zap; content goes to a second third party; Lintel cannot confirm the result; claim "works with 8,000+ apps" is Zapier's number, not Lintel's, and competitors say the same.
- Changes: adds a new egress target beyond Claude. This conflicts with the stated rule "notes do not leave the Mac except to the user's chosen provider" unless the owner accepts a user-initiated, per-card exception. **Requires an owner decision.**

**Option 4: Hosted unified API (strategy D) for the catalogue.** Buy or run a token broker (for example Pipedream Connect or Nango Cloud) behind a small Lintel backend.
- Plus: fastest route to hundreds of apps and the same breadth story as competitors.
- Minus: a Lintel server (or vendor account system), per-connection or per-user cost, tokens or content in a third party's cloud, new privacy copy, a rewrite of the "tokens only in Keychain" rule.
- Changes: breaks the "no own server" and "tokens only in Keychain" principles and the privacy promise. **Requires owner decisions on all three.**

A reasonable ordering for a later brief (inference, not a recommendation to adopt): 1 for v1 as already decided, 2 and 3 as the "breadth" tracks after the spec phase 1, 4 only if the product direction changes.

## 6. What could not be confirmed

- Official native-integration counts for Circleback, Otter, Fathom, tl;dv, Read AI, Avoma and Granola. Fireflies' own pages disagree (60+ vs 100+).
- Whether any competitor uses a unified-API or integration platform (Merge, Nango, Paragon, Pipedream Connect, Composio) internally. Nothing public said so.
- Official Otter and Avoma public API or MCP documentation. Fathom's API/MCP and the Asana integration come from third-party pages.
- Current prices of Merge, Nango, Pipedream, Composio and Zapier White Label; the figures above come from comparison blogs and are conflicting.
- Make support for tl;dv and others; Make's embedding options.
- Whether the remote MCP servers of HubSpot, Slack, Notion and Salesforce exist, are generally available and allow a native app to register as a client. Linear, Asana and Atlassian were looked at only through search summaries and forum threads; the Atlassian create-issue tool name was not confirmed.
- Zapier's "free MCP 2026-11-23 to 2027-01-05" promotion appears only on Zapier catalogue pages.
- Plan tiers for Granola's integrations and API (sources conflict).

## Sources (all accessed 2026-12-09, through web search summaries)

- https://circleback.ai/llms.txt ; https://circleback.ai/releases/ask-circleback-to-do-things-in-your-apps
- https://fireflies.ai/integrations ; https://docs.fireflies.ai/getting-started/mcp-configuration
- https://otter.ai/integrations ; https://ecosystem.hubspot.com/marketplace/apps/otter-ai
- https://help.fathom.video/en/articles/296384 ; https://pipeline.zoominfo.com/sales/fathom-integrations
- https://tldv.io/integrations/apps/salesforce/ ; https://tldv.io/blog/clickup-integrations/
- https://read.ai/integrations ; https://support.read.ai/hc/en-us/sections/34093258479507-Premium-Integrations
- https://help.avoma.com/integrations ; https://help.avoma.com/avoma-integration-with-zapier
- https://docs.granola.ai/help-center/sharing/integrations ; https://docs.granola.ai/help-center/integrations-api-it-admin-guide
- Zapier catalogue pages: https://zapier.com/apps/{circleback,fireflies,otterai,fathom,tldv,read-ai,avoma,granola}/integrations ; https://zapier.com/developer-platform/white-label ; https://docs.zapier.com/white-label/getting-started
- https://www.nango.dev/pricing ; https://docs.nango.dev/guides/self-hosting/free-self-hosting/overview ; https://merge.dev/pricing ; https://composio.dev/pricing/platform ; https://pipedream.com/pricing
- https://linear.app/docs/mcp ; https://developers.asana.com/docs/integrating-with-asanas-mcp-server ; https://developer.atlassian.com/cloud/rovo-mcp/
- Earlier research in this repo: `2026-11-26-actions-competitors.md`, `2026-11-23-proactive-meeting-actions-market.md`, `2026-11-23-user-added-integrations.md`, `2026-11-26-actions-mail-oauth.md`.
