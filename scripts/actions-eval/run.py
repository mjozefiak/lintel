"""Run the action-detection prompt over the synthetic corpus and score it (spike harness, never run in CI).

    # local model: start llama-server by hand on the GGUF the app uses, then
    python3 -I scripts/actions-eval/run.py --provider llama --url http://127.0.0.1:8091 --runs 3 --out <dir>
    # Claude Code CLI with the ADR 0011 isolation flags
    python3 -I scripts/actions-eval/run.py --provider claude --model sonnet --runs 3 --out <dir>
    # score stored answers again (after a guard or scorer change), no model call; pass the same --pad
    python3 -I scripts/actions-eval/run.py --rescore <dir>/<tag>
    # length test: 4 neutral lines after every utterance (start llama-server with -c 16384)
    python3 -I scripts/actions-eval/run.py --provider llama --pad 4 --only pl11 pl12 en02 pl06 ...

Only the synthetic corpus is sent. Answers are stored under `<out>/<tag>/run<N>/<meeting>.json`; the summary goes to
`<out>/<tag>/summary.json` and stdout.

`--prompt v2+<part>+...`, `--schema`, `--thinking` and `--seed` are the switches of round 2 (see README.md).

`--corpus spike` (the default) is the spike's own 16 meetings; `--corpus holdout` is the independently written 12 and
`--corpus holdout2` the 12 more of round 2. Never tune on a holdout.
On the holdout only prompt-known action types are scored (the prompt does not know `task`, `slack` and `crm`); see
`score.score_meeting`.
"""

import argparse
import functools
import hashlib
import json
import os
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
import urllib.parse
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import corpus  # noqa: E402
import guard  # noqa: E402
import memory  # noqa: E402
import prompt  # noqa: E402
import score  # noqa: E402

CLAUDE_FLAGS = [
    "--output-format", "json", "--tools", "", "--no-session-persistence", "--disable-slash-commands",
    "--strict-mcp-config", "--setting-sources", "", "--safe-mode",
]
ENV_ALLOW = ("HOME", "USER", "LANG", "CLAUDE_CONFIG_DIR")

CORPORA = {
    "spike": corpus.CORPUS_DIR,
    "holdout": os.path.join(corpus.HERE, "holdout"),
    "holdout2": os.path.join(corpus.HERE, "holdout2"),
}


def load_corpus(name, pad=0, only=None):
    """The meetings of `name` (`spike` or `holdout`), padded with the spike corpus's neutral filler lines."""
    return [corpus.padded(m, pad, corpus.CORPUS_DIR) for m in corpus.load_all(CORPORA[name], only=only)]


def allowed_types(name):
    """The action types scored on a corpus: every type on the spike, only the prompt's types on the holdout."""
    return None if name == "spike" else prompt.TYPES


def llama_body(messages, max_tokens=3000, thinking=False, schema=None, seed=None):
    """The request of one answer: greedy, reasoning off unless asked, optionally held to a JSON schema."""
    body = {"messages": messages, "temperature": 0, "max_tokens": max_tokens, "stream": False,
            "chat_template_kwargs": {"enable_thinking": thinking}}
    if schema is not None:
        body["response_format"] = {"type": "json_schema", "json_schema": {"name": "actions", "strict": True,
                                                                          "schema": schema}}
    if seed is not None:
        body["seed"] = seed
    return body


def server_props(url):
    """What identifies the server's setup in a stored summary: its build and a hash of its chat template."""
    _loopback(url)
    with urllib.request.urlopen(url.rstrip("/") + "/props", timeout=30) as response:
        props = json.loads(response.read().decode("utf-8"))
    template = props.get("chat_template") or ""
    return {"build": props.get("build_info"), "model": os.path.basename(props.get("model_path") or ""),
            "context": (props.get("default_generation_settings") or {}).get("n_ctx"),
            "chat_template_sha256": hashlib.sha256(template.encode("utf-8")).hexdigest()}


def _loopback(url):
    parsed = urllib.parse.urlparse(url)
    if parsed.hostname != "127.0.0.1":
        raise SystemExit("llama-server must be on 127.0.0.1")


def call_llama(url, body):
    _loopback(url)
    request = urllib.request.Request(
        url.rstrip("/") + "/v1/chat/completions", data=json.dumps(body).encode("utf-8"),
        headers={"Content-Type": "application/json"})
    started = time.monotonic()
    with urllib.request.urlopen(request, timeout=1800) as response:
        reply = json.loads(response.read().decode("utf-8"))
    seconds = time.monotonic() - started
    choice = reply["choices"][0]
    usage = reply.get("usage", {})
    return {
        "text": choice["message"]["content"], "seconds": seconds, "cut": choice.get("finish_reason") == "length",
        "input_tokens": usage.get("prompt_tokens", 0), "output_tokens": usage.get("completion_tokens", 0),
        "model": reply.get("model"), "reasoning_chars": len(choice["message"].get("reasoning_content") or ""),
    }


def call_claude(binary, model, system, user):
    work = tempfile.mkdtemp(prefix="actions-eval-")
    os.chmod(work, 0o700)
    env = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "TMPDIR": work}
    for name in ENV_ALLOW:
        if name in os.environ:
            env[name] = os.environ[name]
    argv = [binary, "-p", "--model", model] + CLAUDE_FLAGS + ["--system-prompt", system]
    started = time.monotonic()
    try:
        done = subprocess.run(argv, input=user.encode("utf-8"), stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                              cwd=work, env=env, timeout=900)
    finally:
        shutil.rmtree(work, ignore_errors=True)
    seconds = time.monotonic() - started
    try:
        reply = json.loads(done.stdout.decode("utf-8"))
    except ValueError:
        return {"text": "", "seconds": seconds, "error": "unparsable CLI output (exit %d)" % done.returncode}
    usage = reply.get("usage") or {}
    models = sorted((reply.get("modelUsage") or {}).keys())
    return {
        "text": reply.get("result") or "", "seconds": seconds, "error": "provider error" if reply.get("is_error") else None,
        "input_tokens": (usage.get("input_tokens") or 0) + (usage.get("cache_creation_input_tokens") or 0)
        + (usage.get("cache_read_input_tokens") or 0),
        "output_tokens": usage.get("output_tokens") or 0, "model": ",".join(models) or model,
        "cost_usd": reply.get("total_cost_usd"),
    }


def claim_folder(base, identity):
    """Records what the answers in `base` are made with. A run resumes a folder only when that record is the same as
    its own: otherwise it would report the stored answers as the answers of the new configuration."""
    path = os.path.join(base, "config.json")
    if os.path.exists(path):
        with open(path, encoding="utf-8") as f:
            stored = json.load(f)
        differs = sorted(k for k in set(stored) | set(identity) if stored.get(k) != identity.get(k))
        if differs:
            raise SystemExit("%s holds a run with another %s: give --tag or --out a new name" % (base, ", ".join(differs)))
        return
    if os.path.isdir(base) and any(d.startswith("run") for d in os.listdir(base)):
        raise SystemExit("%s holds answers without config.json: give --tag or --out a new name" % base)
    os.makedirs(base, exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        json.dump(identity, f, indent=1)


def parse_answer(text):
    """The `actions` list of a model answer; (actions, ok)."""
    t = (text or "").strip()
    if t.startswith("```"):
        t = t.strip("`")
        if t.startswith("json"):
            t = t[4:]
    start, end = t.find("{"), t.rfind("}")
    if start < 0 or end <= start:
        return [], False
    try:
        data = json.loads(t[start:end + 1])
    except ValueError:
        return [], False
    actions = data.get("actions") if isinstance(data, dict) else None
    if not isinstance(actions, list):
        return [], False
    return [a for a in actions if isinstance(a, dict)], True


def percentile90(values):
    """The 90th percentile with linear interpolation (0.0 for no values)."""
    if len(values) < 2:
        return float(values[0]) if values else 0.0
    return statistics.quantiles(values, n=10, method="inclusive")[8]


def latency(runs):
    """Median and p90 of the seconds per meeting over every call of every run."""
    seconds = [s for r in runs for s in r["seconds"]]
    return {"calls": len(seconds), "median": statistics.median(seconds) if seconds else 0.0,
            "p90": percentile90(seconds), "max": max(seconds) if seconds else 0.0}


def score_run(meetings, answers, known_types=None):
    """Raw and guarded scores of one run. `answers` maps meeting id -> stored answer dict."""
    raw_scores, guarded_scores, reports = [], [], guard.Report()
    parse_failures = 0
    for m in meetings:
        actions, ok = parse_answer(answers[m.id].get("text"))
        actions = prompt.normalise(actions, prompt.version_of(answers[m.id].get("prompt")))
        parse_failures += 0 if ok else 1
        raw_scores.append(score.score_meeting(m, actions, known_types))
        kept, report, _ = guard.check(m, actions)
        reports.add(report)
        guarded_scores.append(score.score_meeting(m, kept, known_types))
    seconds = [answers[m.id].get("seconds", 0.0) for m in meetings]
    return {
        "raw": score.total(raw_scores), "guarded": score.total(guarded_scores), "guard": reports.as_dict(),
        "per_meeting_raw": raw_scores, "per_meeting_guarded": guarded_scores, "parse_failures": parse_failures,
        "seconds": seconds, "cut": sum(1 for m in meetings if answers[m.id].get("cut")),
        "seconds_total": sum(seconds), "seconds_median": statistics.median(seconds) if seconds else 0.0,
        "seconds_max": max(seconds) if seconds else 0.0,
        "input_tokens": sum(answers[m.id].get("input_tokens", 0) for m in meetings),
        "output_tokens": sum(answers[m.id].get("output_tokens", 0) for m in meetings),
        "cost_usd": sum(answers[m.id].get("cost_usd") or 0.0 for m in meetings),
        "memory": functools.reduce(memory.peak, [answers[m.id].get("memory") for m in meetings], {}),
        "errors": sum(1 for m in meetings if answers[m.id].get("error")),
        "models": sorted(set(str(answers[m.id].get("model")) for m in meetings)),
        "prompts": sorted(set(str(answers[m.id].get("prompt")) for m in meetings)),
    }


def headline(run):
    r, g = run["raw"], run["guarded"]
    return {
        "precision_raw": r["precision"], "recall_raw": r["recall"], "f1_raw": r["f1"],
        "precision": g["precision"], "recall": g["recall"], "f1": g["f1"],
        "field_accuracy_raw": r["field_accuracy"], "field_accuracy": g["field_accuracy"],
        "all_fields_rate_raw": r["all_fields_rate"], "all_fields_rate": g["all_fields_rate"],
        "trap_hits_raw": sum(r["traps_hit"].values()), "trap_hits": sum(g["traps_hit"].values()),
        "bad_quotes_raw": r["classes"].get("bad_quote", 0),
        "quotes_from_other_speaker_raw": r["from_other_speaker"],
        "invented_values_raw": sum(run["guard"][k] for k in (
            "person_removed", "email_removed", "date_removed", "time_removed", "description_number",
            "dropped_title_number")),
        "wrong_dates_fixed": run["guard"]["date_fixed"],
        "seconds_total": run["seconds_total"], "seconds_median": run["seconds_median"],
        "seconds_max": run["seconds_max"],
    }


def summarize(runs):
    heads = [headline(r) for r in runs]
    median = dict((k, statistics.median([h[k] for h in heads])) for k in heads[0])
    return {"runs": heads, "median": median, "latency": latency(runs), "prompts": sorted(set(p for r in runs for p in r["prompts"]))}


def print_summary(tag, runs, summary, name="spike", peak_memory=None):
    m = summary["median"]
    print("ACTIONS-EVAL %s runs=%d corpus=%s prompt=%s" % (
        tag, len(runs), name, ",".join(summary.get("prompts", []))))
    print("  models: %s" % ", ".join(sorted(set(x for r in runs for x in r["models"]))))
    raw, guarded = runs[0]["raw"], runs[0]["guarded"]
    print("  gold scored %d, excluded (type not in the prompt) %d, traps %d" % (
        guarded["gold"], guarded["excluded_gold"], guarded["traps"]))
    for name_ in ("precision", "recall", "f1", "field_accuracy", "all_fields_rate"):
        print("  %-16s raw %.3f  guarded %.3f" % (name_, m[name_ + "_raw"], m[name_]))
    print("  trap hits        raw %d  guarded %d (of %d traps)" % (
        m["trap_hits_raw"], m["trap_hits"], runs[0]["raw"]["traps"]))
    print("  bad quotes raw %d, quotes from another speaker raw %d, invented values raw %d, wrong dates fixed %d" % (
        m["bad_quotes_raw"], m["quotes_from_other_speaker_raw"], m["invented_values_raw"], m["wrong_dates_fixed"]))
    print("  seconds: total %.1f, median per meeting %.1f, max %.1f" % (
        m["seconds_total"], m["seconds_median"], m["seconds_max"]))
    print("  latency over %(calls)d calls: median %(median).1f, p90 %(p90).1f, max %(max).1f" % summary["latency"])
    if peak_memory:
        print("  peak memory of the server: %s" % ", ".join(
            "%s %.1f GB" % (k, v / 1e9) for k, v in sorted(peak_memory.items())))
    for i, r in enumerate(runs, 1):
        g = r["guarded"]
        print("  run%d: tp=%d fp=%d fn=%d traps=%s fields=%s parse_failures=%d cut=%d errors=%d guard=%s" % (
            i, g["tp"], g["fp"], g["fn"], g["traps_hit"],
            dict((k, "%d/%d" % (v[1], v[0])) for k, v in sorted(g["fields"].items())),
            r["parse_failures"], r["cut"], r["errors"], r["guard"]))


def load_answers(directory, meetings):
    answers = {}
    for m in meetings:
        with open(os.path.join(directory, m.id + ".json"), encoding="utf-8") as f:
            answers[m.id] = json.load(f)
    return answers


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--provider", choices=["llama", "claude"])
    parser.add_argument("--url", default="http://127.0.0.1:8091")
    parser.add_argument("--model", default="sonnet")
    parser.add_argument("--claude", default=os.path.expanduser("~/.local/bin/claude"))
    parser.add_argument("--runs", type=int, default=3)
    parser.add_argument("--out")
    parser.add_argument("--tag")
    parser.add_argument("--only", nargs="*")
    parser.add_argument("--rescore")
    parser.add_argument("--prompt", type=prompt.canonical, default="v1",
                        help="v1, v2 or v2 with parts, e.g. v2+fields+days (parts: %s)" % ", ".join(prompt.PARTS))
    parser.add_argument("--schema", action="store_true", help="llama: hold the answer to prompt.schema()")
    parser.add_argument("--thinking", action="store_true", help="llama: let the model reason before the answer")
    parser.add_argument("--max-tokens", type=int, default=3000, help="llama: output limit, reasoning included")
    parser.add_argument("--seed", type=int, help="llama: the sampler's seed (no effect at temperature 0)")
    parser.add_argument("--pad", type=int, default=0, help="neutral lines after every utterance (length test)")
    parser.add_argument("--corpus", choices=sorted(CORPORA), help="spike (default) or holdout; on --rescore the corpus "
                        "stored in the run's summary wins unless this is given")
    parser.add_argument("--server-pid", type=int, help="record the peak memory of this llama-server process")
    args = parser.parse_args()

    if args.rescore:
        with open(os.path.join(args.rescore, "summary.json"), encoding="utf-8") as f:
            stored = json.load(f)
        diff = args.rescore.rstrip("/").endswith("-holdout")
        corpus_name = args.corpus or stored.get("corpus") or ("holdout" if diff else "spike")
    else:
        corpus_name = args.corpus or "spike"
    meetings = load_corpus(corpus_name, args.pad, args.only)
    known = allowed_types(corpus_name)
    if args.rescore:
        base = args.rescore
        run_dirs = sorted(d for d in os.listdir(base) if d.startswith("run"))
        runs = [score_run(meetings, load_answers(os.path.join(base, d), meetings), known) for d in run_dirs]
        summary = summarize(runs)
        tag = os.path.basename(base.rstrip("/"))
        config = stored.get("config")
    else:
        if not args.provider or not args.out:
            parser.error("--provider and --out are required")
        if args.provider == "claude" and (args.schema or args.thinking or "shots" in args.prompt):
            parser.error("--schema, --thinking and the part `shots` are for --provider llama")
        tag = args.tag or ((args.provider if args.provider == "llama" else "claude-" + args.model) + "-" + args.prompt
                           + ("-schema" if args.schema else "") + ("-thinking" if args.thinking else "")
                           + ("-pad%d" % args.pad if args.pad else "")
                           + ("-" + corpus_name if corpus_name != "spike" else ""))
        base = os.path.join(args.out, tag)
        config = {"prompt": args.prompt, "schema": args.schema, "thinking": args.thinking, "seed": args.seed,
                  "max_tokens": args.max_tokens, "pad": args.pad,
                  "server": server_props(args.url) if args.provider == "llama" else None}
        claim_folder(base, dict(config, provider=args.provider, corpus=corpus_name,
                                model=args.model if args.provider == "claude" else None))
        runs = []
        for n in range(1, args.runs + 1):
            directory = os.path.join(base, "run%d" % n)
            os.makedirs(directory, exist_ok=True)
            answers = {}
            for m in meetings:
                path = os.path.join(directory, m.id + ".json")
                if os.path.exists(path):
                    with open(path, encoding="utf-8") as f:
                        answers[m.id] = json.load(f)
                    continue
                if args.provider == "claude":
                    answer = call_claude(args.claude, args.model, *prompt.messages(m, args.prompt))
                else:
                    body = llama_body(prompt.chat(m, args.prompt), args.max_tokens, args.thinking,
                                      prompt.schema(m, args.prompt) if args.schema else None, args.seed)
                    if args.server_pid:
                        with memory.Sampler(lambda: memory.usage(args.server_pid)) as sampler:
                            answer = call_llama(args.url, body)
                        answer["memory"] = sampler.value
                    else:
                        answer = call_llama(args.url, body)
                answer["prompt"] = prompt.version_name(args.prompt)
                answers[m.id] = answer
                with open(path, "w", encoding="utf-8") as f:
                    json.dump(answer, f, ensure_ascii=False, indent=1)
                print("run%d %s %.1fs" % (n, m.id, answer["seconds"]), flush=True)
            runs.append(score_run(meetings, answers, known))
        summary = summarize(runs)
    peak_memory = functools.reduce(memory.peak, [r["memory"] for r in runs], {})
    with open(os.path.join(base, "summary.json"), "w", encoding="utf-8") as f:
        json.dump({"tag": tag, "corpus": corpus_name, "config": config, "summary": summary, "runs": runs}, f, ensure_ascii=False,
                  indent=1, default=list)
    print_summary(tag, runs, summary, corpus_name, peak_memory)


if __name__ == "__main__":
    main()
