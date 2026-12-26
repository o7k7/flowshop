#!/usr/bin/env python3
"""flow usage: token use and API-equivalent cost of this project's Claude Code sessions on this machine.

Reads the transcripts Claude Code keeps in ~/.claude/projects/<project>/ (or $CLAUDE_CONFIG_DIR/projects):
one <session>.jsonl per session, and <session>/subagents/agent-*.jsonl with a .meta.json per subagent.
Read-only, and it prints totals only, never conversation text.

Each run of a flow command (/flow:implement 12, /flow:spec 12, ...) is one row, from the command to the
next flow command in the same session; subagents count for the command that started them. A command without
a ticket of its own (/flow:brief, /flow:next, or none) takes the ticket of its first `flow ticket claim` or
`branch`; when a session goes on to another ticket (claims or branches it), that work is a new row, its
command in parentheses, "(/flow:implement)". A subagent counts for the ticket whose drafts it wrote, else
(outside /flow:implement N, spec, approve and answer) the one it read. Columns:
how it ran (by hand, or by flow loop), the cost of the main session and of each subagent, the images
Claude read (screenshots), and the size of what `flow verify` and `flow ticket show` / `flow ticket context`
printed (thousands of characters; SHOW). Sessions name the plugin versions they ran (the session-start text says them since flow
0.28.0), so `--by version` compares versions; flow loop's runs are those in .ticket-drafts/loop/runs.jsonl.

Cost is at Anthropic's list prices (verified against the totals Claude Code logs). On a Pro or Max plan
nothing is billed, but it is the closest measure of what a ticket takes from the plan's usage limit. Claude
Code's own total is a few percent higher: it also counts calls the transcripts do not record (compaction,
session titles). It saves that total only when a session exits, so the check compares the two up to then.
"""
import argparse
import collections
import datetime
import glob
import json
import os
import re
import sys

# $ per million tokens: input, output, cache read, cache write (5 minutes), cache write (1 hour).
# Current models from Anthropic's price list; cache writes are 1.25x and 2x input.
PRICES = {
    "claude-fable-5-2": (8, 40, 0.20, 10, 16),
    "claude-mythos-5-2": (8, 40, 0.20, 10, 16),
    "claude-opus-5-5": (4, 20, 0.20, 5, 8),
    "claude-sonnet-5-5": (2, 10, 0.10, 2.5, 4),
    "claude-haiku-5-5": (0.10, 0.50, 0.005, 0.125, 0.20),  # cache read: estimate (not on the list)
    # Earlier models, cache reads at 0.1x input
    "claude-fable-5-1": (10, 50, 1.0, 12.5, 20),
    "claude-fable-5": (10, 50, 1.0, 12.5, 20),
    "claude-opus-5": (5, 25, 0.5, 6.25, 10),
    "claude-opus-4": (5, 25, 0.5, 6.25, 10),
    "claude-sonnet-5": (2, 10, 0.2, 2.5, 4),
    "claude-sonnet-4": (3, 15, 0.3, 3.75, 6),
    "claude-haiku-4": (1, 5, 0.1, 1.25, 2),
}
WEB_SEARCH = 0.01  # $ per web search request
HAIKU_LONG = 100_000  # Haiku 5.5 prompts above this many tokens cost 5x


def price_of(model):
    m = re.search(r"claude-[a-z]+-[0-9]+(?:-[0-9]+)?", model or "")
    if not m:
        return None
    mid = m.group(0)
    while mid:
        if mid in PRICES:
            return mid, PRICES[mid]
        mid = mid.rsplit("-", 1)[0] if "-" in mid[7:] else ""
    return None


def cost_of(model, u):
    """API-equivalent $ of one response, or None for a model without a price."""
    found = price_of(model)
    if not found:
        return None
    mid, (p_in, p_out, p_read, p_w5, p_w1) = found
    cc = u.get("cache_creation") or {}
    w5, w1 = cc.get("ephemeral_5m_input_tokens"), cc.get("ephemeral_1h_input_tokens")
    if w5 is None and w1 is None:
        w5, w1 = u.get("cache_creation_input_tokens") or 0, 0
    w5, w1 = w5 or 0, w1 or 0
    tin, tout, tread = u.get("input_tokens") or 0, u.get("output_tokens") or 0, u.get("cache_read_input_tokens") or 0
    k = 1.0
    if mid == "claude-haiku-5-5" and tin + tread + w5 + w1 > HAIKU_LONG:
        k = 5.0
    if u.get("speed") == "fast":
        k *= 2.0
    c = k * (tin * p_in + tout * p_out + tread * p_read + w5 * p_w5 + w1 * p_w1) / 1e6
    return c + ((u.get("server_tool_use") or {}).get("web_search_requests") or 0) * WEB_SEARCH


def short_model(model):
    m = re.search(r"claude-([a-z]+)", model or "")
    return m.group(1) if m else (model or "?")


def entries(path):
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            try:
                yield json.loads(line)
            except ValueError:
                continue


def text_of(content):
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return "".join(b.get("text", "") for b in content if isinstance(b, dict) and b.get("type") == "text")
    return ""


def result_stats(content):
    """(characters of text, number of images) in a tool result."""
    if isinstance(content, str):
        return len(content), 0
    chars = images = 0
    for b in content if isinstance(content, list) else []:
        if not isinstance(b, dict):
            continue
        if b.get("type") == "image":
            images += 1
        elif b.get("type") == "text":
            chars += len(b.get("text", ""))
    return chars, images


VERSIONS_LINE = re.compile(r"^flow plugin versions: (.+)$", re.M)
LOOP_MARK = "unattended run started by flow loop"  # in the system prompt flow loop gives each session
TICKET_ARG = re.compile(r"^\s*#?(\d+)\b")
TICKET_COMMANDS = {"/flow:implement", "/flow:spec", "/flow:approve", "/flow:answer"}  # their argument is a ticket
TICKET_CMD = re.compile(r"flow (?:ticket (?:claim|branch)|review prepare) #?(\d+)")
# A subagent's ticket: the drafts and ticket parts it wrote, else the ones it read (an architect also reads the
# tickets its ticket depends on).
DRAFT = re.compile(r"\.ticket-drafts[/\\](\d+)-")
AGENT_WROTE = re.compile(r"flow (?:ticket (?:claim|branch|section|spec-done|retro|decide|ask)|review prepare) #?(\d+)")
AGENT_READ = re.compile(r"flow ticket (?:show|context) #?(\d+)")


class Run:
    """One flow command run: from the command to the next flow command in the session."""

    def __init__(self, session, start, command, ticket, fixed=False):
        self.session, self.start, self.command, self.ticket = session, start, command, ticket
        self.fixed = fixed  # the ticket is the command's argument (/flow:implement N): its subagents are N's
        self.main = 0.0
        self.main_models = collections.Counter()
        self.agents = []  # (name, model, cost)
        self.images = self.verify = self.show = 0
        self.unpriced = 0
        self.via = "hand"
        self.versions = {}
        self.sidechain = 0.0  # subagents of older Claude Code versions, logged in the session file

    @property
    def cost(self):
        return self.main + sum(c for _, _, c in self.agents)


def new_run(session, ts, command, args):
    m = TICKET_ARG.match(args or "")
    return Run(session, ts, command, int(m.group(1)) if m else None, fixed=bool(m) and command in TICKET_COMMANDS)


def split_run(run, ts, ticket):
    """The rest of a run that went on to another ticket: a new row, its command in parentheses."""
    label = run.command if run.command.startswith("(") else "(" + run.command + ")"
    return Run(run.session, ts, label, ticket)


def agent_ticket(tool_calls):
    """(ticket it wrote for, ticket it read) of a subagent, from its tool calls in order (name, input)."""
    wrote = read = None
    for name, inp in tool_calls:
        path = str(inp.get("file_path") or inp.get("notebook_path") or "")
        cmd = str(inp.get("command") or "") if name == "Bash" else ""
        w = (DRAFT.search(path) if name in ("Write", "Edit", "MultiEdit", "NotebookEdit") else None) or AGENT_WROTE.search(cmd)
        r = (DRAFT.search(path) if name == "Read" else None) or AGENT_READ.search(cmd)
        if w and wrote is None:
            wrote = int(w.group(1))
        if r and read is None:
            read = int(r.group(1))
    return wrote, read


def flow_command(o):
    """("/flow:x", args) when this user entry runs a flow command, else None."""
    t = text_of((o.get("message") or {}).get("content"))
    m = re.search(r"<command-name>/?([\w-]+:[\w-]+)</command-name>", t)
    if not m or not m.group(1).startswith("flow"):
        return None
    a = re.search(r"<command-args>(.*?)</command-args>", t, re.S)
    return "/" + m.group(1), (a.group(1) if a else "")


def add_response(run, o, seen):
    """Adds one assistant response (once per message id) to run.main or returns its cost."""
    m = o.get("message") or {}
    u = m.get("usage")
    if not u or m.get("model") in (None, "<synthetic>"):
        return None
    key = m.get("id") or o.get("requestId") or o.get("uuid")
    if key in seen:
        return None
    seen.add(key)
    c = cost_of(m.get("model"), u)
    if c is None:
        run.unpriced += 1
        return 0.0, m.get("model")
    return c, m.get("model")


def count_result(run, call, content):
    name, inp = call
    chars, images = result_stats(content)
    run.images += images
    if name == "Bash":
        cmd = (inp or {}).get("command", "")
        if "flow verify" in cmd:
            run.verify += chars
        elif "flow ticket show" in cmd or "flow ticket context" in cmd:
            run.show += chars


def read_session(path, loop_sessions=()):
    """Runs of one session file, and (Claude Code's own total, ours for the same part) or None.

    Claude Code saves its total (cost-state) when a session exits, adding up across resumes; a resume that
    does not pick up the total starts a new count (a new startTime): those counts add up. Ours for the same
    part: the responses before the last saved total, and the subagents started before it."""
    sid = os.path.basename(path)[:-6]
    versions, by_loop = {}, sid in loop_sessions
    runs = [Run(sid, None, "(no flow command)", None)]
    calls = {}  # tool_use id -> (name, input, run)
    seen = set()
    counts, spent, last_ts, until = [], 0.0, None, None  # until: (ours, last timestamp) at the last total
    for o in entries(path):
        t = o.get("type")
        if t == "cost-state":
            total = o.get("totalCostUSD")
            if isinstance(total, (int, float)):
                if counts and counts[-1][0] == o.get("startTime"):
                    counts[-1][1] = total
                else:
                    counts.append([o.get("startTime"), total])
                until = (spent, last_ts)
            continue
        if t == "attachment":
            att = o.get("attachment") if isinstance(o.get("attachment"), dict) else {}
            if att.get("type") == "hook_success" and att.get("hookEvent") == "SessionStart":
                for m in VERSIONS_LINE.finditer(str(att.get("content") or "")):
                    versions.update(re.findall(r"([\w-]+) (\d+(?:\.\d+)+)", m.group(1)))
            elif att.get("type") == "prompt_snapshot" and LOOP_MARK in str(att.get("systemPrompt")):
                by_loop = True
            continue
        ts = o.get("timestamp")
        last_ts = ts or last_ts
        if runs[-1].start is None and ts:
            runs[-1].start = ts
        msg = o.get("message") if isinstance(o.get("message"), dict) else {}
        if t == "user":
            fc = flow_command(o)
            if fc:
                runs.append(new_run(sid, ts, *fc))
            for b in msg.get("content") if isinstance(msg.get("content"), list) else []:
                if isinstance(b, dict) and b.get("type") == "tool_result" and b.get("tool_use_id") in calls:
                    name, inp, run = calls[b["tool_use_id"]]
                    count_result(run, (name, inp), b.get("content"))
        elif t == "assistant":
            run = runs[-1]
            got = add_response(run, o, seen)
            if got:
                c, model = got
                spent += c
                if o.get("isSidechain"):
                    run.sidechain += c
                else:
                    run.main += c
                    run.main_models[short_model(model)] += c
            for b in msg.get("content") if isinstance(msg.get("content"), list) else []:
                if not (isinstance(b, dict) and b.get("type") == "tool_use"):
                    continue
                inp = b.get("input") or {}
                if b.get("name") == "Skill" and str(inp.get("skill", "")).startswith("flow"):
                    run = new_run(sid, ts, "/" + inp["skill"], str(inp.get("args", "")))
                    runs.append(run)
                m = TICKET_CMD.search(str(inp.get("command", ""))) if b.get("name") == "Bash" else None
                if m:
                    cur = runs[-1]
                    if cur.ticket is None:
                        cur.ticket = int(m.group(1))
                    elif cur.ticket != int(m.group(1)):
                        runs.append(split_run(cur, ts, int(m.group(1))))
                calls[b.get("id")] = (b.get("name"), inp, runs[-1])
    for r in runs:
        if r.sidechain:
            r.agents.append(("subagents", "?", r.sidechain))
    # Subagents: counted for the run whose tool call started them, else the run going at their start.
    for p in sorted(glob.glob(os.path.join(path[:-6], "subagents", "agent-*.jsonl"))):
        meta = {}
        try:
            with open(p[:-6] + ".meta.json", encoding="utf-8") as f:
                meta = json.load(f)
        except (OSError, ValueError):
            pass
        name = str(meta.get("agentType") or "subagent").replace("flow:", "")
        run, first, sseen, total, models = None, None, set(), 0.0, collections.Counter()
        scalls, done = {}, []
        if meta.get("toolUseId") in calls:
            run = calls[meta["toolUseId"]][2]
        probe = Run(sid, None, "", None)
        for o in entries(p):
            first = first or o.get("timestamp")
            msg = o.get("message") if isinstance(o.get("message"), dict) else {}
            if o.get("type") == "assistant":
                got = add_response(probe, o, sseen)
                if got:
                    total += got[0]
                    models[short_model(got[1])] += got[0]
                for b in msg.get("content") if isinstance(msg.get("content"), list) else []:
                    if isinstance(b, dict) and b.get("type") == "tool_use":
                        scalls[b.get("id")] = (b.get("name"), b.get("input") or {})
                        done.append(scalls[b.get("id")])
            elif o.get("type") == "user":
                for b in msg.get("content") if isinstance(msg.get("content"), list) else []:
                    if isinstance(b, dict) and b.get("type") == "tool_result" and b.get("tool_use_id") in scalls:
                        count_result(probe, scalls[b["tool_use_id"]], b.get("content"))
        if run is None:
            run = runs[0]
            for r in runs:
                if r.start and first and r.start <= first:
                    run = r
        # A subagent for another ticket than its run's (an architect or a ticket's work started from
        # /flow:brief or a plain prompt) counts for that ticket: the one it wrote for, else the one it read,
        # unless its run is a ticket's own command (/flow:spec N reads the tickets N depends on).
        wrote, read = agent_ticket(done)
        n = wrote if wrote is not None else (None if run.fixed else read)
        if n is not None and n != run.ticket:
            label = split_run(run, first, n).command
            for r in runs:
                if r.ticket == n and r.command == label:
                    run = r
            if run.ticket != n:
                run = split_run(run, first or run.start, n)
                runs.append(run)
        if until and until[1] and first and first <= until[1]:
            until = (until[0] + total, until[1])
        model = models.most_common(1)[0][0] if models else "?"
        run.agents.append((name, model, total))
        run.images += probe.images
        run.verify += probe.verify
        run.show += probe.show
        run.unpriced += probe.unpriced
    for r in runs:
        r.versions, r.via = versions, ("loop" if by_loop else "hand")
    logged = (sum(c[1] for c in counts), until[0]) if counts and until else None
    return [r for r in runs if r.cost > 0 or r.command != "(no flow command)"], logged


def slug(path):
    return re.sub(r"[^A-Za-z0-9]", "-", path)


def transcript_dirs(project, base):
    root = os.path.join(base, "projects")
    names = {slug(project), slug(os.path.realpath(project))}
    found = []
    for d in sorted(glob.glob(os.path.join(root, "*"))):
        n = os.path.basename(d)
        if n in names or any(n.startswith(s + "--claude-worktrees-") for s in names):
            found.append(d)
    return found


def loop_sessions(project):
    """Session ids of flow loop's runs in this checkout (.ticket-drafts/loop/runs.jsonl)."""
    found = set()
    for root in {project, os.path.realpath(project)}:
        try:
            with open(os.path.join(root, ".ticket-drafts", "loop", "runs.jsonl"), encoding="utf-8") as f:
                for line in f:
                    try:
                        found.add(json.loads(line).get("session"))
                    except (ValueError, AttributeError):
                        continue
        except OSError:
            pass
    found.discard(None)
    return found


def flow_version(r):
    return ("flow " + r.versions["flow"]) if "flow" in r.versions else "unknown"


def median(xs):
    xs = sorted(xs)
    if not xs:
        return 0.0
    mid = len(xs) // 2
    return xs[mid] if len(xs) % 2 else (xs[mid - 1] + xs[mid]) / 2


def day(ts):
    return (ts or "")[:10]


def money(c):
    return f"${c:,.2f}"


def k(chars):
    return f"{chars / 1000:.1f}k" if chars else "-"


def agents_text(agents):
    by = collections.OrderedDict()
    for name, model, c in agents:
        key = f"{name}({model})"
        n, t = by.get(key, (0, 0.0))
        by[key] = (n + 1, t + c)
    return ", ".join(f"{key}{' x' + str(n) if n > 1 else ''} {money(t)}" for key, (n, t) in by.items()) or "-"


class Parser(argparse.ArgumentParser):
    """A mistyped option fails with the usage and exit 1, like the other flow commands (argparse: exit 2)."""

    def error(self, message):
        self.print_usage(sys.stderr)
        print(f"flow usage: {message}", file=sys.stderr)
        sys.exit(1)


def main():
    ap = Parser(prog="flow usage", description=__doc__.split("\n\n")[0], allow_abbrev=False)
    ap.add_argument("--project", default=os.getcwd())
    ap.add_argument("--dir", action="append", help="transcript folder(s) to read instead of the project's")
    ap.add_argument("--since", help="only runs from this date (YYYY-MM-DD)")
    ap.add_argument("--days", type=int, help="only runs from the last N days")
    ap.add_argument("--ticket", type=int, help="only this ticket")
    ap.add_argument("--via", choices=["loop", "hand"], help="only runs by flow loop, or only runs by hand")
    ap.add_argument("--by", choices=["run", "ticket", "session", "version"], default="run")
    ap.add_argument("--json", action="store_true")
    a = ap.parse_args()

    base = os.environ.get("CLAUDE_CONFIG_DIR") or os.path.join(os.path.expanduser("~"), ".claude")
    dirs = a.dir or transcript_dirs(a.project, base)
    if not dirs:
        print(f"No Claude Code transcripts for {a.project} in {os.path.join(base, 'projects')} "
              "(Claude Code keeps them about 30 days; --dir names a folder).", file=sys.stderr)
        return 3
    since = a.since
    if a.days is not None:
        since = (datetime.date.today() - datetime.timedelta(days=a.days)).isoformat()

    runs, sessions = [], []
    looped = loop_sessions(a.project)
    for d in dirs:
        for p in sorted(glob.glob(os.path.join(d, "*.jsonl"))):
            rs, logged = read_session(p, looped)
            rs = [r for r in rs if (not since or day(r.start) >= since) and (a.ticket is None or r.ticket == a.ticket)
                  and (a.via is None or r.via == a.via)]
            if rs:
                runs += rs
                sessions.append((os.path.basename(p)[:-6], min(day(r.start) for r in rs), sum(r.cost for r in rs), logged,
                                 flow_version(rs[0]), rs[0].via))
    runs.sort(key=lambda r: r.start or "")

    if a.json:
        print(json.dumps([{
            "session": r.session, "start": r.start, "command": r.command, "ticket": r.ticket,
            "via": r.via, "versions": r.versions,
            "cost": round(r.cost, 4), "main": round(r.main, 4), "main_models": dict(r.main_models),
            "agents": [{"name": n, "model": m, "cost": round(c, 4)} for n, m, c in r.agents],
            "images": r.images, "verify_chars": r.verify, "show_chars": r.show} for r in runs], indent=1))
        return 0
    if not runs:
        print("No runs in this range.")
        return 0

    if a.by == "session":
        print(f"{'SESSION':<10} {'DATE':<10} {'VIA':<4} {'VERSION':<12} {'COST':>10} {'CLAUDE CODE':>12}")
        for sid, d, c, logged, ver, via in sorted(sessions, key=lambda s: s[1]):
            print(f"{sid[:8]:<10} {d:<10} {via:<4} {ver:<12} {money(c):>10} "
                  f"{money(logged[0]) if logged is not None else '-':>12}")
        print("CLAUDE CODE: its own total as it last saved it (when the session exited); - when it never did.")
    elif a.by == "version":
        groups = collections.OrderedDict()
        for r in runs:
            groups.setdefault(flow_version(r), []).append(r)
        print(f"{'VERSION':<12} {'TICKETS':>7} {'RUNS':>5} {'LOOP':>5} {'COST':>10} {'PER TICKET':>11} "
              f"{'MAIN':>10} {'IMAGES':>6} {'VERIFY':>7} {'SHOW':>6}")
        for ver, rs in groups.items():
            per = collections.defaultdict(float)
            for r in rs:
                if r.ticket is not None:
                    per[r.ticket] += r.cost
            print(f"{ver:<12} {len(per):>7} {len(rs):>5} {sum(r.via == 'loop' for r in rs):>5} "
                  f"{money(sum(r.cost for r in rs)):>10} {money(median(per.values())):>11} "
                  f"{money(sum(r.main for r in rs)):>10} {sum(r.images for r in rs):>6} "
                  f"{k(sum(r.verify for r in rs)):>7} {k(sum(r.show for r in rs)):>6}")
        print("PER TICKET is the median of the tickets' totals in that version.")
    elif a.by == "ticket":
        groups = collections.OrderedDict()
        for r in runs:
            groups.setdefault(r.ticket, []).append(r)
        print(f"{'TICKET':<7} {'COST':>9} {'MAIN':>9} {'IMAGES':>6} {'VERIFY':>7} {'SHOW':>6}  RUNS / SUBAGENTS")
        for t, rs in sorted(groups.items(), key=lambda g: (g[0] is None, g[0] or 0)):
            cmds = collections.Counter(r.command.replace("/flow:", "") for r in rs)
            print(f"{('#' + str(t)) if t is not None else '-':<7} {money(sum(r.cost for r in rs)):>9} "
                  f"{money(sum(r.main for r in rs)):>9} {sum(r.images for r in rs):>6} "
                  f"{k(sum(r.verify for r in rs)):>7} {k(sum(r.show for r in rs)):>6}  "
                  f"{', '.join(f'{c} x{n}' if n > 1 else c for c, n in cmds.items())}; "
                  f"{agents_text([x for r in rs for x in r.agents])}")
    else:
        print(f"{'DATE':<10} {'COMMAND':<18} {'TICKET':<6} {'VIA':<4} {'COST':>9} {'MAIN':>15} {'IMAGES':>6} {'VERIFY':>7} {'SHOW':>6}  SUBAGENTS")
        for r in runs:
            mm = "+".join(m for m, _ in r.main_models.most_common()) or "-"
            print(f"{day(r.start):<10} {r.command[:18]:<18} {('#' + str(r.ticket)) if r.ticket else '-':<6} {r.via:<4} "
                  f"{money(r.cost):>9} {money(r.main) + ' ' + mm:>15} {r.images:>6} {k(r.verify):>7} {k(r.show):>6}  "
                  f"{agents_text(r.agents)}")
    total = sum(r.cost for r in runs)
    logged = [s for s in sessions if s[3] is not None]
    print(f"\nTotal {money(total)} in {len(runs)} run(s), {len(sessions)} session(s): API-equivalent cost at list "
          "prices (not billed on Pro/Max; it tracks the usage limit).")
    if logged and not (since or a.ticket is not None or a.via):
        theirs, ours = sum(s[3][0] for s in logged), sum(s[3][1] for s in logged)
        if theirs > 0:
            gap = (theirs - ours) / theirs
            if gap >= 0:
                print(f"Check: Claude Code's own total for the same calls is {money(theirs)}, {gap:.0%} more than "
                      f"flow usage counts there ({money(ours)}): it also counts calls the transcripts do not record "
                      "(compaction, session titles).")
            else:
                print(f"Check: Claude Code's own total for the same calls is {money(theirs)}, {-gap:.0%} less than "
                      f"flow usage counts there ({money(ours)}).")
        left = total - ours
        unsaved = sum(1 for s in sessions if s[3] is None)
        if left >= 0.01:
            print(f"Not in the check: {money(left)} that Claude Code has not saved a total for (it saves it when a "
                  f"session exits: sessions still open, closed without exiting or cut off by a reboot"
                  f"{f'; {unsaved} session(s) never saved one' if unsaved else ''}).")
    unpriced = sum(r.unpriced for r in runs)
    if unpriced:
        print(f"{unpriced} response(s) from models without a price here were counted as $0.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
