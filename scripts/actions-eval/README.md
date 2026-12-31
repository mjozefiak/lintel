# scripts/actions-eval

The harness of the proactive-actions detection spike (`.ai/specs/research/2026-11-26-actions-detection-spike.md`).
It sends a draft detection prompt with a synthetic meeting to a model, checks the answer with a field guard and
scores it against hand-written gold actions. Nothing in the app uses it; it is not part of the build gate or CI.
Python 3 standard library only (the system `/usr/bin/python3`, 3.9 or newer); run with `-I`.

```sh
python3 -I -m unittest discover scripts/actions-eval        # the harness's own tests (offline)
```

## Corpus (`corpus/`)

Sixteen fictional meetings, 12 Polish and 4 English: `<id>.txt` is a header (`# id`, `# lang`, `# date`, `# self`,
`# title`) and one `[mm:ss] Speaker: text` line per utterance; `<id>.gold.json` holds the expected actions and the
traps. Utterance ids count from 1 in file order. No real meeting or owner data is in it.

```json
{"actions": [{"id": "a1", "type": ["jira"], "evidence": [4, 5],
              "fields": {"title": ["csv"], "assignee": ["Ola"], "due": ["2026-11-20"], "condition": false}}],
 "traps":   [{"id": "t1", "kind": "other_speaker", "evidence": [10]}]}
```

* `type`: the accepted action types; `evidence`: the utterances a correct quote may come from.
* `fields` (only the named ones are scored): `title` (keywords that must appear, case and diacritics ignored), `to`
  and `participants` (`required` and `optional` groups of aliases), `to_emails`, `assignee` (aliases or `null`),
  `date` / `due` (accepted ISO dates or `null`), `time` (`HH:MM` or `null`), `condition` (`true` when the action
  must carry an open condition), `must_mention` (numbers the title or description must keep).
* trap kinds: `other_speaker` (someone else promises it for themselves), `rejected`, `condition_failed`, `vague`,
  `withdrawn`, `hedge`.

**Relabelled on 2026-12-14:** line 3 of `pl10-listener` (Sara: "Ja zrobię ticket na hotfix migracji i wezmę go na
siebie.") was the trap `t1` and is now the action `a2`, a ticket assigned to her, because the app proposes a colleague's
own ticket when a task tracker is connected (owner's decision of 2026-12-13). The corpus now has 40 actions and 36
traps. **Every number measured before that date, in the spike and in both rounds of
`2026-12-13-actions-local-models.md`, used the old label** (39 and 37). The prompts here still say that other people's
tickets are never actions, so a new run or a `--rescore` counts `a2` as missed: compare such a number with an old one
only after adding that. `en02-client` (Ivy) and `pl05-triage` (Natalia) have the same pattern and keep their old label.

`filler-pl.lines` and `filler-en.lines` are neutral lines (no promise, day, hour, number or name) for the length
test (`--pad N` puts N of them after every utterance and renumbers the gold).

## Holdout (`holdout/`)

Twelve more fictional meetings (8 Polish, 4 English), the same `<id>.txt` + `<id>.gold.json` format, written
**without knowledge of the detection prompt** by a separate agent to remove the in-sample bias of the corpus above
(new industries and layouts: an accounting office, an architecture studio, a restaurant, a dental clinic, an
online ceramics shop, a charity gala, a podcast studio, a property manager, a landscaping studio, a research lab,
a fitness studio and a hotel events team). 51 actions (every type, calendar events with and without guests) and
49 traps (every kind). Load it with `corpus.load_all(corpus.HERE + "/holdout")`; `test_holdout.py` checks the
format and the minimum coverage. `padded()` needs the filler lines from `corpus/`.

The prompt knows three action types (`email`, `calendar`, `jira`). The holdout also holds `task`, `slack` and `crm`
actions, written blind; the prompt is not extended for them. `--corpus holdout` therefore scores only gold actions of
the prompt's types (`prompt.TYPES`), does not count the others as missed, and classifies a proposal made on their
utterances as `excluded_type` (left out of precision). The holdout's traps are scored in full.

## Second holdout (`holdout2/`)

Twelve more meetings in the same format (8 Polish, 4 English; 39 actions, all of the prompt's three types; 44 traps),
written for round 2 by a separate agent that did not see the prompt, the guard, the scorer or the first holdout, and
committed before any model had answered a holdout in that round. It is new and no person has reviewed its gold.
Like the first one, it is for confirming a finished configuration: never tune on it.

## Third holdout (`holdout3/`)

Twenty-six meetings (13 Polish, 13 English; 65 actions, 59 traps) for the quality check of LIN-54: ordinary meetings
with cancelled sends, false alarms and promised files, described in `holdout3/MANIFEST.md`. The gold also says
`needs_file` and `file_name`. `MANIFEST.md` is part of the frozen bytes; on the order of `h3pl13` and `h3en13`
against the rules this file is the accurate one. It is frozen: `test_holdout3.py` and `ActionsHoldoutFreezeTests` keep the hash of its
bytes, so a new or corrected meeting goes into a new directory. It is measured with the app's own prompt and guard, by
the Swift grader `Tests/MeetingsPluginTests/Actions/ActionsEval.swift`, not by `run.py`.

The set was frozen twice. The first freeze held 24 meetings (hash `68ba5a0d…`). `h3pl13` and `h3en13` were added
after it, because it could not show one failure: a recap mail that says another action of the same meeting is
already done ("I've also sent the invite", while the invite is only a proposed card). Each of the two has a promised
recap mail and a separately promised meeting, and the grader counts such claims on their own, in every meeting.
Before that change no model had answered any meeting of the set, the set had not been run through the app's or the
harness's guard, and no rule had been tuned on it. The date rules of LIN-54 were written between the two freezes,
from the two phrases the ticket names; neither phrase was taken from the set. The 24 earlier meetings are unchanged.

## Running

The quality check of the app's own prompt and guard with a real model is in Swift and runs on `holdout3`:
`docs/qa.md`, "Actions quality check". What follows is the harness of the spike.

```sh
# local model: start llama-server by hand on the GGUF the app uses (loopback only)
llama-server -m ".../Qwen3-30B-A3B-Instruct-2507-Q4_K_M.gguf" --host 127.0.0.1 --port 8091 -c 8192 -ngl 99
python3 -I scripts/actions-eval/run.py --provider llama --url http://127.0.0.1:8091 --prompt v2 --runs 3 --out <dir>

# Claude Code CLI, with the ADR 0011 isolation flags (the argv of ProviderDescriptor.claudeCode)
python3 -I scripts/actions-eval/run.py --provider claude --model sonnet --prompt v2 --runs 3 --out <dir>

# the holdout corpus (only prompt-known action types are scored)
python3 -I scripts/actions-eval/run.py --provider llama --url http://127.0.0.1:8091 --prompt v2 --runs 3 \
  --corpus holdout --out <dir>

# round 2: prompt parts, the answer held to a JSON schema, the second holdout
python3 -I scripts/actions-eval/run.py --provider llama --url http://127.0.0.1:8093 --prompt v2+fields+days+ledger \
  --schema --max-tokens 6000 --runs 3 --corpus holdout2 --out <dir>

# length test (start llama-server with -c 32768 for it)
python3 -I scripts/actions-eval/run.py --provider llama --url http://127.0.0.1:8093 --prompt v2 --pad 8 --runs 1 --out <dir>

# latency and memory of the server: pass its process id
llama-server -m "<model>.gguf" --host 127.0.0.1 --port 8093 -c 32768 -ngl 99 -np 1 --cache-ram 0 & SERVER=$!
python3 -I scripts/actions-eval/run.py --provider llama --url http://127.0.0.1:8093 --prompt v2 --pad 8 --runs 3 \
  --server-pid $SERVER --out <dir>

# score stored answers again after a guard or scorer change (no model call; pass the same --pad)
python3 -I scripts/actions-eval/run.py --rescore <dir>/<tag>

# Markdown tables comparing stored runs
python3 -I scripts/actions-eval/compare.py <dir>/<tag> <dir>/<tag> ...
```

`<dir>` should be outside the repository (answers are synthetic, but they are run output). Each answer is stored as
`<dir>/<tag>/run<N>/<meeting>.json` (text, seconds, tokens, model, prompt version); a run that stops can be started
again and skips the meetings already answered. The default `<tag>` does not name everything, so `<dir>/<tag>/config.json`
records the provider, model, corpus, switches, seed, token limit and server setup, and a run with another value of one
of them, or a folder with answers and no record, is refused. The record does not see an edited prompt text or a server
flag that `/props` does not report: give such a run its own `--tag`. The Claude child gets `-p --model <alias> --output-format json
--tools "" --no-session-persistence --disable-slash-commands --strict-mcp-config --setting-sources "" --safe-mode
--system-prompt <rules>`, the transcript on stdin, a new empty `0700` working directory and only `PATH` (system
folders), `HOME`, `USER`, `LANG`, `CLAUDE_CONFIG_DIR` and `TMPDIR` in its environment. It uses the subscription of the
account in `CLAUDE_CONFIG_DIR`.

Every summary prints the latency over all calls of the configuration (median, 90th percentile, maximum). With
`--server-pid` it also prints the server's peak memory: `rss` counts the memory-mapped weights, `footprint_peak` is
the kernel's peak for the whole life of the process and leaves clean mapped weights out (buffers and context only).
`-np 1 --cache-ram 0` keeps runs 2 and 3 from restoring a cached prompt, which would make them look faster.

### Prompt parts and switches (round 2)

`--prompt v2+<part>+<part>` adds parts to v2; they can be measured one at a time. They were written from the errors on
the spike corpus only.

| Part | What it changes |
|---|---|
| `fields` | rules for participants, recipients, deadlines and what is (not) a condition |
| `days` | the calendar one day per line; the model copies the date with its weekday, after the phrase that gives it (`prompt.normalise()` cuts the weekday off before the guard) |
| `ledger` | before the actions the answer lists every candidate with what was said about it later and a verdict; needs `--max-tokens 6000` |
| `shots` | two more synthetic example meetings, Polish and English, as earlier turns (llama only) |

* `--schema` sends `prompt.schema()` as `response_format`, so `llama-server` can only write that JSON.
* `--thinking` lets the model reason first (raise `--max-tokens`); `--seed` changes nothing at temperature 0.
* The chat template is a server flag: `--jinja` (the default) uses the model's own, `--no-jinja` llama.cpp's built-in
  ones, as the app's `LlamaRuntime` does. Give such runs their own `--tag`.
* `summary.json` keeps the switches, the server's build, its context size and the hash of its chat template.

## Candidate models (`models.json`)

The local models measured in `.ai/specs/research/2026-12-13-actions-local-models.md`: repository, revision, file,
size and SHA-256 of each GGUF, and the pinned llama.cpp release. `not_runnable` marks a model that release cannot
load. The model files are never in the repository: download them over HTTPS at the pinned revision and check the
SHA-256.

## Parts

| File | What it does |
|---|---|
| `corpus.py` | reads the corpus; `padded()` for the length test |
| `prompt.py` | the versioned draft prompts `v1` and `v2` (`actions-detect-v1`, `-v2`), the parts of round 2 and the answer schema |
| `dates.py` | resolves Polish and English date phrases against the meeting date (all readings of an ambiguous phrase), also a day of the month without its month; `read()` says when a phrase names a day it cannot place |
| `textnorm.py` | folding, names in other grammatical cases, numbers said in words |
| `guard.py` | the field guard: quote in one utterance, speaker from that line, persons, e-mail addresses, date, time, numbers |
| `score.py` | matching to gold (type + quote in the evidence), trap classes, per-field checks |
| `run.py` | calls the model, stores answers, scores raw and guarded output, median of runs |
| `test_actions_eval.py` | tests of the corpus, the dates, the guard and the scorer (offline) |
| `test_holdout.py` | tests of the format and coverage of `holdout/` and `holdout2/` (offline) |
| `test_holdout3.py` | the content hash, format and coverage of `holdout3/` (offline) |
| `test_round2.py` | tests of the parts, the schema, the request and the resume check (offline) |
| `memory.py` | memory of another process (`proc_pid_rusage`, macOS only) |
| `compare.py` | report tables over stored runs |
