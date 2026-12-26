#!/usr/bin/env python3
"""Production guard of flow-supabase (PreToolUse hook for Bash and Supabase MCP tools).

Blocks commands that change a hosted (production) Supabase project: migrations pushed or repaired
remotely, SQL run on the linked database, config push, edge function deploys, secrets, storage writes,
project and account changes, psql against the hosted database, writes to the Management API, the write
tools of a Supabase MCP server, and the project's own wrappers listed in .flow/config as
`supabase.guard=<command prefix>` (e.g. `supabase.guard=make db-push`).
Local work stays allowed: --local, a localhost --db-url, --dry-run, read-only queries, start/stop/status.
The hosted project is targeted by --linked, --remote[=<ref|branch|url>] (CLI 3.x), --project-ref or a remote --db-url.

Hook use: reads the hook JSON on stdin; exit 2 (reason on stderr) blocks, exit 0 allows.
Test use: guard.py --check "<command>" [--cwd <dir>] prints the reason and exits 2 when it would block.
"""
import json
import os
import re
import shlex
import sys

GLOBAL_WITH_VALUE = {"--workdir", "--profile", "--output", "-o", "--log-level", "--output-format",
                     "--network-id", "--dns-resolver", "--agent", "--completions"}
WRAPPERS = {"sudo", "time", "nohup", "env", "command", "exec", "nice", "npx", "bunx", "dlx", "pnpx"}
RUNNERS = {"pnpm", "yarn", "npm"}  # pnpm exec supabase / yarn supabase / npm exec supabase
LOCAL = re.compile(r"(localhost|127\.0\.0\.1|\[::1\]|0\.0\.0\.0|host\.docker\.internal)")
ACCOUNT_CHANGES = {
    "backups": {"restore"}, "branches": {"create", "delete", "update", "pause", "unpause", "disable"},
    "domains": {"create", "activate", "delete", "reverify"}, "encryption": {"update-root-key"},
    "network-bans": {"remove"}, "network-restrictions": {"update"}, "ssl-enforcement": {"update"},
    "postgres-config": {"update", "delete"}, "vanity-subdomains": {"activate", "delete"},
    "sso": {"add", "remove", "update"}, "projects": {"create", "delete"}, "orgs": {"create"},
}
MCP_READ = re.compile(r"(^|_)(list|get|search|generate|fetch|read|describe)_|_docs$|(^|_)(list|get)$")

MESSAGE = """flow-supabase blocked this command: {reason}.
Only a person changes production. Do not retry, rephrase or work around this (no other tools, wrappers or
scripts). Tell the dev the exact command, what it changes and why it is needed; they review it and run it
in their own terminal. To try it safely first: the local stack (--local, supabase db reset, flow verify test)."""


def has(args, flag):
    return any(a == flag or a.startswith(flag + "=") for a in args)


def value(args, flag):
    for i, a in enumerate(args):
        if a == flag and i + 1 < len(args):
            return args[i + 1]
        if a.startswith(flag + "="):
            return a.split("=", 1)[1]
    return None


def local_target(args):
    if has(args, "--local"):
        return True
    url = value(args, "--db-url")
    return url is not None and bool(LOCAL.search(url))


def remote_flagged(args):
    """--linked; CLI 3.x's --remote and --remote=<ref|branch|url> (the hosted project, where db query, db reset,
    migration up and test db default to the local stack); the deprecated --project-ref <ref>; a --db-url that
    is not this machine; or a target hidden in a variable ($TARGET) without an explicit --local: the variable
    may hold --linked, so it counts as production."""
    url = value(args, "--db-url")
    hidden = any("$" in a for a in args) and not local_target(args)
    return (any(has(args, f) for f in ("--linked", "--remote", "--project-ref"))
            or (url is not None and not LOCAL.search(url)) or hidden)


def supabase_reason(args):
    words, i = [], 0
    while i < len(args) and len(words) < 2:
        a = args[i]
        if a in GLOBAL_WITH_VALUE:
            i += 2
            continue
        if not a.startswith("-"):
            words.append(a)
        i += 1
    if not words:
        return None
    group, cmd = words[0], (words[1] if len(words) > 1 else "")
    if group == "db":
        if cmd == "push" and not has(args, "--dry-run") and not local_target(args):
            return "`supabase db push` applies migrations to the linked (production) database"
        if cmd == "reset" and remote_flagged(args):
            return "`supabase db reset` against the linked database wipes production data"
        if cmd == "query" and remote_flagged(args) and not has(args, "--read-only"):
            return "`supabase db query` runs SQL on the production database (only --read-only is allowed)"
    if group == "config" and cmd == "push":
        return "`supabase config push` replaces production auth and API settings with the local config.toml"
    if group in ("migration", "migrations"):
        if cmd == "repair" and not local_target(args):
            return "`supabase migration repair` rewrites the production migration history"
        if cmd in ("up", "down", "squash") and remote_flagged(args):
            return f"`supabase migration {cmd}` against the linked database changes production"
    if group == "functions" and cmd in ("deploy", "delete"):
        return f"`supabase functions {cmd}` changes production edge functions"
    if group == "secrets" and cmd in ("set", "unset"):
        return f"`supabase secrets {cmd}` changes production secrets"
    if group == "storage" and cmd in ("cp", "mv", "rm") and not has(args, "--local"):
        return f"`supabase storage {cmd}` changes production storage"
    if group == "seed" and remote_flagged(args):
        return "`supabase seed` against the linked project writes to production"
    if group == "test" and remote_flagged(args):
        return "`supabase test` against the linked database runs on production"
    if group == "bootstrap":
        return "`supabase bootstrap` creates a hosted project"
    if cmd in ACCOUNT_CHANGES.get(group, ()):
        return f"`supabase {group} {cmd}` changes the Supabase account or project"
    return None


def protect_newlines(cmd):
    """Turns newlines outside quotes into ';' so each line is its own command."""
    out, quote, esc = [], None, False
    for ch in cmd:
        if esc:
            out.append(ch)
            esc = False
            continue
        if ch == "\\" and quote != "'":
            esc = True
        elif quote:
            if ch == quote:
                quote = None
        elif ch in "'\"":
            quote = ch
        elif ch == "\n":
            ch = ";"
        out.append(ch)
    return "".join(out)


def segments(cmd):
    lex = shlex.shlex(protect_newlines(cmd), posix=True, punctuation_chars=";&|()<>")
    lex.whitespace_split = True
    lex.commenters = ""
    seg = []
    for tok in lex:
        if tok and set(tok) <= set(";&|()<>"):
            if seg:
                yield seg
            seg = []
        else:
            seg.append(tok)
    if seg:
        yield seg


def command_word(seg):
    """(index of the command word, its name) after env assignments and wrappers like sudo or npx."""
    i = 0
    while i < len(seg):
        t = seg[i]
        base = os.path.basename(t)
        if re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", t) or t.startswith("-"):
            i += 1
        elif base in WRAPPERS:
            i += 1
        elif base in RUNNERS and i + 1 < len(seg) and seg[i + 1] in ("exec", "dlx", "x", "run"):
            i += 2
        elif base in RUNNERS and i + 1 < len(seg) and seg[i + 1].startswith("supabase"):
            i += 1
        else:
            return i, base
    return None, ""


def normalize(words):
    s = " ".join(words).strip()
    s = re.sub(r"^(bash|sh|zsh)\s+", "", s)
    return re.sub(r"^\./", "", s)


def check(cmd, prefixes, depth=0, anywhere=False):
    """The reason cmd changes production, or None. anywhere=True (script scans) also looks at supabase
    commands behind wrapper functions, e.g. `run supabase projects create`."""
    if depth > 3:
        return None
    try:
        segs = list(segments(cmd))
    except ValueError:  # unbalanced quotes: fall back to a plain search
        if re.search(r"supabase\s+(db\s+push|config\s+push|functions\s+deploy|secrets\s+(un)?set)", cmd):
            return "a production Supabase command (could not parse the command line)"
        return None
    for seg in segs:
        i, word = command_word(seg)
        if i is None:
            continue
        rest = seg[i + 1:]
        plain = normalize([t for t in seg if not re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", t)])
        for p in prefixes:
            if plain == p or plain.startswith(p + " "):
                return f"`{p}` is listed in .flow/config as a production command (supabase.guard)"
        if word == "supabase" or word.startswith("supabase@"):
            reason = supabase_reason(rest)
            if reason:
                return reason
        elif anywhere and "supabase" in [os.path.basename(t) for t in rest]:
            k = [os.path.basename(t) for t in rest].index("supabase")
            reason = supabase_reason(rest[k + 1:])
            if reason:
                return reason
        elif word in ("bash", "sh", "zsh") and "-c" in rest:
            k = rest.index("-c")
            if k + 1 < len(rest):
                reason = check(rest[k + 1], prefixes, depth + 1)
                if reason:
                    return reason
        elif word == "eval":
            reason = check(" ".join(rest), prefixes, depth + 1)
            if reason:
                return reason
        elif word in ("psql", "pg_restore", "pgcli") and any(re.search(r"supabase\.(co|com)", t) for t in rest):
            return f"`{word}` against the hosted Supabase database"
        elif word in ("curl", "wget", "http", "xh") and any("api.supabase.com" in t for t in rest):
            method = (value(rest, "-X") or value(rest, "--request") or "").upper()
            writes = method in ("POST", "PUT", "PATCH", "DELETE") or any(
                has(rest, f) for f in ("-d", "--data", "--data-raw", "--data-binary", "--json", "-F", "--form"))
            if writes:
                return "a write to the Supabase Management API"
    return None


def project_prefixes(cwd):
    d = os.path.abspath(cwd or ".")
    while True:
        cfg = os.path.join(d, ".flow", "config")
        if os.path.isfile(cfg):
            out = []
            for line in open(cfg, encoding="utf-8", errors="replace"):
                line = line.strip()
                if line.startswith("supabase.guard="):
                    p = normalize(line.split("=", 1)[1].split())
                    if p:
                        out.append(p)
            return out
        parent = os.path.dirname(d)
        if parent == d:
            return []
        d = parent


def scan(root):
    """Project wrappers that run production commands: Makefile targets, shell script subcommands (case
    branches) and package.json scripts. Returns [(guard prefix, reason)]."""
    found, script_hits = [], {}
    root = os.path.abspath(root)
    skip = {".git", "node_modules", "build", ".dart_tool", "ios", "android", ".godot", "Library"}
    for d, dirs, files in os.walk(root):
        dirs[:] = [x for x in dirs if x not in skip and not x.startswith(".")]
        for f in files:
            if not f.endswith(".sh"):
                continue
            path = os.path.join(d, f)
            rel = os.path.relpath(path, root)
            labels = []
            text = open(path, encoding="utf-8", errors="replace").read().replace("\\\n", " ")
            for line in text.splitlines():
                m = re.match(r"^\s*([A-Za-z0-9_|-]+)\)\s*", line)
                if m and not line.strip().startswith("#"):
                    labels = [x for x in m.group(1).split("|") if x and x != "*"]
                    line = line[m.end():]
                elif re.match(r"^\s*;;\s*$", line) or re.match(r"^\s*esac\b", line):
                    labels = []
                    continue
                if line.strip().startswith("#"):
                    continue
                reason = check(line, [], anywhere=True)
                if reason:
                    for p in ([f"{rel} {x}" for x in labels] or [rel]):
                        script_hits.setdefault(p, reason)
    found.extend(script_hits.items())

    def via_scripts(text):
        t = normalize(text.split())
        for p, reason in script_hits.items():
            if re.search(r"(^|[\s/;&])\.?/?" + re.escape(p) + r"(\s|$)", t):
                return f"runs {p}: {reason}"
        return None

    mk = os.path.join(root, "Makefile")
    if os.path.isfile(mk):
        target, recipe = None, []
        lines = open(mk, encoding="utf-8", errors="replace").read().replace("\\\n", " ").splitlines()
        for line in lines + ["END:"]:
            m = re.match(r"^([A-Za-z0-9_.-]+)\s*:(?!=)", line)
            if m:
                if target:
                    for r in recipe:
                        reason = check(r.replace("$$", "$"), []) or via_scripts(r)
                        if reason:
                            found.append((f"make {target}", reason))
                            break
                target, recipe = m.group(1), []
            elif line.startswith("\t") and target:
                recipe.append(line.strip().lstrip("@-"))
    pj = os.path.join(root, "package.json")
    if os.path.isfile(pj):
        try:
            scripts = json.load(open(pj)).get("scripts", {})
        except ValueError:
            scripts = {}
        for name, cmd in scripts.items():
            reason = check(cmd, []) or via_scripts(cmd)
            if reason:
                found.append((f"npm run {name}", reason))
    return found


def mcp_reason(tool):
    if "supabase" not in tool.lower() or not tool.startswith("mcp__"):
        return None
    action = tool.split("__")[-1].lower()
    if MCP_READ.search(action):
        return None
    return f"the Supabase MCP tool {action} can change the hosted project"


def main():
    if len(sys.argv) >= 2 and sys.argv[1] == "--scan":
        for prefix, reason in scan(sys.argv[2] if len(sys.argv) > 2 else "."):
            print(f"{prefix}\t{reason}")
        sys.exit(0)
    if len(sys.argv) >= 3 and sys.argv[1] == "--check":
        cwd = sys.argv[4] if len(sys.argv) >= 5 and sys.argv[3] == "--cwd" else os.getcwd()
        reason = check(sys.argv[2], project_prefixes(cwd))
        if reason:
            print(reason)
            sys.exit(2)
        sys.exit(0)
    try:
        data = json.load(sys.stdin)
    except (ValueError, OSError):
        sys.exit(0)
    tool = data.get("tool_name") or ""
    if tool == "Bash":
        cmd = (data.get("tool_input") or {}).get("command") or ""
        cwd = os.environ.get("CLAUDE_PROJECT_DIR") or data.get("cwd") or os.getcwd()
        reason = check(cmd, project_prefixes(cwd))
    else:
        reason = mcp_reason(tool)
    if reason:
        print(MESSAGE.format(reason=reason), file=sys.stderr)
        sys.exit(2)
    sys.exit(0)


if __name__ == "__main__":
    main()
