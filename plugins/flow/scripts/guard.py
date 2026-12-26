#!/usr/bin/env python3
"""Project guard of the flow plugin (PreToolUse hook on Bash): blocks the commands a project lists in
.flow/config as `guard=<command prefix>` - releases, store uploads, secrets, anything that reaches users or
production and must be run by a person. Stack plugins add their own guards (e.g. flow-supabase).

A guard matches the commands being run, not text that mentions them:
- each simple command of the line (after `;`, `&&`, `|`, inside `$(...)`, backticks, `bash -c`, `eval`) is
  compared from its start, after env assignments and wrappers (sudo, env, npx, timeout...);
- an interpreter's script counts as the command too: `node scripts/x.mjs` and `bash scripts/x.sh` match
  a `scripts/x.mjs` / `scripts/x.sh` guard, and a `node scripts/x.mjs` guard matches `scripts/x.mjs`;
- paths are compared in their project-relative form: `./x`, `/abs/project/x`, `$PWD/x`, `~/...` and paths
  after a `cd` all match;
- here-document bodies (commit messages, notes) and quoted arguments are data: `git add scripts/x.mjs`,
  `git commit -m "... scripts/x.mjs ..."` and `flow ticket log 3 "ran scripts/x.mjs"` run nothing guarded.

Hook use: reads the hook JSON on stdin; exit 2 (reason on stderr) blocks, exit 0 allows.
Test use: guard.py --check "<command>" [--cwd <dir>]: prints the matching line, exit 2 when blocked.
"""
import json
import os
import re
import shlex
import sys

MESSAGE = """flow blocked this command: `{prefix}` is listed in .flow/config as a command only a person runs (guard=).
Do not retry, rephrase or work around this (no other tools, wrappers or scripts). Tell the dev the exact
command and why it is needed; they review it and run it in their own terminal."""
ASSIGN = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")
WRAPPERS = {"sudo", "time", "nohup", "env", "command", "exec", "nice", "timeout", "xargs", "npx", "bunx", "pnpx"}
KEYWORDS = {"if", "then", "else", "elif", "do", "while", "until", "!", "{"}
# A here-document or here-string given to one of these runs as commands (ssh: on another machine).
SHELL_FEED = {"bash", "sh", "zsh", "dash", "ksh", "fish", "ssh", "eval", "source", "."}
INTERPRETERS = {"node", "nodejs", "python", "python3", "py", "ruby", "perl", "php", "bash", "sh", "zsh", "dash",
                "tsx", "ts-node", "bun", "deno", "pwsh", "powershell"}
HEREDOC = re.compile(r"<<(-?)[ \t]*(\\?)(['\"]?)([A-Za-z_][A-Za-z0-9_-]*)\3")
PWD_SUBST = re.compile(r"\$\(\s*pwd\s*\)|`\s*pwd\s*`")


def scan(cmd):
    """(cmd without its here-document bodies, [the commands inside $(...) and backticks]).
    A here-document body is data for its command: an apostrophe or a guarded name in a commit message
    must not count as shell text. Single quotes hide everything; double quotes and unquoted bodies
    (<<EOF, not <<'EOF') still run $(...) and backticks, so those commands are returned too."""
    out, subs, pending, stack = [], [], [], [("base", 0)]
    olen, i, n = 0, 0, len(cmd)

    def emit(s):
        nonlocal olen
        out.append(s)
        olen += len(s)

    while i < n:
        ch, ctx = cmd[i], stack[-1][0]
        if ch == "\\" and i + 1 < n:
            emit(cmd[i:i + 2])
            i += 2
            continue
        if ch == "`":
            j = i + 1
            while j < n and cmd[j] != "`":
                j += 2 if cmd[j] == "\\" else 1
            subs.append(cmd[i + 1:j])
            emit(cmd[i:j + 1])
            i = j + 1
            continue
        if cmd.startswith("$(", i):
            stack.append(("sub", olen + 2))
            emit("$(")
            i += 2
            continue
        if ctx == "dq":
            if ch == '"':
                stack.pop()
            emit(ch)
            i += 1
            continue
        if ch == "'":
            j = cmd.find("'", i + 1)
            j = n - 1 if j < 0 else j
            emit(cmd[i:j + 1])
            i = j + 1
            continue
        if ch == '"':
            stack.append(("dq", 0))
        elif ch == "(" and ctx in ("sub", "paren"):
            stack.append(("paren", 0))
        elif ch == ")" and ctx == "paren":
            stack.pop()
        elif ch == ")" and ctx == "sub":
            subs.append("".join(out)[stack.pop()[1]:])
        elif ch == "<" and cmd.startswith("<<<", i) and feeds_shell(cmd, i):
            subs.append(here_string(cmd, i + 3))
        elif ch == "<" and cmd.startswith("<<", i) and not cmd.startswith("<<<", i):
            m = HEREDOC.match(cmd, i)
            if m:
                pending.append((m.group(4), m.group(1) == "-", bool(m.group(2) or m.group(3)), feeds_shell(cmd, i)))
                emit(m.group(0))
                i = m.end()
                continue
        elif ch == "\n" and pending:
            emit(ch)
            i += 1
            for delim, tabs, quoted, fed in pending:
                body = []
                while i < n:
                    j = cmd.find("\n", i)
                    j = n if j < 0 else j
                    line = cmd[i:j]
                    i = j + 1
                    if (line.lstrip("\t") if tabs else line) == delim:
                        break
                    body.append(line)
                if fed:  # bash <<EOF, cat <<EOF | bash, ssh host <<EOF: the body is commands
                    subs.append("\n".join(body))
                elif not quoted:
                    subs.extend(body_substitutions("\n".join(body)))
            pending = []
            continue
        emit(ch)
        i += 1
    text = "".join(out)
    subs.extend(text[start:] for kind, start in stack if kind == "sub")  # not closed: check the rest
    return text, [x for x in subs if x.strip()]


def feeds_shell(cmd, i):
    """Does the line with the here-document (or here-string) at i give it to a shell? Rough on purpose: any
    word of the line naming a shell counts, so a body is checked as commands rather than missed."""
    start = cmd.rfind("\n", 0, i) + 1
    end = cmd.find("\n", i)
    line = cmd[start:end if end >= 0 else len(cmd)]
    return any(os.path.basename(t) in SHELL_FEED for t in re.split(r"[\s;&|()<>\"'`$]+", line) if t)


def here_string(cmd, i):
    """The word after <<< at i: a quoted string or up to the next blank."""
    while i < len(cmd) and cmd[i] in " \t":
        i += 1
    if i < len(cmd) and cmd[i] in "'\"":
        j = cmd.find(cmd[i], i + 1)
        return cmd[i + 1:j if j >= 0 else len(cmd)]
    m = re.match(r"\S*", cmd[i:])
    return m.group(0)


def body_substitutions(text):
    """The commands inside $(...) and backticks of an unquoted here-document body (quotes are text there)."""
    found, i = [], 0
    while True:
        i = text.find("$(", i)
        if i < 0:
            break
        depth, j = 1, i + 2
        while j < len(text) and depth:
            depth += {"(": 1, ")": -1}.get(text[j], 0)
            j += 1
        found.append(text[i + 2:j - 1] if depth == 0 else text[i + 2:])
        i = j
    parts = text.split("`")
    found.extend(parts[k] for k in range(1, len(parts) - 1, 2))
    return found


def protect_newlines(cmd):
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


def loose_segments(cmd):
    """Fallback when the line cannot be parsed: split at command separators, quotes removed."""
    for piece in re.split(r"[;&|()\n`]+", cmd):
        words = [w.strip("'\"") for w in piece.split()]
        words = [w for w in words if w]
        if words:
            yield words


def canon(word, cwd):
    """A path argument as an absolute path, or None when the word is no path."""
    w = word.replace("\\", "/")
    if w.startswith("~"):
        w = os.path.expanduser(w)
    w = re.sub(r"^(\$PWD|\$\{PWD\})(?=/|$)", lambda _: cwd.replace("\\", "/"), w)
    w = re.sub(r"^(\$HOME|\$\{HOME\})(?=/|$)", lambda _: os.path.expanduser("~").replace("\\", "/"), w)
    if os.name == "nt":
        m = re.match(r"^/([A-Za-z])(/.*|$)", w)  # Git Bash: /c/Users/... is C:/Users/...
        if m:
            w = m.group(1) + ":" + (m.group(2) or "/")
    if "/" not in w and not os.path.exists(os.path.join(cwd, w)):
        return None
    return os.path.normpath(w if os.path.isabs(w) else os.path.join(cwd, w))


def rel_to(path, root):
    try:
        rel = os.path.relpath(path, root)
    except ValueError:  # another drive
        return None
    if rel == ".." or rel.startswith(".." + os.sep) or os.path.isabs(rel):
        return None
    return rel.replace(os.sep, "/")


def forms(word, cwd, root, first=False):
    """The names a word can stand for: as written (without ./), relative to the project, and for the
    command word also its file name (/usr/bin/node is node)."""
    out = {re.sub(r"^(\./)+", "", word)}
    path = canon(word, cwd)
    if path:
        rel = rel_to(path, root)
        if rel:
            out.add(rel)
    if first:
        out.add(os.path.basename(word.replace("\\", "/")))
    return out


def strip_wrappers(words):
    """Drops leading env assignments and wrappers (with their options and numbers: timeout 60, nice -n 5)."""
    i, after_wrapper = 0, False
    while i < len(words):
        w = words[i]
        if ASSIGN.match(w) or w in KEYWORDS:
            i += 1
        elif os.path.basename(w) in WRAPPERS:
            i, after_wrapper = i + 1, True
        elif after_wrapper and (w.startswith("-") or re.match(r"^\d+(\.\d+)?[smhd]?$", w)):
            i += 1
        else:
            break
    return words[i:]


def script_starts(words):
    """Where an interpreter's script can start: node [options] script, deno run [options] script. A word
    after an option may be the option's value, so the word after it is tried as well."""
    if not words or os.path.basename(words[0]) not in INTERPRETERS:
        return []
    starts, j = [], 1
    if os.path.basename(words[0]) in ("deno", "bun") and j < len(words) and words[j] == "run":
        j += 1
    while j < len(words):
        starts.append(j)
        if not words[j].startswith("-"):
            if words[j - 1].startswith("-") and "=" not in words[j - 1] and j - 1 >= 1:
                j += 1
                continue
            break
        j += 1
    return starts


def guard_cores(guard):
    """A guard's word lists to compare: as written, and without its interpreter (node scripts/x.mjs)."""
    cores = [guard]
    for k in script_starts(guard):
        if "/" in guard[k] or "." in guard[k]:
            cores.append(guard[k:])
            break
    return cores


def match_at(wf, words, core, k):
    """Does core match words from k on? Between its words the command may have options and an option's
    value (git -C . push --tags, make -j4 release), as long as each of core's words follows in order."""
    if k >= len(words) or core[0] not in wf[k]:
        return False
    j, i = 1, k + 1
    while j < len(core):
        if i >= len(words):
            return False
        if core[j] in wf[i]:
            j, i = j + 1, i + 1
        elif words[i].startswith("-") or (words[i - 1].startswith("-") and "=" not in words[i - 1]):
            i += 1
        else:
            return False
    return True


def matches(words, guards, cwd, root):
    words = [w for w in strip_wrappers(words) if not ASSIGN.match(w)]
    if not words:
        return None
    wf = [forms(w, cwd, root, first=(k == 0)) for k, w in enumerate(words)]
    starts = [0] + script_starts(words)
    for text, gwords in guards:
        for core in guard_cores(gwords):
            if any(match_at(wf, words, core, k) for k in starts):
                return text
    return None


def check(cmd, guards, cwd, root, depth=0):
    """The guard line a command runs, or None."""
    if not guards or depth > 4:
        return None
    text, subs = scan(PWD_SUBST.sub("$PWD", cmd))
    for sub in subs:
        found = check(sub, guards, cwd, root, depth + 1)
        if found:
            return found
    try:
        segs = list(segments(text))
    except ValueError:  # cannot parse: compare what stands at command positions
        for words in loose_segments(text):
            found = matches(words, guards, cwd, root)
            if found:
                return found
        return None
    here = cwd
    for seg in segs:
        words = [w for w in seg if not ASSIGN.match(w)]
        if words and words[0] == "cd":
            target = canon(words[1], here) if len(words) > 1 else None
            if target and os.path.isdir(target):
                here = target
            continue
        found = matches(seg, guards, here, root)
        if found:
            return found
        if words and os.path.basename(words[0]) in ("bash", "sh", "zsh") and "-c" in words:
            k = words.index("-c")
            if k + 1 < len(words):
                found = check(words[k + 1], guards, here, root, depth + 1)
                if found:
                    return found
        if words and words[0] == "eval":
            found = check(" ".join(words[1:]), guards, here, root, depth + 1)
            if found:
                return found
    return None


def guard_word(word, root):
    """A guard's word as commands are compared: a path inside the project in its project-relative form."""
    if "/" not in word and "\\" not in word:
        return word
    path = canon(word, root)
    return (path and rel_to(path, root)) or re.sub(r"^(\./)+", "", word)


def project_guards(cwd):
    """(project root, [(guard line, its words in project-relative form)]) from the nearest .flow/config."""
    d = os.path.abspath(cwd or ".")
    while True:
        cfg = os.path.join(d, ".flow", "config")
        if os.path.isfile(cfg):
            out = []
            for line in open(cfg, encoding="utf-8", errors="replace"):
                line = line.strip()
                if not line.startswith("guard="):
                    continue
                text = line.split("=", 1)[1].strip()
                words = [guard_word(w, d) for w in strip_wrappers(text.split()) if not ASSIGN.match(w)]
                if words:
                    out.append((text, words))
            return d, out
        parent = os.path.dirname(d)
        if parent == d:
            return d, []
        d = parent


def run_check(cmd, cwd):
    root, guards = project_guards(cwd)
    return check(cmd, guards, os.path.abspath(cwd), root)


def main():
    if len(sys.argv) >= 3 and sys.argv[1] == "--check":
        cwd = sys.argv[4] if len(sys.argv) >= 5 and sys.argv[3] == "--cwd" else os.getcwd()
        found = run_check(sys.argv[2], cwd)
        if found:
            print(found)
            sys.exit(2)
        sys.exit(0)
    try:
        data = json.load(sys.stdin)
    except (ValueError, OSError):
        sys.exit(0)
    if data.get("tool_name") != "Bash":
        sys.exit(0)
    cmd = (data.get("tool_input") or {}).get("command") or ""
    project = os.environ.get("CLAUDE_PROJECT_DIR") or data.get("cwd") or os.getcwd()
    root, guards = project_guards(project)
    cwd = data.get("cwd") or project
    found = check(cmd, guards, os.path.abspath(cwd), root)
    if found:
        print(MESSAGE.format(prefix=found), file=sys.stderr)
        sys.exit(2)
    sys.exit(0)


if __name__ == "__main__":
    main()
