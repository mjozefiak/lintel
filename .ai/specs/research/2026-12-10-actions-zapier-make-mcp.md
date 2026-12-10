# Zapier MCP and Make MCP: public findings (spec step 0.3, public part)

Date of research: 2026-12-10. Spec: `.ai/specs/2026-12-09-post-meeting-actions.md` (branch `origin/spec/post-meeting-actions`), step 0.3, decision D19, rule V2, risk "Dynamic cards".

**Scope.** Public documentation only. No account was created, nobody logged in, and no MCP server was contacted (no `tools/list`, no `/.well-known` request). Everything about the real `tools/list` of a test account is still open and is listed in "Owner steps" below.

**How to read this.** "Not found in public docs" means the pages named below do not say it. It does not mean the answer is "no". The pages carry no visible publication date, except where noted. Parts of the Zapier pages and of `llms.txt` were read through a model summary, not verbatim; those facts are marked "(summary)". Every fact must be confirmed on the test accounts before iteration 5 is accepted.

## Short answer

| Question from step 0.3 | Zapier | Make |
|---|---|---|
| Server URL | `https://mcp.zapier.com/api/v1/connect` | `https://mcp.make.com/v2` (OAuth, one URL for every zone) |
| Transport | Streamable HTTP only (SSE-only clients cannot connect) | "stateless Streamable HTTP" |
| Desktop authorization | OAuth (default) or a long-lived connection token | OAuth. API keys: "no longer possible". Toolbox tokens exist (see below) |
| Client registration | Not found in public docs | Not found in public docs |
| Only what the user enabled? | **No in the default mode.** Yes in "managed" mode | **No.** The OAuth scope gives access to all on-demand, active scenarios of the organization; management tools exist on paid plans |
| Free-text argument interpreted by the vendor's AI | Not found in public docs. Argument schemas are not documented | Not found in public docs. Arguments are the scenario's typed inputs |
| Annotations | Not found in public docs | Toolboxes: `Read only` / `Read & write` per tool. OAuth server: not found |
| Rate limits | Not found. "No limit" on calls per session and tools per server | MCP limits not found. Timeouts 25 s (run) / 30 s (management) |
| Cost | 1 task per successful call, **0 until 2027-01-05 12:00 ET** | Credits per module run of the scenario; MCP itself "Included" on all plans |
| Terms for third-party clients | Not found | Not found (MSA not read) |

The two results that change the spec's assumptions are in "Questions for the owner".

## Zapier MCP

### Server and transport
- URL: `https://mcp.zapier.com/api/v1/connect` (https://docs.zapier.com/mcp/overview/how-connections-work, https://docs.zapier.com/mcp/get-started/connect, https://zapier.com/mcp).
- "Zapier MCP supports the Model Context Protocol over Streamable HTTP only." "An MCP client that can only use SSE (Server-Sent Events) cannot connect." (how-connections-work)

### Authorization
- **OAuth (default).** "The MCP client registers Zapier as an MCP server and sends you through a Zapier sign-in." "You do not manage a credential: the MCP client stores and refreshes the OAuth token." (how-connections-work)
- **Which client registration OAuth uses** (dynamic, CIMD or pre-registered): not found on the pages read. A third-party API catalogue (api-evangelist, found through a search, not Zapier's own page) lists `authorize`, `token` and `register` endpoints under `mcp.zapier.com`, which would mean dynamic registration. Treat this as a lead, not a fact. Check it with the protected-resource metadata and the authorization-server metadata of the server (owner step 2).
- **Connection token (for clients without OAuth).** The user creates a server at `mcp.zapier.com`, generates a token (shown once), and gives it to the client. Header form, recommended: `Authorization: Bearer <token>`. URL form: `...connect?token=<token>`. "Prefer the header: a URL is more likely to end up in a log..." The token is "long-lived, tied to that one server", and "grants whoever holds it the ability to run the server's tools". Regenerating or rotating "immediately invalidates the previous one". (how-connections-work, https://docs.zapier.com/mcp/get-started/connect/other.md)
- The "Other" client path asks for no client ID or app registration. If the owner chooses the token route, Lintel needs no registration with Zapier and the token goes in the Keychain like a webhook URL (spec D19, prerequisite 7).
- Zapier warns: "Never distribute a connection token or a connection-token URL." (quickstart). For Lintel this means one token per user, typed or pasted by that user, never shipped.

### Which actions the server exposes (rule V2)
This is the main finding. Zapier has two modes (https://docs.zapier.com/mcp/overview/how-tools-work, https://docs.zapier.com/mcp/manage/switch-modes):

- **Agentic mode (the default: "New servers default to agentic mode").** The server exposes "16 static meta-tools across six categories", always the same:
  - actions: `inspect_zapier_actions`, `discover_zapier_actions`, `enable_zapier_action`, `disable_zapier_action`, `auto_provision_mcp`
  - execution: `execute_zapier_read_action`, `execute_zapier_write_action`
  - connections: `list_zapier_connections`, `manage_zapier_connections`
  - configuration: `get_configuration_url`
  - skills: `list_zapier_skills`, `get_zapier_skill`, `create_zapier_skill`, `update_zapier_skill`, `delete_zapier_skill`
  - feedback: `send_feedback`
  - optional `write_code_action` ("rolling out to more accounts over time"); on Enterprise, with opt-in, about 25 workflow tools (`create_workflow`, `delete_workflow`, `run_workflow`, ...).
  The agent "searches for, enables, and runs actions as your requests come up". `auto_provision_mcp` "automatically provisions tools from your existing Zapier app connections". So **the server exposes more than the user enabled**, and the model could enable more. A switch that blocks `enable_zapier_action` in this mode: not found in public docs.
- **Managed mode.** "Each action is exposed as a dedicated tool", "you control exactly which actions are available, with no ability for the agent to enable new ones", and the user can "lock specific field values for each tool". This matches the spec's `.userConfigured` rule.
- In agentic mode the action's argument schema does not come from `tools/list`: the docs say the agent must call `inspect_zapier_actions` first to get the exact action key and parameter schema (summary, from a search result). The two execute tools are generic. **A dynamic card drawn from `tools/list` therefore works only in managed mode.** In agentic mode Lintel would have to call `inspect_zapier_actions` and then `execute_zapier_*`, which is a different, Zapier-specific connector.
- Other restrictions: "Zapier MCP automatically enforces any app and action restrictions set at the account level" (security). "All tools are owned and controlled by Zapier, which prevents tool poisoning." (security). "Users cannot bring tools in from third-party sources."

### Argument shapes and free text
- Input schemas of the tools: **not found in public docs.** The only argument named is `connection_id` (passed when a non-default connection is wanted).
- No `instructions` or `output_hint` argument is named anywhere in the pages read or in the `llms.txt` index. So the public docs neither show nor rule out a free-text argument. The spec's example ("instructions" in Zapier) must be checked on a real `tools/list` (owner step 3).
- What the docs do say, for each field of an action, set in the Zapier dashboard (https://docs.zapier.com/mcp/manage/configure-your-actions.md):
  - "Set a specific value for this field": "Zapier sends that value on every call and ignores any value your MCP client sends."
  - "Have AI generate a value for this field": "Your MCP client fills in the field each time."
  - "Let AI select a value from one of these choices": "Limits your MCP client to a set of options you choose." Dropdown fields of write actions only.
  Here the "AI" is the MCP client's model, which for Lintel is the provider already used for detection. Two consequences for the card: a **locked** field is sent by Zapier whatever Lintel sends, so the card cannot show or edit it truthfully unless the schema marks it; and a **choice** field is a closed list.

### Annotations
Not found in public docs: no page mentions `readOnlyHint`, `destructiveHint` or other annotations. The spec's V2 already says Lintel never relies on annotations, so nothing changes. The read/write split is in the tool names of agentic mode (`execute_zapier_read_action` / `execute_zapier_write_action`) and is the server's word.

### Rate limits and cost (https://docs.zapier.com/mcp/overview/usage)
- Rate limits: not found. The page says "Tool calls per session: No limit" and "Tools per server: No limit". So the spec's cap of 40 tools per server is Lintel's own.
- Cost: "Zapier MCP runs on your existing Zapier plan. There is no separate MCP billing." A successful call is **0 tasks during the free period (2026-11-23 12:00 ET until 2027-01-05 12:00 ET), then 1**. A failed call is 0. A batch call is billed once. At the plan's limit, calls continue (and are charged) only if pay-per-task is on; otherwise they fail with an error about the task limit.
- A dedicated free tier of MCP: not found. The marketing page says most actions cost 1 task and some (AI by Zapier) have their own rate (summary).

### Terms for third-party clients
No page about custom or third-party MCP clients was found. The pages say only: connection tokens must not be distributed; "Server access does not allow others to connect an MCP client or run tools on another user's behalf"; an organization may have to approve the Zapier connector first. The general Zapier terms of service were not read. The "Zapier AI Supplementary Terms" are linked from the security page (about AI training) and were not read.

## Make MCP

### Server and transport
- OAuth URL: `https://mcp.make.com/v2`, "a universal URL that doesn't require an API key" (https://developers.make.com/mcp-server/connect-using-oauth.md). No zone in it.
- "Make MCP server is a Make-hosted, cloud-based server that runs via stateless Streamable HTTP." (https://developers.make.com/mcp-server/make-mcp-server.md, https://help.make.com/make-mcp-server, created 2026-02-03)
- Conflicts inside Make's own pages: one example uses `https://<MAKE_ZONE>/mcp/v2`, and an outdated page still describes SSE URLs (`/mcp/api/v1/.../sse`). The page marked outdated should not be used. The current form is `https://mcp.make.com/v2`.

### Authorization
- OAuth: "you select the organization and scopes in the OAuth consent screen." Only OAuth can limit access to one organization (help page).
- API keys: "Connecting to Make MCP server using API keys is no longer possible." (https://developers.make.com/mcp-server/connect-using-api-key). That page is the old name of the "MCP token" page.
- **Toolboxes** (https://help.make.com/mcp-toolboxes, created 2026-02-03, only seen through the other pages and a search result): a separate way to expose a chosen set of scenarios, with a URL `<MCP SERVER URL>/t/<API KEY>` or an `Authorization: Bearer` header, a custom name and description per tool, and a `Read only` / `Read & write` annotation per tool (default `Read & write`). "Only active scenarios with on-demand scheduling appear in the list." The exact `<MCP SERVER URL>` pattern is not defined in what was read (the example host is `https://eu2.make.com/mcp/server/...`). **A toolbox is the closest thing to "only what the user enabled".** The toolbox page itself was not read in full; read it before iteration 5 (owner step 5).
- Client registration (dynamic, CIMD, pre-registered), the allowed redirect URIs (is a loopback redirect allowed?) and whether a custom desktop client is allowed: **not found in public docs.** The setup guides cover Claude, Claude Code, ChatGPT, Cursor, Windsurf, Gemini CLI, Kiro, Warp and Mistral; Claude has Make as a built-in connector. This is the biggest open point for Make: a desktop app that is not on that list may need a registration, or may be refused.

### Which scenarios and tools are exposed (rule V2)
- "Run active and on-demand scenarios." Scope `Run your scenarios` (the consent-screen label) "gives AI access to all on-demand and active scenarios in an organization". Of the scope names only `scenarios:read` is named in the docs (to fetch the output after a timeout). The token scope is `mcp:use` (old API-key flow).
- Management tools (scenarios, connections, webhooks, data stores, teams, organizations) exist behind "management scopes", on paid plans. Their names: not found in public docs. **So with OAuth the server exposes more than a user enabled one by one**, unless the user grants only the run scope and the scenarios are limited by the organization or by a toolbox.
- A user can limit access further with a Teams plan or higher (accounts assigned to teams).

### Argument shapes and free text
- A scenario tool uses the scenario's own typed inputs: "Inputs are parameters that an MCP client fills with data when the scenario runs." The tool name is the scenario name (cut to 56 characters by default, `maxToolNameLength` 32 to 160) and the scenario description "is visible to the AI as the tool's description". The worked example has a Text input `Name`.
- A free-text argument that Make's own AI interprets: not found in public docs. The typed inputs are the scenario author's, so a scenario can still contain a plain text input that something inside the scenario treats as an instruction; Lintel cannot see that.
- Because the arguments are typed by the scenario's input definition, a dynamic card is drawable from `tools/list` for Make (to be confirmed with the real schema: Make's input types may not map to JSON Schema formats such as date or enum).
- The scenario name and description are the user's own words, but they enter the model prompt (spec V1), so the 300-character cut applies.

### Annotations
Toolboxes: `Read only` / `Read & write` per tool, set by the user in Make. OAuth server: not found. Same rule as for Zapier: Lintel does not rely on them.

### Limits and cost
- Timeouts (OAuth): 25 s for a scenario run tool, 30 s for a management tool. After a run times out, "the scenario continues running in Make for up to 40 minutes" and the response has an `executionId`. A toolbox page says 40 seconds, which conflicts with the 25 seconds of the OAuth server (Make's own pages disagree). **The 25-second limit and the continuing run matter for the card:** a "failed or timed out" answer does not mean "nothing happened", so the card must not offer a plain retry (it could run the scenario twice).
- MCP rate limits: not found. The pricing table's Make API limit (Free not included, Core 60, Pro 120, Teams 240, Enterprise 1000 calls per minute) is for the Make API, not shown to apply to MCP.
- Cost: no price for the MCP call itself. The scenario's modules count: "Each module action in your scenario ... counts as one credit." The MCP server is "Included" on all five plans (pricing page, footer 2026). Free plan: 1,000 credits a month, at most 2 active scenarios. Scenario run tools are on all plans, management tools on paid plans.

### Terms for third-party clients
Not found. The terms page points to the Master Services Agreement (PDF, not read). The docs say only that "AI systems like Claude and ChatGPT act as MCP clients of Make MCP server."

## What this means for the spec

1. **V2 for Zapier and Make cannot be `.userConfigured` without a condition.** Zapier: only in managed mode. Make: only through a toolbox, or with the run scope and a short list of scenarios. The catalogue entry needs a rule per server, and the connect screen has to tell the user which mode to pick (or Lintel has to detect it from the tool names).
2. **Zapier's default mode has no per-action tools**, so "every tool is a dynamic card" (spec Phase 6, D19) holds only in managed mode. In agentic mode the card would need Zapier-specific calls.
3. **Two different "AI" meanings.** In Zapier's field settings "AI" is the MCP client's model, so the model's argument values are checked by Lintel's guard and shown on the card; a locked field is invisible to Lintel.
4. **The real schema decides the free-text question.** Nothing public names an argument interpreted by the vendor's AI, but the schemas are not published.
5. **Costs are small and known**: Zapier 0 tasks until 2027-01-05, then 1 per successful call; Make is the scenario's own credits.
6. **Failure semantics:** a Make timeout can leave the run going; a Zapier failed call costs nothing. The card's error text and retry rule must differ.

## Questions for the owner
(These change the spec's assumptions; the owner decides, nobody guessed.)

1. **Zapier: which mode do we support?** The default agentic mode exposes 16 generic tools and lets the model enable more actions. Options: (A) support only managed mode and say so on the connect screen (a user in the default mode is asked to switch it); (B) also support agentic mode with a Zapier-specific connector built on `inspect_zapier_actions` and `execute_zapier_write_action` (more code, a second card source); (C) drop Zapier from v1 and keep Make and the webhook. Recommendation: A, after owner step 3 shows what managed mode returns.
2. **Make: the same question for scope.** The OAuth run scope covers all active on-demand scenarios of the organization, and management scopes expose more. Options: (A) Lintel asks only for the run scope and offers only scenario tools, never a management tool (V2 narrowing by tool name pattern is not possible; we would need the toolbox); (B) require a toolbox; (C) accept the run scope as the user's "enabled set". Recommendation: A, with the user told that every on-demand scenario of the organization can be offered.
3. **Make registration.** The docs do not say whether a custom desktop client can use OAuth (registration, redirect URI). If it cannot, is a toolbox token (user pastes it, Keychain) acceptable as the connect route?
4. **A free-text argument**, if the real `tools/list` shows one (the spec asks for this question to be asked with the results): how should the card show text that a vendor's AI will interpret? Not asked yet, because nothing public shows one.

## Owner steps on the test accounts (prerequisite 7)
Fixture actions only, no meeting content, no real recipient.
1. Create a Zapier test account and a Make test account (a paid Make plan is needed to see the management tools).
2. For each server, request only the two public metadata documents of the server (the protected-resource metadata and the authorization-server metadata) and record whether `registration_endpoint`, `client_id_metadata_document_supported` and the redirect rules are present. Zapier: do this in a browser or with `curl`; Lintel's own code is not needed.
3. **Zapier:** create one server in each mode (agentic, managed). In managed mode add two fixture actions (for example a Zapier Tables or Gmail draft to a test address, one write and one read). Save the raw `tools/list` of both modes (use the MCP Inspector with a connection token). Record: the input schema of `execute_zapier_write_action`, `inspect_zapier_actions` and each managed tool; any `instructions`/`output_hint`-like argument and its description; the annotations; the `instructions` text of the `initialize` result; whether `tools/list` shows locked fields.
4. **Zapier:** call `enable_zapier_action` once in agentic mode and check that the server then exposes an action the user did not enable by hand; check whether a setting in the dashboard stops this.
5. **Make:** create two fixture scenarios (on-demand, active), one with a typed Text and a Date input; connect with OAuth (try the Inspector or a desktop client) and with a toolbox. Save `tools/list` for both. Record: the tool names, the input schema of a scenario with a date and a select input (how Make's types appear in JSON Schema), the annotations, whether management tools appear with the run scope only, the OAuth registration and whether `http://127.0.0.1:<port>/callback` is accepted as a redirect.
6. Run each fixture action once with a harmless value and note the task or credit counts on the account, the time to answer, and what a timeout looks like (Make: run a scenario slower than 25 s).
7. Read the general Zapier terms of service and the Make Master Services Agreement for automated or third-party client use, and note any clause that matters.
8. Hand the saved `tools/list` files and notes back in a PR under `.ai/specs/research/` (no tokens, no account ids).

## Sources (all read 2026-12-10)
- Zapier: https://docs.zapier.com/mcp/overview/how-connections-work, https://docs.zapier.com/mcp/overview/how-tools-work, https://docs.zapier.com/mcp/overview/usage, https://docs.zapier.com/mcp/manage/configure-your-actions.md, https://docs.zapier.com/mcp/manage/security, https://docs.zapier.com/mcp/manage/switch-modes, https://docs.zapier.com/mcp/manage/server-access, https://docs.zapier.com/mcp/get-started/connect, https://docs.zapier.com/mcp/get-started/connect/other.md, https://zapier.com/mcp, https://docs.zapier.com/llms.txt
- Make: https://developers.make.com/mcp-server/make-mcp-server.md, https://developers.make.com/mcp-server/connect-using-oauth.md, https://developers.make.com/mcp-server/connect-using-oauth/usage-with-claude.md, https://developers.make.com/mcp-server/connect-using-api-key, https://developers.make.com/mcp-server/connect-using-api-key/scenarios-as-tools-access-control, https://developers.make.com/mcp-server/make-cloud-mcp-server, https://help.make.com/make-mcp-server, https://help.make.com/mcp-toolboxes, https://help.make.com/operations, https://www.make.com/en/pricing, https://www.make.com/en/terms-and-conditions, https://developers.make.com/llms.txt
- Lead only (not Zapier's page): api-evangelist catalogue entry for Zapier MCP OAuth endpoints.
