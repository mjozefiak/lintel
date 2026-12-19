# LIN-49 evidence: actions mockups iteration 6

Every state is rendered in 4 variants: `<id>-<lang>-<theme>.png` with lang `en`/`pl` and theme `light`/`dark`.
States marked **XL** also have `<id>-xl-<lang>-<theme>.png` at text size XL (`ts=xl`).
Open a state live: `index-v6.html?<query>` (add `&lang=pl&theme=dark`). All names, hosts and addresses are fictional (`*.example`).


## Apple Reminders

| Name | What it shows | URL query |
|---|---|---|
| `reminders-ready` **XL** | The Apple Reminders card of a task you promised. Title, due day and list can be changed. The line under the form says macOS asks for access only when you click Add to Reminders. | `screen=note&tab=actions&item=rem&sel=r1` |
| `reminders-needs-you` | “Next Friday” has two readings, so Lintel leaves the day empty and asks. The button stays off until you choose. | `screen=note&tab=actions&item=rem&sel=r2` |
| `reminders-access-request` **XL** | The macOS question that appears after the first click on Add to Reminders. Drawn as an approximation: macOS draws the real one, and only its second paragraph is Lintel’s text. | `screen=note&tab=actions&item=rem&sel=r1&dlg=1` |
| `reminders-access-denied` **XL** | After “Don’t Allow”: the card stays, nothing is lost. Open System Settings, copy the text, or try again. | `screen=note&tab=actions&item=rem&sel=r1&rperm=denied` |
| `reminders-done` | Both cards done. The toast says “Added to Reminders” with Undo for 6 seconds. Undo removes exactly that reminder. | `screen=note&tab=actions&item=rem&sel=r2&state=done&rperm=allowed&rtoast=1` |
| `settings-reminders-not-asked` | Connected apps: one row for Reminders on this Mac. Nothing is asked until your first approval. | `screen=apps&rperm=before` |
| `settings-reminders-allowed` | The row after you allowed access. | `screen=apps&rperm=allowed` |
| `settings-reminders-denied` | The row after a refusal: one button, Open System Settings. | `screen=apps&rperm=denied` |

## Event length (30 minutes)

| Name | What it shows | URL query |
|---|---|---|
| `event-length-suggestion` **XL** | PROPOSAL. Nobody said how long, so the event is 30 minutes, marked “Lintel’s suggestion”. Choosing a length removes the mark. | `screen=note&tab=actions&sel=a2&h30=on&tall=1` |

## "Some tasks may be missing"

| Name | What it shows | URL query |
|---|---|---|
| `actions-missing-idle` **XL** | The warning above the list when the model’s answer was cut off, with Search Again. The tasks shown are complete. | `screen=note&tab=actions&sel=none&trunc=idle` |
| `actions-missing-searching` | While Lintel searches again. The list stays usable. | `screen=note&tab=actions&sel=none&trunc=searching` |
| `actions-missing-no-help` | The second search was cut off too. The warning stays and points to Notes. | `screen=note&tab=actions&sel=none&trunc=failed` |

## Ollama and LM Studio

| Name | What it shows | URL query |
|---|---|---|
| `ai-overview` **XL** | The pane that lists who can write notes and find actions. Ollama and LM Studio run; the built-in model is in use. | `screen=ai` |
| `ai-ollama-not-running` **XL** | Ollama is chosen but cannot be reached. The banner and the row say what to do. Nothing falls back to another recipient. | `screen=ai&ollama=down&chosen=ollama` |
| `ai-ollama-no-model` | Ollama runs but nothing is downloaded. Ollama loads a model when asked, so the fix is to download one. | `screen=ai&ollama=nomodel&chosen=ollama` |
| `ai-ollama-checking` | After Check Again, while Lintel asks Ollama. | `screen=ai&ollama=checking&chosen=ollama` |
| `ai-lmstudio-not-running` **XL** | LM Studio is chosen but cannot be reached; its local server may be off. | `screen=ai&lms=down&chosen=lms` |
| `ai-lmstudio-no-model` | The server answers, but no model is loaded in memory. | `screen=ai&lms=nomodel&chosen=lms` |
| `ai-narrow` | The same pane in a narrow window: rows wrap and no text is cut. | `screen=ai&ollama=down&chosen=ollama&narrow=1` |

## Claude API key

| Name | What it shows | URL query |
|---|---|---|
| `ai-claude-key-saved` | The key is saved and chosen. The panel at the bottom names who gets your transcripts and what never leaves the Mac. | `screen=ai&key=saved&chosen=key` |
| `claude-key-empty` **XL** | Provider Claude, a key field, where the key is kept, what is sent. Save is off until there is a key. | `screen=ai&sh=claudekey&sp=start` |
| `claude-key-filled` | The key is hidden as dots. Test Connection sends the key only, no meeting content. | `screen=ai&sh=claudekey&sp=filled` |
| `claude-key-testing` | While the test runs. | `screen=ai&sh=claudekey&sp=testing` |
| `claude-key-works` | Anthropic accepted the key. Save Key is on. | `screen=ai&sh=claudekey&sp=ok` |
| `claude-key-rejected` **XL** | Error: Anthropic did not accept the key. Nothing is saved. | `screen=ai&sh=claudekey&sp=invalid` |
| `claude-key-no-access` | Error: the key is valid but cannot use the models. | `screen=ai&sh=claudekey&sp=noaccess` |
| `claude-key-no-credit` | Error: the key’s account is out of credit, or it is asked too often. | `screen=ai&sh=claudekey&sp=limit` |
| `claude-key-offline` | Error: no internet, or Anthropic cannot be reached. | `screen=ai&sh=claudekey&sp=offline` |

## Own HTTPS server

| Name | What it shows | URL query |
|---|---|---|
| `ai-own-server-saved` **XL** | The server is chosen. The row and the bottom panel name the host that gets your transcripts. | `screen=ai&srv=saved&chosen=server` |
| `server-sheet-empty` | Address, key, and the rule: https only. | `screen=ai&sh=server&sp=start` |
| `server-sheet-host-named` **XL** | As soon as the address is valid, the sheet names the host and says what is sent there. | `screen=ai&sh=server&sp=filled` |
| `server-sheet-testing` | While the test runs. The test sends the key, no meeting content. | `screen=ai&sh=server&sp=testing` |
| `server-sheet-works` **XL** | The test found models. The main button names the host: choosing it is the consent. | `screen=ai&sh=server&sp=ok` |
| `server-sheet-http-refused` | Error: the address is not an https address. Nothing was sent. | `screen=ai&sh=server&sp=http` |
| `server-sheet-redirect-refused` | Error: the server sent Lintel to another address, and Lintel does not follow. | `screen=ai&sh=server&sp=redirect` |
| `server-sheet-unreachable` | Error: nothing answered at the host. | `screen=ai&sh=server&sp=unreachable` |
| `server-sheet-key-rejected` | Error: the server answered but did not accept the key. | `screen=ai&sh=server&sp=badkey` |
| `server-sheet-long-host` | A 60-character host name wraps and stays whole, so the consent never hides it. | `screen=ai&sh=server&sp=ok&long=1` |

## "Needs you" with a reason (proposal, superseded by v2 below)

| Name | What it shows | URL query |
|---|---|---|
| `needs-reason-person` **XL** | PROPOSAL. The email card waits for you and says why in plain words (two guests called Sigrid), shows what Lintel used, and has “Everything is right” next to Send. Confirming changes nothing. | `screen=note&tab=actions&item=ny&sel=n1&tall=1` |
| `needs-reason-speaker` | PROPOSAL. The ticket card says two people shared one microphone and that Lintel assumed you; “Everything is right” confirms it without editing. | `screen=note&tab=actions&item=ny&sel=n2&tall=1` |
| `needs-reason-words` | PROPOSAL. The reminder card says nobody said when, so the day is empty; confirming adds it without a due day. This reading of the third reason is an open question. | `screen=note&tab=actions&item=ny&sel=n3&tall=1` |
| `needs-confirmed` | The card is Ready; the line says you confirmed it and nothing was changed, so there is no “Edited” mark. Whether the confirmation is saved is an open question. | `screen=note&tab=actions&item=ny&sel=n1&conf=n1&tall=1` |
| `needs-list` | PROPOSAL. Three cards wait for you; each row says its reason under “Needs you”. | `screen=note&tab=actions&item=ny&sel=none` |
| `needs-list-one-confirmed` | The confirmed card is Ready; the other two still wait with their reasons. | `screen=note&tab=actions&item=ny&sel=none&conf=n1` |

## A promise that needs a file (proposal, superseded by v2 below)

| Name | What it shows | URL query |
|---|---|---|
| `file-promise-mail` **XL** | PROPOSAL. “I’ll email Sigrid the price list” needs a file. The note says “Add a file: new price list” and that Lintel adds no attachments; Open as Draft replaces Send. | `screen=note&tab=actions&item=fp&sel=f1&tall=1` |
| `file-promise-no-name` | PROPOSAL. Without a name the note says only “Add a file”. | `screen=note&tab=actions&item=fp&sel=f2&tall=1` |
| `file-promise-text-says-attached` | PROPOSAL. The second safeguard: the text says a file is attached, so the note says Lintel adds no attachments; the note goes away when the sentence is changed. | `screen=note&tab=actions&item=fp&sel=f3&tall=1` |
| `file-promise-slack` | PROPOSAL. Slack has no draft here: the note and Copy Text replace Send in Slack. | `screen=note&tab=actions&item=fp&sel=f4&tall=1` |
| `file-promise-list` | The four cards in the list; they are Ready, the note shows when a card is opened. Whether they should be Needs you is an open question. | `screen=note&tab=actions&item=fp&sel=none` |

## Variant v2: approved by the owner (2026-12-19)

The owner approved variant v2 with two corrections: **a reminder with no day is Ready** (no question about a day), and **choosing one of two people is not an edit** (no “Edited” mark). It replaces the two proposals above for the “Needs you” cards and for the file promise (those states are kept as they were, marked superseded). The Slack card of the file promise stays a proposal (Stage 2). The only question left open here is whether the list should say how many cards are left.

| Name | What it shows | URL query |
|---|---|---|
| `v2-needs-person` **XL** | Two buttons with name and address; nothing is chosen; Send and Open as Draft are off. No “Everything is right”: nothing to confirm. | `screen=note&tab=actions&item=ny&nv=2&sel=n1&tall=1` |
| `v2-needs-person-chosen` | The choice closes the question: the card is Ready and both buttons are on. No “Edited” mark: choosing is not an edit. | `screen=note&tab=actions&item=ny&nv=2&sel=n1&pick=2&tall=1` |
| `v2-needs-speaker` | The one card with something to confirm: “Everything is right” next to the approve button, which is off until then. | `screen=note&tab=actions&item=ny&nv=2&sel=n2&tall=1` |
| `v2-needs-speaker-confirmed` | Confirmed and saved for good; the card is Ready. | `screen=note&tab=actions&item=ny&nv=2&sel=n2&conf=n2&tall=1` |
| `v2-reminder-no-day` | Nobody said when: the card is Ready, with the quiet line “No due day. The reminder is added without one.” No question, no day buttons. | `screen=note&tab=actions&item=ny&nv=2&sel=n3&tall=1` |
| `v2-needs-list` | Two cards say “Needs you” with their reason in the row; the reminder with no day is Ready. | `screen=note&tab=actions&item=ny&nv=2&sel=none` |
| `v2-file-list` | Three cards say “Needs you” with the reason “Add a file”, so it shows without opening a card. Slack stays as in the pull request. | `screen=note&tab=actions&item=fp&nv=2&sel=none` |
| `v2-file-mail` **XL** | Status “Needs you · Add a file”; Open as Draft is ON (it settles it); no “I added the file” button. | `screen=note&tab=actions&item=fp&nv=2&sel=f1&tall=1` |
