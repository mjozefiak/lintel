# Local actions model measurement (actions spec, step 0.2)

> Date: 2026-12-13. Step 0.2 of `.ai/specs/2026-12-09-post-meeting-actions.md` (D7, D8, R4). Data for the owner, who
> sets the local threshold; nothing here is a decision. Synthetic meetings only. Harness: `scripts/actions-eval/`.

> **Round 2 (section 9) goes further:** with a longer prompt and a JSON schema, both recommended models meet the minimum
> on the padded corpus and the holdout. Sections 1 to 8 are round 1 as it was measured.

> **Section 10 (2026-12-18)** measures Qwen3.6-35B-A3B again after the guard's date rule was fixed: both holdouts are at
> the minimum, holdout v2 with no action to spare.

## 1. Result in short

* **On the padded spike corpus, only Qwen3.6-35B-A3B meets the "not worse than the spike" minimum**: recall 0.97,
  precision 1.00, every field right 0.87, 0 traps.
* **No model reaches the same numbers on both the padded corpus and the holdout.** On the holdout Qwen3.6 makes 5 wrong
  proposals in 37 (precision 0.86, 3 traps). Gemma 4 26B-A4B is the reverse: 1 wrong proposal over both corpora, but
  on the padded corpus only 0.64 of its actions have every field right.
* **The baseline misses the minimum on the app's llama.cpp build.** Qwen3-30B-A3B scores 0.90 precision, 0.69 every
  field right and 3 traps on the padded corpus. The spike's numbers come back exactly on an older build (section 5).
* **Recommendation:** Qwen3.6-35B-A3B first, Gemma 4 26B-A4B as the alternative (section 6). Each needs a small change
  in the app's llama.cpp runtime before it can be used.

## 2. Method

* **Build:** the official macOS arm64 asset of llama.cpp release b11600, the release the app pins (`Package.swift`),
  commit `ace20f679`; SHA-256 checked against GitHub's digest.
* **Server:** `llama-server --host 127.0.0.1 -c 32768 -ngl 99 -np 1 --cache-ram 0`, one model at a time, loaded before
  the runs. `run.py` sends temperature 0, at most 3000 output tokens and thinking switched off.
* **Differences from the spike:** `-np 1 --cache-ram 0` stops runs 2 and 3 from restoring a cached prompt, which would
  make latency look better. 32768 tokens is used for every corpus (the spike used 8192 without padding). With the
  spike's own flags the baseline gives the same answers, word for word.
* **gpt-oss-20b** cannot switch reasoning off, so it ran with `--reasoning-effort low`. No answer was cut off.
* **Prompt and guard:** the spike's prompt v2 and guard, unchanged for every model. Scores are after the guard.
* **Corpora:** the spike corpus with `--pad 8` (16 meetings, 39 actions, 37 traps, 4.2k to 14.7k input tokens counted
  with the baseline's tokenizer), the holdout (12 meetings, 49 traps, 32 scored actions; 19 more have types the prompt
  does not know and are not scored), and the spike corpus without padding, to compare with the spike's main table.
* **Precision on the holdout:** a proposal that quotes a line of one of the 19 unscored actions, and of no scored one, is
  also left out (`excluded_type` in `score.py`). Per run, after the guard, that is 8 proposals for Qwen3.6 and 10 for
  Gemma 4 with v2, and 10 and 13 with the final prompt of round 2 (counted again from the stored answers of round 2's
  runs; the raw answers of the other five models were not found).
* **Runs:** 3 per model and corpus. Decoding is greedy: every answer was the same in all 3 runs, except one gpt-oss-20b
  answer on the holdout, which did not change its score. So the 3 runs add latency samples, not evidence on quality.
* **Latency:** seconds per meeting over all calls (48 or 36). **Peak memory:** highest resident size of the server,
  sampled every second, memory-mapped weights included.
* **Machine:** Apple M4 Max, 128 GB, macOS 27.

## 3. Models

Quantisation is Q4_K_M, with two exceptions. The Gemma 4, Qwen4 and Qwen3.6 repositories offer Q4_K_M only as Unsloth's
`UD-Q4_K_M`. gpt-oss-20b is released in MXFP4, so that native format was used. Full revisions are in
`scripts/actions-eval/models.json`.

| Model | Repository and revision | File | SHA-256 | License |
|---|---|---|---|---|
| Qwen3-30B-A3B-Instruct-2507 | `unsloth/Qwen3-30B-A3B-Instruct-2507-GGUF` @ `eea7b2be5805` | `Qwen3-30B-A3B-Instruct-2507-Q4_K_M.gguf` (18.6 GB) | `6c997b8af17debdfb01d890214400ccbab00db6acc0ba8da5de1cc906c4774d0` | apache-2.0 |
| Gemma 4 26B-A4B it | `unsloth/gemma-4-26B-A4B-it-GGUF` @ `c099eb48e663` | `gemma-4-26B-A4B-it-UD-Q4_K_M.gguf` (16.9 GB) | `f2c28b3dc4776931ac6f879e11f203dec637ea0f14267a86ec8f6165f63f293f` | apache-2.0 |
| Qwen4-35B-A3B | `unsloth/Qwen4-35B-A3B-GGUF` @ `3260a77d6f04` | `Qwen4-35B-A3B-UD-Q4_K_M-00001-of-00002.gguf` (23.7 GB) | `d37d19099ff3c2eebc58c0bea9e0919fb4a1a4697d61e6081660762489b5f433` | apache-2.0 |
| Qwen4-35B-A3B | `unsloth/Qwen4-35B-A3B-GGUF` @ `3260a77d6f04` | `Qwen4-35B-A3B-UD-Q4_K_M-00002-of-00002.gguf` (11.5 GB) | `419b93856e79a6f2338160d98d3b6b75042c57786af92c3010405b7b808dc4b4` | apache-2.0 |
| Qwen3.6-35B-A3B | `unsloth/Qwen3.6-35B-A3B-GGUF` @ `a483e9e6cbd5` | `Qwen3.6-35B-A3B-UD-Q4_K_M.gguf` (22.1 GB) | `ac0e2c1189e055faa36eff361580e79c5bd6f8e76bffb4ce547f167d53e31a61` | apache-2.0 |
| Mistral Small 3.2 24B Instruct 2506 | `unsloth/Mistral-Small-3.2-24B-Instruct-2506-GGUF` @ `b750ec229922` | `Mistral-Small-3.2-24B-Instruct-2506-Q4_K_M.gguf` (14.3 GB) | `a3cc56310807ed0d145eaf9f018ccda9ae7ad8edb41ec870aa2454b0d4700b3c` | apache-2.0 |
| gpt-oss-20b | `ggml-org/gpt-oss-20b-GGUF` @ `41e8a94d15d6` | `gpt-oss-20b-MXFP4.gguf` (12.1 GB) | `27cd6c432c7672cb812a92f611cf3ba7bbc35928262bb1e1253ff4ee6ae35901` | apache-2.0 |
| Gemma 3 27B it | `unsloth/gemma-3-27b-it-GGUF` @ `7cd0121f2530` | `gemma-3-27b-it-Q4_K_M.gguf` (16.5 GB) | `f1b699659942c777bd3ec0bcb527d6ebf34ae14ca76e3af103d58d0c9cbdadee` | gemma |
| Qwen3-32B | `unsloth/Qwen3-32B-GGUF` @ `931c84066f88` | `Qwen3-32B-Q4_K_M.gguf` (19.8 GB) | `8df67573b2c23484e02ec7af295e39bed7ee774f3771d5fda2978265b59370e7` | apache-2.0 |

**Qwen4-35B-A3B could not be measured.** b11600 refuses the file: `unknown pre-tokenizer type: 'qwen4'`. It would need
a newer llama.cpp in the app. Qwen3.6-35B-A3B took its place, so three newer models were tried and two measured.

## 4. Results

The minimum: recall at least 0.82, precision at least 0.93, every field right at least 0.73, at most 2 traps per run.
The spec defines it "on the same corpus", that is the spike corpus. The holdout is held to the same numbers here only
for comparison.

**Spike corpus, padded (`--pad 8`)**

| Model | Recall | Precision | Every field right | Traps per run | Median s | p90 s | Max s | Peak memory GB | All four at the minimum |
|---|---|---|---|---|---|---|---|---|---|
| Qwen3-30B-A3B (baseline) | 0.90 | 0.90 | 0.69 | 3 | 7.8 | 17.4 | 24.7 | 22.0 | no: precision, fields, traps |
| Gemma 4 26B-A4B | 1.00 | 1.00 | 0.64 | 0 | 6.5 | 13.6 | 15.6 | 18.9 | no: fields |
| Qwen3.6-35B-A3B | 0.97 | 1.00 | 0.87 | 0 | 6.4 | 13.5 | 16.2 | 23.0 | **yes** |
| Mistral Small 3.2 24B | 0.95 | 0.84 | 0.76 | 6 | 28.7 | 55.1 | 74.2 | 20.0 | no: precision, traps |
| gpt-oss-20b | 0.79 | 0.91 | 0.55 | 3 | 7.2 | 17.1 | 31.8 | 13.0 | no: recall, precision, fields, traps |
| Gemma 3 27B | 0.97 | 0.72 | 0.71 | 10 | 38.6 | 68.2 | 92.0 | 20.8 | no: precision, fields, traps |
| Qwen3-32B | 0.90 | 0.80 | 0.71 | 7 | 44.6 | 95.2 | 140.3 | 28.3 | no: precision, fields, traps |

**Holdout**

| Model | Recall | Precision | Every field right | Traps per run | Median s | p90 s | Max s | Peak memory GB | All four at the minimum |
|---|---|---|---|---|---|---|---|---|---|
| Qwen3-30B-A3B (baseline) | 0.91 | 0.88 | 0.93 | 3 | 4.8 | 5.7 | 6.1 | 22.0 | no: precision, traps |
| Gemma 4 26B-A4B | 1.00 | 0.97 | 0.91 | 1 | 5.3 | 6.4 | 7.4 | 18.8 | **yes** |
| Qwen3.6-35B-A3B | 1.00 | 0.86 | 1.00 | 3 | 6.5 | 9.0 | 11.0 | 23.0 | no: precision, traps |
| Mistral Small 3.2 24B | 1.00 | 0.97 | 0.84 | 1 | 15.6 | 19.7 | 22.0 | 19.9 | **yes** |
| gpt-oss-20b | 1.00 | 0.89 | 0.72 | 2 | 7.3 | 11.3 | 12.1 | 13.0 | no: precision, fields |
| Gemma 3 27B | 1.00 | 0.94 | 0.97 | 2 | 28.0 | 32.5 | 32.7 | 20.7 | **yes** |
| Qwen3-32B | 1.00 | 0.91 | 0.88 | 3 | 31.3 | 35.8 | 38.1 | 28.3 | no: precision, traps |

**Spike corpus, not padded**

| Model | Recall | Precision | Every field right | Traps per run | Median s | p90 s | Max s | Peak memory GB | All four at the minimum |
|---|---|---|---|---|---|---|---|---|---|
| Qwen3-30B-A3B (baseline) | 0.95 | 0.90 | 0.78 | 2 | 2.9 | 6.3 | 9.6 | 22.0 | no: precision |
| Gemma 4 26B-A4B | 0.97 | 0.95 | 0.87 | 1 | 3.3 | 6.5 | 8.4 | 18.9 | **yes** |
| Qwen3.6-35B-A3B | 0.95 | 0.97 | 0.95 | 0 | 3.8 | 5.7 | 8.0 | 23.0 | **yes** |
| Mistral Small 3.2 24B | 0.97 | 0.90 | 0.74 | 2 | 11.6 | 22.8 | 30.5 | 20.0 | no: precision |
| gpt-oss-20b | 1.00 | 0.91 | 0.64 | 2 | 3.9 | 9.0 | 9.8 | 13.0 | no: precision, fields |
| Gemma 3 27B | 0.97 | 0.90 | 0.79 | 0 | 20.1 | 31.6 | 38.3 | 20.8 | no: precision |
| Qwen3-32B | 1.00 | 0.97 | 0.69 | 0 | 18.5 | 33.5 | 38.5 | 28.3 | no: fields |

There were no server errors and no unparsable answers.

What goes wrong, on the padded corpus and the holdout together:

| | Qwen3.6-35B-A3B | Gemma 4 26B-A4B |
|---|---|---|
| Wrong proposals | 5: two failed conditions, one withdrawn promise, two duplicates (all on the holdout) | 1: a withdrawn promise (holdout) |
| Missed actions | 1 of 71 | 0 of 71 |
| Actions with a wrong field | 5 of 70 (all on the padded corpus) | 17 of 71 (14 on the padded corpus) |

* Gemma 4's padded field errors are spread out: deadline 4, participants 3, condition 3, and one each for recipient,
  date, time and assignee.
* The three dense models (Mistral Small, Gemma 3, Qwen3-32B) propose other people's promises on the padded corpus:
  5, 10 and 4 of their 7, 15 and 9 wrong proposals. They are also 4 to 7 times slower than Qwen3.6.
* The spec's budget is a p50 of at most 30 s for a 30-minute meeting. The longest padded meeting is about that long, so
  the "Max s" column is the closest figure: both mixture-of-experts candidates take about 16 s, the dense models 74 to
  140 s.

## 5. Why the baseline differs from the spike

The spike did not record its llama.cpp build. The baseline was run again, once per corpus, on the two other builds
installed on this Mac:

| Qwen3-30B-A3B, spike corpus | Recall | Precision | Every field right | Traps |
|---|---|---|---|---|
| Spike report, padded | 0.90 | 0.92 | 0.74 | 1 |
| Build 8115, padded | 0.90 | 0.92 | 0.74 | 1 |
| b11600, padded | 0.90 | 0.90 | 0.69 | 3 |
| Build 12110, padded | 0.90 | 0.90 | 0.69 | 3 |
| Spike report, not padded | 0.95 | 0.93 | 0.73 | 2 |
| Build 8115, not padded | 0.95 | 0.93 | 0.73 | 2 |
| b11600, not padded | 0.95 | 0.90 | 0.78 | 2 |
| Build 12110, not padded | 0.95 | 0.90 | 0.78 | 2 |

* Build 8115 gives the spike's numbers, so the spike most likely ran on it or on a close one. b11600 and 12110 give
  identical answers on all three corpora. The app ships b11600, so its numbers are the ones that count.
* **A build change alone moved precision by 0.02 and every field right by 0.05.** Differences of that size between
  models mean little, and a llama.cpp upgrade should repeat this measurement.
* The spike's own padded run (precision 0.92) is already just below the 0.93 minimum, which was taken from its runs
  without padding.

## 6. Recommendation (the owner decides)

**Qwen3.6-35B-A3B**, because it is the only model that meets the minimum on meeting-length transcripts, and wrong
fields are rare. **Gemma 4 26B-A4B** is the better choice if a wrong card is worse than a card whose fields need
correcting: it almost never proposes something it should not, and it needs about 4 GB less memory.

Points for the threshold (R4):

* If the threshold must hold on the holdout too, no measured model passes at the spike's numbers.
* Two of Qwen3.6's five holdout errors are duplicates, which the planned merging in code could remove. That would give
  a precision of about 0.91, still below 0.93, with the 3 traps left. This is arithmetic, not a measurement.

**Memory floor.**

| | Download | Peak at 32k context | Suggested floor |
|---|---|---|---|
| Qwen3.6-35B-A3B | 22.1 GB | 23.0 GB | 48 GB, until it is tried on a 32 GB Mac |
| Gemma 4 26B-A4B | 16.9 GB | 18.9 GB | 32 GB |
| Qwen3-30B-A3B (in the app today) | 18.6 GB | 22.0 GB | 32 GB (the catalog's value) |

The floors are a judgement, not a measurement: every run was on a 128 GB Mac. On a 32 GB Mac Qwen3.6 would leave about
9 GB for macOS, the apps and a running call, and macOS lets the GPU use only part of the memory. The app would also use
a smaller context than 32k, which lowers the peak a little.

**Needed in the app first.** `LlamaRuntime` formats prompts with `llama_chat_apply_template`, not with the model's own
Jinja template as `llama-server` does:

* Qwen3.6 switches reasoning off with an empty `<think></think>` block at the start of the answer. The app's path does
  not add it, so the model may reason first, which costs time and tokens. Read from the code and the model's template;
  not tested. (Round 2 tested it: the model writes the empty block itself and does not reason, section 9.4.)
* Gemma 4's template is not supported by that function (`docs/decisions/notes/2026-11-20-span-selection-measurement.md`).

The scores above hold in the app only once it sends the same prompt as `llama-server`.

## 7. Limits

* **Two gold entries of the first holdout are probably wrong** (found in review; gold and scores are unchanged).
  `en06-lab` `a4` expects a calendar slot that the next lines make impossible: the core is closed. `pl14-architecture`
  `t3` covers line 10, where the user takes on a new job (sending the prints to a print shop), so a card for that job
  counts as a trap. In the stored answers both models quote line 10 with both prompts; both propose `a4` with v2, and
  only Qwen3.6 with the final prompt of round 2. Arithmetic, not a rescore: with `a4` counted as a trap, or the line 10
  proposal left out of precision, or both, no holdout verdict of these two models changes. For the other five models
  this cannot be said.
* **Debatable gold:** `pl19-podcast` `a1` title and `a2` due, `pl17-ecommerce` `a2` due, `pl13-accounting` `a2` amount,
  `pl15-restaurant` line 2; in holdout v2 `h2pl02-browar` `t3`, and whether a person told to attend is optional
  (`h2en03` `a2`, `h2pl06` `a2`) or required (`h2en04` `a2`).
* **Small and synthetic.** One action is worth about 0.03 on either corpus. Padding is neutral filler, not a real
  30-minute conversation, and the texts only imitate recognition errors.
* **The prompt was tuned on the spike corpus with Qwen3-30B and Claude.** It was not adapted to any new model, and the
  spike corpus is in-sample for it. The holdout is the fairer test of detection, but its meetings are short: nothing
  here measures unseen meetings at full length.
* **One quantisation per model**, from different publishers' conversions.
* **Latency is a guide.** Other work and model downloads ran on the Mac at times. Repeating the baseline gave the same
  median (7.8 s) but a p90 of 13.6 s instead of 17.4 s. Model load time is not included.
* **Memory** was measured on `llama-server`, not in the app. With the server's default flags the baseline peaked at
  29.9 GB instead of 22.0 GB, so the flags matter.
* **Not measured:** a 32 GB or 48 GB Mac, the app's own runtime, the 8192-token windows of step 1.5, real meetings.

## 8. Reproduce

Download a model from `scripts/actions-eval/models.json` at its revision, check the SHA-256, then:

```sh
llama-server -m "<model>.gguf" --host 127.0.0.1 --port 8093 -c 32768 -ngl 99 -np 1 --cache-ram 0 & SERVER=$!
#   gpt-oss-20b only: add --reasoning-effort low
for CORPUS in "--pad 8" "--corpus holdout" ""; do
  /usr/bin/python3 -I scripts/actions-eval/run.py --provider llama --url http://127.0.0.1:8093 --prompt v2 --runs 3 \
    --server-pid $SERVER --out <dir> ${=CORPUS}   # zsh; in bash write $CORPUS
done
```

The raw answers are run output and are not in the repository.

## 9. Round 2 (2026-12-13)

The question of this round: can a local model meet the minimum on the padded spike corpus **and** the holdout? Same
machine, same b11600 build, same files (downloaded again, SHA-256 checked), guard and scorer unchanged.

### 9.1 Result in short

* **Yes, both models do, with one shared configuration:** a longer prompt, `v2+fields+days+ledger`, with the answer
  held to a JSON schema. Qwen3.6-35B-A3B has room to spare on both corpora; Gemma 4 26B-A4B is at the limit on the
  holdout (precision 0.94, 2 traps).
* **Neither model meets it on a second, new holdout** written for this round. Qwen3.6 misses only "every field right"
  (0.69, the minimum is 0.73); Gemma 4 misses that (0.66) and precision (0.90).
* **In "every field right", most of that gap comes from the guard, not the models.** Before the guard, 0.84 and 0.87 of
  the found actions have every field right. The guard then removes or changes 8 and 10 correct values (9.5).
* **The guard does not explain Gemma 4's precision.** 38 of its 42 proposals are right (0.90). Before the guard it is
  39 of 44 (0.89); even a guard that kept the one correct action it dropped, and still dropped the wrong one, would give
  39 of 43 (0.91). So a guard fix alone does not bring Gemma 4 to the minimum on holdout v2.
* **Cost:** the answer is about twice as long, so the median per padded meeting goes from about 7 s to 9 to 10 s, the
  longest from about 17 s to 24 s. The spec's budget is 30 s.

### 9.2 Final configuration on every corpus

3 runs each, one model on the Mac at a time. "v2" is round 1's prompt, run again. Minimum: recall 0.82, precision
0.93, every field right 0.73, at most 2 traps per run.

| Model, prompt | Corpus | Recall | Precision | Every field right | Traps per run | Median s | p90 s | Max s | Peak memory GB | At the minimum |
|---|---|---|---|---|---|---|---|---|---|---|
| **Qwen3.6, round 2** | spike, padded | 1.00 | 1.00 | 0.90 | 0 | 9.1 | 22.1 | 23.9 | 23.4 | **yes** |
| | spike | 1.00 | 1.00 | 0.95 | 0 | 6.6 | 10.6 | 12.6 | 23.4 | **yes** |
| | holdout | 1.00 | 0.97 | 0.97 | 1 | 10.4 | 13.7 | 16.2 | 23.4 | **yes** |
| | holdout v2 (new) | 0.92 | 0.95 | 0.69 | 1 | 10.1 | 13.1 | 15.9 | 23.4 | no: fields |
| Qwen3.6, v2 | spike, padded | 0.97 | 1.00 | 0.87 | 0 | 7.1 | 14.2 | 17.4 | 23.0 | yes |
| | spike | 0.95 | 0.97 | 0.95 | 0 | 4.0 | 7.0 | 9.2 | 23.0 | yes |
| | holdout | 1.00 | 0.86 | 1.00 | 3 | 6.6 | 9.1 | 12.3 | 23.4 | no: precision, traps |
| | holdout v2 (new) | 0.82 | 0.94 | 0.66 | 0 | 5.4 | 8.8 | 9.1 | 23.4 | no: fields |
| **Gemma 4, round 2** | spike, padded | 1.00 | 1.00 | 0.82 | 0 | 10.1 | 21.4 | 23.4 | 18.7 | **yes** |
| | spike | 1.00 | 1.00 | 0.87 | 0 | 6.7 | 12.0 | 14.0 | 18.7 | **yes** |
| | holdout | 0.97 | 0.94 | 0.94 | 2 | 12.7 | 14.7 | 14.8 | 18.7 | **yes** |
| | holdout v2 (new) | 0.97 | 0.90 | 0.66 | 1 | 11.0 | 18.2 | 19.1 | 18.7 | no: precision, fields |
| Gemma 4, v2 | spike, padded | 1.00 | 1.00 | 0.64 | 0 | 6.7 | 14.0 | 16.2 | 18.9 | no: fields |
| | spike | 0.97 | 0.95 | 0.87 | 1 | 3.6 | 6.8 | 8.9 | 18.9 | yes |
| | holdout | 1.00 | 0.97 | 0.91 | 1 | 5.5 | 6.5 | 7.9 | 18.7 | yes |
| | holdout v2 (new) | 0.85 | 0.97 | 0.67 | 0 | 5.0 | 7.3 | 9.3 | 18.7 | no: fields |

* **The baseline came back exactly:** every answer of v2 on the spike corpus is the same text as in round 1 (16 of 16,
  padded and not, both models), and the holdout scores are the same.
* On the holdout Gemma 4 scores slightly lower with the new prompt than with v2 (one missed action, one more trap).
  The new prompt is what it needs on long transcripts, not on short ones.
* On holdout v2 the new prompt finds more: recall 0.82 to 0.92 for Qwen3.6, 0.85 to 0.97 for Gemma 4.
* The three runs gave the same answers, except one padded meeting with Gemma 4 (every field right 0.79 or 0.82).

### 9.3 How it was done

* **Tuning used the spike corpus only.** Each lever was tried alone, 1 run padded and not padded (decoding is greedy).
  The harness and the prompt were committed before any run of this round on a holdout (`712de943`). Each final
  configuration then ran on the holdouts once, 3 runs, and nothing was changed afterwards.
* **What was known before:** the round 1 report names the kinds of Qwen3.6's holdout errors (failed conditions, a
  withdrawn promise, duplicates). The part `ledger` aims at the same kinds, but they are also in the spike report's
  own error list (its section 4, points 4 and 5). So the first holdout is not perfectly blind in this round.
* **Holdout v2** (`holdout2/`: 12 meetings, 39 actions, 44 traps) was written for that reason, by a separate agent
  that did not see the prompt, the guard, the scorer or the first holdout, and committed first (`a7e2d6d7`). It is
  **new and no person has reviewed its gold**. It is harder: more hours, days and addresses said in words.
* **Order of the work (times are CET):** holdout v2 was committed at 17:35, the first stored answer of this round is from
  17:36 and the prompt was committed at 19:36, so holdout v2 was in the branch while the prompt was tuned. The stored
  answers of the tuning runs are all on the spike corpus, and the first one on a holdout is from 19:51. A review found
  one word sequence shared between the new prompt parts and a holdout, "in the calendar". Whether the prompt's author
  read holdout v2 cannot be established from the commits or the run files.

The prompt parts (texts in `prompt.py`):

| Part | What it adds |
|---|---|
| `fields` | rules: who belongs in an event, the recipient when the user talks to them, what is not a condition, the last value said counts |
| `days` | the calendar one day per line; the model copies the date with its weekday, after the phrase that gives it |
| `ledger` | before the actions, the answer lists every candidate with what was said about it later and a verdict; only "keep" becomes an action |
| `shots` | two more synthetic example meetings (not used in the final prompt) |

### 9.4 The levers, one at a time (spike corpus)

Recall / precision / every field right / traps. 1 run, v2 3 runs. Latency is for the padded corpus.

| Configuration | Qwen3.6, padded | Qwen3.6, not padded | Median / max s | Gemma 4, padded | Gemma 4, not padded | Median / max s |
|---|---|---|---|---|---|---|
| v2 (round 1) | 0.97 / 1.00 / 0.87 / 0 | 0.95 / 0.97 / 0.95 / 0 | 7.1 / 17.4 | 1.00 / 1.00 / 0.64 / 0 | 0.97 / 0.95 / 0.87 / 1 | 6.7 / 16.2 |
| + schema | 0.97 / 1.00 / 0.87 / 0 | 0.95 / 1.00 / 0.95 / 0 | 6.6 / 17.5 | 1.00 / 1.00 / 0.64 / 0 | 0.97 / 0.95 / 0.87 / 1 | 6.6 / 15.5 |
| + `fields` | 0.97 / 1.00 / 0.89 / 0 | 1.00 / 1.00 / 0.97 / 0 | 6.5 / 16.2 | 1.00 / 0.97 / 0.82 / 0 | 0.97 / 0.97 / 0.87 / 0 | 6.4 / 17.7 |
| + `days` | 0.97 / 0.97 / 0.89 / 1 | 1.00 / 0.97 / 0.92 / 0 | 6.6 / 16.1 | 1.00 / 0.97 / 0.59 / 0 | 1.00 / 1.00 / 0.85 / 0 | 6.6 / 17.0 |
| + `ledger` | 1.00 / 0.97 / 0.92 / 1 | 1.00 / 1.00 / 0.92 / 0 | 9.4 / 23.4 | 1.00 / 0.95 / 0.77 / 2 | 1.00 / 1.00 / 0.85 / 0 | 10.8 / 20.3 |
| + `shots` | 1.00 / 0.91 / 0.87 / 2 | 0.97 / 1.00 / 0.89 / 0 | 6.4 / 17.8 | 1.00 / 1.00 / 0.82 / 0 | 1.00 / 0.97 / 0.82 / 0 | 7.8 / 17.6 |
| `fields+ledger`, schema | 1.00 / 1.00 / 0.95 / 0 | 1.00 / 1.00 / 0.85 / 0 | 9.7 / 24.1 | 1.00 / 0.93 / 0.85 / 2 | 1.00 / 1.00 / 0.90 / 0 | 10.7 / 22.4 |
| **`fields+days+ledger`, schema (final)** | 1.00 / 1.00 / 0.90 / 0 | 1.00 / 1.00 / 0.95 / 0 | 9.2 / 23.3 | 1.00 / 1.00 / 0.79 / 0 | 1.00 / 1.00 / 0.87 / 0 | 10.0 / 23.2 |
| `fields+days`, schema | 0.97 / 0.95 / 0.87 / 0 | not run | * | not run | not run | |
| `fields+shots`, schema | not run | not run | | 1.00 / 1.00 / 0.82 / 0 | 1.00 / 0.97 / 0.82 / 0 | 7.2 / 22.9 |
| `fields+days+shots`, schema | not run | not run | | 1.00 / 0.95 / 0.79 / 2 | 1.00 / 0.95 / 0.85 / 1 | 7.2 / 16.5 |
| all four parts, schema | not run | not run | | 1.00 / 0.95 / 0.82 / 2 | 1.00 / 0.97 / 0.85 / 1 | 9.5 / 22.1 |

\* Another run used the same server at the time, so its latency says nothing.

Gemma 4 at 0.93 precision with `fields+ledger` is 0.929, just below the minimum.

The other levers:

* **The model's own chat template.** `llama-server` uses it by default, so round 1 already had it. With `--no-jinja`,
  which uses the same function as the app, **Gemma 4 does not run at all** ("this custom template is not supported").
  **Qwen3.6 works:** it writes an empty `<think></think>` block by itself in 16 of 16 answers and does not reason. This
  corrects round 1's section 6, which expected it to. Padded, v2 scores 0.97 / 0.97 / 0.89 / 1 that way, and the final
  prompt 1.00 / 1.00 / 0.87 / 0 without the schema and 0.97 / 1.00 / 0.92 / 0 with it.
* **Reasoning.** Round 1 already had it off. Switched on (prompt `v2+fields`, not padded), Qwen3.6 gives the same score,
  1.00 / 1.00 / 0.97 / 0, with 13 times the output tokens. Gemma 4 is unusable that way: at temperature 0 it was still
  reasoning at the limit of 12,000 tokens in 13 of 16 meetings, after about 145 s each, and gave no answer.
* **JSON schema.** Almost no change on the spike corpus (one wrong proposal less for Qwen3.6), and no loss. It rules out
  a broken answer: with v2 and no schema, Gemma 4 gave one unparsable answer on holdout v2 (a second JSON object after
  the first). It also keeps types, speakers and days to the allowed values.
* **Temperature and seed.** Temperature was already 0. Another seed (7), run into its own folder, gave the same answer
  text for all 16 meetings, not padded.
* **Splitting the task.** `ledger` does it inside one answer: detect first, then fill in. A second call was not tried,
  because one answer already reached recall and precision 1.00 on the spike corpus.
* **Wording per model.** Not needed: the same prompt came out best, or level with the best, for both.
* **Context.** 24576 tokens instead of 32768 gives the same scores on the padded corpus; peak memory 22.9 GB (Qwen3.6)
  and 18.7 GB (Gemma 4). The longest padded meeting needs 15.5k tokens, prompt and answer together.

No third model was added: nothing in the levers pointed to one.

### 9.5 What is left

**The guard takes away correct values on holdout v2.** In the first run:

| | Qwen3.6 | Gemma 4 |
|---|---|---|
| Every field right, before / after the guard | 0.84 / 0.69 | 0.87 / 0.66 |
| Correct values the guard removed or changed | 8 | 10 |
| Wrong values it repaired | 0 | 2 |
| Correct actions it dropped | 1 | 1 |

The same few causes for both models:

* **A day of the month without the month is ignored, and a correct date is replaced by a wrong one.** "Thursday the
  twenty-eighth" and "w czwartek siedemnastego" resolve to the next Thursday, so the 28th becomes the 21st. This is the
  worst case, because the card then shows a wrong date that looks checked.
* **"A week from Friday" is read as the coming Friday.** In `h2en03-festival` `a2` the right date is 2027-02-26. Gemma 4
  gave it with that phrase, and the guard replaced it with 2027-02-19. Qwen3.6 gave the same date with "the twenty
  sixth" as the phrase, and the guard removed it.
* **Addresses said in words** ("at", "dot", "kropka") are not found in the transcript, so the address is removed (3).
  The app never asks the model for addresses (D1), so this does not apply there. Without that field, every field right
  would be 0.75 and 0.74: a recalculation, not a new score.
* **Hours** more than two lines from the quote, or said like "quarter past eight", are removed (2 and 4).
* **A number said as "a hundred and sixty"** is read as 60, and a title with the right number drops the whole action.

**The guard limits the score of holdout v2 itself.** A search built answers from the gold, with each gold line as the
quote and each phrase of up to 7 words from those lines as the date phrase. For 8 of the 39 actions no such answer
keeps every field right through the guard (`h2en01` `a1` and `a3`, `h2en02` `a1` and `a2`, `h2en03` `a2`, `h2pl01` `a1`,
`h2pl02` `a1`, `h2pl05` `a1`), so even a perfect model would score about 0.79 (31 of 39) in "every field right". On the
spike corpus and the first holdout there is no such action.

On the spike corpus and the first holdout the guard broke only 1 correct value and repaired 13, counting both models.
The rule of this task was to leave it alone, so none of this is fixed here.

**What the models still get wrong** on the two holdouts: a withdrawn promise whose replacement is also the user's job
(both models), a hedge quoted from the other speaker's question (both), a failed condition (Gemma 4), an invitation
proposed as a separate e-mail (both), and a recipient confused with the person being talked to (Qwen3.6, 4 times).

### 9.6 What the app needs

Neither the app nor its guard was changed. To get these numbers it would need:

1. **The chat format.** For Gemma 4 this is required: write its turn format in `LlamaRuntime`, or add a Jinja renderer.
   `llama_chat_apply_template` is the only template function in the b11600 C library, and it has no Jinja. Qwen3.6 works
   without a change; adding the empty `<think></think>` block to the prompt would match what was measured.
2. **Constrained output.** `LlamaRuntime` samples greedily with nothing else in the chain. The C library has
   `llama_sampler_init_grammar`, which takes GBNF; the conversion from a JSON schema is not in it, so the app has to
   write the grammar itself, per meeting (speaker labels, calendar days, targets). Optional for quality. With the
   grammar on, the empty `<think>` block has to be in the prompt, because the grammar forbids it in the answer.
3. **A prompt variant for local models** with the three parts, ported to the fields of `actions1` (`target`, `text`,
   `time_phrase`, `people_phrase`, `task`). It was measured on the spike's prompt, not on `ActionsPrompt` (PR #395), so
   it needs its own version and the gate of step 1.7.
4. **The parser.** `ActionsParser` reads only `actions`, so the extra `candidates` list is ignored. The weekday after
   the date ("2026-11-27 Friday") has to be cut off before the date is read.
5. **Output limit and context.** Up to about 1,500 output tokens were used; 6,000 were allowed. A 30-minute meeting
   needs about 16k tokens in one piece. The 8192-token windows of step 1.5 were not measured.
6. **Guard and dates (step 1.3).** Read a day of the month without a month, and never replace a date when the phrase
   holds a number the resolver did not use. Check the hour against `time_phrase` instead of two lines around the quote.
   Read "a hundred and ..." and "quarter past ...". A Swift resolver and guard are in PR #396 (`ActionDateResolver`,
   `ActionGuard`, open at the time of writing); they were not measured here.

### 9.7 Recommendation (data, the owner decides)

**Qwen3.6-35B-A3B with the round 2 prompt.** It meets the minimum on the padded corpus and the holdout with room to
spare, and it already runs with the app's current chat format. **Gemma 4 26B-A4B** is the alternative for a Mac with
less memory (18.7 GB against 23.4 GB at its peak), but it needs the chat format first and is at the limit on the holdout.

Fix the guard's date rule before setting the local threshold: on unseen meetings it now costs more correct fields than
it repairs. Then measure both holdouts again, without changing the prompt.

### 9.8 Limits of round 2

* The limits of section 7 still hold: small, synthetic, one Mac. One action is worth about 0.03, and Gemma 4's holdout
  precision (0.939) would fail with one more wrong proposal.
* The spike corpus is in-sample for the new prompt. Its 1.00 values are not a forecast.
* Both holdouts have now been used, and their errors were read for 9.5. A further prompt change needs new meetings.
* The holdouts are short. Unseen meetings at full length are still not measured.
* Latency comes from a Mac that other work was using at times. Compare models and prompts, not single seconds.

### 9.9 Reproduce

```sh
llama-server -m "<model>.gguf" --host 127.0.0.1 --port 8093 -c 32768 -ngl 99 -np 1 --cache-ram 0 & SERVER=$!
for CORPUS in "--pad 8" "" "--corpus holdout" "--corpus holdout2"; do
  /usr/bin/python3 -I scripts/actions-eval/run.py --provider llama --url http://127.0.0.1:8093 --runs 3 \
    --prompt v2+fields+days+ledger --schema --max-tokens 6000 --server-pid $SERVER --out <dir> ${=CORPUS}
done   # zsh; in bash write $CORPUS
```

## 10. Date rule fixed, both holdouts measured again (2026-12-18)

The owner chose Qwen3.6-35B-A3B with the round 2 prompt on 2026-12-15 and asked for two things first: fix the guard's
date rule, then measure both holdouts again **without changing the prompt** (issue #428).

### 10.1 Result

3 runs each, the configuration of 9.9. "Before" and "after" score **the same new answers** with the guard of
`2f782c64` and with the fixed one, so the only difference is the date rule.

| | Recall | Precision | Every field right | Traps per run | At the minimum |
|---|---|---|---|---|---|
| Minimum | 0.82 | 0.93 | 0.73 | at most 2 | |
| Holdout, before | 1.00 | 0.97 | 0.97 (31 of 32) | 1 | yes |
| **Holdout, after** | 1.00 | 0.97 | 0.97 (31 of 32) | 1 | **yes** |
| Holdout v2, before | 0.92 | 0.95 | 0.69 (25 of 36) | 1 | no: fields |
| **Holdout v2, after** | 0.92 | 0.95 | **0.75 (27 of 36)** | 1 | **yes** |

* **The "before" rows are the numbers of 9.2 again**, with a fresh download of the model (SHA-256 checked). The three
  runs of each holdout gave the same scores.
* **Holdout v2 passes with no action to spare:** 26 of 36 would be 0.72.
* Dates of events on holdout v2: 9 of 12 right before, 12 of 12 after. The guard no longer damages a correct date of a
  scored action on either holdout, and it still repairs the one wrong date of the first one (`pl15-restaurant` `a2`).
* **Still not read:** "do końca przyszłego tygodnia" ("by the end of next week"). The guard empties that date in
  `pl16-dental` `a4`, an action of a type that is not scored. The app's resolver does not read it either.
* Latency: median 10.5 s and 9.5 s, longest 16.6 s. Builds and tests ran on the Mac at the same time. Peak memory
  23.4 GB.

### 10.2 What was wrong

The model gave the right date each time, and the guard damaged it:

| Action | Date phrase of the model | Meeting | Model | Guard before | After |
|---|---|---|---|---|---|
| `h2en02-fieldlab` `a2` | "Thursday the twenty-eighth" | 2027-01-20 | 2027-01-28 | **2027-01-21** | 2027-01-28 |
| `h2pl01-szkola` `a1` | "czwartek siedemnastego" | 2026-12-09 | 2026-12-17 | **2026-12-10** | 2026-12-17 |
| `h2en03-festival` `a2` | "the twenty sixth" | 2027-02-15 | 2027-02-26 | removed | 2027-02-26 |

The resolver (`dates.py`) read only the weekday and ignored the number beside it, so the nearest Thursday looked like the
only reading and replaced the right date.

### 10.3 What changed

* **`scripts/actions-eval/dates.py` and `guard.py`:** a day of the month without its month is read as the next such day,
  together with a weekday beside it. A day that cannot be placed ("Friday the 28th" when the 28th is a Thursday, "the 5th
  of next month", "a week from this Friday") is removed and never replaced. "A week from Friday" is the Friday after the
  coming one.
* **The app's guard (`ActionDateResolver`)** already read a day of the month without its month (PR #396); the harness
  had not followed it. New there: "a week from Friday", which it left empty. It gives a date only beside a verb for
  something done once ("I'll send it a week from Friday"). "On leave two weeks from Monday", "book the lab two weeks
  from Monday" and "a week from Monday to test it" may also be a length, so they stay empty (spec rule 6). With an hour
  ("book the room a week from Friday at nine") it is a day.
* The review of the PR added the cases of "this Friday" and of a length. Both holdouts were scored again after it, from
  the same answers, and every number of 10.1 is the same.
* Nothing else in the guard changed. Addresses and hours said in words, and "a hundred and sixty" (9.5), are as they were.

### 10.4 The app's own guard

The harness measures its Python guard, not the app's. As a check, the 68 found actions whose gold has a date field (both
holdouts, first run) went through the Swift guard once, with the model's quote, date and date phrase. For 51 of them the
gold gives a date, for the other 17 it says that there is none:

* **No wrong date.** Of the 51 dates 48 are right and 3 are empty, where the model was right. The 17 without a date are
  all empty, as they should be.
* Two are empty on purpose, because the phrase has two readings and the app never takes the model's word for one (spec
  rule 6): "na przyszły czwartek" (`pl14-architecture` `a1`) and "za dwa tygodnie we wtorek" (`h2pl06-budowa` `a4`).
* One is a gap: in "dziesiąty grudnia, osiemnasta" (`h2pl05-wspolnota` `a2`) the hour is read as a second day of December.
* **With these dates in place of the harness's, holdout v2 would have 26 of 36 (0.72) with every field right, just below
  the minimum**, and the first holdout 30 of 32 (0.94). This is arithmetic, not a measurement: the app's rules for hours,
  numbers and names differ from the harness too, and its prompt asks for a time phrase that this one does not have.

The model stays chosen. The 0.73 minimum for "every field right" also holds for the app's own prompt and guard, and the
gate of step 1.7 decides it (decided on 2026-12-18).

### 10.5 Limits

* **The holdouts are no longer blind for the guard.** Its errors on them were read (9.5) before this fix. The rule was
  written for the general case and committed before the first new answer (`0e87cf09`), but the gain on holdout v2 is not a
  forecast for new meetings. The prompt was not changed.
* The limits of 9.8 still hold. **A 32 GB or 48 GB Mac has still not been tried**; every run was on a 128 GB Mac.
* The padded spike corpus was not run again.
