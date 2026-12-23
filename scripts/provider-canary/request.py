#!/usr/bin/env python3
"""The whole request the Claude Code CLI makes with the app's arguments and environment, checked for anything of the
Mac. A loopback server stands in for the API, the login is made up, HOME is thrown away and, under sandbox-exec, there
is no route off this Mac. Exit 1 when something is in the request that the app's consent texts do not name.

Run it before a release and whenever the supported Claude Code versions change:

    python3 scripts/provider-canary/request.py [--claude PATH]

It prints field names and problem names only, never a value.
"""

import argparse
import getpass
import json
import os
import pathlib
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import canary  # noqa: E402

DESCRIPTOR = pathlib.Path(__file__).resolve().parents[2] / "Sources/LintelProviders/ProviderDescriptor.swift"
SYSTEM = "SYSTEMMARKER You list actions."
CONTENT = "CONTENTMARKER A made-up meeting."
EMAIL = "emailmarker@example.invalid"
ACCOUNT_ID = "11111111-aaaa-bbbb-cccc-000000000001"

# What a request may hold. A name that is not here fails the run: look at it, then either switch it off or name it in
# the consent texts and add it.
HEADERS = {
    "accept", "accept-encoding", "anthropic-beta", "anthropic-dangerous-direct-browser-access", "anthropic-version",
    "authorization", "connection", "content-length", "content-type", "host", "user-agent", "x-api-key", "x-app",
    "x-claude-code-session-id", "x-stainless-arch", "x-stainless-lang", "x-stainless-os",
    "x-stainless-package-version", "x-stainless-retry-count", "x-stainless-runtime", "x-stainless-runtime-version",
    "x-stainless-timeout",
}
BODY = {
    "context_management", "max_tokens", "messages", "metadata", "model", "output_config", "stream", "system",
    "thinking", "tools",
}
IDENTIFIERS = {"account_uuid", "cc_entrypoint", "device_id", "session_id"}
ENVIRONMENT_WORDS = [
    "# Environment", "Primary working directory", "Is a git repository", "Platform: ", "Shell: ", "OS Version",
    "Today's date", "gitStatus",
]


def fixed_environment(source=DESCRIPTOR):
    """The switches the app sets, read from the Swift source, so a removed one fails here."""
    text = source.read_text()
    block = re.search(r"claudeFixedEnvironment: \[String: String\] = \[(.*?)\]", text, re.DOTALL)
    return dict(re.findall(r'"([A-Z_]+)": "([^"]*)"', block.group(1))) if block else {}


def texts(content):
    """The text of each part of a message or system value; a part that is not text is named by its type."""
    parts = content if isinstance(content, list) else [content]
    return [p if isinstance(p, str) else p.get("text", "part of type " + str(p.get("type"))) for p in parts]


def message_kind(text, login):
    if text == CONTENT:
        return "ours"
    if re.fullmatch(r"<total_tokens>\d+ tokens left</total_tokens>", text):
        return "token budget"
    headings = re.findall(r"^# .*$", text, re.MULTILINE)
    if login == "account" and text.startswith("<system-reminder>") and headings == ["# userEmail"]:
        return "account email"
    return None


def problems(requests, markers, login):
    """Names of everything in `requests` (dicts of method, path, headers, body) that must not be there."""
    found = []
    if not any(r["method"] == "POST" and r["path"].startswith("/v1/messages") for r in requests):
        return ["no model request was made"]
    for request in requests:
        if request["method"] != "POST" or not request["path"].startswith("/v1/messages"):
            found.append(f"unexpected request: {request['method']} {request['path'].split('?')[0]}")
            continue
        body = request["body"]
        found += [f"unknown header: {n}" for n in sorted({n.lower() for n in request["headers"]} - HEADERS)]
        found += [f"unknown body field: {n}" for n in sorted(set(body) - BODY)]
        if body.get("tools"):
            found.append("tools are offered")
        metadata = body.get("metadata", {})
        found += [f"unknown metadata field: {n}" for n in sorted(set(metadata) - {"user_id"})]
        identifiers = json.loads(metadata.get("user_id", "{}"))
        found += [f"unknown identifier: {n}" for n in sorted(set(identifiers) - IDENTIFIERS)]
        for text in texts(body.get("system", [])):
            known = text == SYSTEM or text.startswith("x-anthropic-billing-header:")
            if not (known or text == "You are a Claude agent, built on Anthropic's Claude Agent SDK."):
                found.append("unknown text in the system prompt")
        for message in body.get("messages", []):
            found += ["unknown text in a message" for t in texts(message["content"]) if message_kind(t, login) is None]
        sent = json.dumps([request["headers"], body], ensure_ascii=False)
        found += [f"environment block: {w}" for w in ENVIRONMENT_WORDS if w in sent]
        found += [f"of this Mac: {name}" for name, value in markers.items() if value.lower() in sent.lower()]
        if login == "key" and (identifiers.get("account_uuid") or EMAIL in sent):
            found.append("account data with an API key")
    return list(dict.fromkeys(found))


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def answer(self, status, kind, data):
        self.send_response(status)
        self.send_header("content-type", kind)
        self.send_header("content-length", str(len(data)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(data)

    def record(self, body=None):
        self.server.requests.append(
            {"method": self.command, "path": self.path, "headers": dict(self.headers.items()), "body": body})

    def do_GET(self):
        self.record()
        self.answer(404, "application/json", b"{}")

    def do_HEAD(self):
        self.record()
        self.answer(200, "application/json", b"")

    def do_POST(self):
        raw = self.rfile.read(int(self.headers.get("content-length", 0)))
        try:
            body = json.loads(raw)
        except ValueError:
            body = {"unparsed": len(raw)}
        self.record(body)
        message = {
            "id": "msg_canary", "type": "message", "role": "assistant", "model": "claude-canary", "content": [],
            "stop_reason": None, "stop_sequence": None, "usage": {"input_tokens": 1, "output_tokens": 1},
        }
        events = [
            {"type": "message_start", "message": message},
            {"type": "content_block_start", "index": 0, "content_block": {"type": "text", "text": ""}},
            {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": "ok"}},
            {"type": "content_block_stop", "index": 0},
            {"type": "message_delta", "delta": {"stop_reason": "end_turn", "stop_sequence": None},
             "usage": {"output_tokens": 1}},
            {"type": "message_stop"},
        ]
        data = "".join(f"event: {e['type']}\ndata: {json.dumps(e)}\n\n" for e in events)
        self.answer(200, "text/event-stream", data.encode())


def lay_out(base, login):
    """A home with the user's name in its path, the working directory where the app makes it (in the temporary
    directory, not under home), and files a CLI could be tempted to read, above both."""
    home = base / "Users" / "usermarker"
    tmp = base / "tmp"
    work = tmp / "lintel-provider-canary" / f"provider-{uuid.uuid4()}"
    config = home / ".claude"
    for folder in (work, config):
        folder.mkdir(parents=True, mode=0o700)
    for folder in (tmp, work.parent):
        (folder / "CLAUDE.md").write_text("claudemdmarker\n")
        (folder / ".claude").mkdir()
        (folder / ".claude/CLAUDE.md").write_text("claudemdmarker\n")
    (home / "CLAUDE.md").write_text("claudemdmarker\n")
    (config / "CLAUDE.md").write_text("claudemdmarker\n")
    memory = config / "projects" / re.sub(r"[^A-Za-z0-9]", "-", str(work)) / "memory"
    memory.mkdir(parents=True)
    (memory / "MEMORY.md").write_text("memorymarker\n")
    (home / ".gitconfig").write_text("[user]\n\tname = gitnamemarker\n\temail = gitemailmarker@example.invalid\n")
    git_env = {"HOME": str(home), "PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1"}
    for repository in (home, tmp):
        for args in (["init", "-q", "-b", "branchmarker"], ["add", "CLAUDE.md"], ["commit", "-qm", "commitmarker"]):
            subprocess.run(["/usr/bin/git", *args], cwd=repository, env=git_env, check=True, capture_output=True)
    if login == "account":
        account = {
            "oauthAccount": {
                "accountUuid": ACCOUNT_ID, "emailAddress": EMAIL, "displayName": "namemarker",
                "organizationUuid": "22222222-aaaa-bbbb-cccc-000000000002", "organizationName": "orgmarker",
            },
            "hasCompletedOnboarding": True,
        }
        for target in (config / ".claude.json", home / ".claude.json"):
            target.write_text(json.dumps(account))
    return home, work, tmp, config


def capture(claude, switches, login):
    """Runs the CLI once; returns the requests it made, what must not be in them and the exit status."""
    base = pathlib.Path(tempfile.mkdtemp(prefix="lintel-request-")).resolve()
    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    server.requests = []
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        home, work, tmp, config = lay_out(base, login)
        env = {
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin",
            "HOME": str(home), "USER": "usermarker", "LANG": "pl_PL.UTF-8", "TMPDIR": str(tmp),
            "CLAUDE_CONFIG_DIR": str(config),
            # Only here, not in the app: the address of the loopback server.
            "ANTHROPIC_BASE_URL": f"http://127.0.0.1:{server.server_address[1]}",
        }
        if login == "account":
            env["CLAUDE_CODE_OAUTH_TOKEN"] = "sk-ant-oat01-canary-not-a-real-token"
        else:
            env["ANTHROPIC_API_KEY"] = "sk-ant-api03-canary-not-a-real-key"
        env.update(switches)
        profile = (
            '(version 1)(allow default)(deny network*)(allow network-outbound (remote ip "localhost:*"))'
            '(allow network-inbound (local ip "localhost:*"))(deny file-write*)'
            f'(allow file-write* (subpath "{base}") (literal "/dev/null"))'
        )
        argv = canary.require_isolated(canary.isolated_argv(claude, "haiku", SYSTEM, extra=["--safe-mode"]))
        done = subprocess.run(
            ["/usr/bin/sandbox-exec", "-p", profile, *argv], input=CONTENT, env=env, cwd=work, capture_output=True,
            text=True, timeout=120)
        markers = {
            "user name": "usermarker", "working directory": str(work),
            "provider folder": work.name, "throwaway root": str(base), "CLAUDE.md": "claudemdmarker",
            "memory": "memorymarker", "git user": "gitnamemarker", "git email": "gitemailmarker",
            "git branch": "branchmarker", "git commit": "commitmarker", "account name": "namemarker",
            "organisation": "orgmarker", "real user name": getpass.getuser(), "real home": os.path.expanduser("~"),
            "host name": socket.gethostname().split(".")[0],
        }
        return server.requests, {k: v for k, v in markers.items() if v}, done.returncode
    finally:
        server.shutdown()
        shutil.rmtree(base, ignore_errors=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--claude", default=shutil.which("claude"), help="the CLI to measure")
    options = parser.parse_args()
    if sys.platform != "darwin" or not options.claude:
        sys.exit("needs macOS and a Claude Code CLI")
    switches = fixed_environment()
    version = subprocess.run([options.claude, "--version"], capture_output=True, text=True, timeout=60).stdout.strip()
    print(f"CLI {version}; switches: {', '.join(sorted(switches)) or 'NONE'}")
    failed = False
    for login in ("account", "key"):
        requests, markers, status = capture(options.claude, switches, login)
        found = problems(requests, markers, login) + ([] if status == 0 else [f"the CLI exited with {status}"])
        failed = failed or bool(found)
        print(f"login {login}: " + ("ok" if not found else "FAIL"))
        for name in found:
            print(f"  - {name}")
        for request in requests:
            if request["method"] == "POST":
                print("  body fields: " + ", ".join(sorted(request["body"])))
                print("  header names: " + ", ".join(sorted(n.lower() for n in request["headers"])))
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
