# Zapier MCP managed mode (spec step 0.3, owner part)

LIN-91. Evidence from the owner's test account, read on 2026-12-19. These results partly cover the managed-mode part of prerequisite 7 for Stage 1. See the [earlier public findings](2026-12-10-actions-zapier-make-mcp.md) and the [post-meeting actions spec](../2026-12-09-post-meeting-actions.md).

No meeting content was sent. The only calls were `initialize`, `tools/list` and the two read helpers, with fixed arguments: tool names, the property name `table_id`, and the selected table value returned by the enum helper.

Two facts come from the owner's notes, not from the evidence files: the trial ends on **2027-01-02** (before Zapier charges one task per successful call from **2027-01-05**) and the fixture table had **zero rows**.

## Sign-in and transport

- The client sent `Authorization: Bearer` over Streamable HTTP, with JSON-RPC POSTs accepting JSON and event streams. Whether the bearer value is a connection token or an OAuth access token was not established. The client reads `Mcp-Session-Id` from the initialization response and sends it on later requests in the session, but the captures do not show whether the server returned that header.
- `initialize` negotiated protocol `2025-06-18` and returned `capabilities.tools.listChanged: false`. `serverInfo` identifies `zapier` (title **Zapier**, version `1.0.0`), describes running enabled actions, and includes a website and PNG and SVG icons.
- The server's `instructions` say “Each property's `_meta` names the helper tool that gives its valid values or keys” and “confirm the target when you are not sure.” A single lookup match is insufficient when the request is ambiguous. The instructions say to ask the user to choose and to resolve the schema again after edits to arguments marked `zapier/alters_dynamic_properties`.
- `initialize` and `tools/list` response times are unavailable. The scripts print elapsed times, but the retained captures contain no measurements for those requests. The helper call timings are below.

## Tools on the list

The capture lists three helpers and two separate actions. The four annotation values are in this order: `readOnlyHint`, `destructiveHint`, `idempotentHint`, `openWorldHint`. A dash means the server omitted the hint.

| Tool | Title | Annotations | `inputSchema` properties | `inputSchema.required` | `outputSchema` |
|---|---|---|---|---|---|
| `get_dynamic_properties_schema` | Get Dynamic Properties Schema | true, false, true, true | `tool_name` (string), `tool_arguments` (object) | `tool_name` | Object with required `schema` (JSON Schema object) |
| `list_dynamic_enum_values` | List Dynamic Enum Values | true, false, true, true | `tool_name`, `property_name`, `search`, `cursor` (strings), `tool_arguments` (object) | `tool_name`, `property_name` | Object with required `values` (array of objects with required `value` and optional string `label`), optional string `next_cursor` and `note` |
| `get_configuration_url` | Get Configuration URL | true, —, —, — | None | Absent | Absent. Its description says the result is a plain-text configuration link. |
| `zapier_tables_create_record` | Zapier Tables: Create Record | false, false, false, true | `output_hint` (string), `table_id` (string or null), `dynamic_properties` (object) | Absent | Absent |
| `zapier_tables_find_records` | Zapier Tables: Find Records | true, false, true, true | `output_hint` (string), `table_id` (string or null), `paging_token` (string pagination cursor), `dynamic_properties` (object) | Absent | Absent |

Both action descriptions for `output_hint` begin with “REQUIRED.” Neither action declares an `inputSchema.required` array, so schema validation alone cannot require `output_hint` or any other top-level field. Whether the action rejects a missing hint was not tested.

The annotations distinguish the advertised read (Find) from the advertised write (Create, marked non-read-only, non-destructive and open-world). They do not prove an action's effects or establish which fields are valid or safe (LIN-86). V2 permits `readOnlyHint: true` to narrow the offered actions, so Find is a schema example and would be left out of the approval list.

## Field keys and the static schema

- **Field keys are opaque, not names.** In `helpers-table.json`, the Create schema under `structuredContent.schema.properties` has three properties whose keys are generated-looking opaque identifiers (one per column, with no readable name inside the key). No property has a `title`. The column name appears only at the start of `description`: “Title. Supports line breaks and up to 10k characters. Additional text is truncated.”, “Due date. Dates and times can be set with values such as “now”, “today”, “tomorrow” and modified with “+1d”, “+45m”, or even “+1y”. …”, and “Done”.
  - **LIN-88:** the card cannot show a field label from the key; the only human label is the first words of `description`, which is free prose.
  - **LIN-87:** the model fills arguments before the resolved schema is fetched, keyed by the field names it expects; V6 maps by exact property name or title, and neither `Title`, `Due date` nor `Done` exists as a key or a `title`, so the mapping would not match and the values would stay empty for the user.
  - **Proposal:** derive a display label from the leading words of `description` when a property has no `title`, and let V6 match a key, a `title`, or that leading label (folded); alternatively leave model-supplied values empty for the user when a resolved schema has opaque keys.
- **The static `inputSchema` of both actions** has exactly three properties: `output_hint` (string), `table_id` (`anyOf: [string, null]`, with `_meta` `zapier/dynamic_enum` and `zapier/alters_dynamic_properties`) and `dynamic_properties` (open `object` with `_meta` `zapier/dynamic_properties`). Neither action declares `required`. In the spec's “Schema → card field” table `anyOf` and `object` are `unsupported`, and both properties are optional, so I20 leaves both out with the one-line notice. The only supported static field is then `output_hint` (a string), so a Create card could be approved with only `output_hint` and the resolved fields would never appear. Proposed rows for that table (LIN-86) are under “Proposed spec changes”; the spec is not changed here.
- **Limits stated only in descriptions** (from the schema text; not checked by a call): Title supports line breaks and up to 10k characters, and additional text is truncated; Due date has no JSON Schema `format` and accepts relative phrases such as “now”, “today”, “tomorrow”, “+1d”, “+45m” and “+1y”; in the resolved Find schema, `filter_count` (“1” to “5”, default “1”) and `field_data_key` change the `dynamic_properties` schema, and `field_data_key` says to use `list_dynamic_enum_values` for its values. Unlike `table_id` in `tools/list`, none of the Find properties carries `_meta` (`zapier/dynamic_enum` or `zapier/alters_dynamic_properties`): those dependencies are described only in prose. The Find keys (`filter_count`, `use_stored_order`, `field_data_key`) are readable names, unlike the opaque Create keys, but also have no `title`.

## `get_configuration_url` and the managed/agentic check

`get_configuration_url` is on the managed server's list: read-only, no inputs, and its description says it returns the plain-text URL of the web page where the user adds, edits or removes the server's actions. The [2026-12-10 note](2026-12-10-actions-zapier-make-mcp.md) lists `get_configuration_url` among the 16 static meta-tools of agentic mode (configuration category), so a tool name alone does not distinguish the modes. V2 in the spec and step 6.2 say a managed Zapier connector offers no tool when `tools/list` holds Zapier's agentic meta-tools (`inspect_zapier_actions`, `execute_zapier_write_action`, `enable_zapier_action`, …); read with the note's full list, that rule would treat this real managed server as agentic and offer nothing (LIN-92). **Proposal:** name the discriminating agentic tools in V2 and step 6.2 (`inspect_zapier_actions`, `enable_zapier_action`, `execute_zapier_write_action`, `execute_zapier_read_action`, and the other action-management meta-tools) and exclude `get_configuration_url`, which managed servers also expose; under V2's narrowing rule its `readOnlyHint: true` leaves it out of the cards anyway.

## Limits and cost

- No rate-limit or retry headers are recorded. The scripts check the initialization headers for those names, but the captures do not preserve the headers or the check's output. Actual request-rate limits are unknown.
- Zapier's usage page, as read on **2026-12-10**, listed no cap on tools per server or calls per session and gave no request-rate limit. It said MCP uses the existing Zapier plan. Successful calls cost zero tasks until **2027-01-05 at 12:00 ET**, then one task. Failed calls cost zero and a batch is billed once. At the plan limit, calls fail unless pay-per-task is enabled. The date and terms were not reverified on 2026-12-19. Task counts for these managed helpers and any separate charge for discovery were not measured. [Zapier MCP usage](https://docs.zapier.com/mcp/overview/usage) · [2026-12-10 research](2026-12-10-actions-zapier-make-mcp.md#rate-limits-and-cost-httpsdocszapiercommcpoverviewusage)

## Dynamic properties and what this means for the spec

The action schemas declare an open `dynamic_properties` object. They give no child fields or required list. Its resolver is `get_dynamic_properties_schema`, and its shape depends on `table_id`. The table field is marked `zapier/dynamic_enum` and `zapier/alters_dynamic_properties`. The tool descriptions require resolving the table choices and then the field schema before running the action.

**Observed sequence**

1. `tools/list` with empty parameters returned the five tools and their static schemas. Response time unavailable.
2. `tools/call` for `list_dynamic_enum_values` with `tool_name: zapier_tables_create_record` and `property_name: table_id` returned a page of selectable values and display labels. An earlier call returned an empty list in **1.10 s**. In the fixture run it returned **`[Table] Lintel test`** and a continuation cursor (`next_cursor`) in **1.44 s**. The cursor was not followed, so the table list may be incomplete; two helper calls are a minimum, not a fixed count. The fixture table had zero rows (owner's note; not in the captures).
3. `tools/call` for `get_dynamic_properties_schema` takes the action's name as `tool_name` and the selected value as `tool_arguments.table_id`. With empty `tool_arguments`, the result was an empty object schema with a note to resolve the table first and call again (Create **0.43 s**, Find **0.55 s**). The note is present in the result even though the helper's declared output schema allows only `schema`. With the table selected, `structuredContent.schema` returned the following.

| Action | Resolved fields for `[Table] Lintel test` | Required inside `dynamic_properties` | Time |
|---|---|---|---|
| Create Record | **Title** and **Due date** are strings. Due date has no JSON Schema date format. **Done** declares a boolean type with string enum members `"false"` and `"true"`. | None declared | 0.72 s |
| Find Records | `filter_count` is a string enum from `"1"` to `"5"`, default `"1"`. `field_data_key` is a string for the lookup field, with choices to resolve as directed by its description. `use_stored_order` is an optional boolean with string enum members and a string default `"false"`. | `filter_count`, `field_data_key` | 1.50 s |

The Find response describes further dependencies on the filter count and lookup field. The captures stop before those choices are resolved. The boolean types and string enum values disagree, so they cannot be validated by treating those schemas as ordinary boolean controls or silently coercing the values. The test did not establish which representation the actions accept.

1. **D19, LIN-86 and LIN-88.** A universal card drawn from `tools/list` alone cannot know the action's actual fields, types or required flags. The resolved schema is specific to the action and selected table. Validate against that schema and the existing guard before sending a value. Show every field from the resolved schema and distinguish missing required values from unsupported or inconsistent definitions. A partial schema cannot support a ready-to-run card.
2. **Consent and tasks.** Both resolvers are `tools/call`, even though both advertise `readOnlyHint: true`. To show a complete card, Lintel needs them before final **Approve**. This changes the managed-mode approval flow under Z1 and Stage Q6. The existing pre-approval inspection and task consent (H2, I23–I25) apply to Stage 2's separate **Zapier suggestions** connector, with the H1 delete rule and approval to enable and run. They do not cover managed-mode field lookups or their possible task cost.
3. **Z4 and privacy.** Zapier describes `output_hint` as natural-language text from which it automatically generates a filter for the action's results. Does Zapier send this text to a model on its side? The evidence does not establish model use, the recipient, retention or logging. The hint is part of the payload sent to Zapier. D11 and ADR 0011 cover the chosen notes and detection provider, so they do not supply consent for this additional use. Keep meeting text out of the hint pending the owner's decision on the field and the I3 disclosure.
4. **Changing tables.** On a `table_id` edit, invalidate the old schema and any values tied to it. Resolve the schema for the newly selected table, revalidate the card, and block approval until the new fields have been reviewed. The observed empty-to-selected change confirms the dependency. Switching between two populated table choices was not tested.
5. **Freshness and the fingerprint.** The fingerprint stored with a dynamic card comes from `tools/list`, whose static schema stays the same when a table column is added, removed or renamed; it covers only `output_hint`, `table_id` and `dynamic_properties`. Checking `tools/list` again at the end of the 10 s hold therefore would not detect a column change. In option A, re-checking the resolved schema at that point needs another `get_dynamic_properties_schema` call (extra latency and possible task use).

## Proposed spec changes

| Decision or ticket | Proposed text |
|---|---|
| Z1 and Stage Q6 | “For managed Zapier, the user's explicit request to load fields authorizes only the disclosed metadata calls for the selected action or target. The execution call still requires approval of the completed card and the hold.” |
| Z4 | “Treat `output_hint` as a result-filter instruction described as required by Zapier. Record the mismatch with `inputSchema.required`. Decide whether and how to expose it after confirming how Zapier processes the text and what the card must disclose under I3.” |
| M2 | “None of the M2 cases listed above is shown by this evidence. Step 0.3 returns to the owner under its general return rule, because the findings change this spec's assumptions (a card drawn from `tools/list` alone cannot show the action's fields; complete cards need `tools/call` helpers before approval), and under Stage Q6, which puts calls to Zapier before the click in Stage 2.” |
| LIN-86 | “Offer only fields supported by the validated schema for the selected target. Keep unresolved, inconsistent or unsupported fields out of the payload, and block execution where they prevent validation. Enforce the action guard independently of server annotations.” |
| LIN-88 | “Show the resolved fields and mark the required ones. Label a partial card as incomplete, and disable approval until the target-specific schema has been resolved and reviewed.” |
| LIN-92 | “On managed Stage 1, use the two named metadata helpers only for the selected configured action. Disclose the calls and potential task use, pass only the tool and lookup dependencies, and resolve again on target changes. Bind approval to the selected target and reviewed schema. Invoke the action only after approval and the hold.” |

Proposed rows for the spec's “Schema → card field” table (LIN-86, LIN-88, V6; proposal only):

| Schema property | Card field | Rule |
|---|---|---|
| `anyOf` with one type and `null` (nullable; `table_id`) | as that type, or `choice` when marked `zapier/dynamic_enum` in `_meta` | treated as optional; an empty field is left out, never sent as `null`; a dynamic enum's choices come from `list_dynamic_enum_values` |
| `object` with `_meta` `zapier/dynamic_properties` | the resolved fields | replaced by the fields of `get_dynamic_properties_schema` for the selected target, sent nested under the property's key; unresolved, inconsistent or unsupported resolved fields block the card (LIN-86) |
| a resolved property with no `title` (opaque key) | label from the first words of `description` | shown on the card and used for V6 matching; the key is what is sent |

| Option | Flow, risk and cost |
|---|---|
| **A. Load fields on explicit selection** | After the user selects an action, **Load fields** authorizes one `get_dynamic_properties_schema` call for a resolved target before **Approve**. When the target choices are missing, an explicit **Load tables** first authorizes the enum lookup, following `next_cursor` pages if needed. A new target requires a fresh schema call. The fixture flow needed at least two helper calls for a single action with no table already selected; it did not follow `next_cursor`. Re-checking the resolved schema at the 10 s hold needs another helper call. This adds latency and possible task use, and sends the selected target value as lookup metadata. |
| **B. Show known fields and open Zapier** | Show only the static `inputSchema` fields with **Open in Zapier** for completion. There are no resolver calls or related tasks in Lintel. The card cannot offer all fields or execute this action from Lintel. |
| **C. Load schemas at connection** | Disclose the lookup calls in the connect sheet and resolve for selected or enumerated targets at that point. More actions, tables and pages can increase up-front latency and task use, including for unused cards. Later changes can make the snapshot stale and still require a refresh. |

**Recommendation:** A for LIN-92, conditional on explicit consent to managed metadata calls and a decision on `output_hint`. B covers the case where the owner declines those calls or the schema cannot be validated. **Owner question:** May Stage 1 managed cards make these metadata calls at the user's request, with possible task use disclosed, and may they expose `output_hint` once its processing and required behavior are confirmed?

## Not checked

- Only the two metadata helpers were called. Neither action was executed. `get_configuration_url`, other `tools/call` operations, account side effects, actual helper billing, request-rate limits and OAuth were not checked.
- Whether the bearer value is a connection token or an OAuth token, and whether the server returned `Mcp-Session-Id`, were not checked. Pagination beyond the first page and whether a column change alters anything in `tools/list` were not checked.
- The selected-table schemas above are observed. Other tables, locked fields, multiple connections, deeper Find fields after choosing a lookup field, and action-level enforcement of the resolved types, required fields and `output_hint` remain unverified.
- Agentic mode (including H2's inspect and app-list side effects) and the Make toolbox are outside this capture. Current public pricing was not checked offline.
