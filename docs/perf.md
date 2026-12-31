# Performance measurements

Budgets from the MVP spec (`.ai/specs/2026-10-31-pounce-launcher-mvp.md`, Problem Statement and risk R6),
and what has been measured against them. Each row says where and how it was measured, so the next
measurement can be compared.

## Budgets (spec step 4.5, v1.0)

Machine for every row: Apple M4 Max, 16 cores, macOS 27.0.1, 2026-10-31. An M1 run is still to do.

| Budget | Target | Measured | Status |
|---|---|---|---|
| Panel open after the shortcut | < 50 ms | 12.1–16.5 ms (5 cold launches, first open) | Met |
| App query | < 5 ms | p95 0.54 ms with 300 apps, p95 2.28 ms with 1 000 apps (max 2.78 ms) | Met |
| File query, p95, 1 million entries (step 3.2) | < 30 ms | p95 7.1 ms (p50 3.8 ms, max 7.3 ms), synthetic names; table below | Met |
| Memory at rest with an index of ~500 k files | < 150 MB for the whole app | 39 MB in the session that ran the first scan, 36 MB after launching from the saved index (510 k entries), with `MallocLargeCache=0` (below); without it 217 MB and 84 MB | Met |
| First scan of `~` | < 30 s | 1.6–1.9 s for 510 k entries of a synthetic tree on the SSD | Met on the synthetic tree; a real home folder is a manual item |
| Start from the saved index until ready | < 2 s | 0.19 s from process start to "Loaded 510020 index entries" | Met |
| Index memory per entry (R6) | about 100 B | 67–70 B (synthetic), 83 B (fixture tree, 204 k entries) | Met |
| Path mode query, folder of 1 000 entries (file path search spec) | p95 < 20 ms | p95 8.3 ms read cold, 11.4 ms while typing a filter (release build, SSD; `PathModeBenchmarks`) | Met |
| App suggestions query, empty panel (app suggestions spec, 2026-11-02) | < 5 ms (source budget 150 ms) | p95 0.51 ms with 300 apps, p95 2.22 ms with 1 000 apps, every app with activity (max 2.57 ms; release build; `AppBenchmarks/suggestApps`) | Met |
| One-time Spotlight seed of app activity (app suggestions spec, 2026-11-02) | in the background, no budget | 57 ms for the 43 apps in `/Applications` of the measurement Mac, 24 of them with used dates (`AppBenchmarks/seedFromSpotlight`, reads real Spotlight metadata, writes only to a temporary directory) | Measured |
| Typing in the Notes editor, p99, 50 000 characters (notes workspace spec step 4.1, budget proposed in ADR 0008 addendum 0.1) | < 8 ms | not yet measured in a real window (the `EditorBenchmarks` text path, below, is a part of it) | To be measured |
| Main window visible after a Dock click (main window spec, 2026-11-04) | < 200 ms | not yet measured | To be measured |
| Settings pane switch in the main window (main window spec, 2026-11-04) | < 100 ms | not yet measured | To be measured |
| Models pane first paint with downloads running (main window spec, 2026-11-04) | < 150 ms | not yet measured | To be measured |

### How the app-level rows were measured

The panel, memory and start-up rows come from the running app. QA mode keeps the run away from the
tester's data (`docs/qa.md`), and its launch arguments exist only in DEBUG builds, so the measurement
build is a release build with QA compiled in. It is never shipped:

```bash
# The fixture tree of fake names (5 000 folders × 100 files, 510 020 entries), generated once by the
# file benchmarks; any FileBenchmarks test creates it before it runs.
LINTEL_BENCHMARKS=1 LINTEL_BENCH_TREE=/tmp/lintel-p4-bench/tree LINTEL_BENCH_FOLDERS=5000 \
  swift test -c release -Xswiftc -enable-testing --filter FileBenchmarks/scanFixtureTree
swift build -c release -Xswiftc -DDEBUG --scratch-path /tmp/lintel-perf-build
BIN=/tmp/lintel-perf-build/out/Products/Release/Lintel
FIX=/tmp/lintel-p4-bench/tree
APP_FIXTURES=$(mktemp -d)   # an empty apps root; the app rows below use their own benchmark
COMMON=(--qa --qa-data-root /tmp/lintel-perf/data --qa-setting "plugins.files.qaHome=$FIX"
  --qa-setting "plugins.files.roots=$FIX" --qa-setting plugins.files.setupCompleted=true
  --qa-full-disk-access granted --qa-setting "plugins.apps.roots=$APP_FIXTURES"
  --qa-setting plugins.apps.spotlight=false --qa-spotlight off --qa-accessibility denied
  --qa-setting app.onboarding.shortcutCompleted=true)
/usr/bin/log stream --predicate 'subsystem == "com.lintelapp"' --info --style compact &
```

- **Panel open:** `$BIN "${COMMON[@]}" --qa-panel search --qa-query rep --qa-quit-after 3`, five times.
  The log line "Panel ordered front in … ms" is the `show panel` signpost interval in
  `PanelController.presentPanel` (positioning and `orderFront`). QA mode opens the panel right after
  launch, so each number is a cold first open; with the global shortcut, the hotkey callback only adds
  `PanelModel.show` before it.
- **First scan and memory after it:** an empty data root, `$BIN "${COMMON[@]}"`; the scan time is the log
  line "Scanned N entries" against "Started with 3 plugins". Memory is `footprint -p <pid>` 60 s after the
  scan.
- **Start from the saved index and memory at rest:** the same command again with the same data root.
  Ready is the log line "Loaded N index entries", measured from the moment the process was started.
  Memory is `footprint -p <pid>` 60 s later.
- **App query:** `Tests/AppsPluginTests/Benchmarks.swift`, 20 queries × 10 rounds through
  `AppSearchSource.search` with `limit: 50`:

  ```bash
  LINTEL_BENCHMARKS=1 swift test -c release -Xswiftc -enable-testing --filter AppBenchmarks
  ```

### Memory right after the first scan

Without help, the session that runs the first scan of 510 k entries stays at 199–222 MB, above the
budget, until Lintel restarts. `heap` shows only 54 MB of live allocations (48 MB of them the index
arrays). `vmmap -summary` shows the rest as freed memory the allocator keeps: "Malloc Large (empty)"
about 104 MB and "Malloc Small (empty)" about 41 MB, dirty. Most of it is libmalloc's cache of freed large
allocations. The scan frees many of them: folder listings, the array copies made while a batch is applied
and while the arrays grow, and the snapshot encoder's buffers. `malloc_zone_pressure_relief` returns 0 and
releases nothing on macOS 27.

**Mitigation (v1.0):** `Resources/Info.plist` sets `LSEnvironment` → `MallocLargeCache=0`. This turns that
cache off, so freed large blocks go back to the system right away. Launch Services applies
`LSEnvironment` to every launch it makes (Finder, Dock, Spotlight, `open`, the login item); a binary
started directly from a shell (`swift run`, `.build/…/Lintel`) does not get it. The apps Lintel opens do
not inherit it: they are launched through Launch Services with their own environment. Measured with the
procedure above, `MallocLargeCache=0` set the way Launch Services sets it:

| Session (510 020 entries) | Default allocator | `MallocLargeCache=0` |
|---|---|---|
| First scan, footprint 60 s after it | 217 MB | 39 MB |
| Launched from the saved index, 60 s later | 84 MB | 36 MB |
| `FileBenchmarks.scanFixtureTree`: scan / footprint change | 2.18–2.19 s / 121–133 MB | 2.09–2.12 s / 21–22 MB |
| `FileBenchmarks.searchOneMillionNames`: p95 | 6.1–7.3 ms | 6.7–7.2 ms |

Scan and search times do not change. A Launch Services launch was checked with a throwaway bundle: the
process sees `MallocLargeCache=0`. To measure without the setting, run the binary directly as above. To
measure with it, prefix the command with `MallocLargeCache=0`.

## File index (Phase 3)

### How it was measured

`Tests/FilesPluginTests/Benchmarks.swift`, off by default:

```bash
LINTEL_BENCHMARKS=1 swift test -c release -Xswiftc -enable-testing --filter FileBenchmarks
```

- **Search:** `syntheticStore(count: 1_000_000)` (the generator from the tests: ten words, six
  extensions, nested folders, one folder per 20 entries), then 20 queries × 5 rounds through
  `FileSearch.search` with `limit: 50`, the same call the search source makes. Queries cover exact
  words, acronyms (`pln`, `bgt`), multi-word queries, a single letter and a query with no match.
- **Scan:** a fixture tree of fake names generated under `/tmp/lintel-p3-bench/tree` (2,000 folders ×
  100 empty files in 20 areas, 204,020 entries), indexed by `IndexController` with the default
  exclusions, from an empty storage folder to the first complete snapshot.
- **Memory:** `NameStore.approximateBytes` (the capacity of every array in the store) and the change in
  the process's physical footprint (`task_vm_info.phys_footprint`, what Activity Monitor calls Memory)
  across building the index. The footprint change also counts allocator slack and the arrays' growth
  copies, so it is an upper bound for the index itself.

Machine: Apple M4 Max, 16 cores, macOS 27.0.1, release build, 2026-10-31. Re-measured after the byte
prefilter learned camel-case and digit word starts (the review fix); the earlier run gave p95 6.6 ms.

### Results

| Measurement | 1 M synthetic names | 204 k fixture entries |
|---|---|---|
| Index size (`approximateBytes`) | 67.5 MB | 16.2 MB |
| Bytes per entry | 70 | 83 |
| Process footprint change | 93.8 MB | 26.3 MB |
| Query p50 / p95 / max | 3.8 / 7.1 / 7.3 ms | – |
| First full scan, including the first snapshot save | – | 231 ms |
| Snapshot on disk (LZFSE) | – | 0.7 MB |
| Snapshot load | – | 20 ms |

The fixture's names repeat a lot, so its snapshot compresses far better than a real one would.

### What this means for a real home folder

At 70–85 B per entry the index of a typical home folder (300–800 k entries after the default
exclusions, R6) takes 25–70 MB, and 1.5 M entries about 125 MB, against the spec's estimate of 100 B
per entry. The app's other memory (AppKit, SwiftUI, GRDB, icons) comes on top; the < 150 MB budget is
for the whole process at rest.

The numbers above are the index at rest. While the index changes, memory briefly goes higher:

- Applying a batch (scan listings or FSEvents changes) copies the arrays once, because searches still
  hold the last published copy. Until the next publish (at most 400 ms during a scan), the index takes
  about twice its size. After the publish the two copies share storage again.
- Saving the snapshot (after the first scan, then at most every 10 minutes and on quit) adds the
  encoder's buffers: roughly 30 B per entry uncompressed, plus the compressed file. A compacted copy of
  the index is also made when nodes were removed.

So measure memory at rest (step 2 below), not while Settings → Files still shows indexing.

### Manual measurement on a real home folder

Agents never scan a real home folder (`docs/qa.md`). The owner measures it once on their Mac:

1. Build and run a release app (`scripts/make-app.sh`), allow Full Disk Access if wanted, finish the
   File Search step and wait until Settings → Files shows "N items indexed".
2. Wait a minute, then read Memory for Lintel in Activity Monitor (or
   `footprint -p $(pgrep -x Lintel)`).
3. Record here only the entry count, the memory and the machine. Never record paths or names.

Also still to do by the owner for v1.0, because an agent cannot do them:

- The time of the first scan of the real home folder (Settings → Files shows "Indexing…" until it
  ends; < 30 s).
- The whole budget table on an M1 Mac, the slowest supported machine.
- Opening the panel with the real global shortcut while another app is active (the QA run above opens
  it at launch and never registers a hotkey). Run
  `/usr/bin/log stream --predicate 'subsystem == "com.lintelapp"' --info` and press the shortcut ten
  times; read "Panel ordered front in … ms".

## Dictation (spec: Dyktowanie głosowe, Phase 1)

Budgets of the spec. Rows marked "manual" are measured on a real Mac with the downloaded model in step 1.9
and filled in then; nothing here is estimated.

| Budget | Target | Measured | Status |
|---|---|---|---|
| Shortcut to recording started and HUD visible | < 150 ms (the model need not be in memory; audio goes to a buffer) | – | Manual (1.9) |
| Parakeet Ultra cold load | < 3 s, in the background, without losing audio | – | Manual (1.9) |
| Raw text ready after a 5-minute recording | < 2 s | – | Manual (1.9) |
| Memory at rest (model unloaded) | unchanged, < 150 MB for the whole app | – | Manual (1.9) |
| Memory while dictating | measured, about 0.8–1.2 GB expected | – | Manual (1.9) |
| Whisper large-v3-turbo cold load | measured in step 1.10 | – | Manual (1.10) |

### Formatting (Phase 2)

| Budget | Target | Measured | Status |
|---|---|---|---|
| Formatted text ready after stopping, tail ≤ 60 words (Qwen3.6-35B-A3B 4-bit, M-series Max/Ultra) | < 3 s (ADR 0004) | – | Manual (QA with Ollama) |
| Same with a 4B model on a base M-series | < 8 s | – | Manual (QA with Ollama) |
| Built-in model (Qwen3-4B Q4_K_M) loaded while recording, ready before the user stops | < 3 s load on M-series (ADR 0005) | – | Manual (QA, step 4.4) |
| Resident memory with the built-in 4B model loaded / after keep-warm unload | ≈ 3.3 GB / back to the baseline | – | Manual (Activity Monitor) |
| Time of one chunk request | printed by `LINTEL_LLM_URL=… swift test --filter CleanupFixtureTests/realServer` | – | Manual |

### Cleanup levels on the external provider (spec `2026-11-25-dictation-cleanup-levels`, Phase 4)

Measured on 2026-11-26 with `scripts/dictation-eval/run.sh --source provider` (one run of each row, never in CI):
Claude Code 2.1.332, `--model sonnet` (the CLI reported `claude-sonnet-5-5`), the isolation flags of ADR 0011, a
subscription login, Apple M4 Max (128 GB), macOS 27.0.1. Prompts: Standard v2, Full v1 (`CleanupPrompt.version(for:)`,
the head of PR #337). Input, from the stored raw transcripts, with each item's recording length for the replay
(`--audio`, no estimate): FLEURS PL and EN, 60 items each, and the owner's corpus, 40 items, sent with the owner's consent
for this measurement (spec A14, 2026-11-26; the text went to Anthropic, nothing of it is in this repository or a log).
Latency is from the key release to the last chunk back, with the CLI's process start in every request; the speech
engine's time for the last segment is not included. Every FLEURS item and 38 corpus items are one chunk, so their number
is one request that starts at the release; two corpus items (`long`) are two chunks, the first sent while the speaker
still talks. Percentiles are nearest-rank (`provider_summary.py`). 320 requests, 0 provider failures.

| Level | Set | p50 | p90 | max | Over 2 s | Over 4 s | Over 6 s | Guard fallbacks |
|---|---|---|---|---|---|---|---|---|
| Standard | FLEURS PL | 2.31 s | 3.25 s | 3.93 s | 56 of 60 | 0 | 0 | 1 (`tooLong`) |
| Standard | FLEURS EN | 2.19 s | 3.23 s | 3.35 s | 45 of 60 | 0 | 0 | 1 (`newNumber`) |
| Standard | corpus | 2.77 s | 3.85 s | 5.76 s | 31 of 40 | 4 | 0 | 0 |
| Standard | all 160 | 2.31 s | 3.30 s | 5.76 s | 132 | 4 | 0 | 2 |
| Full | FLEURS PL | 2.37 s | 3.19 s | 4.68 s | 60 of 60 | 1 | 0 | 0 |
| Full | FLEURS EN | 2.52 s | 3.12 s | 4.31 s | 51 of 60 | 2 | 0 | 1 (`newNumber`) |
| Full | corpus | 2.64 s | 4.27 s | 6.29 s | 31 of 40 | 5 | 1 | 1 (`tooShort`) |
| Full | all 160 | 2.57 s | 3.27 s | 6.29 s | 142 | 8 | 1 | 2 |

Quality. FLEURS WER (raw / built-in / provider): Standard PL 6.5 / 6.9 / 6.7 %, EN 6.3 / 6.1 / 6.1 %; Full PL
6.5 / 7.2 / 6.4 %, EN 6.3 / 6.7 / 6.2 %. On FLEURS, Full had 0 invented greetings or sign-offs, 0 lost numbers, 0 short
items with a line break, and lost content words in PL 4 items (7 stems) against Standard's 5 (10), EN 0 against 1.

The owner's corpus (`score_dictation.py`, `check_full.py`; built-in = Qwen3 4B, Phase 2):

| Metric | Raw | Built-in Standard | Built-in Full | Provider Standard | Provider Full |
|---|---|---|---|---|---|
| WER | 30.3 % | 22.8 % | 22.0 % | 22.8 % | 24.2 % |
| Terms hit | 68.5 % | 71.7 % | 71.7 % | 73.2 % | 69.3 % |
| Self-corrections OK | 0 % | 71.4 % | 57.1 % | 85.7 % | 85.7 % |
| Forbidden words left | 62.5 % | 16.7 % | 16.7 % | 4.2 % | 4.2 % |
| WER `chat` / `code` / `keep-not-correction` | 19.6 / 72.7 / 18.8 % | 16.3 / 72.7 / 18.8 % | 16.3 / 72.7 / 18.8 % | 17.8 / 42.0 / 18.8 % | 19.3 / 72.7 / 18.8 % |
| WER `list` / `mail` / `long` | 38.9 / 17.1 / 27.3 % | 28.7 / 14.2 / 17.4 % | 26.9 / 13.5 / 15.9 % | 19.4 / 13.8 / 25.3 % | 19.4 / 15.5 / 25.3 % |
| Invented greeting or sign-off (items) | | 0 | 0 | 0 | 0 |
| Lost number, not self-correction (items) | | 0 | 0 | 0 | 0 |
| Lost content word, not self-correction (items, stems) | | 12, 23 | 13, 26 | 8, 15 | 6, 11 |
| Item under 25 words with a line break | | 0 | 1 | 0 | 1 (`pl-mail-01`) |
| Mail greeting alone on the first line | | 0 of 4 | 4 of 4 | 0 of 4 | 4 of 4 |
| `mail` + `long` with ≥ 2 paragraphs (proxy) | | 0 of 8 | 8 of 8 | 0 of 8 | 7 of 8 |

Reading:

- **Standard on the provider meets D2's quality targets** (FLEURS WER ≤ raw + 0.3 pt; self-corrections 85.7 % ≥ 60 %;
  forbidden words left 4.2 % ≤ 15 %) and is better than the built-in model on self-corrections, forbidden words, terms and
  lost content words. It **fails the spec's 2 s limit** (132 of 160 dictations over it; a CLI request costs about 2 s
  before the model writes anything, so no prompt change brings it under 2 s on this path). With the owner's provider
  limit of **6 s** it passes on every set: p90 3.25, 3.23 and 3.85 s, 3.30 s over all 160, max 5.76 s, so no dictation
  would have been pasted raw at 6 s (4 of the 160 were over 4 s, all on the corpus).
- **Full on the provider passes its 6 s latency gate** (p90 3.27 s over all 160, corpus 4.27 s; one two-chunk corpus
  dictation took 6.29 s, because its last chunk is sent at the release) and fixes the built-in Full's main miss:
  self-corrections 85.7 % (built-in Full 57.1 %), with fewer lost content words than any other source. Against its
  targets measured with the provider's own Standard as the baseline it **misses three**: terms hit 69.3 % against
  73.2 % (≥ Standard), `chat` WER +1.5 pt and `code` WER +30.7 pt (≤ Standard + 1 pt; `code` is two items, and Full
  equals raw and the built-in models there, while the provider's Standard wrote them better), and one short item with a
  line break (`pl-mail-01`, the same item as the built-in Full). The other Full targets hold.
- **Owner decision (2026-11-27, confirming the Phase 4 proposal): the provider serves both levels,
  `ProviderLevels.offered = [.standard, .full]`, with a provider latency limit of 6 s at Standard (instead of the spec's
  2 s, A10; the proposal was 4 s) and 6 s at Full (A11).** Phase 5 writes the constant. Full's three misses above are
  recorded for that confirmation; the Full prompt is v1 (if a later round changes it, Full is measured again).
- Limits: one run, one model (sonnet), one network, the account's load at the time unknown; two multi-chunk dictations
  only, so the queue in the gate behind an earlier chunk is mostly covered by the offline tests; `code` and `chat` are
  two and four items.

### Context (ADR 0010, epic DICT)

Budgets of ADR 0010. Nothing is measured yet: the code does not exist. DICT-2.7 measures the first two rows,
DICT-3.3 the file lookup.

| Budget | Target | Measured | Status |
|---|---|---|---|
| Context snapshot at the shortcut press | ≤ 250 ms in total; after that the dictation runs without context, and recording and the HUD never wait for it | – | Not yet measured (DICT-2.7) |
| Rules after transcription (dictionary and insertion rules), 500 words | ≤ 20 ms | – | Not yet measured (DICT-2.7) |
| `FileNameLookup`, warm cache | ≤ 50 ms | – | Not yet measured (DICT-3.3) |
| `FileNameLookup`, first listing of a folder | ≤ 300 ms | – | Not yet measured (DICT-3.3) |
| `FileNameLookup`, results | ≤ 20 | – | Not yet measured (DICT-3.3) |

Run the local integration tests with the model installed (they are off by default):

```sh
LINTEL_DICTATION_MODEL_FOLDER=~/Library/Application\ Support/Lintel/Models/speech/parakeet-ultra \
  swift test --filter RealModelTests
```

## Dictation pill while recording (spec `2026-12-23-hum-pills`, "Cost while recording")

A pill can stay on screen for a long time, so a change of its look is measured before and after on the same Mac, with
the same screen and refresh rate. The numbers are points of one core (CPU seconds ÷ run length × 100; at 60 s one point
is 0.6 s), the median of three runs, for the Lintel process **and** WindowServer, which draws the Core Animation layers.

| Budget | Target | Measured | Status |
|---|---|---|---|
| Lintel process with the moving pill, after against before (LIN-145) | at most +0.5 point | before (the pill with the ring): not yet measured | To be measured |
| WindowServer with the moving pill, after against before (LIN-145) | at most +1.0 point | before (the pill with the ring): not yet measured | To be measured |

The pill is the DEBUG fixture `--qa-hud dictation:recording-moving` (`docs/qa.md`): full motion, the running time and
about 12 scripted levels a second through the panel's own `show`, without a microphone or sound. The build is a release
build with QA compiled in; it is never shipped. Keep the screen unlocked and awake and nothing else moving on it (no
other builds, no video, no animated terminal). The runs without the pill give the noise of WindowServer: if they differ
among themselves by more than 1.0 point, use 5-minute runs (`SECONDS_PER_RUN=300`) and a quieter Mac.

```bash
swift build -c release -Xswiftc -DDEBUG --scratch-path /tmp/lintel-pill-build
```

Then, as a `bash` script:

```bash
BIN=/tmp/lintel-pill-build/out/Products/Release/Lintel
SECONDS_PER_RUN=${SECONDS_PER_RUN:-60}
COMMON=(--qa --qa-data-root /tmp/lintel-pill/data --qa-accessibility denied
  --qa-setting plugins.meetings.enabled=false --qa-setting plugins.notes.enabled=false)
WINDOWSERVER=$(pgrep -x WindowServer)
# The CPU time of a process in seconds (`ps` prints minutes:seconds).
cpu() { /bin/ps -o time= -p "$1" | awk -F: '{ s = 0; for (i = 1; i <= NF; i++) s = s * 60 + $i; print s }'; }
caffeinate -d -w $$ &
for run in 1 2 3; do
  for pill in without with; do
    HUD=()
    if [ "$pill" = with ]; then HUD=(--qa-hud dictation:recording-moving); fi
    "$BIN" "${COMMON[@]}" ${HUD[@]+"${HUD[@]}"} >/dev/null 2>&1 &
    APP=$!
    sleep 15 # start-up is not part of the run
    P0=$(cpu "$APP"); W0=$(cpu "$WINDOWSERVER"); sleep "$SECONDS_PER_RUN"
    P1=$(cpu "$APP"); W1=$(cpu "$WINDOWSERVER")
    kill "$APP"; wait "$APP" 2>/dev/null
    awk -v run="$run" -v pill="$pill" -v p="$P0 $P1" -v w="$W0 $W1" -v s="$SECONDS_PER_RUN" 'BEGIN {
      split(p, a, " "); split(w, b, " ")
      printf "run %d, %s pill: Lintel %.2f, WindowServer %.2f points\n",
        run, pill, (a[2] - a[1]) / s * 100, (b[2] - b[1]) / s * 100 }'
  done
done
```

The limits compare the runs **with** the pill of two builds (the new look against the old one, both measured the same
day); the runs without it only say how noisy the Mac is.

## Path mode (file path search)

A query that starts with `/` or `~` reads one folder from disk instead of the index
(`PathSearchSource`, `DirectoryLister`). `PathModeBenchmarks.thousandEntryFolder` lists a generated
folder of 1 000 entries 50 times with a new lister (nothing cached) and then types five filters ten
times each against a cached listing; run it with
`LINTEL_BENCHMARKS=1 swift test -c release --filter PathModeBenchmarks`.

- Typing is slower than the cold read because every keystroke runs `FuzzyMatcher` on each name; the
  folder itself is read only when its modification time changes.
- One folder is read up to 20 000 entries (`DirectoryLister.entryLimit`). A larger folder is cut, and the
  filter narrows within those entries; the shell shows 20 results per section.
- A slow volume (network share, sleeping disk) can exceed the 150 ms source budget; the host then drops
  the source's answer for that keystroke and the rest of the panel works.
- Folders are read on one serial queue (`DirectoryLister`), never on a Swift concurrency thread. A read
  that hangs (an unreachable network volume) makes later path queries time out until it returns;
  requests cancelled while waiting are skipped. Volumes mounted outside `/Volumes` are not treated as
  protected.

## Meeting diarization (spec: Notatki ze spotkań, step 1.6)

Measured 2026-12-19 on an Apple M4 Max (12 performance and 4 efficiency cores, 128 GiB: `hw.memsize`
137 438 953 472), macOS 27.0.1 (26A434), Xcode 27.3 / Swift 6.4.4, debug build (`swift test --skip-build`,
the only supported test mode, see #171). No recording or application data was read: the audio is synthetic.

| Budget | Target | Measured | Status |
|---|---|---|---|
| Peak memory of offline diarization, one track | not set | 1 651.6 MiB at 3 h, 314.4 s; table below | Met for 3 h on this Mac; requirement 1.5× the measured peak for the length (temporary) |
| Wall time of offline diarization, one track | vendor says about 122x real time | 314.4 s for 3 h (34x real time), 195.2 s for 2 h | Measured; limit is 4× the measured time for the track's length (min 213 s), retry included, time asleep not counted (temporary) |

### Measurement table

Each duration is a prefix of the same 3 h synthetic file. `elapsed` is the benchmark's wall time around
`FluidDiarizer.diarize`; `real` is `/usr/bin/time -l` for the whole `swift test --skip-build` command; peak
RSS is `/usr/bin/time -l`'s `maximum resident set size` for that command; resident before/during/after is the
benchmark's own `mach_task_basic_info` reading (MB = MiB, `>> 20`). The four voices were the only speakers in
the file.

| Audio | Samples | `elapsed` | `real` | Peak RSS | Resident before/during/after | Speakers | Spans |
|---|---|---|---|---|---|---|---|
| 30 min | 28 800 000 | 53.1 s | 57.39 s | 629.2 MiB (659 800 064 B) | 69/426/375 MB | 4 | 315 |
| 60 min | 57 600 000 | 90.1 s | 95.45 s | 897.8 MiB (941 424 640 B) | 69/643/574 MB | 4 | 617 |
| 90 min | 86 400 000 | 138.3 s | 142.18 s | 1 029.7 MiB (1 079 721 984 B) | 69/877/788 MB | 4 | 935 |
| 120 min | 115 200 000 | 195.2 s | 200.05 s | 1 316.8 MiB (1 380 745 216 B) | 68/1103/994 MB | 4 | 1247 |
| 180 min | 172 800 000 | 314.4 s | 319.88 s | 1 651.6 MiB (1 731 821 568 B) | 68/1564/1417 MB | 4 | 1874 |

The peak grows roughly linearly here (about 6.8 MiB a minute from 30 to 180 min, after a fixed model and
allocator baseline of about 400 MiB); the 120 min reading is the noisiest point (the allocator's high-water
mark moves between runs). The buffer alone is `samples × 2` bytes (345.6 MB at 3 h), the rest is FluidAudio
and Core ML.

### Synthetic audio and how it was made

Generated outside the repository with macOS `say -v` (file output only, never the speakers), `afconvert` and a
Python `wave` script; nothing was installed and no file was committed:

1. Four system voices: `Daniel (English (UK))`, `Samantha (English (US))`, `Fred`, `Flo (English (US))`.
   Each spoke 16 ordinary English meeting sentences to an AIFF file (`say -v "<voice>" -o clip.aiff "…"`),
   converted with `afconvert -f WAVE -d LEI16@16000 -c 1 clip.aiff clip.wav` (16 kHz mono 16-bit PCM).
2. A Python script (`wave`, `random.Random(119)`) laid the clips out as 1 086 turns: one speaker per turn,
   1 to 3 sentences from that speaker, 0.15–0.45 s of silence between sentences and 0.4–1.4 s between turns,
   trimmed to exactly 172 800 000 samples (10 800 s, 345.6 MB). All four voices occur throughout.
3. The 30, 60, 90 and 120 minute files are byte-for-byte prefixes of the same PCM (headers written with
   `wave`), so every row measures the same recording path, not different content.

The diarization model folder was filled from the 21 files of `ModelCatalog.diarizationCommunity1`
(`FluidInference/speaker-diarization-coreml` at commit `7eab74f3463c736418d0eb10296261ae581146c9`, CC-BY-4.0),
each checked against its pinned size and SHA-256. The benchmark streams the WAV from disk in 2 s chunks
(`WAVStreamSource` in `DiarizationBenchmarks.swift`), as the app streams the decrypting `SpoolReader`, so the
only copy of the whole track in memory is the `[Int16]` buffer `FluidDiarizer` builds. Run:

`LINTEL_DIARIZATION_MODEL_FOLDER=<models>/diarization-community-1 LINTEL_DIARIZATION_BENCH_AUDIO=<a prefix>.wav /usr/bin/time -l swift test --skip-build --filter DiarizationBenchmarks`

### Limits derived from the measurement (`DiarizationBudget`; temporary values)

**All values below are temporary.** The 3-hour maximum, the measurement table, the 1.5× memory and 4× time
multipliers and the 213 s minimum live in one place, `DiarizationBudget` (`Diarizer.swift`), and were measured
only on one Apple M4 Max with synthetic English speech (one run per length); other Macs and real meetings are
**NOT** measured. They are a starting budget to be re-measured, not a property of every Mac.

- **Length:** 3 hours (`maximumDuration = .seconds(3 * 60 * 60)`, `defaultMaximumSamples = 3 h × 16 000 =
  172 800 000` samples; temporary). The 180 min run finished with 4 speakers found and 1 651.6 MiB peak, so
  this Mac justifies supporting the longest meeting Lintel handles. A longer track is refused while it is
  read (`overBudget`), before holding more than that in memory.
- **Free memory:** the requirement depends on the track's length. `DiarizationBudget.measurements` holds the
  five rows of the table above (peak bytes and elapsed seconds); for a track of duration `t` between 30 and
  180 min the peak is linearly interpolated between the two nearest rows, held at the 3-hour row above, and
  the requirement is `1.5 × peak` (`memoryMultiplier`). At 3 h it is
  `1.5 × 1 731 821 568 B = 2 597 732 352 B` (2 477.4 MiB, `defaultMinimumAvailableMemoryBytes`); at 30 min,
  `1.5 × 659 800 064 B = 989 700 096 B` (943.9 MiB). Below 30 min (the shortest measured row) there is no
  requirement (0): before LIN-119 there was no free-memory check, so a short meeting must not be refused
  where it would have run before. Before the models are loaded, `MeetingFinalizer` estimates each track's length from its
  spool file size (`SpoolFormat.samples(fileSize:)`; no decryption yet), takes the longest track that has
  transcript segments, and compares the requirement with `DiarizationMemory.availableBytes()`:
  `free_count + inactive_count` pages from `host_statistics64` (`speculative_count` is already included in
  `free_count`, `mach/vm_statistics.h`; a failed read answers 0). Less free memory skips diarization
  (`insufficientMemory`).
- **Time:** the limit is `4 ×` the measured `elapsed` time for the track's own length (`timeMultiplier`),
  linearly interpolated between the measured rows and held at the 3-hour row above; below 30 min and at the
  30-minute row it is the minimum `minimumProcessingTimeLimit = ceil(4 × 53.1 s) = 213 s`, which covers
  loading the models (the 30-minute `elapsed` includes it). At 3 h: `ceil(4 × 314.4 s) = 1258 s`; at 60 min
  361 s; at 120 min 781 s. One limit covers the whole track, every attempt of the `failed` retry included.
  It runs on the suspending clock (`Clock.suspending`): time while the Mac sleeps does not count, so a limit
  does not expire after the lid is closed, and 4× bounds a slow run, not a slower Mac. The limit does not end
  a real hang: when it passes, `withTimeLimit` cancels the diarizer (`timedOut`) and waits for it to finish,
  because its work still holds memory, and writes the fallback only then. FluidAudio checks cancellation
  between chunks while reading and around the engine call, so a run that reacts to cancellation stops within
  the limit; its clustering stage (AHC and VBx) does not check cancellation and took about 32.5 s at 3 h, so
  the fallback can arrive that long after the limit. A diarizer that never checks cancellation blocks the
  next recording until it returns, as before LIN-119. When recognition reacts to cancellation, the wait is
  up to about 42 min of awake time (two 3 h tracks at their limits, 2 × 1258 s), plus up to about 32.5 s of
  clustering per track.

Every one of these fallbacks (length, memory, time, as well as a failed run or a missing model) writes the
channel labels (`SpeakerAssigner.channels`, `speaker_mode = channels`: "Ja" / "Inni", or one neutral
"Mówca 1" when only the microphone spoke) instead of failing the meeting, and the meeting window shows its
"Speaker recognition is unavailable – speakers are split into you and others" banner. The transcript is kept
and the meeting still becomes `ready`. Each fallback logs a closed reason code (`Diarization fallback:
<code>`, `DiarizationOutcome.Reason.LogCode`), never meeting content. Unit tests inject a small budget,
memory probe and test clock (`FinalizerTests`: `tooLittleFreeMemorySkipsDiarizationAndFallsBackToChannels`,
`aShortTrackIsNotRefusedForLackingTheThreeHourMemoryRequirement`,
`aShortTrackRunsEvenWhenTheMachineReportsNoFreeMemory`, `aThreeHourTrackIsRefusedWithThatSameMemory`,
`aTrackOverTheTimeLimitIsCancelledAndFallsBackToChannels`, `theTimeLimitCoversEveryAttemptOfATrack`) and pin
the constants, the measurement table, the memory-probe page sum and the time formula (`DiarizerTests`:
`theMemoryRequirementFollowsTheMeasuredTableByTrackLength`,
`theTimeLimitIsFourTimesTheMeasuredTimeForTheTrackLength`).

### What was NOT measured

- Real meetings (the audio is synthetic English TTS, not Polish meeting speech); the number of speakers
  found is exact on the synthetic file (4 of 4) and says nothing about quality on real audio.
- Other Macs (no M1–M3, no 8/16 GB machine, no release build: `swift test -c release` is unsupported, #171);
  a much slower Mac may hit the time limit and fall back to channel labels rather than hold longer.
- One run per duration, with other agents working on the same Mac; no variance or median.
- Two tracks in the same run end to end: the benchmark measures one track, while the app diarizes the
  microphone and system tracks one after the other with the same manager and releases it after the last.
  The per-track bound is the measured one; the pair together holds one track buffer at a time.
- The real `SpoolReader` decryption path (the benchmark reads a WAV; the spool streams 2 s frames into the
  same `DiarizationAudioBuffer.read`, which is exercised by tests on short tracks) and a real out-of-memory
  kill (the guards are tested by injection; no process was pushed to jetsam).
- The full app during a meeting (resident speech model, notes model, UI): this table is the diarization
  phase alone. The "Memory during a meeting" row below still needs a real 1 h recording.

## Meetings (spec: Notatki ze spotkań, budgets of Phase 1; measured in step 1.12)

Nothing in this table has been measured yet: it needs the speech and diarization models, a Mac with the system-audio
permission granted and real meetings, none of which `swift test` or a `--qa…` run can provide. The targets are the spec's.

The step-by-step procedure for the owner (what to record, the commands, the result tables, which row each number goes to, and the tools that do not exist) is `docs/meetings-measurement.md` (story MEET-0.4).

| Budget | Target | Measured | How to measure |
|---|---|---|---|
| Shortcut to the visible HUD and both tracks started | < 300 ms | not yet measured | Build with `scripts/make-app.sh`, grant microphone and system audio, run `log stream --predicate 'subsystem == "com.lintelapp"'` and note the time between the `meetings.record` command and the first buffer of each track (signposts of `MeetingController`); 10 runs, report p50 and max. |
| Transcription while recording (both tracks, resident speech model) | keeps up with real time, < 15% of one core on average | not yet measured | Record 30 minutes of two-sided speech; in Activity Monitor sample the Lintel CPU every 5 s (or `sample Lintel 60`), and compare the transcribed length with the elapsed time at Stop. |
| Transcription tail after Stop | < 3 s | not yet measured | Stop in the middle of a sentence; measure from the command to the HUD leaving `finishing` (`MeetingFinalizer` logs the phase changes without text). |
| Diarization after Stop (one track, about 122x real time per the vendor) | about 30 to 60 s for 1 h; 3 h about 3 min | above the target: 90.1 s for 1 h and 314.4 s for 3 h, one track (2026-12-19, debug build, synthetic audio; table in "Meeting diarization" above). Two tracks are diarized one after the other, about 2× (not measured as a pair). This is above the expectation of `docs/meetings-measurement.md`; recorded here only, no issue opened | `LINTEL_DIARIZATION_MODEL_FOLDER=… LINTEL_DIARIZATION_BENCH_AUDIO=… swift test --filter DiarizationBenchmarks -c release` (see "Meeting diarization" above and `docs/meetings-measurement.md` section 3), 1 h and 3 h audio, on the target and on a weaker Mac. |
| Memory during a meeting (speech model and buffers) | < 1.5 GB | not yet measured | Record 1 h; `footprint Lintel` (or Activity Monitor, Memory column) every 5 min; report the peak. Diarization has its own limit (section above). |
| Memory at rest after models are released | unchanged: < 150 MB | not yet measured | After the meeting is `ready` and the keep-warm time has passed, `footprint Lintel`. |
| Disk for a 3 h meeting | at most about 700 MB of spool, deleted once processed | not yet measured | Record 3 h; `du -sh ~/Library/Application\ Support/Lintel/Plugins/meetings/Spool` during and after (use `--qa-meeting-spool-dir` in a QA run with the WAV options for a repeatable check). |
| Library list: query and preview | no budget in the spec; the panel budget applies (a keystroke answers in a frame) | not yet measured | `--qa` run with a library of 1 000 meetings of 1 000 segments each; time `libraryEntries` for an empty and a two-word query (XCTest `measure` or `ContinuousClock` around the call). |

## Meeting notes (spec: Notatki ze spotkań, step 2.5)

**Not yet measured.** Nothing here has been run: it needs a downloaded GGUF model (`LLMModelCatalog`), real meeting
transcripts and, for the weaker-Mac rows, a second machine. The tests in `swift test` use a scripted model and prove
the logic, not the speed. The targets are the spec's; the numbers behind them are ADR 0005's (M4 Max: prefill about
1 000 tok/s, decode about 95 to 115 tok/s).

Configuration the measurements are made with (the values of the code; change a value only together with this table):

| Setting | Value | Where |
|---|---|---|
| Context length | 8192 (`LlamaRuntime(contextLength: 8192)`, a lease key of its own next to dictation's 4096) | `NotesModel.contextLength` |
| `plugins.meetings.notesChunkTokens` | 3 000 input tokens per MAP chunk (a few utterances of overlap) | `MeetingsSettings.defaultNotesChunkTokens` |
| `plugins.meetings.notesReduceInputTokens` | 4 500 input tokens per REDUCE request, one more level above that | `MeetingsSettings.defaultNotesReduceInputTokens` |
| Answer limits | 700 tokens (MAP), 1 500 tokens (REDUCE), a cut-off answer is retried once with double the limit | `NotesPipeline.Configuration` |
| Time limits | 300 s per MAP request, 600 s per REDUCE request (generation only); one retry; a busy model is waited for up to 30 min | `NotesPipeline.Configuration` |
| Sampling | greedy, the model's chat template, cancelled between two tokens | `LlamaRuntime` |

| Budget | Target | Measured | How to measure |
|---|---|---|---|
| Notes for a 1 h meeting (about 8 MAP chunks and a REDUCE; built-in Qwen3 30B-A3B or 4B) | about 1 to 2 min in the background on an M4 Max; a weaker Mac: to be measured, aim for 8 min or less | not yet measured | Release build. `LINTEL_NOTES_LLM_MODEL=<gguf> LINTEL_NOTES_LONG_REPEAT=20 swift test -c release --filter RealNotesTests` (20 repeats of the bundled long meeting are about 9 000 words, the volume of one hour of speech; or `LINTEL_NOTES_TRANSCRIPT=<file>` with a real transcript in the `[mm:ss] Speaker: text` format). Read the `NOTES-BENCH … seconds=` line: it is the wall time of `NotesPipeline.run` including the model load. Run each model twice (cold file cache, then warm) and on the target and on a weaker Mac; report both numbers and the chunk count. |
| Peak memory with the 8192 context | model residency (3.3 GB for the 4B, 18.9 GB for the 30B-A3B, ADR 0005) plus the KV cache and compute buffers of an 8192 context; not set separately | not yet measured | The same run: `footprintBeforeMB` and `footprintAfterMB` of the `NOTES-BENCH` line are `phys_footprint`; also sample `footprint <pid>` every 10 s during the run in a second terminal and report the peak. Compare with a dictation-only run (context 4096) of the same model. |
| Memory at rest after the notes | unchanged: < 150 MB | not yet measured | After the job, wait the keep-warm time (60 s for notes) and run `footprint <pid>` on the app. |
| Dictation tail while notes are written | the dictation budget plus one reload of the model at the dictation context (4096): the notes use another context length (8192), so the lease takes the model from the notes (the generation is cancelled between two tokens), unloads the 8192 copy and loads it again at 4096; aim for < 3 s warm file cache, measure the reload | not yet measured | In the app, with notes running on a long meeting, dictate a sentence with the built-in formatting; time from release of the key to the paste. Afterwards the notes reload at 8192 and repeat the interrupted request (one extra load of the model and one repeated MAP/REDUCE request per interruption). The notes do not take the model back at once: for 15 s after dictation's lease was released they wait ("Czeka na model"), so a second dictation in a row finds its model loaded; the waits of one notes job add up to a 30-minute budget and one request gives up after 20 takeovers (`modelBusy`). |
| Waiting for a busy model | notes wait ("Czeka na model") and then run; only a different model *file* in use causes this (the same file at another context length is taken over by dictation) | not yet measured | Start dictation with another formatting model file during a notes job (or the other way round) and watch the library badge. |
| Quality of the notes | no figure promised (`NotesGuard` limits invention, it does not remove errors) | not yet measured | `RealNotesTests` on the corpus and on three real meetings in Polish; record the dropped counts and read the notes against the recording. |

Measurement checklist (copy into the PR that records the numbers):

- [ ] Machine, macOS version, memory, build (`release`), model file and its SHA-256 (from the catalog).
- [ ] `NOTES-BENCH` lines of `theCorpusOnARealModel` (five short cases) and `aLongMeetingOnARealModel` (about 1 h).
- [ ] Cold and warm time for the 1 h case; chunk count; `status`, `dropped`, `failedChunks`, `reduceFailed`.
- [ ] Peak `footprint`, with and without the notes (dictation only), the same model.
- [ ] The weaker Mac (8 or 16 GB): the 4B model only, 1 h case, and whether the 8 minute aim holds.
- [ ] Dictation tail with a notes job running.
- [ ] If a figure differs from the table above by a large factor, change `notesChunkTokens` / `notesReduceInputTokens` here and in `MeetingsSettings`, and record why.

## Post-meeting actions: the quality check (spec `2026-12-09-post-meeting-actions`, step 1.7; LIN-54)

**No model has been measured with the app's prompt and guard yet.** The command, the files and what counts are in
`docs/qa.md`, "Actions quality check".

| What | Value | Source |
|---|---|---|
| Local model, minimum of each run | recall 0.82, precision 0.93, every field right 0.73, at most 2 trap cards | spec step 0.2; L0 decision 2026-12-18 |
| Claude, minimum of each run | 0.90, 0.95, 0.90, 0 | spec D7 |
| Cost of the withdrawal rule | at most 6 of 135 correct ready cards ask | L0, #418 |
| Harness guard (Python) on holdout v2, dates of the app's guard put in | 26 of 36 = 0.722 with every field right | arithmetic, **not a measurement** (research file of 2026-12-13, section 10.4) |
| Reference answers on the 16-meeting corpus | 30 of 40 = 0.750 with every field right | `ActionsRegressionTests`; gold answers, no model |
| Everything but the model: 156 answers parsed, guarded and graded | about 22 s, debug build, no model | measured 2026-12-23 on an M4 Max |
| Model time and the scores | not yet measured | the owner's run (LIN-55) |

**What "every field right" counts.** The app's grader scores only the fields a card has: the day of a mail and the
speaker are not scored, and only an event has a day and an hour. The 0.73 comes from the spike's scorer, which scored
them. The same stored spike answers (Qwen3-30B-A3B, prompt v2, after the spike's guard, the three runs alike) give:

| Stored spike run | Every gold field (the old measure) | Fields a card has (the app's measure) |
|---|---|---|
| Qwen3-30B-A3B, not padded | 27 of 37 = 0.730 | 29 of 37 = 0.784 |
| Qwen3-30B-A3B, padded (one run) | 26 of 35 = 0.743 | 29 of 35 = 0.829 |

So the same 0.73 asks less of the app's measure than it did of the spike's. The minimum is not changed here; that is the
owner's decision.

## External AI providers (spec: Zewnętrzni dostawcy AI, steps 0.1 and 0.2; ADR 0011)

Measured by the manual canary `scripts/provider-canary/canary.py` on 2026-11-19: Claude Code 2.1.328, Sonnet,
macOS 27.0.1, Apple M4 Max (128 GB), subscription login, synthetic text only, answers of 212 to 450 tokens, one run
of each row. Nothing in the app calls the provider yet; these are inputs for `ProviderNotesGenerator` limits.

| Budget | Target | Measured | How to measure |
|---|---|---|---|
| `claude -p` tiny prompt, first call of a run ("cold") | no target; input for the timeout | 3.76 s wall, 2.31 s API; 812 input tokens | `canary.py --only timings` |
| One call with about 3 000 estimator tokens (Polish) | no target | 4.57 s wall, 3.53 s API; 4 834 input tokens | same |
| One call with about 3 000 estimator tokens (English) | no target | 3.99 s wall, 2.92 s API; 6 288 input tokens | same |
| One call with about 40 000 estimator tokens (Q12 part size, Polish) | well under the working limit of 600 s per call | 6.02 s wall, 4.93 s API; 56 408 input tokens | `canary.py --only timings --large-tokens 40000` |
| One call with 100 000 estimator tokens (Q12 budget) | under 600 s | not yet measured | `canary.py --only timings --large-tokens 100000` |
| One-hour and three-hour synthetic transcript in one call | under 600 s | not yet measured | same, with a size from `NotesText.estimateTokens` |
| Largest input the CLI takes on stdin without error or cut | sets `inputBudgetTokens` | not yet measured (56 408 tokens accepted) | grow `--large-tokens` until an error |
| Reported tokens over the app's estimator | a ratio near 1 | 1.34 (Polish 3 000), 1.39 (Polish 40 000), 1.82 (English 3 000), after about 810 fixed tokens | `reportedOverEstimator` in the report, minus the 812 of the tiny call |
| SIGTERM to the process group during generation | exit within the 2 s grace, no process left | exit 143 after 0.69 s, 0 processes left | `canary.py --only failures` |
| Notes written by the provider, 1 h meeting end to end (`ProviderNotesGenerator`) | to be set from the above | not yet measured | spec step 1.16 |

### Quality gate G: whole-transcript track on the provider model (spec step 1.7e)

Measured by hand with `RealWholeNotesTests` (`LINTEL_WHOLE_NOTES_CLAUDE=1`, never in CI) on 2026-11-19: Claude Code
2.1.328, `--model sonnet`, the isolation flags of ADR 0011, `WholeNotesPrompt` `whole1`. Input: the synthetic corpus
(6 made-up meetings, Polish and English; 3 runs each, 18 notes) and, for the owner's two real meetings, one run each
(numbers only; the content stays on the encrypted evaluation image). Working thresholds: at least 80% and 0 false
sentences. The local track (4B) is not part of this measurement; the comparison of models is a separate run.

**Recount with the current guard (2026-11-20, guard of `main` at d599242, after the review of PR #147).** The first
table below was measured with the guard from before that review. The row figures were recounted this way: the
owner's two real meetings offline, by running the stored model answers again through the current parser and guard
(`theGuardOverStoredAnswers`; no model call, nothing sent); the planted-fault and correct-answer rows by running the
current tests; the synthetic corpus **with one new provider run**, because the model answers of that corpus were
never stored (the harness kept only the notes after the guard, and the evaluation image holds none): one harness
pass, 3 runs of the 6 made-up meetings, the same model, prompt and flags as above. A new run is a new sample of the
model, so the synthetic figures differ from the first ones by the model's spread as well as by the guard; the
real-meeting figures differ by the guard alone. The "Before" column keeps the earlier figures.

| Measure | Threshold | Before (guard before the review) | Now (guard of d599242) |
|---|---|---|---|
| Decisions and tasks of the reference list found (synthetic, 18 notes) | at least 80% | 52 of 54 (96%); one miss is a wording the automatic stem match does not see, one is a note without a decision | 53 of 54 (98%); the one miss is a decision not found in one run of the one-sided English meeting; new sample |
| Tasks whose owner is right (a real name, or "Do przypisania" when only generic labels were said) | at least 80% | 36 of 36 (100%) | 36 of 36 (100%) |
| False sentences after the guard (read by hand, synthetic) | 0 | 0 clearly false; 3 speculative open questions or hedges ("appears to have agreed") read as borderline | 0 clearly false among what was read: only the 7 open points outside the reference list were read, and 4 of them are borderline (1 hedge about a missing reply, 3 times a question that nobody asked, derived from a condition). The notes of this pass were not stored, so the other lines (decisions, tasks, summaries) were matched to the reference list by the automatic stem match and **not read by hand**; this row is therefore only partly re-verified |
| Lines the guard removed from the model's answer (synthetic, 18 notes) | no target | 1 summary (a wrong number: 40 instead of 41) | 0 of 18 (no line, no owner and no due date removed) |
| Guard on planted faults (synthetic corpus, offline in CI) | 100% of the hard classes | 32 of 32 at the time of the measurement (number, weekday, owner outside the meeting, generic label as owner, link/HTML/image, injection); 38 of 38 since the review added the number spelled out in words; 0 false removals on the 6 correct answers. Every case plants the same values (7400, Zenon, Kwantoris), so the count is classes times cases, not 38 different faults | 38 of 38 hard cases caught (all classes above plus the number in words); 0 false removals on the 6 correct answers (`aCorrectAnswerLosesNothing`); same plant values, so not 38 different faults |
| One call, 1 h-class synthetic meeting (about 3 000 input tokens) | under 600 s | 4.2 to 11.9 s wall, 2 550 to 3 065 input and 320 to 560 output tokens | 4.2 to 12.1 s wall, 2 549 to 3 064 input and 327 to 600 output tokens (new run) |
| Real meeting A (4 776 words, 273 utterances, 15 051 estimator tokens, 1 call) | no target | 16.2 s; 19 384 input and about 1 480 output tokens; notes of 441 words with 5 decisions, 5 tasks (all with an owner), 3 topics, 4 open points; 0 lines removed | stored answer through the current guard: 5 decisions, 5 tasks, 3 topics, 4 open points; 0 lines removed, 0 owners reset, 0 due dates removed. No change. Time and tokens are from the original call; the words of the composed notes were not recomputed |
| Real meeting B (1 760 words, 199 utterances, 6 341 estimator tokens, 1 call) | no target | 10.3 s; 10 078 input tokens; notes of 208 words with 0 decisions, 2 tasks (none with an owner), 2 topics, 2 open points; 1 line removed (a name not in the recording) | stored answer through the current guard: 0 decisions, 2 tasks, 2 topics, 2 open points; 1 line removed (rule: names), 0 owners reset, 0 due dates removed. No change. Time and tokens are from the original call |

Result against the working thresholds (80% and 0 false facts): the 98% and 100% rows meet them; the "0 false
facts" row has no clearly false sentence in what was read, but, as the row says, not every note of the new pass was
read by hand. The recount did not change the real-meeting figures.

Two findings of the measurement changed the track before this row: the Polish example made the model answer an
English meeting in Polish (the code now names the language of the notes in the request), and a product name the speech
recognition garbled and the model corrected was removed by a too strict guard (an edit distance of
two is allowed from five letters, as the spec says).

Limits of this measurement:

- One run per real meeting, so the spread between runs on real meetings is unknown; the synthetic corpus has 3
  runs per meeting. The real meetings were not scored against a reference list (numbers only).
- The synthetic corpus, its reference lists and the prompt were written by the same author in the same PR, so the
  96% may be higher than on meetings nobody tuned for; the reference match is an automatic stem match.
- "0 false sentences" was read by hand on the synthetic notes only; the real notes were not read here.
- The review of PR #147 changed the guard after the first measurement (a weekday such as "piątek" no longer counts
  as a clock hour, the Polish pronoun "ten" no longer as the number 10, a time inside a line is removed). The
  recount above uses the changed guard; for the real meetings the stored answers gave the same counts as before.
- The synthetic model answers are still not stored (only the real ones are), so the synthetic row cannot be
  recounted offline after a future guard change; it needs a new run each time.

### Which model writes the whole-transcript notes: provider and local (decision no. 14)

Same generator (`whole1`), same inputs (6 synthetic meetings; the owner's two real meetings, numbers only), greedy
sampling, no thinking, one request per meeting, measured on 2026-11-19 on an Apple M4 Max with 128 GB through the
test harness (`RealWholeNotesTests`, `LINTEL_WHOLE_NOTES_LLAMA_URL`, a hand-started `llama-server`, `n_ctx` 40 960
for every local model, input budget 24 000 estimator tokens). Local models are deterministic at temperature 0, so
their 3 runs were identical; Claude was run 3 times on the synthetic corpus and once on each real meeting.

| Model | Licence | Synthetic: decisions + tasks found (18 notes) | Owner right | Real A / B: decisions, tasks, notes words | Time A / B (warm; first call after load) | Peak resident memory | A Mac needs |
|---|---|---|---|---|---|---|---|
| Claude Code, sonnet | provider | 52 of 54 (96%) | 36 of 36 | 5, 5, 441 / 0, 2, 208 | 16.2 s / 10.3 s | not local | any |
| Local 4B (`Qwen3-4B-Instruct-2507` Q4_K_M, 2.5 GB, installed) | Apache-2.0 | 45 of 54 (83%) | 33 of 36 | 2, 2, 197 / 1, 1, 128 | 7.0 s / 3.3 s (21.9 s / 9.7 s) | 8.5 GB | 16 GB |
| Local 30B-A3B (`Qwen3-30B-A3B-Instruct-2507` Q4_K_M, 18.6 GB, installed) | Apache-2.0 | 48 of 54 (89%) | 30 of 36 | 2, 3, 171 / 1, 2, 130 | 6.0 s / 3.5 s (23.2 s / 9.8 s) | 21.9 GB | 32 GB |
| Local 122B-A10B (`Qwen3.5-122B-A10B` Q3_K_M by unsloth, 56.4 GB, downloaded for the test) | Apache-2.0 | 48 of 54 (89%) | 33 of 36 | 3, 2, 254 / 1, 2, 196 | 23.9 s / 16.9 s (58.7 s / 31.8 s) | 36.3 GB resident (weights are memory-mapped, so this is below the 56 GB file) | 96 GB |

Why the larger model: the current model cards on Hugging Face list `Qwen3.5-122B-A10B` as Apache-2.0, with 201
languages, a native context of 262 144 tokens and a GGUF build by unsloth; 56.4 GB of weights plus a 41k context
fits the 60 to 80 GB the decision allowed. Files: a local folder outside the repository
(3 shards, 56.4 GB, SHA-256 of every shard checked against the Hugging Face LFS hashes; revision
`51eab4d59d53f573fb9206cb3ce613f1d0aa392b`). It is not in `LLMModelCatalog` and the app is unchanged.

Reading of the numbers:

- The local models find most of the reference decisions and tasks of the made-up meetings (83 to 89% against 96%),
  but on the owner's real meetings every local model writes much thinner notes than the provider (meeting A: 2 to 3
  decisions and 2 to 3 tasks against 5 and 5; 171 to 254 words against 441).
- The guard removed 0 to 1 line per local note. Items not matched to the reference list (4B 24, 30B 21, 122B 18 of
  54) are mostly open questions the model invented or worded loosely; examples from the 4B are open points about
  things nobody said. They were not scored one by one as false, so a "0 false facts" figure exists only for the
  provider (synthetic, read by hand) and not for the local models.
- The 122B at Q3 is no better than the 30B on the synthetic corpus (equal 48 of 54), slightly longer notes on the
  real meetings, 4 times slower and needs 96 GB. It does not justify a mode of its own.
- Comparison with the built-in quoted-chunks track on the same inputs was not run.
- Limits: the 122B was measured only at Q3_K_M (a higher quantisation may score differently), every model had one
  run per real meeting, the local models had the 24 000-token input budget and Claude 100 000, and false facts of
  the local models were not scored, so "fewer decisions found" is the only comparison this table supports.

## Window management (spec `2026-11-09-window-management`)

| Budget | Target | Measured | How |
|---|---|---|---|
| Switch workspaces with 20 windows | < 100 ms on Apple silicon | not yet measured | 20 windows of 5 apps, `windows.workspace.2` and back; time from the key to the last `setFrame` returning. |
| Strip redraw after a switch | < 16 ms | not yet measured | Time from the engine summary to the new status item image. |
| Move the focused window to another workspace (window management v2, Phase 0, step 0.3) | < 50 ms | not yet measured on a real Mac; against the fake client (debug build, 20 windows, 30 runs) the median is 0.1 ms, which leaves out the Accessibility calls | Time from the focus read to the last `setFrame` returning, for `windows.moveToWorkspace.N` run through `PluginCommand.run`. `FocusMoveBenchmarks` (off by default: `LINTEL_BENCHMARKS=1 swift test -c release --filter FocusMoveBenchmarks`) covers the engine and the plugin, not the system. The focus read itself is bounded at 250 ms (`WindowsRuntime.focusReadBudget`); a slower app makes the move refuse with the HUD, so it never adds to the move itself. |
| Tiling reflow after one window event | < 30 ms | not yet measured | Phase 2 (step 2.4). 10 tiled windows of 5 apps, open or close one; time from the event reaching the engine to the last `setFrame` returning. Pure frame computation (`TilingLayout.frames`) is cheap by construction; the cost is the Accessibility calls, which need a real Mac. No benchmark exists yet. |
| Shift-drag overlay appears (notification-driven) | < 150 ms (owner decision 2026-11-10; was < 50 ms) | median 127 ms, p95 132 ms (QA pass 3, 2026-11-10, owner's machine, TextEdit); meets the new budget | Phase 3 (step 3.5b). Time from the first moved event of a dragged window (Shift held, button down) to the panels on screen. The panels are built when the plugin starts (`prewarm()`) and reused: measure the first and the tenth drag. Needs a real display; the benchmark below covers only the pure part. **QA on a real desktop (2026-11, owner's machine, 3 runs) measured about 145 ms** from the first moved event to the overlay on screen, so the budget was not met. Round 9 removed two known parts of it: the first move of a window on a workspace that offers snap targets is flushed at once instead of waiting for the 30 ms coalescing tick (`WindowEngine.ingest`, `DragLatencyTests`), and the overlay panels are built ahead of the first drag (`ZoneOverlayPanels.prewarm()`, called when the plugin starts). The savings have **not been measured on a real display**, the budget was then 50 ms and not met. A second QA pass on the build with both changes still measured about 122 ms (16 shift-drags: median 122.5, p95 130, min 113, max 132). There is **no dwell, threshold, animation or other intentional delay** on the path in the code (the drag machine only checks the cursor is on the moved window and Shift is down); round 11 removed the panel fade-in (`animationBehavior = .none`) and added a DEBUG per-stage trace (`plugins.windows.qaDragTrace`, `docs/qa.md`) so the next measurement can say where the remaining time goes. The cause of the rest was found in QA pass 3 (below). |
| Zones reflow after one window event | < 30 ms | not yet measured | Phase 3 (step 3.3). 10 windows of 5 apps in a 2×2 layout, open or close one; time from the event reaching the engine to the last `setFrame` returning. The Accessibility calls need a real Mac. |
| Layout editor opens | < 200 ms | not yet measured | Phase 4 (step 4.4). Time from *New layout* or *Edit…* (the click) to the editor sheet and the live preview panel on screen. The editor model, the state machine and the preview geometry are cheap (`GridEditorState` works on at most 64 zones and 32 tracks); the cost is building the SwiftUI sheet and the first preview panel, which needs a real display. A benchmark of the pure part has not been written, so nothing has been run. |
| Layouts window opens with 256 layouts | < 300 ms | not yet measured | Phase 4 (step 4.4). Library read (`layouts.json` at its 1 MB limit) plus the sidebar of thumbnails. Needs a real display; no benchmark exists yet. |

**Shift-drag overlay latency, where the time goes (QA pass 3, 2026-11-10, owner's machine, TextEdit; DEBUG stage trace plus a standalone `AXObserver` probe).** End to end the overlay appears a median 127 ms after the first drag event (p95 132). About 110 ms of that is before Lintel sees anything: the standalone probe, a bare `AXObserver` with no Lintel code, received its first `kAXMovedNotification` a median 110 ms after the first drag event, while `CGWindowListCopyWindowInfo` already showed the moved window about 8 ms after it. Inside Lintel the engine takes about 1.5 ms (p95 5 ms) and the overlay plus the compositor about 15 ms. So the delay is the delivery of the Accessibility notification by the app (TextEdit/AppKit) and the system, which the plugin cannot shorten. **The original 50 ms budget was not reachable for snapping that is driven by Accessibility move notifications, for apps that deliver them this late. Owner decision (2026-11-10): the budget for notification-driven overlay appearance is 150 ms**; the measurement above (median 127 ms, p95 132 ms) meets it, with about 20 ms of margin at p95. The 110 ms the app and the system take to deliver the notification is outside the plugin's control, so the budget is an end-to-end one for apps like TextEdit; an app that delivers the notification later will exceed it without a fault in the plugin. Every other budget in this section is unchanged. Evidence: `qa68c/trace.txt`, `n2-a.txt`, `axobs-a.txt` of the QA pass.

Documented option, **not implemented** (the owner chose to relax the budget instead; it is a change of the drag trigger, which the spec fixes, so it would need a decision): start the drag from the pointer, not from the notification. A global `NSEvent` monitor for `.leftMouseDragged` plus `NSEvent.modifierFlags` (Shift) and a `CGWindowListCopyWindowInfo` hit test of the window under the cursor at the first drag event would show the overlay about 10 ms after the drag begins; the Accessibility notification would then only confirm that the window moved. As far as the documentation says this needs no permission beyond Accessibility (mouse events of a global monitor are not gated by Input Monitoring, unlike key events; window bounds from `CGWindowList` need no Screen Recording permission), but that has **not been verified on a real Mac**, and a drag of something other than a window title bar (a text selection with Shift held) would have to be told apart by the hit test and the later notification. It would also add a second source of truth for "a window is being dragged", so it must stay behind the drag machine in `WindowsPlugin` and inside the plugin contract (no `LintelKit` change).

The zone benchmarks (`Tests/WindowsPluginTests/ZoneBenchmarks.swift`, off by default: `LINTEL_BENCHMARKS=1 swift test -c release --filter ZoneBenchmarks`) time the engine against the fake client and the pure drag and overlay data code; they print medians and need no display. They have **not been run**: on the agent's machine `swift test -c release` stops at a link error in `ClipboardPluginTests` (unrelated to this feature), so no figure is recorded here. Whatever they print still leaves out the Accessibility calls and the real panels, so the budget rows above stay "not yet measured" until someone measures them on a real Mac.
| Parking constants (sliver, echo tolerance 2 pt, watchdog rate, per-app timeout 0.25 s) | ADR 0009 rows 1 to 6, 10 | not yet measured | The spike on a real Mac. |

## Notes workspace (spec: Notes workspace, budgets of the spec; none measured yet)

None of these figures has been measured. The Notes workspace adds no search source, so the launcher panel keeps its < 50 ms show budget. The typing row is in the first table of this file and the revise rows are in the section below.

| What | Budget | Measured | How to measure |
|---|---|---|---|
| Open a note of 20 000 characters, to first paint | < 150 ms | not yet measured | Release build, `--qa-notes`, a 20 000 character note, stopwatch or Instruments signpost |
| Typing latency, notes up to 50 000 characters | < 16 ms per keystroke (the editor's own p99 row is < 8 ms) | not yet measured | `EditorBenchmarks` (off by default) and a real window |
| List of 1 000 summaries | < 200 ms | not yet measured | Scripted sources with 1 000 notes, time `NotesWorkspaceModel.refresh()` |
| Window search, fan-out | within the 150 ms per-source budget | not yet measured | Time a query against a scripted slow source; the budget cut is tested on a manual clock |
| `notes.sqlite` writes | off the main thread | not yet measured | Time Profiler on a typing session |
| Size of one document's history | per document below the pruning cap (200 revisions) | not yet measured | 200 revisions of 200 000 characters would be about 40 MB; compress only if a real document is above budget |

### Notes revise run (spec: Notes workspace, steps 6.2 and 6.4)

The agent rewrites only the commented blocks on the notes model (`ReviseService`, `ReviseNotesPrompt`, `ReviseGuard`). It
shares the 8192 context and the model file with the meeting notes, so the memory rows of the section above apply
unchanged. Nothing below is measured yet.

| Budget | Value | Measured | How |
|---|---|---|---|
| One run on one commented block (a few lines of context, a 4B model, warm file cache) | aim: under 10 s from the click to the new text on an M4 Max, model already resident | not yet measured | Release build. `LINTEL_REVISE_LLM_MODEL=<gguf> swift test -c release --filter RealReviseTests`; read `REVISE-BENCH … seconds=` (generation only, model resident after the first case). |
| First run after the model was unloaded | the load time of the model plus the row above | not yet measured | The first `REVISE-BENCH` line of a fresh process, or in the app after the 60 s keep-warm. |
| A run with six units (the `mixed-structure` case) | aim: under 30 s on an M4 Max | not yet measured | `REVISE-BENCH name=mixed-structure`. |
| Time from the click to the locked editor ("Agent is writing notes") | < 100 ms; flushing the typed text is one write | not yet measured | In the app with a stopwatch on a note with 50 000 characters; the lock strip must show before the model is asked. |
| Time the editor stays locked | only while generating, validating and applying; never more than the 10 minute limit | not yet measured | Same run; the strip must go when the answer is applied or refused. |
| Memory while the run holds the model | the notes model's residency (3.3 GB for the 4B) plus an 8192 context; not set separately | not yet measured | `footprintMB` of the `REVISE-BENCH` lines; `footprint <pid>` in the app. |
| Quality of the revisions | no figure promised: `ReviseGuard` keeps everything outside the commented blocks and refuses new links, images, HTML and a changed block structure; it does not check that the new text is right | not yet measured | `RealReviseTests` on the corpus (`Tests/NotesPluginTests/Fixtures/revise/`) and on three real Polish notes; record the `outcome` and the counts, read the revised blocks against the comments. |

### How the Notes editor row is measured (step 4.1)

The budget is the time from a key press to the updated line on screen at 50 000 characters. Two parts:

- **Text path, headless** (`Tests/NotesPluginTests/Editor/EditorBenchmarks.swift`, off by default): per keystroke the
  insert into the text storage, the scan for block boundaries, the restyle of the one edited block and the
  `onEdit` callback (the whole text as a `String`), 300 keystrokes each at the start, middle and end of a document
  of about 50 000 characters. `LINTEL_BENCHMARKS=1 swift test -c release -Xswiftc -enable-testing --filter EditorBenchmarks`.
  It has no layout, drawing or event path, so it is a lower bound.
- **Real window** (still to do): a release build with `--qa-notes --qa-setting plugins.notes.qaEditor=on` and a
  50 000 character note, typing through `NSEvent` key events (key repeat, the Polish dead keys and marked text
  included), measuring key-down to the next display with a signpost around `keyDown`. Only this number is entered
  in the table above. ADR 0008 addendum 0.1 measured the TextKit 2 layout and display side at p99 1.5 ms in a
  headless window; that run did not include the event path, the compositor or other hardware.

## Design gallery (spec `2026-11-23-swiftui-design-gallery`, phase 1)

DEBUG only; none of it is in a release build. The budgets protect the CI minutes, not the product.

| Budget | Value | Measured | How |
|---|---|---|---|
| One state in one variant (window, `NSHostingView`, `cacheDisplay`, settle) | ≈ 50–150 ms (spec estimate) | ≈ 96 ms on an M4 Max (Form with Toggle, TextField and Picker, 960×520 px: 20 renders, 1.92 s counted while each held the render gate) | `swift test --filter GalleryRendererTests`, line `GALLERY-PERF` |
| Determinism: the same state 20 times in one process, and in 3 separate processes | 0% differing pixels | **0%**: one SHA-256 for all 20 renders and the same one in 3 processes (and every pilot picture drawn twice in another order is exactly the same: `GalleryScenesTests.statesAreIndependent`) | `GalleryRendererTests.renderIsDeterministic`, `LINTEL_GALLERY_DIGEST_FILE=<file>` three times |
| CI step `Gallery snapshots` (`make-app.sh` + compare `en` 50 pictures + `pl` 25 pictures, through the app bundle; `continue-on-error`, the job fails in a last step) | spec: ≤ 90 s, limit 4 min through the watchdog; **this PR: step limit 8 min, no watchdog (declared deviation)** | **122 s** on the runner (run 45719671197, build cache warm): `make-app.sh` 20 s, `en` 64 s (about 1.3 s a picture, 50 including the compare), `pl` 37 s; with a cold cache `make-app.sh` took 228–332 s (the throwaway proof runs, no cache), total step 4 min 16 s. The same run's `swift test` step took 7 m 54 s against 7 m 07 s on `main` (the scene tests draw 2 × 25 states) | the step prints `make-app` and total seconds |
| Golden images | ≤ 96 MiB per folder (Q5, owner decision 2026-11-27; the 25 MB of plain blobs is gone with Git LFS) | 17.8 MiB on `main` (117 PNGs, 2026-11-27), 28.8 MiB in #351 and ~31 MiB with #344 as well; enforced by `GoldenBudgetTests`, which counts a pointer's `size` when the checkout has no LFS objects | the size of `Tests/<Plugin>Tests/Gallery/Goldens/` |
| Git LFS transfer per CI run | 0 B on a cache hit; the whole set (14 MB of unique objects on `main`, ~31 MiB with #344 and #351) once per new object set, when a branch records goldens; the plan includes 10 GiB of bandwidth a month | **measured on the runner** (2026-11-27): a cold attempt downloaded the objects once (95 objects, 14 MB) in "Fetch the golden images (Git LFS)"; a rerun of the same head restored the exact key and `git lfs pull` printed nothing, the step under a second. The key, restore, fetch and save are `ci.yml` steps "Golden images (Git LFS) key", "Restore the golden images", "Fetch the golden images" and "Save the golden images". `restore-keys` carries the old objects into every new key, so the LFS cache only grows and old keys need occasional pruning | the `Restore the golden images (Git LFS)` step logs the restored key and the fetch step the downloads |

The renderer draws every bitmap itself at exactly 2 pixels per point (`GalleryRenderer.scale`) and records the scale in the
fingerprint, so the picture does not depend on the display of the machine (a CI VM can report a backing scale of 1).
Renderer fingerprint changes (macOS build, Xcode build) are expected a few times a year; if more often than once a month,
pin the runner image.

## Automatic language and the language repair (spec `2026-11-23-automatic-language-detection`, step 2.5)

**Measured on one unlabeled meeting and on the dictation corpus; the measurement gate is not complete.** The two
labelled #132 meetings and a Cyrillic recording are not on the measuring Mac, and FLEURS `uk` is not downloaded, so gate
items 1 (wrong-language share), 2 (Cyrillic), 4 (audit of replaced segments) and the quality half of 5 were not measured.
Measured: item 3 (the differ), item 6 (timings) and the time half of item 5. Counts only, no text. Apple M4 Max, release build of
`9f365759`, `scripts/meeting-eval/run.sh`, one owner meeting of 55 min (3 322 s, Polish, microphone track, unlabeled),
list `pl,en`, Parakeet live.

| Run | Segments | Live requests: no hint / Latin | Profile settled at (audio) | Repair: suspect / re-decoded / replaced / kept / skipped | Repair time = `ready` delay | Peak during repair |
|---|---|---|---|---|---|---|
| Baseline `pl` (as `main`) | 280 | 0 / 311 | (151.7 s if it ran) | — | — | — |
| Automatic, no repair | 280 | 9 / 302 | 151.7 s | — | — | — |
| Automatic, Whisper repair (model warm in the Core ML cache) | 280 | 9 / 302 | 151.7 s | 19 / 19 / 3 / 16 / 0 | 10.5 s | 765 MB |
| Automatic, Parakeet repair | 281 | 9 / 302 | 151.7 s | 20 / 20 / 4 / 16 / 0 | 2.1 s | 657 MB |
| Automatic, Whisper repair, **first Whisper load after a build** (5 min excerpt) | 19 | 9 / 12 | 151.7 s | 3 / 0 / 0 / 0 / 3 (`timeLimit`) | **142.9 s** | 266 MB |

- The profile is Polish only (confident share `pl` 1.000 over 2 582 s). It settles at 151.7 s of audio: the 7 stored
  segments that start before it (9 requests with the empty results) went out without a hint, what the app sends in real
  time too (the eval feeds the WAV faster than real time, but no segment from before the settle point was replayed later
  with the settled hint).
- Item 3: the rows the repair changed (`diff_segments.py --repaired-only`) are 3 (Whisper) and 3 (Parakeet, plus one
  row only that run has), all ≤ 4.1 s and ≤ 3 words: **0 segments longer than 2 s and 3 words changed by the repair.**
  Compared across runs the differ cannot judge item 3: two baseline runs with the same settings already differ on 11
  segments, 9 of them long (probably the 15 s hard cuts and the spool replays, whose number changes per run because the
  WAV is fed faster than real time; the suspect count varies too, 19 vs 20).
- **The repair's time bound did not hold once.** The limit includes loading the model but does not interrupt the load:
  the first Whisper load of the evaluation (cold; probably the Core ML cache, the next load took 4 s) held `beforeReady`
  for 143 s, past `LanguageRepair.timeLimit` (60 s) and past the spec's 2 min worst case, and decoded nothing
  (`stop=timeLimit`). Whether an app update triggers the same cold load was not measured. Issue #315 removed the cause:
  the repair now takes a model that is already in memory and never starts a cold Whisper load while Parakeet is
  installed, so the load no longer holds the lease in front of a dictation (not re-measured).
- **Reasons per kept segment** (issue #315): the run now counts them (`keptReasons` in the result block), so
  `maximumNoSpeechProb` / `minimumAvgLogProb` can be tuned on the labelled meetings below. The table above has no
  reasons yet: it was measured before the change.
- Item 5 (time only): Whisper live on the same meeting took 214.6 s pinned to `pl` and 230.9 s in Automatic (29 detected
  segments), about **+0.56 s per detection** (one run each). Whether Automatic writes fewer wrong-language segments
  needs labels.
- Not measured: the reload of Parakeet for the next dictation after a Whisper repair (not added to the harness).

Engine check on files (`LanguageEvalTests.OwnerCorpusEval`, whole files, no VAD; this branch changes no dictation path, so
it checks the engines only). WER %:

| Setup | Owner corpus, 40 files: Phase 1 → now (second run) | FLEURS `pl`, 60 | FLEURS `en`, 60 |
|---|---|---|---|
| Parakeet, no hint | 30.1 → 30.0 (30.0) | 6.7 | 5.7 |
| Parakeet, Latin hint | 30.1 → 30.0 (30.0) | 6.7 | 5.7 |
| Whisper pinned `pl` | 34.1 → 38.4 (34.0) | 5.6 | 27.9 (4 empty) |
| Whisper detecting among `pl,en` | 29.7 → 29.7 (29.0) | 5.6 | 4.9 |

No regression: the one jump (Whisper pinned `pl`, 38.4) is run-to-run variance of Whisper (English pinned to Polish and
one empty output); the second run gives 34.0. Detection picked the spoken language on every FLEURS file (61/61 `pl`, 61/61 `en`; 60 of each are scored)
clips. There is no Phase 1 FLEURS baseline.

## CI time (`ci.yml`)

Not a product budget: it limits how long a pull request waits. GitHub runs at most 5 macOS jobs of this repository at
once, so both the longest path of one run and the total macOS minutes count.

Until 2026-12-23 one job ran everything in a row. Measured on run 51431612907 (a pull request, both caches restored):

| Step | Time |
|---|---|
| Setup (checkout, LFS, Xcode, toolchain) | 26 s |
| Restore `.build` / `.build-tsan` | 51 s / 42 s |
| `swift build` | 3 min 4 s |
| Script tests | 2 min 56 s |
| `swift build --build-tests` | 7 min 22 s |
| `swift test` | 9 min 30 s |
| Gallery snapshots | 9 min 4 s |
| Thread Sanitizer (compile and run) | 13 min 48 s |
| Format lint | 25 s |
| **The job** | **48 min 13 s** |

Since then the parts run side by side: "Build and test", "Gallery snapshots, script tests and lint", "Thread
Sanitizer" (not for a docs-only pull request) and, after them, the required job "Build, test and lint" on a small Linux
runner. The longest path is the longest of the three; the price is that the setup is done three times and the gallery
job builds the app itself instead of reusing the build of the tests. Only the gallery job fetches the golden pictures,
so the Git LFS traffic is what it was. The measured times of the split run are in the pull
request that introduced it.

Caches: only a push to `main` saves `.build` and `.build-tsan` (1.46 and 1.59 GB in GitHub's cache list), one pair per
commit; GitHub evicts the least recently used over 10 GB. A pull request's copy was visible to that pull request alone
and filled the repository's 10 GB.

### Reuse of our own build products

A new checkout gives every file a new modification time, so every run rebuilt every target of this repository (the
dependencies were already reused). `scripts/ci-build-state.py` puts the cached build's time back on every file whose
content did not change, on pull requests only.

**Every number in this table is local; none is measured on a runner.** The honest expectation for CI is a run 5 to 8
minutes shorter, without queueing (an estimate from the compile times in `main`'s runs). Measured on 2026-12-23 on an
M4 Max (load 15 to 35), `swift build --build-tests` after a cache restored from a tar into rewritten sources; "objects"
counts `.o` and `.swiftmodule` files:

| Case | Objects rebuilt (of 2315) | Time |
|---|---|---|
| As before (new times on every file) | 1708 | 108 s |
| Pull request, nothing changed | 0 | 3 s |
| Pull request, one file of `WindowsPlugin` changed | 241 | 20 s |
| Pull request, one file of `LintelKit` changed | 1076 | 59 s |
| Push to `main` (own targets from nothing) | all own | 72 s |

A changed file gets the time of now, never a commit time or a time made from its content: in a test with a small package
a changed C header with an older time was left out of a build that reported success.

Only tracked files can be given a time. The headers of a downloaded XCFramework keep the times stored in its zip, so a
newer one can look older than the cache (found in review: in a small package the old macro stayed in the built code).
So a pull request compiles our own targets from nothing, and takes about as long as before (an estimate), when
`Package.resolved` or any `Package.swift` or `Package@swift-*.swift` differs from what the cached build saw, when the
cache holds no usable state, or when the runner's clock is not past the end of the cached build. Compiling from nothing,
there and on `main`, removes `Products` as a whole (the dependencies' modules, bundles and frameworks in it too) and
every module compiled from a header ahead of a build (the folder `SwiftExplicitPrecompiledModules` and the `*.pcm` files
of `ExplicitPrecompiledModules`): a build that kept them mixed the old values of a changed framework with the new ones,
or failed on it. The dependencies' intermediates and clang's implicit module cache stay.
