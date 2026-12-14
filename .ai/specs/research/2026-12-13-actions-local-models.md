# Local actions model measurement (actions spec, step 0.2)

> Date: 2026-12-13. Step 0.2 of `.ai/specs/2026-12-09-post-meeting-actions.md` (D7, D8, R4). Data for the owner, who
> sets the local threshold; nothing here is a decision. Synthetic meetings only. Harness: `scripts/actions-eval/`.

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
  not tested.
* Gemma 4's template is not supported by that function (`docs/decisions/notes/2026-11-20-span-selection-measurement.md`).

The scores above hold in the app only once it sends the same prompt as `llama-server`.

## 7. Limits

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
