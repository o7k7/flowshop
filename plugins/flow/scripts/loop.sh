#!/usr/bin/env bash
# Implement approved tickets one after another, unattended (flow loop; /flow:loop starts it).
#   flow loop [M1] [--only N,M] [--max N] [--budget USD] [--wait] [--watch] [--research] [--answer] [--dry-run]
#   flow loop report (again)   flow loop status   flow loop stop [--now]
# Each ticket runs /flow:implement in a fresh `claude -p` session (like /clear between tickets): only
# tickets the lead approved (ready) whose dependencies are merged, the same steps, tests and fresh reviewer.
# --only 112,115: only these tickets (with a milestone, only those of them in it), in the usual order; a listed
# ticket whose dependency is not merged waits for it, as any other, and --dry-run says why a listed one is not taken.
# With spec.approval=auto in .flow/config it also takes todo tickets: /flow:spec first in its own session,
# then, without open questions, the spec is approved automatically and implemented; one with open questions
# waits for the lead. It pushes story branches and never merges a PR, unless loop.merge= says so (below). Before each session the ticket's branch
# gets the default branch merged in (flow ticket branch); a conflict outside generated files blocks the ticket
# without a session. A ticket that needs the lead is set blocked with its question, and the loop goes on. --wait: at the usage limit, wait for its reset and resume instead
# of stopping.
# --research (or loop.research=on; off by default): before coding, the researcher subagent notes how similar
# products handle the ticket's feature, for what the spec leaves open; the notes are posted on the ticket.
# --answer (or loop.questions=research; off by default): a question about a number or rule does not block the
# ticket: the researcher answers it from similar products (or the web), the answer is recorded as a [researched]
# decision that later tickets follow, and the report lists it for the lead to confirm or change. With
# spec.approval=auto it also goes on with the architect's recommendation when a spec's only open questions are ones
# that no rule or number depends on (which ticket owns what...): a [recommended] decision, listed the same way.
# loop.questions=recommended: only that, without research.
# .flow/config: loop.max= (default 5), loop.permission_mode= (acceptEdits, auto or dontAsk), loop.allow=
# (one more allowed tool per line, e.g. loop.allow=Bash(npm test:*)), loop.pr=open (open each PR), loop.model=,
# loop.merge=merge|squash|rebase (the lead's opt-in: a finished ticket's PR, opened for it,
# is merged that way once the loop's own tests pass and every criterion is ticked, after the reviewer's PASS, so the
# tickets that depend on it go on in the same run; a PR GitHub refuses to merge, e.g. for a required check, waits for
# the lead as without it).
# Each run is one line in .ticket-drafts/loop/runs.jsonl (ticket, result, reason, minutes, cost, turns, session
# id, decisions recorded); `claude --resume <session id>` opens a run's session, and `flow usage --via loop` shows
# what runs cost. Decisions the specs left open are recorded on the tickets (flow ticket decide) for the lead.
# It ends with a short report: what to merge, answer, unblock and decide, and what the next run takes.
# When nobody watches: a session that hangs is stopped at loop.ticket_minutes= (120); an API or network error is
# retried in the same session (loop.retries=, 2; loop.fallback_model=); a session that ran but did not finish is
# asked once to save its work and end blocked, and in a clean checkout the loop goes on (untracked files a run
# leaves, such as an engine's temporary scene, are moved to .ticket-drafts/loop/leftovers/); a ticket whose last 2
# runs did not finish is set aside; two tickets blocked by the machine (setup: reasons, denied commands) or two
# unfinished ones in a row stop the loop; a ticket that ran and is next again in the same run is skipped. A ticket
# counts as done only when the loop's own flow verify passes and every acceptance criterion is ticked
# (loop.verify=off). A ticket blocked while being implemented resumes
# once the lead answered its questions (loop.resume_answered=off). --budget / loop.budget=: start no ticket once
# the run cost that much; loop.ticket_budget=: each session's cap in USD. Sessions run subagents and commands
# in the foreground (claude -p kills what still runs in the background when it ends), with Bash time limits of
# 30 min, 60 at most (BASH_DEFAULT_TIMEOUT_MS= and BASH_MAX_TIMEOUT_MS= in the environment change them).
# status: whether a run is going in this checkout, its ticket and step, minutes, cost so far and what it did
# (local files only: `! flow loop status` answers without Claude). stop: the run ends after its current step
# (a session, and what the loop checks after it) with its report; stop --now: at once, like Ctrl-C: the
# session is stopped, the ticket's work stays as it is (uncommitted) and the next run resumes it.
# One run per checkout: a second one is refused while the first goes on.
# What a spec lists under "### Prerequisites" (env: NAME, cmd: program, service: name (host:port)) is checked by
# --dry-run and as a run starts, for the tickets it would take, and again right before a ticket's implement
# session: when something is missing, no session starts, the ticket stays ready and the report says what it needs.
# loop.env_file=<file>: KEY=value lines (a gitignored file, or one outside the project, e.g. ~/game.env) set for
# the sessions and the loop's own flow verify; the environment's own values win, and lines for PATH, FLOW_*,
# CLAUDE* and ANTHROPIC_* are ignored. loop.setup=<command>: run in the project folder before each ticket is
# implemented, at most 10 min, e.g. loop.setup=docker compose up -d; services then get 30 s to answer.
# --watch: the loop stays on. After a run it waits instead of exiting, checks GitHub every loop.watch_minutes=
# (10; no Claude usage) and starts the next run as soon as an answer or a merge lets a ticket go on (--max counts
# per run, --budget over all of them; it waits at the usage limit, as --wait). It ends after loop.watch_hours=
# (12) without a run, when every ticket (of the milestone) is done, at --budget, with flow loop stop, or when a
# run stops for something only a person can fix. A spec whose answers its architect applied without a change is
# taken again only once its ticket changes on GitHub, and a ticket skipped for missing setup once nothing is missing
# (loop.setup= runs before each check of it).
# loop.notify=<command> (or FLOW_LOOP_NOTIFY): run in the project folder when a run ends, or when the watch
# starts waiting or ends (not when it is stopped by hand), with the report on stdin and FLOW_LOOP_EVENT
# (waiting or ended), FLOW_LOOP_SUMMARY (one line) and FLOW_LOOP_RC set; .env's FLOW_NOTIFY_* variables are
# passed to it (keep a webhook URL there, not in .flow/config). For example
# loop.notify=curl -fsS -d @- "$FLOW_NOTIFY_URL" (ntfy), or notify-send "flow loop" "$FLOW_LOOP_SUMMARY".
set -euo pipefail

ROOT="${FLOW_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
LOGS=".ticket-drafts/loop"
WAIT_SECONDS="${FLOW_LOOP_WAIT:-1800}"  # one wait at the usage limit when its message names no reset time
MAX_WAITS="${FLOW_LOOP_WAITS:-10}"
LIMIT_MAX_WAIT="${FLOW_LOOP_MAX_WAIT:-21600}"  # a reset further away than this (a weekly limit) stops the loop
# The usage limit's messages: "Claude usage limit reached|<time>", "You've hit your 5-hour limit · resets 4:40pm".
LIMIT_RE='usage.limit|limit.reached|rate.limit|limit (will )?resets?|hit your .{0,40}limit|limit[^a-zA-Z0-9]{1,6}resets'
RETRY_WAIT="${FLOW_LOOP_RETRY_WAIT:-60}"  # seconds before the first retry after an API error (doubles)
RESCUE_SECONDS="${FLOW_LOOP_RESCUE_SECONDS:-900}"  # time limit of the session that saves an unfinished run
SETUP_SECONDS="${FLOW_LOOP_SETUP_SECONDS:-600}"  # time limit of one loop.setup= run
SERVICE_WAIT="${FLOW_LOOP_SERVICE_WAIT:-30}"  # seconds a service gets to answer after loop.setup=
MAX_FAILS=2  # failed runs in a row after which a ticket is set aside

help() { sed -n "2,$(awk '/^set -euo pipefail/ { print NR - 1; exit }' "${BASH_SOURCE[0]}")p" "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }
case "${1:-}" in -h|--help) help; exit 0 ;; esac

ticket() { bash "$SELF/scripts/ticket.sh" "$@"; }
conf_all() { sed -n "s/^$1=//p" .flow/config 2>/dev/null | tr -d '\r'; }
conf() { conf_all "$1" | tail -n1; }
die() { echo "flow loop: $*" >&2; exit 1; }
is_money() { [[ $1 =~ ^[0-9]+([.][0-9]+)?$ ]]; }

ms="" only="" max="" budget="" wait=0 dry=0 research=0 do_report=0 answer=0 do_status=0 do_stop=0 now_opt=0 watch=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    report) do_report=1 ;;
    status) do_status=1 ;;
    stop) do_stop=1 ;;
    --now) now_opt=1 ;;
    [Mm][0-9]*) ms=$(printf '%s' "$1" | tr m M) ;;
    --only) only="${2:-}"; shift ;;
    --max) max="${2:-}"; shift ;;
    --budget) budget="${2:-}"; shift ;;
    --wait) wait=1 ;;
    --watch) watch=1 wait=1 ;;
    --research) research=1 ;;
    --answer) answer=1 ;;
    --dry-run) dry=1 ;;
    *) help >&2; exit 1 ;;
  esac
  shift
done
if ((now_opt && !do_stop)); then help >&2; exit 1; fi
# --only: ticket numbers, with or without "#", separated by commas or spaces ("112,115", "#112 #115").
only="$(printf '%s' "$only" | tr ' ' ',' | tr -d '#' | tr -s ',' | sed 's/^,//; s/,$//')"
if [[ -n $only && ! $only =~ ^[0-9]+(,[0-9]+)*$ ]]; then die "--only takes ticket numbers, e.g. --only 112,115"; fi
scope="${ms:+ in $ms}${only:+ among #${only//,/, #}}"  # for messages: " in M2 among #112, #115"
# The watch (--watch): its start, runs, what its finished runs cost, why it ended; while it waits, its next check,
# its end and what it waits for. run_over: the run's report is written (its cost is in watch_cost).
watch_since=$(date +%s) watch_runs=0 watch_cost="" watch_end="" watch_until="" watch_ends="" watch_waits="" run_over=0

[[ -f .flow/config ]] || die "not a flow project (no .flow/config): run /flow:init first."

# A run going in this checkout: .ticket-drafts/loop/now.json (written by the run, removed as it ends) names its
# process, and the process must still be this loop (a pid of a run that was killed may be reused).
NOW_FILE="$LOGS/now.json"
STOP_FILE="$LOGS/stop"
is_loop_process() {
  local args=""
  if [[ -r /proc/$1/cmdline ]]; then args=$(tr '\0' ' ' <"/proc/$1/cmdline" 2>/dev/null || true)
  else args=$(ps -p "$1" -o args= 2>/dev/null || true); fi
  [[ -z $args || $args == *loop.sh* ]]  # no way to tell (no /proc, no ps -o): the live pid counts
}
running_pid() { # the pid of the run going in this checkout, or false
  local pid
  [[ -f $NOW_FILE ]] || return 1
  pid=$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1], encoding="utf-8")).get("pid", ""))' "$NOW_FILE" 2>/dev/null) || return 1
  [[ $pid =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null && is_loop_process "$pid" || return 1
  echo "$pid"
}
# status: where the run in this checkout is, from its files only (no GitHub, no Claude).
status() {
  local pid="" alive=""
  if pid=$(running_pid); then alive=1; fi
  python3 -I - "$NOW_FILE" "$LOGS/last-run.json" "$LOGS/runs.jsonl" "$STOP_FILE" "$alive" "$(date +%s)" <<'PY'
import json, os, sys, time
now_file, last_file, runs_file, stop_file, alive, t = sys.argv[1:7]
t = int(t)
def load(p):
    try:
        o = json.load(open(p, encoding="utf-8"))
        return o if isinstance(o, dict) else {}
    except (OSError, ValueError):
        return {}
now, last = load(now_file), load(last_file)
mins = lambda since: max(0, (t - int(since)) // 60) if isinstance(since, int) else None
clock = lambda e: time.strftime("%H:%M", time.localtime(e))
def done_so_far(run):
    final = {}
    try:
        for l in open(runs_file, encoding="utf-8"):
            try:
                r = json.loads(l)
            except ValueError:
                continue
            if isinstance(r, dict) and run and r.get("run") == run:
                final[r.get("ticket")] = r
    except OSError:
        pass
    return ["#%s %s: %s%s" % (k, r.get("title") or "", r.get("result"), " (%s)" % r["reason"] if r.get("reason") else "")
            for k, r in final.items()]
out = []
money = lambda c: "$%.2f" % c if isinstance(c, (int, float)) else "$0.00"
scope = lambda d: (", " + d["milestone"] if d.get("milestone") else "") + (", only #" + ", #".join(str(d["only"]).split(",")) if d.get("only") else "")
w = now.get("watch") if alive and isinstance(now.get("watch"), dict) else None
if w and now.get("state") == "watching":
    out.append("flow loop: watching in this checkout (pid %s) since %s%s; %s run(s), %s so far." % (
        now.get("pid"), clock(w["since"]) if isinstance(w.get("since"), int) else "?",
        scope(now), w.get("runs") or 0, money(w.get("cost"))))
    out.append("Now: waiting for %s." % (w.get("waits") or "the lead"))
    when = []
    if isinstance(w.get("until"), int):
        when.append("next check at %s" % clock(w["until"]))
    if isinstance(w.get("ends"), int):
        when.append("the watch ends at %s if no run starts by then" % clock(w["ends"]))
    if when:
        out.append("; ".join(when)[0].upper() + "; ".join(when)[1:] + ".")
    out.append("The last run's report: flow loop report.")
    if os.path.exists(stop_file):
        out.append("Stop requested: the watch ends within seconds.")
elif alive:
    cost = now.get("cost")
    out.append("flow loop: running in this checkout (pid %s) since %s, %s min%s%s; %s so far (sessions that ended)." % (
        now.get("pid"), clock(now["since"]) if isinstance(now.get("since"), int) else "?", mins(now.get("since")),
        scope(now), ", up to %s ticket(s)" % now["max"] if now.get("max") else "",
        "$%.2f" % cost if isinstance(cost, (int, float)) else "$0.00"))
    state = now.get("state")
    if w:
        out.append("Watch: run %s of a watch started at %s (%s so far); after it, the watch waits for answers and merges." % (
            w.get("runs") or 1, clock(w["since"]) if isinstance(w.get("since"), int) else "?", money(w.get("cost"))))
    if state == "step":
        out.append("Now: #%s %s: %s, %s min in." % (now.get("ticket"), now.get("title") or "", now.get("doing"), mins(now.get("step_since"))))
        if now.get("log"):
            out.append("  log %s, session %s" % (now["log"], now.get("session") or "?"))
    elif state == "waiting":
        until = now.get("until")
        out.append("Now: waiting for the usage limit's reset%s; then #%s runs again." % (
            " until %s" % clock(until) if isinstance(until, int) else "", now.get("ticket")))
    elif state == "report":
        out.append("Now: writing its report.")
    else:
        out.append("Now: between tickets.")
    done = done_so_far(now.get("run"))
    out.append("This run so far: " + ("; ".join(done) if done else "nothing finished yet") + ".")
    if os.path.exists(stop_file):
        out.append("Stop requested: the run ends after its current step, with its report%s (flow loop stop --now stops it at once)." % (
            ", and the watch with it" if w else ""))
else:
    out.append("flow loop: not running in this checkout.")
    if last:
        when = (last.get("run") or "")[:16].replace("T", " ")
        head = "Last run: %s UTC%s" % (when, scope(last))
        if last.get("stopped"):
            out.append("%s: stopped: %s. Its report: flow loop report." % (head, last["stopped"]))
        else:
            where = ""
            if now.get("run") == last.get("run") and now.get("state") == "step":
                where = " during #%s (%s)" % (now.get("ticket"), now.get("doing"))
            out.append("%s: ended%s without its report (killed, or the machine stopped). What it did: flow loop report." % (head, where))
        lw = last.get("watch") if isinstance(last.get("watch"), dict) else None
        if lw:
            out.append("Watch: %s run(s) from %s, %s; %s." % (
                lw.get("runs") or 1, clock(lw["since"]) if isinstance(lw.get("since"), int) else "?", money(lw.get("cost_usd")),
                "ended: " + lw["ended"] if lw.get("ended") else "ended without saying why (killed, or the machine stopped)"))
    else:
        out.append("No run yet: /flow:loop starts one.")
print("\n".join(out))
PY
}
# stop [--now]: ask the run in this checkout to stop after its current step, or (--now) stop it at once.
stop_run() {
  local pid k state
  if ! pid=$(running_pid); then
    echo "flow loop: no run is going in this checkout (flow loop status)." >&2
    return 1
  fi
  # Its state, and " watch" with --watch.
  state=$(python3 -I -c 'import json, sys; o = json.load(open(sys.argv[1], encoding="utf-8"))
print((o.get("state") or "-") + (" watch" if o.get("watch") else ""))' "$NOW_FILE" 2>/dev/null || true)
  if ((now_opt)); then
    echo now >"$STOP_FILE"
    kill -TERM "$pid" 2>/dev/null || true
    for ((k = 0; k < 120; k++)); do
      kill -0 "$pid" 2>/dev/null || break
      sleep 1
    done
    if kill -0 "$pid" 2>/dev/null; then
      echo "flow loop: asked the run (pid $pid) to stop at once; it is still ending (flow loop status shows it)."
    elif [[ $state == "watching watch" ]]; then
      echo "flow loop: the watch ended (no run was going). The last run's report: flow loop report."
    else
      k=$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1], encoding="utf-8")).get("stopped") or "")' "$LOGS/last-run.json" 2>/dev/null || true)
      echo "flow loop: ${k:-stopped}. Its report: flow loop report."
    fi
    return 0
  fi
  date -u +%Y-%m-%dT%H:%M:%SZ >"$STOP_FILE"
  k=$state
  if [[ $k == "watching watch" ]]; then
    echo "flow loop: stop requested. No run is going (the loop is watching for answers and merges): the watch ends"
    echo "within seconds. The last run's report: flow loop report."
    return 0
  fi
  echo "flow loop: stop requested. The run ends after its current step (it finishes what it is doing, so"
  echo "nothing is cut off), then writes its report. flow loop status shows where it is; flow loop stop --now"
  echo "stops it at once (the session is killed, the ticket's work left as it is for the next run)."
  if [[ $k == *" watch" ]]; then echo "The watch ends with the run."; fi
}
if ((do_status)); then status; exit $?; fi
if ((do_stop)); then stop_run; exit $?; fi
max="${max:-$(conf loop.max)}"
max="${max:-5}"
[[ $max =~ ^[1-9][0-9]*$ ]] || die "--max (or loop.max=) takes a number of tickets, 1 or more."
budget="${budget:-$(conf loop.budget)}"
if [[ -n $budget ]] && ! is_money "$budget"; then die "--budget (or loop.budget=) takes an amount in USD, e.g. 20 or 7.50."; fi
ticket_budget="$(conf loop.ticket_budget)"
if [[ -n $ticket_budget ]] && ! is_money "$ticket_budget"; then die "loop.ticket_budget= takes an amount in USD, e.g. 5."; fi
minutes="$(conf loop.ticket_minutes)"
minutes="${minutes:-120}"
[[ $minutes =~ ^[1-9][0-9]*$ ]] || die "loop.ticket_minutes= takes a number of minutes, 1 or more."
TICKET_SECONDS="${FLOW_LOOP_TICKET_SECONDS:-$((minutes * 60))}"
retries="$(conf loop.retries)"
retries="${retries:-2}"
[[ $retries =~ ^[0-9]+$ ]] || die "loop.retries= takes a number, 0 or more."
mode="$(conf loop.permission_mode)"
mode="${mode:-acceptEdits}"
case "$mode" in
  acceptEdits|auto|dontAsk) ;;
  *) die "loop.permission_mode=$mode in .flow/config: use acceptEdits, auto or dontAsk (the loop never bypasses permissions)." ;;
esac
watch_minutes="$(conf loop.watch_minutes)"
watch_minutes="${watch_minutes:-10}"
[[ $watch_minutes =~ ^[1-9][0-9]*$ ]] || die "loop.watch_minutes= takes a number of minutes, 1 or more."
watch_hours="$(conf loop.watch_hours)"
watch_hours="${watch_hours:-12}"
[[ $watch_hours =~ ^[1-9][0-9]*$ ]] || die "loop.watch_hours= takes a number of hours, 1 or more."
WATCH_SECONDS="${FLOW_LOOP_WATCH_SECONDS:-$((watch_minutes * 60))}"  # between two checks
WATCH_IDLE="${FLOW_LOOP_WATCH_IDLE:-$((watch_hours * 3600))}"  # without a run, then the watch ends
NOTIFY_SECONDS=60
notify_cmd="${FLOW_LOOP_NOTIFY:-$(conf loop.notify)}"
model="$(conf loop.model | tr '[:upper:]' '[:lower:]')"
pr="$(conf loop.pr)"
merge_how="$(conf loop.merge | tr '[:upper:]' '[:lower:]')"
case "$merge_how" in
  ""|off) merge_how="" ;;
  merge|squash|rebase) pr=open ;;  # merging needs the PR
  *) die "loop.merge= takes merge, squash or rebase (how a finished ticket's PR is merged), or off." ;;
esac
fallback="$(conf loop.fallback_model | tr '[:upper:]' '[:lower:]')"
verify_on=1
if [[ ${FLOW_LOOP_VERIFY:-$(conf loop.verify)} == off ]]; then verify_on=0; fi
answered_opt="--answered"
if [[ $(conf loop.resume_answered) == off ]]; then answered_opt=""; fi
if [[ $(conf loop.research) == on ]]; then research=1; fi
take_rec=0
case "$(conf loop.questions)" in research) answer=1 ;; recommended) take_rec=1 ;; esac
if ((answer)); then take_rec=1; fi
auto=0
if [[ $(conf spec.approval) == auto ]]; then auto=1; fi
# One mode for the whole run, for flow ticket and the sessions: the ticket branches it switches to start from
# origin's default branch, whose .flow/config may not have the line yet.
export FLOW_SPEC_APPROVAL
if [[ $auto -eq 1 ]]; then FLOW_SPEC_APPROVAL=auto; else FLOW_SPEC_APPROVAL=lead; fi
# flow ticket spec-done (the spec sessions' and the loop's own) and loop-next go on with the architect's
# recommendation where no rule or number depends on a question.
export FLOW_TAKE_RECOMMENDED="$take_rec"
setup_cmd="$(conf loop.setup)"
env_file="$(conf loop.env_file)"
env_file="${env_file/#\~\//$HOME/}"

# report: the lean report of the last run (.ticket-drafts/loop/last-run.json and its lines in runs.jsonl), with
# what is open on its tickets now: PRs to merge, questions to answer, blocked tickets, decisions and lead
# points to decide, specs nobody reviewed, what did not finish, and what the next run takes.
report() {
  local last="$LOGS/last-run.json" tmp t rms
  [[ -f $last ]] || { echo "flow loop: no run to report yet (no $last)." >&2; return 1; }
  tmp="$(mktemp -d)"
  python3 -I - "$last" "$LOGS/runs.jsonl" "$tmp" <<'PY' || { rm -rf "$tmp"; return 1; }
import json, sys
last = json.load(open(sys.argv[1], encoding="utf-8"))
seen = []
try:
    for line in open(sys.argv[2], encoding="utf-8"):
        try:
            r = json.loads(line)
        except ValueError:
            continue
        if isinstance(r, dict) and r.get("run") == last.get("run") and r.get("ticket") not in seen:
            seen.append(r.get("ticket"))
except OSError:
    pass
open(sys.argv[3] + "/tickets", "w").write(" ".join(str(t) for t in seen))
open(sys.argv[3] + "/ms", "w").write(last.get("milestone") or "")
open(sys.argv[3] + "/only", "w").write(last.get("only") or "")
open(sys.argv[3] + "/auto", "w").write("1" if last.get("spec_approval") == "auto" else "")
PY
  if [[ -n $answered_opt ]]; then echo 1 >"$tmp/resume"; fi
  if [[ $FLOW_SPEC_APPROVAL == auto ]]; then echo 1 >"$tmp/auto_now"; fi  # the next run's mode: it applies answers
  rms="$(cat "$tmp/ms")" ronly="$(cat "$tmp/only")"
  ticket questions --tsv >"$tmp/open" 2>/dev/null || : >"$tmp/open"
  : >"$tmp/unreviewed"
  if [[ -s $tmp/auto ]]; then
    for t in $(cat "$tmp/tickets"); do
      if [[ $(gh issue view "$t" --json comments --jq \
        '[.comments[].body | select(startswith("Spec approved automatically"))] | length' 2>/dev/null) =~ ^[1-9] ]]; then
        echo "$t" >>"$tmp/unreviewed"
      fi
    done
  fi
  ticket loop-next ${rms:+"$rms"} ${ronly:+--only "$ronly"} >"$tmp/next" 2>/dev/null || : >"$tmp/next"
  python3 -I - "$last" "$LOGS/runs.jsonl" "$tmp" <<'PY'
import json, os, re, sys
last = json.load(open(sys.argv[1], encoding="utf-8"))
scope = lambda d: (", " + d["milestone"] if d.get("milestone") else "") + (", only #" + ", #".join(str(d["only"]).split(",")) if d.get("only") else "")
d = sys.argv[3]
recs = []
try:
    for line in open(sys.argv[2], encoding="utf-8"):
        try:
            r = json.loads(line)
        except ValueError:
            continue
        if isinstance(r, dict) and r.get("run") == last.get("run"):
            recs.append(r)
except OSError:
    pass
order, final = [], {}
for r in recs:
    t = r.get("ticket")
    if t not in final:
        order.append(t)
    final[t] = r
def rows(name):
    try:
        return [l.rstrip("\n").split("\t") for l in open(os.path.join(d, name), encoding="utf-8") if l.strip()]
    except OSError:
        return []
mine = set(order)
opened = [x for x in rows("open") if len(x) >= 4 and x[1].isdigit() and int(x[1]) in mine]
unreviewed = [x[0] for x in rows("unreviewed") if x and x[0].isdigit()]
nxt = rows("next")
title = lambda t: final[t].get("title") or ""
by = lambda result: [t for t in order if final[t].get("result") == result]
done, questions, limited = by("done"), by("questions"), by("usage-limit")
blocked = [t for t in order if final[t].get("result") in ("blocked", "set-aside")]
unfinished = [t for t in order if final[t].get("result") in ("not-finished", "timed-out", "not-started")]
stopped, unready = by("stopped"), by("needs-setup")

out = []
counts = ["%d done" % len(done)] + ["%d %s" % (len(x), w) for x, w in (
    (questions, "with spec questions"), (blocked, "blocked"), (unready, "skipped (needs setup)"),
    (unfinished, "not finished"), (limited, "interrupted"),
    (stopped, "stopped by hand")) if x]
if not order:
    counts = ["nothing ran"]
time = ""
if last.get("minutes") is not None:
    time = "; %s min" % last["minutes"] + (", $%.2f" % last["cost_usd"] if last.get("cost_usd") is not None else "")
when = (last.get("run") or "")[:16].replace("T", " ")
out.append("Loop report (%s UTC%s): %s%s." % (when, scope(last), ", ".join(counts), time))
out.append("Stopped: %s." % (last.get("stopped") or "not recorded (still running, or stopped by hand)"))

def section(head, lines=None):
    if lines is None or lines:  # a heading alone is a one-line section
        out.append("")
        out.append(head)
        out.extend(lines or [])

waiting = {}
for x in nxt:
    if x[0] == "waits" and len(x) >= 4:
        for dep in re.findall(r"#(\d+)", x[3]):
            waiting.setdefault(int(dep), []).append("#" + x[1])
# The answers the loop found itself and went on with: first, lowest confidence first, with what is built on
# them, so they are checked before the work that uses them is merged.
researched = lambda x: x[0] == "decision" and "[researched]" in x[3]
recommended = lambda x: x[0] == "decision" and re.match(r"D[0-9]+: \[recommended\]", x[3]) is not None
rank = {"low": 0, "medium": 1, "high": 2}
def confidence(x):
    m = re.search(r"confidence:? *(low|medium|high)", x[3], re.I)
    return rank[m.group(1).lower()] if m else 3
def built_on(t):
    res = (final.get(t) or {}).get("result")
    return {"done": " [its spec and code use it: check before merging]",
            "specced": " [its spec uses it: approved automatically]"}.get(res, "")
used = {}
for word, test in (("researched", researched), ("recommended", recommended)):
    for x in opened:
        if test(x):
            used.setdefault(int(x[1]), {}).setdefault(word, []).append(x[3].split(":", 1)[0])
built = lambda t: " and ".join("%s %s" % (w, ", ".join(ids)) for w, ids in used[t].items())
section("Researched (the loop answered these questions itself, from similar products or the web, and went on with "
        "them; lowest confidence first; /flow:answer N D1 ok, or what instead; sources: flow ticket show N):",
        ["- #%s %s: %s%s" % (x[1], x[2], x[3].replace("[researched] ", ""), built_on(int(x[1])))
         for x in sorted((x for x in opened if researched(x)), key=confidence)])
section("Recommended (the architect's own answers to spec questions that no rule or number depends on; the loop went on "
        "with them; /flow:answer N D1 ok, or what instead):",
        ["- #%s %s: %s%s" % (x[1], x[2], x[3].replace("[recommended] ", ""), built_on(int(x[1])))
         for x in opened if recommended(x)])
merge = []
merged = [t for t in done if final[t].get("merged")]
section("Merged by the loop (loop.merge; each PR closed its ticket):",
        ["- #%s %s: %s" % (t, title(t), final[t].get("pr")) for t in merged])
for t in done:
    r = final[t]
    if r.get("merged"):
        continue
    how = r.get("pr") or 'gh pr create --head %s --fill --body "Closes #%s"' % (r.get("branch") or "story/%s-..." % t, t)
    after = waiting.get(t)
    merge.append("- #%s %s: %s%s%s" % (t, title(t), how, " (then %s can run)" % ", ".join(after) if after else "",
                                       " (built on %s: check them first)" % built(t) if t in used else ""))
section("Merge (each PR closes its ticket):", merge)
auto_now = os.path.exists(os.path.join(d, "auto_now"))
posted = lambda n: " (answers posted: %s)" % ("the next run applies them" if auto_now else "/flow:spec %s" % n)
answer = ["- #%s %s: %s%s" % (x[1], x[2], x[3], posted(x[1]) if x[0] == "spec" and len(x) > 4 and x[4] == "y" else "")
          for x in opened if x[0] in ("spec", "ask")]
if questions:
    answer.append("Then %s: once no question is left the spec is approved automatically." % (
        "the next run applies your answers to %s (or /flow:spec N)" if auto_now else "/flow:spec %s") % ", ".join(str(t) for t in questions))
section('Answer (/flow:answer N spec "1) ... 2) ..." or /flow:answer N Q1 "..."):', answer)
section("Blocked (after the answer: %s):" % ("the next run resumes the ones blocked while implementing, or flow ticket set N ready"
                                             if os.path.exists(os.path.join(d, "resume")) else "flow ticket set N ready"),
        ["- #%s %s: %s%s" % (t, title(t), final[t].get("reason") or "see the ticket's last comments",
                             " (while writing its spec: flow ticket set %s todo)" % t
                             if final[t].get("step") == "spec" and "flow ticket set" not in (final[t].get("reason") or "") else "")
         for t in blocked])
section("Needs setup (what their specs need is missing on this machine, so no session ran to implement them; set it up, "
        "or have the loop do it with loop.env_file= and loop.setup= in .flow/config, and the next run takes them):",
        ["- #%s %s: %s" % (t, title(t), final[t].get("reason")) for t in unready])
section('Decide (/flow:answer N D1 ok, or what instead; /flow:answer N L1 "..."):',
        ["- #%s %s: %s" % (x[1], x[2], x[3]) for x in opened if x[0] in ("decision", "lead") and not researched(x) and not recommended(x)])
if unreviewed:
    section("Specs nobody reviewed (approved automatically): %s" % ", ".join("#" + t for t in unreviewed))
section("Not finished (fix by hand, or rerun /flow:implement N):",
        ["- #%s %s: %s; the session: claude --resume %s" % (t, title(t), final[t].get("reason"), final[t].get("session"))
         for t in unfinished])
if limited:
    section("Interrupted by the usage limit (the next run resumes it): %s" % ", ".join("#%s" % t for t in limited))
section("Stopped by hand:",
        ["- #%s %s: %s" % (t, title(t), final[t].get("reason")) for t in stopped])
section("Moved aside (untracked files a run left in the checkout, kept there so the next ticket started clean; "
        "move back and commit what is a ticket's work):",
        ["- #%s %s: %s/" % (r.get("ticket"), title(r.get("ticket")), r["leftovers"]) for r in recs if r.get("leftovers")])
section("Flaky tests (they failed in the loop's flow verify, then passed when rerun alone; they blocked nothing, "
        "but are worth fixing):",
        ["- #%s %s: %s" % (t, title(t), ", ".join(final[t].get("flaky"))) for t in order if final[t].get("flaky")])
allow = {}
for t in order:
    for cmd, rule in final[t].get("allow") or []:
        allow.setdefault(rule, "#%s: %s" % (t, cmd))
# A line for an interpreter or a shell lets the sessions run any code with it, not only the command denied.
wide = {"python3": "Python", "python": "Python", "node": "JavaScript", "deno": "JavaScript", "bun": "JavaScript",
        "ruby": "Ruby", "perl": "Perl", "php": "PHP", "bash": "shell", "sh": "shell", "zsh": "shell", "pwsh": "PowerShell",
        "powershell": "PowerShell", "env": "command", "xargs": "command", "eval": "shell"}
def note(rule):
    m = re.match(r"^loop\.allow=Bash\(([^ :]+):\*\)$", rule)
    lang = wide.get(m.group(1)) if m else None
    return "; it would allow any %s %s, not only this one" % (lang, "code" if lang not in ("command", "shell") else "command") if lang else ""
section("Denied (add the line to .flow/config if the tickets need the command):",
        ["- %s (%s%s)" % (rule, where, note(rule)) for rule, where in allow.items()])
take = [x for x in nxt if x[0] in ("next", "then") and len(x) >= 3]
waits = [x for x in nxt if x[0] == "waits" and len(x) >= 4]
line = "Next run: " + (", then ".join("#%s %s" % (x[1], x[2]) for x in take[:3]) if take else "nothing to take now")
if waits:
    line += "; waiting for merges: " + ", ".join("#%s (needs %s)" % (x[1], x[3]) for x in waits)
out.append("")
out.append(line + ".")
out.append("Details: .ticket-drafts/loop/ (logs, runs.jsonl); cost per ticket: flow usage --via loop --by ticket.")
print("\n".join(out))
PY
  rm -rf "$tmp"
}
# write_last <stopped> <rc>: the run as a whole, for the report (stopped empty while it runs)
write_last() {
  python3 -I - "$LOGS/last-run.json" "$run_id" "$ms" "$max" "$FLOW_SPEC_APPROVAL" "$1" "$2" "$total_secs" "$total_cost" \
    "$watch" "$watch_since" "$watch_runs" "$(spent)" "$watch_end" "$only" <<'PY' 2>/dev/null || true
import json, sys
a = sys.argv[1:]
def money(s):
    try:
        return round(float(s), 2)
    except ValueError:
        return None
cost = money(a[8])
o = {"run": a[1], "milestone": a[2] or None, "max": int(a[3]), "spec_approval": a[4], "stopped": a[5] or None,
     "rc": int(a[6]) if a[6] else None, "minutes": (int(a[7]) + 30) // 60 if a[5] else None,
     "cost_usd": cost if a[5] else None, "only": a[14] or None}
if a[9] == "1":  # the watch this run is part of
    o["watch"] = {"since": int(a[10]), "runs": int(a[11]), "cost_usd": money(a[12]), "ended": a[13] or None}
json.dump(o, open(a[0], "w", encoding="utf-8"))
PY
}
# spent: what the runs of this loop cost so far (all the runs of a watch), in USD (empty before any cost).
spent() {
  if [[ -z $watch_cost && -z $total_cost ]]; then return 0; fi
  if ((run_over)); then add_money "$watch_cost" ""; else add_money "$watch_cost" "$total_cost"; fi
}
# write_now <step|waiting|between|report|watching>: where the run is, for flow loop status (variables of the main
# loop; watching: --watch waits for the lead between two runs).
write_now() {
  python3 -I - "$NOW_FILE" "$$" "$run_id" "$ms" "$max" "$run_start" "$1" "${n:-}" "${title:-}" "${doing:-}" \
    "${step_since:-}" "${log:-}" "${sid:-}" "${total_cost:-}" "${wait_until:-}" \
    "$watch" "$watch_since" "$watch_runs" "$(spent)" "$watch_until" "$watch_ends" "$watch_waits" "$only" <<'PY' 2>/dev/null || true
import json, os, sys
a = sys.argv[1:]
def num(s, t):
    try:
        return t(s)
    except ValueError:
        return None
o = {"pid": int(a[1]), "run": a[2], "milestone": a[3] or None, "max": num(a[4], int), "since": num(a[5], int),
     "state": a[6], "cost": num(a[13], float) if a[13] else 0.0, "only": a[22] or None}
if a[6] in ("step", "waiting"):
    o.update({"ticket": num(a[7], int), "title": a[8], "doing": a[9], "step_since": num(a[10], int),
              "log": a[11] or None, "session": a[12] or None})
if a[6] == "waiting":
    o["until"] = num(a[14], int)
if a[15] == "1":  # --watch: the watch's start, runs, cost, and while it waits: the next check, its end, what for
    o["watch"] = {"since": num(a[16], int), "runs": num(a[17], int), "cost": num(a[18], float) if a[18] else 0.0}
    if a[6] == "watching":
        o["watch"].update({"until": num(a[19], int), "ends": num(a[20], int), "waits": a[21] or None})
with open(a[0] + ".tmp", "w", encoding="utf-8") as f:  # whole, never half written for flow loop status
    json.dump(o, f)
os.replace(a[0] + ".tmp", a[0])
PY
}
if [[ $do_report -eq 1 ]]; then report; exit $?; fi

# env_lines <file>: its KEY=value lines, without export and the quotes around a value.
env_lines() {
  sed -n 's/^\(export \)\{0,1\}\([A-Za-z_][A-Za-z0-9_]*=.*\)$/\2/p' "$1" 2>/dev/null | tr -d '\r' |
    sed "s/^\([A-Za-z0-9_]*\)=\"\(.*\)\"\$/\1=\2/; s/^\([A-Za-z0-9_]*\)='\(.*\)'\$/\1=\2/"
}
# load_env: the variables of loop.env_file=, for the sessions and what the loop runs itself. Read again before each
# ticket, so a file fixed during a run counts; a value the environment had before the loop wins.
env_names=" "
load_env() {
  local line k
  [[ -n $env_file && -f $env_file ]] || return 0
  while IFS= read -r line; do
    k="${line%%=*}"
    case "$k" in PATH|FLOW_*|CLAUDE*|ANTHROPIC_*) continue ;;
      UID|EUID|PPID|BASHOPTS|SHELLOPTS|BASH_VERSINFO) continue ;; esac  # read-only: setting one ends the script
    if [[ $env_names != *" $k "* && -n $(printenv "$k" 2>/dev/null || true) ]]; then continue; fi
    export "$line"
    [[ $env_names == *" $k "* ]] || env_names="$env_names$k "
  done < <(env_lines "$env_file")
}
if [[ -n $env_file && -f $env_file ]]; then
  erc=0
  git check-ignore -q -- "$env_file" 2>/dev/null || erc=$?
  if ((erc == 1)); then  # 128: outside the project
    die "loop.env_file=$env_file is not gitignored: it may hold secrets, and a session could commit it. Add it to .gitignore (git rm --cached it first if it is tracked), or keep it outside the project."
  fi
fi
load_env
# prereqs <N> [seconds]: what ticket N's spec lists under "### Prerequisites" and this machine lacks, as
# prereqs.py prints it; a service gets that long to answer. False when GitHub cannot be asked.
prereqs() {
  gh issue view "$1" --json body --jq '.body // ""' 2>/dev/null </dev/null |
    python3 -I "$SELF/scripts/prereqs.py" --wait "${2:-0}" 2>/dev/null | tr -d '\r'
}
in_words() { awk -F'\t' 'NF > 1 { printf "%s%s", (k++ ? ", " : ""), $2 }'; }  # prereqs' lines as one text
# preflight: the tickets of $queue this run would take (up to --max, specs written) that miss something now.
preflight() {
  local kind_ tn tt ta out k=0 lines="" services=0
  while IFS=$'\t' read -r kind_ tn tt ta; do
    if [[ $kind_ != next && $kind_ != then ]] || ((++k > max)) || [[ $ta == spec ]]; then continue; fi
    out="$(prereqs "$tn")" || true
    [[ -n $out ]] || continue
    if [[ $out == *service$'\t'* ]]; then services=1; fi
    lines="$lines  #$tn $tt: $(printf '%s\n' "$out" | in_words)"$'\n'
  done <<<"$queue"
  [[ -n $lines ]] || return 0
  echo "Needs setup (missing on this machine now; a ticket that still misses it when its turn comes is skipped):"
  printf '%s' "$lines"
  if ((services)) && [[ -n $setup_cmd ]]; then
    echo "  (loop.setup= runs before each ticket: it may start the services that do not answer yet)"
  fi
}

# What /flow:implement and /flow:spec run besides the flow commands and file edits; anything else a session
# asks for is denied (nobody is there to approve it), and the session then stops the ticket as blocked.
# "Bash(x:*)" allows x alone or followed by a space; the drafts' scripts need "x*" (any text right after x):
# "Bash(python3 -I .ticket-drafts/:*)" never allowed python3 -I .ticket-drafts/calc.py.
ALLOW=("Bash(flow ticket:*)" "Bash(flow verify:*)" "Bash(flow review:*)" "Bash(flow stack:*)" "Bash(flow model:*)"
  "Bash(git status:*)" "Bash(git diff:*)" "Bash(git log:*)" "Bash(git show:*)" "Bash(git add:*)" "Bash(git commit:*)"
  "Bash(git pull:*)" "Bash(git merge:*)" "Bash(git fetch:*)" "Bash(git branch:*)" "Bash(git check-ignore:*)"
  "Bash(git ls-files:*)" "Bash(git ls-tree:*)"
  "Bash(python3 -I .ticket-drafts/*)" "Bash(python -I .ticket-drafts/*)")
# Sessions often write the drafts folder's absolute path: allow that too, in each form this shell knows (on
# Git Bash, C:/... from git and /c/... from pwd). python too: on Windows it is often the only name.
for dir in "$ROOT" "$PWD" "$(pwd -P)"; do
  for py in python3 python; do
    rule="Bash($py -I $dir/.ticket-drafts/*)"
    [[ " ${ALLOW[*]} " == *" $rule "* ]] || ALLOW+=("$rule")
  done
done
# The stacks' own commands (e.g. npm test), then the project's (loop.allow= lines).
EXTRA=()
while IFS= read -r rule; do [[ -n $rule ]] && EXTRA+=("$rule"); done < <(bash "$SELF/scripts/stack.sh" loop-allow 2>/dev/null)
while IFS= read -r rule; do [[ -n $rule ]] && EXTRA+=("$rule"); done < <(conf_all loop.allow)
ALLOW+=(${EXTRA[@]+"${EXTRA[@]}"})
# The web only with --research or --answer, for the researcher subagent (the session is told not to use it itself).
if [[ $research -eq 1 || $answer -eq 1 ]]; then ALLOW+=("WebSearch" "WebFetch"); fi
# Never in an unattended run: approving specs, answering questions or decisions (that is the lead's word, and
# a run must not confirm its own), pull requests (the loop opens them itself when loop.pr=open), pushing past
# flow ticket push, and anything that throws work away or rewrites history.
DENY=("Bash(flow ticket approve:*)" "Bash(flow ticket answer:*)" "Bash(gh pr:*)" "Bash(git push:*)" "Bash(git reset:*)" "Bash(git stash:*)"
  "Bash(git clean:*)" "Bash(git rebase:*)" "Bash(git checkout:*)" "Bash(git restore:*)")

# Uncommitted changes, except the files flow ticket regenerates.
changes() {
  git status --porcelain --untracked-files=normal |
    awk '{ p = substr($0, 4) } p != "shared-specs/STATUS.md" && p != "shared-specs/OPEN-QUESTIONS.md" { print p }'
}
untracked_only() { # the uncommitted changes are all untracked files (no change to a tracked one)
  git status --porcelain --untracked-files=normal | awk '{ p = substr($0, 4) }
    p != "shared-specs/STATUS.md" && p != "shared-specs/OPEN-QUESTIONS.md" && substr($0, 1, 2) != "??" { found = 1 }
    END { exit found }'
}
# leftovers_aside: the untracked files a run left in the checkout (no tracked file changed) go to
# .ticket-drafts/loop/leftovers/<N>-<time>/, kept as they were, so the next ticket starts clean; noted on the ticket.
leftovers=""
leftovers_aside() {
  local dir f moved=() list
  dir="$LOGS/leftovers/$n-$(date +%Y%m%d-%H%M%S)"
  while IFS= read -r -d '' f; do
    [[ $f != shared-specs/STATUS.md && $f != shared-specs/OPEN-QUESTIONS.md ]] || continue
    mkdir -p "$dir/$(dirname "$f")" && mv -- "$f" "$dir/$f" && moved+=("$f")
  done < <(git ls-files -z --others --exclude-standard)
  ((${#moved[@]})) || return 0
  leftovers="$dir"
  list="$(printf '%s\n' "${moved[@]}" | head -n 5 | paste -sd, - | sed 's/,/, /g')"
  if ((${#moved[@]} > 5)); then list="$list and $((${#moved[@]} - 5)) more"; fi
  echo "#$n: moved the untracked files its run left ($list) to $dir/, so the next ticket starts clean"
  ticket log "$n" "Loop: the run left untracked files in the checkout ($list). They were moved to $dir/ (kept, not deleted), so the next ticket starts clean. If one of them is this ticket's work, move it back and commit it." >/dev/null 2>&1 || true
  left="$(changes)"
}
status_of() {
  gh issue view "$1" --json state,labels --jq 'if .state == "CLOSED" then "done" else
    ([.labels[].name | select(startswith("status:")) | ltrimstr("status:")] | first // "todo") end'
}
new_id() { # a session id for claude --session-id
  python3 -c 'import uuid; print(uuid.uuid4())' 2>/dev/null || uuidgen 2>/dev/null | tr '[:upper:]' '[:lower:]' ||
    cat /proc/sys/kernel/random/uuid
}
# read_result <log> <reply file> <denied file>: the session's result (claude -p --output-format json) as
# "cost|turns|error|1|killed" (error: 1 when the result says the session failed; 1: there was a JSON result;
# killed: subagents still running when the session ended); its reply text goes to <reply file>, and the
# commands it was denied, each with the loop.allow= line that would allow it, are added to <denied file> (all the
# ticket's sessions). Without a JSON result (a crash, an older claude) the whole log is the reply.
read_result() {
  local allowed
  allowed="$(printf '%s\n' "${ALLOW[@]}")"
  FLOW_LOOP_ALLOWED="$allowed" FLOW_LOOP_LIMIT_RE="$LIMIT_RE" python3 -I - "$1" "$2" "$3" "${DENY[@]}" <<'PY' 2>/dev/null || { cp "$1" "$2"; echo "|||||"; }
import json, sys
import os, re
log, reply, denied, deny = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4:]
def prefixes(rules):  # (prefix, what may follow): "Bash(x:*)" and "Bash(x *)" a space, "Bash(x*)" anything
    out = []
    for r in rules:
        if not (r.startswith("Bash(") and r.endswith(")")):
            continue
        body = r[5:-1]
        if body.endswith(":*") or body.endswith(" *"):
            out.append((body[:-2], " "))
        elif body.endswith("*"):
            out.append((body[:-1], ""))
        else:
            out.append((body, None))
    return out
allowed, on_purpose = prefixes(os.environ.get("FLOW_LOOP_ALLOWED", "").splitlines()), prefixes(deny)
covered = lambda part, pres: any(part == x or (after is not None and part.startswith(x + after)) for x, after in pres)
# Commands that take no subcommand: their second word is an argument (echo yes, printenv HOME, cd server-go).
PLAIN = {"echo", "printf", "printenv", "env", "cat", "ls", "grep", "egrep", "rg", "head", "tail", "wc", "sort", "uniq",
         "cut", "tr", "tee", "test", "[", "cd", "pwd", "read", "find", "sed", "awk", "which", "type", "command", "mkdir",
         "rm", "cp", "mv", "touch", "ln", "chmod", "stat", "file", "du", "df", "diff", "sleep", "date", "basename",
         "dirname", "realpath", "readlink", "xargs", "jq", "true", "false", "export", "unset", "source", "."}
def rule_for(part):  # the first word, and the second when it is a subcommand (npm test, git push)
    words = part.split(" ")
    pre = words[0]
    if pre in SYNTAX or pre in OPENERS:
        return "shell syntax: run each command in its own call"
    if len(words) > 1 and pre not in PLAIN and re.match(r"^[a-z][a-z0-9_-]*$", words[1]):
        pre += " " + words[1]
    return "loop.allow=Bash(%s:*)" % pre
HEREDOC = re.compile(r"<<(-?)[ \t]*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\2")
BRACE_QUOTE = re.compile(r"\{[^}\n]*['\"]")
def strip_heredocs(cmd, shapes=None):  # the command without its heredocs' bodies (a command's input, not commands);
    # adds to shapes the heredocs Claude Code refuses whatever is allowed (Claude Code 2.1: an unquoted delimiter,
    # whose body the shell expands; a body with a brace and a quote)
    out, q, i, docs = "", None, 0, []
    while i < len(cmd):
        c = cmd[i]
        if c == "\\" and q != "'" and i + 1 < len(cmd):
            out += cmd[i:i + 2]
            i += 2
            continue
        if q:
            q = None if c == q else q
        elif c in "'\"":
            q = c
        elif cmd.startswith("<<<", i):  # a here-string: its word is on the same line
            out, i = out + "<<<", i + 3
            continue
        elif cmd.startswith("<<", i):
            m = HEREDOC.match(cmd, i)
            if m:
                docs.append(m.group(3))
                if not m.group(2) and shapes is not None:
                    shapes.append("a heredoc with an unquoted delimiter")
                out, i = out + m.group(0), m.end()
                continue
        elif c == "\n" and docs:  # the bodies start on the next line, each up to its delimiter's line
            j = i + 1
            for word in docs:
                while j < len(cmd):
                    e = cmd.find("\n", j)
                    e = len(cmd) if e < 0 else e
                    line, j = cmd[j:e], e + 1
                    if line.strip() == word:
                        break
                    if shapes is not None and BRACE_QUOTE.search(line):
                        shapes.append("a heredoc whose text has a brace with a quote")
            out, i, docs = out + "\n", j, []
            continue
        out += c
        i += 1
    return out
# Shell syntax around the commands of a loop or condition: words that open one (the command follows them), ones
# that close one, and headers that run nothing themselves (for x in ...; case $x in).
OPENERS = {"do", "then", "else", "if", "elif", "while", "until", "!", "{", "(", "time"}
SYNTAX = {"done", "fi", "esac", "}", ")", ";;", "for", "select", "case", "in"}
LOOPS = {"for", "while", "until", "select"}
def loop_in(part):  # the part starts a loop (after the words that open a block)
    words = part.split(" ")
    while words and words[0] in OPENERS and words[0] not in ("while", "until"):
        words = words[1:]
    return bool(words) and words[0] in LOOPS
def command_of(part):  # the command a part of a chain runs, without the syntax around it; None if it runs none
    words = part.split(" ")
    while words:
        w = words[0]
        if w in OPENERS:
            words = words[1:]
        elif w in SYNTAX or w.startswith("#"):  # a closer, a loop header or a comment
            return None
        elif w.startswith("(") and len(w) > 1:  # a subshell: (cd dir
            words[0] = w.lstrip("(")
        elif w.endswith(")") and "(" not in w:  # a case pattern: *.go) gofmt -l x
            words = words[1:]
        elif re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", w):  # an assignment: its $(...) runs, a plain value does not
            v = " ".join(words)[len(w.split("=", 1)[0]) + 1:]
            if v.startswith("$(") or v.startswith("`"):
                inner = v[2:] if v.startswith("$(") else v[1:]
                return command_of(" ".join(inner.rstrip("`").rstrip().rstrip(")").split()))
            words = words[1:]
        else:
            break
    return " ".join(words) or None
def split_chain(cmd):  # the parts of a chain (&&, ||, ;, |, new lines), not counting the ones inside quotes
    parts, cur, q, i = [], "", None, 0
    while i < len(cmd):
        c = cmd[i]
        if c == "\\" and q != "'" and i + 1 < len(cmd):
            cur += cmd[i:i + 2]
            i += 2
            continue
        if q:
            q = None if c == q else q
        elif c in "'\"":
            q = c
        elif cmd.startswith("&&", i) or cmd.startswith("||", i):
            parts.append(cur)
            cur, i = "", i + 2
            continue
        elif c in ";|\n":
            parts.append(cur)
            cur, i = "", i + 1
            continue
        cur += c
        i += 1
    parts.append(cur)
    return [" ".join(x.split()) for x in parts if x.strip()]
res = None
for line in open(log, encoding="utf-8", errors="replace"):
    line = line.strip()
    if line.startswith("{"):
        try:
            o = json.loads(line)
        except ValueError:
            continue
        if isinstance(o, dict) and o.get("type") == "result":
            res = o
if res is None:
    raise SystemExit(1)
with open(reply, "w", encoding="utf-8") as f:
    f.write(str(res.get("result") or "") + "\n")
# Denied commands: the rule that would allow each (first word, and the second unless it is an option or a path),
# or "denied on purpose" when the loop denies it by design.
out = []
for d in res.get("permission_denials") or []:
    if not isinstance(d, dict):
        continue
    tool = str(d.get("tool_name") or "?")
    inp = d.get("tool_input") if isinstance(d.get("tool_input"), dict) else {}
    if tool == "Bash":
        shapes = []
        raw = strip_heredocs(str(inp.get("command") or ""), shapes)
        cmd = " ".join(raw.split())
        # A chain (&&, ||, ;, |) is allowed only when every part is: name the parts that are not. A condition is
        # a chain of its commands (if, then, fi... are not commands).
        chain = split_chain(raw)
        parts = [x for x in map(command_of, chain) if x] or [cmd]
        if any(covered(x, on_purpose) for x in parts):
            out.append("%s\t%s" % (cmd[:120], "denied on purpose"))
            continue
        # Shapes no allow line helps with: a loop, and some heredocs.
        if any(map(loop_in, chain)):
            shapes.insert(0, "a loop")
        if shapes:
            out.append("%s\t%s" % (cmd[:120], "no loop.allow= line allows %s: one command per call, or a script in "
                                    ".ticket-drafts/" % shapes[0]))
            continue
        missing = [x for x in parts if not covered(x, allowed)]
        if not missing:
            out.append("%s\t%s" % (cmd[:120], "each part is allowed on its own: one command per call"))
        for x in missing:
            out.append("%s\t%s" % (x[:120], rule_for(x)))
    else:
        out.append("%s\t%s" % (tool, "loop.allow=" + tool))
if denied:
    with open(denied, "a", encoding="utf-8") as f:
        for line in dict.fromkeys(out):
            f.write(line + "\n")
v = lambda k: "" if res.get(k) is None else str(res.get(k))
err = res.get("is_error") is True or str(res.get("subtype") or "").startswith("error")
# Subagents the session left running when it ended (claude -p ends with the turn and kills them).
stats = res.get("subagent_stats") if isinstance(res.get("subagent_stats"), dict) else {}
killed = stats.get("killed")
killed = killed.get("system") if isinstance(killed, dict) else killed
killed = killed if isinstance(killed, int) and not isinstance(killed, bool) and killed > 0 else 0
# The usage limit: an error result with the API's error ("api_error": "usage_limit_reached", status 429) or the
# limit's message.
limit = err and (res.get("api_error") == "usage_limit_reached" or res.get("api_error_type") == "rate_limit_error" or
                 res.get("api_error_status") == 429 or
                 re.search(os.environ.get("FLOW_LOOP_LIMIT_RE", "usage limit"), str(res.get("result") or ""), re.I) is not None)
print(v("total_cost_usd") + "|" + v("num_turns") + "|" + ("1" if err else "") + "|1|" + str(killed) + "|" +
      ("1" if limit else ""))
PY
}
money() { awk -v c="$1" 'BEGIN { printf "$%.2f", c }'; }
add_money() { awk -v a="${1:-0}" -v b="${2:-0}" 'BEGIN { print a + b }'; }
# record <result> <reason>: one line in runs.jsonl for this run (the variables of the main loop below). It ends
# the ticket's step: a stop from here on records nothing more for it (not even while this line is written).
record() {
  in_step=0 recorded=$((recorded + 1))
  python3 -I - "$LOGS/runs.jsonl" "$started" "$n" "$title" "$1" "$2" "$secs" "$cost" "$turns" "$sid" "$model" \
    "$FLOW_VERSION" "$st" "$verdict" "$log" "$exit_code" "$decisions" "$kind" "$run_id" "$br" "$pr_url" "$attempts" \
    "$denied_file" "$flaky" "$leftovers" "$merged" <<'PY' 2>/dev/null || true
import json, sys
a = sys.argv[1:]
def num(s, t):
    try:
        return t(s)
    except ValueError:
        return None
rec = {"started": a[1], "ticket": int(a[2]), "title": a[3], "result": a[4], "reason": a[5],
       "minutes": round(int(a[6]) / 60, 1), "cost_usd": num(a[7], float), "turns": num(a[8], int),
       "session": a[9], "model": a[10] or None, "flow": a[11], "status": a[12], "review": a[13],
       "log": a[14], "exit_code": num(a[15], int), "decisions": num(a[16], int), "step": a[17], "run": a[18],
       "branch": a[19] or None, "pr": a[20] or None, "attempts": num(a[21], int)}
try:
    lines = list(dict.fromkeys(l.rstrip("\n") for l in open(a[22], encoding="utf-8") if l.strip()))
except OSError:
    lines = []
rec["denied"] = [l.split("\t")[0] for l in lines]
rec["allow"] = [l.split("\t") for l in lines if "\tloop.allow=" in l]
rec["flaky"] = [l for l in a[23].split("\n") if l]
if a[24]:
    rec["leftovers"] = a[24]
if a[25] == "1":
    rec["merged"] = True
with open(a[0], "a", encoding="utf-8") as f:
    f.write(json.dumps(rec) + "\n")
PY
}
decisions_count() { # decisions on ticket N so far (empty when GitHub cannot be asked)
  gh issue view "$1" --json comments --jq '[.comments[].body | select(test("^Decision D[0-9]+:"))] | length' 2>/dev/null || true
}
verdict_of() {
  gh issue view "$1" --json comments --jq '[.comments[].body | select(startswith("### Review ("))
    | capture("^### Review \\((?<v>[^)]*)\\)").v] | last // "no review"'
}
# fails_in_row <N>: how many of the ticket's last runs in runs.jsonl did not finish, in a row (usage-limit stops,
# stops by hand, skips for missing setup and sessions that never started do not count either way; a set-aside ends
# the streak, so a ticket the lead sets ready again runs again).
fails_in_row() {
  python3 -I - "$LOGS/runs.jsonl" "$1" <<'PY' 2>/dev/null || echo 0
import json, sys
k = 0
runs = []
try:
    for l in open(sys.argv[1], encoding="utf-8"):
        try:
            runs.append(json.loads(l))
        except ValueError:
            pass
except OSError:
    pass
for r in reversed([r for r in runs if isinstance(r, dict) and r.get("ticket") == int(sys.argv[2])]):
    if r.get("result") in ("usage-limit", "not-started", "stopped", "needs-setup"):
        continue
    if r.get("result") in ("not-finished", "timed-out"):
        k += 1
    else:
        break
print(k)
PY
}
unticked_of() { # acceptance criteria of ticket N still unticked ("- [ ]" in its ## Acceptance Criteria)
  gh issue view "$1" --json body --jq '.body // ""' 2>/dev/null | tr -d '\r' | awk '
    /^```/ { code = !code } code { next }
    tolower($0) ~ /^##[ \t]+acceptance criteria[ \t#]*$/ { in_ac = 1; next }
    /^## / { in_ac = 0 }
    in_ac && /^[ \t]*[-*][ \t]+\[ \]/ { k++ }
    END { print k + 0 }'
}

prompt_for() { # the rules of an unattended run, added to the session's system prompt
  cat <<EOF
This is an unattended run started by flow loop: nobody reads this session until it ends, and nobody answers.
Follow /flow:implement for ticket #$1 with these changes:
- Never wait for an answer. Wherever the steps say to stop and ask me or tell me, record it on the ticket (a
  question with \`flow ticket ask $1 "..."\`, anything else with \`flow ticket log $1 "Loop: ..."\`) and end the
  run as blocked (below).
- Wait for each subagent you start (architect, reviewer, researcher) and use its result before you end your
  turn: the run ends with your turn, and a subagent still running then is killed. Never end a turn to wait.
- Never invent gameplay or business numbers or rules: those are always questions$([[ $answer -eq 1 ]] && echo " (research may answer them,
  below)"), and so is a spec that no longer fits what its dependencies built or the decisions in a rule, a
  number or behavior (step 4). A question \`flow ticket context $1\` lists as open on a related ticket is not
  asked again: refer to it (\`flow ticket log $1 "Loop: needs the answer to #<M> <id>"\`). A smaller
  decision the spec leaves open you may make: follow the decisions \`flow ticket context $1\` lists. Record
  each new one that later tickets must follow too with \`flow ticket decide $1 "<decision> (why)"\` (nobody
  confirms it now: later tickets follow it, and the lead confirms or changes it afterwards); list each one
  that stays inside this ticket in the retro note as a bullet starting "- Assumption:", for the PR review.
- What the spec lists under "### Prerequisites" (if anything) was checked just before this session: it is there.
  Do not check it again (printenv and the like are denied).
- flow verify exit code 3 (a check could not run): do not go on without that check; end the run as blocked.
- Files \`flow verify\` reports as changed (rebuilt or regenerated, such as scenes) are this ticket's work:
  commit them with it. Never judge such a diff by eye, and never restore or discard it: the stack already puts
  back the files whose rebuild changed nothing.
- If the ticket is already in progress (an earlier run stopped), first read what its branch has (git log and
  git diff against the default branch, and the ticket's comments) and continue from there.
- A review that is not PASS after 2 rounds, a failed push, a merge conflict (run \`git merge --abort\`), or
  changes in the checkout that are not this ticket's: end the run as blocked.
- Ending as blocked: commit this ticket's work so far on its branch (message "WIP <ticket title> (#$1)"), push
  it with \`flow ticket push\`, log the "- Assumption:" bullets made so far (there is no retro note yet) with
  \`flow ticket log $1 "Loop: ..."\`, run \`flow ticket set $1 blocked\`, and stop. Never stash, reset, discard or
  force-push anything.
- Do not open a pull request.
- Run each shell command in its own call, without chaining (&&, ||, ;, |) or extras such as echo: in this run a
  command is allowed only when every part of it is, and nobody can approve the rest.
- Read and search with the Read, Grep and Glob tools, not cat, sed, awk or grep pipes. For a script, write it to
  .ticket-drafts/ and run \`python3 -I .ticket-drafts/<file>.py\` (never python3 -c, python3 - or a heredoc).
  Run git without -C, from the project folder.
- Your last line: "LOOP RESULT: done", or "LOOP RESULT: blocked - <one-line reason>". When the cause is this
  machine rather than the ticket (a check that could not run, a missing tool, a command that was denied), start
  the reason with "setup: ".
EOF
  if [[ $answer -eq 1 ]]; then answer_rules "$1" "the ticket's Goal and what the spec says around each question"; fi
  if [[ $research -eq 1 ]]; then
    cat <<EOF
Research is on for this run. After reading the ticket and before coding (skip it when resuming a ticket whose
notes exist), start the flow:researcher subagent (with the model \`flow model researcher\` prints, if any) with a
prompt that starts "Ticket mode for #$1", followed by the ticket's title, Goal, Acceptance Criteria and the
spec's presentation part, and the output path .ticket-drafts/$1-rivals.md. Never search or fetch the web
yourself. Use its notes only for what the spec leaves to you (layout, feedback, flow, edge cases, technical
approach): the spec, the design docs, the data and the lead's decisions in REFERENCES.md always win. Never
take a number, rule or scope change from them; put those in the retro note as "- Lead:" bullets. Copy no
names, art, text or exact screens. Post the notes: \`flow ticket log $1 --file .ticket-drafts/$1-rivals.md\`.
If the research finds nothing or fails, go on without it and say so in the retro note.
EOF
  fi
}

answer_rules() { # answer_rules <N> <what the researcher gets>: with --answer, research answers questions
  cat <<EOF
Research answers questions in this run (loop.questions=research): a question about a gameplay or business
number or rule that the spec, the data, the design docs and the decisions do not answer does not stop the
ticket. Research the questions you have at that point together (never build on a value before its answer):
one flow:researcher subagent (with the model \`flow model researcher\` prints, if any) for every 5 questions, started in the same message when there
are more, each with a prompt that starts "Question mode for #$1", followed by its numbered questions, $2, and
the output path .ticket-drafts/$1-answers-<k>.md (k = 1, 2...). A researcher reads the design docs once for all
its questions, instead of once per question. Never search or fetch the web yourself. Post its notes (\`flow ticket log $1 --file <path>\`) and record each answer with
\`flow ticket decide $1 --researched "<question> -> <answer> (<why, in one line>; confidence <high, medium or
low>)"\`, adding "(also open as #<M> <id>)" when a related ticket asks the same: the loop report lists them for
the lead, lowest confidence first. Then go on with those answers as if the lead had given them; a
number goes where the spec keeps such values (the data file), never only in code, so changing it is one edit.
When the researcher finds no fitting answer to a question, it stays a question.
EOF
}

extra_allowed() { # extra_allowed <prefix>: the prefix and the stack's and project's own rules (EXTRA), if any
  if ((${#EXTRA[@]})); then printf '%s%s' "$1" "$(printf '%s ' "${EXTRA[@]}" | sed 's/ $//')"; fi
}

recommended_rule() { # for a spec session, when the loop goes on with the architect's recommendations
  ((take_rec)) || return 0
  printf '\n%s' '- A question the architect marked "[no rule or number]" with a "Recommended:" answer needs no research and no' \
    '  answer: once no other question is left, `flow ticket spec-done` goes on with the recommendation and records it' \
    '  as a [recommended] decision for the lead. Never add or remove that mark yourself.'
}

spec_prompt_for() { # the rules of an unattended spec run (spec.approval=auto), added to the system prompt
  cat <<EOF
This is an unattended run started by flow loop: nobody reads this session until it ends, and nobody answers.
Follow /flow:spec for ticket #$1 with these changes:
- Never wait for an answer, and never answer the spec's open questions yourself: they stay in its
  "### Open questions" for the lead$([[ $answer -eq 1 ]] && echo " unless research answers them (below)"), and the run ends there. Never invent
  gameplay or business numbers or rules to avoid a question.$(recommended_rule)
- Wait for each subagent you start (architect, reviewer, researcher) and use its result before you end your
  turn: the run ends with your turn, and a subagent still running then is killed. Never end a turn to wait.
- Tell the architect that the run is unattended, so other shell commands than these are denied: flow, git
  without -C, and its scripts written to .ticket-drafts/ and run as \`python3 -I .ticket-drafts/<file>.py\`
  (never python3 -c or a heredoc)$(extra_allowed ", and these the stack or the project allows: "), each command
  on its own (no pipes or chains: grep | sort is denied). It reads and searches with the Read, Grep and Glob
  tools, and nothing outside the project. A denied command is this machine's setup: it never goes into the spec
  as a rule (such as "needs an attended session"); the architect names the loop.allow= line it needs instead.
- If the ticket's branch already has uncommitted changes when you start (an earlier run stopped), they are
  this ticket's spec work: keep them, and the architect continues from them.
- If the spec is written already (it has "### Open questions"; an earlier run wrote it), never write it again.
  Its questions that have an answer (the lead's "Answers to spec questions" comments, or \`[researched]\`
  decisions in \`flow ticket context $1 --decisions\`; notes in .ticket-drafts/$1-answers-<k>.md not recorded
  yet: record them first) go to the architect in apply mode: a prompt that starts "Apply mode for #$1",
  followed by those answers. $(if [[ $answer -eq 1 ]]; then echo "Research the ones without an answer first (below), and give their answers too."; else echo "With none answered, do not start the architect: run flow ticket spec-done $1 and end (they wait for the lead)."; fi)
- \`flow ticket branch\` refuses, the push fails or a merge conflicts (run \`git merge --abort\`): commit what
  the architect changed so far on the ticket's branch (message "WIP spec for <ticket title> (#$1)"), record
  why with \`flow ticket log $1 "Loop: ..."\`, run \`flow ticket set $1 blocked\`, and stop. Never stash, reset,
  discard or force-push anything.
- End with \`flow ticket spec-done $1\` as /flow:spec says (it approves a spec without open questions); never
  run \`flow ticket approve\`. Do not implement anything and do not open a pull request.
- Run each shell command in its own call, without chaining (&&, ||, ;, |) or extras such as echo: in this run a
  command is allowed only when every part of it is.
- Your last line: "LOOP RESULT: done" (no open questions), "LOOP RESULT: questions - <how many> open
  question(s)", or "LOOP RESULT: blocked - <one-line reason>".
EOF
  if [[ $answer -eq 1 ]]; then
    answer_rules "$1" "the ticket's Goal and the spec around each question"
    cat <<EOF
For a spec that means: when the architect's spec has open questions, research them together as above
(before \`flow ticket spec-done\`). Then continue the same architect (SendMessage to its agent id; load the
tool with ToolSearch first if it is deferred) with each answered question's number, its answer and its
decision id (D<n>): it applies them with everything it read still in its context, instead of writing the spec
again. Only when it cannot be continued, start a fresh one with a prompt that starts "Apply mode for #$1",
followed by the same answers. Only the questions left after that end the run with "LOOP RESULT: questions".
EOF
  fi
}

# descendants <pid>: every process it started (tests, builds), and theirs.
descendants() {
  [[ $1 =~ ^[0-9]+$ ]] || return 0
  ps -A -o pid= -o ppid= 2>/dev/null | awk -v root="$1" '
    { c[$2] = c[$2] " " $1 }
    END { q[1] = root; h = 1; t = 1
      while (h <= t) { x = q[h++]; m = split(c[x], k, " "); for (i = 1; i <= m; i++) { q[++t] = k[i]; print k[i] } } }' || true
}
# stop_tree <pid>: TERM to the process and its descendants, then KILL to all of them, including the ones that were
# re-parented when their parent died. In Git Bash (no ps -o), Windows' taskkill stops the tree.
stop_tree() {
  local pid="$1" kids more
  [[ $pid =~ ^[0-9]+$ ]] || return 0
  if [[ -r /proc/$pid/winpid ]] && command -v taskkill >/dev/null 2>&1; then
    taskkill //T //F //PID "$(cat "/proc/$pid/winpid")" >/dev/null 2>&1 || true
  fi
  kids=$(descendants "$pid")
  kill -TERM $kids "$pid" 2>/dev/null || true
  sleep 2
  more=$(descendants "$pid")
  kill -KILL $kids $more "$pid" 2>/dev/null || true
}
# run_limited <log> <seconds> <command...>: the command's exit code, or 124 when it was stopped at the time limit.
# Ctrl-C or a TERM to the loop (flow loop stop --now) stops it too: on_interrupt stops $child (a background
# command would not get the terminal's Ctrl-C).
child=""
run_limited() {
  local log="$1" limit="$2" pid start
  shift 2
  "$@" >"$log" 2>&1 </dev/null &
  pid=$!
  child=$pid
  start=$SECONDS
  while kill -0 "$pid" 2>/dev/null; do
    if ((SECONDS - start >= limit)); then
      stop_tree "$pid"
      wait "$pid" 2>/dev/null || true
      child=""
      echo "flow loop: stopped at the time limit ($((limit / 60)) min)" >>"$log"
      return 124
    fi
    sleep 1
  done
  child=""
  wait "$pid"
}
# nap <seconds> [stop]: sleep a second at a time, so Ctrl-C and flow loop stop --now act at once; with stop,
# false as soon as flow loop stop asks the run to end.
nap() {
  local end=$((SECONDS + $1))
  while ((SECONDS < end)); do
    if [[ ${2:-} == stop && -f $STOP_FILE ]]; then return 1; fi
    sleep 1
  done
}
session_flags() { # session_flags <implement|spec> <N>: the flags every session of this run gets
  local rules
  if [[ $1 == spec ]]; then rules="$(spec_prompt_for "$2")"; else rules="$(prompt_for "$2")"; fi
  FLAGS=(--append-system-prompt "$rules" --output-format json)
  if [[ -n $model ]]; then FLAGS+=(--model "$model"); fi
  if [[ -n $fallback ]]; then FLAGS+=(--fallback-model "$fallback"); fi
  if [[ -n $ticket_budget ]]; then FLAGS+=(--max-budget-usd "$ticket_budget"); fi
  FLAGS+=(--allowedTools "${ALLOW[@]}" --disallowedTools "${DENY[@]}" --permission-mode "$mode")
}
# CLAUDECODE is set inside a Claude Code session (/flow:loop runs this from one); each run is its own session.
# claude -p ends with the session's turn, and kills what still runs in the background: a subagent (architect,
# reviewer) the session did not wait for. So subagents and commands run in the foreground, and a long command
# (a full test run) gets more time: Bash's default and maximum time limits, unless set already.
SESSION_ENV=(CLAUDE_CODE_DISABLE_BACKGROUND_TASKS=1 "BASH_DEFAULT_TIMEOUT_MS=${BASH_DEFAULT_TIMEOUT_MS:-1800000}"
  "BASH_MAX_TIMEOUT_MS=${BASH_MAX_TIMEOUT_MS:-3600000}")
run_session() { # run_session <implement|spec> <N> <log> <session id>: /flow:<step> N in a fresh session
  session_flags "$1" "$2"
  run_limited "$3" "$TICKET_SECONDS" env -u CLAUDECODE "${SESSION_ENV[@]}" claude -p "/flow:$1 $2" --session-id "$4" "${FLAGS[@]}"
}
resume_session() { # resume_session <implement|spec> <N> <log> <session id> <seconds> <prompt>: one more turn
  session_flags "$1" "$2"
  run_limited "$3" "$5" env -u CLAUDECODE "${SESSION_ENV[@]}" claude -p "$6" --resume "$4" "${FLAGS[@]}"
}
continue_prompt() {
  echo "Ticket #$1: the previous turn stopped on an API or network error. Continue /flow:$2 $1 where it stopped."
}
rescue_prompt() { # rescue_prompt <N> <what is wrong>
  cat <<EOF
Ticket #$1: this run ended without finishing ($2). Do not go on with the ticket. If only the commit or the push
of finished, reviewed work is missing, do that and end with "LOOP RESULT: done". Files flow verify rebuilt and
reported as changed (such as scenes) are part of that work: commit them in a new commit and push; never restore
or discard them, and never judge their diff by eye. Otherwise end the run as blocked
as the rules above say (commit the work so far as WIP, flow ticket push, log what is left with flow ticket log
$1 "Loop: ...", flow ticket set $1 blocked) and end with "LOOP RESULT: blocked - <one-line reason>".
EOF
}
failed_run() { # the last session failed: an error result, or no JSON result and a non-zero exit
  [[ $session_error == 1 ]] || [[ $exit_code -ne 0 && $had_json -eq 0 ]]
}
transient() { # transient <log>: an API or network error stopped the session (not the usage limit)
  failed_run && grep -qiE 'overloaded|api error: (5[0-9][0-9]|internal)|internal server error|bad gateway|service unavailable|ECONNRESET|ETIMEDOUT|ECONNREFUSED|socket hang up|fetch failed|network error|connection (reset|refused|error)' "$1"
}
# usage_limit <log>: the usage limit stopped that session (attempt_read just read the log): its JSON result says
# so, or without one, its output.
usage_limit() { if ((had_json)); then ((limit_hit)); else grep -qiE "$LIMIT_RE" "$1"; fi; }
has_result() { grep -qE 'LOOP RESULT: (done|blocked|questions)' "$reply"; }
# attempt_read <log>: read one session's result and add its cost (variables of the main loop).
attempt_read() {
  local c t e j k l
  c="" t="" e="" j="" k="" l=""
  IFS='|' read -r c t e j k l < <(read_result "$1" "$reply" "$denied_file") || true
  limit_hit=0 limit_log="$1"
  if [[ $l == 1 ]]; then limit_hit=1; fi
  if [[ $k =~ ^[1-9][0-9]*$ ]]; then killed=$((killed + k)); fi
  if [[ -n $c ]]; then cost="$(add_money "$cost" "$c")"; total_cost="$(add_money "$total_cost" "$c")"; fi
  if [[ -n $t ]]; then turns=$(( ${turns:-0} + t )); fi
  session_error="$e"
  had_json=0
  if [[ $j == 1 ]]; then had_json=1; ever_json=1; fi
  write_now step
}
# inspect: the ticket's state after a session, as the loop sees it (variables of the main loop).
inspect() {
  # The session may wrap its last line in markdown (**...**, `...`): take the words only.
  result_line="$(grep -oE 'LOOP RESULT: (done|blocked|questions)[^*`]*' "$reply" | tail -n1 | sed 's/[[:space:]]*$//' || true)"
  st="$(status_of "$n")"
  verdict="$(verdict_of "$n")"
  br="$(git branch --show-current)"
  left="$(changes)"
  unpushed="no upstream"
  if git rev-parse -q --verify '@{u}' >/dev/null 2>&1; then unpushed="$(git rev-list --count '@{u}..HEAD')"; fi
}
# sum_up: the ticket's time, cost, decisions and denied commands so far, for its line and record.
sum_up() {
  local now
  now=$(( $(date +%s) - t0 ))
  total_secs=$((total_secs + now - secs))
  secs=$now
  stats="$(( (secs + 30) / 60 )) min${cost:+, $(money "$cost")}"
  if ((attempts > 1)); then stats="$attempts sessions, $stats"; fi
  # What the run recorded: the count after it minus the count before (no clocks to compare).
  decisions="$(decisions_count "$n")"
  if [[ $decisions =~ ^[0-9]+$ && $dec_before =~ ^[0-9]+$ ]]; then decisions=$((decisions - dec_before)); else decisions=""; fi
  if [[ $decisions =~ ^[1-9][0-9]*$ ]]; then stats="$decisions decision(s) for the lead; $stats"; fi
  denied_note=""
  if [[ -s $denied_file ]]; then
    denied_note="; denied: $(awk -F'\t' '!seen[$0]++ { printf "%s%s (%s)", (k++ ? ", " : ""), $1, $2 }' "$denied_file")"
  fi
}
clean_done() { [[ $st == review && $verdict == "VERDICT: PASS" && $br == story/$n-* && $unpushed == 0 && -z $left ]]; }
clean_blocked() { [[ $st == blocked && -z $left ]]; }

# Tickets skipped in this run because something their specs need is missing here: N<TAB>what, one line each.
unready=""
unready_list() { printf '%s' "$unready" | awk -F'\t' -v sep="${1:-,}" -v pre="${2:-}" '{ printf "%s%s%s", (k++ ? sep : ""), pre, $1 }'; }
# scope_list: "<N><TAB><status>" for each ticket of the run's milestone and --only (all tickets without either).
scope_list() {
  ticket list ${ms:+"$ms"} 2>/dev/null | awk -v only=",$only," '$1 ~ /^#[0-9]+$/ {
    n = substr($1, 2); if (only == ",," || index(only, "," n ",")) print n "\t" $2 }'
}
# only_not_taken: a line for each --only ticket the run would not take now, saying why (flow loop --dry-run).
only_not_taken() {
  local list t st
  list="$(scope_list)"
  for t in ${only//,/ }; do
    if printf '%s\n' "$queue" | awk -F'\t' -v t="$t" '$2 == t { f = 1 } END { exit !f }'; then continue; fi
    st="$(printf '%s\n' "$list" | awk -F'\t' -v t="$t" '$1 == t { print $2; exit }')"
    if [[ -z $st ]]; then
      if [[ -n $ms ]] && ticket list 2>/dev/null | awk -v t="#$t" '$1 == t { f = 1 } END { exit !f }'; then
        echo "- #$t: not in $ms"
      else
        echo "- #$t: no such ticket"
      fi
    elif [[ $st == done ]]; then echo "- #$t: done"
    elif [[ $st == blocked ]]; then echo "- #$t: blocked (the lead sets it ready again, or answers its questions)"
    elif [[ $st == todo || $st == spec ]] && [[ $auto -ne 1 ]]; then echo "- #$t: $st (the lead approves its spec first)"
    else echo "- #$t: $st (nothing for the loop to do now: someone else's, or waiting for the lead)"
    fi
  done
}
next_ticket() { ticket loop-next ${ms:+"$ms"} ${only:+--only "$only"} $answered_opt ${unready:+--skip "$(unready_list)"}; }

# One run per checkout: a second would work in the same files.
if other=$(running_pid); then
  if grep -q '"state": "watching"' "$NOW_FILE" 2>/dev/null; then
    die "the loop is watching in this checkout (pid $other) for answers and merges: flow loop status shows what for; flow loop stop ends it."
  fi
  die "a run is going in this checkout already (pid $other): flow loop status shows where it is; flow loop stop ends it."
fi
# unclean: the uncommitted changes that keep the loop from working in this checkout (none: nothing), with the
# first ticket of $queue. A run stopped at the usage limit leaves its ticket's work uncommitted on its branch:
# resuming it is fine (implementing, or writing its spec).
unclean() {
  local l q t a resumable
  l="$(changes)"
  [[ -n $l ]] || return 0
  q="$(printf '%s\n' "$queue" | head -n1)" t="" a=""
  if [[ $q == next* ]]; then t="$(printf '%s' "$q" | cut -f2)" a="$(printf '%s' "$q" | cut -f4)"; fi
  resumable=in-progress
  if [[ $a == spec || $a == apply || $a == approve ]]; then resumable=spec; fi
  if [[ -z $t || $(git branch --show-current) != story/$t-* || $(status_of "$t") != "$resumable" ]]; then
    printf '%s\n' "$l"
  fi
}
# Without an extension the project names, every flow verify exits 3 and each ticket would end blocked after a paid run.
for e in $(bash "$SELF/scripts/ext.sh" list); do
  command -v "flow-ext-$e" >/dev/null 2>&1 ||
    die "this project uses the flow-$e extension, but the plugin is not enabled here, so flow verify cannot run in full (flow doctor says how to install it)."
done
queue="$(next_ticket)"
first="$(printf '%s\n' "$queue" | head -n1)"
first_n="" first_act=""
if [[ $first == next* ]]; then first_n="$(printf '%s' "$first" | cut -f2)" first_act="$(printf '%s' "$first" | cut -f4)"; fi
left="$(unclean)"
if [[ -n $left ]]; then
  printf 'flow loop: this checkout has uncommitted changes; the loop works in it, so commit or stash them first:\n' >&2
  printf '%s\n' "$left" | sed 's/^/  /' >&2
  exit 1
fi
if [[ $dry -eq 0 ]] && ! command -v claude >/dev/null 2>&1; then die "claude (Claude Code) is not on PATH."; fi

waits_report() { # the tickets that wait for merges, from loop-next output on stdin
  awk -F'\t' '$1 == "waits" { printf "  #%s %s: needs %s merged\n", $2, $3, $4 }'
}
what_first() { # what_first <action>: how a ticket's run starts, for the dry run
  case "$1" in
    spec) echo " (writes its spec first)" ;;
    apply) echo " (its spec's questions are answered: the architect applies the answers first)" ;;
    approve) echo " (its written spec is approved automatically first)" ;;
    resume) echo " (blocked, its questions now answered: resumes it)" ;;
  esac
}

if [[ $dry -eq 1 ]]; then
  if [[ $watch -eq 1 ]]; then
    echo "flow loop: watching: up to $max ticket(s) a run$scope${budget:+, or until its runs cost \$$budget}; permissions: $mode, git commit and push only through flow ticket push;"
    echo "  between runs: waits for answers and merges, checking GitHub every $watch_minutes min (no Claude usage), and"
    echo "    starts the next run as soon as a ticket can go on; ends after $watch_hours h without a run, when every ticket"
    echo "    is done, with flow loop stop, or when a run stops for something only a person can fix;"
  else
    echo "flow loop: up to $max ticket(s)$scope${budget:+, or until the run cost \$$budget}; permissions: $mode, git commit and push only through flow ticket push;"
  fi
  echo "  each session: at most $minutes min${ticket_budget:+ and \$$ticket_budget}, $retries retr$([[ $retries == 1 ]] && echo y || echo ies) after an API or network error;"
  echo "  done means: $([[ $verify_on -eq 1 ]] && echo "the loop's own flow verify check and test pass and" || echo "(loop.verify=off: no tests of its own)") every acceptance criterion is ticked;"
  if [[ -n $merge_how ]]; then
    echo "  PRs: opened for each finished ticket and merged by the loop (loop.merge=$merge_how), so tickets that depend on it go on in this run;"
  else
    echo "  PRs: $([[ $pr == open ]] && echo "opened for each finished ticket" || echo "not opened (you open and merge them)");"
  fi
  echo "  at the usage limit: $([[ $wait -eq 1 ]] && echo "wait for its reset and resume" || echo "stop (rerun to resume)");"
  echo "  also allowed: $(if ((${#EXTRA[@]})); then printf '%s ' "${EXTRA[@]}" | sed 's/ $//'; else echo "no other commands (loop.allow= lines add some)"; fi);"
  echo "  research: $([[ $research -eq 1 ]] && echo "on (how similar products handle each ticket's feature)" || echo "off (--research turns it on)");"
  if [[ -n $env_file && -f $env_file ]]; then
    echo "  variables for the sessions: $(env_lines "$env_file" | wc -l | tr -d ' ') from $env_file (loop.env_file=);"
  elif [[ -n $env_file ]]; then
    echo "  variables for the sessions: none, loop.env_file=$env_file does not exist here;"
  fi
  if [[ -n $setup_cmd ]]; then echo "  before each ticket is implemented: $setup_cmd (loop.setup=);"; fi
  if [[ -n $notify_cmd ]]; then
    echo "  notify: $(if [[ -n ${FLOW_LOOP_NOTIFY:-} ]]; then echo FLOW_LOOP_NOTIFY; else echo loop.notify; fi) runs when a run ends$([[ $watch -eq 1 ]] && echo ", and when the watch waits for you or ends") (the report on stdin);"
  else
    echo "  notify: nobody (loop.notify=<command> runs a command when a run ends, e.g. a desktop notification);"
  fi
  if [[ $answer -eq 1 ]]; then
    echo "  questions: answered by research (similar products, or the web) and recorded as [researched] decisions"
    echo "    for the lead to confirm or change; only a question research cannot answer blocks the ticket."
  else
    echo "  questions: the ticket waits for the lead (--answer or loop.questions=research: research answers them);"
  fi
  if [[ $auto -eq 1 ]]; then
    echo "  specs: written by the loop for todo tickets and approved automatically when they have no open questions"
    echo "    (spec.approval=auto; the lead does not review them); a spec with open questions waits for the lead."
    if [[ $take_rec -eq 1 ]]; then
      echo "    Open questions that no rule or number depends on do not wait: it goes on with the architect's"
      echo "    recommendation, recorded as a [recommended] decision for the lead to confirm or change."
    fi
  else
    echo "  specs: only the ones the lead approved (ready); spec.approval=auto lets the loop write and approve them."
  fi
  if [[ -z $first_n ]]; then
    echo "Nothing to implement now$scope."
  else
    st="$(status_of "$first_n")"
    echo "First: #$first_n $(printf '%s' "$first" | cut -f3)$([[ $st == in-progress ]] && echo " (resumes your unfinished run)")$(what_first "$first_act")"
    printf '%s\n' "$queue" | while IFS=$'\t' read -r kind tn tt ta; do
      if [[ $kind == then ]]; then echo "Then, as things stand: #$tn $tt$(what_first "$ta")"; fi
    done
  fi
  w="$(printf '%s\n' "$queue" | waits_report)"
  if [[ -n $w ]]; then echo "Waiting for merges:"; echo "$w"; fi
  if [[ -n $only ]]; then
    w="$(only_not_taken)"
    if [[ -n $w ]]; then echo "Not taken of --only:"; echo "$w"; fi
  fi
  preflight
  exit 0
fi

mkdir -p "$LOGS"
FLOW_VERSION="$(sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$SELF/.claude-plugin/plugin.json")"
in_step=0 doing="" step_since="" wait_until="" n="" title="" log="" sid="" act="" kind="" started="" secs=0 cost=""
turns="" attempts=0 exit_code="" decisions="" stats="" denied_note="" denied_file="" st="" verdict="" br="" flaky=""
run_id="" rc=0 stop_reason="" total_secs=0 total_cost="" recorded=0
held=" "  # --watch: specs taken again only once their ticket changes on GitHub (held_update)
spec_seen=" "  # --watch: N=<its state on GitHub> for each spec left with its questions in a run of the watch
between=0  # --watch: waiting for the lead between two runs
# start_run: a run's own state (each run of a watch has its own lines in runs.jsonl and its own report).
start_run() {
  local id
  id="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  while [[ $id == "$run_id" ]]; do sleep 1; id="$(date -u +%Y-%m-%dT%H:%M:%SZ)"; done
  run_id="$id"  # groups this run's lines in runs.jsonl, for the report
  count=0 waited=0 attempted=" " stop_reason="" rc=0 first_pass=1 total_secs=0 total_cost="" pr_url="" merged="" recorded=0
  specced_here="$held"  # tickets whose spec step ran in this run (and, in a watch, the held ones)
  skipped=" "  # tickets skipped as next again after their run
  unready="" setup_blocks=0 setup_reasons="" unfinished_row=0 leftovers="" run_over=0 between=0 budget_hit=0
  run_start=$(date +%s)
  watch_runs=$((watch_runs + 1)) watch_until="" watch_ends="" watch_waits=""
  write_last "" ""
  write_now between
  trap on_interrupt INT TERM
}
# The run's files for flow loop status and flow loop stop, gone when it ends (a stop asked before this run
# started is not for it).
rm -f "$STOP_FILE"
trap 'rm -f "$NOW_FILE" "$NOW_FILE.tmp" "$STOP_FILE"' EXIT
# on_interrupt: Ctrl-C, or a TERM (flow loop stop --now): the session or check that runs is stopped, the ticket's
# work stays as it is (uncommitted, on its branch: the next run resumes it), and the run ends with its report.
# While a watch waits between two runs, the watch ends (the last run's report stands).
on_interrupt() {
  trap '' INT TERM  # once: the record and the report are written even when the signal comes again
  if [[ -n $child ]]; then stop_tree "$child"; wait "$child" 2>/dev/null || true; child=""; fi
  local how="Ctrl-C or a TERM"
  if [[ $(cat "$STOP_FILE" 2>/dev/null || true) == now ]]; then how="flow loop stop --now"; fi
  watch_end="stopped by $how"
  if ((between)); then
    write_last "$stop_reason" "$rc"
    echo
    echo "flow loop: the watch ended: stopped by $how, after $watch_runs run(s). The last run's report: flow loop report."
    exit 130
  fi
  stop_reason="stopped by $how"
  if ((in_step)); then
    exit_code=130 verdict="" result_line=""
    st="$(status_of "$n" 2>/dev/null || echo unknown)"
    br="$(git branch --show-current 2>/dev/null || true)"
    sum_up 2>/dev/null || true
    local after="its work is left as it was${br:+ on $br}, uncommitted: the next run resumes it (do not commit it by hand)"
    if [[ -z $(changes 2>/dev/null || true) ]]; then after="its work so far is on ${br:-its branch}: the next run resumes it"; fi
    if [[ $kind == spec ]]; then
      after="its spec work is left as it was${br:+ on $br}: the next run resumes it while its spec is still to write or apply (else, with work left uncommitted, commit it on that branch)"
    fi
    if [[ $doing == checked* ]]; then after="its session had finished (review PASS, pushed): run flow verify test, then open its PR"; fi
    record stopped "stopped by $how while $doing; $after"
    echo "#$n $title: stopped by $how while $doing; ${stats:-}"
    stop_reason="$stop_reason during #$n: $after"
  elif [[ -n $wait_until ]]; then
    stop_reason="$stop_reason while waiting for the usage limit's reset: the next run resumes #$n"
  fi
  rc=130
  write_now report
  write_last "$stop_reason" "$rc"
  echo
  report || true
  exit "$rc"
}
# run_step <implement|spec>: /flow:<step> N for ticket $n in a fresh session (retried in the same session after an
# API or network error, stopped at the time limit), then what it left: the variables record and the checks below
# read. limited=1 when the usage limit stopped it; ran=1 when a session ran (a JSON result, or stopped at the
# limit) on a ticket that is no longer ready, so there is a session to resume.
run_step() {
  kind="$1" pr_url="" merged="" flaky=""
  log="$LOGS/$n-$([[ $kind == spec ]] && echo spec-)$(date +%Y%m%d-%H%M%S).log"
  reply="${log%.log}.reply.txt"
  denied_file="${log%.log}.denied.txt"
  : >"$denied_file"
  sid="$(new_id)"
  doing=implementing
  if [[ $kind == spec && $act == apply ]]; then doing="applying the answers to its spec questions"
  elif [[ $kind == spec ]]; then doing="writing its spec"; fi
  echo "#$n $title: $doing ($(date +%H:%M), log $log, session $sid)"
  started="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  t0=$(date +%s)
  dec_before="$(decisions_count "$n")"
  st_before="$(status_of "$n")"
  cost="" turns="" secs=0 attempts=1 timed_out=0 rescued=0 session_error="" had_json=0 ever_json=0 killed=0 limit_hit=0
  step_since=$t0 in_step=1
  write_now step
  set +e
  run_session "$kind" "$n" "$log" "$sid"
  exit_code=$?
  set -e
  attempt_read "$log"
  this_log="$log"
  while [[ $exit_code -ne 124 ]] && ! has_result && ! usage_limit "$this_log" && transient "$this_log" &&
    ((attempts <= retries)); do
    pause=$((RETRY_WAIT * (1 << (attempts - 1))))
    echo "#$n: API or network error; retrying in $pause s ($attempts/$retries)"
    nap "$pause"
    attempts=$((attempts + 1))
    this_log="${log%.log}-retry$((attempts - 1)).log"
    set +e
    resume_session "$kind" "$n" "$this_log" "$sid" "$TICKET_SECONDS" "$(continue_prompt "$n" "$kind")"
    exit_code=$?
    set -e
    attempt_read "$this_log"
    if failed_run && grep -qiE 'no conversation found|session .*not found' "$this_log"; then
      # The session was never saved (it failed at the start): a fresh one.
      sid="$(new_id)"
      set +e
      run_session "$kind" "$n" "$this_log" "$sid"
      exit_code=$?
      set -e
      attempt_read "$this_log"
    fi
  done
  if [[ $exit_code -eq 124 ]]; then timed_out=1; fi
  limited=0
  if [[ $timed_out -eq 0 ]] && ! has_result && usage_limit "$this_log"; then limited=1; fi
  inspect
  # A session that failed before it started leaves the ticket where it was: ready for /flow:implement, todo
  # or spec for /flow:spec. A spec that was in spec already stays there when its session ran too (its answers
  # applied, questions left): there only a session without a result never started.
  ran=0 unstarted=0
  if [[ $st == "$st_before" ]] && { [[ $kind == implement && $st == ready ]] || [[ $kind == spec && $st == todo ]] ||
    [[ $kind == spec && $st == spec && $ever_json -eq 0 && $timed_out -eq 0 ]]; }; then
    unstarted=1
  fi
  if [[ ($ever_json -eq 1 || $timed_out -eq 1) && $unstarted -eq 0 ]]; then ran=1; fi
  sum_up
}
# rescue: the implement session ran but did not finish cleanly: asked once, in the same session, to save its work
# and end blocked (or only to push finished work). limited=1 when the usage limit stopped that too.
rescue() {
  local what main_exit rescue_log
  what="status $st, review: $verdict, branch $br, unpushed commits: $unpushed"
  if [[ -n $left ]]; then what="$what, uncommitted: $(printf '%s' "$left" | tr '\n' ' ')"; fi
  if [[ $timed_out -eq 1 ]]; then what="stopped at the $minutes min time limit; $what"; fi
  if [[ -z $result_line ]]; then what="$what; no result line"; fi
  if ((killed)); then what="$what; $(killed_note)"; fi
  rescue_log="${log%.log}-rescue.log"
  echo "#$n: did not finish cleanly ($what); asking the session to save its work"
  doing="saving its work (asked once, as it did not finish cleanly)" step_since=$(date +%s)
  write_now step
  main_exit=$exit_code
  set +e
  resume_session implement "$n" "$rescue_log" "$sid" "$RESCUE_SECONDS" "$(rescue_prompt "$n" "$what")"
  exit_code=$?
  set -e
  attempt_read "$rescue_log"
  attempts=$((attempts + 1))
  rescued=1
  limited=0
  if failed_run && ! has_result && usage_limit "$rescue_log"; then limited=1; fi
  exit_code=$main_exit
  inspect
  sum_up
}
# on_limit: after a step the usage limit stopped; true to wait and run the ticket again, false to stop.
on_limit() {
  local reset="" to_reset="" at="" pause
  record usage-limit "the usage limit stopped the session"
  # The reset time its message names: seconds until then, and the time here.
  reset="$(python3 -I "$SELF/scripts/limit-reset.py" "$limit_log" 2>/dev/null || true)"
  to_reset="${reset%% *}" at="${reset#* }"
  [[ $to_reset =~ ^-?[0-9]+$ ]] || to_reset="" at=""
  if [[ $wait -eq 1 && $waited -lt $MAX_WAITS && (-z $to_reset || $to_reset -le $LIMIT_MAX_WAIT) ]]; then
    waited=$((waited + 1))
    if [[ -n $to_reset ]]; then
      # A minute past the reset (no more than one plain wait), so the next session does not meet it again.
      pause=$((to_reset < 0 ? 0 : to_reset))
      pause=$((pause + (WAIT_SECONDS < 60 ? WAIT_SECONDS : 60)))
      echo "#$n: usage limit reached; it resets at $at, waiting $(((pause + 59) / 60)) min, then resuming it ($waited/$MAX_WAITS)"
    else
      pause=$WAIT_SECONDS
      echo "#$n: usage limit reached; waiting $((WAIT_SECONDS / 60)) min, then resuming it ($waited/$MAX_WAITS)"
    fi
    wait_until=$(($(date +%s) + pause))
    write_now waiting
    if ! nap "$pause" stop; then
      stop_reason="stopped by flow loop stop while waiting for the usage limit's reset: run flow loop again after it resets${at:+ (at $at)}; it resumes #$n"
      return 1
    fi
    wait_until=""
    return 0
  fi
  stop_reason="usage limit reached during #$n: run flow loop again after it resets${at:+ (at $at)}; it resumes #$n"
  if [[ $wait -eq 1 && -n $to_reset && $to_reset -gt $LIMIT_MAX_WAIT ]]; then
    stop_reason="usage limit reached during #$n; it resets at $at, more than $(((LIMIT_MAX_WAIT + 3599) / 3600)) h away (--wait waits less): run flow loop again then; it resumes #$n"
  fi
  echo "#$n $title: interrupted by the usage limit (status $st)"
  rc=1
  return 1
}
killed_note() { # killed subagents, in words
  if ((killed > 1)); then echo "$killed subagents were killed: the session ended before they finished"
  else echo "a subagent was killed: the session ended before it finished"; fi
}
# not_finished <why>: the step left the ticket in a state the loop cannot judge: record it and stop.
not_finished() {
  local why="$1"
  if [[ -n $left ]]; then why="$why, uncommitted: $(printf '%s' "$left" | tr '\n' ' ')"; fi
  if [[ -n $leftovers ]]; then why="$why; its untracked files were moved to $leftovers/"; fi
  if [[ $timed_out -eq 1 ]]; then why="stopped at the $minutes min time limit; $why"; fi
  if [[ -z $result_line ]] && ((killed)); then why="$why; $(killed_note) (exit $exit_code)"
  elif [[ -z $result_line ]]; then why="$why; the session ended (exit $exit_code) without a result"; fi
  # A session that never started (not logged in, an unknown flag) says nothing about the ticket.
  local result=not-finished
  if ((unstarted)); then result=not-started; elif [[ $timed_out -eq 1 ]]; then result=timed-out; fi
  record "$result" "$why"
  line="#$n $title: not finished ($why); $stats$denied_note"
  echo "$line"
  stop_reason="#$n did not finish cleanly: see what it did with \`claude --resume $sid\` (or $log), fix it by hand or rerun /flow:$kind $n"
  if [[ -n $left ]] && untracked_only; then
    stop_reason="$stop_reason. Only untracked files are left ($(printf '%s' "$left" | tr '\n' ' ' | sed 's/ $//')): if they are build output or caches, add them to .gitignore"
  fi
  rc=1
}
# blocked_reason: the reason the session gave on its last line, or where to look.
blocked_reason() {
  local reason="${result_line#LOOP RESULT: blocked - }"
  [[ $reason != "$result_line" && -n $reason ]] || reason="see the ticket's last comments"
  printf '%s' "$reason"
}
# no_session <implement|spec> <status>: the ticket's variables for a line in runs.jsonl without a session.
no_session() {
  kind="$1" st="$2" started="$(date -u +%Y-%m-%dT%H:%M:%SZ)" secs=0 cost="" turns="" sid="" log="" exit_code=""
  decisions="" attempts=0 denied_file="" verdict="" br="" pr_url="" merged="" flaky=""
}
# run_setup: loop.setup= in the project folder. Its failure alone stops nothing: what the ticket needs decides.
setup_note=""
run_setup() {
  local src=0
  setup_note=""
  [[ -n $setup_cmd ]] || return 0
  set +e
  run_limited "$LOGS/setup.log" "$SETUP_SECONDS" bash -c "$setup_cmd"
  src=$?
  set -e
  if ((src)); then setup_note="loop.setup failed: exit $src, its output in $LOGS/setup.log"; fi
}
# missing_for <N>: $needs: what ticket N still lacks on this machine, after loop.setup= ran (empty: nothing, or
# GitHub could not be asked; false then).
missing_for() {
  local out rc_=0
  load_env
  run_setup
  out="$(prereqs "$1" "$([[ -n $setup_cmd ]] && echo "$SERVICE_WAIT" || echo 0)")" || rc_=1
  needs="$(printf '%s\n' "$out" | in_words)"
  if [[ -n $needs && -n $setup_note ]]; then needs="$needs - $setup_note"; fi
  return "$rc_"
}
# run_tickets: one run: the tickets one after another, up to --max (with the variables start_run set).
run_tickets() {
while ((count < max)); do
  write_now between
  if [[ -f $STOP_FILE ]]; then stop_reason="stopped by flow loop stop, between tickets"; break; fi
  so_far="$(spent)"
  if [[ -n $budget && -n $so_far ]] && awk -v a="$so_far" -v b="$budget" 'BEGIN { exit !(a >= b) }'; then
    stop_reason="the run cost $(money "$so_far"), the --budget of \$$budget"
    if ((watch_runs > 1)); then stop_reason="the watch's $watch_runs runs cost $(money "$so_far"), the --budget of \$$budget"; fi
    budget_hit=1
    break
  fi
  if ((first_pass)); then first_pass=0; preflight; else queue="$(next_ticket)"; fi
  # The first ticket to take, except a spec this run ran a step on already: answers that still look unapplied
  # after it mean its architect saved nothing, and another session would cost the same for nothing.
  # A ticket that ran in this run already and is next again (set back to ready or in progress meanwhile) is
  # skipped, so none runs twice, and the run goes on with the others.
  first="$(printf '%s\n' "$queue" | awk -F'\t' -v skip="$specced_here" -v ran="$attempted" '
    ($1 == "next" || $1 == "then") && !index(ran, " " $2 " ") &&
    !(($4 == "spec" || $4 == "apply") && index(skip, " " $2 " ")) { print; exit }')"
  again="$(printf '%s\n' "$queue" | awk -F'\t' -v ran="$attempted" '
    ($1 == "next" || $1 == "then") && index(ran, " " $2 " ") { print $2 }')"
  for ag in $again; do
    if [[ $skipped != *" $ag "* ]]; then
      skipped="$skipped$ag "
      echo "#$ag: next again after its run in this run (status $(status_of "$ag")): skipped, so it does not run twice"
    fi
  done
  if [[ -z $first ]]; then
    if [[ -n $again ]]; then again="$(printf '#%s ' $again | sed 's/ $//; s/ /, /g')"; fi
    stop_reason="nothing left to implement$scope${again:+ (but $again, which ran in this run already: the next run takes them)}"
    if [[ -n $unready ]]; then stop_reason="$stop_reason (but $(unready_list ", " "#"): needs setup on this machine)"; fi
    break
  fi
  n="$(printf '%s' "$first" | cut -f2)"
  title="$(printf '%s' "$first" | cut -f3)"
  act="$(printf '%s' "$first" | cut -f4)"
  leftovers=""
  # A ticket whose last runs all failed is set aside rather than run (and paid for) again.
  fails="$(fails_in_row "$n")"
  if ((fails >= MAX_FAILS)); then
    kind=implement back=ready
    if [[ $act == spec || $act == apply || $act == approve ]]; then kind=spec back=todo; fi
    ticket log "$n" "Loop: set aside after $fails runs in a row that did not finish (.ticket-drafts/loop/runs.jsonl has their sessions). Fix it by hand, or set it $back to try again." >/dev/null 2>&1 || true
    ticket set "$n" blocked >/dev/null 2>&1 || true
    attempted="$attempted$n "
    no_session "$kind" blocked
    record set-aside "$fails runs in a row did not finish"
    echo "#$n $title: set aside, $fails runs in a row did not finish (status blocked)"
    if [[ -n $(changes) ]]; then
      stop_reason="#$n left uncommitted work in this checkout: commit or discard it by hand, then run the loop again"
      rc=1; break
    fi
    continue
  fi
  if [[ $act == resume ]]; then
    echo "#$n $title: its questions are answered; resuming it"
    if ! ticket set "$n" ready >/dev/null; then
      stop_reason="could not set #$n ready again (GitHub)"
      rc=1; break
    fi
  fi
  # The default branch goes into the ticket's branch before its session (flow ticket branch merges it), so a
  # stale branch costs no session: a conflict only in generated files is resolved by generating them again; any
  # other blocks the ticket, with the conflicting parts, until the lead resolves it. Uncommitted work (a stopped
  # run's) is left to the session.
  if [[ -z $(changes) ]]; then
    prev="$(status_of "$n")" brc=0
    bout="$(ticket branch "$n" 2>&1)" || brc=$?
    if ((brc == 3)); then
      parts="$(printf '%s\n' "$bout" | sed -n 's/^  //p' | paste -sd ';' - | sed 's/;/; /g')"
      [[ -n $parts ]] || parts="see the ticket's comments"
      ticket log "$n" "Loop: not started, because merging the default branch into its branch conflicts. Resolve it by hand, then set it $prev again (flow ticket set $n $prev).

$bout" >/dev/null 2>&1 || true
      ticket set "$n" blocked >/dev/null 2>&1 || true
      attempted="$attempted$n "
      kind=implement
      if [[ $act == spec || $act == apply ]]; then kind=spec; fi
      no_session "$kind" blocked
      br="$(git branch --show-current)"
      record blocked "merge conflict with the default branch: $parts; then flow ticket set $n $prev"
      echo "#$n $title: blocked - merging the default branch into $br conflicts: $parts (no session ran; resolve it, then flow ticket set $n $prev)"
      continue
    fi
    printf '%s\n' "$bout" | sed -n "s/^#$n: merged /#$n $title: merged /p"
  fi

  # spec.approval=auto: a todo ticket gets its spec first, in its own session, and so does a spec whose questions
  # the lead answered since it was saved (apply: the architect applies the answers); a written spec without open
  # questions is approved (flow ticket spec-done), one with open questions waits for the lead.
  if [[ $act == spec || $act == apply ]]; then
    specced_here="$specced_here$n "
    run_step spec
    if ((limited)); then if on_limit; then continue; else break; fi; fi
    if [[ -n $left ]]; then not_finished "status $st, branch $br"; break; fi
    if [[ $st == blocked ]]; then
      count=$((count + 1))
      reason="$(blocked_reason)"
      record blocked "$reason"
      line="#$n $title: blocked while writing its spec - $reason; $stats"
      echo "$line"
      continue
    fi
    spec_out=""
    if [[ $st == spec ]]; then
      spec_out="$(ticket spec-done "$n" 2>&1)" || { not_finished "status spec: $spec_out"; break; }
      st="$(status_of "$n")"
    fi
    if [[ $st == spec && $spec_out == *"open question"* ]]; then
      count=$((count + 1))
      q="$(printf '%s' "$spec_out" | grep -oE '[0-9]+ open question' | head -n1 | cut -d' ' -f1)"
      record questions "${q:-some} open question(s) in the spec"
      line="#$n $title: its spec has ${q:-some} open question(s) for the lead; $stats"
      echo "$line"
      # --watch: the ticket as it is now on GitHub, so a later run takes it again only once it changes there.
      if ((watch)); then spec_seen="$spec_seen$n=$(fingerprint "$n") "; fi
      continue
    fi
    if [[ $st != ready ]]; then not_finished "status $st after writing the spec, branch $br"; break; fi
    # Tickets its spec found it builds on (flow ticket depends) and that are not merged yet: it waits for them.
    waits="$(next_ticket 2>/dev/null | awk -F'\t' -v n="$n" '$1 == "waits" && $2 == n { print $4; exit }')" || waits=""
    if [[ -n $waits ]]; then
      count=$((count + 1))
      record specced "approved automatically; waits for $waits, which its spec builds on"
      echo "#$n $title: spec written, approved automatically; it waits for $waits, which its spec builds on: implemented once merged; $stats"
      continue
    fi
    record specced "approved automatically"
    line="#$n $title: spec written, approved automatically (no open questions); $stats"
    echo "$line"
    if [[ -f $STOP_FILE ]]; then
      count=$((count + 1))
      stop_reason="stopped by flow loop stop after #$n's spec (approved automatically): the next run implements it"
      break
    fi
  elif [[ $act == approve ]]; then
    spec_out="$(ticket spec-done "$n" 2>&1)" || true
    if [[ $(status_of "$n") != ready ]]; then
      stop_reason="#$n: its written spec could not be approved automatically: $spec_out"
      rc=1; break
    fi
    line="#$n $title: spec (written earlier) approved automatically"
    echo "$line"
  fi

  # Something the spec needs is missing on this machine: the session would only find that out and stop, after the
  # lead has left (#45). The ticket is skipped as it is (ready, or in progress), and the next run takes it.
  missing_for "$n" || true
  if [[ -n $setup_note ]]; then echo "#$n: $setup_note"; fi
  if [[ -n $needs ]]; then
    if [[ $act == spec || $act == apply ]]; then count=$((count + 1)); fi  # its spec session ran
    unready="$unready$n"$'\t'"$needs"$'\n'
    no_session implement "$(status_of "$n")"
    br="$(git branch --show-current)"
    record needs-setup "$needs"
    echo "#$n $title: skipped, needs setup: $needs (no session ran to implement it; the next run takes it)"
    if [[ -n $(changes) ]]; then
      stop_reason="#$n has uncommitted work of an earlier run in this checkout and needs setup: $needs; set it up, then run the loop again: it resumes #$n"
      rc=1; break
    fi
    continue
  fi

  run_step implement
  if ((limited)); then if on_limit; then continue; else break; fi; fi
  # Untracked files a finished run left (an engine's temporary scene, a test's output) are not its work: it
  # committed and pushed that. They are moved aside rather than stopping the loop or asking for a rescue.
  # (Its status, review and push show the session ran, also without a JSON result.)
  if [[ -n $left ]] && untracked_only && [[ $st == review && $verdict == "VERDICT: PASS" && $br == story/$n-* &&
    $unpushed == 0 ]]; then
    leftovers_aside
  fi
  # Not finished cleanly (no result, a hang, work left uncommitted or unpushed): a session that ran is asked
  # once to save its work and end blocked, so the loop can go on.
  if ! clean_done && ! clean_blocked && ((ran)); then
    rescue
    if ((limited)); then if on_limit; then continue; else break; fi; fi
  fi
  # Untracked files still left after that (the rescue saved what it could) are moved aside too: the ticket is
  # set blocked with where they are, and the loop goes on. A changed tracked file still stops it.
  if ((ran)) && [[ -n $left ]] && untracked_only; then leftovers_aside; fi
  count=$((count + 1))
  # A blocked ticket comes back only when the lead answers and unblocks it during the run: it may run again.
  if [[ $st != blocked ]]; then attempted="$attempted$n "; fi
  if clean_done; then
    # Done only when the loop sees it: every criterion ticked and its own flow verify passing.
    open_ac="$(unticked_of "$n")"
    vrc=0 vlog="${log%.log}-verify.log"
    if [[ $verify_on -eq 1 ]]; then
      doing="checked by the loop's own flow verify" step_since=$(date +%s)
      write_now step
      set +e
      # A stack may rerun the tests that failed, once, alone (FLOW_VERIFY_RETRY_FAILED): the ones that pass
      # then are flaky (FLAKY: <name>), noted on the ticket and in the report rather than blocking it.
      # A check that could not run (3) does not keep the tests from running; the whole then counts as 3.
      run_limited "$vlog" "$TICKET_SECONDS" bash -c 'c=0; bash "$1" verify check || c=$?; [[ $c -eq 0 || $c -eq 3 ]] || exit "$c"
        FLOW_VERIFY_RETRY_FAILED=1 bash "$1" verify test || exit $?; exit "$c"' _ "$SELF/scripts/stack.sh"
      vrc=$?
      set -e
      flaky="$(sed -n 's/^FLAKY: //p' "$vlog" 2>/dev/null | tr -d '\r' | awk 'NF && !seen[$0]++ && ++k <= 20' || true)"
      flaky_list="$(printf '%s\n' "$flaky" | awk 'NF { printf "%s%s", (k++ ? ", " : ""), $0 }')"
      if [[ -n $flaky ]]; then
        ticket log "$n" "Loop: flaky tests in the loop's flow verify (they failed, then passed when rerun alone): $flaky_list. They did not block this ticket; worth fixing on their own." >/dev/null 2>&1 || true
      fi
    fi
    if [[ $vrc -eq 1 || $vrc -eq 124 || ${open_ac:-0} -gt 0 ]]; then
      if [[ $vrc -eq 1 ]]; then why="its tests fail when the loop runs flow verify (log $vlog)"
      elif [[ $vrc -eq 124 ]]; then why="the loop's flow verify did not end within $minutes min (log $vlog)"
      else why="$open_ac acceptance criteria are not ticked"; fi
      ticket log "$n" "Loop: the run said done, but $why. Set to blocked for a look." >/dev/null 2>&1 || true
      ticket set "$n" blocked >/dev/null 2>&1 || true
      st=blocked
      record blocked "not done after all: $why"
      echo "#$n $title: blocked - not done after all: $why; $stats$denied_note"
    else
      line="#$n $title: done, $br pushed"
      if [[ $vrc -eq 3 ]]; then line="$line (the loop's own tests could not run here: log $vlog)"; fi
      if [[ -n $flaky ]]; then line="$line (flaky tests, passed when rerun: $flaky_list)"; fi
      if [[ $pr == open ]]; then
        url="$(gh pr list --head "$br" --state open --json url --jq '.[0].url // empty' 2>/dev/null || true)"
        if [[ -z $url ]]; then url="$(gh pr create --head "$br" --fill --body "Closes #$n" 2>&1 | tail -n1)" || url="PR not opened: $url"; fi
        line="$line, PR $url"
        if [[ $url == http* ]]; then pr_url="$url"; fi
        # loop.merge: done here means tests green, every criterion ticked and the reviewer's PASS (implement's
        # own steps); GitHub may still refuse (a required check, a conflict): then it waits for the lead.
        if [[ -n $merge_how && -n $pr_url && $vrc -eq 3 ]]; then
          line="$line, not merged: the loop's own tests could not run"
        elif [[ -n $merge_how && -n $pr_url && $verdict != *PASS* ]]; then
          line="$line, not merged: the ticket has no reviewer PASS (${verdict:-no review})"
        elif [[ -n $merge_how && -n $pr_url ]]; then
          if mout=$(gh pr merge "$pr_url" "--$merge_how" 2>&1); then
            merged=1
            line="$line, merged ($merge_how)"
            ticket log "$n" "Loop: merged $pr_url ($merge_how, loop.merge): the loop's tests passed and every criterion is ticked." >/dev/null 2>&1 || true
          else
            line="$line, not merged: $(printf '%s\n' "$mout" | tr -d '\r' | awk 'NF { l = $0 } END { print l }')"
          fi
        fi
      else
        line="$line (open the PR: gh pr create --head $br --fill --body \"Closes #$n\")"
      fi
      record done ""
      line="$line; $stats$denied_note"
      echo "$line"
    fi
    if [[ -n $(changes) ]]; then
      stop_reason="the loop's flow verify changed files in this checkout ($(changes | tr '\n' ' ')): commit or discard them, then run the loop again"
      rc=1; break
    fi
  elif clean_blocked; then
    reason="$(blocked_reason)"
    if ((rescued)); then reason="$reason (saved by the rescue)"; fi
    record blocked "$reason"
    echo "#$n $title: blocked - $reason; $stats$denied_note"
    # The same machine problem twice: the next tickets would only hit it again.
    # A denied command a loop.allow= line would allow is this machine's setup; one no line allows is not.
    if [[ $reason == setup:* ]] || grep -q $'\tloop.allow=' "$denied_file" 2>/dev/null; then
      setup_blocks=$((setup_blocks + 1))
      setup_reasons="$setup_reasons #$n: ${reason#setup: };"
      if ((setup_blocks >= 2)); then
        stop_reason="two tickets were blocked by this machine, not by the tickets:$setup_reasons fix that, then run the loop again"
        rc=1; break
      fi
    fi
  else
    not_finished "status $st, review: $verdict, branch $br, unpushed commits: $unpushed"
    if [[ -n $left ]] || ((!ran)); then break; fi
    # The checkout is clean: set the ticket aside and go on with the next one, unless the one before failed
    # the same way (then it is more likely Claude Code or this machine than the tickets).
    stop_reason="" rc=0
    ticket log "$n" "Loop: the run did not finish. Its session: claude --resume $sid. Set to blocked for a look." >/dev/null 2>&1 || true
    ticket set "$n" blocked >/dev/null 2>&1 || true
    attempted="${attempted/ $n / }"  # blocked now: it comes back only if the lead answers it during the run
    unfinished_row=$((unfinished_row + 1))
    if ((unfinished_row >= 2)); then
      stop_reason="two tickets in a row did not finish (set to blocked): more likely Claude Code or this machine than the tickets; see $log"
      rc=1; break
    fi
    continue
  fi
  unfinished_row=0
done
}

# notify <event> <summary> <file>: the loop.notify= command (or FLOW_LOOP_NOTIFY), with the file on stdin, in the
# project folder, with .env's FLOW_NOTIFY_* variables (the environment's win); its failure never stops the loop.
notify() {
  [[ -n $notify_cmd ]] || return 0
  local envs=() line nrc=0
  while IFS= read -r line; do
    if ! printenv "${line%%=*}" >/dev/null 2>&1; then envs+=("$line"); fi
  done < <(env_lines .env | grep '^FLOW_NOTIFY_' || true)
  set +e
  run_limited "$LOGS/notify.log" "$NOTIFY_SECONDS" env ${envs[@]+"${envs[@]}"} FLOW_LOOP_EVENT="$1" FLOW_LOOP_SUMMARY="$2" \
    FLOW_LOOP_RC="$rc" bash -c 'exec bash -c "$1" <"$2"' _ "$notify_cmd" "$3"
  nrc=$?
  set -e
  if ((nrc == 0)); then echo "flow loop: notified ($1)."
  else echo "flow loop: the notify command failed (exit $nrc; its output: $LOGS/notify.log)."; fi
}
# summary <text> [report file]: one line for a notification: the project, the run's counts and the text.
summary() {
  local counts=""
  if [[ -n ${2:-} ]]; then counts="$(sed -n 's/^Loop report ([^)]*): \(.*\)\.$/\1/p' "$2" 2>/dev/null | head -n1)"; fi
  printf '%s: %s%s' "$(basename "$ROOT")" "${counts:+$counts. }" "$1"
}
# end_watch [report file]: --watch ends (watch_end says why): recorded for flow loop status, and the notify
# command told, with the last run's report when it just ended (a stop by hand needs no message).
end_watch() {
  write_last "$stop_reason" "$rc"
  echo
  echo "flow loop: the watch ended after $watch_runs run(s): $watch_end."
  if [[ $watch_end != "stopped by "* ]]; then
    { if [[ -n ${1:-} ]]; then cat "$1"; echo; fi; echo "The watch ended after $watch_runs run(s): $watch_end."; } >"$LOGS/notify.txt"
    notify ended "$(summary "The watch ended: $watch_end." "${1:-}")" "$LOGS/notify.txt"
  fi
}
# end_run: the run's report, then (without --watch, or when the watch ends here) the notify command; false when
# the loop ends. The watch ends at a stop, at the budget, and at whatever stopped the run with exit 1 (a person
# has to look: uncommitted work, two tickets blocked by the machine, the usage limit too far away...).
end_run() {
  if [[ -z $stop_reason ]]; then stop_reason="reached --max $max"; fi
  trap 'exit 130' INT TERM  # the run is over: a stop now only cuts the report short
  write_now report
  write_last "$stop_reason" "$rc"
  echo
  report >"$LOGS/report.txt" 2>&1 || true
  cat "$LOGS/report.txt"
  watch_cost="$(spent)" run_over=1
  if ((!watch)); then
    if [[ ! -f $STOP_FILE ]]; then notify ended "$(summary "Stopped: $stop_reason." "$LOGS/report.txt")" "$LOGS/report.txt"; fi
    return 1
  fi
  if [[ -f $STOP_FILE ]]; then watch_end="stopped by flow loop stop"
  elif ((rc != 0)); then watch_end="the run stopped: $stop_reason"
  elif ((budget_hit)); then watch_end="$stop_reason"
  fi
  if [[ -n $watch_end ]]; then end_watch "$LOGS/report.txt"; return 1; fi
}
# held_update: a spec this watch ran a step on, left with its questions and offered again unchanged (answers that
# still look unapplied after its architect ran: another session would cost the same for nothing), is held: taken
# again only once its ticket changes on GitHub (an answer, a comment, a new status).
fingerprint() { gh issue view "$1" --json updatedAt,comments --jq '"\(.updatedAt)/\(.comments | length)"' 2>/dev/null || echo "?"; }
held_update() {
  local e t keep=" "
  held=" "
  for e in $spec_seen; do
    t="${e%%=*}"
    if printf '%s\n' "$queue" | awk -F'\t' -v t="$t" '($1 == "next" || $1 == "then") && $2 == t && ($4 == "spec" || $4 == "apply") { f = 1 } END { exit !f }' &&
      [[ $(fingerprint "$t") == "${e#*=}" ]]; then
      keep="$keep$e " held="$held$t "
    fi
  done
  spec_seen="$keep"
}
unready_update() { # the tickets the last run skipped for missing setup that still miss something (or GitHub is down)
  local t old keep=""
  [[ -n $unready ]] || return 0
  while IFS=$'\t' read -r t old; do
    [[ -n $t ]] || continue
    if missing_for "$t"; then old="$needs"; fi
    if [[ -n $old ]]; then keep="$keep$t"$'\t'"$old"$'\n'; fi
  done <<<"$unready"
  unready="$keep"
}
can_take() { # the first ticket of $queue a run would take (not a held spec); false when there is none
  printf '%s\n' "$queue" | awk -F'\t' -v held="$held" '($1 == "next" || $1 == "then") &&
    !(($4 == "spec" || $4 == "apply") && index(held, " " $2 " ")) { print "#" $2 " " $3; f = 1; exit } END { exit !f }'
}
all_done() { # every ticket (of the milestone and --only) is done; false when there is none, or GitHub cannot be asked
  local last re='^-- ([0-9]+)/([0-9]+) done'
  if [[ -n $only ]]; then
    last="$(scope_list)" || return 1
    [[ -n $last ]] && ! printf '%s\n' "$last" | awk -F'\t' '$2 != "done" { f = 1 } END { exit !f }'
    return
  fi
  last="$(ticket list ${ms:+"$ms"} 2>/dev/null | tail -n1)" || return 1
  [[ $last =~ $re ]] && ((BASH_REMATCH[2] > 0 && BASH_REMATCH[1] == BASH_REMATCH[2]))
}
waits_text() { # what the watch waits for: answers, merges and tickets to unblock (of the milestone, or all)
  local list qs parts=() x
  list="$(scope_list)" || list=""
  qs="$(ticket questions --tsv 2>/dev/null || true)"
  # Questions not answered yet (a spec's answered ones wait for its architect, not for the lead).
  x="$(printf '%s\n' "$qs" | LIST="$list" awk -F'\t' 'BEGIN { m = split(ENVIRON["LIST"], l, "\n"); for (i = 1; i <= m; i++) { split(l[i], f, "\t"); in_ms[f[1]] = 1 } }
    ($1 == "ask" || ($1 == "spec" && $5 != "y")) && ($2 in in_ms) && !seen[$2]++ { printf "%s#%s", (k++ ? ", " : ""), $2 }')"
  if [[ -n $x ]]; then parts+=("answers on $x"); fi
  x="$(printf '%s\n' "$queue" | awk -F'\t' '$1 == "waits" { printf "%s%s for #%s", (k++ ? ", " : ""), $4, $2 }')"
  if [[ -n $x ]]; then parts+=("merges: $x"); fi
  x="$(printf '%s\n' "$qs" | LIST="$list" awk -F'\t' 'BEGIN { m = split(ENVIRON["LIST"], l, "\n"); for (i = 1; i <= m; i++) { split(l[i], f, "\t"); if (f[2] == "blocked") b[f[1]] = 1 } }
    $1 == "ask" || ($1 == "spec" && $5 != "y") { asked[$2] = 1 } END { for (t in b) if (!(t in asked)) printf "%s#%s", (k++ ? ", " : ""), t }')"
  if [[ -n $x ]]; then parts+=("blocked to set ready again: $x"); fi
  x="$(for t in $held; do printf '#%s ' "$t"; done | sed 's/ $//; s/ /, /g')"
  if [[ -n $x ]]; then parts+=("a change on $x (answers its spec session did not apply)"); fi
  x="$(printf '%s' "$unready" | awk -F'\t' '{ printf "%s#%s (%s)", (k++ ? ", " : ""), $1, $2 }')"
  if [[ -n $x ]]; then parts+=("setup on this machine for $x"); fi
  if ((${#parts[@]} == 0)); then printf 'an answer, a merge or a ticket set ready'; return 0; fi
  printf '%s\n' "${parts[@]}" | paste -sd ';' - | sed 's/;/; /g'
}
every() { if (($1 % 60)); then echo "$1 s"; else echo "$(($1 / 60)) min"; fi; }
# watch_wait: --watch, after a run: true, with the next run's $queue, as soon as a ticket can go on (at once when
# one can); false when the watch ends (watch_end says why). It checks GitHub every WATCH_SECONDS (flow ticket
# loop-next, no Claude usage); a run that took no ticket is followed by one wait first.
watch_wait() {
  local check=0 ok next_up left_now idle
  watch_ends=$(($(date +%s) + WATCH_IDLE)) between=1
  trap on_interrupt INT TERM
  while :; do
    check=$((check + 1))
    if [[ -f $STOP_FILE ]]; then watch_end="stopped by flow loop stop"; end_watch; return 1; fi
    ok=1
    if ((check > 1)); then unready_update; fi
    queue="$(next_ticket 2>/dev/null)" || ok=0
    [[ -n $queue ]] || ok=0
    if ((ok)); then
      held_update
      if next_up="$(can_take)" && ((check > 1 || recorded > 0)); then
        left_now="$(unclean)"
        if [[ -n $left_now ]]; then
          rc=1 watch_end="this checkout has uncommitted changes ($(printf '%s' "$left_now" | tr '\n' ' ' | sed 's/ $//')): commit or stash them, then start the loop again"
          end_watch; return 1
        fi
        echo
        echo "flow loop: $next_up can go on: run $((watch_runs + 1)) of the watch starts."
        between=0
        return 0
      fi
      if all_done; then watch_end="every ticket$scope is done"; end_watch; return 1; fi
    fi
    if ((check == 1)); then
      if ((ok)); then watch_waits="$(waits_text)"; fi
      echo
      echo "flow loop: watching: waiting for ${watch_waits:-the lead}. It checks every $(every "$WATCH_SECONDS") and starts the next run"
      echo "as soon as a ticket can go on; it ends at $(date -d "@$watch_ends" +%H:%M 2>/dev/null || date -r "$watch_ends" +%H:%M 2>/dev/null) if none can (flow loop status; flow loop stop ends it)."
      if ((recorded > 0)); then
        { cat "$LOGS/report.txt"; echo; echo "Watching: waiting for ${watch_waits:-the lead}."; } >"$LOGS/notify.txt"
        notify waiting "$(summary "Waiting for ${watch_waits:-the lead}." "$LOGS/report.txt")" "$LOGS/notify.txt"
      fi
    fi
    if (($(date +%s) >= watch_ends)); then
      if ((WATCH_IDLE % 3600)); then idle="$(every "$WATCH_IDLE")"; else idle="$((WATCH_IDLE / 3600)) h"; fi
      watch_end="no ticket could go on for $idle (loop.watch_hours=$watch_hours)"
      end_watch; return 1
    fi
    watch_until=$(($(date +%s) + WATCH_SECONDS))
    if ((watch_until > watch_ends)); then watch_until=$watch_ends; fi
    write_now watching
    nap $((watch_until - $(date +%s))) stop || true  # a stop is seen at the top
  done
}

while :; do
  start_run
  run_tickets
  end_run || break
  watch_wait || break
done
exit "$rc"
