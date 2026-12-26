#!/usr/bin/env python3
"""One ticket per session (PreToolUse hook of the flow plugin, on Bash).

When a session that already carries a big context (earlier tickets, a brief, a plan) starts another ticket
(`flow ticket claim N` or `flow ticket branch N`), the command is stopped once: every call for the new ticket
would re-read that context (on long sessions, a third of what they cost). Claude is told to record what later
tickets need and is only in this conversation, then to offer the lead /clear. If the lead says to go on in
this session, the same command runs (the session and ticket are noted in .ticket-drafts/sessions/).

Subagents are not stopped (their context is their own), nor the same ticket again, nor a session under
LIMIT tokens. It never blocks on its own errors. `.flow/config` session.one_ticket=off turns it off.

Hook use: reads the hook JSON on stdin; exit 2 (reason on stderr) stops the command, exit 0 lets it run.
"""
import json
import os
import re
import sys

LIMIT = 100_000  # tokens of context: a fresh session for one ticket starts well below
START = re.compile(r"(?:^|[;&|(]\s*)flow ticket (?:claim|branch) #?(\d+)\b")
WORKED = re.compile(r"flow (?:ticket (?:claim|branch)|review prepare) #?(\d+)\b")
COMMAND = re.compile(r"<command-name>/?flow:(?:implement|spec|approve|answer)</command-name>\s*"
                     r"<command-args>\s*#?(\d+)")

MESSAGE = """flow stopped this command once: this session {what} and carries ~{k}k tokens of context, and every
call for #{n} would re-read them. #{n} costs less in a fresh session and knows as much: its spec, questions,
decisions and the code are on GitHub and in the repo. Before #{n}:
1. Record what later tickets need and is only in this conversation: decisions with
   `flow ticket decide <ticket> "<decision> (why)"`, the lead's instructions that apply beyond one ticket and
   lasting quirks of this project (tools, setup) in its CLAUDE.md.
2. Tell the lead: run /clear, then {step} in the fresh session.
If the lead says to go on in this session instead, run the same command again: it runs then."""


def config(root):
    out = {}
    try:
        with open(os.path.join(root, ".flow", "config"), encoding="utf-8") as f:
            for line in f:
                k, sep, v = line.strip().partition("=")
                if sep:
                    out[k] = v
    except OSError:
        pass
    return out


def text_of(content):
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return " ".join(b.get("text", "") for b in content if isinstance(b, dict) and b.get("type") == "text")
    return ""


def read(path):
    """(tickets the session worked on, its context in tokens at the last response) from its transcript."""
    tickets, context = set(), 0
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            if '"assistant"' not in line and '"user"' not in line:
                continue
            try:
                o = json.loads(line)
            except ValueError:
                continue
            if not isinstance(o, dict) or o.get("isSidechain"):
                continue
            msg = o.get("message") if isinstance(o.get("message"), dict) else {}
            if o.get("type") == "user":
                m = COMMAND.search(text_of(msg.get("content")))
                if m:
                    tickets.add(int(m.group(1)))
                continue
            if o.get("type") != "assistant":
                continue
            u = msg.get("usage")
            if isinstance(u, dict) and msg.get("model") != "<synthetic>":
                context = sum(int(u.get(k) or 0) for k in
                              ("input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"))
            for b in msg.get("content") if isinstance(msg.get("content"), list) else []:
                if not (isinstance(b, dict) and b.get("type") == "tool_use"):
                    continue
                inp = b.get("input") if isinstance(b.get("input"), dict) else {}
                if b.get("name") == "Bash":
                    tickets.update(int(x) for x in WORKED.findall(str(inp.get("command") or "")))
                elif b.get("name") == "Skill" and re.match(r"flow:(implement|spec|approve|answer)$", str(inp.get("skill"))):
                    m = re.match(r"\s*#?(\d+)", str(inp.get("args") or ""))
                    if m:
                        tickets.add(int(m.group(1)))
    return tickets, context


def main():
    try:
        hook = json.load(sys.stdin)
    except ValueError:
        return 0
    if not isinstance(hook, dict) or hook.get("tool_name") != "Bash" or hook.get("agent_id"):
        return 0
    m = START.search(str((hook.get("tool_input") or {}).get("command") or ""))
    path = hook.get("transcript_path")
    if not m or not path:
        return 0
    n = int(m.group(1))
    root = os.environ.get("CLAUDE_PROJECT_DIR") or hook.get("cwd") or os.getcwd()
    if config(root).get("session.one_ticket") == "off":
        return 0
    try:
        tickets, context = read(path)
    except OSError:
        return 0
    if n in tickets or context < LIMIT:
        return 0
    sid = re.sub(r"[^A-Za-z0-9_-]", "", str(hook.get("session_id") or "")) or "session"
    mark = os.path.join(root, ".ticket-drafts", "sessions", sid)
    try:
        with open(mark, encoding="utf-8") as f:
            if str(n) in f.read().split():
                return 0
    except OSError:
        pass
    try:
        os.makedirs(os.path.dirname(mark), exist_ok=True)
        with open(mark, "a", encoding="utf-8") as f:
            f.write(f"{n}\n")
    except OSError:
        return 0  # without the note the command could never run here: let it run
    others = sorted(tickets)
    what = ("already worked on " + ", ".join(f"#{t}" for t in others)) if others else "did other work before"
    step = f"/flow:implement {n}" if "claim" in m.group(0) else f"/flow:spec {n} or /flow:implement {n} (the one it was)"
    print(MESSAGE.format(what=what, k=round(context / 1000), n=n, step=step), file=sys.stderr)
    return 2


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception:  # a nudge, not a guard: never stop work on its own failure
        sys.exit(0)
